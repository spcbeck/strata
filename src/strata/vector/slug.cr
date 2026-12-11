require "json"
require "luster"
require "xml"

module Strata
  module Vector
    # Pure-Crystal Lengyel Slug GPU vector compiler: parses SVG paths/shapes, converts
    # cubics/arcs to quadratic Beziers, packs 16-bit RGBA curve and band textures via `Luster`,
    # and optionally emits Godot 4 `canvas_item` shader + `ShaderMaterial` `.tres` assets.
    module Slug
      private record Mat2D, a : Float64, b : Float64, c : Float64, d : Float64, e : Float64, f : Float64 do
        def self.identity : Mat2D
          new(1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
        end

        def *(other : Mat2D) : Mat2D
          Mat2D.new(
            @a * other.a + @c * other.b,
            @b * other.a + @d * other.b,
            @a * other.c + @c * other.d,
            @b * other.c + @d * other.d,
            @a * other.e + @c * other.f + @e,
            @b * other.e + @d * other.f + @f
          )
        end

        def apply(pt : Vec2) : Vec2
          Vec2.new(@a * pt.x + @c * pt.y + @e, @b * pt.x + @d * pt.y + @f)
        end
      end

      struct Vec2
        getter x : Float64
        getter y : Float64

        def initialize(@x : Float64, @y : Float64)
        end

        def +(other : Vec2) : Vec2
          Vec2.new(@x + other.x, @y + other.y)
        end

        def -(other : Vec2) : Vec2
          Vec2.new(@x - other.x, @y - other.y)
        end

        def *(other : Float64) : Vec2
          Vec2.new(@x * other, @y * other)
        end

        def length : Float64
          Math.sqrt(@x * @x + @y * @y)
        end

        def lerp(other : Vec2, t : Float64) : Vec2
          Vec2.new(@x + (other.x - @x) * t, @y + (other.y - @y) * t)
        end
      end

      struct QuadCurve
        getter p1 : Vec2
        getter p2 : Vec2
        getter p3 : Vec2

        def initialize(@p1 : Vec2, @p2 : Vec2, @p3 : Vec2)
        end

        def min_x : Float64
          Math.min(@p1.x, Math.min(@p2.x, @p3.x))
        end

        def max_x : Float64
          Math.max(@p1.x, Math.max(@p2.x, @p3.x))
        end

        def min_y : Float64
          Math.min(@p1.y, Math.min(@p2.y, @p3.y))
        end

        def max_y : Float64
          Math.max(@p1.y, Math.max(@p2.y, @p3.y))
        end
      end

      struct ParsedDocument
        getter curves : Array(QuadCurve)
        getter view_box : Array(Float64)

        def initialize(@curves : Array(QuadCurve), @view_box : Array(Float64))
        end
      end

      struct Options
        property bands_x : Int32
        property bands_y : Int32
        property tolerance : Float64
        property fill_rule : String
        property? emit_godot : Bool
        property res_root : String?

        def initialize(
          @bands_x : Int32 = 8,
          @bands_y : Int32 = 8,
          @tolerance : Float64 = 0.25,
          @fill_rule : String = "nonzero",
          @emit_godot : Bool = true,
          @res_root : String? = nil,
        )
          raise ValidationError.new("bands_x must be in 1..64 (got #{@bands_x})") if @bands_x < 1 || @bands_x > 64
          raise ValidationError.new("bands_y must be in 1..64 (got #{@bands_y})") if @bands_y < 1 || @bands_y > 64
          raise ValidationError.new("tolerance must be > 0 (got #{@tolerance})") if @tolerance <= 0.0 || !@tolerance.finite?
          @fill_rule = @fill_rule.strip.downcase
          unless @fill_rule.in?("nonzero", "evenodd")
            raise ValidationError.new("fill_rule must be 'nonzero' or 'evenodd' (got '#{@fill_rule}')")
          end
        end
      end

      struct SlugReport
        include JSON::Serializable

        getter source_path : String
        getter curve_count : Int32
        getter bands_x : Int32
        getter bands_y : Int32
        getter curve_tex_width : Int32
        getter curve_tex_height : Int32
        getter band_tex_width : Int32
        getter band_tex_height : Int32
        getter fill_rule : String
        getter view_box : Array(Float64)
        getter curve_texture_path : String
        getter band_texture_path : String
        getter metadata_path : String
        getter shader_path : String?
        getter material_path : String?

        def initialize(
          @source_path : String,
          @curve_count : Int32,
          @bands_x : Int32,
          @bands_y : Int32,
          @curve_tex_width : Int32,
          @curve_tex_height : Int32,
          @band_tex_width : Int32,
          @band_tex_height : Int32,
          @fill_rule : String,
          @view_box : Array(Float64),
          @curve_texture_path : String,
          @band_texture_path : String,
          @metadata_path : String,
          @shader_path : String? = nil,
          @material_path : String? = nil,
        )
        end
      end

      def self.compile_file(svg_path : String, out_prefix : String, options : Options = Options.new) : SlugReport
        raise ValidationError.new("SVG file not found: #{svg_path}") unless File.file?(svg_path)
        parsed = parse_svg(File.read(svg_path), tolerance: options.tolerance)

        curve_img, curve_locs = build_curve_texture(parsed.curves)
        band_img = build_band_texture(parsed.curves, curve_locs, options.bands_x, options.bands_y)

        out_dir = File.dirname(out_prefix)
        Strata.mkdir_p(out_dir) unless out_dir.empty? || out_dir == "."

        curves_path = "#{out_prefix}_curves.png"
        bands_path = "#{out_prefix}_bands.png"
        metadata_path = "#{out_prefix}_slug.json"

        Luster.write(curves_path, curve_img, format: Luster::Format::PNG, bit_depth: 16, atomic: true)
        Luster.write(bands_path, band_img, format: Luster::Format::PNG, bit_depth: 16, atomic: true)

        shader_path : String? = nil
        material_path : String? = nil

        if options.emit_godot?
          sh_path = "#{out_prefix}_slug.gdshader"
          mat_path = "#{out_prefix}_slug.tres"
          write_atomic_text(sh_path, emit_godot_shader(options))
          write_atomic_text(mat_path, emit_godot_material(sh_path, curves_path, bands_path, options))
          shader_path = sh_path
          material_path = mat_path
        end

        report = SlugReport.new(
          source_path: svg_path,
          curve_count: parsed.curves.size,
          bands_x: options.bands_x,
          bands_y: options.bands_y,
          curve_tex_width: curve_img.width,
          curve_tex_height: curve_img.height,
          band_tex_width: band_img.width,
          band_tex_height: band_img.height,
          fill_rule: options.fill_rule,
          view_box: parsed.view_box,
          curve_texture_path: curves_path,
          band_texture_path: bands_path,
          metadata_path: metadata_path,
          shader_path: shader_path,
          material_path: material_path
        )
        write_atomic_text(metadata_path, report.to_pretty_json + "\n")
        report
      end

      def self.parse_svg(svg_content : String, tolerance : Float64 = 0.25) : ParsedDocument
        raise ValidationError.new("tolerance must be > 0 (got #{tolerance})") if tolerance <= 0.0 || !tolerance.finite?
        xml = XML.parse(svg_content)
        root = xml.first_element_child || raise ValidationError.new("SVG document has no root element")

        explicit_vb = parse_root_view_box(root)
        raw_curves = [] of QuadCurve
        collect_element_curves(root, Mat2D.identity, tolerance, raw_curves)

        raise ValidationError.new("SVG contains no vector curves for Slug compilation") if raw_curves.empty?

        vb = explicit_vb || infer_view_box(raw_curves)
        vx, vy, vw, vh = vb[0], vb[1], vb[2], vb[3]
        raise ValidationError.new("SVG viewBox width and height must be > 0") if vw <= 0.0 || vh <= 0.0

        normalized = raw_curves.map do |curve|
          QuadCurve.new(
            normalize_point(curve.p1, vx, vy, vw, vh),
            normalize_point(curve.p2, vx, vy, vw, vh),
            normalize_point(curve.p3, vx, vy, vw, vh)
          )
        end

        ParsedDocument.new(normalized, vb)
      rescue ex : XML::Error
        raise ValidationError.new("Invalid SVG XML: #{ex.message}")
      end

      def self.build_curve_texture(curves : Array(QuadCurve)) : {Luster::Image, Array({Int32, Int32})}
        texel_count = curves.size * 2
        width = Math.min(256, Math.max(2, texel_count))
        width += 1 if width.odd?
        height = Math.max(1, (texel_count + width - 1) // width)
        img = Luster::Image.new(width, height, Luster::ColorSpace::Linear)
        locs = Array({Int32, Int32}).new(curves.size)

        curves.each_with_index do |curve, idx|
          tex_idx0 = idx * 2
          tx0 = tex_idx0 % width
          ty0 = tex_idx0 // width
          locs << {tx0, ty0}

          tex_idx1 = tex_idx0 + 1
          tx1 = tex_idx1 % width
          ty1 = tex_idx1 // width

          img.set_pixel(tx0, ty0, curve.p1.x.to_f32, curve.p1.y.to_f32, curve.p2.x.to_f32, curve.p2.y.to_f32)
          # Use alpha=0.0 so Luster PNG encoder always preserves all 4 RGBA16 channels.
          img.set_pixel(tx1, ty1, curve.p3.x.to_f32, curve.p3.y.to_f32, 0.0_f32, 0.0_f32)
        end

        {img, locs}
      end

      def self.build_band_texture(
        curves : Array(QuadCurve),
        curve_locs : Array({Int32, Int32}),
        bands_x : Int32,
        bands_y : Int32,
      ) : Luster::Image
        h_lists = Array(Array(Int32)).new(bands_y) do |band_y|
          y0 = band_y.to_f64 / bands_y.to_f64
          y1 = (band_y + 1).to_f64 / bands_y.to_f64
          indices = [] of Int32
          curves.each_with_index do |curve, c_idx|
            next if (curve.p1.y - curve.p2.y).abs < 1e-7 && (curve.p2.y - curve.p3.y).abs < 1e-7
            next if curve.max_y < y0 || curve.min_y > y1
            indices << c_idx
          end
          indices.sort! { |lhs, rhs| curves[rhs].max_x <=> curves[lhs].max_x }
          indices
        end

        v_lists = Array(Array(Int32)).new(bands_x) do |band_x|
          x0 = band_x.to_f64 / bands_x.to_f64
          x1 = (band_x + 1).to_f64 / bands_x.to_f64
          indices = [] of Int32
          curves.each_with_index do |curve, c_idx|
            next if (curve.p1.x - curve.p2.x).abs < 1e-7 && (curve.p2.x - curve.p3.x).abs < 1e-7
            next if curve.max_x < x0 || curve.min_x > x1
            indices << c_idx
          end
          indices.sort! { |lhs, rhs| curves[rhs].max_y <=> curves[lhs].max_y }
          indices
        end

        header_count = bands_y + bands_x
        total_refs = h_lists.sum(&.size) + v_lists.sum(&.size)
        total_texels = Math.max(1, header_count + total_refs)
        width = Math.min(256, total_texels)
        height = Math.max(1, (total_texels + width - 1) // width)
        img = Luster::Image.new(width, height, Luster::ColorSpace::Linear)

        cursor = header_count
        h_lists.each_with_index do |list, band_idx|
          write_u16_pixel(img, band_idx % width, band_idx // width, list.size, cursor % width, cursor // width, 0)
          list.each do |c_idx|
            cx, cy = curve_locs[c_idx]
            write_u16_pixel(img, cursor % width, cursor // width, cx, cy, 0, 0)
            cursor += 1
          end
        end

        v_lists.each_with_index do |list, band_idx|
          hdr_idx = bands_y + band_idx
          write_u16_pixel(img, hdr_idx % width, hdr_idx // width, list.size, cursor % width, cursor // width, 0)
          list.each do |c_idx|
            cx, cy = curve_locs[c_idx]
            write_u16_pixel(img, cursor % width, cursor // width, cx, cy, 0, 0)
            cursor += 1
          end
        end

        img
      end

      def self.emit_godot_shader(options : Options) : String
        fill_mode = options.fill_rule == "evenodd" ? 1 : 0
        <<-GLSL
          shader_type canvas_item;

          uniform sampler2D curve_texture : filter_nearest, repeat_disable;
          uniform sampler2D band_texture : filter_nearest, repeat_disable;
          uniform vec4 fill_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
          uniform ivec2 band_count = ivec2(#{options.bands_x}, #{options.bands_y});
          uniform int fill_rule = #{fill_mode};

          ivec4 fetch_band_texel(int idx, int band_w) {
            ivec2 coord = ivec2(idx % band_w, idx / band_w);
            vec4 raw = texelFetch(band_texture, coord, 0);
            return ivec4(round(raw * 65535.0));
          }

          uint calc_root_code(float y1, float y2, float y3) {
            uint i1 = floatBitsToUint(y1) >> 31u;
            uint i2 = floatBitsToUint(y2) >> 30u;
            uint i3 = floatBitsToUint(y3) >> 29u;
            uint shift = (i2 & 2u) | (i1 & ~2u);
            shift = (i3 & 4u) | (shift & ~4u);
            return (0x2E74u >> shift) & 0x0101u;
          }

          vec2 solve_horiz_poly(vec4 p12, vec2 p3) {
            vec2 a = p12.xy - p12.zw * 2.0 + p3;
            vec2 b = p12.xy - p12.zw;
            float ra = 1.0 / a.y;
            float rb = 0.5 / b.y;
            float d = sqrt(max(b.y * b.y - a.y * p12.y, 0.0));
            float t1 = (b.y - d) * ra;
            float t2 = (b.y + d) * ra;
            if (abs(a.y) < 1e-6) {
              t1 = p12.y * rb;
              t2 = t1;
            }
            return vec2((a.x * t1 - b.x * 2.0) * t1 + p12.x, (a.x * t2 - b.x * 2.0) * t2 + p12.x);
          }

          vec2 solve_vert_poly(vec4 p12, vec2 p3) {
            vec2 a = p12.xy - p12.zw * 2.0 + p3;
            vec2 b = p12.xy - p12.zw;
            float ra = 1.0 / a.x;
            float rb = 0.5 / b.x;
            float d = sqrt(max(b.x * b.x - a.x * p12.x, 0.0));
            float t1 = (b.x - d) * ra;
            float t2 = (b.x + d) * ra;
            if (abs(a.x) < 1e-6) {
              t1 = p12.x * rb;
              t2 = t1;
            }
            return vec2((a.y * t1 - b.y * 2.0) * t1 + p12.y, (a.y * t2 - b.y * 2.0) * t2 + p12.y);
          }

          void fragment() {
            vec2 uv = UV;
            vec2 ems_per_pixel = max(fwidth(uv), vec2(1e-5));
            vec2 pixels_per_em = 1.0 / ems_per_pixel;
            ivec2 curve_dim = textureSize(curve_texture, 0);
            ivec2 band_dim = textureSize(band_texture, 0);

            int bx = clamp(int(floor(uv.x * float(band_count.x))), 0, band_count.x - 1);
            int by = clamp(int(floor(uv.y * float(band_count.y))), 0, band_count.y - 1);

            float xcov = 0.0;
            float xwgt = 0.0;
            ivec4 h_hdr = fetch_band_texel(by, band_dim.x);
            int h_base = h_hdr.z * band_dim.x + h_hdr.y;
            for (int i = 0; i < h_hdr.x; i++) {
              ivec4 ref_tex = fetch_band_texel(h_base + i, band_dim.x);
              int cidx0 = ref_tex.y * curve_dim.x + ref_tex.x;
              vec4 p12 = texelFetch(curve_texture, ivec2(cidx0 % curve_dim.x, cidx0 / curve_dim.x), 0) - vec4(uv, uv);
              vec2 p3 = texelFetch(curve_texture, ivec2((cidx0 + 1) % curve_dim.x, (cidx0 + 1) / curve_dim.x), 0).xy - uv;
              if (max(max(p12.x, p12.z), p3.x) * pixels_per_em.x < -0.5) {
                break;
              }
              uint code = calc_root_code(p12.y, p12.w, p3.y);
              if (code != 0u) {
                vec2 r = solve_horiz_poly(p12, p3) * pixels_per_em.x;
                if ((code & 1u) != 0u) {
                  xcov += clamp(r.x + 0.5, 0.0, 1.0);
                  xwgt = max(xwgt, clamp(1.0 - abs(r.x) * 2.0, 0.0, 1.0));
                }
                if (code > 1u) {
                  xcov -= clamp(r.y + 0.5, 0.0, 1.0);
                  xwgt = max(xwgt, clamp(1.0 - abs(r.y) * 2.0, 0.0, 1.0));
                }
              }
            }

            float ycov = 0.0;
            float ywgt = 0.0;
            ivec4 v_hdr = fetch_band_texel(band_count.y + bx, band_dim.x);
            int v_base = v_hdr.z * band_dim.x + v_hdr.y;
            for (int i = 0; i < v_hdr.x; i++) {
              ivec4 ref_tex = fetch_band_texel(v_base + i, band_dim.x);
              int cidx0 = ref_tex.y * curve_dim.x + ref_tex.x;
              vec4 p12 = texelFetch(curve_texture, ivec2(cidx0 % curve_dim.x, cidx0 / curve_dim.x), 0) - vec4(uv, uv);
              vec2 p3 = texelFetch(curve_texture, ivec2((cidx0 + 1) % curve_dim.x, (cidx0 + 1) / curve_dim.x), 0).xy - uv;
              if (max(max(p12.y, p12.w), p3.y) * pixels_per_em.y < -0.5) {
                break;
              }
              uint code = calc_root_code(p12.x, p12.z, p3.x);
              if (code != 0u) {
                vec2 r = solve_vert_poly(p12, p3) * pixels_per_em.y;
                if ((code & 1u) != 0u) {
                  ycov -= clamp(r.x + 0.5, 0.0, 1.0);
                  ywgt = max(ywgt, clamp(1.0 - abs(r.x) * 2.0, 0.0, 1.0));
                }
                if (code > 1u) {
                  ycov += clamp(r.y + 0.5, 0.0, 1.0);
                  ywgt = max(ywgt, clamp(1.0 - abs(r.y) * 2.0, 0.0, 1.0));
                }
              }
            }

            float combined = (xcov * xwgt + ycov * ywgt) / max(xwgt + ywgt, 1e-4);
            float alpha = fill_rule == 1 ? (1.0 - abs(1.0 - mod(abs(combined), 2.0))) : clamp(abs(combined), 0.0, 1.0);
            COLOR = vec4(fill_color.rgb, fill_color.a * alpha);
          }
          GLSL
      end

      def self.emit_godot_material(
        shader_path : String,
        curves_path : String,
        bands_path : String,
        options : Options,
      ) : String
        sh_ref = format_resource_ref(shader_path, options.res_root)
        c_ref = format_resource_ref(curves_path, options.res_root)
        b_ref = format_resource_ref(bands_path, options.res_root)
        fill_mode = options.fill_rule == "evenodd" ? 1 : 0

        String.build do |io|
          io << "[gd_resource type=\"ShaderMaterial\" load_steps=4 format=3]\n\n"
          io << "[ext_resource type=\"Shader\" path=\"" << sh_ref << "\" id=\"1_shader\"]\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << c_ref << "\" id=\"2_curves\"]\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << b_ref << "\" id=\"3_bands\"]\n\n"
          io << "[resource]\n"
          io << "shader = ExtResource(\"1_shader\")\n"
          io << "shader_parameter/fill_color = Color(1, 1, 1, 1)\n"
          io << "shader_parameter/band_count = Vector2i(" << options.bands_x << ", " << options.bands_y << ")\n"
          io << "shader_parameter/fill_rule = " << fill_mode << "\n"
          io << "shader_parameter/curve_texture = ExtResource(\"2_curves\")\n"
          io << "shader_parameter/band_texture = ExtResource(\"3_bands\")\n"
        end
      end

      private def self.write_u16_pixel(
        img : Luster::Image,
        x : Int32,
        y : Int32,
        r : Int32,
        g : Int32,
        b : Int32,
        a : Int32,
      ) : Nil
        img.set_pixel(
          x,
          y,
          r.clamp(0, 65535).to_f32 / 65535.0_f32,
          g.clamp(0, 65535).to_f32 / 65535.0_f32,
          b.clamp(0, 65535).to_f32 / 65535.0_f32,
          a.clamp(0, 65535).to_f32 / 65535.0_f32
        )
      end

      private def self.format_resource_ref(path : String, res_root : String?) : String
        if root = res_root
          abs_root = Path[File.expand_path(root)].normalize
          abs_file = Path[File.expand_path(path)].normalize
          rel = abs_file.relative_to(abs_root).to_s.tr("\\", "/")
          return "res://#{rel}" unless rel == "." || rel == ".." || rel.starts_with?("../")
        end
        File.basename(path)
      end

      private def self.normalize_point(pt : Vec2, vx : Float64, vy : Float64, vw : Float64, vh : Float64) : Vec2
        Vec2.new(((pt.x - vx) / vw).clamp(0.0, 1.0), ((pt.y - vy) / vh).clamp(0.0, 1.0))
      end

      private def self.parse_root_view_box(root : XML::Node) : Array(Float64)?
        if vb = root["viewBox"]?
          nums = vb.split(/[\s,]+/, remove_empty: true).compact_map(&.to_f64?)
          return nums[0, 4] if nums.size >= 4 && nums[2] > 0.0 && nums[3] > 0.0
        end
        w = root["width"]?.try(&.rstrip("px").to_f64?)
        h = root["height"]?.try(&.rstrip("px").to_f64?)
        return [0.0, 0.0, w, h] if w && h && w > 0.0 && h > 0.0
        nil
      end

      private def self.infer_view_box(curves : Array(QuadCurve)) : Array(Float64)
        min_x = Float64::MAX
        min_y = Float64::MAX
        max_x = -Float64::MAX
        max_y = -Float64::MAX
        curves.each do |curve|
          min_x = Math.min(min_x, curve.min_x)
          min_y = Math.min(min_y, curve.min_y)
          max_x = Math.max(max_x, curve.max_x)
          max_y = Math.max(max_y, curve.max_y)
        end
        w = Math.max(max_x - min_x, 1.0)
        h = Math.max(max_y - min_y, 1.0)
        [min_x, min_y, w, h]
      end

      private def self.collect_element_curves(
        node : XML::Node,
        parent_tf : Mat2D,
        tolerance : Float64,
        out_curves : Array(QuadCurve),
      ) : Nil
        return unless node.element?
        name = node.name.downcase
        return if name.in?("defs", "clippath", "mask", "title", "desc", "metadata")

        local_tf = node["transform"]?.try { |tf_raw| parse_transform(tf_raw) } || Mat2D.identity
        cur_tf = parent_tf * local_tf

        case name
        when "path"
          if d = node["d"]?
            parse_path_data(d, cur_tf, tolerance, out_curves)
          end
        when "rect"
          add_rect_curves(node, cur_tf, tolerance, out_curves)
        when "circle"
          add_ellipse_curves(
            node["cx"]?.try(&.to_f64?) || 0.0,
            node["cy"]?.try(&.to_f64?) || 0.0,
            node["r"]?.try(&.to_f64?) || 0.0,
            node["r"]?.try(&.to_f64?) || 0.0,
            cur_tf,
            tolerance,
            out_curves
          )
        when "ellipse"
          add_ellipse_curves(
            node["cx"]?.try(&.to_f64?) || 0.0,
            node["cy"]?.try(&.to_f64?) || 0.0,
            node["rx"]?.try(&.to_f64?) || 0.0,
            node["ry"]?.try(&.to_f64?) || 0.0,
            cur_tf,
            tolerance,
            out_curves
          )
        when "polygon", "polyline"
          if pts_str = node["points"]?
            add_poly_curves(pts_str, close: name == "polygon", tf: cur_tf, out_curves: out_curves)
          end
        when "line"
          x1 = node["x1"]?.try(&.to_f64?) || 0.0
          y1 = node["y1"]?.try(&.to_f64?) || 0.0
          x2 = node["x2"]?.try(&.to_f64?) || 0.0
          y2 = node["y2"]?.try(&.to_f64?) || 0.0
          emit_line(cur_tf.apply(Vec2.new(x1, y1)), cur_tf.apply(Vec2.new(x2, y2)), out_curves)
        end

        node.children.each do |child|
          collect_element_curves(child, cur_tf, tolerance, out_curves) if child.element?
        end
      end

      private def self.parse_transform(raw : String) : Mat2D
        result = Mat2D.identity
        raw.scan(/([a-zA-Z]+)\s*\(([^)]*)\)/) do |match|
          fn = match[1].downcase
          nums = match[2].split(/[\s,]+/, remove_empty: true).compact_map(&.to_f64?)
          step = case fn
                 when "matrix"
                   nums.size >= 6 ? Mat2D.new(nums[0], nums[1], nums[2], nums[3], nums[4], nums[5]) : Mat2D.identity
                 when "translate"
                   tx = nums[0]? || 0.0
                   ty = nums[1]? || 0.0
                   Mat2D.new(1.0, 0.0, 0.0, 1.0, tx, ty)
                 when "scale"
                   sx = nums[0]? || 1.0
                   sy = nums[1]? || sx
                   Mat2D.new(sx, 0.0, 0.0, sy, 0.0, 0.0)
                 when "rotate"
                   deg = nums[0]? || 0.0
                   rad = deg * Math::PI / 180.0
                   cos_a = Math.cos(rad)
                   sin_a = Math.sin(rad)
                   rot = Mat2D.new(cos_a, sin_a, -sin_a, cos_a, 0.0, 0.0)
                   if nums.size >= 3
                     cx, cy = nums[1], nums[2]
                     Mat2D.new(1.0, 0.0, 0.0, 1.0, cx, cy) * rot * Mat2D.new(1.0, 0.0, 0.0, 1.0, -cx, -cy)
                   else
                     rot
                   end
                 else
                   Mat2D.identity
                 end
          result = result * step
        end
        result
      end

      private def self.add_rect_curves(
        node : XML::Node,
        tf : Mat2D,
        tolerance : Float64,
        out_curves : Array(QuadCurve),
      ) : Nil
        x = node["x"]?.try(&.to_f64?) || 0.0
        y = node["y"]?.try(&.to_f64?) || 0.0
        w = node["width"]?.try(&.to_f64?) || 0.0
        h = node["height"]?.try(&.to_f64?) || 0.0
        return if w <= 0.0 || h <= 0.0

        rx = node["rx"]?.try(&.to_f64?)
        ry = node["ry"]?.try(&.to_f64?)
        eff_rx = (rx || ry || 0.0).clamp(0.0, w * 0.5)
        eff_ry = (ry || rx || 0.0).clamp(0.0, h * 0.5)

        if eff_rx <= 1e-6 || eff_ry <= 1e-6
          p0 = tf.apply(Vec2.new(x, y))
          p1 = tf.apply(Vec2.new(x + w, y))
          p2 = tf.apply(Vec2.new(x + w, y + h))
          p3 = tf.apply(Vec2.new(x, y + h))
          emit_line(p0, p1, out_curves)
          emit_line(p1, p2, out_curves)
          emit_line(p2, p3, out_curves)
          emit_line(p3, p0, out_curves)
        else
          d = String.build do |io|
            io << "M " << (x + eff_rx) << " " << y
            io << " H " << (x + w - eff_rx)
            io << " A " << eff_rx << " " << eff_ry << " 0 0 1 " << (x + w) << " " << (y + eff_ry)
            io << " V " << (y + h - eff_ry)
            io << " A " << eff_rx << " " << eff_ry << " 0 0 1 " << (x + w - eff_rx) << " " << (y + h)
            io << " H " << (x + eff_rx)
            io << " A " << eff_rx << " " << eff_ry << " 0 0 1 " << x << " " << (y + h - eff_ry)
            io << " V " << (y + eff_ry)
            io << " A " << eff_rx << " " << eff_ry << " 0 0 1 " << (x + eff_rx) << " " << y << " Z"
          end
          parse_path_data(d, tf, tolerance, out_curves)
        end
      end

      private def self.add_ellipse_curves(
        cx : Float64,
        cy : Float64,
        rx : Float64,
        ry : Float64,
        tf : Mat2D,
        tolerance : Float64,
        out_curves : Array(QuadCurve),
      ) : Nil
        return if rx <= 0.0 || ry <= 0.0
        d = "M #{cx + rx} #{cy} A #{rx} #{ry} 0 1 0 #{cx - rx} #{cy} A #{rx} #{ry} 0 1 0 #{cx + rx} #{cy} Z"
        parse_path_data(d, tf, tolerance, out_curves)
      end

      private def self.add_poly_curves(
        pts_str : String,
        close : Bool,
        tf : Mat2D,
        out_curves : Array(QuadCurve),
      ) : Nil
        nums = pts_str.split(/[\s,]+/, remove_empty: true).compact_map(&.to_f64?)
        return if nums.size < 4
        pts = [] of Vec2
        idx = 0
        while idx + 1 < nums.size
          pts << tf.apply(Vec2.new(nums[idx], nums[idx + 1]))
          idx += 2
        end
        return if pts.size < 2
        (pts.size - 1).times do |p_idx|
          emit_line(pts[p_idx], pts[p_idx + 1], out_curves)
        end
        emit_line(pts.last, pts.first, out_curves) if close
      end

      private def self.tokenize_path(d : String) : Array(String)
        tokens = [] of String
        d.scan(/[a-zA-Z]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/) do |match|
          tokens << match[0]
        end
        tokens
      end

      private def self.parse_path_data(
        d : String,
        tf : Mat2D,
        tolerance : Float64,
        out_curves : Array(QuadCurve),
      ) : Nil
        tokens = tokenize_path(d)
        idx = 0
        cur = Vec2.new(0.0, 0.0)
        start = Vec2.new(0.0, 0.0)
        last_ctrl_q : Vec2? = nil
        last_ctrl_c : Vec2? = nil
        cmd = '\0'

        while idx < tokens.size
          tok = tokens[idx]
          if tok.size == 1 && tok[0].ascii_letter?
            cmd = tok[0]
            idx += 1
          elsif cmd == '\0'
            idx += 1
            next
          end

          case cmd
          when 'M', 'm'
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless x && y
            nxt = cmd == 'm' ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            cur = nxt
            start = nxt
            cmd = cmd == 'm' ? 'l' : 'L'
            last_ctrl_q = nil
            last_ctrl_c = nil
          when 'L', 'l'
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless x && y
            nxt = cmd == 'l' ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            emit_line(tf.apply(cur), tf.apply(nxt), out_curves)
            cur = nxt
            last_ctrl_q = nil
            last_ctrl_c = nil
          when 'H', 'h'
            x = read_num(tokens, pointerof(idx))
            break unless x
            nxt = Vec2.new(cmd == 'h' ? cur.x + x : x, cur.y)
            emit_line(tf.apply(cur), tf.apply(nxt), out_curves)
            cur = nxt
            last_ctrl_q = nil
            last_ctrl_c = nil
          when 'V', 'v'
            y = read_num(tokens, pointerof(idx))
            break unless y
            nxt = Vec2.new(cur.x, cmd == 'v' ? cur.y + y : y)
            emit_line(tf.apply(cur), tf.apply(nxt), out_curves)
            cur = nxt
            last_ctrl_q = nil
            last_ctrl_c = nil
          when 'Q', 'q'
            qx = read_num(tokens, pointerof(idx))
            qy = read_num(tokens, pointerof(idx))
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless qx && qy && x && y
            rel = cmd == 'q'
            ctrl = rel ? Vec2.new(cur.x + qx, cur.y + qy) : Vec2.new(qx, qy)
            nxt = rel ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            out_curves << QuadCurve.new(tf.apply(cur), tf.apply(ctrl), tf.apply(nxt))
            cur = nxt
            last_ctrl_q = ctrl
            last_ctrl_c = nil
          when 'T', 't'
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless x && y
            ctrl = if prev = last_ctrl_q
                     Vec2.new(cur.x * 2.0 - prev.x, cur.y * 2.0 - prev.y)
                   else
                     cur
                   end
            nxt = cmd == 't' ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            out_curves << QuadCurve.new(tf.apply(cur), tf.apply(ctrl), tf.apply(nxt))
            cur = nxt
            last_ctrl_q = ctrl
            last_ctrl_c = nil
          when 'C', 'c'
            x1 = read_num(tokens, pointerof(idx))
            y1 = read_num(tokens, pointerof(idx))
            x2 = read_num(tokens, pointerof(idx))
            y2 = read_num(tokens, pointerof(idx))
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless x1 && y1 && x2 && y2 && x && y
            rel = cmd == 'c'
            c1 = rel ? Vec2.new(cur.x + x1, cur.y + y1) : Vec2.new(x1, y1)
            c2 = rel ? Vec2.new(cur.x + x2, cur.y + y2) : Vec2.new(x2, y2)
            nxt = rel ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            emit_cubic(tf.apply(cur), tf.apply(c1), tf.apply(c2), tf.apply(nxt), tolerance, out_curves, 0)
            cur = nxt
            last_ctrl_c = c2
            last_ctrl_q = nil
          when 'S', 's'
            x2 = read_num(tokens, pointerof(idx))
            y2 = read_num(tokens, pointerof(idx))
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless x2 && y2 && x && y
            rel = cmd == 's'
            c1 = if prev = last_ctrl_c
                   Vec2.new(cur.x * 2.0 - prev.x, cur.y * 2.0 - prev.y)
                 else
                   cur
                 end
            c2 = rel ? Vec2.new(cur.x + x2, cur.y + y2) : Vec2.new(x2, y2)
            nxt = rel ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            emit_cubic(tf.apply(cur), tf.apply(c1), tf.apply(c2), tf.apply(nxt), tolerance, out_curves, 0)
            cur = nxt
            last_ctrl_c = c2
            last_ctrl_q = nil
          when 'A', 'a'
            rx = read_num(tokens, pointerof(idx))
            ry = read_num(tokens, pointerof(idx))
            xrot = read_num(tokens, pointerof(idx))
            large = read_num(tokens, pointerof(idx))
            sweep = read_num(tokens, pointerof(idx))
            x = read_num(tokens, pointerof(idx))
            y = read_num(tokens, pointerof(idx))
            break unless rx && ry && xrot && large && sweep && x && y
            nxt = cmd == 'a' ? Vec2.new(cur.x + x, cur.y + y) : Vec2.new(x, y)
            emit_arc(cur, nxt, rx, ry, xrot, large != 0.0, sweep != 0.0, tf, tolerance, out_curves)
            cur = nxt
            last_ctrl_q = nil
            last_ctrl_c = nil
          when 'Z', 'z'
            if (cur - start).length > 1e-6
              emit_line(tf.apply(cur), tf.apply(start), out_curves)
            end
            cur = start
            last_ctrl_q = nil
            last_ctrl_c = nil
          else
            idx += 1
          end
        end
      end

      private def self.read_num(tokens : Array(String), idx_ptr : Int32*) : Float64?
        idx = idx_ptr.value
        return if idx >= tokens.size
        tok = tokens[idx]
        return if tok.size == 1 && tok[0].ascii_letter?
        val = tok.to_f64?
        if val
          idx_ptr.value = idx + 1
          val
        end
      end

      private def self.emit_line(p0 : Vec2, p1 : Vec2, out_curves : Array(QuadCurve)) : Nil
        return if (p1 - p0).length < 1e-7
        out_curves << QuadCurve.new(p0, (p0 + p1) * 0.5, p1)
      end

      private def self.emit_cubic(
        p0 : Vec2,
        p1 : Vec2,
        p2 : Vec2,
        p3 : Vec2,
        tolerance : Float64,
        out_curves : Array(QuadCurve),
        depth : Int32,
      ) : Nil
        err_vec = p3 - p2 * 3.0 + p1 * 3.0 - p0
        err = (Math.sqrt(3.0) / 36.0) * err_vec.length
        if err <= tolerance || depth >= 8
          q_ctrl = Vec2.new(
            0.75 * (p1.x + p2.x) - 0.25 * (p0.x + p3.x),
            0.75 * (p1.y + p2.y) - 0.25 * (p0.y + p3.y)
          )
          out_curves << QuadCurve.new(p0, q_ctrl, p3)
          return
        end

        m01 = p0.lerp(p1, 0.5)
        m12 = p1.lerp(p2, 0.5)
        m23 = p2.lerp(p3, 0.5)
        q012 = m01.lerp(m12, 0.5)
        q123 = m12.lerp(m23, 0.5)
        mid = q012.lerp(q123, 0.5)
        emit_cubic(p0, m01, q012, mid, tolerance, out_curves, depth + 1)
        emit_cubic(mid, q123, m23, p3, tolerance, out_curves, depth + 1)
      end

      private def self.emit_arc(
        p0 : Vec2,
        p1 : Vec2,
        rx_in : Float64,
        ry_in : Float64,
        xrot_deg : Float64,
        large_arc : Bool,
        sweep : Bool,
        tf : Mat2D,
        tolerance : Float64,
        out_curves : Array(QuadCurve),
      ) : Nil
        return if (p1 - p0).length < 1e-7
        if rx_in.abs < 1e-7 || ry_in.abs < 1e-7
          emit_line(tf.apply(p0), tf.apply(p1), out_curves)
          return
        end

        rx = rx_in.abs
        ry = ry_in.abs
        phi = xrot_deg * Math::PI / 180.0
        cos_p = Math.cos(phi)
        sin_p = Math.sin(phi)

        dx2 = (p0.x - p1.x) * 0.5
        dy2 = (p0.y - p1.y) * 0.5
        x1p = cos_p * dx2 + sin_p * dy2
        y1p = -sin_p * dx2 + cos_p * dy2

        lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lam > 1.0
          s_lam = Math.sqrt(lam)
          rx *= s_lam
          ry *= s_lam
        end

        rx2 = rx * rx
        ry2 = ry * ry
        x1p2 = x1p * x1p
        y1p2 = y1p * y1p
        denom = rx2 * y1p2 + ry2 * x1p2
        num = Math.max(0.0, rx2 * ry2 - denom)
        factor = denom > 1e-12 ? Math.sqrt(num / denom) : 0.0
        factor = -factor if large_arc == sweep

        cxp = factor * (rx * y1p) / ry
        cyp = factor * -(ry * x1p) / rx
        cx = cos_p * cxp - sin_p * cyp + (p0.x + p1.x) * 0.5
        cy = sin_p * cxp + cos_p * cyp + (p0.y + p1.y) * 0.5

        theta1 = vec_angle(1.0, 0.0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        dtheta = vec_angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        dtheta -= Math::TAU if !sweep && dtheta > 0.0
        dtheta += Math::TAU if sweep && dtheta < 0.0

        segs = Math.max(1, (dtheta.abs / (Math::PI * 0.5)).ceil.to_i32)
        delta = dtheta / segs.to_f64
        alpha = (4.0 / 3.0) * Math.tan(delta * 0.25)

        cur_theta = theta1
        segs.times do
          next_theta = cur_theta + delta
          cos_t1 = Math.cos(cur_theta)
          sin_t1 = Math.sin(cur_theta)
          cos_t2 = Math.cos(next_theta)
          sin_t2 = Math.sin(next_theta)

          e1x = cos_t1 - alpha * sin_t1
          e1y = sin_t1 + alpha * cos_t1
          e2x = cos_t2 + alpha * sin_t2
          e2y = sin_t2 - alpha * cos_t2

          sp = arc_point(cx, cy, rx, ry, cos_p, sin_p, cos_t1, sin_t1)
          c1 = arc_point(cx, cy, rx, ry, cos_p, sin_p, e1x, e1y)
          c2 = arc_point(cx, cy, rx, ry, cos_p, sin_p, e2x, e2y)
          ep = arc_point(cx, cy, rx, ry, cos_p, sin_p, cos_t2, sin_t2)

          emit_cubic(tf.apply(sp), tf.apply(c1), tf.apply(c2), tf.apply(ep), tolerance, out_curves, 0)
          cur_theta = next_theta
        end
      end

      private def self.arc_point(
        cx : Float64,
        cy : Float64,
        rx : Float64,
        ry : Float64,
        cos_p : Float64,
        sin_p : Float64,
        px : Float64,
        py : Float64,
      ) : Vec2
        vx = rx * px
        vy = ry * py
        Vec2.new(cx + cos_p * vx - sin_p * vy, cy + sin_p * vx + cos_p * vy)
      end

      private def self.vec_angle(ux : Float64, uy : Float64, vx : Float64, vy : Float64) : Float64
        dot = ux * vx + uy * vy
        len = Math.sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
        return 0.0 if len <= 1e-12
        ang = Math.acos((dot / len).clamp(-1.0, 1.0))
        (ux * vy - uy * vx) < 0.0 ? -ang : ang
      end

      private def self.write_atomic_text(path : String, content : String) : Nil
        dir = File.dirname(path)
        Strata.mkdir_p(dir) unless dir.empty? || dir == "."
        tmp = File.join(dir, ".#{File.basename(path)}.tmp")
        File.write(tmp, content)
        File.rename(tmp, path)
      end
    end
  end
end
