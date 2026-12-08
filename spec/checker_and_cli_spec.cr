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
end
