require "./spec_helper"

describe "Strata::Transforms::LookDev & Resize FitMode" do
  it "parses hex colors (#RGB, #RGBA, #RRGGBB, #RRGGBBAA) into linear light" do
    c3 = Strata::Transforms::LookDev::Color.parse("#f00")
    c3.r.should be_close(1.0_f32, 0.0001_f32)
    c3.g.should be_close(0.0_f32, 0.0001_f32)
    c3.b.should be_close(0.0_f32, 0.0001_f32)
    c3.a.should be_close(1.0_f32, 0.0001_f32)

    c4 = Strata::Transforms::LookDev::Color.parse("0f08")
    c4.g.should be_close(1.0_f32, 0.0001_f32)
    c4.a.should be_close(0x88_u8.to_f32 / 255.0_f32, 0.001_f32)

    mid = Strata::Transforms::LookDev::Color.parse("#808080")
    mid.r.should be_close(0.21586_f32, 0.001_f32)
    mid.a.should be_close(1.0_f32, 0.0001_f32)

    c8 = Strata::Transforms::LookDev::Color.parse("#ffffff40")
    c8.r.should be_close(1.0_f32, 0.0001_f32)
    c8.a.should be_close(64.0_f32 / 255.0_f32, 0.001_f32)

    expect_raises(Strata::ValidationError) { Strata::Transforms::LookDev::Color.parse("#12345") }
    expect_raises(Strata::ValidationError) { Strata::Transforms::LookDev::Color.parse("#zzzzzz") }
  end

  it "frames images with FitMode::Cover and FitMode::Contain" do
    # 80x40 image: left 20px red, center 40px green, right 20px blue
    img = Luster::Image.new(80, 40, Luster::ColorSpace::SRGB)
    (0...40).each do |y|
      (0...80).each do |x|
        if x < 20
          img.set_pixel(x, y, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
        elsif x < 60
          img.set_pixel(x, y, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
        else
          img.set_pixel(x, y, 0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32)
        end
      end
    end

    covered = Strata::Transforms::Resize.call(img, width: 40, height: 40, filter: :nearest, fit_mode: :cover)
    covered.width.should eq(40)
    covered.height.should eq(40)
    # Cover keeps center 40x40 square (all green), cropping left red & right blue
    covered.pixel(0, 20)[1].should be_close(1.0_f32, 0.01_f32)
    covered.pixel(39, 20)[1].should be_close(1.0_f32, 0.01_f32)
    covered.pixel(0, 20)[0].should be_close(0.0_f32, 0.01_f32)

    contained = Strata::Transforms::Resize.call(img, width: 40, height: 40, filter: :nearest, fit_mode: :contain)
    contained.width.should eq(40)
    contained.height.should eq(40)
    # Contain fits 80x40 into 40x20 centered vertically (top/bottom 10px transparent)
    contained.pixel(20, 0)[3].should be_close(0.0_f32, 0.001_f32)
    contained.pixel(20, 39)[3].should be_close(0.0_f32, 0.001_f32)
    contained.pixel(20, 20)[1].should be_close(1.0_f32, 0.01_f32)
    contained.pixel(2, 20)[0].should be_close(1.0_f32, 0.01_f32)
    contained.pixel(37, 20)[2].should be_close(1.0_f32, 0.01_f32)
  end

  it "sharpens step edges in linear space without haloing transparent silhouettes" do
    # 16x16 step edge (left half 0.2, right half 0.6)
    step = Luster::Image.new(16, 16, Luster::ColorSpace::SRGB)
    (0...16).each do |y|
      (0...16).each do |x|
        val = x < 8 ? 0.2_f32 : 0.6_f32
        step.set_pixel(x, y, val, val, val, 1.0_f32)
      end
    end

    sharp = Strata::Transforms::LookDev.unsharp_mask(step, amount: 0.8, radius: 1.0)
    # Bright side right of boundary increases above 0.6; dark side left of boundary decreases below 0.2
    sharp.pixel(8, 8)[0].should be > 0.65_f32
    sharp.pixel(7, 8)[0].should be < 0.15_f32
    # Far uniform interior remains virtually untouched
    sharp.pixel(0, 8)[0].should be_close(0.2_f32, 0.01_f32)
    sharp.pixel(15, 8)[0].should be_close(0.6_f32, 0.01_f32)

    # High threshold skips low-contrast step
    gated = Strata::Transforms::LookDev.unsharp_mask(step, amount: 0.8, radius: 1.0, threshold: 0.5)
    gated.pixel(8, 8)[0].should be_close(0.6_f32, 0.0001_f32)

    # Alpha-weighted blur avoids dark halos on opaque uniform shape surrounded by transparent black
    sprite = make_sprite_with_border(16, 16, 4, 0.7_f32, 0.7_f32, 0.7_f32)
    sharpened_sprite = Strata::Transforms::LookDev.unsharp_mask(sprite, amount: 1.0, radius: 1.5)
    sharpened_sprite.pixel(4, 8)[0].should be_close(0.7_f32, 0.001_f32)
    sharpened_sprite.pixel(0, 0)[3].should be_close(0.0_f32, 0.001_f32)
  end

  it "applies smooth vignette preserving center brightness and alpha" do
    img = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
    (0...32).each do |y|
      (0...32).each do |x|
        img.set_pixel(x, y, 0.8_f32, 0.8_f32, 0.8_f32, 0.9_f32)
      end
    end

    vig = Strata::Transforms::LookDev.vignette(img, strength: 0.5, softness: 0.6)
    center = vig.pixel(16, 16)
    corner = vig.pixel(0, 0)
    center[0].should be_close(0.8_f32, 0.01_f32)
    corner[0].should be < 0.5_f32
    corner[3].should be_close(0.9_f32, 0.0001_f32)
  end

  it "applies anti-aliased rounded-corner mask while preserving interior alpha" do
    img = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
    (0...32).each do |y|
      (0...32).each do |x|
        img.set_pixel(x, y, 0.5_f32, 0.6_f32, 0.7_f32, 1.0_f32)
      end
    end

    rounded = Strata::Transforms::LookDev.round_corners(img, radius: 8.0)
    rounded.pixel(0, 0)[3].should be_close(0.0_f32, 0.001_f32)
    rounded.pixel(16, 16)[3].should be_close(1.0_f32, 0.001_f32)
    # Corner arc sample has smooth anti-aliased alpha or is near transition
    arc_samples = [rounded.pixel(2, 2)[3], rounded.pixel(2, 3)[3], rounded.pixel(3, 3)[3]]
    arc_samples.any? { |alpha| alpha > 0.01_f32 && alpha < 0.99_f32 }.should be_true
  end

  it "bakes silhouette outline with expand and non-expand modes" do
    sprite = make_sprite_with_border(12, 12, 4, 0.9_f32, 0.1_f32, 0.1_f32)
    outlined = Strata::Transforms::LookDev.outline(sprite, width: 2, color: "#00ff00", expand: true)
    outlined.width.should eq(16)
    outlined.height.should eq(16)
    # Original interior (4..7 + 2 pad -> 6..9) stays red
    outlined.pixel(7, 7)[0].should be_close(0.9_f32, 0.001_f32)
    outlined.pixel(7, 7)[1].should be_close(0.1_f32, 0.001_f32)
    # Stroke at 1px outside (x=5, y=7) is opaque green
    outlined.pixel(5, 7)[1].should be_close(1.0_f32, 0.01_f32)
    outlined.pixel(5, 7)[3].should be_close(1.0_f32, 0.01_f32)
    # Far corner (0,0) remains transparent
    outlined.pixel(0, 0)[3].should be_close(0.0_f32, 0.001_f32)

    fixed = Strata::Transforms::LookDev.outline(sprite, width: 2, color: "#ffffff", expand: false)
    fixed.width.should eq(12)
    fixed.height.should eq(12)
    fixed.pixel(3, 6)[3].should be_close(1.0_f32, 0.01_f32)
    fixed.pixel(2, 6)[3].should be_close(0.5_f32, 0.01_f32)
  end

  it "bakes Gaussian drop shadow behind foreground" do
    sprite = make_sprite_with_border(16, 16, 4, 0.9_f32, 0.9_f32, 0.9_f32)
    shadowed = Strata::Transforms::LookDev.drop_shadow(
      sprite,
      offset_x: 3,
      offset_y: 4,
      blur_radius: 2.0,
      color: "#000000c0",
      expand: true
    )
    shadowed.width.should be > 16
    shadowed.height.should be > 16

    # Foreground stays bright white; region below-right has dark translucent shadow
    fg_ox = 6 - 3 # blur_pad(6) - offset_x(3) = 3
    fg_oy = 6 - 4 # blur_pad(6) - offset_y(4) = 2
    shadowed.pixel(fg_ox + 8, fg_oy + 8)[0].should be_close(0.9_f32, 0.001_f32)
    # Pixel below-right of foreground (fg spans x: fg_ox+4..fg_ox+11, y: fg_oy+4..fg_oy+11)
    shadow_px = shadowed.pixel(fg_ox + 13, fg_oy + 13)
    shadow_px[3].should be > 0.05_f32
    shadow_px[0].should be < 0.05_f32

    fixed = Strata::Transforms::LookDev.drop_shadow(sprite, offset_x: 2, offset_y: 2, blur_radius: 1.0, expand: false)
    fixed.width.should eq(16)
    fixed.height.should eq(16)
  end

  it "cooks portrait cards end-to-end via Cooker and strata cook CLI" do
    with_temp_dir do |dir|
      in_path = File.join(dir, "raw_card.png")
      out_path = File.join(dir, "cooked_card.png")

      src = Luster::Image.new(64, 32, Luster::ColorSpace::SRGB)
      (0...32).each do |y|
        (0...64).each do |x|
          val = (x % 8 < 4) ? 0.7_f32 : 0.4_f32
          src.set_pixel(x, y, val, val * 0.8_f32, 0.3_f32, 1.0_f32)
        end
      end
      Luster.write(in_path, src, format: Luster::Format::PNG)

      stderr = IO::Memory.new
      stdout = IO::Memory.new
      code = Strata::CLI.run(
        [
          "cook", in_path, "-o", out_path,
          "--width", "32", "--height", "32", "--fit-mode", "cover",
          "--sharpen", "0.4", "--vignette", "0.25",
          "--corner-radius", "6",
          "--outline-width", "1", "--outline-color", "#ffffff", "--no-outline-expand",
          "--shadow-offset", "0,2", "--shadow-blur", "2", "--shadow-color", "#00000080",
          "--bleed",
        ],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.file?(out_path).should be_true

      cooked = Luster.read(out_path, color_space: Luster::ColorSpace::SRGB)
      cooked.width.should eq(44)  # 32 + 6 left + 6 right
      cooked.height.should eq(44) # 32 + 4 top + 8 bottom

      # CLI rejects malformed --shadow-offset
      bad_err = IO::Memory.new
      bad_code = Strata::CLI.run(["cook", in_path, "-o", out_path, "--shadow-offset", "4"], stdout: IO::Memory.new, stderr: bad_err)
      bad_code.should eq(1)
      bad_err.to_s.should contain("--shadow-offset")
    end
  end
end
