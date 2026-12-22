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
