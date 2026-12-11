require "./spec_helper"

describe "Strata 2D transforms, MaxRects packer, and Godot 4 emitters" do
  it "trims transparent margins accurately and preserves crop offsets" do
    sprite = make_sprite_with_border(16, 12, 3, 0.8_f32, 0.2_f32, 0.1_f32)
    trimmed, bounds = Strata::Transforms::Trim.trim(sprite)

    bounds.trimmed?.should be_true
    bounds.orig_w.should eq(16)
    bounds.orig_h.should eq(12)
    bounds.margin_left.should eq(3)
    bounds.margin_top.should eq(3)
    bounds.margin_right.should eq(3)
    bounds.margin_bottom.should eq(3)
    trimmed.width.should eq(10)
    trimmed.height.should eq(6)
    trimmed.pixel(0, 0)[3].should be_close(1.0_f32, 0.001_f32)
  end

  it "resizes with crisp nearest-neighbor pixel art scaling and POT snapping" do
    tiny = Luster::Image.new(2, 2, Luster::ColorSpace::SRGB)
    tiny.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    tiny.set_pixel(1, 0, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
    tiny.set_pixel(0, 1, 0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32)
    tiny.set_pixel(1, 1, 1.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)

    scaled = Strata::Transforms::Resize.call(tiny, width: 6, height: 6, filter: "nearest", pot: true)
    scaled.width.should eq(8)
    scaled.height.should eq(8)
    # Top-left pixel should stay pure red without bilinear blending
    scaled.pixel(0, 0)[0].should be_close(1.0_f32, 0.001_f32)
    scaled.pixel(0, 0)[1].should be_close(0.0_f32, 0.001_f32)
  end

  it "packs sprites across multiple MaxRects pages with edge extrusion and emits Godot 4 .tres" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "assets", "atlases")
      FileUtils.mkdir_p(out_dir)

      inputs = [
        {"ship_idle_01", make_sprite_with_border(16, 16, 2, 0.9_f32, 0.2_f32, 0.2_f32)},
        {"ship_idle_02", make_sprite_with_border(16, 16, 2, 0.2_f32, 0.9_f32, 0.2_f32)},
        {"badge", make_sprite_with_border(14, 14, 0, 0.2_f32, 0.3_f32, 0.9_f32)},
      ]

      # Force multi-page overflow with small 30x20 page cap
      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "ui_pack",
        max_width: 30,
        max_height: 20,
        padding: 2,
        extrude: 1,
        trim: true,
        bleed: false,
        emit_json: true,
        emit_godot_atlas: true,
        emit_godot_sprite_frames: true,
        fps: 10.0,
        res_root: res_root
      )

      result = Strata::Atlas::Packer.pack(inputs, opts)
      result.page_paths.size.should be >= 2
      result.manifest.sprites.size.should eq(3)
      result.manifest_path.should_not be_nil
      File.file?(result.manifest_path.not_nil!).should be_true

      # Verify edge extrusion replicated sprite border into extrude pixel (-1, -1)
      first_entry = result.manifest.sprites.find! { |entry| entry.name == "ship_idle_01" }
      page_img = Luster.read(result.page_paths[first_entry.page], color_space: Luster::ColorSpace::SRGB)
      ex_px = page_img.pixel(first_entry.region.x - 1, first_entry.region.y - 1)
      ex_px[3].should be_close(1.0_f32, 0.01_f32)

      # Verify AtlasTexture .tres includes region and trim margin
      atlas_tres = File.read(File.join(out_dir, "ship_idle_01.tres"))
      atlas_tres.should contain("[gd_resource type=\"AtlasTexture\"")
      atlas_tres.should contain("region = Rect2(#{first_entry.region.x}, #{first_entry.region.y}, 12, 12)")
      atlas_tres.should contain("margin = Rect2(2, 2, 4, 4)")

      # Verify SpriteFrames .tres grouped ship_idle animation and default ungrouped badge
      frames_tres = File.read(File.join(out_dir, "ui_pack_frames.tres"))
      frames_tres.should contain("[gd_resource type=\"SpriteFrames\"")
      frames_tres.should contain("\"name\": &\"ship_idle\"")
      frames_tres.should contain("\"name\": &\"default\"")
      frames_tres.should contain("\"speed\": 10.0")
    end
  end

  it "clamps MaxRects POT pages to prev_or_equal_pot when max dimensions are non-POT" do
    with_temp_dir do |dir|
      out_dir = File.join(dir, "out")
      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "pot_clamp",
        max_width: 30,
        max_height: 30,
        padding: 0,
        extrude: 0,
        trim: false,
        bleed: false,
        pot: true,
        emit_json: false
      )

      fit_inputs = [
        {"a", make_sprite_with_border(10, 10, 0, 1.0_f32, 0.0_f32, 0.0_f32)},
        {"b", make_sprite_with_border(10, 10, 0, 0.0_f32, 1.0_f32, 0.0_f32)},
      ]
      res = Strata::Atlas::Packer.pack(fit_inputs, opts)
      res.manifest.pages.size.should eq(2)
      res.manifest.pages.each do |page|
        page.width.should eq(16)
        page.height.should eq(16)
      end

      expect_raises(Strata::PackError, /POT cap from 30x30/) do
        Strata::Atlas::Packer.pack(
          [{"too_big", make_sprite_with_border(20, 10, 0, 1.0_f32, 0.0_f32, 0.0_f32)}],
          opts
        )
      end
    end
  end

  it "detects duplicate sprite names and Godot .tres path collisions unless preserve_subdirs is enabled" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(out_dir)

      a = make_sprite_with_border(4, 4, 0, 1.0_f32, 0.0_f32, 0.0_f32)
      b = make_sprite_with_border(4, 4, 0, 0.0_f32, 1.0_f32, 0.0_f32)

      expect_raises(Strata::ValidationError, /Duplicate sprite name/) do
        Strata::Atlas::Packer.pack(
          [{"dup", a}, {"dup", b}],
          Strata::Atlas::PackOptions.new(output_dir: out_dir, trim: false, bleed: false)
        )
      end

      flat_opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "ui",
        trim: false,
        bleed: false,
        emit_godot_atlas: true,
        res_root: res_root
      )
      expect_raises(Strata::PackError, /AtlasTexture path collision/) do
        Strata::Atlas::Packer.pack([{"ui/btn_ok", a}, {"ui_btn/ok", b}], flat_opts)
      end

      subdir_opts = flat_opts
      subdir_opts.preserve_subdirs = true
      res = Strata::Atlas::Packer.pack([{"ui/btn_ok", a}, {"ui_btn/ok", b}], subdir_opts)
      res.resource_paths.size.should eq(2)
      File.file?(File.join(out_dir, "ui", "btn_ok.tres")).should be_true
      File.file?(File.join(out_dir, "ui_btn", "ok.tres")).should be_true

      frames_collision_opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "ui",
        trim: false,
        bleed: false,
        emit_godot_atlas: true,
        emit_godot_sprite_frames: true,
        res_root: res_root
      )
      expect_raises(Strata::PackError, /collides with SpriteFrames/) do
        Strata::Atlas::Packer.pack([{"ui_frames", a}], frames_collision_opts)
      end
    end
  end

  it "namespaces SpriteFrames animations by subdirectory and handles numeric frame names safely" do
    region = Strata::Rect.new(0, 0, 8, 8)
    entries = [
      Strata::SpriteEntry.new("hero/walk_01", 0, region, 8, 8),
      Strata::SpriteEntry.new("hero/walk_02", 0, region, 8, 8),
      Strata::SpriteEntry.new("enemy/walk_01", 0, region, 8, 8),
      Strata::SpriteEntry.new("enemy/walk_02", 0, region, 8, 8),
      Strata::SpriteEntry.new("slash/01", 0, region, 8, 8),
      Strata::SpriteEntry.new("slash/02", 0, region, 8, 8),
      Strata::SpriteEntry.new("huge_999999999999_01", 0, region, 8, 8),
      Strata::SpriteEntry.new("huge_999999999999_02", 0, region, 8, 8),
    ]

    anims = Strata::Godot::AtlasEmitter.detect_animations(entries)
    anims.keys.sort!.should eq(["enemy/walk", "hero/walk", "huge_999999999999", "slash"])
    anims["hero/walk"].map(&.name).should eq(["hero/walk_01", "hero/walk_02"])
    anims["enemy/walk"].map(&.name).should eq(["enemy/walk_01", "enemy/walk_02"])
    anims["slash"].map(&.name).should eq(["slash/01", "slash/02"])

    flat_anims = Strata::Godot::AtlasEmitter.detect_animations(entries, namespace_dirs: false)
    flat_anims["walk"].size.should eq(4)
  end

  it "forwards alpha_threshold to bleed in Resize and Packer and rejects non-2D formats" do
    with_temp_dir do |dir|
      img = Luster::Image.new(6, 6, Luster::ColorSpace::SRGB)
      # Fill entire canvas with faint fringe alpha=0.05 and black RGB
      6.times do |y|
        6.times do |x|
          img.set_pixel(x, y, 0.0_f32, 0.0_f32, 0.0_f32, 0.05_f32)
        end
      end
      # Center 2x2 solid red
      (2...4).each do |y|
        (2...4).each do |x|
          img.set_pixel(x, y, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
        end
      end

      # With alpha_threshold=0.1, Resize bleed treats alpha=0.05 as transparent and bleeds red RGB into (1, 2)
      bled = Strata::Transforms::Resize.call(img, bleed: true, bleed_radius: 1, alpha_threshold: 0.1_f32)
      bled.pixel(1, 2)[0].should be_close(1.0_f32, 0.001_f32)
      bled.pixel(1, 2)[3].should be_close(0.05_f32, 0.001_f32)

      # With trim + alpha_threshold=0.1, Packer crops away the 0.05 fringe down to 2x2
      out_dir = File.join(dir, "pack_thresh")
      res = Strata::Atlas::Packer.pack(
        [{"dot", img}],
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          trim: true,
          alpha_threshold: 0.1_f32,
          bleed: true,
          extrude: 0,
          padding: 0
        )
      )
      res.manifest.sprites[0].region.w.should eq(2)
      res.manifest.sprites[0].region.h.should eq(2)

      expect_raises(Strata::ValidationError, /Unsupported 2D output format/) do
        Strata::Atlas::Packer.pack(
          [{"dot", img}],
          Strata::Atlas::PackOptions.new(output_dir: out_dir, format: Luster::Format::HDR)
        )
      end
    end
  end

  it "packs 4x 64x64 sprites compactly into a 128x128 POT page instead of an elongated strip" do
    with_temp_dir do |dir|
      out_dir = File.join(dir, "compact_pot")
      inputs = (1..4).map do |idx|
        {"tile_#{idx}", make_sprite_with_border(64, 64, 0, idx * 0.2_f32, 0.5_f32, 0.8_f32)}
      end
      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "tiles",
        max_width: 2048,
        max_height: 2048,
        padding: 0,
        extrude: 0,
        trim: false,
        bleed: false,
        pot: true,
        compact: true
      )

      res = Strata::Atlas::Packer.pack(inputs, opts)
      res.manifest.pages.size.should eq(1)
      res.manifest.pages[0].width.should eq(128)
      res.manifest.pages[0].height.should eq(128)
    end
  end

  it "deduplicates identical trimmed sprites into a single atlas region while preserving margins" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(out_dir)

      # Same 4x4 opaque core, different outer transparent padding
      sprite_a = make_sprite_with_border(8, 8, 2, 0.9_f32, 0.4_f32, 0.1_f32)
      sprite_b = make_sprite_with_border(12, 12, 4, 0.9_f32, 0.4_f32, 0.1_f32)

      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "dedup",
        padding: 0,
        extrude: 0,
        trim: true,
        bleed: false,
        deduplicate: true,
        emit_godot_atlas: true,
        res_root: res_root
      )

      res = Strata::Atlas::Packer.pack([{"icon_a", sprite_a}, {"icon_b", sprite_b}], opts)
      res.manifest.deduplicated_count.should eq(1)
      res.manifest.pages[0].width.should eq(4)
      res.manifest.pages[0].height.should eq(4)

      entry_a = res.manifest.sprites.find! { |entry| entry.name == "icon_a" }
      entry_b = res.manifest.sprites.find! { |entry| entry.name == "icon_b" }
      entry_a.alias_of.should be_nil
      entry_b.alias_of.should eq("icon_a")
      entry_b.region.should eq(entry_a.region)
      entry_b.margin_left.should eq(4)
      entry_b.margin_top.should eq(4)

      tres_b = File.read(File.join(out_dir, "icon_b.tres"))
      tres_b.should contain("region = Rect2(0, 0, 4, 4)")
      tres_b.should contain("margin = Rect2(4, 4, 8, 8)")
    end
  end

  it "supports 90-degree rotation when allow_rotation is enabled and rejects rotation with Godot .tres" do
    with_temp_dir do |dir|
      out_dir = File.join(dir, "rot")
      tall = Luster::Image.new(4, 20, Luster::ColorSpace::SRGB)
      20.times do |y|
        4.times do |x|
          # Top pixel (y=0) is bright blue, rest is red
          if y == 0
            tall.set_pixel(x, y, 0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32)
          else
            tall.set_pixel(x, y, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
          end
        end
      end

      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "rot",
        max_width: 24,
        max_height: 8,
        padding: 0,
        extrude: 0,
        trim: false,
        bleed: false,
        allow_rotation: true
      )
      res = Strata::Atlas::Packer.pack([{"tall_bar", tall}], opts)
      entry = res.manifest.sprites[0]
      entry.rotated?.should be_true
      entry.region.w.should eq(20)
      entry.region.h.should eq(4)

      page_img = Luster.read(res.page_paths[0], color_space: Luster::ColorSpace::SRGB)
      # In 90-deg CW rotation (sx = dy, sy = sh - 1 - dx): y=0 maps to dx = sh - 1 = 19
      page_img.pixel(19, 0)[2].should be_close(1.0_f32, 0.01_f32)
      page_img.pixel(0, 0)[0].should be_close(1.0_f32, 0.01_f32)

      expect_raises(Strata::ValidationError, /allow_rotation/) do
        Strata::Atlas::Packer.pack(
          [{"tall_bar", tall}],
          Strata::Atlas::PackOptions.new(
            output_dir: out_dir,
            allow_rotation: true,
            emit_godot_atlas: true,
            res_root: dir
          )
        )
      end
    end
  end

  it "packs large batches across MaxRects heuristics without overlapping regions" do
    with_temp_dir do |dir|
      inputs = (0...120).map do |idx|
        w = 8 + (idx * 7) % 25
        h = 8 + (idx * 11) % 25
        {"s_#{idx.to_s.rjust(3, '0')}", make_sprite_with_border(w, h, 0, (idx % 5) * 0.2_f32, 0.4_f32, 0.6_f32)}
      end

      [
        Strata::Atlas::Heuristic::BSSF,
        Strata::Atlas::Heuristic::BLSF,
        Strata::Atlas::Heuristic::BAF,
        Strata::Atlas::Heuristic::Best,
      ].each do |heur|
        out_dir = File.join(dir, heur.label)
        res = Strata::Atlas::Packer.pack(
          inputs,
          Strata::Atlas::PackOptions.new(
            output_dir: out_dir,
            max_width: 256,
            max_height: 256,
            padding: 1,
            extrude: 0,
            trim: false,
            bleed: false,
            heuristic: heur,
            deduplicate: false,
            jobs: 4
          )
        )
        res.manifest.sprites.size.should eq(120)
        res.manifest.pages.each_with_index do |page, page_idx|
          rects = res.manifest.sprites.select { |entry| entry.page == page_idx }.map(&.region)
          rects.each_with_index do |rect_a, i|
            rect_a.right.should be <= page.width
            rect_a.bottom.should be <= page.height
            ((i + 1)...rects.size).each do |j|
              rect_a.intersects?(rects[j]).should be_false
            end
          end
        end
      end
    end
  end

  it "removes stale pages and .tres resources when clean_stale is enabled and runs directory pack in parallel" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "raw")
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(src_dir)
      FileUtils.mkdir_p(out_dir)

      Luster.write(File.join(src_dir, "a.png"), make_sprite_with_border(12, 12, 0, 0.9_f32, 0.1_f32, 0.1_f32))
      Luster.write(File.join(src_dir, "b.png"), make_sprite_with_border(12, 12, 0, 0.1_f32, 0.9_f32, 0.1_f32))
      Luster.write(File.join(src_dir, "c.png"), make_sprite_with_border(12, 12, 0, 0.1_f32, 0.1_f32, 0.9_f32))

      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "bag",
        max_width: 20,
        max_height: 20,
        padding: 1,
        extrude: 0,
        trim: false,
        bleed: false,
        clean_stale: true,
        emit_godot_atlas: true,
        res_root: res_root,
        jobs: 4
      )

      first = Strata::Atlas::Packer.pack_directory(src_dir, opts)
      first.page_paths.size.should eq(3)
      stale_page = first.page_paths[1]
      stale_tres = File.join(out_dir, "b.tres")
      File.file?(stale_page).should be_true
      File.file?(stale_tres).should be_true

      File.delete(File.join(src_dir, "b.png"))
      File.delete(File.join(src_dir, "c.png"))

      second = Strata::Atlas::Packer.pack_directory(src_dir, opts)
      second.page_paths.size.should eq(1)
      second.stale_files_removed.should contain(stale_page)
      second.stale_files_removed.should contain(stale_tres)
      File.file?(stale_page).should be_false
      File.file?(stale_tres).should be_false
      File.file?(File.join(out_dir, "a.tres")).should be_true
      second.manifest.files.should contain("bag_0.png")
      second.manifest.files.should contain("bag.json")
    end
  end

  it "supports PotMode::Pad / PadTopLeft, scale, add_margin, and premultiply_alpha" do
    rect_img = Luster::Image.new(10, 6, Luster::ColorSpace::SRGB)
    6.times do |y|
      10.times do |x|
        rect_img.set_pixel(x, y, 0.8_f32, 0.4_f32, 0.2_f32, 0.5_f32)
      end
    end

    padded_center = Strata::Transforms::Resize.call(rect_img, pot: true, pot_mode: Strata::Transforms::Resize::PotMode::Pad)
    padded_center.width.should eq(16)
    padded_center.height.should eq(8)
    padded_center.pixel(0, 0)[3].should be_close(0.0_f32, 0.001_f32)
    padded_center.pixel(3, 1)[0].should be_close(0.8_f32, 0.001_f32)

    padded_tl = Strata::Transforms::Resize.call(rect_img, pot: true, pot_mode: "pad_top_left")
    padded_tl.width.should eq(16)
    padded_tl.height.should eq(8)
    padded_tl.pixel(0, 0)[0].should be_close(0.8_f32, 0.001_f32)
    padded_tl.pixel(10, 0)[3].should be_close(0.0_f32, 0.001_f32)

    scaled_down = Strata::Transforms::Resize.call(rect_img, scale: 0.5, filter: "nearest")
    scaled_down.width.should eq(5)
    scaled_down.height.should eq(3)

    margined = Strata::Transforms::Resize.add_margin(rect_img, 2)
    margined.width.should eq(14)
    margined.height.should eq(10)
    margined.pixel(0, 0)[3].should be_close(0.0_f32, 0.001_f32)
    margined.pixel(2, 2)[3].should be_close(0.5_f32, 0.001_f32)

    premul = Strata::Transforms::Resize.premultiply_alpha(rect_img)
    premul.pixel(0, 0)[0].should be_close(0.4_f32, 0.001_f32)
    premul.pixel(0, 0)[1].should be_close(0.2_f32, 0.001_f32)
    premul.pixel(0, 0)[2].should be_close(0.1_f32, 0.001_f32)
    premul.pixel(0, 0)[3].should be_close(0.5_f32, 0.001_f32)
  end

  it "emits Godot filter_clip, AnimationConfig overrides, and StyleBoxTexture resources" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(out_dir)

      anim_cfg_path = File.join(dir, "anims.json")
      File.write(anim_cfg_path, <<-JSON)
        {
          "walk": {
            "fps": 24.0,
            "loop": false,
            "frame_durations": { "0": 2.5 }
          }
        }
        JSON

      configs = Strata::Godot::AtlasEmitter.load_animation_configs(anim_cfg_path)
      inputs = [
        {"walk_01", make_sprite_with_border(8, 8, 0, 0.9_f32, 0.2_f32, 0.2_f32)},
        {"walk_02", make_sprite_with_border(8, 8, 0, 0.2_f32, 0.9_f32, 0.2_f32)},
      ]
      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "hero",
        trim: false,
        bleed: false,
        emit_godot_atlas: true,
        emit_godot_sprite_frames: true,
        godot_filter_clip: true,
        animation_configs: configs,
        res_root: res_root
      )
      Strata::Atlas::Packer.pack(inputs, opts)

      atlas_tres = File.read(File.join(out_dir, "walk_01.tres"))
      atlas_tres.should contain("filter_clip = true")

      frames_tres = File.read(File.join(out_dir, "hero_frames.tres"))
      frames_tres.should contain("filter_clip = true")
      frames_tres.should contain("\"loop\": false")
      frames_tres.should contain("\"speed\": 24.0")
      frames_tres.should contain("\"duration\": 2.5")

      stylebox = Strata::Godot::AtlasEmitter.emit_style_box_texture(
        "res://atlases/panel.png",
        margin_left: 4,
        margin_top: 6,
        margin_right: 4,
        margin_bottom: 6,
        region: Strata::Rect.new(0, 0, 32, 32)
      )
      stylebox.should contain("[gd_resource type=\"StyleBoxTexture\"")
      stylebox.should contain("texture_margin_left = 4.0")
      stylebox.should contain("texture_margin_top = 6.0")
      stylebox.should contain("region_rect = Rect2(0, 0, 32, 32)")
    end
  end

  it "slices uniform grid spritesheets by tile size or columns/rows with margin, spacing, and empty skip" do
    with_temp_dir do |dir|
      # 2x2 grid of 4x4 cells with margin=1, spacing=2 -> total size = 2*1 + 2*4 + 1*2 = 12x12
      sheet = Luster::Image.new(12, 12, Luster::ColorSpace::SRGB)
      # Cell (0,0) at (1,1), Cell (1,0) at (7,1), Cell (0,1) at (1,7) — leave (1,1) empty
      [{1, 1, 1.0_f32}, {7, 1, 0.5_f32}, {1, 7, 0.2_f32}].each do |(origin_x, origin_y, red)|
        4.times do |y|
          4.times do |x|
            sheet.set_pixel(origin_x + x, origin_y + y, red, 0.3_f32, 0.4_f32, 1.0_f32)
          end
        end
      end

      tile_frames = Strata::Transforms::Slice.slice_image(
        sheet,
        Strata::Transforms::Slice::SliceOptions.new(tile_width: 4, tile_height: 4, margin: 1, spacing: 2, prefix: "hit")
      )
      tile_frames.size.should eq(3)
      tile_frames.map(&.[0]).should eq(["hit_00", "hit_01", "hit_02"])
      tile_frames[0][1].width.should eq(4)
      tile_frames[0][1].pixel(0, 0)[0].should be_close(1.0_f32, 0.001_f32)

      col_frames = Strata::Transforms::Slice.slice_image(
        sheet,
        Strata::Transforms::Slice::SliceOptions.new(columns: 2, rows: 2, margin: 1, spacing: 2, skip_empty: false)
      )
      col_frames.size.should eq(4)

      sheet_path = File.join(dir, "spark.png")
      Luster.write(sheet_path, sheet)
      out_dir = File.join(dir, "frames")
      written = Strata::Transforms::Slice.slice_file(
        sheet_path,
        out_dir,
        Strata::Transforms::Slice::SliceOptions.new(tile_width: 4, tile_height: 4, margin: 1, spacing: 2)
      )
      written.size.should eq(3)
      File.file?(File.join(out_dir, "spark_00.png")).should be_true
    end
  end

  it "tracks atlas fill_ratio and sprite_count, emits debug_overlay PNGs, and estimates 2D VRAM" do
    with_temp_dir do |dir|
      out_dir = File.join(dir, "debug_atlas")
      inputs = [
        {"a", make_sprite_with_border(8, 8, 0, 0.9_f32, 0.2_f32, 0.2_f32)},
        {"b", make_sprite_with_border(8, 8, 0, 0.2_f32, 0.9_f32, 0.2_f32)},
      ]
      res = Strata::Atlas::Packer.pack(
        inputs,
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "dbg",
          padding: 0,
          extrude: 1,
          trim: false,
          bleed: false,
          pot: true,
          debug_overlay: true
        )
      )

      res.manifest.pages[0].sprite_count.should eq(2)
      res.manifest.pages[0].used_pixels.should eq(128)
      res.manifest.pages[0].fill_ratio.should be_close(128.0 / (res.manifest.pages[0].width * res.manifest.pages[0].height), 0.001)
      res.manifest.fill_ratio.should be_close(res.manifest.pages[0].fill_ratio, 0.001)
      res.debug_paths.size.should eq(1)
      File.file?(res.debug_paths[0]).should be_true
      res.manifest.files.should contain("dbg_0_debug.png")

      dbg_img = Luster.read(res.debug_paths[0], color_space: Luster::ColorSpace::SRGB)
      # Extrude outline at (0, 0) is yellow (r=1.0, g=0.9, b=0.0)
      dbg_img.pixel(0, 0)[0].should be_close(1.0_f32, 0.02_f32)
      dbg_img.pixel(0, 0)[1].should be_close(0.9_f32, 0.02_f32)
      # Inner sprite region outline at (1, 1) is green (r=0.0, g=1.0)
      dbg_img.pixel(1, 1)[1].should be_close(1.0_f32, 0.02_f32)

      Strata.estimate_vram_bytes(64, 64).should eq(16384_i64)
      Strata.estimate_vram_bytes(64, 64, has_alpha: true, vram_format: Luster::VramFormat::BC7, mipmaps: false).should eq(4096_i64)
      Strata.estimate_vram_bytes(64, 64, has_alpha: false, vram_format: Luster::VramFormat::ETC2, mipmaps: false).should eq(2048_i64)
      Strata.estimate_vram_bytes(64, 64, has_alpha: true, vram_format: Luster::VramFormat::ASTC, mipmaps: true).should be > 4096_i64
    end
  end

  it "emits StyleBoxTexture .tres from NineSliceConfig, packs sheets directly, and packs grouped directories" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      ui_out = File.join(res_root, "ui")
      FileUtils.mkdir_p(ui_out)

      ns_path = File.join(dir, "nine_slice.json")
      File.write(ns_path, %({"panel": {"left": 3, "top": 4, "right": 5, "bottom": 6}}))
      ns_configs = Strata::Godot::AtlasEmitter.load_nine_slice_configs(ns_path)

      ns_res = Strata::Atlas::Packer.pack(
        [{"panel", make_sprite_with_border(16, 16, 0, 0.3_f32, 0.6_f32, 0.9_f32)}],
        Strata::Atlas::PackOptions.new(
          output_dir: ui_out,
          name: "ui",
          trim: false,
          bleed: false,
          nine_slice_configs: ns_configs,
          res_root: res_root
        )
      )
      sb_path = File.join(ui_out, "panel_stylebox.tres")
      ns_res.resource_paths.should contain(sb_path)
      sb_text = File.read(sb_path)
      sb_text.should contain("[gd_resource type=\"StyleBoxTexture\"")
      sb_text.should contain("texture_margin_left = 3.0")
      sb_text.should contain("texture_margin_bottom = 6.0")

      # Direct spritesheet-to-atlas packing
      sheet_path = File.join(dir, "hero_sheet.png")
      sheet = Luster::Image.new(16, 8, Luster::ColorSpace::SRGB)
      8.times do |y|
        8.times do |x|
          sheet.set_pixel(x, y, 0.9_f32, 0.2_f32, 0.2_f32, 1.0_f32)
          sheet.set_pixel(8 + x, y, 0.2_f32, 0.9_f32, 0.2_f32, 1.0_f32)
        end
      end
      Luster.write(sheet_path, sheet)

      sheet_out = File.join(res_root, "hero_atlas")
      sheet_res = Strata::Atlas::Packer.pack_sheet(
        sheet_path,
        Strata::Transforms::Slice::SliceOptions.new(columns: 2, rows: 1),
        Strata::Atlas::PackOptions.new(
          output_dir: sheet_out,
          name: "hero",
          trim: false,
          bleed: false,
          emit_godot_sprite_frames: true,
          res_root: res_root
        )
      )
      sheet_res.manifest.sprites.size.should eq(2)
      File.read(File.join(sheet_out, "hero_frames.tres")).should contain("\"name\": &\"hero_sheet\"")

      # Grouped subdirectories packing
      grouped_src = File.join(dir, "grouped_src")
      grouped_out = File.join(dir, "grouped_out")
      FileUtils.mkdir_p(File.join(grouped_src, "ui"))
      FileUtils.mkdir_p(File.join(grouped_src, "fx"))
      Luster.write(File.join(grouped_src, "ui", "btn.png"), make_sprite_with_border(8, 8, 0, 1.0_f32, 0.0_f32, 0.0_f32))
      Luster.write(File.join(grouped_src, "fx", "spark.png"), make_sprite_with_border(8, 8, 0, 0.0_f32, 1.0_f32, 0.0_f32))

      grouped_results = Strata::Atlas::Packer.pack_grouped_directories(
        grouped_src,
        Strata::Atlas::PackOptions.new(output_dir: grouped_out, trim: false, bleed: false)
      )
      grouped_results.map(&.manifest.name).sort!.should eq(["fx", "ui"])
      File.file?(File.join(grouped_out, "ui", "ui_0.png")).should be_true
      File.file?(File.join(grouped_out, "fx", "fx_0.png")).should be_true
    end
  end

  it "produces true POT dimensions with margin, bleeds padded POT borders, writes portable relative page paths, and cleans stale .import sidecars" do
    with_temp_dir do |dir|
      # 1. Cooker: pot + margin yields true POT (10x6 + margin 1 = 12x8 -> pad to 16x8) and bleeds padded border
      sprite = make_sprite_with_border(10, 6, 0, 0.9_f32, 0.2_f32, 0.1_f32)
      cooked = Strata::Cooker.cook_image(
        sprite,
        Strata::CookOptions.new(trim: false, pot: true, pot_mode: Strata::Transforms::Resize::PotMode::Pad, margin: 1, bleed: true, bleed_radius: 4)
      )
      cooked.width.should eq(16)
      cooked.height.should eq(8)
      # Corner (0, 0) was transparent padding and now carries bled RGB
      cooked.pixel(0, 0)[0].should be > 0.5_f32

      # 2. Packer: relative pages[].path portability + clean_stale deletes .import sidecars
      src_dir = File.join(dir, "src")
      out_dir = File.join(dir, "out")
      FileUtils.mkdir_p(src_dir)
      Luster.write(File.join(src_dir, "a.png"), make_sprite_with_border(8, 8, 0, 1.0_f32, 0.0_f32, 0.0_f32))
      Luster.write(File.join(src_dir, "b.png"), make_sprite_with_border(8, 8, 0, 0.0_f32, 1.0_f32, 0.0_f32))

      res2 = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(output_dir: out_dir, name: "ui", max_width: 12, max_height: 12, trim: false, bleed: false, clean_stale: true)
      )
      res2.manifest.pages.size.should eq(2)
      res2.manifest.pages[0].path.should eq("ui_0.png")
      File.write(File.join(out_dir, "ui_1.png.import"), "[remap]\nimporter=\"texture\"\n")

      # Move out_dir to another location and verify manifest check still passes cleanly
      relocated = File.join(dir, "relocated")
      FileUtils.cp_r(out_dir, relocated)
      Strata::Checker.run([relocated], Strata::Checker::Config.new(require_pot: false)).passed?.should be_true

      # Shrink back to 1 page; ui_1.png and ui_1.png.import must both be deleted
      File.delete(File.join(src_dir, "b.png"))
      res1 = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(output_dir: out_dir, name: "ui", max_width: 32, max_height: 32, trim: false, bleed: false, clean_stale: true)
      )
      res1.manifest.pages.size.should eq(1)
      File.file?(File.join(out_dir, "ui_1.png")).should be_false
      File.file?(File.join(out_dir, "ui_1.png.import")).should be_false
    end
  end

  it "quantizes PNGs via exact palette and Median-Cut + Floyd-Steinberg with valid PLTE/tRNS and WebP quality" do
    with_temp_dir do |dir|
      # 1. Exact <= 256 color image (preserving crisp pixel art colors & transparency)
      exact_img = Luster::Image.new(16, 16, Luster::ColorSpace::SRGB)
      16.times do |y|
        16.times do |x|
          if x < 4 && y < 4
            exact_img.set_pixel(x, y, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32)
          elsif (x + y).even?
            exact_img.set_pixel(x, y, 1.0_f32, 0.1_f32, 0.1_f32, 1.0_f32)
          else
            exact_img.set_pixel(x, y, 0.1_f32, 0.3_f32, 1.0_f32, 0.6_f32)
          end
        end
      end

      exact_in = File.join(dir, "exact.png")
      exact_out = File.join(dir, "exact_q.png")
      Luster.write(exact_in, exact_img)
      Strata::Cooker.cook_file(
        exact_in,
        exact_out,
        Strata::CookOptions.new(quantize_colors: 16, dither: false)
      )

      File.file?(exact_out).should be_true
      exact_raw = File.read(exact_out).to_slice
      # IHDR color type at offset 25 is 3 (Indexed-color PLTE)
      exact_raw[25].should eq(3_u8)
      roundtrip_exact = Luster.read(exact_out, color_space: Luster::ColorSpace::SRGB)
      roundtrip_exact.pixel(0, 0)[3].should be_close(0.0_f32, 0.02_f32)
      roundtrip_exact.pixel(8, 8)[0].should be_close(1.0_f32, 0.02_f32)
      roundtrip_exact.pixel(8, 9)[3].should be_close(0.6_f32, 0.02_f32)

      # 2. High-entropy multi-color texture quantized to 16 colors with Floyd-Steinberg
      grad = Luster::Image.new(64, 64, Luster::ColorSpace::SRGB)
      64.times do |y|
        64.times do |x|
          grad.set_pixel(
            x,
            y,
            ((x * 37 ^ y * 53) & 0xFF) / 255.0_f32,
            ((x * 71 + y * 29) & 0xFF) / 255.0_f32,
            ((x * 13 ^ y * 97) & 0xFF) / 255.0_f32,
            1.0_f32
          )
        end
      end
      grad_in = File.join(dir, "grad.png")
      grad_rgb = File.join(dir, "grad_rgb.png")
      grad_q = File.join(dir, "grad_q16.png")
      Luster.write(grad_in, grad)
      Strata::Cooker.cook_file(grad_in, grad_rgb, Strata::CookOptions.new)
      Strata::Cooker.cook_file(grad_in, grad_q, Strata::CookOptions.new(quantize_colors: 16, dither: true))

      File.read(grad_q).to_slice[25].should eq(3_u8)
      File.size(grad_q).should be < File.size(grad_rgb)
      Luster.read(grad_q, color_space: Luster::ColorSpace::SRGB).width.should eq(64)
    end
  end

  it "computes tight enclosing convex polygon hulls and emits Polygon2D .tscn resources" do
    with_temp_dir do |dir|
      # 32x32 diamond (covers 50% of bounding box) inside a 32x32 transparent canvas
      diamond = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
      32.times do |y|
        32.times do |x|
          dx = (x - 15.5).abs
          dy = (y - 15.5).abs
          if dx + dy <= 14.0
            diamond.set_pixel(x, y, 0.2_f32, 0.8_f32, 1.0_f32, 1.0_f32)
          end
        end
      end

      hull = Strata::Transforms::Polygon.compute_hull(diamond, max_vertices: 6)
      hull.vertices.size.should be >= 3
      hull.vertices.size.should be <= 6
      hull.saved_overdraw_ratio.should be > 0.2

      res_root = File.join(dir, "proj")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(out_dir)

      res = Strata::Atlas::Packer.pack(
        [{"gem", diamond}],
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "fx",
          res_root: res_root,
          emit_godot_polygon_mesh: true,
          polygon_max_vertices: 6,
          pivots: {"gem" => {16, 16}},
          user_data: {"gem" => "{\"role\":\"pickup\"}"},
          trim: false,
          bleed: false
        )
      )

      entry = res.manifest.sprites[0]
      entry.pivot_x.should eq(16)
      entry.pivot_y.should eq(16)
      entry.user_data.should eq("{\"role\":\"pickup\"}")
      verts = entry.polygon
      verts.should_not be_nil
      if polygon_verts = verts
        polygon_verts.size.should be <= 6
      end

      tscn_path = File.join(out_dir, "gem_polygon.tscn")
      File.file?(tscn_path).should be_true
      tscn_body = File.read(tscn_path)
      tscn_body.should contain("type=\"Polygon2D\"")
      tscn_body.should contain("PackedVector2Array(")
      tscn_body.should contain("res://atlases/fx_0.png")
    end
  end

  it "co-packs companion normal/specular maps, emits CanvasTexture .tres, and skips quantization on normal maps" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      res_root = File.join(dir, "proj")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(src_dir)
      FileUtils.mkdir_p(out_dir)

      # Diffuse hero padded inside 24x24 (center 8x8 solid red)
      diff = make_sprite_with_border(24, 24, 8, 1.0_f32, 0.2_f32, 0.1_f32)
      # Normal map matching 24x24 with distinct vector values in the center vs left border
      norm = Luster::Image.new(24, 24, Luster::ColorSpace::SRGB)
      spec = Luster::Image.new(24, 24, Luster::ColorSpace::SRGB)
      24.times do |y|
        24.times do |x|
          if x >= 8 && x < 16 && y >= 8 && y < 16
            norm.set_pixel(x, y, 0.5_f32, 0.75_f32, 1.0_f32, 1.0_f32)
            spec.set_pixel(x, y, 0.9_f32, 0.9_f32, 0.9_f32, 1.0_f32)
          else
            norm.set_pixel(x, y, 0.1_f32, 0.1_f32, 0.5_f32, 1.0_f32)
          end
        end
      end

      Luster.write(File.join(src_dir, "hero.png"), diff)
      Luster.write(File.join(src_dir, "hero_n.png"), norm)
      Luster.write(File.join(src_dir, "hero_s.png"), spec)

      res = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "chars",
          res_root: res_root,
          padding: 0,
          extrude: 0,
          trim: true,
          bleed: false,
          quantize_colors: 8,
          companion_suffixes: ["_n", "_s"],
          emit_godot_atlas: true,
          emit_godot_canvas_texture: true
        )
      )

      res.manifest.sprites.size.should eq(1)
      res.manifest.pages[0].companions.should eq({"_n" => "chars_0_n.png", "_s" => "chars_0_s.png"})
      norm_page = File.join(out_dir, "chars_0_n.png")
      spec_page = File.join(out_dir, "chars_0_s.png")
      File.file?(norm_page).should be_true
      File.file?(spec_page).should be_true

      # Diffuse and specular are indexed PNG (type 3), while normal map remains RGBA (type 6, never quantized)
      File.read(res.page_paths[0]).to_slice[25].should eq(3_u8)
      File.read(spec_page).to_slice[25].should eq(3_u8)
      File.read(norm_page).to_slice[25].should_not eq(3_u8)

      # Trimmed region aligns normal map crop cleanly with center normal vector
      norm_img = Luster.read(norm_page, color_space: Luster::ColorSpace::SRGB)
      reg = res.manifest.sprites[0].region
      reg.w.should eq(8)
      reg.h.should eq(8)
      norm_img.pixel(reg.x, reg.y)[1].should be_close(0.75_f32, 0.02_f32)

      canvas_tres = File.join(out_dir, "chars_0_canvas.tres")
      File.file?(canvas_tres).should be_true
      canvas_body = File.read(canvas_tres)
      canvas_body.should contain("type=\"CanvasTexture\"")
      canvas_body.should contain("diffuse_texture = ExtResource(\"1_diffuse\")")
      canvas_body.should contain("normal_texture = ExtResource(\"2_normal\")")
      canvas_body.should contain("specular_texture = ExtResource(\"3_specular\")")

      hero_tres = File.join(out_dir, "hero.tres")
      File.file?(hero_tres).should be_true
      File.read(hero_tres).should contain("res://atlases/chars_0_canvas.tres")
    end
  end

  it "preserves bleed RGB in Quantize when alpha == 0, rotates companion normal vectors, and rejects cook_directory stem collisions" do
    # Quantize preserves RGB on alpha == 0
    q_img = Luster::Image.new(2, 1, Luster::ColorSpace::SRGB)
    q_img.set_pixel(0, 0, 1.0_f32, 0.25_f32, 0.0_f32, 1.0_f32)
    q_img.set_pixel(1, 0, 1.0_f32, 0.25_f32, 0.0_f32, 0.0_f32)
    io = IO::Memory.new
    Strata::Transforms::Quantize.write_indexed_png(io, q_img, max_colors: 8, dither: false)
    raw = CrImage::PNG.read(IO::Memory.new(io.to_slice))
    px = raw.at(1, 0).as(CrImage::Color::NRGBA)
    px.a.should eq(0_u8)
    px.r.should eq(255_u8)

    # Blit rotated normal vector 90 deg CW: (+X east -> -Y south), (+Y north -> +X east)
    n_src = Luster::Image.new(1, 2, Luster::ColorSpace::SRGB)
    n_src.set_pixel(0, 0, 1.0_f32, 0.5_f32, 0.5_f32, 1.0_f32) # (nx=+1, ny=0)
    n_src.set_pixel(0, 1, 0.5_f32, 1.0_f32, 0.5_f32, 1.0_f32) # (nx=0, ny=+1)
    n_dst = Luster::Image.new(2, 1, Luster::ColorSpace::SRGB)
    Strata::Transforms::Blit.blit_with_extrude(n_dst, n_src, 0, 0, rotated: true, is_normal: true)
    # y=0 (x=0, y=0) rotates to (dx=1, dy=0); y=1 rotates to (dx=0, dy=0)
    n_dst.pixel(1, 0)[0].should be_close(0.5_f32, 1e-5_f32)
    n_dst.pixel(1, 0)[1].should be_close(0.0_f32, 1e-5_f32)
    n_dst.pixel(0, 0)[0].should be_close(1.0_f32, 1e-5_f32)
    n_dst.pixel(0, 0)[1].should be_close(0.5_f32, 1e-5_f32)

    # allow_rotation disallowed when emit_godot_canvas_texture is true
    with_temp_dir do |dir|
      expect_raises(Strata::ValidationError, /allow_rotation/) do
        Strata::Atlas::Packer.pack(
          [{"a", q_img}],
          Strata::Atlas::PackOptions.new(output_dir: dir, allow_rotation: true, emit_godot_canvas_texture: true)
        )
      end

      # cook_directory stem collision rejection
      src_dir = File.join(dir, "src")
      out_dir = File.join(dir, "out")
      FileUtils.mkdir_p(src_dir)
      Luster.write(File.join(src_dir, "hero.png"), q_img)
      Luster.write(File.join(src_dir, "hero.webp"), q_img)
      expect_raises(Strata::ValidationError, /collision/i) do
        Strata::Cooker.cook_directory(src_dir, out_dir, Strata::CookOptions.new(format: Luster::Format::PNG))
      end
    end
  end

  it "decodes NRGBA, Gray, and Paletted PNGs via Rgba8Image with trimming, linear-light bleed, and deduplication" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      out_dir = File.join(dir, "out")
      FileUtils.mkdir_p(src_dir)

      # 1. NRGBA PNG with 2px transparent border around a 4x4 orange square
      nrgba_img = make_sprite_with_border(8, 8, 2, 1.0_f32, 0.5_f32, 0.0_f32)
      Luster.write(File.join(src_dir, "a_nrgba.png"), nrgba_img)

      # 2. Paletted PNG matching the exact same 4x4 orange core (with 3px transparent border)
      pal_colors = [
        CrImage::Color::NRGBA.new(0_u8, 0_u8, 0_u8, 0_u8).as(CrImage::Color::Color),
        CrImage::Color::NRGBA.new(255_u8, Luster::ColorSpace.linear_to_srgb_u8(0.5_f32), 0_u8, 255_u8).as(CrImage::Color::Color),
      ]
      pal = CrImage::Color::Palette.new(pal_colors)
      pal_pix = Bytes.new(10 * 10, 0_u8)
      (3...7).each do |y|
        (3...7).each do |x|
          pal_pix[y * 10 + x] = 1_u8
        end
      end
      paletted = CrImage::Paletted.new(pal_pix, 10, CrImage.rect(0, 0, 10, 10), pal)
      File.open(File.join(src_dir, "b_paletted.png"), "wb") { |io| CrImage::PNG.write(io, paletted) }

      # 3. Grayscale PNG (8-bit Gray) with 4x4 mid-gray pixels
      gray = CrImage::Gray.new(CrImage.rect(0, 0, 4, 4))
      gray.pix.fill(180_u8)
      File.open(File.join(src_dir, "c_gray.png"), "wb") { |io| CrImage::PNG.write(io, gray) }

      # 4. NRGBA PNG with non-rectangular silhouette to exercise linear-light alpha bleed
      sil = Luster::Image.new(6, 6, Luster::ColorSpace::SRGB)
      (2...4).each do |y|
        (2...4).each do |x|
          sil.set_pixel(x, y, 0.2_f32, 0.8_f32, 0.4_f32, 1.0_f32)
        end
      end
      sil.set_pixel(1, 1, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32)
      sil.set_pixel(4, 4, 0.2_f32, 0.8_f32, 0.4_f32, 1.0_f32)
      Luster.write(File.join(src_dir, "d_bleed.png"), sil)

      res = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "mixed",
          padding: 1,
          extrude: 0,
          trim: true,
          bleed: true,
          bleed_radius: 2,
          deduplicate: true
        )
      )

      res.manifest.sprites.size.should eq(4)
      res.manifest.deduplicated_count.should eq(1)

      entry_a = res.manifest.sprites.find! { |entry| entry.name == "a_nrgba" }
      entry_b = res.manifest.sprites.find! { |entry| entry.name == "b_paletted" }
      entry_b.alias_of.should eq("a_nrgba")
      entry_b.region.should eq(entry_a.region)
      entry_b.margin_left.should eq(3)
      entry_b.margin_top.should eq(3)

      entry_c = res.manifest.sprites.find! { |entry| entry.name == "c_gray" }
      entry_d = res.manifest.sprites.find! { |entry| entry.name == "d_bleed" }
      page_img = Luster.read(res.page_paths[0], color_space: Luster::ColorSpace::SRGB)
      # Grayscale 180/255 sRGB decoded accurately
      gray_px = page_img.pixel(entry_c.region.x, entry_c.region.y)
      gray_px[0].should be_close(Luster::ColorSpace.srgb_to_linear(180.0_f32 / 255.0_f32), 0.01_f32)
      gray_px[3].should be_close(1.0_f32, 0.01_f32)

      # Top-right pixel (x=4, y=2 -> offset +2, +0 inside trimmed 3x3) of d_bleed is transparent and received bled green RGB
      bleed_px = page_img.pixel(entry_d.region.x + 2, entry_d.region.y)
      bleed_px[1].should be > 0.5_f32
      bleed_px[3].should be_close(0.0_f32, 0.01_f32)
    end
  end

  it "supports png_level presets, lossless png_auto_palette, and skips auto-palette on companion normal maps" do
    Strata::PngCompressionLevel.parse("fast").should eq(Strata::PngCompressionLevel::Fast)
    Strata::PngCompressionLevel.parse("default").should eq(Strata::PngCompressionLevel::Default)
    Strata::PngCompressionLevel.parse("best").should eq(Strata::PngCompressionLevel::Best)
    expect_raises(Strata::ValidationError, /Unsupported PNG compression level/) do
      Strata::PngCompressionLevel.parse("ultra")
    end

    with_temp_dir do |dir|
      # 1. Exact <= 256 color sprite + companion normal map
      src_dir = File.join(dir, "src")
      FileUtils.mkdir_p(src_dir)
      sprite = make_sprite_with_border(16, 16, 2, 0.9_f32, 0.3_f32, 0.1_f32)
      norm = Luster::Image.new(16, 16, Luster::ColorSpace::SRGB)
      16.times do |y|
        16.times do |x|
          norm.set_pixel(x, y, ((x * 11) % 255) / 255.0_f32, ((y * 17) % 255) / 255.0_f32, 1.0_f32, 1.0_f32)
        end
      end
      Luster.write(File.join(src_dir, "hero.png"), sprite)
      Luster.write(File.join(src_dir, "hero_n.png"), norm)

      # Pack at fast, default, and best with png_auto_palette: true
      [
        Strata::PngCompressionLevel::Fast,
        Strata::PngCompressionLevel::Default,
        Strata::PngCompressionLevel::Best,
      ].each do |lvl|
        out_dir = File.join(dir, "out_#{lvl.label}")
        res = Strata::Atlas::Packer.pack_directory(
          src_dir,
          Strata::Atlas::PackOptions.new(
            output_dir: out_dir,
            name: "chars",
            trim: true,
            bleed: false,
            png_level: lvl,
            png_auto_palette: true,
            companion_suffixes: ["_n"]
          )
        )
        # Diffuse uses indexed color type 3 (<= 256 unique colors); normal map stays non-indexed
        File.read(res.page_paths[0]).to_slice[25].should eq(3_u8)
        File.read(res.companion_paths[0]).to_slice[25].should_not eq(3_u8)
        roundtrip = Luster.read(res.page_paths[0], color_space: Luster::ColorSpace::SRGB)
        roundtrip.pixel(0, 0)[0].should be_close(0.9_f32, 0.01_f32)
      end

      # 2. > 256 unique colors falls back cleanly to non-indexed PNG even when png_auto_palette is enabled
      many_colors = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
      32.times do |y|
        32.times do |x|
          many_colors.set_pixel(x, y, (x * 8) / 255.0_f32, (y * 8) / 255.0_f32, ((x + y) * 4) / 255.0_f32, 1.0_f32)
        end
      end
      many_in = File.join(dir, "many.png")
      many_out = File.join(dir, "many_cooked.png")
      Luster.write(many_in, many_colors)
      Strata::Cooker.cook_file(
        many_in,
        many_out,
        Strata::CookOptions.new(png_level: Strata::PngCompressionLevel::Best, png_auto_palette: true)
      )
      File.read(many_out).to_slice[25].should_not eq(3_u8)
      Luster.read(many_out, color_space: Luster::ColorSpace::SRGB).width.should eq(32)
    end
  end

  it "encodes KTX2 (Zlib + optional BasisU) and DDS GPU containers with optional mipmaps" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      FileUtils.mkdir_p(src_dir)
      Luster.write(File.join(src_dir, "a.png"), make_sprite_with_border(16, 16, 0, 0.8_f32, 0.2_f32, 0.1_f32))
      Luster.write(File.join(src_dir, "b.png"), make_sprite_with_border(16, 16, 0, 0.1_f32, 0.8_f32, 0.3_f32))

      # Pure-Crystal KTX2 (Zlib supercompression + mipmaps) via CLI
      ktx_out = File.join(dir, "ktx_out")
      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      code = Strata::CLI.run([
        "pack", src_dir, "-o", ktx_out, "--name", "ui", "--format", "ktx2", "--mipmaps", "--pot", "--padding", "0", "--extrude", "0", "--no-bleed",
      ], stdout: stdout_io, stderr: stderr_io)
      stderr_io.to_s.should eq("")
      code.should eq(0)

      ktx_path = File.join(ktx_out, "ui_0.ktx2")
      File.file?(ktx_path).should be_true
      ktx_info = Luster.inspect_file(ktx_path)
      ktx_info.format.should eq(Luster::Format::KTX2)
      ktx_info.supercompression.should eq("zlib")
      ktx_info.mip_levels.should be > 1

      # Pure-Crystal DDS (+ mipmaps) via Packer
      dds_out = File.join(dir, "dds_out")
      dds_res = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: dds_out,
          name: "ui_dds",
          format: Luster::Format::DDS,
          generate_mipmaps: true,
          pot: true,
          padding: 0,
          extrude: 0,
          bleed: false
        )
      )
      dds_info = Luster.inspect_file(dds_res.page_paths[0])
      dds_info.format.should eq(Luster::Format::DDS)
      dds_info.mip_levels.should be > 1

      # BasisU KTX2 (UASTC) when external encoder is installed on PATH
      if Luster::Codec::BasisU.available?
        basisu_out = File.join(dir, "basisu_out")
        basisu_res = Strata::Atlas::Packer.pack_directory(
          src_dir,
          Strata::Atlas::PackOptions.new(
            output_dir: basisu_out,
            name: "ui_uastc",
            format: Luster::Format::KTX2,
            ktx2_mode: Luster::Ktx2Mode::Uastc,
            generate_mipmaps: true,
            pot: true,
            padding: 0,
            extrude: 0,
            bleed: false
          )
        )
        basisu_info = Luster.inspect_file(basisu_res.page_paths[0])
        basisu_info.format.should eq(Luster::Format::KTX2)
        basisu_info.mip_levels.should be > 1
        basisu_res.vram_bytes.should be < dds_res.vram_bytes
      end
    end
  end

  it "packs mixed sprites tightly with ContactPoint heuristic and 2D binary-search compaction" do
    Strata::Atlas::Heuristic.parse("cp").should eq(Strata::Atlas::Heuristic::CP)
    Strata::Atlas::Heuristic::CP.label.should eq("cp")

    with_temp_dir do |dir|
      inputs = (0...64).map do |idx|
        w = 12 + (idx * 13) % 37
        h = 12 + (idx * 17) % 33
        {"s_#{idx.to_s.rjust(2, '0')}", make_sprite_with_border(w, h, 0, (idx % 5) * 0.2_f32, 0.4_f32, 0.7_f32)}
      end

      cp_res = Strata::Atlas::Packer.pack(
        inputs,
        Strata::Atlas::PackOptions.new(
          output_dir: File.join(dir, "cp"),
          max_width: 512,
          max_height: 512,
          padding: 1,
          extrude: 0,
          trim: false,
          bleed: false,
          heuristic: Strata::Atlas::Heuristic::CP,
          deduplicate: false
        )
      )
      best_res = Strata::Atlas::Packer.pack(
        inputs,
        Strata::Atlas::PackOptions.new(
          output_dir: File.join(dir, "best"),
          max_width: 512,
          max_height: 512,
          padding: 1,
          extrude: 0,
          trim: false,
          bleed: false,
          heuristic: Strata::Atlas::Heuristic::Best,
          deduplicate: false
        )
      )

      [cp_res, best_res].each do |res|
        res.manifest.pages.size.should eq(1)
        res.manifest.sprites.size.should eq(64)
        res.manifest.fill_ratio.should be >= 0.85
        rects = res.manifest.sprites.map(&.region)
        rects.each_with_index do |rect_a, i|
          ((i + 1)...rects.size).each do |j|
            rect_a.intersects?(rects[j]).should be_false
          end
        end
      end
    end
  end

  it "weights Rgba8Image alpha bleed by neighbor alpha and inverse Euclidean distance" do
    # 3x3 image: center (1,1) is transparent; cardinal (0,1) is opaque red; diagonal (2,0) is faint blue (alpha=26)
    pix = Bytes.new(3 * 3 * 4, 0_u8)
    c_off = (1 * 3 + 0) * 4
    pix[c_off] = 255_u8
    pix[c_off + 3] = 255_u8
    d_off = (0 * 3 + 2) * 4
    pix[d_off + 2] = 255_u8
    pix[d_off + 3] = 26_u8

    bled = Strata::Atlas::Rgba8Image.new(3, 3, pix).bleed(radius: 1)
    mid = (1 * 3 + 1) * 4
    # Opaque cardinal red dominates strongly over faint diagonal blue
    bled.pixels[mid].should be > 220_u8
    bled.pixels[mid + 2].should be < 100_u8
    bled.pixels[mid + 3].should eq(0_u8)
  end

  it "quantizes gradients with Oklab K-means refinement, serpentine dithering, and multi-strategy PNG best mode" do
    with_temp_dir do |dir|
      grad = Luster::Image.new(48, 48, Luster::ColorSpace::SRGB)
      48.times do |y|
        48.times do |x|
          grad.set_pixel(
            x,
            y,
            x / 47.0_f32,
            y / 47.0_f32,
            ((x + y) / 94.0_f32),
            1.0_f32
          )
        end
      end

      grad_in = File.join(dir, "grad.png")
      grad_q16 = File.join(dir, "grad_q16.png")
      grad_best = File.join(dir, "grad_best.png")
      Luster.write(grad_in, grad)

      Strata::Cooker.cook_file(grad_in, grad_q16, Strata::CookOptions.new(quantize_colors: 16, dither: true))
      Strata::Cooker.cook_file(grad_in, grad_best, Strata::CookOptions.new(png_level: Strata::PngCompressionLevel::Best))

      File.read(grad_q16).to_slice[25].should eq(3_u8)
      q_read = Luster.read(grad_q16, color_space: Luster::ColorSpace::SRGB)
      q_read.width.should eq(48)
      q_read.pixel(47, 0)[0].should be > 0.7_f32

      best_read = Luster.read(grad_best, color_space: Luster::ColorSpace::SRGB)
      best_read.width.should eq(48)
      best_read.pixel(47, 47)[0].should be_close(1.0_f32, 0.01_f32)
    end
  end
end
