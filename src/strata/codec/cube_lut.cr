require "json"
require "luster"
require "../atlas/rgba8"
require "../errors"

module Strata
  module Codec
    # Pure-Crystal Adobe `.cube` 3D LUT parser and linear/sRGB color grading transform.
    module CubeLut
      enum ColorSpace
        SRGB
        Linear

        def self.parse(str : String) : ColorSpace
          case str.strip.downcase
          when "srgb"   then SRGB
          when "linear" then Linear
          else
            raise ValidationError.new("Unsupported LUT color space '#{str}' (expected srgb or linear)")
          end
        end

        def label : String
          case self
          in SRGB   then "srgb"
          in Linear then "linear"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.string(label)
        end

        def self.new(pull : JSON::PullParser) : self
          parse(pull.read_string)
        end
      end

      struct Data
        getter title : String?
        getter size : Int32
        getter domain_min : {Float64, Float64, Float64}
        getter domain_max : {Float64, Float64, Float64}
        getter entries : Array({Float64, Float64, Float64})

        def initialize(
          @size : Int32,
          @entries : Array({Float64, Float64, Float64}),
          @title : String? = nil,
          @domain_min : {Float64, Float64, Float64} = {0.0, 0.0, 0.0},
          @domain_max : {Float64, Float64, Float64} = {1.0, 1.0, 1.0},
        )
        end

        def sample_trilinear(r : Float64, g : Float64, b : Float64) : {Float64, Float64, Float64}
          u = normalize_axis(r, @domain_min[0], @domain_max[0])
          v = normalize_axis(g, @domain_min[1], @domain_max[1])
          w = normalize_axis(b, @domain_min[2], @domain_max[2])

          max_idx = (@size - 1).to_f64
          fx = u * max_idx
          fy = v * max_idx
          fz = w * max_idx

          x0 = Math.min(@size - 1, fx.floor.to_i32)
          y0 = Math.min(@size - 1, fy.floor.to_i32)
          z0 = Math.min(@size - 1, fz.floor.to_i32)
          x1 = Math.min(@size - 1, x0 + 1)
          y1 = Math.min(@size - 1, y0 + 1)
          z1 = Math.min(@size - 1, z0 + 1)

          tx = fx - x0.to_f64
          ty = fy - y0.to_f64
          tz = fz - z0.to_f64

          c000 = entry_at(x0, y0, z0)
          c100 = entry_at(x1, y0, z0)
          c010 = entry_at(x0, y1, z0)
          c110 = entry_at(x1, y1, z0)
          c001 = entry_at(x0, y0, z1)
          c101 = entry_at(x1, y0, z1)
          c011 = entry_at(x0, y1, z1)
          c111 = entry_at(x1, y1, z1)

          r0 = trilinear_comp(c000[0], c100[0], c010[0], c110[0], c001[0], c101[0], c011[0], c111[0], tx, ty, tz)
          g0 = trilinear_comp(c000[1], c100[1], c010[1], c110[1], c001[1], c101[1], c011[1], c111[1], tx, ty, tz)
          b0 = trilinear_comp(c000[2], c100[2], c010[2], c110[2], c001[2], c101[2], c011[2], c111[2], tx, ty, tz)
          {r0, g0, b0}
        end

        private def entry_at(rx : Int32, gy : Int32, bz : Int32) : {Float64, Float64, Float64}
          @entries.unsafe_fetch((bz * @size + gy) * @size + rx)
        end

        private def normalize_axis(val : Float64, min_v : Float64, max_v : Float64) : Float64
          span = max_v - min_v
          return 0.0 if span.abs < 1e-9
          ((val - min_v) / span).clamp(0.0, 1.0)
        end

        private def trilinear_comp(
          c000 : Float64,
          c100 : Float64,
          c010 : Float64,
          c110 : Float64,
          c001 : Float64,
          c101 : Float64,
          c011 : Float64,
          c111 : Float64,
          tx : Float64,
          ty : Float64,
          tz : Float64,
        ) : Float64
          x00 = c000 + (c100 - c000) * tx
          x10 = c010 + (c110 - c010) * tx
          x01 = c001 + (c101 - c001) * tx
          x11 = c011 + (c111 - c011) * tx
          y0 = x00 + (x10 - x00) * ty
          y1 = x01 + (x11 - x01) * ty
          y0 + (y1 - y0) * tz
        end
      end

      def self.validate_strength!(strength : Float64) : Nil
        if !strength.finite? || strength < 0.0 || strength > 1.0
          raise ValidationError.new("lut_strength must be within [0, 1] (got #{strength})")
        end
      end

      def self.load_file(path : String) : Data
        raise ValidationError.new("LUT .cube file not found: '#{path}'") unless File.file?(path)
        parse(File.read(path), source_label: path)
      rescue ex : ValidationError
        raise ex
      rescue ex : File::Error
        raise ValidationError.new("Failed to read LUT file '#{path}': #{ex.message}")
      end

      def self.parse(content : String, source_label : String = "<cube>") : Data
        title : String? = nil
        size : Int32? = nil
        domain_min = {0.0, 0.0, 0.0}
        domain_max = {1.0, 1.0, 1.0}
        entries = [] of {Float64, Float64, Float64}

        content.each_line do |raw_line|
          stripped = strip_comment(raw_line).strip
          next if stripped.empty?

          if stripped.starts_with?("TITLE")
            title = parse_title(stripped)
          elsif stripped.starts_with?("LUT_3D_SIZE")
            size = parse_cube_size(stripped, source_label)
          elsif stripped.starts_with?("LUT_1D_SIZE")
            raise ValidationError.new("1D LUT_1D_SIZE is not supported in '#{source_label}' (expected LUT_3D_SIZE)")
          elsif stripped.starts_with?("DOMAIN_MIN")
            domain_min = parse_vec3(stripped, "DOMAIN_MIN", source_label)
          elsif stripped.starts_with?("DOMAIN_MAX")
            domain_max = parse_vec3(stripped, "DOMAIN_MAX", source_label)
          else
            parts = stripped.split(/\s+/, remove_empty: true)
            unless parts.size == 3
              raise ValidationError.new("Invalid RGB triplet '#{stripped}' in '#{source_label}'")
            end
            entries << {
              parse_float!(parts[0], source_label),
              parse_float!(parts[1], source_label),
              parse_float!(parts[2], source_label),
            }
          end
        end

        n = size || raise ValidationError.new("Missing LUT_3D_SIZE in '#{source_label}'")
        expected = n * n * n
        unless entries.size == expected
          raise ValidationError.new("LUT '#{source_label}' expected #{expected} entries for size #{n}^3, got #{entries.size}")
        end

        Data.new(
          size: n,
          entries: entries,
          title: title,
          domain_min: domain_min,
          domain_max: domain_max
        )
      end

      # Applies a `.cube` 3D LUT to a `Luster::Image`, blending strength in linear light
      # and leaving fully transparent (`alpha == 0`) RGB untouched to preserve bleed edges.
      def self.apply_image(
        image : Luster::Image,
        lut : Data,
        strength : Float64 = 1.0,
        space : ColorSpace = ColorSpace::SRGB,
      ) : Luster::Image
        validate_strength!(strength)
        return image.clone if strength == 0.0

        dst = image.clone
        pix = dst.pixels
        total = dst.width * dst.height
        hdr = dst.color_space.hdr?
        mix = strength.to_f32
        srgb_lut_space = space.srgb?

        i = 0
        while i < total
          off = i * 4
          if pix[off + 3] > 0.0_f32
            lr = pix[off]
            lg = pix[off + 1]
            lb = pix[off + 2]

            gr, gg, gb = if srgb_lut_space
                           sr = Luster::ColorSpace.linear_to_srgb(lr.clamp(0.0_f32, 1.0_f32)).to_f64
                           sg = Luster::ColorSpace.linear_to_srgb(lg.clamp(0.0_f32, 1.0_f32)).to_f64
                           sb = Luster::ColorSpace.linear_to_srgb(lb.clamp(0.0_f32, 1.0_f32)).to_f64
                           lut_r, lut_g, lut_b = lut.sample_trilinear(sr, sg, sb)
                           {
                             Luster::ColorSpace.srgb_to_linear(lut_r.to_f32),
                             Luster::ColorSpace.srgb_to_linear(lut_g.to_f32),
                             Luster::ColorSpace.srgb_to_linear(lut_b.to_f32),
                           }
                         else
                           lut_r, lut_g, lut_b = lut.sample_trilinear(lr.to_f64, lg.to_f64, lb.to_f64)
                           {lut_r.to_f32, lut_g.to_f32, lut_b.to_f32}
                         end

            out_r = lr + (gr - lr) * mix
            out_g = lg + (gg - lg) * mix
            out_b = lb + (gb - lb) * mix
            if hdr
              pix[off] = Math.max(0.0_f32, out_r)
              pix[off + 1] = Math.max(0.0_f32, out_g)
              pix[off + 2] = Math.max(0.0_f32, out_b)
            else
              pix[off] = out_r.clamp(0.0_f32, 1.0_f32)
              pix[off + 1] = out_g.clamp(0.0_f32, 1.0_f32)
              pix[off + 2] = out_b.clamp(0.0_f32, 1.0_f32)
            end
          end
          i += 1
        end

        dst
      end

      # Low-RAM `.cube` 3D LUT transform for non-premultiplied sRGB RGBA8 atlas buffers.
      # Blends strength in linear light and skips `alpha == 0` pixels.
      def self.apply_rgba8(
        image : Atlas::Rgba8Image,
        lut : Data,
        strength : Float64 = 1.0,
        space : ColorSpace = ColorSpace::SRGB,
      ) : Atlas::Rgba8Image
        validate_strength!(strength)
        return image if strength == 0.0

        src = image.pixels
        out_bytes = src.dup
        total = image.width * image.height
        srgb_to_lin_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        inv_255 = 1.0 / 255.0
        mix = strength.to_f32
        srgb_lut_space = space.srgb?

        i = 0
        while i < total
          off = i * 4
          if src[off + 3] > 0_u8
            rb = src[off].to_i32
            gb = src[off + 1].to_i32
            bb = src[off + 2].to_i32
            lr = srgb_to_lin_lut.unsafe_fetch(rb)
            lg = srgb_to_lin_lut.unsafe_fetch(gb)
            lb = srgb_to_lin_lut.unsafe_fetch(bb)

            gr, gg, gb_lin = if srgb_lut_space
                               lut_r, lut_g, lut_b = lut.sample_trilinear(rb.to_f64 * inv_255, gb.to_f64 * inv_255, bb.to_f64 * inv_255)
                               {
                                 Luster::ColorSpace.srgb_to_linear(lut_r.clamp(0.0, 1.0).to_f32),
                                 Luster::ColorSpace.srgb_to_linear(lut_g.clamp(0.0, 1.0).to_f32),
                                 Luster::ColorSpace.srgb_to_linear(lut_b.clamp(0.0, 1.0).to_f32),
                               }
                             else
                               lut_r, lut_g, lut_b = lut.sample_trilinear(lr.to_f64, lg.to_f64, lb.to_f64)
                               {lut_r.to_f32, lut_g.to_f32, lut_b.to_f32}
                             end

            out_r = (lr + (gr - lr) * mix).clamp(0.0_f32, 1.0_f32)
            out_g = (lg + (gg - lg) * mix).clamp(0.0_f32, 1.0_f32)
            out_b = (lb + (gb_lin - lb) * mix).clamp(0.0_f32, 1.0_f32)

            out_bytes[off] = Luster::ColorSpace.linear_to_srgb_u8(out_r)
            out_bytes[off + 1] = Luster::ColorSpace.linear_to_srgb_u8(out_g)
            out_bytes[off + 2] = Luster::ColorSpace.linear_to_srgb_u8(out_b)
          end
          i += 1
        end

        Atlas::Rgba8Image.new(image.width, image.height, out_bytes)
      end

      private def self.strip_comment(line : String) : String
        idx = line.index('#')
        idx ? line[0...idx] : line
      end

      private def self.parse_title(line : String) : String
        rest = line.sub(/\ATITLE\s*/, "").strip
        rest.strip('"')
      end

      private def self.parse_cube_size(line : String, label : String) : Int32
        parts = line.split(/\s+/, remove_empty: true)
        raise ValidationError.new("Malformed LUT_3D_SIZE in '#{label}'") unless parts.size == 2
        val = parts[1].to_i32? || raise ValidationError.new("Invalid integer in LUT_3D_SIZE in '#{label}'")
        raise ValidationError.new("LUT_3D_SIZE must be between 2 and 128 (got #{val}) in '#{label}'") if val < 2 || val > 128
        val
      end

      private def self.parse_vec3(line : String, key : String, label : String) : {Float64, Float64, Float64}
        parts = line.split(/\s+/, remove_empty: true)
        raise ValidationError.new("Malformed #{key} in '#{label}'") unless parts.size == 4
        {
          parse_float!(parts[1], label),
          parse_float!(parts[2], label),
          parse_float!(parts[3], label),
        }
      end

      private def self.parse_float!(token : String, label : String) : Float64
        token.to_f64? || raise ValidationError.new("Invalid number '#{token}' in '#{label}'")
      end
    end
  end
end
