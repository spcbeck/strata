require "json"
require "luster"

module Strata
  module Transforms
    # 2D sprite & UI resizer adding crisp `nearest` pixel-art scaling and POT snapping on top of `luster`.
    module Resize
      enum Filter
        Lanczos
        Bicubic
        Bilinear
        Box
        Nearest

        def self.parse(str : String) : Filter
          case str.strip.downcase
          when "lanczos", "lanczos3" then Lanczos
          when "bicubic", "cubic"    then Bicubic
          when "bilinear", "linear"  then Bilinear
          when "box"                 then Box
          when "nearest", "point"    then Nearest
          else
            raise ValidationError.new("Unsupported resize filter '#{str}' (expected lanczos, bicubic, bilinear, box, or nearest)")
          end
        end

        def label : String
          case self
          in Lanczos  then "lanczos"
          in Bicubic  then "bicubic"
          in Bilinear then "bilinear"
          in Box      then "box"
          in Nearest  then "nearest"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.string(label)
        end

        def self.new(pull : JSON::PullParser) : self
          parse(pull.read_string)
        end

        def to_luster_filter : Luster::Transforms::Resize::Filter
          case self
          in Lanczos  then Luster::Transforms::Resize::Filter::Lanczos
          in Bicubic  then Luster::Transforms::Resize::Filter::Bicubic
          in Bilinear then Luster::Transforms::Resize::Filter::Bilinear
          in Box      then Luster::Transforms::Resize::Filter::Box
          in Nearest
            raise ValidationError.new("Nearest filter is handled natively by Strata::Transforms::Resize")
          end
        end
      end

      enum PotMode
        Stretch
        Pad
        PadTopLeft

        def self.parse(str : String) : PotMode
          case str.strip.downcase
          when "stretch"                  then Stretch
          when "pad", "pad_center"        then Pad
          when "pad_top_left", "top_left" then PadTopLeft
          else
            raise ValidationError.new("Unsupported POT mode '#{str}' (expected stretch, pad, or pad_top_left)")
          end
        end

        def label : String
          case self
          in Stretch    then "stretch"
          in Pad        then "pad"
          in PadTopLeft then "pad_top_left"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.string(label)
        end

        def self.new(pull : JSON::PullParser) : self
          parse(pull.read_string)
        end
      end

      enum FitMode
        Stretch
        Cover
        Contain

        def self.parse(str : String) : FitMode
          case str.strip.downcase
          when "stretch"               then Stretch
          when "cover", "crop", "fill" then Cover
          when "contain", "pad", "fit" then Contain
          else
            raise ValidationError.new("Unsupported fit mode '#{str}' (expected stretch, cover, or contain)")
          end
        end

        def label : String
          case self
          in Stretch then "stretch"
          in Cover   then "cover"
          in Contain then "contain"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.string(label)
        end

        def self.new(pull : JSON::PullParser) : self
          parse(pull.read_string)
        end
      end

      def self.call(
        image : Luster::Image,
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        filter : Filter | String = Filter::Lanczos,
        bleed : Bool = false,
        bleed_radius : Int32 = 4,
        pot : Bool = false,
        alpha_threshold : Float32 = 0.0_f32,
        scale : Float64? = nil,
        pot_mode : PotMode | String = PotMode::Stretch,
        fit_mode : FitMode | String = FitMode::Stretch,
      ) : Luster::Image
        resolved_filter = filter.is_a?(Filter) ? filter : Filter.parse(filter)
        resolved_pot_mode = pot_mode.is_a?(PotMode) ? pot_mode : PotMode.parse(pot_mode)
        resolved_fit_mode = fit_mode.is_a?(FitMode) ? fit_mode : FitMode.parse(fit_mode)
        if sc = scale
          raise ValidationError.new("scale must be positive (got #{sc})") if sc <= 0.0
        end

        src = bleed ? Luster::Transforms::Bleed.call(image, radius: bleed_radius, alpha_threshold: alpha_threshold) : image
        dst_w, dst_h = if (sc = scale) && width.nil? && height.nil?
                         scaled_w = Math.max(1, (src.width.to_f64 * sc).round.to_i32)
                         scaled_h = Math.max(1, (src.height.to_f64 * sc).round.to_i32)
                         Luster::Transforms::Resize.resolve_dimensions(scaled_w, scaled_h, nil, nil, max_size)
                       else
                         Luster::Transforms::Resize.resolve_dimensions(src.width, src.height, width, height, max_size)
                       end

        if pot
          if resolved_pot_mode.stretch?
            dst_w = next_pot(dst_w)
            dst_h = next_pot(dst_h)
            if max_px = max_size
              dst_w = Math.min(dst_w, prev_or_equal_pot(max_px))
              dst_h = Math.min(dst_h, prev_or_equal_pot(max_px))
            end
          elsif max_px = max_size
            cap = prev_or_equal_pot(max_px)
            dst_w, dst_h = Luster::Transforms::Resize.resolve_dimensions(dst_w, dst_h, nil, nil, cap)
          end
        end

        resized = if width && height && !resolved_fit_mode.stretch?
                    apply_fit(
                      src,
                      dst_w,
                      dst_h,
                      resolved_fit_mode,
                      resolved_filter,
                      bleed: bleed && !(pot && !resolved_pot_mode.stretch?),
                      bleed_radius: bleed_radius,
                      alpha_threshold: alpha_threshold
                    )
                  else
                    resize_to(src, dst_w, dst_h, resolved_filter)
                  end

        if pot && !resolved_pot_mode.stretch?
          pot_w = next_pot(dst_w)
          pot_h = next_pot(dst_h)
          if pot_w != dst_w || pot_h != dst_h
            ox = resolved_pot_mode.pad_top_left? ? 0 : (pot_w - dst_w) // 2
            oy = resolved_pot_mode.pad_top_left? ? 0 : (pot_h - dst_h) // 2
            padded = pad_canvas(resized, pot_w, pot_h, ox, oy)
            return bleed ? Luster::Transforms::Bleed.call(padded, radius: bleed_radius, alpha_threshold: alpha_threshold) : padded
          end
        end

        resized
      rescue ex : Luster::Error
        raise ValidationError.new(ex.message || "2D resize failed")
      end

      private def self.resize_to(src : Luster::Image, dst_w : Int32, dst_h : Int32, filter : Filter) : Luster::Image
        if filter.nearest?
          nearest(src, dst_w, dst_h)
        else
          Luster::Transforms::Resize.call(
            src,
            width: dst_w,
            height: dst_h,
            filter: filter.to_luster_filter,
            bleed: false
          )
        end
      end

      private def self.apply_fit(
        src : Luster::Image,
        dst_w : Int32,
        dst_h : Int32,
        fit_mode : FitMode,
        filter : Filter,
        bleed : Bool,
        bleed_radius : Int32,
        alpha_threshold : Float32,
      ) : Luster::Image
        case fit_mode
        in .stretch?
          resize_to(src, dst_w, dst_h, filter)
        in .cover?
          factor = Math.max(dst_w.to_f64 / src.width.to_f64, dst_h.to_f64 / src.height.to_f64)
          scaled_w = Math.max(dst_w, (src.width.to_f64 * factor).round.to_i32)
          scaled_h = Math.max(dst_h, (src.height.to_f64 * factor).round.to_i32)
          scaled = resize_to(src, scaled_w, scaled_h, filter)
          crop_x = (scaled_w - dst_w) // 2
          crop_y = (scaled_h - dst_h) // 2
          pad_canvas(scaled, dst_w, dst_h, -crop_x, -crop_y)
        in .contain?
          factor = Math.min(dst_w.to_f64 / src.width.to_f64, dst_h.to_f64 / src.height.to_f64)
          scaled_w = Math.min(dst_w, Math.max(1, (src.width.to_f64 * factor).round.to_i32))
          scaled_h = Math.min(dst_h, Math.max(1, (src.height.to_f64 * factor).round.to_i32))
          scaled = resize_to(src, scaled_w, scaled_h, filter)
          ox = (dst_w - scaled_w) // 2
          oy = (dst_h - scaled_h) // 2
          padded = pad_canvas(scaled, dst_w, dst_h, ox, oy)
          bleed ? Luster::Transforms::Bleed.call(padded, radius: bleed_radius, alpha_threshold: alpha_threshold) : padded
        end
      end

      def self.pad_canvas(
        image : Luster::Image,
        target_w : Int32,
        target_h : Int32,
        offset_x : Int32 = 0,
        offset_y : Int32 = 0,
      ) : Luster::Image
        raise ValidationError.new("Target dimensions must be positive (got #{target_w}x#{target_h})") if target_w <= 0 || target_h <= 0
        dst = Luster::Image.new(target_w, target_h, image.color_space)
        src_w = image.width
        src_h = image.height
        src_pix = image.pixels
        dst_pix = dst.pixels

        y = 0
        while y < src_h
          dy = offset_y + y
          if dy >= 0 && dy < target_h
            x_start = Math.max(0, -offset_x)
            x_end = Math.min(src_w, target_w - offset_x)
            if x_end > x_start
              src_off = (y * src_w + x_start) * 4
              dst_off = (dy * target_w + offset_x + x_start) * 4
              src_pix[src_off, (x_end - x_start) * 4].copy_to(dst_pix + dst_off)
            end
          end
          y += 1
        end
        dst
      end

      def self.add_margin(image : Luster::Image, margin : Int32) : Luster::Image
        raise ValidationError.new("margin must be >= 0 (got #{margin})") if margin < 0
        return image.clone if margin == 0
        pad_canvas(image, image.width + 2 * margin, image.height + 2 * margin, margin, margin)
      end

      def self.premultiply_alpha(image : Luster::Image) : Luster::Image
        out = image.clone
        pix = out.pixels
        total = out.width * out.height
        i = 0
        while i < total
          idx = i * 4
          a = pix[idx + 3]
          pix[idx] *= a
          pix[idx + 1] *= a
          pix[idx + 2] *= a
          i += 1
        end
        out
      end

      def self.nearest(image : Luster::Image, dst_w : Int32, dst_h : Int32) : Luster::Image
        raise ValidationError.new("Target dimensions must be positive (got #{dst_w}x#{dst_h})") if dst_w <= 0 || dst_h <= 0
        return image.clone if dst_w == image.width && dst_h == image.height

        src_w = image.width
        src_h = image.height
        src_pix = image.pixels
        dst = Luster::Image.new(dst_w, dst_h, image.color_space)
        dst_pix = dst.pixels
        x_lut = Array(Int32).new(dst_w) do |dx|
          ((dx.to_f64 + 0.5) * src_w.to_f64 / dst_w.to_f64).floor.to_i32.clamp(0, src_w - 1)
        end

        y = 0
        while y < dst_h
          sy = ((y.to_f64 + 0.5) * src_h.to_f64 / dst_h.to_f64).floor.to_i32.clamp(0, src_h - 1)
          row_src = sy * src_w
          row_dst = y * dst_w
          x = 0
          while x < dst_w
            src_idx = (row_src + x_lut[x]) * 4
            dst_idx = (row_dst + x) * 4
            dst_pix[dst_idx] = src_pix[src_idx]
            dst_pix[dst_idx + 1] = src_pix[src_idx + 1]
            dst_pix[dst_idx + 2] = src_pix[src_idx + 2]
            dst_pix[dst_idx + 3] = src_pix[src_idx + 3]
            x += 1
          end
          y += 1
        end

        dst
      end

      def self.next_pot(n : Int32) : Int32
        return 1 if n <= 1
        p = 1
        while p < n
          p <<= 1
        end
        p
      end

      def self.prev_or_equal_pot(n : Int32) : Int32
        return 1 if n <= 1
        p = 1
        while (p << 1) <= n
          p <<= 1
        end
        p
      end
    end
  end
end
