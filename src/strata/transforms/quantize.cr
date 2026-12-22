require "crimage"
require "json"
require "luster"
require "../codec/fast_png"
require "../codec/palette"
require "../errors"

module Strata
  module Transforms
    # Median-cut 8-bit PNG palette quantization and fixed-palette remapping with
    # optional Floyd-Steinberg or ordered Bayer dithering.
    module Quantize
      enum DitherMode
        None
        FloydSteinberg
        Bayer2
        Bayer4
        Bayer8

        def self.parse(str : String) : DitherMode
          case str.strip.downcase
          when "none", "off"                              then None
          when "floyd-steinberg", "floyd_steinberg", "fs" then FloydSteinberg
          when "bayer2", "bayer2x2"                       then Bayer2
          when "bayer4", "bayer4x4", "bayer"              then Bayer4
          when "bayer8", "bayer8x8"                       then Bayer8
          else
            raise ValidationError.new("Unsupported dither mode '#{str}' (expected none, floyd-steinberg, bayer2, bayer4, or bayer8)")
          end
        end

        def label : String
          case self
          in None           then "none"
          in FloydSteinberg then "floyd-steinberg"
          in Bayer2         then "bayer2"
          in Bayer4         then "bayer4"
          in Bayer8         then "bayer8"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.string(label)
        end

        def self.new(pull : JSON::PullParser) : self
          parse(pull.read_string)
        end
      end

      private BAYER_2 = StaticArray[
        0, 2,
        3, 1,
      ]

      private BAYER_4 = StaticArray[
        0, 8, 2, 10,
        12, 4, 14, 6,
        3, 11, 1, 9,
        15, 7, 13, 5,
      ]

      private BAYER_8 = StaticArray[
        0, 32, 8, 40, 2, 34, 10, 42,
        48, 16, 56, 24, 50, 18, 58, 26,
        12, 44, 4, 36, 14, 46, 6, 38,
        60, 28, 52, 20, 62, 30, 54, 22,
        3, 35, 11, 43, 1, 33, 9, 41,
        51, 19, 59, 27, 49, 17, 57, 25,
        15, 47, 7, 39, 13, 45, 5, 37,
        63, 31, 55, 23, 61, 29, 53, 21,
      ]

      private record BoxColor, r : UInt8, g : UInt8, b : UInt8, a : UInt8, weight : Int32

      def self.validate_dither_strength!(strength : Float64) : Nil
        if !strength.finite? || strength < 0.0
          raise ValidationError.new("dither_strength must be finite and >= 0 (got #{strength})")
        end
      end

      def self.quantize_to_paletted(
        image : Luster::Image,
        max_colors : Int32 = 256,
        dither : Bool = true,
        dither_mode : DitherMode? = nil,
        dither_strength : Float64 = 1.0,
      ) : CrImage::Paletted
        quantize_rgba8_to_paletted(
          slice_to_srgb_rgba8(image),
          image.width,
          image.height,
          max_colors: max_colors,
          dither: dither,
          dither_mode: dither_mode,
          dither_strength: dither_strength
        )
      end

      def self.quantize_rgba8_to_paletted(
        rgba : Bytes,
        w : Int32,
        h : Int32,
        max_colors : Int32 = 256,
        dither : Bool = true,
        dither_mode : DitherMode? = nil,
        dither_strength : Float64 = 1.0,
      ) : CrImage::Paletted
        if max_colors < 2 || max_colors > 256
          raise ValidationError.new("quantize_colors must be between 2 and 256 (got #{max_colors})")
        end
        validate_dither_strength!(dither_strength)
        effective_mode = dither_mode || (dither ? DitherMode::FloydSteinberg : DitherMode::None)

        total = w * h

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
          initial = median_cut(opaque_colors, target_opaque)
          refined = refine_palette_oklab(opaque_colors, initial, iterations: 5)
          palette_tuples.concat(refined)
        end

        pal_colors = palette_tuples.map do |(r, g, b, a)|
          CrImage::Color::NRGBA.new(r, g, b, a).as(CrImage::Color::Color)
        end
        palette = CrImage::Color::Palette.new(pal_colors)
        indices = Bytes.new(total, 0_u8)

        case effective_mode
        when .none?
          map_nearest(rgba, total, palette_tuples, has_transparent, indices)
        when .floyd_steinberg?
          map_dithered(rgba, w, h, palette_tuples, has_transparent, indices)
        else
          map_bayer(rgba, w, h, palette_tuples, has_transparent, indices, effective_mode, dither_strength)
        end

        CrImage::Paletted.new(indices, w, CrImage.rect(0, 0, w, h), palette)
      end

      # Remaps RGB of every pixel with `alpha > 0` to the nearest OKLab color in `palette`,
      # preserving original alpha values and keeping bleed RGB intact on `alpha == 0` pixels.
      def self.remap_rgba8_to_palette(
        rgba : Bytes,
        w : Int32,
        h : Int32,
        palette : Codec::Palette,
        dither_mode : DitherMode = DitherMode::FloydSteinberg,
        dither_strength : Float64 = 1.0,
      ) : Bytes
        validate_dither_strength!(dither_strength)
        out = rgba.dup
        total = w * h
        colors = palette.colors
        pal_oklab = palette.oklab_entries
        cache = {} of UInt32 => Int32
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)

        case dither_mode
        when .none?
          i = 0
          while i < total
            off = i * 4
            if rgba[off + 3] > 0_u8
              r = rgba[off]
              g = rgba[off + 1]
              b = rgba[off + 2]
              idx = nearest_rgb_cached(r, g, b, pal_oklab, cache, srgb_lut)
              pr, pg, pb = colors[idx]
              out[off] = pr
              out[off + 1] = pg
              out[off + 2] = pb
            end
            i += 1
          end
        when .floyd_steinberg?
          buf = Array(Float32).new(total * 3) do |pos|
            pix_i = pos // 3
            ch = pos % 3
            rgba[pix_i * 4 + ch].to_f32
          end
          h.times do |y|
            forward = y.even?
            x = forward ? 0 : (w - 1)
            dir = forward ? 1 : -1
            w.times do
              pix_idx = y * w + x
              off4 = pix_idx * 4
              if rgba[off4 + 3] == 0_u8
                x += dir
                next
              end
              off3 = pix_idx * 3
              orig_r = buf[off3].clamp(0.0_f32, 255.0_f32)
              orig_g = buf[off3 + 1].clamp(0.0_f32, 255.0_f32)
              orig_b = buf[off3 + 2].clamp(0.0_f32, 255.0_f32)
              qr = orig_r.round.to_u8
              qg = orig_g.round.to_u8
              qb = orig_b.round.to_u8
              idx = nearest_rgb_cached(qr, qg, qb, pal_oklab, cache, srgb_lut)
              pr, pg, pb = colors[idx]
              out[off4] = pr
              out[off4 + 1] = pg
              out[off4 + 2] = pb
              er = orig_r - pr.to_f32
              eg = orig_g - pg.to_f32
              eb = orig_b - pb.to_f32
              diffuse_error_rgb(buf, rgba, w, h, x + dir, y, er, eg, eb, 7.0_f32 / 16.0_f32)
              diffuse_error_rgb(buf, rgba, w, h, x - dir, y + 1, er, eg, eb, 3.0_f32 / 16.0_f32)
              diffuse_error_rgb(buf, rgba, w, h, x, y + 1, er, eg, eb, 5.0_f32 / 16.0_f32)
              diffuse_error_rgb(buf, rgba, w, h, x + dir, y + 1, er, eg, eb, 1.0_f32 / 16.0_f32)
              x += dir
            end
          end
        else
          spread = bayer_spread(colors.size, dither_strength)
          h.times do |y|
            w.times do |x|
              pix_idx = y * w + x
              off = pix_idx * 4
              next if rgba[off + 3] == 0_u8
              bias = bayer_bias(x, y, dither_mode) * spread
              qr = (rgba[off].to_f32 + bias).round.clamp(0.0_f32, 255.0_f32).to_u8
              qg = (rgba[off + 1].to_f32 + bias).round.clamp(0.0_f32, 255.0_f32).to_u8
              qb = (rgba[off + 2].to_f32 + bias).round.clamp(0.0_f32, 255.0_f32).to_u8
              idx = nearest_rgb_cached(qr, qg, qb, pal_oklab, cache, srgb_lut)
              pr, pg, pb = colors[idx]
              out[off] = pr
              out[off + 1] = pg
              out[off + 2] = pb
            end
          end
        end

        out
      end

      def self.remap_image_to_palette(
        image : Luster::Image,
        palette : Codec::Palette,
        dither_mode : DitherMode = DitherMode::FloydSteinberg,
        dither_strength : Float64 = 1.0,
      ) : Luster::Image
        rgba = slice_to_srgb_rgba8(image)
        remapped = remap_rgba8_to_palette(rgba, image.width, image.height, palette, dither_mode: dither_mode, dither_strength: dither_strength)
        dst = Luster::Image.new(image.width, image.height, Luster::ColorSpace::SRGB)
        pix = dst.pixels
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        inv_255 = 1.0_f32 / 255.0_f32
        total = image.width * image.height
        i = 0
        while i < total
          off = i * 4
          pix[off] = srgb_lut.unsafe_fetch(remapped[off].to_i32)
          pix[off + 1] = srgb_lut.unsafe_fetch(remapped[off + 1].to_i32)
          pix[off + 2] = srgb_lut.unsafe_fetch(remapped[off + 2].to_i32)
          pix[off + 3] = remapped[off + 3].to_f32 * inv_255
          i += 1
        end
        dst
      end

      def self.try_exact_paletted_rgba8(
        rgba : Bytes,
        w : Int32,
        h : Int32,
        max_colors : Int32 = 256,
      ) : CrImage::Paletted?
        if max_colors < 2 || max_colors > 256
          raise ValidationError.new("quantize_colors must be between 2 and 256 (got #{max_colors})")
        end

        total = w * h
        histogram = {} of UInt32 => Int32
        i = 0
        while i < total
          off = i * 4
          key = pack_rgba(rgba[off], rgba[off + 1], rgba[off + 2], rgba[off + 3])
          histogram[key] = (histogram[key]? || 0) + 1
          return if histogram.size > max_colors
          i += 1
        end

        exact_paletted(rgba, w, h, histogram)
      end

      def self.write_indexed_png(
        io : IO,
        image : Luster::Image,
        max_colors : Int32 = 256,
        dither : Bool = true,
        png_level : PngCompressionLevel = PngCompressionLevel::Default,
        dither_mode : DitherMode? = nil,
        dither_strength : Float64 = 1.0,
      ) : Nil
        paletted = quantize_to_paletted(image, max_colors: max_colors, dither: dither, dither_mode: dither_mode, dither_strength: dither_strength)
        Codec::FastPng.write_paletted(io, paletted, png_level)
      end

      def self.write_indexed_png_rgba8(
        io : IO,
        rgba : Bytes,
        w : Int32,
        h : Int32,
        max_colors : Int32 = 256,
        dither : Bool = true,
        png_level : PngCompressionLevel = PngCompressionLevel::Default,
        dither_mode : DitherMode? = nil,
        dither_strength : Float64 = 1.0,
      ) : Nil
        paletted = quantize_rgba8_to_paletted(rgba, w, h, max_colors: max_colors, dither: dither, dither_mode: dither_mode, dither_strength: dither_strength)
        Codec::FastPng.write_paletted(io, paletted, png_level)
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
          if srgb
            rgba[off] = Luster::ColorSpace.linear_to_srgb_u8(pix[off])
            rgba[off + 1] = Luster::ColorSpace.linear_to_srgb_u8(pix[off + 1])
            rgba[off + 2] = Luster::ColorSpace.linear_to_srgb_u8(pix[off + 2])
          else
            rgba[off] = (pix[off] * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
            rgba[off + 1] = (pix[off + 1] * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
            rgba[off + 2] = (pix[off + 2] * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          end
          rgba[off + 3] = a_b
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

      private def self.rgba_to_oklab(
        r : UInt8,
        g : UInt8,
        b : UInt8,
        a : UInt8,
        srgb_lut : ::Slice(Float32),
      ) : {Float32, Float32, Float32, Float32}
        lr = srgb_lut.unsafe_fetch(r.to_i32)
        lg = srgb_lut.unsafe_fetch(g.to_i32)
        lb = srgb_lut.unsafe_fetch(b.to_i32)

        l = 0.4122214708_f32 * lr + 0.5363325363_f32 * lg + 0.0514459929_f32 * lb
        m = 0.2119034982_f32 * lr + 0.6806995451_f32 * lg + 0.1073969566_f32 * lb
        s = 0.0883024619_f32 * lr + 0.2817188376_f32 * lg + 0.6299787005_f32 * lb

        l_ = Math.cbrt(l)
        m_ = Math.cbrt(m)
        s_ = Math.cbrt(s)

        ok_l = 0.2104542553_f32 * l_ + 0.7936177850_f32 * m_ - 0.0040720468_f32 * s_
        ok_a = 1.9779984951_f32 * l_ - 2.4285922050_f32 * m_ + 0.4505937099_f32 * s_
        ok_b = 0.0259040371_f32 * l_ + 0.7827717662_f32 * m_ - 0.8086757660_f32 * s_
        ok_alpha = a.to_f32 * (0.5_f32 / 255.0_f32)
        {ok_l, ok_a, ok_b, ok_alpha}
      end

      private def self.refine_palette_oklab(
        opaque_colors : Array(BoxColor),
        initial : Array({UInt8, UInt8, UInt8, UInt8}),
        iterations : Int32 = 5,
      ) : Array({UInt8, UInt8, UInt8, UInt8})
        return initial if initial.empty? || opaque_colors.size <= initial.size

        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        k = initial.size
        centroids_rgba = initial.dup
        centroids_lab = centroids_rgba.map { |(r, g, b, a)| rgba_to_oklab(r, g, b, a, srgb_lut) }

        color_labs = opaque_colors.map { |c| rgba_to_oklab(c.r, c.g, c.b, c.a, srgb_lut) }
        color_lin = opaque_colors.map do |c|
          {
            srgb_lut.unsafe_fetch(c.r.to_i32).to_f64,
            srgb_lut.unsafe_fetch(c.g.to_i32).to_f64,
            srgb_lut.unsafe_fetch(c.b.to_i32).to_f64,
            c.a.to_f64,
            c.weight.to_f64,
          }
        end

        sum_r = Array(Float64).new(k, 0.0)
        sum_g = Array(Float64).new(k, 0.0)
        sum_b = Array(Float64).new(k, 0.0)
        sum_a = Array(Float64).new(k, 0.0)
        sum_w = Array(Float64).new(k, 0.0)

        iterations.times do
          sum_r.fill(0.0)
          sum_g.fill(0.0)
          sum_b.fill(0.0)
          sum_a.fill(0.0)
          sum_w.fill(0.0)

          color_labs.each_with_index do |(cl, ca, cb, calpha), c_idx|
            best_i = 0
            best_d = Float32::MAX
            j = 0
            while j < k
              kl, ka, kb, kalpha = centroids_lab[j]
              dl = cl - kl
              da = ca - ka
              db = cb - kb
              dal = calpha - kalpha
              d = dl * dl + da * da + db * db + dal * dal
              if d < best_d
                best_d = d
                best_i = j
              end
              j += 1
            end

            lr, lg, lb, ua, wt = color_lin[c_idx]
            sum_r[best_i] += lr * wt
            sum_g[best_i] += lg * wt
            sum_b[best_i] += lb * wt
            sum_a[best_i] += ua * wt
            sum_w[best_i] += wt
          end

          k.times do |j|
            wt = sum_w[j]
            next if wt <= 0.0
            r_u8 = Luster::ColorSpace.linear_to_srgb_u8((sum_r[j] / wt).to_f32)
            g_u8 = Luster::ColorSpace.linear_to_srgb_u8((sum_g[j] / wt).to_f32)
            b_u8 = Luster::ColorSpace.linear_to_srgb_u8((sum_b[j] / wt).to_f32)
            a_u8 = (sum_a[j] / wt).round.clamp(0.0, 255.0).to_u8
            centroids_rgba[j] = {r_u8, g_u8, b_u8, a_u8}
            centroids_lab[j] = rgba_to_oklab(r_u8, g_u8, b_u8, a_u8, srgb_lut)
          end
        end

        centroids_rgba
      end

      private def self.map_nearest(
        rgba : Bytes,
        total : Int32,
        palette : Array({UInt8, UInt8, UInt8, UInt8}),
        has_transparent : Bool,
        indices : Bytes,
      ) : Nil
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        palette_oklab = palette.map { |(r, g, b, a)| rgba_to_oklab(r, g, b, a, srgb_lut) }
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
              idx = nearest_palette_index(r, g, b, a, palette_oklab, start_idx, srgb_lut)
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
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        palette_oklab = palette.map { |(r, g, b, a)| rgba_to_oklab(r, g, b, a, srgb_lut) }
        cache = {} of UInt32 => UInt8
        start_idx = has_transparent ? 1 : 0

        h.times do |y|
          # Serpentine scanlines eliminate directional diagonal banding artifacts.
          forward = y.even?
          x = forward ? 0 : (w - 1)
          dir = forward ? 1 : -1

          w.times do
            pix_idx = y * w + x
            off = pix_idx * 4
            if rgba[off + 3] == 0_u8 && has_transparent
              indices[pix_idx] = 0_u8
              x += dir
              next
            end

            or = buf[off].clamp(0.0_f32, 255.0_f32)
            og = buf[off + 1].clamp(0.0_f32, 255.0_f32)
            ob = buf[off + 2].clamp(0.0_f32, 255.0_f32)
            oa = buf[off + 3].clamp(0.0_f32, 255.0_f32)

            qr = or.round.to_u8
            qg = og.round.to_u8
            qb = ob.round.to_u8
            qa = oa.round.to_u8
            key = pack_rgba(qr, qg, qb, qa)
            chosen = cache[key]?
            unless chosen
              chosen = nearest_palette_index(qr, qg, qb, qa, palette_oklab, start_idx, srgb_lut)
              cache[key] = chosen
            end
            indices[pix_idx] = chosen
            pr, pg, pb, pa = palette[chosen]

            er = or - pr.to_f32
            eg = og - pg.to_f32
            eb = ob - pb.to_f32
            ea = oa - pa.to_f32

            diffuse_error(buf, rgba, w, h, x + dir, y, er, eg, eb, ea, 7.0_f32 / 16.0_f32)
            diffuse_error(buf, rgba, w, h, x - dir, y + 1, er, eg, eb, ea, 3.0_f32 / 16.0_f32)
            diffuse_error(buf, rgba, w, h, x, y + 1, er, eg, eb, ea, 5.0_f32 / 16.0_f32)
            diffuse_error(buf, rgba, w, h, x + dir, y + 1, er, eg, eb, ea, 1.0_f32 / 16.0_f32)

            x += dir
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

      private def self.bayer_bias(x : Int32, y : Int32, mode : DitherMode) : Float32
        case mode
        in .bayer2?
          (BAYER_2[(y & 1) * 2 + (x & 1)].to_f32 + 0.5_f32) / 4.0_f32 - 0.5_f32
        in .bayer4?
          (BAYER_4[(y & 3) * 4 + (x & 3)].to_f32 + 0.5_f32) / 16.0_f32 - 0.5_f32
        in .bayer8?
          (BAYER_8[(y & 7) * 8 + (x & 7)].to_f32 + 0.5_f32) / 64.0_f32 - 0.5_f32
        in .none?, .floyd_steinberg?
          0.0_f32
        end
      end

      private def self.bayer_spread(palette_size : Int32, strength : Float64) : Float32
        base = (255.0 / Math.cbrt(Math.max(2, palette_size).to_f64)).clamp(8.0, 64.0)
        (base * strength).to_f32
      end

      private def self.map_bayer(
        rgba : Bytes,
        w : Int32,
        h : Int32,
        palette : Array({UInt8, UInt8, UInt8, UInt8}),
        has_transparent : Bool,
        indices : Bytes,
        mode : DitherMode,
        strength : Float64,
      ) : Nil
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        palette_oklab = palette.map { |(r, g, b, a)| rgba_to_oklab(r, g, b, a, srgb_lut) }
        cache = {} of UInt32 => UInt8
        start_idx = has_transparent ? 1 : 0
        spread = bayer_spread(palette.size - start_idx, strength)

        h.times do |y|
          w.times do |x|
            pix_idx = y * w + x
            off = pix_idx * 4
            a = rgba[off + 3]
            if a == 0_u8 && has_transparent
              indices[pix_idx] = 0_u8
              next
            end
            bias = bayer_bias(x, y, mode) * spread
            qr = (rgba[off].to_f32 + bias).round.clamp(0.0_f32, 255.0_f32).to_u8
            qg = (rgba[off + 1].to_f32 + bias).round.clamp(0.0_f32, 255.0_f32).to_u8
            qb = (rgba[off + 2].to_f32 + bias).round.clamp(0.0_f32, 255.0_f32).to_u8
            key = pack_rgba(qr, qg, qb, a)
            idx = cache[key]?
            unless idx
              idx = nearest_palette_index(qr, qg, qb, a, palette_oklab, start_idx, srgb_lut)
              cache[key] = idx
            end
            indices[pix_idx] = idx
          end
        end
      end

      private def self.diffuse_error_rgb(
        buf : Array(Float32),
        orig_rgba : Bytes,
        w : Int32,
        h : Int32,
        nx : Int32,
        ny : Int32,
        er : Float32,
        eg : Float32,
        eb : Float32,
        factor : Float32,
      ) : Nil
        return if nx < 0 || nx >= w || ny < 0 || ny >= h
        pix_idx = ny * w + nx
        return if orig_rgba[pix_idx * 4 + 3] == 0_u8
        off3 = pix_idx * 3
        buf[off3] += er * factor
        buf[off3 + 1] += eg * factor
        buf[off3 + 2] += eb * factor
      end

      private def self.nearest_rgb_cached(
        r : UInt8,
        g : UInt8,
        b : UInt8,
        palette_oklab : Array({Float32, Float32, Float32}),
        cache : Hash(UInt32, Int32),
        srgb_lut : ::Slice(Float32),
      ) : Int32
        key = Codec::Palette.pack_rgb(r, g, b)
        if cached = cache[key]?
          return cached
        end
        cl, ca, cb = Codec::Palette.rgb_to_oklab(r, g, b, srgb_lut)
        best_idx = 0
        best_dist = Float32::MAX
        i = 0
        while i < palette_oklab.size
          kl, ka, kb = palette_oklab[i]
          dl = cl - kl
          da = ca - ka
          db = cb - kb
          dist = dl * dl + da * da + db * db
          if dist == 0.0_f32
            cache[key] = i
            return i
          end
          if dist < best_dist
            best_dist = dist
            best_idx = i
          end
          i += 1
        end
        cache[key] = best_idx
        best_idx
      end

      private def self.nearest_palette_index(
        r : UInt8,
        g : UInt8,
        b : UInt8,
        a : UInt8,
        palette_oklab : Array({Float32, Float32, Float32, Float32}),
        start_idx : Int32,
        srgb_lut : ::Slice(Float32),
      ) : UInt8
        cl, ca, cb, calpha = rgba_to_oklab(r, g, b, a, srgb_lut)
        best_idx = start_idx < palette_oklab.size ? start_idx : 0
        best_dist = Float32::MAX
        i = best_idx
        while i < palette_oklab.size
          kl, ka, kb, kalpha = palette_oklab[i]
          dl = cl - kl
          da = ca - ka
          db = cb - kb
          dal = calpha - kalpha
          dist = dl * dl + da * da + db * db + dal * dal
          return i.to_u8 if dist == 0.0_f32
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
