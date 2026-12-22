require "./spec_helper"

describe "Strata Cooker, Checker, Godot 2D ImportAuditor, and CLI" do
  it "cooks individual 2D sprites with trim, resize, bleed, and POT" do
    with_temp_dir do |dir|
      raw_png = File.join(dir, "icon.png")
      out_png = File.join(dir, "cooked", "icon.png")
      Luster.write(raw_png, make_sprite_with_border(20, 20, 4, 0.4_f32, 0.6_f32, 0.9_f32))

      opts = Strata::CookOptions.new(
        format: Luster::Format::PNG,
        trim: true,
        bleed: true,
        pot: true,
        max_size: 16
      )
      res = Strata::Cooker.cook_file(raw_png, out_png, opts)
      File.file?(out_png).should be_true
      res.metrics.width.should eq(16)
      res.metrics.height.should eq(16)
    end
  end

  it "audits 2D budgets and Godot 4 2D .import sidecars" do
    with_temp_dir do |dir|
      # Transparent sprite with large wasted margin + bad Godot 2D .import flags
      padded_png = File.join(dir, "badge.png")
      Luster.write(padded_png, make_sprite_with_border(32, 32, 12, 0.9_f32, 0.4_f32, 0.2_f32))
      File.write("#{padded_png}.import", <<-IMPORT)
        [remap]
        importer="texture"

        [params]
        compress/mode=2
        mipmaps/generate=true
        process/fix_alpha_border=false
        IMPORT

      # Fully opaque image with an RGBA alpha channel
      opaque_tga = File.join(dir, "card.tga")
      write_opaque_rgba_tga(opaque_tga, 24, 24)

      cfg = Strata::Checker::Config.new(
        max_size: 20,
        max_wasted_margin_ratio: 0.5,
        forbid_unused_alpha: true,
        require_lossless: true,
        target: "godot4"
      )
      report = Strata::Checker.run([dir], cfg)
      report.passed?.should be_false
      rules = report.issues.map(&.rule)
      rules.should contain("strata.max_size")
      rules.should contain("strata.max_wasted_margin_ratio")
      rules.should contain("strata.unused_alpha")
      rules.should contain("godot4.2d_mipmaps_enabled")
      rules.should contain("godot4.2d_alpha_border_disabled")
      rules.should contain("godot4.2d_lossy_compression")
    end
  end

  it "runs CLI inspect, cook, pack, and check subcommands" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "raw")
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(src_dir)
      FileUtils.mkdir_p(res_root)

      sprite_a = File.join(src_dir, "hero_01.png")
      sprite_b = File.join(src_dir, "hero_02.png")
      Luster.write(sprite_a, make_sprite_with_border(12, 12, 2, 0.8_f32, 0.2_f32, 0.2_f32))
      Luster.write(sprite_b, make_sprite_with_border(12, 12, 2, 0.2_f32, 0.8_f32, 0.2_f32))

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      Strata::CLI.run(["inspect", sprite_a, "--json"], stdout_io, stderr_io).should eq(0)
      insp = JSON.parse(stdout_io.to_s)
      insp["width"].as_i.should eq(12)

      cooked_a = File.join(dir, "cooked_a.png")
      stdout_io.clear
      Strata::CLI.run(["cook", sprite_a, "-o", cooked_a, "--trim", "--json"], stdout_io, stderr_io).should eq(0)
      JSON.parse(stdout_io.to_s)["metrics"]["width"].as_i.should eq(8)

      stdout_io.clear
      Strata::CLI.run([
        "pack", src_dir, "-o", out_dir, "--name", "hero", "--res-root", res_root, "--godot-atlas", "--godot-frames", "--json",
      ], stdout_io, stderr_io).should eq(0)
      pack_json = JSON.parse(stdout_io.to_s)
      pack_json["manifest"]["sprites"].as_a.size.should eq(2)

      stdout_io.clear
      Strata::CLI.run(["check", out_dir, "--max-size", "64", "--json"], stdout_io, stderr_io).should eq(0)
    end
  end

  it "strips unused alpha when cooking opaque 32-bit RGBA TGA to PNG and passes forbid_unused_alpha" do
    with_temp_dir do |dir|
      raw_tga = File.join(dir, "opaque.tga")
      cooked_png = File.join(dir, "opaque.png")
      write_opaque_rgba_tga(raw_tga, 16, 16)

      res = Strata::Cooker.cook_file(raw_tga, cooked_png)
      res.metrics.has_alpha_channel?.should be_false
      res.metrics.uses_transparency?.should be_false

      cfg = Strata::Checker::Config.new(forbid_unused_alpha: true)
      report = Strata::Checker.run([cooked_png], cfg)
      report.passed?.should be_true
      report.issues.should be_empty
    end
  end

  it "validates 2D formats, forwards CookOptions alpha_threshold, and supports typed Severity/Target/Filter" do
    with_temp_dir do |dir|
      raw_png = File.join(dir, "fringe.png")
      out_png = File.join(dir, "cooked.png")

      img = Luster::Image.new(6, 6, Luster::ColorSpace::SRGB)
      6.times do |y|
        6.times do |x|
          img.set_pixel(x, y, 0.0_f32, 0.0_f32, 0.0_f32, 0.05_f32)
        end
      end
      (2...4).each do |y|
        (2...4).each do |x|
          img.set_pixel(x, y, 0.2_f32, 0.8_f32, 0.4_f32, 1.0_f32)
        end
      end
      Luster.write(raw_png, img)

      opts = Strata::CookOptions.new(trim: false, bleed: true, bleed_radius: 1, alpha_threshold: 0.1_f32)
      res = Strata::Cooker.cook_file(raw_png, out_png, opts)
      res.metrics.transparent_pixels.should eq(32)

      expect_raises(Strata::ValidationError, /Unsupported 2D output format/) do
        Strata::Cooker.cook_file(raw_png, File.join(dir, "bad.hdr"), Strata::CookOptions.new(format: Luster::Format::HDR))
      end

      Strata::Transforms::Resize::Filter.parse("point").should eq(Strata::Transforms::Resize::Filter::Nearest)
      Strata::Transforms::Resize::Filter::Nearest.to_json.should eq("\"nearest\"")
      Strata.parse_target("generic").should be_nil
      Strata.parse_target("godot4").should eq(Strata::Target::Godot4)

      issue = Strata::Checker::Issue.new("a.png", "rule.x", Strata::Severity::Warning, "msg")
      JSON.parse(issue.to_json)["severity"].as_s.should eq("warning")

      parsed = Strata::Godot::ImportAuditor.parse("[params]\nmipmaps/generate=false\n")
      parsed.param("mipmaps/generate").should eq("false")
    end
  end

  it "supports Phase 1 CLI flags and rejects invalid CLI arguments cleanly" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "sprites")
      out_dir = File.join(dir, "out")
      FileUtils.mkdir_p(File.join(src_dir, "ui"))

      img = make_sprite_with_border(8, 8, 2, 0.9_f32, 0.2_f32, 0.2_f32)
      sprite_path = File.join(src_dir, "ui", "btn.png")
      Luster.write(sprite_path, img)

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      Strata::CLI.run(["inspect", sprite_path, "--alpha-threshold", "0.1", "--json"], stdout_io, stderr_io).should eq(0)

      cooked_path = File.join(dir, "cooked_btn.png")
      stdout_io.clear
      Strata::CLI.run([
        "cook", sprite_path, "-o", cooked_path, "--bleed", "--bleed-radius", "2", "--alpha-threshold", "0.05", "--json",
      ], stdout_io, stderr_io).should eq(0)

      stdout_io.clear
      Strata::CLI.run([
        "pack", src_dir, "-o", out_dir, "--name", "ui_atlas", "--quality", "80",
        "--no-bleed", "--no-json", "--alpha-threshold", "0.05", "--bleed-radius", "2",
        "--res-root", dir, "--godot-atlas", "--preserve-subdirs", "--json",
      ], stdout_io, stderr_io).should eq(0)
      File.file?(File.join(out_dir, "ui_atlas.json")).should be_false
      File.file?(File.join(out_dir, "ui", "btn.tres")).should be_true

      stdout_io.clear
      Strata::CLI.run([
        "check", sprite_path, "--max-transparent-ratio", "0.5", "--target", "generic", "--strict",
      ], stdout_io, stderr_io).should eq(2)
      stdout_io.to_s.should contain("[warning] strata.max_transparent_ratio")

      stderr_io.clear
      Strata::CLI.run(["cook", sprite_path, "-o", cooked_path, "--format", "hdr"], stdout_io, stderr_io).should eq(1)
      stderr_io.to_s.should contain("Unsupported 2D output format")

      stderr_io.clear
      Strata::CLI.run(["cook", sprite_path, "-o", cooked_path, "--quality", "not_a_number"], stdout_io, stderr_io).should eq(1)
      stderr_io.to_s.should contain("Error:")
    end
  end

  it "runs parallel Checker deterministically and supports Phase 2 CLI flags" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "packed")
      FileUtils.mkdir_p(src_dir)

      8.times do |idx|
        Luster.write(
          File.join(src_dir, "item_#{idx}.png"),
          make_sprite_with_border(10, 10, 0, (idx % 3) * 0.3_f32 + 0.1_f32, 0.5_f32, 0.7_f32)
        )
      end

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      Strata::CLI.run([
        "pack", src_dir, "-o", out_dir, "--name", "items",
        "--heuristic", "blsf", "--no-compact", "--no-deduplicate",
        "--allow-rotation", "--clean-stale", "--jobs", "4", "--json",
      ], stdout_io, stderr_io).should eq(0)
      pack_json = JSON.parse(stdout_io.to_s)
      pack_json["manifest"]["deduplicated_count"].as_i.should eq(0)
      pack_json["manifest"]["sprites"].as_a.size.should eq(8)

      stdout_io.clear
      Strata::CLI.run(["check", src_dir, "--max-size", "16", "--jobs", "4", "--json"], stdout_io, stderr_io).should eq(0)
      check_json = JSON.parse(stdout_io.to_s)
      check_json["files_checked"].as_i.should eq(8)
      check_json["passed"].as_bool.should be_true
    end
  end

  it "audits extended Godot 4 2D .import rules (normal_map, detect_3d, size_limit, premult_alpha)" do
    with_temp_dir do |dir|
      atlas_png = File.join(dir, "atlas_0.png")
      Luster.write(atlas_png, make_sprite_with_border(64, 64, 4, 0.5_f32, 0.8_f32, 0.3_f32))
      File.write("#{atlas_png}.import", <<-IMPORT)
        [remap]
        importer="texture"

        [params]
        compress/mode=0
        compress/normal_map=1
        detect_3d/compress_to=1
        mipmaps/generate=false
        process/size_limit=32
        process/premult_alpha=false
        IMPORT

      cfg = Strata::Checker::Config.new(
        target: Strata::Target::Godot4,
        is_atlas: true,
        expect_premultiplied: true
      )
      report = Strata::Checker.run([atlas_png], cfg)
      report.passed?.should be_false
      rules = report.issues.map(&.rule)
      rules.should contain("godot4.2d_normal_map_enabled")
      rules.should contain("godot4.2d_detect_3d_enabled")
      rules.should contain("godot4.2d_size_limit_downscale")
      rules.should contain("godot4.2d_premult_alpha_mismatch")

      size_issue = report.issues.find! { |issue| issue.rule == "godot4.2d_size_limit_downscale" }
      size_issue.severity.should eq(Strata::Severity::Error)
    end
  end

  it "supports batch directory cooking, Phase 3 cook/pack/check flags, and strata slice CLI" do
    with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      sub_dir = File.join(raw_dir, "icons")
      cooked_dir = File.join(dir, "cooked")
      FileUtils.mkdir_p(sub_dir)

      Luster.write(File.join(sub_dir, "badge.png"), make_sprite_with_border(12, 8, 0, 0.8_f32, 0.4_f32, 0.2_f32))

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      Strata::CLI.run([
        "cook", raw_dir, "-o", cooked_dir,
        "--scale", "0.5", "--pot", "--pot-mode", "pad", "--margin", "1",
        "--premultiply-alpha", "--jobs", "2", "--json",
      ], stdout_io, stderr_io).should eq(0)
      cooked_badge = File.join(cooked_dir, "icons", "badge.png")
      File.file?(cooked_badge).should be_true
      JSON.parse(stdout_io.to_s).as_a.size.should eq(1)

      # Slice a 2x1 sheet and pack with --godot-filter-clip & --anim-config
      sheet_path = File.join(dir, "run.png")
      Luster.write(sheet_path, make_sprite_with_border(16, 8, 0, 0.2_f32, 0.9_f32, 0.3_f32))
      sliced_dir = File.join(dir, "sliced")
      stdout_io.clear
      Strata::CLI.run([
        "slice", sheet_path, "-o", sliced_dir, "--columns", "2", "--rows", "1", "--json",
      ], stdout_io, stderr_io).should eq(0)
      JSON.parse(stdout_io.to_s)["frames"].as_a.size.should eq(2)

      anim_cfg = File.join(dir, "anims.json")
      File.write(anim_cfg, %({"run": {"fps": 18.0, "loop": false}}))
      atlas_out = File.join(dir, "atlases")
      stdout_io.clear
      Strata::CLI.run([
        "pack", sliced_dir, "-o", atlas_out, "--name", "hero",
        "--res-root", dir, "--godot-atlas", "--godot-frames",
        "--godot-filter-clip", "--anim-config", anim_cfg, "--json",
      ], stdout_io, stderr_io).should eq(0)
      File.read(File.join(atlas_out, "hero_frames.tres")).should contain("filter_clip = true")
      File.read(File.join(atlas_out, "hero_frames.tres")).should contain("\"loop\": false")
    end
  end

  it "checks extended sprite budgets and atlas manifest integrity, fill ratio, and CLI flags" do
    with_temp_dir do |dir|
      # Odd-dimension, semitransparent, and fully transparent sprites
      odd_png = File.join(dir, "odd_semi.png")
      semi_img = Luster::Image.new(5, 7, Luster::ColorSpace::SRGB)
      semi_img.set_pixel(2, 3, 1.0_f32, 0.5_f32, 0.2_f32, 0.5_f32)
      Luster.write(odd_png, semi_img)

      blank_png = File.join(dir, "blank.png")
      Luster.write(blank_png, Luster::Image.new(4, 4, Luster::ColorSpace::SRGB))

      cfg = Strata::Checker::Config.new(
        min_width: 8,
        min_height: 8,
        require_even_dimensions: true,
        forbid_fully_transparent: true,
        forbid_semitransparent: true
      )
      report = Strata::Checker.run([odd_png, blank_png], cfg)
      report.passed?.should be_false
      rules = report.issues.map(&.rule)
      rules.should contain("strata.min_width")
      rules.should contain("strata.min_height")
      rules.should contain("strata.require_even_dimensions")
      rules.should contain("strata.semitransparent_pixels")
      rules.should contain("strata.fully_transparent")

      # Atlas manifest check via CLI & library
      src_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "atlas_out")
      FileUtils.mkdir_p(src_dir)
      Luster.write(File.join(src_dir, "dot.png"), make_sprite_with_border(4, 4, 0, 1.0_f32, 0.2_f32, 0.2_f32))
      Luster.write(File.join(src_dir, "big.png"), make_sprite_with_border(18, 18, 0, 0.2_f32, 0.8_f32, 0.2_f32))

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      Strata::CLI.run([
        "pack", src_dir, "-o", out_dir, "--name", "ui",
        "--max-width", "32", "--max-height", "32", "--pot", "--debug-overlay", "--json",
      ], stdout_io, stderr_io).should eq(0)
      manifest_path = File.join(out_dir, "ui.json")
      File.file?(File.join(out_dir, "ui_0_debug.png")).should be_true

      stdout_io.clear
      Strata::CLI.run([
        "check", manifest_path, "--max-pages", "1", "--min-fill-ratio", "0.95", "--strict", "--json",
      ], stdout_io, stderr_io).should eq(2)
      manifest_report = JSON.parse(stdout_io.to_s)
      manifest_rules = manifest_report["issues"].as_a.map(&.["rule"].as_s)
      manifest_rules.should contain("strata.min_fill_ratio")

      # Missing page & out-of-bounds manifest check
      bad_manifest = Strata::Atlas::PackManifest.new(
        name: "bad",
        pages: [Strata::Atlas::PageInfo.new(0, File.join(out_dir, "missing_0.png"), 16, 16)],
        sprites: [Strata::SpriteEntry.new("oob", 0, Strata::Rect.new(10, 10, 12, 12), 12, 12)]
      )
      bad_path = File.join(out_dir, "bad.json")
      File.write(bad_path, bad_manifest.to_pretty_json)
      bad_report = Strata::Checker.check_atlas_manifest(bad_path, Strata::Checker::Config.new(max_pages: 0))
      bad_rules = bad_report.issues.map(&.rule)
      bad_rules.should contain("strata.max_pages")
      bad_rules.should contain("strata.missing_atlas_page")
      bad_rules.should contain("strata.sprite_out_of_bounds")
    end
  end

  it "supports CLI pack --nine-slice-config, --group-by-dir, and direct spritesheet packing" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      src_dir = File.join(dir, "art")
      FileUtils.mkdir_p(File.join(src_dir, "ui"))
      FileUtils.mkdir_p(File.join(src_dir, "fx"))
      FileUtils.mkdir_p(res_root)

      Luster.write(File.join(src_dir, "ui", "panel.png"), make_sprite_with_border(12, 12, 0, 0.4_f32, 0.6_f32, 0.8_f32))
      Luster.write(File.join(src_dir, "fx", "glow.png"), make_sprite_with_border(8, 8, 0, 0.9_f32, 0.8_f32, 0.2_f32))

      ns_cfg = File.join(dir, "nine_slice.json")
      File.write(ns_cfg, %({"panel": {"left": 2, "top": 2, "right": 2, "bottom": 2}}))

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      grouped_out = File.join(res_root, "atlases")
      Strata::CLI.run([
        "pack", src_dir, "-o", grouped_out, "--group-by-dir",
        "--res-root", res_root, "--nine-slice-config", ns_cfg, "--json",
      ], stdout_io, stderr_io).should eq(0)
      JSON.parse(stdout_io.to_s).as_a.size.should eq(2)
      File.file?(File.join(grouped_out, "ui", "panel_stylebox.tres")).should be_true

      sheet_path = File.join(dir, "strip.png")
      Luster.write(sheet_path, make_sprite_with_border(16, 8, 0, 0.7_f32, 0.3_f32, 0.9_f32))
      sheet_out = File.join(res_root, "strip_atlas")
      stdout_io.clear
      Strata::CLI.run([
        "pack", sheet_path, "-o", sheet_out, "--name", "strip",
        "--columns", "2", "--rows", "1", "--json",
      ], stdout_io, stderr_io).should eq(0)
      JSON.parse(stdout_io.to_s)["manifest"]["sprites"].as_a.size.should eq(2)
    end
  end

  it "flags BasisU (compress/mode=4) under require_lossless and emits lossless VP8L WebP when lossless is true" do
    with_temp_dir do |dir|
      spr_png = File.join(dir, "ui_card.png")
      Luster.write(spr_png, make_sprite_with_border(16, 16, 0, 0.3_f32, 0.6_f32, 0.9_f32))
      File.write("#{spr_png}.import", <<-IMP)
        [remap]
        importer="texture"

        [params]
        compress/mode=4
        compress/normal_map=0
        detect_3d/compress_to=0
        mipmaps/generate=false
        IMP

      report = Strata::Checker.run([spr_png], Strata::Checker::Config.new(target: Strata::Target::Godot4, require_lossless: true))
      report.issues.map(&.rule).should contain("godot4.2d_lossy_compression")

      out_webp = File.join(dir, "ui_card_lossless.webp")
      Strata::Cooker.cook_file(spr_png, out_webp, Strata::CookOptions.new(format: Luster::Format::WebP, quality: 75, lossless: true))
      Luster.inspect_file(out_webp).lossless?.should be_true
    end
  end

  it "audits --palette, --palette-alpha-threshold, --palette-tolerance, and --max-colors via CLI" do
    with_temp_dir do |dir|
      pal_path = File.join(dir, "ui.hex")
      File.write(pal_path, "#ff0000\n#0000ff\n")

      # Exact match sprite with faint AA fringe (alpha = 64 < default threshold 128)
      ok_png = File.join(dir, "ok.png")
      ok_img = Luster::Image.new(2, 1, Luster::ColorSpace::SRGB)
      ok_img.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
      ok_img.set_pixel(1, 0, 0.0_f32, 1.0_f32, 0.0_f32, 64.0_f32 / 255.0_f32)
      Luster.write(ok_png, ok_img)

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      # Default threshold 128 ignores faint green AA fringe -> pass
      Strata::CLI.run(["check", ok_png, "--palette", pal_path, "--max-colors", "2"], stdout, stderr).should eq(0)

      # Strict alpha threshold 1 catches the fringe -> exit 2 with sample hex
      stdout.clear
      Strata::CLI.run(["check", ok_png, "--palette", pal_path, "--palette-alpha-threshold", "1", "--json"], stdout, stderr).should eq(2)
      parsed = JSON.parse(stdout.to_s)
      issue = parsed["issues"].as_a.find! { |item| item["rule"].as_s == "strata.palette_mismatch" }
      issue["message"].as_s.should contain("#00ff00")

      # Near-match color passes with OKLab tolerance and fails exact/tight check
      near_png = File.join(dir, "near.png")
      near_img = Luster::Image.new(2, 1, Luster::ColorSpace::SRGB)
      near_img.set_pixel(0, 0, Luster::ColorSpace.srgb_u8_to_linear(250_u8), 0.0_f32, 0.0_f32, 1.0_f32)
      near_img.set_pixel(1, 0, 0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32)
      Luster.write(near_png, near_img)

      stdout.clear
      Strata::CLI.run(["check", near_png, "--palette", pal_path], stdout, stderr).should eq(2)
      stdout.clear
      Strata::CLI.run(["check", near_png, "--palette", pal_path, "--palette-tolerance", "0.05"], stdout, stderr).should eq(0)

      # Off-palette distant color still fails tolerant check and triggers max_colors
      bad_png = File.join(dir, "bad.png")
      bad_img = Luster::Image.new(3, 1, Luster::ColorSpace::SRGB)
      bad_img.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
      bad_img.set_pixel(1, 0, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
      bad_img.set_pixel(2, 0, 0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32)
      Luster.write(bad_png, bad_img)

      stdout.clear
      Strata::CLI.run(["check", bad_png, "--palette", pal_path, "--palette-tolerance", "0.05", "--max-colors", "2", "--json"], stdout, stderr).should eq(2)
      bad_rules = JSON.parse(stdout.to_s)["issues"].as_a.map(&.["rule"].as_s)
      bad_rules.should contain("strata.palette_mismatch")
      bad_rules.should contain("strata.max_colors")
    end
  end
end
