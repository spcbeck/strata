require "crimage"
require "digest/sha256"
require "luster"
require "../errors"
require "../geometry"

module Strata
  module Atlas
    # Compact 8-bit non-premultiplied sRGB RGBA pixel buffer (4 bytes/pixel)
    # used inside the atlas packing pipeline to minimize peak memory footprint.
    struct Rgba8Image
      private UNFILLED = 0_u8
      private FILLED   = 1_u8
      private QUEUED   = 2_u8

      getter width : Int32
      getter height : Int32
      getter pixels : Bytes

      def initialize(@width : Int32, @height : Int32, @pixels : Bytes)
      end

      def self.from_luster(image : Luster::Image) : Rgba8Image
        w = image.width
        h = image.height
        buf = Bytes.new(Luster::Codec::Binary.checked_byte_size(w, h, 4), 0_u8)
        Luster::Codec::Binary.encode_rgba8(image, buf, image.color_space.srgb?)
        new(w, h, buf)
      end

      def self.decode_file(path : String) : Rgba8Image
        if File.extname(path).downcase == ".png"
          cr_img = File.open(path, "rb") { |io| CrImage::PNG.read(io) }
          from_crimage(cr_img)
        else
          from_luster(Luster.read(path, color_space: Luster::ColorSpace::SRGB))
        end
      rescue ex : Luster::Error
        raise Strata::Error.new(ex.message || "Failed reading atlas input image '#{path}'")
      rescue ex
        raise Strata::Error.new("Failed reading atlas input image '#{path}': #{ex.message}")
      end

      def self.from_crimage(cr_img : CrImage::Image) : Rgba8Image
        bounds = cr_img.bounds
        w = bounds.width
        h = bounds.height
        raise Error.new("Decoded image has invalid dimensions #{w}x#{h}") if w <= 0 || h <= 0
        total_bytes = Luster::Codec::Binary.checked_byte_size(w, h, 4)

        case cr_img
        when CrImage::NRGBA
          src = cr_img.pix
          stride = cr_img.stride
          row_bytes = w * 4
          if stride == row_bytes && src.size == total_bytes
            return new(w, h, src)
          end
          buf = Bytes.new(total_bytes, 0_u8)
          h.times do |y|
            src[y * stride, row_bytes].copy_to(buf + y * row_bytes)
          end
          new(w, h, buf)
        when CrImage::RGBA
          src = cr_img.pix
          stride = cr_img.stride
          buf = Bytes.new(total_bytes, 0_u8)
          h.times do |y|
            s_row = y * stride
            d_row = y * w * 4
            w.times do |x|
              s = s_row + x * 4
              d = d_row + x * 4
              a_b = src[s + 3]
              if a_b == 255_u8
                buf[d] = src[s]
                buf[d + 1] = src[s + 1]
                buf[d + 2] = src[s + 2]
                buf[d + 3] = 255_u8
              elsif a_b > 0_u8
                a32 = a_b.to_u32
                half_a = a32 // 2_u32
                buf[d] = ((src[s].to_u32 * 255_u32 + half_a) // a32).clamp(0_u32, 255_u32).to_u8
                buf[d + 1] = ((src[s + 1].to_u32 * 255_u32 + half_a) // a32).clamp(0_u32, 255_u32).to_u8
                buf[d + 2] = ((src[s + 2].to_u32 * 255_u32 + half_a) // a32).clamp(0_u32, 255_u32).to_u8
                buf[d + 3] = a_b
              end
            end
          end
          new(w, h, buf)
        when CrImage::Gray
          src = cr_img.pix
          stride = cr_img.stride
          buf = Bytes.new(total_bytes, 0_u8)
          h.times do |y|
            s_row = y * stride
            d_row = y * w * 4
            w.times do |x|
              g = src[s_row + x]
              d = d_row + x * 4
              buf[d] = g
              buf[d + 1] = g
              buf[d + 2] = g
              buf[d + 3] = 255_u8
            end
          end
          new(w, h, buf)
        when CrImage::Paletted
          palette = cr_img.palette
          pal_count = palette.size
          raise Error.new("Paletted image has empty palette") if pal_count == 0
          pal_bytes = Bytes.new(pal_count * 4, 0_u8)
          palette.each_with_index do |color, p_idx|
            off = p_idx * 4
            case color
            when CrImage::Color::NRGBA
              pal_bytes[off] = color.r
              pal_bytes[off + 1] = color.g
              pal_bytes[off + 2] = color.b
              pal_bytes[off + 3] = color.a
            else
              cr_r, cr_g, cr_b, cr_a = color.rgba
              a_b = (cr_a >> 8).to_u8
              if cr_a == 65535_u32
                pal_bytes[off] = (cr_r >> 8).to_u8
                pal_bytes[off + 1] = (cr_g >> 8).to_u8
                pal_bytes[off + 2] = (cr_b >> 8).to_u8
                pal_bytes[off + 3] = 255_u8
              elsif cr_a > 0_u32
                half_a = cr_a // 2_u32
                pal_bytes[off] = ((cr_r * 255_u32 + half_a) // cr_a).clamp(0_u32, 255_u32).to_u8
                pal_bytes[off + 1] = ((cr_g * 255_u32 + half_a) // cr_a).clamp(0_u32, 255_u32).to_u8
                pal_bytes[off + 2] = ((cr_b * 255_u32 + half_a) // cr_a).clamp(0_u32, 255_u32).to_u8
                pal_bytes[off + 3] = a_b
              end
            end
          end

          src = cr_img.pix
          stride = cr_img.stride
          buf = Bytes.new(total_bytes, 0_u8)
          h.times do |y|
            s_row = y * stride
            d_row = y * w * 4
            w.times do |x|
              pal_idx = src[s_row + x].to_i32
              raise Error.new("Palette index #{pal_idx} out of bounds (palette size #{pal_count})") if pal_idx >= pal_count
              p_off = pal_idx * 4
              d = d_row + x * 4
              buf[d] = pal_bytes.unsafe_fetch(p_off)
              buf[d + 1] = pal_bytes.unsafe_fetch(p_off + 1)
              buf[d + 2] = pal_bytes.unsafe_fetch(p_off + 2)
              buf[d + 3] = pal_bytes.unsafe_fetch(p_off + 3)
            end
          end
          new(w, h, buf)
        else
          from_luster(Luster::Codec::CrImageAdapter.from_crimage(cr_img, Luster::ColorSpace::SRGB))
        end
      end

      def self.min_opaque_alpha(alpha_threshold : Float32) : UInt8?
        256.times do |a|
          return a.to_u8 if (a.to_f32 / 255.0_f32) > alpha_threshold
        end
        nil
      end

      def trim(alpha_threshold : Float32 = 0.0_f32) : {Rgba8Image, TrimBounds}
        min_a = Rgba8Image.min_opaque_alpha(alpha_threshold)
        unless min_a
          bounds = TrimBounds.new(orig_w: @width, orig_h: @height, crop: Rect.new(0, 0, 1, 1))
          return {crop(bounds.crop), bounds}
        end

        min_x = @width
        min_y = @height
        max_x = -1
        max_y = -1
        pix = @pixels

        y = 0
        while y < @height
          off = y * @width * 4 + 3
          x = 0
          while x < @width
            if pix[off] >= min_a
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

        crop_rect = if max_x < min_x || max_y < min_y
                      Rect.new(0, 0, 1, 1)
                    else
                      Rect.new(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
                    end
        bounds = TrimBounds.new(orig_w: @width, orig_h: @height, crop: crop_rect)

        if !bounds.trimmed? && crop_rect.w == @width && crop_rect.h == @height
          return {self, bounds}
        end

        {crop(crop_rect), bounds}
      end

      def crop(rect : Rect) : Rgba8Image
        return self if rect.x == 0 && rect.y == 0 && rect.w == @width && rect.h == @height

        buf = Bytes.new(rect.w * rect.h * 4, 0_u8)
        row_bytes = rect.w * 4
        y = 0
        while y < rect.h
          src_off = ((rect.y + y) * @width + rect.x) * 4
          dst_off = y * row_bytes
          @pixels[src_off, row_bytes].copy_to(buf + dst_off)
          y += 1
        end
        Rgba8Image.new(rect.w, rect.h, buf)
      end

      def compute_anchor_metrics(alpha_threshold : UInt8 = 200_u8, min_row_pixels : Int32 = 2) : AnchorMetrics
        raise ValidationError.new("anchor_min_row_pixels must be >= 1 (got #{min_row_pixels})") if min_row_pixels < 1

        pix = @pixels
        min_x = @width
        min_y = @height
        max_x = -1
        max_y = -1
        foot_y = -1

        y = 0
        while y < @height
          off = y * @width * 4 + 3
          row_hits = 0
          x = 0
          while x < @width
            if pix[off] >= alpha_threshold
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
          empty_foot_y = @height > 0 ? @height - 1 : 0
          return AnchorMetrics.new(Rect.new(0, 0, 0, 0), empty_foot_y, 0.0)
        end

        opaque_bounds = Rect.new(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
        resolved_foot_y = foot_y >= 0 ? foot_y : max_y
        foot_frac = @height > 0 ? ((@height - 1 - resolved_foot_y).to_f64 / @height.to_f64).clamp(0.0, 1.0) : 0.0
        AnchorMetrics.new(opaque_bounds, resolved_foot_y, foot_frac)
      end

      # Dilates RGB values outward into transparent pixels in linear light while storing 8-bit sRGB bytes.
      def bleed(radius : Int32 = 4, alpha_threshold : Float32 = 0.0_f32) : Rgba8Image
        raise ValidationError.new("Bleed radius must be >= 0 (got #{radius})") if radius < 0
        return self if radius == 0

        min_a = Rgba8Image.min_opaque_alpha(alpha_threshold)
        return self unless min_a

        w = @width
        h = @height
        total = w * h
        dst = @pixels.dup
        state = Bytes.new(total, UNFILLED)
        weights = Slice(Float32).new(total, 0.0_f32)

        i = 0
        while i < total
          a_u8 = dst[i * 4 + 3]
          if a_u8 >= min_a
            state[i] = FILLED
            a_w = a_u8.to_f32 / 255.0_f32
            weights[i] = a_w > 0.0_f32 ? a_w : 1.0_f32
          end
          i += 1
        end

        frontier = [] of Int32
        next_frontier = [] of Int32
        wave_rgb = Slice(UInt8).empty
        wave_weights = Slice(Float32).empty
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)

        y = 0
        while y < h
          y_min = y > 0 ? y - 1 : 0
          y_max = y < h - 1 ? y + 1 : h - 1
          x = 0
          while x < w
            idx = y * w + x
            if state[idx] == FILLED
              enqueue_neighbors(x, y, w, y_min, y_max, state, frontier)
            end
            x += 1
          end
          y += 1
        end

        radius.times do |wave_idx|
          break if frontier.empty?

          needed = frontier.size * 3
          wave_rgb = Slice(UInt8).new(needed, 0_u8) if wave_rgb.size < needed
          wave_weights = Slice(Float32).new(frontier.size, 0.0_f32) if wave_weights.size < frontier.size

          frontier.each_with_index do |f_idx, k|
            x = f_idx % w
            y = f_idx // w
            x_min = x > 0 ? x - 1 : 0
            x_max = x < w - 1 ? x + 1 : w - 1
            y_min = y > 0 ? y - 1 : 0
            y_max = y < h - 1 ? y + 1 : h - 1

            sum_r = 0.0_f32
            sum_g = 0.0_f32
            sum_b = 0.0_f32
            sum_w = 0.0_f32
            dist_sum = 0.0_f32

            ny = y_min
            while ny <= y_max
              nx = x_min
              while nx <= x_max
                if nx != x || ny != y
                  n_idx = ny * w + nx
                  if state[n_idx] == FILLED
                    dist_w = (nx == x || ny == y) ? 1.0_f32 : 0.70710678_f32
                    w_n = dist_w * weights[n_idx]
                    p_idx = n_idx * 4
                    sum_r += srgb_lut.unsafe_fetch(dst[p_idx].to_i32) * w_n
                    sum_g += srgb_lut.unsafe_fetch(dst[p_idx + 1].to_i32) * w_n
                    sum_b += srgb_lut.unsafe_fetch(dst[p_idx + 2].to_i32) * w_n
                    sum_w += w_n
                    dist_sum += dist_w
                  end
                end
                nx += 1
              end
              ny += 1
            end

            w_idx = k * 3
            if sum_w > 0.0_f32
              inv = 1.0_f32 / sum_w
              wave_rgb[w_idx] = Luster::ColorSpace.linear_to_srgb_u8(sum_r * inv)
              wave_rgb[w_idx + 1] = Luster::ColorSpace.linear_to_srgb_u8(sum_g * inv)
              wave_rgb[w_idx + 2] = Luster::ColorSpace.linear_to_srgb_u8(sum_b * inv)
              wave_weights[k] = dist_sum > 0.0_f32 ? (sum_w / dist_sum).clamp(0.1_f32, 1.0_f32) : 0.1_f32
            else
              wave_rgb[w_idx] = 0_u8
              wave_rgb[w_idx + 1] = 0_u8
              wave_rgb[w_idx + 2] = 0_u8
              wave_weights[k] = 0.0_f32
            end
          end

          frontier.each_with_index do |f_idx, k|
            p_idx = f_idx * 4
            w_idx = k * 3
            dst[p_idx] = wave_rgb[w_idx]
            dst[p_idx + 1] = wave_rgb[w_idx + 1]
            dst[p_idx + 2] = wave_rgb[w_idx + 2]
            weights[f_idx] = wave_weights[k]
            state[f_idx] = FILLED
          end

          if wave_idx + 1 < radius
            next_frontier.clear
            frontier.each do |f_idx|
              x = f_idx % w
              y = f_idx // w
              y_min = y > 0 ? y - 1 : 0
              y_max = y < h - 1 ? y + 1 : h - 1
              enqueue_neighbors(x, y, w, y_min, y_max, state, next_frontier)
            end
            frontier, next_frontier = next_frontier, frontier
          end
        end

        Rgba8Image.new(w, h, dst)
      end

      def update_digest(digest : Digest::SHA256) : Nil
        digest.update("#{@width}x#{@height}:")
        digest.update(@pixels)
      end

      private def enqueue_neighbors(
        x : Int32,
        y : Int32,
        w : Int32,
        y_min : Int32,
        y_max : Int32,
        state : Bytes,
        frontier : Array(Int32),
      ) : Nil
        x_min = x > 0 ? x - 1 : 0
        x_max = x < w - 1 ? x + 1 : w - 1
        ny = y_min
        while ny <= y_max
          nx = x_min
          while nx <= x_max
            if nx != x || ny != y
              n_idx = ny * w + nx
              if state[n_idx] == UNFILLED
                state[n_idx] = QUEUED
                frontier << n_idx
              end
            end
            nx += 1
          end
          ny += 1
        end
      end
    end
  end
end
