require "./spec_helper"

private def sample_slug_svg : String
  <<-SVG
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
      <g transform="translate(10, 10) scale(0.8)">
        <path d="M 10 10 L 90 10 C 90 50, 50 90, 10 90 Q 5 50 10 10 Z" />
        <rect x="30" y="30" width="20" height="20" rx="4" />
        <circle cx="70" cy="30" r="10" />
      </g>
    </svg>
    SVG
end

describe "Phase 5: Public-domain Slug GPU vector compiler" do
  it "parses SVG paths, cubic curves, arcs, shapes, and group transforms into normalized quadratic curves" do
    doc = Strata::Vector::Slug.parse_svg(sample_slug_svg, tolerance: 0.25)
    doc.view_box.should eq([0.0, 0.0, 100.0, 100.0])
    doc.curves.size.should be > 10
    doc.curves.each do |curve|
      curve.p1.x.should be_close(curve.p1.x.clamp(0.0, 1.0), 1e-9)
      curve.p1.y.should be_close(curve.p1.y.clamp(0.0, 1.0), 1e-9)
      curve.p2.x.should be_close(curve.p2.x.clamp(0.0, 1.0), 1e-9)
      curve.p2.y.should be_close(curve.p2.y.clamp(0.0, 1.0), 1e-9)
      curve.p3.x.should be_close(curve.p3.x.clamp(0.0, 1.0), 1e-9)
      curve.p3.y.should be_close(curve.p3.y.clamp(0.0, 1.0), 1e-9)
    end
  end

  it "packs 16-bit RGBA curve and band PNGs accurately and emits Godot 4 shader + material" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "ui", "icons")
      FileUtils.mkdir_p(out_dir)

      svg_path = File.join(dir, "badge.svg")
      File.write(svg_path, <<-SVG)
          <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
            <path d="M 10 20 Q 50 5 90 20 L 90 80 L 10 80 Z" />
          </svg>
        SVG

      out_prefix = File.join(out_dir, "badge")
      opts = Strata::Vector::Slug::Options.new(
        bands_x: 4,
        bands_y: 4,
        tolerance: 0.25,
        fill_rule: "evenodd",
        emit_godot: true,
        res_root: res_root
      )
      report = Strata::Vector::Slug.compile_file(svg_path, out_prefix, opts)
      report.curve_count.should eq(4)
      report.bands_x.should eq(4)
      report.bands_y.should eq(4)
      report.fill_rule.should eq("evenodd")
      File.file?(report.curve_texture_path).should be_true
      File.file?(report.band_texture_path).should be_true
      File.file?(report.metadata_path).should be_true
      sh_path = report.shader_path.not_nil!
      mat_path = report.material_path.not_nil!
      File.file?(sh_path).should be_true
      File.file?(mat_path).should be_true

      # Round-trip 16-bit PNGs via Luster to verify lossless u16 band headers and curve endpoints
      c_info = Luster.inspect_file(report.curve_texture_path)
      c_info.bit_depth.should eq(16)
      b_info = Luster.inspect_file(report.band_texture_path)
      b_info.bit_depth.should eq(16)

      c_img = Luster.read(report.curve_texture_path, color_space: Luster::ColorSpace::Linear)
      p0 = c_img.pixel(0, 0)
      p0[0].should be_close(0.10_f32, 0.001_f32)
      p0[1].should be_close(0.20_f32, 0.001_f32)
      p0[2].should be_close(0.50_f32, 0.001_f32)
      p0[3].should be_close(0.05_f32, 0.001_f32)

      b_img = Luster.read(report.band_texture_path, color_space: Luster::ColorSpace::Linear)
      h0 = b_img.pixel(0, 0)
      count_band0 = (h0[0] * 65535.0_f32).round.to_i32
      count_band0.should be > 0

      tres = File.read(mat_path)
      tres.should contain("[gd_resource type=\"ShaderMaterial\"")
      tres.should contain("path=\"res://ui/icons/badge_slug.gdshader\"")
      tres.should contain("path=\"res://ui/icons/badge_curves.png\"")
      tres.should contain("path=\"res://ui/icons/badge_bands.png\"")
      tres.should contain("shader_parameter/band_count = Vector2i(4, 4)")
      tres.should contain("shader_parameter/fill_rule = 1")

      shader = File.read(sh_path)
      shader.should contain("shader_type canvas_item;")
      shader.should contain("solve_horiz_poly")
      shader.should contain("solve_vert_poly")
    end
  end

  it "runs strata slug CLI with --json output and --no-godot" do
    with_temp_dir do |dir|
      svg_path = File.join(dir, "crest.svg")
      File.write(svg_path, sample_slug_svg)
      out_dir = File.join(dir, "slug_out")
      stdout_io = IO::Memory.new

      exit_code = Strata::CLI.run(
        ["slug", svg_path, "-o", out_dir, "--bands-x", "6", "--bands-y", "6", "--no-godot", "--json"],
        stdout_io
      )
      exit_code.should eq(0)
      parsed = JSON.parse(stdout_io.to_s)
      parsed["bands_x"].as_i.should eq(6)
      parsed["bands_y"].as_i.should eq(6)
      parsed["curve_count"].as_i.should be > 10
      parsed["shader_path"]?.try(&.raw).should be_nil
      File.file?(parsed["curve_texture_path"].as_s).should be_true
      File.file?(parsed["band_texture_path"].as_s).should be_true
    end
  end
end
