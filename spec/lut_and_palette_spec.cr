require "./spec_helper"

private def identity_cube_2x2x2 : String
  <<-CUBE
    TITLE "Identity 2"
    LUT_3D_SIZE 2
    0.0 0.0 0.0
    1.0 0.0 0.0
    0.0 1.0 0.0
    1.0 1.0 0.0
    0.0 0.0 1.0
    1.0 0.0 1.0
    0.0 1.0 1.0
    1.0 1.0 1.0
    CUBE
end

private def red_tint_cube_2x2x2 : String
  # Maps every input to pure red in the upper corner, boosting red and zeroing blue.
  <<-CUBE
    TITLE "Warm Shift"
    # Comment line
    LUT_3D_SIZE 2
    DOMAIN_MIN 0.0 0.0 0.0
    DOMAIN_MAX 1.0 1.0 1.0
    0.0 0.0 0.0
    1.0 0.0 0.0
    0.2 0.8 0.0
    1.0 0.8 0.0
    0.1 0.0 0.2
    1.0 0.0 0.2
    0.2 0.8 0.2
    1.0 0.8 0.2
    CUBE
end

private def invert_cube_2x2x2 : String
  <<-CUBE
    TITLE "Invert"
    LUT_3D_SIZE 2
    1.0 1.0 1.0
    0.0 1.0 1.0
    1.0 0.0 1.0
    0.0 0.0 1.0
    1.0 1.0 0.0
    0.0 1.0 0.0
    1.0 0.0 0.0
    0.0 0.0 0.0
    CUBE
end

describe Strata::Codec::CubeLut do
  it "parses identity and tinted .cube LUTs and rejects malformed inputs" do
    id_lut = Strata::Codec::CubeLut.parse(identity_cube_2x2x2)
    id_lut.title.should eq("Identity 2")
    id_lut.size.should eq(2)
    sample = id_lut.sample_trilinear(0.25, 0.5, 0.75)
    sample[0].should be_close(0.25, 1e-6)
    sample[1].should be_close(0.5, 1e-6)
    sample[2].should be_close(0.75, 1e-6)

    expect_raises(Strata::ValidationError) do
      Strata::Codec::CubeLut.parse("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n")
    end
    expect_raises(Strata::ValidationError) do
      Strata::Codec::CubeLut.parse("LUT_3D_SIZE 2\n0 0 0\n")
    end
    expect_raises(Strata::ValidationError) do
      Strata::Codec::CubeLut.load_file("/nonexistent/path/missing.cube")
    end
    expect_raises(Strata::ValidationError) do
      Strata::Codec::CubeLut.validate_strength!(1.5)
    end
  end

  it "applies LUTs in srgb vs linear space, respects partial strength, and preserves alpha == 0 RGB" do
    # Input mid-gray pixel sRGB(128,128,128) => linear ~0.2159; opaque + transparent bleed pixel
    img = Luster::Image.new(2, 1, Luster::ColorSpace::SRGB)
    mid_lin = Luster::ColorSpace.srgb_u8_to_linear(128_u8)
    img.set_pixel(0, 0, mid_lin, mid_lin, mid_lin, 1.0_f32)
    img.set_pixel(1, 0, 0.9_f32, 0.1_f32, 0.2_f32, 0.0_f32)

    inv = Strata::Codec::CubeLut.parse(invert_cube_2x2x2)
    srgb_graded = Strata::Codec::CubeLut.apply_image(img, inv, strength: 1.0, space: Strata::Codec::CubeLut::ColorSpace::SRGB)
    lin_graded = Strata::Codec::CubeLut.apply_image(img, inv, strength: 1.0, space: Strata::Codec::CubeLut::ColorSpace::Linear)

    # In sRGB space: 1 - 0.502 = 0.498 => linear ~0.212. In linear space: 1 - 0.216 = 0.784.
    srgb_graded.pixel(0, 0)[0].should be_close(mid_lin, 0.02_f32)
    lin_graded.pixel(0, 0)[0].should be_close(1.0_f32 - mid_lin, 0.02_f32)

    # Partial strength blends halfway in linear light.
    half = Strata::Codec::CubeLut.apply_image(img, inv, strength: 0.5, space: Strata::Codec::CubeLut::ColorSpace::Linear)
    half.pixel(0, 0)[0].should be_close(0.5_f32, 0.01_f32)

    # Transparent pixel RGB is untouched (preserves alpha bleed).
    lin_graded.pixel(1, 0)[0].should be_close(0.9_f32, 1e-5_f32)
    lin_graded.pixel(1, 0)[3].should eq(0.0_f32)

    # Rgba8 path matches and skips alpha == 0 pixels.
    rgba = Strata::Atlas::Rgba8Image.new(2, 1, Bytes[128_u8, 128_u8, 128_u8, 255_u8, 200_u8, 10_u8, 20_u8, 0_u8])
    rgba_srgb = Strata::Codec::CubeLut.apply_rgba8(rgba, inv, strength: 1.0, space: Strata::Codec::CubeLut::ColorSpace::SRGB)
    rgba_lin = Strata::Codec::CubeLut.apply_rgba8(rgba, inv, strength: 1.0, space: Strata::Codec::CubeLut::ColorSpace::Linear)
    rgba_srgb.pixels[0].should be_close(127_u8, 2)
    rgba_lin.pixels[0].should be > 210_u8
    rgba_lin.pixels[4].should eq(200_u8)
    rgba_lin.pixels[7].should eq(0_u8)
  end

  it "invalidates Cooker cache when .cube file changes and skips normal companions in Packer" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      out_dir = File.join(dir, "out")
      cache_dir = File.join(dir, "cache")
      Dir.mkdir_p(src_dir)

      lut_path = File.join(dir, "grade.cube")
      File.write(lut_path, identity_cube_2x2x2)

      sprite = Luster::Image.new(8, 8, Luster::ColorSpace::SRGB)
      norm = Luster::Image.new(8, 8, Luster::ColorSpace::Linear)
      8.times do |y|
        8.times do |x|
          sprite.set_pixel(x, y, 0.2_f32, 0.2_f32, 0.9_f32, 1.0_f32)
          norm.set_pixel(x, y, 0.5_f32, 0.5_f32, 1.0_f32, 1.0_f32)
        end
      end
      sprite_path = File.join(src_dir, "hero.png")
      Luster.write(sprite_path, sprite)
      Luster.write(File.join(src_dir, "hero_n.png"), norm)

      cooked_out = File.join(out_dir, "hero.png")
      opts = Strata::CookOptions.new(lut_path: lut_path, lut_strength: 1.0, lut_space: "srgb", cache_dir: cache_dir)
      r1 = Strata::Cooker.cook_file(sprite_path, cooked_out, opts)
      r1.cached?.should be_false
      r2 = Strata::Cooker.cook_file(sprite_path, cooked_out, opts)
      r2.cached?.should be_true

      # Modifying the .cube file contents invalidates cache and shifts colors.
      File.write(lut_path, red_tint_cube_2x2x2)
      r3 = Strata::Cooker.cook_file(sprite_path, cooked_out, opts)
      r3.cached?.should be_false
      graded_px = Luster.read(cooked_out, color_space: Luster::ColorSpace::SRGB).pixel(0, 0)
      graded_px[2].should be < 0.2_f32

      # Packer grades diffuse page and leaves _n companion untouched.
      pack_out = File.join(dir, "packed")
      pack_res = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: pack_out,
          name: "chars",
          companion_suffixes: ["_n"],
          lut_path: lut_path,
          lut_strength: 1.0,
          lut_space: "srgb",
          bleed: false,
          extrude: 0
        )
      )
      diff_px = Luster.read(pack_res.page_paths[0], color_space: Luster::ColorSpace::SRGB).pixel(0, 0)
      diff_px[2].should be < 0.2_f32
      norm_px = Luster.read(File.join(pack_out, "chars_0_n.png"), color_space: Luster::ColorSpace::Linear).pixel(0, 0)
      norm_px[0].should be_close(0.5_f32, 0.01_f32)
      norm_px[2].should be_close(1.0_f32, 0.01_f32)

      # CLI smoke tests for cook, pack, and tileset --lut.
      ts_out = File.join(dir, "tiles")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Strata::CLI.run(
        ["tileset", sprite_path, "-o", ts_out, "--tile-width", "4", "--tile-height", "4", "--lut", lut_path, "--lut-strength", "1.0", "--lut-space", "srgb"],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      ts_px = Luster.read(File.join(ts_out, "hero.png"), color_space: Luster::ColorSpace::SRGB).pixel(2, 2)
      ts_px[2].should be < 0.2_f32
    end
  end
end

describe Strata::Codec::Palette do
  it "loads .hex, .gpl, .pal, .json, and .png palettes and rejects invalid files" do
    with_temp_dir do |dir|
      hex_path = File.join(dir, "test.hex")
      File.write(hex_path, "# comment line\n// another comment\n#000000\nff0000\n#0f0\n#0000ff80\n#000000\n")
      hex_pal = Strata::Codec::Palette.load_file(hex_path)
      hex_pal.size.should eq(4)
      hex_pal.contains_rgb?(255_u8, 0_u8, 0_u8).should be_true
      hex_pal.contains_rgb?(0_u8, 255_u8, 0_u8).should be_true
      hex_pal.contains_rgb?(0_u8, 0_u8, 255_u8).should be_true
      hex_pal.contains_rgb?(12_u8, 34_u8, 56_u8).should be_false

      gpl_path = File.join(dir, "test.gpl")
      File.write(gpl_path, "GIMP Palette\nName: Demo\nColumns: 2\n# header comment\n10 20 30\tDark\n240 230 220 Light\n")
      gpl_pal = Strata::Codec::Palette.load_file(gpl_path)
      gpl_pal.size.should eq(2)
      gpl_pal.contains_rgb?(10_u8, 20_u8, 30_u8).should be_true

      jasc_path = File.join(dir, "test.pal")
      File.write(jasc_path, "JASC-PAL\n0100\n2\n0 0 0\n255 128 0\n")
      jasc_pal = Strata::Codec::Palette.load_file(jasc_path)
      jasc_pal.size.should eq(2)
      jasc_pal.contains_rgb?(255_u8, 128_u8, 0_u8).should be_true

      json_path = File.join(dir, "test.json")
      File.write(json_path, %(["#112233", "#ddeeff", "#112233"]))
      json_pal = Strata::Codec::Palette.load_file(json_path)
      json_pal.size.should eq(2)
      json_pal.contains_rgb?(0x11_u8, 0x22_u8, 0x33_u8).should be_true

      png_path = File.join(dir, "test.png")
      pal_img = Luster::Image.new(3, 1, Luster::ColorSpace::SRGB)
      pal_img.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
      pal_img.set_pixel(1, 0, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
      pal_img.set_pixel(2, 0, 0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32) # transparent ignored
      Luster.write(png_path, pal_img)
      png_pal = Strata::Codec::Palette.load_file(png_path)
      png_pal.size.should eq(2)

      bad_path = File.join(dir, "bad.txt")
      File.write(bad_path, "#000000\n")
      expect_raises(Strata::ValidationError) { Strata::Codec::Palette.load_file(bad_path) }
      expect_raises(Strata::ValidationError) { Strata::Codec::Palette.parse_gpl("Not a GPL\n0 0 0\n") }
      expect_raises(Strata::ValidationError) { Strata::Codec::Palette.parse_jasc_pal("JASC-PAL\n0100\n3\n0 0 0\n") }
    end
  end

  it "remaps fixed palettes with none, floyd-steinberg, and bayer dithering while preserving alpha and bleed RGB" do
    bw = Strata::Codec::Palette.parse_hex("#000000\n#ffffff\n")
    w = 16
    h = 8
    rgba = Bytes.new(w * h * 4, 255_u8)
    h.times do |y|
      w.times do |x|
        off = (y * w + x) * 4
        if x == 0 && y == 0
          # Bleed pixel: alpha == 0 with bright red RGB
          rgba[off] = 255_u8
          rgba[off + 1] = 10_u8
          rgba[off + 2] = 20_u8
          rgba[off + 3] = 0_u8
        elsif x == 1 && y == 0
          # Semi-transparent edge pixel
          rgba[off] = 200_u8
          rgba[off + 1] = 200_u8
          rgba[off + 2] = 200_u8
          rgba[off + 3] = 123_u8
        else
          # Smooth mid-gray gradient so dithering differs visibly from nearest
          val = (96 + ((x * 64) // w)).to_u8
          rgba[off] = val
          rgba[off + 1] = val
          rgba[off + 2] = val
          rgba[off + 3] = 255_u8
        end
      end
    end

    none_out = Strata::Transforms::Quantize.remap_rgba8_to_palette(rgba, w, h, bw, dither_mode: :none)
    fs_out = Strata::Transforms::Quantize.remap_rgba8_to_palette(rgba, w, h, bw, dither_mode: :floyd_steinberg)
    b2_out = Strata::Transforms::Quantize.remap_rgba8_to_palette(rgba, w, h, bw, dither_mode: :bayer2, dither_strength: 1.0)
    b4_out = Strata::Transforms::Quantize.remap_rgba8_to_palette(rgba, w, h, bw, dither_mode: :bayer4, dither_strength: 1.0)
    b8_out = Strata::Transforms::Quantize.remap_rgba8_to_palette(rgba, w, h, bw, dither_mode: :bayer8, dither_strength: 1.0)

    [none_out, fs_out, b2_out, b4_out, b8_out].each do |buf|
      # Bleed RGB preserved on alpha == 0
      buf[0].should eq(255_u8)
      buf[1].should eq(10_u8)
      buf[2].should eq(20_u8)
      buf[3].should eq(0_u8)
      # Original alpha preserved on semi-transparent pixel
      buf[7].should eq(123_u8)
      # Every visible pixel strictly belongs to palette
      (w * h).times do |idx|
        off = idx * 4
        next if buf[off + 3] == 0_u8
        bw.contains_rgb?(buf[off], buf[off + 1], buf[off + 2]).should be_true
      end
    end

    b4_out.should_not eq(none_out)
    fs_out.should_not eq(none_out)
    # Bayer dithering is deterministic
    b4_repeat = Strata::Transforms::Quantize.remap_rgba8_to_palette(rgba, w, h, bw, dither_mode: :bayer4, dither_strength: 1.0)
    b4_repeat.should eq(b4_out)

    # Adaptive quantization supports ordered Bayer dithering too.
    paletted = Strata::Transforms::Quantize.quantize_rgba8_to_paletted(
      rgba,
      w,
      h,
      max_colors: 2,
      dither_mode: Strata::Transforms::Quantize::DitherMode::Bayer4,
      dither_strength: 1.0
    )
    paletted.palette.size.should be <= 2
  end

  it "integrates --palette and --dither across cook, pack, tileset, indexed PNG, WebP, and cache" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      Dir.mkdir_p(src_dir)
      pal_path = File.join(dir, "retro.hex")
      File.write(pal_path, "#000000\n#ff0000\n#ffffff\n")

      # Gradient sprite + flat normal companion
      sprite = Luster::Image.new(16, 16, Luster::ColorSpace::SRGB)
      norm = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
      16.times do |y|
        16.times do |x|
          t = x.to_f32 / 15.0_f32
          sprite.set_pixel(x, y, t, t * 0.2_f32, t * 0.2_f32, 1.0_f32)
          norm.set_pixel(x, y, 0.4_f32, 0.6_f32, 1.0_f32, 1.0_f32)
        end
      end
      sprite_path = File.join(src_dir, "grad.png")
      Luster.write(sprite_path, sprite)
      Luster.write(File.join(src_dir, "grad_n.png"), norm)

      # Cook PNG => automatically writes 8-bit indexed PNG (color type 3)
      png_out = File.join(dir, "cooked", "grad.png")
      cache_dir = File.join(dir, "cache")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Strata::CLI.run(
        ["cook", sprite_path, "-o", png_out, "--palette", pal_path, "--dither", "bayer4", "--cache", cache_dir],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.read(png_out).to_slice[25].should eq(3_u8)

      # Changing palette invalidates cook cache
      File.write(pal_path, "#000000\n#00ff00\n#ffffff\n")
      res_after = Strata::Cooker.cook_file(
        sprite_path,
        png_out,
        Strata::CookOptions.new(palette_path: pal_path, dither_mode: "bayer4", cache_dir: cache_dir)
      )
      res_after.cached?.should be_false

      # Rejects combining --palette and --quantize
      expect_raises(Strata::ValidationError) do
        Strata::Cooker.cook_file(
          sprite_path,
          File.join(dir, "bad.png"),
          Strata::CookOptions.new(palette_path: pal_path, quantize_colors: 8)
        )
      end

      # Cook PNG with >256 unique RGBA (2 palette RGBs x 130 distinct alphas = 260 entries) falls back to RGBA PNG (color type 6)
      wide_alpha = Luster::Image.new(260, 1, Luster::ColorSpace::SRGB)
      130.times do |step|
        a_f = (step + 1).to_f32 / 130.0_f32
        wide_alpha.set_pixel(step * 2, 0, 1.0_f32, 0.0_f32, 0.0_f32, a_f)
        wide_alpha.set_pixel(step * 2 + 1, 0, 1.0_f32, 1.0_f32, 1.0_f32, a_f)
      end
      wide_in = File.join(dir, "wide_alpha.png")
      wide_out = File.join(dir, "cooked", "wide_alpha.png")
      Luster.write(wide_in, wide_alpha)
      wide_pal = File.join(dir, "two.hex")
      File.write(wide_pal, "#ff0000\n#ffffff\n")
      Strata::Cooker.cook_file(
        wide_in,
        wide_out,
        Strata::CookOptions.new(palette_path: wide_pal, dither_mode: "none")
      )
      File.read(wide_out).to_slice[25].should eq(6_u8)

      # WebP output works with --palette
      webp_out = File.join(dir, "cooked", "grad.webp")
      stderr.clear
      code = Strata::CLI.run(
        ["cook", sprite_path, "-o", webp_out, "--format", "webp", "--lossless", "--palette", pal_path, "--dither", "none"],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.file?(webp_out).should be_true

      # Packer indexes diffuse page and skips normal companion
      pack_out = File.join(dir, "packed")
      stderr.clear
      code = Strata::CLI.run(
        ["pack", src_dir, "-o", pack_out, "--name", "retro", "--companion-suffix", "_n", "--palette", pal_path, "--dither", "bayer4"],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.read(File.join(pack_out, "retro_0.png")).to_slice[25].should eq(3_u8)
      File.read(File.join(pack_out, "retro_0_n.png")).to_slice[25].should_not eq(3_u8)

      # Tileset CLI wires --palette and --dither
      ts_out = File.join(dir, "tiles")
      stderr.clear
      code = Strata::CLI.run(
        ["tileset", sprite_path, "-o", ts_out, "--tile-width", "8", "--tile-height", "8", "--palette", pal_path, "--dither", "bayer2"],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.read(File.join(ts_out, "grad.png")).to_slice[25].should eq(3_u8)
    end
  end
end
