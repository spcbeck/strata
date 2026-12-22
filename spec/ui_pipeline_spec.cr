require "compress/zlib"
require "digest/crc32"
require "./spec_helper"

private def png_chunk(type : String, data : Bytes) : Bytes
  io = IO::Memory.new
  io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
  type_bytes = type.to_slice
  io.write(type_bytes)
  io.write(data)
  crc_buf = Bytes.new(type_bytes.size + data.size)
  type_bytes.copy_to(crc_buf)
  data.copy_to(crc_buf + type_bytes.size) unless data.empty?
  io.write_bytes(Digest::CRC32.checksum(crc_buf), IO::ByteFormat::BigEndian)
  io.to_slice
end

private def write_explicit_rgba32_png(path : String, w : Int32, h : Int32, r : UInt8 = 120_u8, g : UInt8 = 180_u8, b : UInt8 = 220_u8) : Nil
  ihdr = Bytes.new(13, 0_u8)
  IO::ByteFormat::BigEndian.encode(w.to_u32, ihdr[0, 4])
  IO::ByteFormat::BigEndian.encode(h.to_u32, ihdr[4, 4])
  ihdr[8] = 8_u8 # bit depth
  ihdr[9] = 6_u8 # TrueColorAlpha (32-bit RGBA)

  raw = IO::Memory.new
  h.times do |y|
    raw.write_byte(0_u8) # filter None
    w.times do |x|
      raw.write_byte(((r.to_i32 + x * 3) & 0xFF).to_u8)
      raw.write_byte(((g.to_i32 + y * 5) & 0xFF).to_u8)
      raw.write_byte(b)
      raw.write_byte(255_u8)
    end
  end
  compressed = IO::Memory.new
  Compress::Zlib::Writer.open(compressed, &.write(raw.to_slice))

  File.open(path, "wb") do |file|
    file.write("\x89PNG\r\n\x1a\n".to_slice)
    file.write(png_chunk("IHDR", ihdr))
    file.write(png_chunk("IDAT", compressed.to_slice))
    file.write(png_chunk("IEND", Bytes.empty))
  end
end

describe "Strata 2D UI Cooking, Validation & Incremental Atlas Pipeline" do
  it "composites frame/badge overlays with stretch, center, and cover modes" do
    with_temp_dir do |dir|
      # Base card: 16x16 solid blue
      base = Luster::Image.solid(16, 16, 0.1_f32, 0.2_f32, 0.9_f32, 1.0_f32)

      # 8x8 frame overlay: 1px opaque gold border, transparent center
      frame_ov = Luster::Image.new(8, 8, Luster::ColorSpace::SRGB)
      8.times do |y|
        8.times do |x|
          if x == 0 || y == 0 || x == 7 || y == 7
            frame_ov.set_pixel(x, y, 1.0_f32, 0.8_f32, 0.1_f32, 1.0_f32)
          end
        end
      end

      stretched = Strata::Transforms::LookDev.overlay(base, frame_ov, fit: :stretch, filter: :nearest)
      stretched.width.should eq(16)
      stretched.height.should eq(16)
      stretched.pixel(0, 0)[0].should be_close(1.0_f32, 0.01_f32)
      stretched.pixel(8, 8)[2].should be_close(0.9_f32, 0.01_f32)

      # Center mode places 8x8 badge in the center (x=4..11, y=4..11) without scaling
      centered = Strata::Transforms::LookDev.overlay(base, frame_ov, fit: :center)
      centered.pixel(0, 0)[2].should be_close(0.9_f32, 0.01_f32)
      centered.pixel(4, 4)[0].should be_close(1.0_f32, 0.01_f32)
      centered.pixel(8, 8)[2].should be_close(0.9_f32, 0.01_f32)

      # Center mode clips oversized overlay without resizing
      large_ov = Luster::Image.solid(24, 24, 0.8_f32, 0.1_f32, 0.1_f32, 0.5_f32)
      centered_large = Strata::Transforms::LookDev.overlay(base, large_ov, fit: :center)
      centered_large.width.should eq(16)
      centered_large.height.should eq(16)
      centered_large.pixel(0, 0)[0].should be > 0.35_f32
      centered_large.pixel(0, 0)[3].should be_close(1.0_f32, 0.001_f32)

      # Cover mode crops wide 32x16 overlay (left/right red, center green) onto 16x16 base
      wide_ov = Luster::Image.new(32, 16, Luster::ColorSpace::SRGB)
      16.times do |y|
        32.times do |x|
          if x < 8 || x >= 24
            wide_ov.set_pixel(x, y, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
          else
            wide_ov.set_pixel(x, y, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
          end
        end
      end
      covered = Strata::Transforms::LookDev.overlay(base, wide_ov, fit: :cover, filter: :nearest)
      covered.pixel(0, 8)[1].should be_close(1.0_f32, 0.01_f32)
      covered.pixel(0, 8)[0].should be_close(0.0_f32, 0.01_f32)

      # CLI --overlay & --overlay-fit on a directory (excludes overlay file if inside source dir)
      src_dir = File.join(dir, "cards")
      out_dir = File.join(dir, "cooked_cards")
      FileUtils.mkdir_p(src_dir)
      Luster.write(File.join(src_dir, "card_a.png"), base)
      ov_path = File.join(src_dir, "frame.png")
      Luster.write(ov_path, frame_ov)

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Strata::CLI.run([
        "cook", src_dir, "-o", out_dir,
        "--overlay", ov_path, "--overlay-fit", "center", "--json",
      ], stdout: stdout, stderr: stderr)
      stderr.to_s.should eq("")
      code.should eq(0)
      cook_results = JSON.parse(stdout.to_s).as_a
      cook_results.size.should eq(1)
      File.file?(File.join(out_dir, "frame.png")).should be_false
      cooked_card = Luster.read(File.join(out_dir, "card_a.png"), color_space: Luster::ColorSpace::SRGB)
      cooked_card.pixel(4, 4)[0].should be_close(1.0_f32, 0.02_f32)
    end
  end

  it "strips opaque alpha channels into 24-bit RGB PNG/WebP while preserving real transparency" do
    with_temp_dir do |dir|
      raw_rgba_png = File.join(dir, "opaque_32bit.png")
      write_explicit_rgba32_png(raw_rgba_png, 24, 24)
      File.read(raw_rgba_png).to_slice[25].should eq(6_u8)
      Luster.inspect_file(raw_rgba_png).has_alpha?.should be_true

      stripped_png = File.join(dir, "stripped.png")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Strata::CLI.run([
        "cook", raw_rgba_png, "-o", stripped_png, "--strip-opaque-alpha", "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      stderr.to_s.should eq("")

      File.read(stripped_png).to_slice[25].should eq(2_u8) # PNG ColorType::TrueColor (24-bit RGB)
      png_info = Luster.inspect_file(stripped_png)
      png_info.has_alpha?.should be_false
      png_info.channels.should eq(3)
      JSON.parse(stdout.to_s)["alpha_stripped"].as_bool.should be_true
      File.size(stripped_png).should be < File.size(raw_rgba_png)

      # Passes forbid_unused_alpha check
      Strata::Checker.run([stripped_png], Strata::Checker::Config.new(forbid_unused_alpha: true)).passed?.should be_true

      # WebP lossless opaque alpha stripping
      stripped_webp = File.join(dir, "stripped.webp")
      stdout.clear
      Strata::CLI.run([
        "cook", raw_rgba_png, "-o", stripped_webp,
        "--format", "webp", "--lossless", "--strip-opaque-alpha", "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      webp_info = Luster.inspect_file(stripped_webp)
      webp_info.has_alpha?.should be_false
      webp_info.channels.should eq(3)
      JSON.parse(stdout.to_s)["alpha_stripped"].as_bool.should be_true

      # Pixel RGB equality check after round-trip
      orig_img = Luster.read(raw_rgba_png, color_space: Luster::ColorSpace::SRGB)
      webp_img = Luster.read(stripped_webp, color_space: Luster::ColorSpace::SRGB)
      webp_img.pixel(5, 7)[0].should be_close(orig_img.pixel(5, 7)[0], 0.01_f32)
      webp_img.pixel(5, 7)[1].should be_close(orig_img.pixel(5, 7)[1], 0.01_f32)
      webp_img.pixel(5, 7)[2].should be_close(orig_img.pixel(5, 7)[2], 0.01_f32)

      # Sprite with actual transparency keeps alpha channel even with --strip-opaque-alpha
      trans_png = File.join(dir, "trans.png")
      trans_out_png = File.join(dir, "trans_out.png")
      trans_out_webp = File.join(dir, "trans_out.webp")
      Luster.write(trans_png, make_sprite_with_border(16, 16, 3, 0.8_f32, 0.3_f32, 0.2_f32))

      stdout.clear
      Strata::CLI.run([
        "cook", trans_png, "-o", trans_out_png, "--strip-opaque-alpha", "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      Luster.inspect_file(trans_out_png).has_alpha?.should be_true
      JSON.parse(stdout.to_s)["alpha_stripped"].as_bool.should be_false

      stdout.clear
      Strata::CLI.run([
        "cook", trans_png, "-o", trans_out_webp, "--format", "webp", "--lossless", "--strip-opaque-alpha", "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      Luster.inspect_file(trans_out_webp).has_alpha?.should be_true
      JSON.parse(stdout.to_s)["alpha_stripped"].as_bool.should be_false
    end
  end

  it "supports atomic --in-place cooking for single files and mixed-format directories" do
    with_temp_dir do |dir|
      single_png = File.join(dir, "single.png")
      write_explicit_rgba32_png(single_png, 12, 12)

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Strata::CLI.run([
        "cook", single_png, "--in-place", "--strip-opaque-alpha", "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      stderr.to_s.should eq("")
      File.read(single_png).to_slice[25].should eq(2_u8)
      JSON.parse(stdout.to_s)["alpha_stripped"].as_bool.should be_true

      # Directory with mixed PNG and WebP files preserves each file's native format
      ui_dir = File.join(dir, "ui")
      FileUtils.mkdir_p(File.join(ui_dir, "sub"))
      dir_png = File.join(ui_dir, "card.png")
      dir_webp = File.join(ui_dir, "sub", "portrait.webp")
      write_explicit_rgba32_png(dir_png, 16, 16)
      Luster.write(dir_webp, Luster::Image.solid(16, 16, 0.4_f32, 0.5_f32, 0.6_f32, 1.0_f32), format: Luster::Format::WebP)

      stdout.clear
      Strata::CLI.run([
        "cook", ui_dir, "--in-place", "--strip-opaque-alpha", "--lossless", "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s).as_a.size.should eq(2)
      Luster.inspect_file(dir_png).format.should eq(Luster::Format::PNG)
      Luster.inspect_file(dir_png).has_alpha?.should be_false
      Luster.inspect_file(dir_webp).format.should eq(Luster::Format::WebP)
      Luster.inspect_file(dir_webp).has_alpha?.should be_false

      # Rejects --in-place combined with -o
      bad_err = IO::Memory.new
      Strata::CLI.run(["cook", single_png, "--in-place", "-o", File.join(dir, "other.png")], stdout: IO::Memory.new, stderr: bad_err).should eq(1)
      bad_err.to_s.should contain("--in-place")
    end
  end

  it "validates --aspect-ratio, --exact-size, Godot detect_3d, and --config glob-rule manifests" do
    with_temp_dir do |dir|
      cards_dir = File.join(dir, "cards")
      portraits_dir = File.join(dir, "portraits")
      factions_dir = File.join(dir, "factions")
      FileUtils.mkdir_p(cards_dir)
      FileUtils.mkdir_p(portraits_dir)
      FileUtils.mkdir_p(factions_dir)

      card_ok = File.join(cards_dir, "hero_card.png")
      portrait_ok = File.join(portraits_dir, "captain.png")
      faction_ok = File.join(factions_dir, "solaris.png")
      Luster.write(card_ok, Luster::Image.solid(256, 192, 0.5_f32, 0.4_f32, 0.3_f32, 1.0_f32))
      Luster.write(portrait_ok, Luster::Image.solid(128, 128, 0.3_f32, 0.6_f32, 0.7_f32, 1.0_f32))
      Luster.write(faction_ok, make_sprite_with_border(64, 64, 4, 0.9_f32, 0.7_f32, 0.2_f32))

      # Good .import with detect_3d/compress_to=0
      File.write("#{card_ok}.import", "[remap]\nimporter=\"texture\"\n\n[params]\ncompress/mode=0\ncompress/normal_map=0\ndetect_3d/compress_to=0\nmipmaps/generate=false\n")
      # Missing detect_3d/compress_to on 2D texture .import
      File.write("#{portrait_ok}.import", "[remap]\nimporter=\"texture\"\n\n[params]\ncompress/mode=0\ncompress/normal_map=0\nmipmaps/generate=false\n")
      # Explicit detect_3d/compress_to=1 on 2D faction emblem .import
      File.write("#{faction_ok}.import", "[remap]\nimporter=\"texture\"\n\n[params]\ncompress/mode=0\ncompress/normal_map=0\ndetect_3d/compress_to=1\nmipmaps/generate=false\n")

      stdout = IO::Memory.new
      stderr = IO::Memory.new

      # Direct CLI --exact-size and --aspect-ratio
      Strata::CLI.run(["check", card_ok, "--exact-size", "256x192", "--aspect-ratio", "4:3", "--target", "godot4", "--strict", "--json"], stdout: stdout, stderr: stderr).should eq(0)
      stderr.to_s.should eq("")

      stdout.clear
      Strata::CLI.run(["check", portrait_ok, "--exact-size", "256x192", "--aspect-ratio", "4:3", "--aspect-tol", "0.01", "--json"], stdout: stdout, stderr: stderr).should eq(2)
      rules = JSON.parse(stdout.to_s)["issues"].as_a.map(&.["rule"].as_s)
      rules.should contain("strata.exact_size")
      rules.should contain("strata.aspect_ratio")

      # Missing & non-zero detect_3d/compress_to in --target godot4
      stdout.clear
      Strata::CLI.run(["check", portrait_ok, faction_ok, "--target", "godot4", "--strict", "--json"], stdout: stdout, stderr: stderr).should eq(2)
      d3d_issues = JSON.parse(stdout.to_s)["issues"].as_a
      d3d_issues.count { |issue| issue["rule"].as_s == "godot4.2d_detect_3d_enabled" }.should eq(2)

      # Fix .import files and verify --config JSON + YAML manifests pass
      good_import = "[remap]\nimporter=\"texture\"\n\n[params]\ncompress/mode=0\ncompress/normal_map=0\ndetect_3d/compress_to=0\nmipmaps/generate=false\n"
      File.write("#{portrait_ok}.import", good_import)
      File.write("#{faction_ok}.import", good_import)

      json_cfg = File.join(dir, "ui_rules.json")
      File.write(json_cfg, {
        "defaults" => {"target" => "godot4", "require_lossless" => true, "strict" => true},
        "rules"    => [
          {"glob" => "**/cards/**", "exact_size" => "256x192", "aspect_ratio" => "4:3"},
          {"glob" => "portraits/**", "aspect_ratio" => "1:1", "aspect_tol" => 0.005},
          {"glob" => "factions/*.png", "exact_size" => "64x64"},
        ],
      }.to_pretty_json)

      stdout.clear
      Strata::CLI.run(["check", dir, "--config", json_cfg, "--json"], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s)["files_checked"].as_i.should eq(3)

      # YAML manifest catches a bad-aspect portrait while passing valid cards & factions
      yaml_cfg = File.join(dir, "ui_rules.yml")
      File.write(yaml_cfg, <<-YAML)
        defaults:
          target: godot4
          require_lossless: true
        rules:
          - glob: "cards/*.png"
            exact_size: "256x192"
            aspect_ratio: "4:3"
          - glob: "portraits/**/*.png"
            aspect_ratio: "1:1"
          - glob: "factions/**"
            exact_size: "64x64"
        YAML
      bad_portrait = File.join(portraits_dir, "sub", "wide.png")
      FileUtils.mkdir_p(File.dirname(bad_portrait))
      Luster.write(bad_portrait, Luster::Image.solid(160, 100, 0.2_f32, 0.3_f32, 0.4_f32, 1.0_f32))

      stdout.clear
      Strata::CLI.run(["check", dir, "--config", yaml_cfg, "--json"], stdout: stdout, stderr: stderr).should eq(2)
      yaml_issues = JSON.parse(stdout.to_s)["issues"].as_a
      yaml_issues.size.should eq(1)
      yaml_issues[0]["rule"].as_s.should eq("strata.aspect_ratio")
      yaml_issues[0]["path"].as_s.should eq(bad_portrait)
    end
  end

  it "skips unchanged sprites and atlases with --cache DIR in strata cook and strata pack" do
    with_temp_dir do |dir|
      cache_dir = File.join(dir, ".strata-cache")
      raw_dir = File.join(dir, "raw")
      cooked_dir = File.join(dir, "cooked")
      atlas_dir = File.join(dir, "atlas")
      FileUtils.mkdir_p(raw_dir)

      sprite_a = File.join(raw_dir, "card_a.png")
      sprite_b = File.join(raw_dir, "card_b.png")
      overlay_png = File.join(dir, "border.png")
      Luster.write(sprite_a, Luster::Image.solid(16, 16, 0.8_f32, 0.2_f32, 0.2_f32, 1.0_f32))
      Luster.write(sprite_b, Luster::Image.solid(16, 16, 0.2_f32, 0.2_f32, 0.8_f32, 1.0_f32))
      Luster.write(overlay_png, make_sprite_with_border(16, 16, 1, 1.0_f32, 0.9_f32, 0.1_f32))

      stdout = IO::Memory.new
      stderr = IO::Memory.new

      # 1. Cook directory with --cache
      Strata::CLI.run([
        "cook", raw_dir, "-o", cooked_dir, "--overlay", overlay_png, "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      cook_first = JSON.parse(stdout.to_s).as_a
      cook_first.all? { |res| res["cached"].as_bool == false }.should be_true

      out_a = File.join(cooked_dir, "card_a.png")
      out_b = File.join(cooked_dir, "card_b.png")
      past_time = Time.utc(2020, 1, 1, 0, 0, 0)
      File.utime(past_time, past_time, out_a)
      File.utime(past_time, past_time, out_b)

      # Second run hits cache and leaves output mtimes untouched
      stdout.clear
      Strata::CLI.run([
        "cook", raw_dir, "-o", cooked_dir, "--overlay", overlay_png, "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      cook_second = JSON.parse(stdout.to_s).as_a
      cook_second.all? { |res| res["cached"].as_bool == true }.should be_true
      File.info(out_a).modification_time.should eq(past_time)

      # Changing one input invalidates only that file
      Luster.write(sprite_a, Luster::Image.solid(16, 16, 0.1_f32, 0.9_f32, 0.3_f32, 1.0_f32))
      stdout.clear
      Strata::CLI.run([
        "cook", raw_dir, "-o", cooked_dir, "--overlay", overlay_png, "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      cook_third = JSON.parse(stdout.to_s).as_a
      res_a = cook_third.find! { |res| res["input_path"].as_s == sprite_a }
      res_b = cook_third.find! { |res| res["input_path"].as_s == sprite_b }
      res_a["cached"].as_bool.should be_false
      res_b["cached"].as_bool.should be_true

      # Changing overlay invalidates both
      Luster.write(overlay_png, make_sprite_with_border(16, 16, 2, 0.5_f32, 0.5_f32, 1.0_f32))
      stdout.clear
      Strata::CLI.run([
        "cook", raw_dir, "-o", cooked_dir, "--overlay", overlay_png, "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s).as_a.all? { |res| res["cached"].as_bool == false }.should be_true

      # In-place cook + cache
      in_place_file = File.join(dir, "inplace.png")
      write_explicit_rgba32_png(in_place_file, 16, 16)
      stdout.clear
      Strata::CLI.run([
        "cook", in_place_file, "--in-place", "--strip-opaque-alpha", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s)["cached"].as_bool.should be_false
      File.utime(past_time, past_time, in_place_file)

      stdout.clear
      Strata::CLI.run([
        "cook", in_place_file, "--in-place", "--strip-opaque-alpha", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s)["cached"].as_bool.should be_true
      File.info(in_place_file).modification_time.should eq(past_time)

      # 2. Pack directory with --cache
      stdout.clear
      Strata::CLI.run([
        "pack", raw_dir, "-o", atlas_dir, "--name", "ui_cards",
        "--res-root", dir, "--godot-atlas", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      pack_first = JSON.parse(stdout.to_s)
      pack_first["cached"].as_bool.should be_false

      page_0 = File.join(atlas_dir, "ui_cards_0.png")
      tres_a = File.join(atlas_dir, "card_a.tres")
      File.utime(past_time, past_time, page_0)
      File.utime(past_time, past_time, tres_a)

      stdout.clear
      Strata::CLI.run([
        "pack", raw_dir, "-o", atlas_dir, "--name", "ui_cards",
        "--res-root", dir, "--godot-atlas", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      pack_second = JSON.parse(stdout.to_s)
      pack_second["cached"].as_bool.should be_true
      File.info(page_0).modification_time.should eq(past_time)
      File.info(tres_a).modification_time.should eq(past_time)

      # Deleting an emitted .tres forces cache miss and restores it
      File.delete(tres_a)
      stdout.clear
      Strata::CLI.run([
        "pack", raw_dir, "-o", atlas_dir, "--name", "ui_cards",
        "--res-root", dir, "--godot-atlas", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s)["cached"].as_bool.should be_false
      File.file?(tres_a).should be_true

      # --group-by-dir --cache skips unchanged group and rebuilds only modified group
      grouped_src = File.join(dir, "grouped_src")
      grouped_out = File.join(dir, "grouped_out")
      FileUtils.mkdir_p(File.join(grouped_src, "cards"))
      FileUtils.mkdir_p(File.join(grouped_src, "badges"))
      Luster.write(File.join(grouped_src, "cards", "c1.png"), Luster::Image.solid(12, 12, 0.7_f32, 0.2_f32, 0.2_f32, 1.0_f32))
      Luster.write(File.join(grouped_src, "badges", "b1.png"), Luster::Image.solid(12, 12, 0.2_f32, 0.7_f32, 0.2_f32, 1.0_f32))

      stdout.clear
      Strata::CLI.run([
        "pack", grouped_src, "-o", grouped_out, "--group-by-dir", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      JSON.parse(stdout.to_s).as_a.all? { |grp| grp["cached"].as_bool == false }.should be_true

      # Modify only cards/c1.png; badges stays cached while cards rebuilds
      Luster.write(File.join(grouped_src, "cards", "c1.png"), Luster::Image.solid(12, 12, 0.9_f32, 0.4_f32, 0.1_f32, 1.0_f32))
      stdout.clear
      Strata::CLI.run([
        "pack", grouped_src, "-o", grouped_out, "--group-by-dir", "--cache", cache_dir, "--json",
      ], stdout: stdout, stderr: stderr).should eq(0)
      grouped_res = JSON.parse(stdout.to_s).as_a
      cards_grp = grouped_res.find! { |grp| grp["manifest"]["name"].as_s == "cards" }
      badges_grp = grouped_res.find! { |grp| grp["manifest"]["name"].as_s == "badges" }
      cards_grp["cached"].as_bool.should be_false
      badges_grp["cached"].as_bool.should be_true
    end
  end

  it "supports strata pack --godot-atlas --format webp --lossless and emits VRAM and fill-ratio metrics" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      src_dir = File.join(dir, "ui_src")
      out_dir = File.join(res_root, "assets", "atlases")
      FileUtils.mkdir_p(src_dir)
      FileUtils.mkdir_p(out_dir)

      # Mix of transparent badge and opaque card
      badge = make_sprite_with_border(20, 20, 2, 0.9_f32, 0.3_f32, 0.1_f32)
      card = Luster::Image.solid(32, 24, 0.2_f32, 0.6_f32, 0.8_f32, 1.0_f32)
      Luster.write(File.join(src_dir, "badge.png"), badge)
      Luster.write(File.join(src_dir, "card.png"), card)

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Strata::CLI.run([
        "pack", src_dir, "-o", out_dir, "--name", "ui_webp",
        "--format", "webp", "--lossless",
        "--res-root", res_root, "--godot-atlas",
        "--trim", "--bleed", "--extrude", "1", "--padding", "2",
        "--json",
      ], stdout: stdout, stderr: stderr)
      stderr.to_s.should eq("")
      code.should eq(0)

      pack_json = JSON.parse(stdout.to_s)
      page_path = pack_json["page_paths"].as_a[0].as_s
      page_path.ends_with?(".webp").should be_true
      File.file?(page_path).should be_true

      # Verify lossless WebP pixel fidelity
      page_img = Luster.read(page_path, color_space: Luster::ColorSpace::SRGB)
      card_entry = pack_json["manifest"]["sprites"].as_a.find! { |entry| entry["name"].as_s == "card" }
      cx = card_entry["region"]["x"].as_i
      cy = card_entry["region"]["y"].as_i
      page_img.pixel(cx, cy)[0].should be_close(0.2_f32, 0.01_f32)
      page_img.pixel(cx, cy)[1].should be_close(0.6_f32, 0.01_f32)
      page_img.pixel(cx, cy)[2].should be_close(0.8_f32, 0.01_f32)
      page_img.pixel(cx, cy)[3].should be_close(1.0_f32, 0.001_f32)

      # Verify Godot 4 AtlasTexture .tres links the .webp atlas page
      card_tres = File.read(File.join(out_dir, "card.tres"))
      card_tres.should contain("[gd_resource type=\"AtlasTexture\"")
      card_tres.should contain("path=\"res://assets/atlases/ui_webp_0.webp\"")
      card_tres.should contain("region = Rect2(#{cx}, #{cy}, 32, 24)")

      # Verify per-page and aggregate VRAM & fill-ratio metrics in --json and manifest
      page_info = pack_json["manifest"]["pages"].as_a[0]
      pw = page_info["width"].as_i64
      ph = page_info["height"].as_i64
      expected_vram = pw * ph * 4_i64
      expected_file_size = File.size(page_path)

      page_info["vram_bytes"].as_i64.should eq(expected_vram)
      page_info["file_size"].as_i64.should eq(expected_file_size)
      page_info["fill_ratio"].as_f.should be > 0.0

      pack_json["vram_bytes"].as_i64.should eq(expected_vram)
      pack_json["fill_ratio"].as_f.should eq(page_info["fill_ratio"].as_f)
      pack_json["manifest"]["vram_bytes"].as_i64.should eq(expected_vram)
      pack_json["manifest"]["file_size"].as_i64.should eq(expected_file_size)
    end
  end

  it "resolves relative palette paths and applies per-glob palette and max_colors overrides in RuleManifest" do
    with_temp_dir do |dir|
      pal_dir = File.join(dir, "palettes")
      icons_dir = File.join(dir, "icons")
      bg_dir = File.join(dir, "backgrounds")
      FileUtils.mkdir_p(pal_dir)
      FileUtils.mkdir_p(icons_dir)
      FileUtils.mkdir_p(bg_dir)

      File.write(File.join(pal_dir, "hud.hex"), "#ff0000\n#ffffff\n")

      bad_icon = File.join(icons_dir, "alert.png")
      icon_img = Luster::Image.new(2, 1, Luster::ColorSpace::SRGB)
      icon_img.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
      icon_img.set_pixel(1, 0, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
      Luster.write(bad_icon, icon_img)

      bg_png = File.join(bg_dir, "sky.png")
      bg_img = Luster::Image.new(3, 1, Luster::ColorSpace::SRGB)
      bg_img.set_pixel(0, 0, 0.1_f32, 0.2_f32, 0.4_f32, 1.0_f32)
      bg_img.set_pixel(1, 0, 0.2_f32, 0.3_f32, 0.5_f32, 1.0_f32)
      bg_img.set_pixel(2, 0, 0.3_f32, 0.4_f32, 0.6_f32, 1.0_f32)
      Luster.write(bg_png, bg_img)

      rules_yml = File.join(dir, "strata_check.yml")
      File.write(rules_yml, <<-YAML)
        rules:
          - glob: "icons/*.png"
            palette: "palettes/hud.hex"
            palette_alpha_threshold: 1
            max_colors: 1
          - glob: "backgrounds/*.png"
            max_colors: 4
        YAML

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Strata::CLI.run(["check", icons_dir, bg_dir, "--config", rules_yml, "--json"], stdout, stderr).should eq(2)
      parsed = JSON.parse(stdout.to_s)
      issues = parsed["issues"].as_a
      issues.size.should eq(2)
      issues.map(&.["path"].as_s).uniq!.should eq([bad_icon])
      issues.map(&.["rule"].as_s).sort!.should eq(["strata.max_colors", "strata.palette_mismatch"])
    end
  end
end
