require "crimage"
require "luster"
require "../errors"

module Strata
  module Transforms
    # Median-cut 8-bit PNG palette quantization with optional Floyd-Steinberg dithering.
    module Quantize
      private record BoxColor, r : UInt8, g : UInt8, b : UInt8, a : UInt8, weight : Int32

      def self.quantize_to_paletted(
        image : Luster::Image,
        max_colors : Int32 = 256,
        dither : Bool = true,
      ) : CrImage::Paletted
        if max_colors < 2 || max_colors > 256
          raise ValidationError.new("quantize_colors must be between 2 and 256 (got #{max_colors})")
        end

        w = image.width
        h = image.height
        total = w * h
        rgba = slice_to_srgb_rgba8(image)

        histogram = {} of UInt32 => Int32
        i = 0
        while i < total
          off = i * 4
          key = pack_rgba(rgba[off], rgba[off + 1], rgba[off + 2], rgba[off + 3])
          histogram[key] = (histogram[key]? || 0) + 1
          i += 1
        end

        if histogram.size <= max_colors
          return exact_paletted(rgba, w, h, histogram)
        end

        has_transparent = histogram.has_key?(0_u32)
        target_opaque = has_transparent ? (max_colors - 1) : max_colors

        opaque_colors = [] of BoxColor
        histogram.each do |packed, weight|
          next if packed == 0_u32
          opaque_colors << BoxColor.new(
            ((packed >> 24) & 0xFF_u32).to_u8,
            ((packed >> 16) & 0xFF_u32).to_u8,
            ((packed >> 8) & 0xFF_u32).to_u8,
            (packed & 0xFF_u32).to_u8,
            weight
          )
        end

        palette_tuples = [] of {UInt8, UInt8, UInt8, UInt8}
        palette_tuples << {0_u8, 0_u8, 0_u8, 0_u8} if has_transparent
        if target_opaque > 0 && !opaque_colors.empty?
          palette_tuples.concat(median_cut(opaque_colors, target_opaque))
        end

        pal_colors = palette_tuples.map do |(r, g, b, a)|
          CrImage::Color::NRGBA.new(r, g, b, a).as(CrImage::Color::Color)
        end
        palette = CrImage::Color::Palette.new(pal_colors)
        indices = Bytes.new(total, 0_u8)

        if dither
          map_dithered(rgba, w, h, palette_tuples, has_transparent, indices)
        else
          map_nearest(rgba, total, palette_tuples, has_transparent, indices)
        end

        CrImage::Paletted.new(indices, w, CrImage.rect(0, 0, w, h), palette)
      end

      def self.write_indexed_png(
        io : IO,
        image : Luster::Image,
        max_colors : Int32 = 256,
        dither : Bool = true,
      ) : Nil
        paletted = quantize_to_paletted(image, max_colors: max_colors, dither: dither)
        CrImage::PNG.write(io, paletted)
      end

      private def self.slice_to_srgb_rgba8(image : Luster::Image) : Bytes
        count = image.width * image.height
        pix = image.pixels
        srgb = image.color_space.srgb?
        rgba = Bytes.new(count * 4, 0_u8)
        i = 0
        while i < count
          off = i * 4
          a_f = pix[off + 3].clamp(0.0_f32, 1.0_f32)
          a_b = (a_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          if a_b == 0_u8
            rgba[off] = 0_u8
            rgba[off + 1] = 0_u8
            rgba[off + 2] = 0_u8
            rgba[off + 3] = 0_u8
          else
            r_f = srgb ? Luster::ColorSpace.linear_to_srgb(pix[off]) : pix[off]
            g_f = srgb ? Luster::ColorSpace.linear_to_srgb(pix[off + 1]) : pix[off + 1]
            b_f = srgb ? Luster::ColorSpace.linear_to_srgb(pix[off + 2]) : pix[off + 2]
            rgba[off] = (r_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
            rgba[off + 1] = (g_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
            rgba[off + 2] = (b_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
            rgba[off + 3] = a_b
          end
          i += 1
        end
        rgba
      end

      private def self.pack_rgba(r : UInt8, g : UInt8, b : UInt8, a : UInt8) : UInt32
        (r.to_u32 << 24) | (g.to_u32 << 16) | (b.to_u32 << 8) | a.to_u32
      end

      private def self.exact_paletted(
        rgba : Bytes,
        w : Int32,
        h : Int32,
        histogram : Hash(UInt32, Int32),
      ) : CrImage::Paletted
        sorted_keys = histogram.keys.sort!
        pal_colors = sorted_keys.map do |packed|
          CrImage::Color::NRGBA.new(
            ((packed >> 24) & 0xFF_u32).to_u8,
            ((packed >> 16) & 0xFF_u32).to_u8,
            ((packed >> 8) & 0xFF_u32).to_u8,
            (packed & 0xFF_u32).to_u8
          ).as(CrImage::Color::Color)
        end
        lookup = {} of UInt32 => UInt8
        sorted_keys.each_with_index { |packed, idx| lookup[packed] = idx.to_u8 }

        total = w * h
        indices = Bytes.new(total, 0_u8)
        i = 0
        while i < total
          off = i * 4
          key = pack_rgba(rgba[off], rgba[off + 1], rgba[off + 2], rgba[off + 3])
          indices[i] = lookup[key]
          i += 1
        end

        CrImage::Paletted.new(indices, w, CrImage.rect(0, 0, w, h), CrImage::Color::Palette.new(pal_colors))
      end

      private def self.median_cut(
        colors : Array(BoxColor),
        max_buckets : Int32,
      ) : Array({UInt8, UInt8, UInt8, UInt8})
        buckets = [colors]

        while buckets.size < max_buckets
          best_idx = -1
          best_score = -1.0
          best_axis = 0

          buckets.each_with_index do |bucket, idx|
            next if bucket.size <= 1
            axis, span = dominant_axis(bucket)
            next if span <= 0.0
            score = span * bucket.size.to_f64
            if score > best_score
              best_score = score
              best_idx = idx
              best_axis = axis
            end
          end

          break if best_idx < 0
          split_target = buckets.delete_at(best_idx)
          split_target.sort_by! do |entry|
            case best_axis
            when 0 then entry.r.to_i32
            when 1 then entry.g.to_i32
            when 2 then entry.b.to_i32
            else        entry.a.to_i32
            end
          end

          total_weight = split_target.sum(&.weight)
          half_weight = total_weight // 2
          accum = 0
          mid = 1
          (0...(split_target.size - 1)).each do |pos|
            accum += split_target[pos].weight
            if accum >= half_weight
              mid = pos + 1
              break
            end
          end

          buckets << split_target[0...mid]
          buckets << split_target[mid..]
        end

        buckets.map do |bucket|
          sum_w = 0_i64
          sum_r = 0_i64
          sum_g = 0_i64
          sum_b = 0_i64
          sum_a = 0_i64
          bucket.each do |entry|
            wt = entry.weight.to_i64
            sum_w += wt
            sum_r += entry.r.to_i64 * wt
            sum_g += entry.g.to_i64 * wt
            sum_b += entry.b.to_i64 * wt
            sum_a += entry.a.to_i64 * wt
          end
          denom = Math.max(1_i64, sum_w)
          {
            (sum_r // denom).clamp(0_i64, 255_i64).to_u8,
            (sum_g // denom).clamp(0_i64, 255_i64).to_u8,
            (sum_b // denom).clamp(0_i64, 255_i64).to_u8,
            (sum_a // denom).clamp(0_i64, 255_i64).to_u8,
          }
        end
      end

      private def self.dominant_axis(bucket : Array(BoxColor)) : {Int32, Float64}
        min_r = 255; max_r = 0
        min_g = 255; max_g = 0
        min_b = 255; max_b = 0
        min_a = 255; max_a = 0

        bucket.each do |entry|
          rv = entry.r.to_i32; min_r = rv if rv < min_r; max_r = rv if rv > max_r
          gv = entry.g.to_i32; min_g = gv if gv < min_g; max_g = gv if gv > max_g
          bv = entry.b.to_i32; min_b = bv if bv < min_b; max_b = bv if bv > max_b
          av = entry.a.to_i32; min_a = av if av < min_a; max_a = av if av > max_a
        end

        sr = (max_r - min_r).to_f64 * 0.299
        sg = (max_g - min_g).to_f64 * 0.587
        sb = (max_b - min_b).to_f64 * 0.114
        sa = (max_a - min_a).to_f64 * 0.750

        best_axis = 0
        best_span = sr
        if sg > best_span
          best_axis = 1; best_span = sg
        end
        if sb > best_span
          best_axis = 2; best_span = sb
        end
        if sa > best_span
          best_axis = 3; best_span = sa
        end
        {best_axis, best_span}
      end

      private def self.map_nearest(
        rgba : Bytes,
        total : Int32,
        palette : Array({UInt8, UInt8, UInt8, UInt8}),
        has_transparent : Bool,
        indices : Bytes,
      ) : Nil
        cache = {} of UInt32 => UInt8
        start_idx = has_transparent ? 1 : 0
        i = 0
        while i < total
          off = i * 4
          r = rgba[off]; g = rgba[off + 1]; b = rgba[off + 2]; a = rgba[off + 3]
          if a == 0_u8 && has_transparent
            indices[i] = 0_u8
          else
            key = pack_rgba(r, g, b, a)
            idx = cache[key]?
            unless idx
              idx = nearest_palette_index(r.to_i32, g.to_i32, b.to_i32, a.to_i32, palette, start_idx)
              cache[key] = idx
            end
            indices[i] = idx
          end
          i += 1
        end
      end

      private def self.map_dithered(
        rgba : Bytes,
        w : Int32,
        h : Int32,
        palette : Array({UInt8, UInt8, UInt8, UInt8}),
        has_transparent : Bool,
        indices : Bytes,
      ) : Nil
        total = w * h
        buf = Array(Float32).new(total * 4) { |idx| rgba[idx].to_f32 }
        start_idx = has_transparent ? 1 : 0

        h.times do |y|
          w.times do |x|
            pix_idx = y * w + x
            off = pix_idx * 4
            if rgba[off + 3] == 0_u8 && has_transparent
              indices[pix_idx] = 0_u8
              next
            end

            or = buf[off].clamp(0.0_f32, 255.0_f32)
            og = buf[off + 1].clamp(0.0_f32, 255.0_f32)
            ob = buf[off + 2].clamp(0.0_f32, 255.0_f32)
            oa = buf[off + 3].clamp(0.0_f32, 255.0_f32)

            chosen = nearest_palette_index(or.round.to_i32, og.round.to_i32, ob.round.to_i32, oa.round.to_i32, palette, start_idx)
            indices[pix_idx] = chosen
            pr, pg, pb, pa = palette[chosen]

            er = or - pr.to_f32
            eg = og - pg.to_f32
            eb = ob - pb.to_f32
            ea = oa - pa.to_f32

            diffuse_error(buf, rgba, w, h, x + 1, y, er, eg, eb, ea, 7.0_f32 / 16.0_f32)
            diffuse_error(buf, rgba, w, h, x - 1, y + 1, er, eg, eb, ea, 3.0_f32 / 16.0_f32)
            diffuse_error(buf, rgba, w, h, x, y + 1, er, eg, eb, ea, 5.0_f32 / 16.0_f32)
            diffuse_error(buf, rgba, w, h, x + 1, y + 1, er, eg, eb, ea, 1.0_f32 / 16.0_f32)
          end
        end
      end

      private def self.diffuse_error(
        buf : Array(Float32),
        orig_rgba : Bytes,
        w : Int32,
        h : Int32,
        nx : Int32,
        ny : Int32,
        er : Float32,
        eg : Float32,
        eb : Float32,
        ea : Float32,
        factor : Float32,
      ) : Nil
        return if nx < 0 || nx >= w || ny < 0 || ny >= h
        off = (ny * w + nx) * 4
        return if orig_rgba[off + 3] == 0_u8
        buf[off] += er * factor
        buf[off + 1] += eg * factor
        buf[off + 2] += eb * factor
        buf[off + 3] += ea * factor
      end

      private def self.nearest_palette_index(
        r : Int32,
        g : Int32,
        b : Int32,
        a : Int32,
        palette : Array({UInt8, UInt8, UInt8, UInt8}),
        start_idx : Int32,
      ) : UInt8
        best_idx = start_idx < palette.size ? start_idx : 0
        best_dist = Int64::MAX
        i = best_idx
        while i < palette.size
          pr, pg, pb, pa = palette[i]
          dr = (r - pr.to_i32).to_i64
          dg = (g - pg.to_i32).to_i64
          db = (b - pb.to_i32).to_i64
          da = (a - pa.to_i32).to_i64
          dist = dr * dr + dg * dg + db * db + da * da
          return i.to_u8 if dist == 0
          if dist < best_dist
            best_dist = dist
            best_idx = i
          end
          i += 1
        end
        best_idx.to_u8
      end
    end
  end
end
