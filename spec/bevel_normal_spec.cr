require "./spec_helper"

private def make_flat_circle_sprite(size : Int32 = 32, radius : Float64 = 10.0) : Luster::Image
  img = Luster::Image.new(size, size, Luster::ColorSpace::SRGB)
  cx = (size - 1).to_f64 * 0.5
  cy = (size - 1).to_f64 * 0.5
  size.times do |y|
    size.times do |x|
      dx = x.to_f64 - cx
      dy = y.to_f64 - cy
      if Math.sqrt(dx * dx + dy * dy) <= radius
        img.set_pixel(x, y, 1.0_f32, 1.0_f32, 1.0_f32, 1.0_f32)
      end
    end
  end
  img
end

describe Strata::Transforms::BevelNormal do
  it "generates OpenGL Y+ bevel normals with flat plateau and neutral exterior" do
    sprite = make_flat_circle_sprite(32, 10.0)
    opts = Strata::Transforms::BevelNormal::Options.new(
      strength: 3.0_f32,
      bevel_width: 4.0,
      luma_weight: 0.0_f32,
      filter: "sobel"
    )
    normal = Strata::Transforms::BevelNormal.generate(sprite, opts)
    normal.color_space.should eq(Luster::ColorSpace::Linear)

    # Left rim faces -X, right rim faces +X, top rim faces +Y (OpenGL Y+), bottom rim faces -Y.
    left = normal.pixel(7, 16)
    right = normal.pixel(24, 16)
    top = normal.pixel(16, 7)
    bottom = normal.pixel(16, 24)
    left[0].should be < 0.45_f32
    right[0].should be > 0.55_f32
    top[1].should be > 0.55_f32
    bottom[1].should be < 0.45_f32

    # Center plateau is flat neutral.
    center = normal.pixel(16, 16)
    center[0].should be_close(0.5_f32, 0.02_f32)
    center[1].should be_close(0.5_f32, 0.02_f32)
    center[2].should be_close(1.0_f32, 0.02_f32)
    center[3].should eq(1.0_f32)

    # Far exterior corner is exact neutral tangent normal with opaque alpha.
    corner = normal.pixel(0, 0)
    corner[0].should be_close(0.5_f32, 0.001_f32)
    corner[1].should be_close(0.5_f32, 0.001_f32)
    corner[2].should be_close(1.0_f32, 0.001_f32)
    corner[3].should eq(1.0_f32)
  end

  it "blends interior luminance relief when luma_weight > 0 and supports scharr" do
    card = Luster::Image.new(16, 16, Luster::ColorSpace::SRGB)
    16.times do |y|
      16.times do |x|
        val = x < 8 ? 0.1_f32 : 0.9_f32
        card.set_pixel(x, y, val, val, val, 1.0_f32)
      end
    end

    flat_opts = Strata::Transforms::BevelNormal::Options.new(luma_weight: 0.0_f32)
    flat_n = Strata::Transforms::BevelNormal.generate(card, flat_opts)
    flat_n.pixel(8, 8)[0].should be_close(0.5_f32, 0.001_f32)

    luma_opts = Strata::Transforms::BevelNormal::Options.new(
      strength: 3.0_f32,
      luma_weight: 0.5_f32,
      filter: "scharr"
    )
    luma_n = Strata::Transforms::BevelNormal.generate(card, luma_opts)
    # Brighter on the right => surface slopes up to the right => nx < 0.5.
    luma_n.pixel(8, 8)[0].should be < 0.45_f32
  end

  it "validates bevel normal options" do
    expect_raises(Strata::ValidationError) do
      Strata::Transforms::BevelNormal::Options.new(strength: -1.0_f32).validate!
    end
    expect_raises(Strata::ValidationError) do
      Strata::Transforms::BevelNormal::Options.new(bevel_width: -0.5).validate!
    end
    expect_raises(Strata::ValidationError) do
      Strata::Transforms::BevelNormal::Options.new(luma_weight: 1.5_f32).validate!
    end
    expect_raises(Strata::ValidationError) do
      Strata::Transforms::BevelNormal::Options.new(filter: "laplacian")
    end
  end

  it "emits sibling normal maps in Cooker, invalidates cache if deleted, and aligns shadow/margin/pot" do
    with_temp_dir do |dir|
      src = File.join(dir, "badge.png")
      out_path = File.join(dir, "out", "badge.png")
      cache = File.join(dir, "cache")
      Luster.write(src, make_flat_circle_sprite(24, 8.0))

      opts = Strata::CookOptions.new(
        emit_normal: true,
        normal_strength: 2.5_f32,
        normal_bevel_width: 3.0,
        shadow_offset_x: 2,
        shadow_offset_y: 3,
        shadow_blur: 1.0,
        margin: 2,
        pot: true,
        pot_mode: "pad",
        cache_dir: cache
      )
      res1 = Strata::Cooker.cook_file(src, out_path, opts)
      res1.cached?.should be_false
      n_path = res1.normal_output_path.should_not be_nil
      File.file?(n_path).should be_true
      n_path.should end_with("badge_n.png")

      diff_info = Luster.inspect_file(out_path)
      norm_info = Luster.inspect_file(n_path)
      norm_info.width.should eq(diff_info.width)
      norm_info.height.should eq(diff_info.height)

      # Second run hits cache while both outputs remain intact.
      res2 = Strata::Cooker.cook_file(src, out_path, opts)
      res2.cached?.should be_true
      res2.normal_output_path.should eq(File.expand_path(n_path))

      # Deleting the normal output forces cache invalidation.
      File.delete(n_path)
      res3 = Strata::Cooker.cook_file(src, out_path, opts)
      res3.cached?.should be_false
      File.file?(n_path).should be_true

      # --normal-only writes normal map directly to output path.
      only_out = File.join(dir, "out", "badge_only_n.png")
      only_res = Strata::Cooker.cook_file(src, only_out, Strata::CookOptions.new(normal_only: true))
      only_res.normal_output_path.should be_nil
      File.file?(only_out).should be_true
      only_img = Luster.read(only_out, color_space: Luster::ColorSpace::Linear)
      only_img.pixel(0, 0)[2].should be_close(1.0_f32, 0.01_f32)

      # Rejects invalid combinations.
      expect_raises(Strata::ValidationError) do
        Strata::Cooker.cook_file(src, out_path, Strata::CookOptions.new(emit_normal: true, normal_only: true))
      end
      expect_raises(Strata::ValidationError) do
        Strata::Cooker.cook_directory(dir, dir, Strata::CookOptions.new(emit_normal: true), in_place: true)
      end
    end
  end

  it "auto-generates missing _n companions in Packer with neutral gutters and respects hand-authored normals" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      out_dir = File.join(dir, "out")
      res_root = dir
      Dir.mkdir_p(src_dir)

      auto_sprite = make_flat_circle_sprite(20, 7.0)
      hand_sprite = make_flat_circle_sprite(20, 7.0)
      # Distinct hand-authored normal map filled with (0.25, 0.75, 1.0)
      hand_norm = Luster::Image.new(20, 20, Luster::ColorSpace::Linear)
      20.times do |y|
        20.times do |x|
          hand_norm.set_pixel(x, y, 0.25_f32, 0.75_f32, 1.0_f32, 1.0_f32)
        end
      end

      Luster.write(File.join(src_dir, "auto_badge.png"), auto_sprite)
      Luster.write(File.join(src_dir, "hand_badge.png"), hand_sprite)
      Luster.write(File.join(src_dir, "hand_badge_n.png"), hand_norm)

      res = Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "ui",
          res_root: res_root,
          padding: 4,
          extrude: 0,
          trim: true,
          bleed: false,
          auto_normal: true,
          normal_strength: 2.0_f32,
          normal_bevel_width: 3.0,
          emit_godot_atlas: true,
          emit_godot_canvas_texture: true
        )
      )

      res.manifest.sprites.size.should eq(2)
      res.manifest.pages[0].companions.should eq({"_n" => "ui_0_n.png"})
      norm_page = File.join(out_dir, "ui_0_n.png")
      File.file?(norm_page).should be_true

      raw_norm = Strata::Atlas::Rgba8Image.decode_file(norm_page)
      # Find a gutter pixel outside every packed sprite region and assert neutral (128, 128, 255, 255).
      gutter_coord : {Int32, Int32}? = nil
      raw_norm.height.times do |row_y|
        raw_norm.width.times do |col_x|
          in_any = res.manifest.sprites.any? do |entry|
            r = entry.region
            col_x >= r.x && col_x < r.right && row_y >= r.y && row_y < r.bottom
          end
          unless in_any
            gutter_coord = {col_x, row_y}
            break
          end
        end
        break if gutter_coord
      end
      gx, gy = gutter_coord.should_not be_nil
      goff = (gy * raw_norm.width + gx) * 4
      raw_norm.pixels[goff].should eq(128_u8)
      raw_norm.pixels[goff + 1].should eq(128_u8)
      raw_norm.pixels[goff + 2].should eq(255_u8)
      raw_norm.pixels[goff + 3].should eq(255_u8)

      # Hand-authored normal wins over auto-generated normal.
      hand_entry = res.manifest.sprites.find! { |entry| entry.name == "hand_badge" }
      hx = hand_entry.region.x + hand_entry.region.w // 2
      hy = hand_entry.region.y + hand_entry.region.h // 2
      hoff = (hy * raw_norm.width + hx) * 4
      raw_norm.pixels[hoff].should be_close(64_u8, 2)
      raw_norm.pixels[hoff + 1].should be_close(191_u8, 2)
      raw_norm.pixels[hoff + 2].should eq(255_u8)

      # Godot CanvasTexture links generated normal page.
      canvas_tres = File.join(out_dir, "ui_0_canvas.tres")
      File.file?(canvas_tres).should be_true
      File.read(canvas_tres).should contain("normal_texture = ExtResource(\"2_normal\")")
    end
  end

  it "wires bevel normal flags through cook and pack CLI commands" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "src")
      Dir.mkdir_p(src_dir)
      sprite_path = File.join(src_dir, "icon.png")
      Luster.write(sprite_path, make_flat_circle_sprite(16, 6.0))

      cook_out = File.join(dir, "cooked", "icon.png")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Strata::CLI.run(
        ["cook", sprite_path, "-o", cook_out, "--emit-normal", "--normal-strength", "3.0", "--normal-bevel-width", "2", "--normal-luma-weight", "0.1", "--normal-filter", "scharr"],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.file?(File.join(dir, "cooked", "icon_n.png")).should be_true

      pack_out = File.join(dir, "packed")
      stdout.clear
      stderr.clear
      code = Strata::CLI.run(
        ["pack", src_dir, "-o", pack_out, "--name", "icons", "--auto-normal", "--res-root", dir, "--godot-canvas-texture"],
        stdout: stdout,
        stderr: stderr
      )
      stderr.to_s.should eq("")
      code.should eq(0)
      File.file?(File.join(pack_out, "icons_0_n.png")).should be_true
      File.file?(File.join(pack_out, "icons_0_canvas.tres")).should be_true
    end
  end
end
