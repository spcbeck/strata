require "json"
require "luster"
require "./resize"

module Strata
  module Transforms
    # Linear-light 2D UI & sprite look-dev transforms (sharpen, vignette, rounded corners, overlay, outline, drop shadow).
    module LookDev
      enum OverlayFit
        Stretch
        Center
        Cover

        def self.parse(str : String) : OverlayFit
          case str.strip.downcase
          when "stretch"               then Stretch
          when "center", "centered"    then Center
          when "cover", "crop", "fill" then Cover
          else
            raise ValidationError.new("Unsupported overlay fit mode '#{str}' (expected stretch, center, or cover)")
          end
        end

        def label : String
          case self
          in Stretch then "stretch"
          in Center  then "center"
          in Cover   then "cover"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.string(label)
        end

        def self.new(pull : JSON::PullParser) : self
          parse(pull.read_string)
        end
      end

      # Linear-light RGBA color with straight alpha in `[0, 1]`.
      struct Color
        getter r : Float32
        getter g : Float32
        getter b : Float32
        getter a : Float32

        def initialize(@r : Float32, @g : Float32, @b : Float32, @a : Float32 = 1.0_f32)
        end

        def self.parse(hex : String) : Color
          raw = hex.strip
          raw = raw[1..] if raw.starts_with?('#')

          r_byte, g_byte, b_byte, a_byte = case raw.size
                                           when 3
                                             {
                                               parse_nibble(raw[0]),
                                               parse_nibble(raw[1]),
                                               parse_nibble(raw[2]),
                                               255_u8,
                                             }
                                           when 4
                                             {
                                               parse_nibble(raw[0]),
                                               parse_nibble(raw[1]),
                                               parse_nibble(raw[2]),
                                               parse_nibble(raw[3]),
                                             }
                                           when 6
                                             {
                                               parse_byte(raw[0, 2]),
                                               parse_byte(raw[2, 2]),
                                               parse_byte(raw[4, 2]),
                                               255_u8,
                                             }
                                           when 8
                                             {
                                               parse_byte(raw[0, 2]),
                                               parse_byte(raw[2, 2]),
                                               parse_byte(raw[4, 2]),
                                               parse_byte(raw[6, 2]),
                                             }
                                           else
                                             raise ValidationError.new("Invalid hex color '#{hex}' (expected #RGB, #RGBA, #RRGGBB, or #RRGGBBAA)")
                                           end

          new(
            Luster::ColorSpace.srgb_u8_to_linear(r_byte),
            Luster::ColorSpace.srgb_u8_to_linear(g_byte),
            Luster::ColorSpace.srgb_u8_to_linear(b_byte),
            a_byte.to_f32 / 255.0_f32
          )
        rescue ex : ArgumentError
          raise ValidationError.new("Invalid hex color '#{hex}': #{ex.message}")
        end

        private def self.parse_nibble(ch : Char) : UInt8
          val = ch.to_i(16).to_u8
          val * 17_u8
        end

        private def self.parse_byte(pair : String) : UInt8
          pair.to_u8(16)
        end
      end

      def self.gaussian_kernel(sigma : Float64) : Array(Float32)
        raise ValidationError.new("Gaussian blur sigma must be >= 0 (got #{sigma})") if sigma < 0.0
        return [1.0_f32] if sigma == 0.0

        half = Math.max(1, (sigma * 3.0).ceil.to_i32)
        weights = Array(Float64).new(half * 2 + 1, 0.0)
        total = 0.0
        d = -half
        while d <= half
          weight = Math.exp(-0.5 * (d.to_f64 / sigma) ** 2)
          weights[d + half] = weight
          total += weight
          d += 1
        end
        weights.map { |val| (val / total).to_f32 }
      end

      def self.composite_over(
        fg_r : Float32,
        fg_g : Float32,
        fg_b : Float32,
        fg_a : Float32,
        bg_r : Float32,
        bg_g : Float32,
        bg_b : Float32,
        bg_a : Float32,
      ) : {Float32, Float32, Float32, Float32}
        inv_fg = 1.0_f32 - fg_a
        out_a = fg_a + bg_a * inv_fg
        return {0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32} if out_a <= 1e-6_f32

        bg_w = bg_a * inv_fg
        {
          (fg_r * fg_a + bg_r * bg_w) / out_a,
          (fg_g * fg_a + bg_g * bg_w) / out_a,
          (fg_b * fg_a + bg_b * bg_w) / out_a,
          out_a.clamp(0.0_f32, 1.0_f32),
        }
      end

      def self.unsharp_mask(
        image : Luster::Image,
        amount : Float64,
        radius : Float64 = 1.0,
        threshold : Float64 = 0.0,
      ) : Luster::Image
        raise ValidationError.new("sharpen amount must be >= 0 (got #{amount})") if amount < 0.0
        raise ValidationError.new("sharpen radius must be > 0 (got #{radius})") if radius <= 0.0
        raise ValidationError.new("sharpen threshold must be >= 0 (got #{threshold})") if threshold < 0.0
        return image.clone if amount == 0.0

        w = image.width
        h = image.height
        kernel = gaussian_kernel(radius)
        half = kernel.size // 2
        src_pix = image.pixels
        horiz = ::Slice(Float32).new(w * h * 4, 0.0_f32)

        y = 0
        while y < h
          x = 0
          while x < w
            acc_r = 0.0_f32
            acc_g = 0.0_f32
            acc_b = 0.0_f32
            acc_w = 0.0_f32
            k = -half
            while k <= half
              sx = (x + k).clamp(0, w - 1)
              s_idx = (y * w + sx) * 4
              sa = src_pix[s_idx + 3]
              if sa > 0.0_f32
                wt = kernel[k + half] * sa
                acc_r += src_pix[s_idx] * wt
                acc_g += src_pix[s_idx + 1] * wt
                acc_b += src_pix[s_idx + 2] * wt
                acc_w += wt
              end
              k += 1
            end
            h_idx = (y * w + x) * 4
            horiz[h_idx] = acc_r
            horiz[h_idx + 1] = acc_g
            horiz[h_idx + 2] = acc_b
            horiz[h_idx + 3] = acc_w
            x += 1
          end
          y += 1
        end

        dst = Luster::Image.new(w, h, image.color_space)
        dst_pix = dst.pixels
        amt = amount.to_f32
        thresh = threshold.to_f32
        hdr = image.color_space.hdr?

        y = 0
        while y < h
          x = 0
          while x < w
            sum_r = 0.0_f32
            sum_g = 0.0_f32
            sum_b = 0.0_f32
            sum_w = 0.0_f32
            k = -half
            while k <= half
              sy = (y + k).clamp(0, h - 1)
              h_idx = (sy * w + x) * 4
              kw = kernel[k + half]
              sum_r += horiz[h_idx] * kw
              sum_g += horiz[h_idx + 1] * kw
              sum_b += horiz[h_idx + 2] * kw
              sum_w += horiz[h_idx + 3] * kw
              k += 1
            end

            idx = (y * w + x) * 4
            src_r = src_pix[idx]
            src_g = src_pix[idx + 1]
            src_b = src_pix[idx + 2]
            src_a = src_pix[idx + 3]

            if sum_w > 1e-6_f32
              blur_r = sum_r / sum_w
              blur_g = sum_g / sum_w
              blur_b = sum_b / sum_w
              dst_pix[idx] = sharpen_channel(src_r, blur_r, amt, thresh, hdr)
              dst_pix[idx + 1] = sharpen_channel(src_g, blur_g, amt, thresh, hdr)
              dst_pix[idx + 2] = sharpen_channel(src_b, blur_b, amt, thresh, hdr)
            else
              dst_pix[idx] = src_r
              dst_pix[idx + 1] = src_g
              dst_pix[idx + 2] = src_b
            end
            dst_pix[idx + 3] = src_a
            x += 1
          end
          y += 1
        end

        dst
      end

      private def self.sharpen_channel(
        src : Float32,
        blur : Float32,
        amount : Float32,
        threshold : Float32,
        hdr : Bool,
      ) : Float32
        diff = src - blur
        val = (threshold <= 0.0_f32 || diff.abs >= threshold) ? (src + amount * diff) : src
        hdr ? Math.max(0.0_f32, val) : val.clamp(0.0_f32, 1.0_f32)
      end

      def self.vignette(
        image : Luster::Image,
        strength : Float64,
        softness : Float64 = 0.5,
      ) : Luster::Image
        raise ValidationError.new("vignette strength must be within [0, 1] (got #{strength})") if strength < 0.0 || strength > 1.0
        raise ValidationError.new("vignette softness must be within (0, 1] (got #{softness})") if softness <= 0.0 || softness > 1.0
        return image.clone if strength == 0.0

        w = image.width
        h = image.height
        dst = image.clone
        pix = dst.pixels
        inner = 1.0 - softness
        sqrt2 = Math.sqrt(2.0)

        y = 0
        while y < h
          ny = ((y.to_f64 + 0.5) / h.to_f64) * 2.0 - 1.0
          x = 0
          while x < w
            nx = ((x.to_f64 + 0.5) / w.to_f64) * 2.0 - 1.0
            dist = Math.sqrt(nx * nx + ny * ny) / sqrt2
            t = ((dist - inner) / softness).clamp(0.0, 1.0)
            smooth = t * t * (3.0 - 2.0 * t)
            factor = (1.0 - strength * smooth).to_f32

            idx = (y * w + x) * 4
            pix[idx] *= factor
            pix[idx + 1] *= factor
            pix[idx + 2] *= factor
            x += 1
          end
          y += 1
        end

        dst
      end

      def self.round_corners(image : Luster::Image, radius : Float64) : Luster::Image
        raise ValidationError.new("corner_radius must be >= 0 (got #{radius})") if radius < 0.0
        return image.clone if radius == 0.0

        w = image.width
        h = image.height
        rad = Math.min(radius, Math.min(w, h).to_f64 / 2.0)
        hx = w.to_f64 / 2.0
        hy = h.to_f64 / 2.0
        bx = hx - rad
        by = hy - rad

        dst = image.clone
        pix = dst.pixels

        y = 0
        while y < h
          py = (y.to_f64 + 0.5 - hy).abs
          qy = py - by
          x = 0
          while x < w
            px = (x.to_f64 + 0.5 - hx).abs
            qx = px - bx
            outside = Math.sqrt(Math.max(qx, 0.0) ** 2 + Math.max(qy, 0.0) ** 2)
            inside = Math.min(Math.max(qx, qy), 0.0)
            sdf = outside + inside - rad
            cov = (0.5 - sdf).clamp(0.0, 1.0).to_f32

            idx = (y * w + x) * 4
            pix[idx + 3] *= cov
            x += 1
          end
          y += 1
        end

        dst
      end

      def self.outline(
        image : Luster::Image,
        width : Int32,
        color : Color | String = "#000000ff",
        expand : Bool = true,
        alpha_threshold : Float32 = 0.0_f32,
      ) : Luster::Image
        raise ValidationError.new("outline width must be >= 0 (got #{width})") if width < 0
        return image.clone if width == 0

        col = color.is_a?(Color) ? color : Color.parse(color)
        src_w = image.width
        src_h = image.height
        src_pix = image.pixels

        pad = expand ? width : 0
        dst_w = src_w + 2 * pad
        dst_h = src_h + 2 * pad

        offsets = [] of {Int32, Int32, Float32}
        dy = -width
        while dy <= width
          dx = -width
          while dx <= width
            dist = Math.sqrt((dx * dx + dy * dy).to_f64)
            wt = (width.to_f64 + 0.5 - dist).clamp(0.0, 1.0).to_f32
            offsets << {dx, dy, wt} if wt > 0.0_f32
            dx += 1
          end
          dy += 1
        end

        dst = Luster::Image.new(dst_w, dst_h, image.color_space)
        dst_pix = dst.pixels

        y = 0
        while y < dst_h
          sy = y - pad
          x = 0
          while x < dst_w
            sx = x - pad
            fg_r = 0.0_f32
            fg_g = 0.0_f32
            fg_b = 0.0_f32
            fg_a = 0.0_f32
            if sx >= 0 && sx < src_w && sy >= 0 && sy < src_h
              s_idx = (sy * src_w + sx) * 4
              fg_r = src_pix[s_idx]
              fg_g = src_pix[s_idx + 1]
              fg_b = src_pix[s_idx + 2]
              fg_a = src_pix[s_idx + 3]
            end

            d_idx = (y * dst_w + x) * 4
            if fg_a >= 0.9999_f32
              dst_pix[d_idx] = fg_r
              dst_pix[d_idx + 1] = fg_g
              dst_pix[d_idx + 2] = fg_b
              dst_pix[d_idx + 3] = fg_a
            else
              max_a = 0.0_f32
              offsets.each do |offset_tuple|
                odx, ody, owt = offset_tuple
                nx = sx + odx
                ny = sy + ody
                next if nx < 0 || nx >= src_w || ny < 0 || ny >= src_h

                sa = src_pix[(ny * src_w + nx) * 4 + 3]
                next if sa <= 0.0_f32
                next if alpha_threshold > 0.0_f32 && sa <= alpha_threshold

                cand = sa * owt
                max_a = cand if cand > max_a
              end

              out_r, out_g, out_b, out_a = composite_over(
                fg_r, fg_g, fg_b, fg_a,
                col.r, col.g, col.b, max_a * col.a
              )
              dst_pix[d_idx] = out_r
              dst_pix[d_idx + 1] = out_g
              dst_pix[d_idx + 2] = out_b
              dst_pix[d_idx + 3] = out_a
            end
            x += 1
          end
          y += 1
        end

        dst
      end

      def self.drop_shadow(
        image : Luster::Image,
        offset_x : Int32 = 0,
        offset_y : Int32 = 4,
        blur_radius : Float64 = 4.0,
        color : Color | String = "#00000080",
        expand : Bool = true,
      ) : Luster::Image
        raise ValidationError.new("shadow blur_radius must be >= 0 (got #{blur_radius})") if blur_radius < 0.0

        col = color.is_a?(Color) ? color : Color.parse(color)
        src_w = image.width
        src_h = image.height
        src_pix = image.pixels

        blur_pad = blur_radius > 0.0 ? (blur_radius * 3.0).ceil.to_i32 : 0
        if expand
          left_pad = Math.max(0, blur_pad - offset_x)
          right_pad = Math.max(0, blur_pad + offset_x)
          top_pad = Math.max(0, blur_pad - offset_y)
          bottom_pad = Math.max(0, blur_pad + offset_y)
          dst_w = src_w + left_pad + right_pad
          dst_h = src_h + top_pad + bottom_pad
          fg_ox = left_pad
          fg_oy = top_pad
        else
          dst_w = src_w
          dst_h = src_h
          fg_ox = 0
          fg_oy = 0
        end

        shadow_alpha = ::Slice(Float32).new(dst_w * dst_h, 0.0_f32)
        sy = 0
        while sy < src_h
          dy = fg_oy + offset_y + sy
          if dy >= 0 && dy < dst_h
            sx = 0
            while sx < src_w
              dx = fg_ox + offset_x + sx
              if dx >= 0 && dx < dst_w
                shadow_alpha[dy * dst_w + dx] = src_pix[(sy * src_w + sx) * 4 + 3]
              end
              sx += 1
            end
          end
          sy += 1
        end

        if blur_radius > 0.0
          kernel = gaussian_kernel(blur_radius)
          half = kernel.size // 2
          horiz = ::Slice(Float32).new(dst_w * dst_h, 0.0_f32)

          y = 0
          while y < dst_h
            row_base = y * dst_w
            x = 0
            while x < dst_w
              acc = 0.0_f32
              k = -half
              while k <= half
                nx = x + k
                if nx >= 0 && nx < dst_w
                  acc += shadow_alpha[row_base + nx] * kernel[k + half]
                end
                k += 1
              end
              horiz[row_base + x] = acc
              x += 1
            end
            y += 1
          end

          y = 0
          while y < dst_h
            x = 0
            while x < dst_w
              acc = 0.0_f32
              k = -half
              while k <= half
                ny = y + k
                if ny >= 0 && ny < dst_h
                  acc += horiz[ny * dst_w + x] * kernel[k + half]
                end
                k += 1
              end
              shadow_alpha[y * dst_w + x] = acc
              x += 1
            end
            y += 1
          end
        end

        dst = Luster::Image.new(dst_w, dst_h, image.color_space)
        dst_pix = dst.pixels

        y = 0
        while y < dst_h
          sy = y - fg_oy
          x = 0
          while x < dst_w
            sx = x - fg_ox
            fg_r = 0.0_f32
            fg_g = 0.0_f32
            fg_b = 0.0_f32
            fg_a = 0.0_f32
            if sx >= 0 && sx < src_w && sy >= 0 && sy < src_h
              s_idx = (sy * src_w + sx) * 4
              fg_r = src_pix[s_idx]
              fg_g = src_pix[s_idx + 1]
              fg_b = src_pix[s_idx + 2]
              fg_a = src_pix[s_idx + 3]
            end

            bg_a = shadow_alpha[y * dst_w + x] * col.a
            out_r, out_g, out_b, out_a = composite_over(
              fg_r, fg_g, fg_b, fg_a,
              col.r, col.g, col.b, bg_a
            )
            d_idx = (y * dst_w + x) * 4
            dst_pix[d_idx] = out_r
            dst_pix[d_idx + 1] = out_g
            dst_pix[d_idx + 2] = out_b
            dst_pix[d_idx + 3] = out_a
            x += 1
          end
          y += 1
        end

        dst
      end

      def self.overlay(
        base : Luster::Image,
        overlay_image : Luster::Image,
        fit : OverlayFit | String = OverlayFit::Stretch,
        filter : Resize::Filter | String = Resize::Filter::Lanczos,
      ) : Luster::Image
        resolved_fit = fit.is_a?(OverlayFit) ? fit : OverlayFit.parse(fit)
        resolved_filter = filter.is_a?(Resize::Filter) ? filter : Resize::Filter.parse(filter)

        bw = base.width
        bh = base.height
        dst = base.clone
        dst_pix = dst.pixels

        fg, ox, oy = case resolved_fit
                     in .stretch?
                       sized = if overlay_image.width == bw && overlay_image.height == bh
                                 overlay_image
                               else
                                 Resize.call(
                                   overlay_image,
                                   width: bw,
                                   height: bh,
                                   filter: resolved_filter,
                                   fit_mode: Resize::FitMode::Stretch
                                 )
                               end
                       {sized, 0, 0}
                     in .cover?
                       sized = if overlay_image.width == bw && overlay_image.height == bh
                                 overlay_image
                               else
                                 Resize.call(
                                   overlay_image,
                                   width: bw,
                                   height: bh,
                                   filter: resolved_filter,
                                   fit_mode: Resize::FitMode::Cover
                                 )
                               end
                       {sized, 0, 0}
                     in .center?
                       {overlay_image, (bw - overlay_image.width) // 2, (bh - overlay_image.height) // 2}
                     end

        fw = fg.width
        fh = fg.height
        fg_pix = fg.pixels

        y_start = Math.max(0, oy)
        y_end = Math.min(bh, oy + fh)
        x_start = Math.max(0, ox)
        x_end = Math.min(bw, ox + fw)
        return dst if x_start >= x_end || y_start >= y_end

        y = y_start
        while y < y_end
          fy = y - oy
          x = x_start
          while x < x_end
            fx = x - ox
            f_idx = (fy * fw + fx) * 4
            fg_a = fg_pix[f_idx + 3]
            if fg_a > 0.0_f32
              d_idx = (y * bw + x) * 4
              if fg_a >= 0.9999_f32
                dst_pix[d_idx] = fg_pix[f_idx]
                dst_pix[d_idx + 1] = fg_pix[f_idx + 1]
                dst_pix[d_idx + 2] = fg_pix[f_idx + 2]
                dst_pix[d_idx + 3] = 1.0_f32
              else
                out_r, out_g, out_b, out_a = composite_over(
                  fg_pix[f_idx], fg_pix[f_idx + 1], fg_pix[f_idx + 2], fg_a,
                  dst_pix[d_idx], dst_pix[d_idx + 1], dst_pix[d_idx + 2], dst_pix[d_idx + 3]
                )
                dst_pix[d_idx] = out_r
                dst_pix[d_idx + 1] = out_g
                dst_pix[d_idx + 2] = out_b
                dst_pix[d_idx + 3] = out_a
              end
            end
            x += 1
          end
          y += 1
        end

        dst
      end
    end
  end
end
