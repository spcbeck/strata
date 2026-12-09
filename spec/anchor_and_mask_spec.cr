require "./spec_helper"

describe "Strata anchor metrics, R8 caster masks, lossless WebP passthrough, and atlas CLI" do
  it "keeps default atlas JSON and outputs unchanged when anchor/mask flags are false" do
    with_temp_dir do |dir|
      out_dir = File.join(dir, "default_out")
      sprite = make_sprite_with_border(8, 8, 2, 0.9_f32, 0.2_f32, 0.1_f32)

      res = Strata::Atlas::Packer.pack(
        [{"hero", sprite}],
        Strata::Atlas::PackOptions.new(output_dir: out_dir, name: "chars")
      )

      res.mask_paths.should be_empty
      res.manifest.pages[0].mask_image.should be_nil
      res.manifest.sprites[0].opaque_bounds.should be_nil
      res.manifest.sprites[0].foot_y.should be_nil
      res.manifest.sprites[0].foot_frac.should be_nil
      File.file?(File.join(out_dir, "chars_0_mask.png")).should be_false

      manifest_path = res.manifest_path
      manifest_path.should_not be_nil
      raw_json = JSON.parse(File.read(manifest_path.as(String)))
      page_json = raw_json["pages"][0].as_h
      sprite_json = raw_json["sprites"][0].as_h
      page_json.has_key?("mask_image").should be_false
      sprite_json.has_key?("opaque_bounds").should be_false
      sprite_json.has_key?("foot_y").should be_false
      sprite_json.has_key?("foot_frac").should be_false
    end
  end

  it "computes exact source-space opaque_bounds, foot_y, and foot_frac across thresholds and row filters" do
    with_temp_dir do |dir|
      # 10x12 source sprite:
      # - Rows 2..7, cols 3..6: solid body (alpha = 255 -> >= 200)
      # - Row 8, col 4: 1 stray pixel (alpha = 220 -> >= 200, ignored as foot_y when min_row_pixels = 2)
      # - Row 9, cols 3..5: soft shadow (alpha = 120 -> < 200)
      # - Row 3, col 2: boundary test pixel (alpha = 199 -> < 200)
      # - Row 3, col 7: boundary test pixel (alpha = 200 -> >= 200)
      hero = Luster::Image.new(10, 12, Luster::ColorSpace::SRGB)
      (2..7).each do |y|
        (3..6).each do |x|
          hero.set_pixel(x, y, 0.9_f32, 0.4_f32, 0.2_f32, 1.0_f32)
        end
      end
      hero.set_pixel(4, 8, 0.8_f32, 0.3_f32, 0.1_f32, 220.0_f32 / 255.0_f32)
      (3..5).each do |x|
        hero.set_pixel(x, 9, 0.0_f32, 0.0_f32, 0.0_f32, 120.0_f32 / 255.0_f32)
      end
      hero.set_pixel(2, 3, 0.5_f32, 0.5_f32, 0.5_f32, 199.0_f32 / 255.0_f32)
      hero.set_pixel(7, 3, 0.5_f32, 0.5_f32, 0.5_f32, 200.0_f32 / 255.0_f32)

      # Empty/below-threshold sprite
      faint = Luster::Image.new(6, 8, Luster::ColorSpace::SRGB)
      faint.set_pixel(2, 2, 0.0_f32, 0.0_f32, 0.0_f32, 150.0_f32 / 255.0_f32)

      # Two identical trimmed sprites with different source paddings for deduplication check
      alias_a = make_sprite_with_border(8, 8, 1, 0.2_f32, 0.7_f32, 0.9_f32)
      alias_b = make_sprite_with_border(12, 12, 3, 0.2_f32, 0.7_f32, 0.9_f32)

      out_dir = File.join(dir, "anchors")
      res = Strata::Atlas::Packer.pack(
        [{"hero", hero}, {"faint", faint}, {"alias_a", alias_a}, {"alias_b", alias_b}],
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "units",
          trim: true,
          bleed: false,
          emit_anchor_metrics: true,
          anchor_alpha_threshold: 200_u8,
          anchor_min_row_pixels: 2
        )
      )

      hero_entry = res.manifest.sprites.find! { |entry| entry.name == "hero" }
      # Opaque >= 200 spans x=3..7 (w=5), y=2..8 (h=7)
      hero_entry.opaque_bounds.should eq(Strata::Rect.new(3, 2, 5, 7))
      # Lowest row with >= 2 opaque pixels is y=7 (since row 8 only has 1 pixel)
      hero_entry.foot_y.should eq(7)
      # foot_frac = (12 - 1 - 7) / 12 = 4 / 12
      hero_entry.foot_frac.as(Float64).should be_close(4.0 / 12.0, 1e-9)

      faint_entry = res.manifest.sprites.find! { |entry| entry.name == "faint" }
      faint_entry.opaque_bounds.should eq(Strata::Rect.new(0, 0, 0, 0))
      faint_entry.foot_y.should eq(7)
      faint_entry.foot_frac.should eq(0.0)

      entry_a = res.manifest.sprites.find! { |entry| entry.name == "alias_a" }
      entry_b = res.manifest.sprites.find! { |entry| entry.name == "alias_b" }
      entry_b.alias_of.should eq("alias_a")
      entry_a.opaque_bounds.should eq(Strata::Rect.new(1, 1, 6, 6))
      entry_a.foot_y.should eq(6)
      entry_a.foot_frac.as(Float64).should be_close(1.0 / 8.0, 1e-9)
      entry_b.opaque_bounds.should eq(Strata::Rect.new(3, 3, 6, 6))
      entry_b.foot_y.should eq(8)
      entry_b.foot_frac.as(Float64).should be_close(3.0 / 12.0, 1e-9)

      # Verify JSON output matches struct fields
      json = JSON.parse(File.read(res.manifest_path.as(String)))
      hero_json = json["sprites"].as_a.find! { |item| item["name"].as_s == "hero" }
      hero_json["opaque_bounds"]["x"].as_i.should eq(3)
      hero_json["opaque_bounds"]["y"].as_i.should eq(2)
      hero_json["opaque_bounds"]["w"].as_i.should eq(5)
      hero_json["opaque_bounds"]["h"].as_i.should eq(7)
      hero_json["foot_y"].as_i.should eq(7)
      hero_json["foot_frac"].as_f.should be_close(4.0 / 12.0, 1e-9)

      # Verify anchor_min_row_pixels = 1 picks up row 8
      single_res = Strata::Atlas::Packer.pack(
        [{"hero", hero}],
        Strata::Atlas::PackOptions.new(
          output_dir: File.join(dir, "anchors_min1"),
          trim: true,
          bleed: false,
          emit_anchor_metrics: true,
          anchor_alpha_threshold: 200_u8,
          anchor_min_row_pixels: 1
        )
      )
      single_hero = single_res.manifest.sprites[0]
      single_hero.foot_y.should eq(8)
      single_hero.foot_frac.as(Float64).should be_close(3.0 / 12.0, 1e-9)

      expect_raises(Strata::ValidationError, /anchor_min_row_pixels/) do
        Strata::Atlas::Packer.pack(
          [{"hero", hero}],
          Strata::Atlas::PackOptions.new(output_dir: out_dir, anchor_min_row_pixels: 0)
        )
      end
    end
  end

  it "emits R8 grayscale shadow-caster mask PNGs matching page dimensions, rotation, extrude, and clean_stale" do
    with_temp_dir do |dir|
      out_dir = File.join(dir, "masks")

      # 8x8 sprite with 1px transparent border, 6x6 inner region:
      # - Top half (y=1..3): solid opaque (alpha = 255)
      # - Bottom half (y=4..6): soft shadow (alpha = 150)
      sprite = Luster::Image.new(8, 8, Luster::ColorSpace::SRGB)
      (1..3).each do |y|
        (1..6).each do |x|
          sprite.set_pixel(x, y, 0.9_f32, 0.2_f32, 0.2_f32, 1.0_f32)
        end
      end
      (4..6).each do |y|
        (1..6).each do |x|
          sprite.set_pixel(x, y, 0.0_f32, 0.0_f32, 0.0_f32, 150.0_f32 / 255.0_f32)
        end
      end

      res = Strata::Atlas::Packer.pack(
        [{"actor", sprite}],
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "cast",
          padding: 2,
          extrude: 1,
          trim: true,
          bleed: false,
          emit_caster_mask: true,
          caster_alpha_threshold: 200_u8
        )
      )

      res.mask_paths.size.should eq(1)
      mask_path = res.mask_paths[0]
      File.basename(mask_path).should eq("cast_0_mask.png")
      File.file?(mask_path).should be_true
      res.manifest.pages[0].mask_image.should eq("cast_0_mask.png")
      res.manifest.files.should contain("cast_0_mask.png")

      # Verify true 8-bit grayscale PNG (R8: color type 0, 1 channel, 8-bit, no alpha)
      info = Luster.inspect_file(mask_path)
      info.width.should eq(res.manifest.pages[0].width)
      info.height.should eq(res.manifest.pages[0].height)
      info.channels.should eq(1)
      info.bit_depth.should eq(8)
      info.has_alpha?.should be_false
      File.read(mask_path).to_slice[25].should eq(0_u8)

      mask_img = Luster.read(mask_path, color_space: Luster::ColorSpace::SRGB)
      reg = res.manifest.sprites[0].region
      reg.w.should eq(6)
      reg.h.should eq(6)

      # Top half of region + extruded top border = 255 -> 1.0
      mask_img.pixel(reg.x, reg.y)[0].should be_close(1.0_f32, 0.001_f32)
      mask_img.pixel(reg.x, reg.y - 1)[0].should be_close(1.0_f32, 0.001_f32)
      # Bottom half (alpha=150 < 200) + extruded bottom border = 0 -> 0.0
      mask_img.pixel(reg.x, reg.y + 3)[0].should be_close(0.0_f32, 0.001_f32)
      mask_img.pixel(reg.x, reg.y + 6)[0].should be_close(0.0_f32, 0.001_f32)

      # Multi-page + clean_stale + rotation verification
      src_dir = File.join(dir, "multi_src")
      multi_out = File.join(dir, "multi_out")
      FileUtils.mkdir_p(src_dir)

      tall_a = Luster::Image.new(4, 16, Luster::ColorSpace::SRGB)
      4.times do |x|
        tall_a.set_pixel(x, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
        (1...16).each { |y| tall_a.set_pixel(x, y, 0.0_f32, 0.0_f32, 0.0_f32, 100.0_f32 / 255.0_f32) }
      end
      tall_b = make_sprite_with_border(4, 16, 0, 0.0_f32, 1.0_f32, 0.0_f32)

      Luster.write(File.join(src_dir, "a.png"), tall_a)
      Luster.write(File.join(src_dir, "b.png"), tall_b)

      multi_opts = Strata::Atlas::PackOptions.new(
        output_dir: multi_out,
        name: "rot",
        max_width: 18,
        max_height: 6,
        padding: 0,
        extrude: 0,
        trim: false,
        bleed: false,
        allow_rotation: true,
        clean_stale: true,
        emit_caster_mask: true,
        caster_alpha_threshold: 200_u8
      )

      first = Strata::Atlas::Packer.pack_directory(src_dir, multi_opts)
      first.mask_paths.size.should eq(2)
      stale_mask = File.join(multi_out, "rot_1_mask.png")
      File.file?(stale_mask).should be_true

      # Verify rotated sprite 'a' mask matches rotated opaque row (y=0 in source -> x=15 after 90 CW)
      entry_a = first.manifest.sprites.find! { |entry| entry.name == "a" }
      entry_a.rotated?.should be_true
      rot_mask = Luster.read(first.mask_paths[entry_a.page], color_space: Luster::ColorSpace::SRGB)
      rot_mask.pixel(entry_a.region.x + 15, entry_a.region.y)[0].should be_close(1.0_f32, 0.001_f32)
      rot_mask.pixel(entry_a.region.x, entry_a.region.y)[0].should be_close(0.0_f32, 0.001_f32)

      File.delete(File.join(src_dir, "b.png"))
      second = Strata::Atlas::Packer.pack_directory(src_dir, multi_opts)
      second.mask_paths.size.should eq(1)
      second.stale_files_removed.should contain(stale_mask)
      File.file?(stale_mask).should be_false
    end
  end

  it "passes lossless and quality cleanly to WebP in Cooker and Packer alongside PNG caster masks" do
    with_temp_dir do |dir|
      grad = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
      32.times do |y|
        32.times do |x|
          grad.set_pixel(
            x,
            y,
            ((x * 17 + y * 31) & 0xFF) / 255.0_f32,
            ((x * 53 ^ y * 19) & 0xFF) / 255.0_f32,
            ((x * 29 + y * 67) & 0xFF) / 255.0_f32,
            1.0_f32
          )
        end
      end

      raw_png = File.join(dir, "grad.png")
      Luster.write(raw_png, grad)

      lossy_webp = File.join(dir, "lossy.webp")
      lossless_webp = File.join(dir, "lossless.webp")
      Strata::Cooker.cook_file(raw_png, lossy_webp, Strata::CookOptions.new(format: Luster::Format::WebP, quality: 50, lossless: false))
      Strata::Cooker.cook_file(raw_png, lossless_webp, Strata::CookOptions.new(format: Luster::Format::WebP, quality: 50, lossless: true))

      File.file?(lossy_webp).should be_true
      File.file?(lossless_webp).should be_true
      Luster.inspect_file(lossless_webp).format.should eq(Luster::Format::WebP)
      # Lossless forces exact round-trip pixels
      rt = Luster.read(lossless_webp, color_space: Luster::ColorSpace::SRGB)
      rt.pixel(7, 11)[0].should be_close(grad.pixel(7, 11)[0], 0.005_f32)
      rt.pixel(7, 11)[1].should be_close(grad.pixel(7, 11)[1], 0.005_f32)

      out_dir = File.join(dir, "webp_atlas")
      res = Strata::Atlas::Packer.pack(
        [{"grad", grad}],
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "wb",
          format: Luster::Format::WebP,
          quality: 75,
          lossless: true,
          trim: false,
          bleed: false,
          emit_anchor_metrics: true,
          emit_caster_mask: true
        )
      )
      File.extname(res.page_paths[0]).should eq(".webp")
      File.basename(res.mask_paths[0]).should eq("wb_0_mask.png")
      File.file?(res.mask_paths[0]).should be_true
    end
  end

  it "exposes anchor, mask, and lossless flags via strata atlas and strata pack CLI" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "sprites")
      out_dir = File.join(dir, "atlas_out")
      FileUtils.mkdir_p(src_dir)

      hero = Luster::Image.new(10, 10, Luster::ColorSpace::SRGB)
      (2..6).each do |y|
        (2..7).each do |x|
          hero.set_pixel(x, y, 0.8_f32, 0.3_f32, 0.2_f32, 1.0_f32)
        end
      end
      hero.set_pixel(4, 7, 0.8_f32, 0.3_f32, 0.2_f32, 1.0_f32)
      hero.set_pixel(5, 8, 0.0_f32, 0.0_f32, 0.0_f32, 180.0_f32 / 255.0_f32)
      Luster.write(File.join(src_dir, "hero.png"), hero)

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      Strata::CLI.run([
        "atlas", src_dir, "-o", out_dir, "--name", "game",
        "--emit-anchor-metrics", "--anchor-alpha-threshold", "200", "--anchor-min-row-pixels", "2",
        "--emit-caster-mask", "--caster-alpha-threshold", "200",
        "--format", "webp", "--quality", "85", "--lossless", "--json",
      ], stdout_io, stderr_io).should eq(0)

      out_json = JSON.parse(stdout_io.to_s)
      out_json["manifest"]["pages"][0]["mask_image"].as_s.should eq("game_0_mask.png")
      sprite_json = out_json["manifest"]["sprites"][0]
      sprite_json["foot_y"].as_i.should eq(6)
      sprite_json["foot_frac"].as_f.should be_close(3.0 / 10.0, 1e-9)
      sprite_json["opaque_bounds"]["h"].as_i.should eq(6)
      File.file?(File.join(out_dir, "game_0.webp")).should be_true
      File.file?(File.join(out_dir, "game_0_mask.png")).should be_true

      # Also verify cook --lossless and invalid threshold validation
      cooked_webp = File.join(dir, "cooked.webp")
      stdout_io.clear
      Strata::CLI.run([
        "cook", File.join(src_dir, "hero.png"), "-o", cooked_webp, "--format", "webp", "--lossless", "--json",
      ], stdout_io, stderr_io).should eq(0)
      File.file?(cooked_webp).should be_true

      stderr_io.clear
      Strata::CLI.run([
        "atlas", src_dir, "-o", out_dir, "--anchor-alpha-threshold", "300",
      ], stdout_io, stderr_io).should eq(1)
      stderr_io.to_s.should contain("must be between 0 and 255")

      stderr_io.clear
      Strata::CLI.run([
        "pack", src_dir, "-o", out_dir, "--caster-alpha-threshold", "-1",
      ], stdout_io, stderr_io).should eq(1)
      stderr_io.to_s.should contain("must be between 0 and 255")
    end
  end
end
