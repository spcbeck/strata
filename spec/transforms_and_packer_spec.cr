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
end
