require "luster"

module Strata
  module Transforms
    # Alpha bounding-box computation, tight sprite trimming, and 2D transparency metrics.
    module Trim
      def self.compute_bounds(image : Luster::Image, alpha_threshold : Float32 = 0.0_f32) : TrimBounds
        w = image.width
        h = image.height
        pix = image.pixels

        min_x = w
        min_y = h
        max_x = -1
        max_y = -1

        y = 0
        while y < h
          off = y * w * 4 + 3
          x = 0
          while x < w
            alpha = pix[off]
            if alpha > alpha_threshold
              min_x = x if x < min_x
              max_x = x if x > max_x
              min_y = y if y < min_y
              max_y = y if y > max_y
            end
            off += 4
            x += 1
          end
          y += 1
        end

        crop = if max_x < min_x || max_y < min_y
                 Rect.new(0, 0, 1, 1)
               else
                 Rect.new(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
               end

        TrimBounds.new(orig_w: w, orig_h: h, crop: crop)
      end

      def self.compute_anchor_metrics(
        image : Luster::Image,
        alpha_threshold : UInt8 = 200_u8,
        min_row_pixels : Int32 = 2,
      ) : AnchorMetrics
        raise ValidationError.new("anchor_min_row_pixels must be >= 1 (got #{min_row_pixels})") if min_row_pixels < 1

        w = image.width
        h = image.height
        pix = image.pixels

        min_x = w
        min_y = h
        max_x = -1
        max_y = -1
        foot_y = -1

        y = 0
        while y < h
          off = y * w * 4 + 3
          row_hits = 0
          x = 0
          while x < w
            alpha_u8 = Luster::Codec::Binary.float_to_u8(pix[off])
            if alpha_u8 >= alpha_threshold
              min_x = x if x < min_x
              max_x = x if x > max_x
              min_y = y if y < min_y
              max_y = y if y > max_y
              row_hits += 1
            end
            off += 4
            x += 1
          end
          foot_y = y if row_hits >= min_row_pixels
          y += 1
        end

        if max_x < min_x || max_y < min_y
          empty_foot_y = h > 0 ? h - 1 : 0
          return AnchorMetrics.new(Rect.new(0, 0, 0, 0), empty_foot_y, 0.0)
        end

        opaque_bounds = Rect.new(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
        resolved_foot_y = foot_y >= 0 ? foot_y : max_y
        foot_frac = h > 0 ? ((h - 1 - resolved_foot_y).to_f64 / h.to_f64).clamp(0.0, 1.0) : 0.0
        AnchorMetrics.new(opaque_bounds, resolved_foot_y, foot_frac)
      end

      def self.trim(image : Luster::Image, alpha_threshold : Float32 = 0.0_f32) : {Luster::Image, TrimBounds}
        bounds = compute_bounds(image, alpha_threshold: alpha_threshold)
        crop = bounds.crop

        if !bounds.trimmed? && crop.w == image.width && crop.h == image.height
          return {image.clone, bounds}
        end

        cropped = Luster::Image.new(crop.w, crop.h, image.color_space)
        src_pix = image.pixels
        dst_pix = cropped.pixels
        src_w = image.width

        y = 0
        while y < crop.h
          src_off = ((crop.y + y) * src_w + crop.x) * 4
          dst_off = y * crop.w * 4
          src_pix[src_off, crop.w * 4].copy_to(dst_pix + dst_off)
          y += 1
        end

        {cropped, bounds}
      end

      def self.analyze(
        image : Luster::Image,
        file_size : Int64 = 0_i64,
        has_alpha_channel : Bool = true,
        alpha_threshold : Float32 = 0.0_f32,
      ) : SpriteMetrics
        w = image.width
        h = image.height
        total_pixels = w.to_i64 * h.to_i64
        pix = image.pixels

        min_x = w
        min_y = h
        max_x = -1
        max_y = -1
        transparent_pixels = 0_i64
        semitransparent_pixels = 0_i64
        uses_transparency = false

        y = 0
        while y < h
          off = y * w * 4 + 3
          x = 0
          while x < w
            alpha = pix[off]
            uses_transparency = true if alpha < (254.5_f32 / 255.0_f32)
            if alpha > (0.5_f32 / 255.0_f32) && alpha < (254.5_f32 / 255.0_f32)
              semitransparent_pixels += 1
            end
            if alpha <= alpha_threshold
              transparent_pixels += 1
            else
              min_x = x if x < min_x
              max_x = x if x > max_x
              min_y = y if y < min_y
              max_y = y if y > max_y
            end
            off += 4
            x += 1
          end
          y += 1
        end

        crop = if max_x < min_x || max_y < min_y
                 Rect.new(0, 0, 1, 1)
               else
                 Rect.new(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
               end

        trim_bounds = TrimBounds.new(orig_w: w, orig_h: h, crop: crop)
        transparent_ratio = total_pixels > 0 ? (transparent_pixels.to_f64 / total_pixels.to_f64) : 0.0
        wasted_margin_ratio = if max_x < min_x || max_y < min_y
                                1.0
                              elsif total_pixels > 0
                                1.0 - (crop.area.to_f64 / total_pixels.to_f64)
                              else
                                0.0
                              end

        SpriteMetrics.new(
          width: w,
          height: h,
          file_size: file_size,
          ram_bytes: total_pixels * 4_i64,
          has_alpha_channel: has_alpha_channel,
          uses_transparency: uses_transparency,
          transparent_pixels: transparent_pixels,
          total_pixels: total_pixels,
          transparent_ratio: transparent_ratio,
          trim_bounds: trim_bounds,
          wasted_margin_ratio: wasted_margin_ratio,
          semitransparent_pixels: semitransparent_pixels
        )
      end
    end
  end
end
