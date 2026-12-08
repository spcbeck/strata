require "luster"

module Strata
  module Transforms
    # 2D sprite & UI resizer adding crisp `nearest` pixel-art scaling and POT snapping on top of `luster`.
    module Resize
      def self.call(
        image : Luster::Image,
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        filter : String = "lanczos",
        bleed : Bool = false,
        bleed_radius : Int32 = 4,
        pot : Bool = false,
      ) : Luster::Image
        src = bleed ? Luster::Transforms::Bleed.call(image, radius: bleed_radius) : image
        dst_w, dst_h = Luster::Transforms::Resize.resolve_dimensions(src.width, src.height, width, height, max_size)

        if pot
          dst_w = next_pot(dst_w)
          dst_h = next_pot(dst_h)
          if max_px = max_size
            dst_w = Math.min(dst_w, prev_or_equal_pot(max_px))
            dst_h = Math.min(dst_h, prev_or_equal_pot(max_px))
          end
        end

        norm_filter = filter.strip.downcase
        if norm_filter == "nearest" || norm_filter == "point"
          return nearest(src, dst_w, dst_h)
        end

        luster_filter = Luster::Transforms::Resize::Filter.parse(norm_filter)
        Luster::Transforms::Resize.call(
          src,
          width: dst_w,
          height: dst_h,
          filter: luster_filter,
          bleed: false
        )
      rescue ex : Luster::Error
        raise ValidationError.new(ex.message || "2D resize failed")
      end

      def self.nearest(image : Luster::Image, dst_w : Int32, dst_h : Int32) : Luster::Image
        raise ValidationError.new("Target dimensions must be positive (got #{dst_w}x#{dst_h})") if dst_w <= 0 || dst_h <= 0
        return image.clone if dst_w == image.width && dst_h == image.height

        src_w = image.width
        src_h = image.height
        src_pix = image.pixels
        dst = Luster::Image.new(dst_w, dst_h, image.color_space)
        dst_pix = dst.pixels

        y = 0
        while y < dst_h
          sy = ((y.to_f64 + 0.5) * src_h.to_f64 / dst_h.to_f64).floor.to_i32.clamp(0, src_h - 1)
          x = 0
          while x < dst_w
            sx = ((x.to_f64 + 0.5) * src_w.to_f64 / dst_w.to_f64).floor.to_i32.clamp(0, src_w - 1)
            src_idx = (sy * src_w + sx) * 4
            dst_idx = (y * dst_w + x) * 4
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
