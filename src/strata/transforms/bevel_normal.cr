require "luster"
require "../atlas/rgba8"
require "../errors"

module Strata
  module Transforms
    # Generates OpenGL (Y+) tangent-space normal maps for flat 2D sprites and UI badges
    # using a hybrid rounded alpha-bevel distance field and perceptual luminance heightfield.
    module BevelNormal
      NEUTRAL_R = 128_u8
      NEUTRAL_G = 128_u8
      NEUTRAL_B = 255_u8
      NEUTRAL_A = 255_u8

      INF_DIST_SQ = 1.0e20

      struct Options
        property strength : Float32
        property bevel_width : Float64
        property luma_weight : Float32
        property filter : Luster::Transforms::Normal::HeightFilter
        property alpha_threshold : Float32

        def initialize(
          @strength : Float32 = 2.0_f32,
          @bevel_width : Float64 = 4.0,
          @luma_weight : Float32 = 0.25_f32,
          filter : Luster::Transforms::Normal::HeightFilter | String = Luster::Transforms::Normal::HeightFilter::Sobel,
          @alpha_threshold : Float32 = 0.0_f32,
        )
          @filter = case filter
                    when Luster::Transforms::Normal::HeightFilter then filter
                    else                                               parse_filter(filter)
                    end
        end

        def filter=(value : String) : Luster::Transforms::Normal::HeightFilter
          @filter = parse_filter(value)
        end

        def validate! : Nil
          if !@strength.finite? || @strength < 0.0_f32
            raise ValidationError.new("normal strength must be finite and >= 0 (got #{@strength})")
          end
          if !@bevel_width.finite? || @bevel_width < 0.0
            raise ValidationError.new("normal bevel_width must be finite and >= 0 (got #{@bevel_width})")
          end
          if !@luma_weight.finite? || @luma_weight < 0.0_f32 || @luma_weight > 1.0_f32
            raise ValidationError.new("normal luma_weight must be within [0, 1] (got #{@luma_weight})")
          end
          if !@alpha_threshold.finite? || @alpha_threshold < 0.0_f32 || @alpha_threshold > 1.0_f32
            raise ValidationError.new("alpha_threshold must be within [0, 1] (got #{@alpha_threshold})")
          end
        end

        private def parse_filter(raw : String) : Luster::Transforms::Normal::HeightFilter
          Luster::Transforms::Normal::HeightFilter.parse(raw)
        rescue ex : Luster::Error
          raise ValidationError.new(ex.message || "Unsupported height filter '#{raw}'")
        end
      end

      def self.generate(image : Luster::Image, options : Options = Options.new) : Luster::Image
        options.validate!
        w = image.width
        h = image.height
        total = w * h
        src = image.pixels
        srgb_source = image.color_space.srgb?

        alphas = ::Slice(Float32).new(total, 0.0_f32)
        lumas = ::Slice(Float32).new(total, 0.0_f32)
        inside = ::Slice(UInt8).new(total, 0_u8)
        has_exterior = false
        thresh = options.alpha_threshold

        i = 0
        while i < total
          off = i * 4
          a = src[off + 3].clamp(0.0_f32, 1.0_f32)
          alphas[i] = a
          if a > thresh
            inside[i] = 1_u8
            r, g, b = if srgb_source
                        {
                          Luster::ColorSpace.linear_to_srgb(src[off].clamp(0.0_f32, 1.0_f32)),
                          Luster::ColorSpace.linear_to_srgb(src[off + 1].clamp(0.0_f32, 1.0_f32)),
                          Luster::ColorSpace.linear_to_srgb(src[off + 2].clamp(0.0_f32, 1.0_f32)),
                        }
                      else
                        {src[off].clamp(0.0_f32, 1.0_f32), src[off + 1].clamp(0.0_f32, 1.0_f32), src[off + 2].clamp(0.0_f32, 1.0_f32)}
                      end
            lumas[i] = 0.2126_f32 * r + 0.7152_f32 * g + 0.0722_f32 * b
          else
            has_exterior = true
          end
          i += 1
        end

        generate_from_buffers(w, h, alphas, lumas, inside, has_exterior, options)
      end

      def self.generate_rgba8(image : Atlas::Rgba8Image, options : Options = Options.new) : Atlas::Rgba8Image
        options.validate!
        w = image.width
        h = image.height
        total = w * h
        src = image.pixels
        inv_255 = 1.0_f32 / 255.0_f32

        alphas = ::Slice(Float32).new(total, 0.0_f32)
        lumas = ::Slice(Float32).new(total, 0.0_f32)
        inside = ::Slice(UInt8).new(total, 0_u8)
        has_exterior = false
        thresh = options.alpha_threshold

        i = 0
        while i < total
          off = i * 4
          a = src[off + 3].to_f32 * inv_255
          alphas[i] = a
          if a > thresh
            inside[i] = 1_u8
            r = src[off].to_f32 * inv_255
            g = src[off + 1].to_f32 * inv_255
            b = src[off + 2].to_f32 * inv_255
            lumas[i] = 0.2126_f32 * r + 0.7152_f32 * g + 0.0722_f32 * b
          else
            has_exterior = true
          end
          i += 1
        end

        normal = generate_from_buffers(w, h, alphas, lumas, inside, has_exterior, options)
        out_bytes = Bytes.new(total * 4, 255_u8)
        n_pix = normal.pixels
        j = 0
        while j < total
          off = j * 4
          out_bytes[off] = (n_pix[off].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          out_bytes[off + 1] = (n_pix[off + 1].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          out_bytes[off + 2] = (n_pix[off + 2].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          out_bytes[off + 3] = NEUTRAL_A
          j += 1
        end
        Atlas::Rgba8Image.new(w, h, out_bytes)
      end

      private def self.generate_from_buffers(
        w : Int32,
        h : Int32,
        alphas : ::Slice(Float32),
        lumas : ::Slice(Float32),
        inside : ::Slice(UInt8),
        has_exterior : Bool,
        options : Options,
      ) : Luster::Image
        total = w * h
        bevel_w = options.bevel_width
        lw = options.luma_weight

        if !has_exterior && lw == 0.0_f32
          return flat_neutral_image(w, h)
        end

        height_img = Luster::Image.new(w, h, Luster::ColorSpace::Linear)
        h_pix = height_img.pixels

        if bevel_w > 0.0 && has_exterior
          dist_sq = compute_edt_sq(inside, w, h)
          bw_f = bevel_w.to_f32
          inv_bw = 1.0_f32 / bw_f
          bevel_scale = 1.0_f32 - lw

          i = 0
          while i < total
            val = 0.0_f32
            if inside[i] == 1_u8
              d = Math.sqrt(dist_sq[i]).to_f32
              t = (d * inv_bw).clamp(0.0_f32, 1.0_f32)
              # Quarter-circle dome profile gives smooth rounded rims into a flat plateau.
              bevel = Math.sqrt(Math.max(0.0_f32, t * (2.0_f32 - t))) * alphas[i]
              val = bevel_scale * bevel + lw * lumas[i]
            end
            off = i * 4
            h_pix[off] = val
            h_pix[off + 1] = val
            h_pix[off + 2] = val
            h_pix[off + 3] = 1.0_f32
            i += 1
          end
        else
          # Either no exterior pixels (opaque card/tile) or bevel_width == 0 (pure luma relief).
          scale = bevel_w == 0.0 ? 1.0_f32 : lw
          i = 0
          while i < total
            val = inside[i] == 1_u8 ? lumas[i] * scale : 0.0_f32
            off = i * 4
            h_pix[off] = val
            h_pix[off + 1] = val
            h_pix[off + 2] = val
            h_pix[off + 3] = 1.0_f32
            i += 1
          end
        end

        normal = Luster::Transforms::Normal.from_height(
          height_img,
          strength: options.strength,
          filter: options.filter,
          wrap: false
        )

        if has_exterior
          bleed_and_neutralize_exterior!(normal, inside)
        end

        normal
      end

      def self.flat_neutral_image(w : Int32, h : Int32) : Luster::Image
        img = Luster::Image.new(w, h, Luster::ColorSpace::Linear)
        pix = img.pixels
        total = w * h
        i = 0
        while i < total
          off = i * 4
          pix[off] = 0.5_f32
          pix[off + 1] = 0.5_f32
          pix[off + 2] = 1.0_f32
          pix[off + 3] = 1.0_f32
          i += 1
        end
        img
      end

      # Fills exterior pixels with a 2px edge bleed that fades smoothly to neutral
      # tangent normal (0.5, 0.5, 1.0) and forces opaque alpha everywhere.
      private def self.bleed_and_neutralize_exterior!(normal : Luster::Image, inside : ::Slice(UInt8)) : Nil
        w = normal.width
        h = normal.height
        total = w * h
        pix = normal.pixels
        orig = pix.dup
        state = inside.dup # 1 = interior, 2 = dist-1 bleed, 3 = dist-2 bleed, 0 = far exterior

        # Pass 1: distance-1 exterior ring inherits average of adjacent interior normals.
        y = 0
        while y < h
          x = 0
          while x < w
            idx = y * w + x
            if state[idx] == 0_u8
              sum_x = 0.0_f32
              sum_y = 0.0_f32
              sum_z = 0.0_f32
              count = 0
              dy = -1
              while dy <= 1
                ny = y + dy
                if ny >= 0 && ny < h
                  dx = -1
                  while dx <= 1
                    nx = x + dx
                    if nx >= 0 && nx < w
                      nidx = ny * w + nx
                      if inside[nidx] == 1_u8
                        noff = nidx * 4
                        sum_x += orig[noff] * 2.0_f32 - 1.0_f32
                        sum_y += orig[noff + 1] * 2.0_f32 - 1.0_f32
                        sum_z += orig[noff + 2] * 2.0_f32 - 1.0_f32
                        count += 1
                      end
                    end
                    dx += 1
                  end
                end
                dy += 1
              end
              if count > 0
                write_normalized_normal(pix, idx * 4, sum_x, sum_y, sum_z)
                state[idx] = 2_u8
              end
            end
            x += 1
          end
          y += 1
        end

        pass1 = pix.dup

        # Pass 2: distance-2 exterior ring blends 50% toward neutral (0, 0, 1).
        y = 0
        while y < h
          x = 0
          while x < w
            idx = y * w + x
            if state[idx] == 0_u8
              sum_x = 0.0_f32
              sum_y = 0.0_f32
              sum_z = 0.0_f32
              count = 0
              dy = -1
              while dy <= 1
                ny = y + dy
                if ny >= 0 && ny < h
                  dx = -1
                  while dx <= 1
                    nx = x + dx
                    if nx >= 0 && nx < w
                      nidx = ny * w + nx
                      if state[nidx] == 2_u8
                        noff = nidx * 4
                        sum_x += pass1[noff] * 2.0_f32 - 1.0_f32
                        sum_y += pass1[noff + 1] * 2.0_f32 - 1.0_f32
                        sum_z += pass1[noff + 2] * 2.0_f32 - 1.0_f32
                        count += 1
                      end
                    end
                    dx += 1
                  end
                end
                dy += 1
              end
              if count > 0
                inv_c = 1.0_f32 / count.to_f32
                vx = (sum_x * inv_c) * 0.5_f32
                vy = (sum_y * inv_c) * 0.5_f32
                vz = (sum_z * inv_c) * 0.5_f32 + 0.5_f32
                write_normalized_normal(pix, idx * 4, vx, vy, vz)
                state[idx] = 3_u8
              end
            end
            x += 1
          end
          y += 1
        end

        i = 0
        while i < total
          off = i * 4
          if state[i] == 0_u8
            pix[off] = 0.5_f32
            pix[off + 1] = 0.5_f32
            pix[off + 2] = 1.0_f32
          end
          pix[off + 3] = 1.0_f32
          i += 1
        end
      end

      private def self.write_normalized_normal(pix : ::Slice(Float32), off : Int32, vx : Float32, vy : Float32, vz : Float32) : Nil
        len = Math.sqrt(vx * vx + vy * vy + vz * vz)
        if !len.finite? || len < 1e-6_f32
          pix[off] = 0.5_f32
          pix[off + 1] = 0.5_f32
          pix[off + 2] = 1.0_f32
        else
          inv = 1.0_f32 / len
          pix[off] = vx * inv * 0.5_f32 + 0.5_f32
          pix[off + 1] = vy * inv * 0.5_f32 + 0.5_f32
          pix[off + 2] = vz * inv * 0.5_f32 + 0.5_f32
        end
        pix[off + 3] = 1.0_f32
      end

      # Exact 2D squared Euclidean distance transform (Felzenszwalb-Huttenlocher)
      # from each interior pixel to the nearest exterior pixel.
      private def self.compute_edt_sq(inside : ::Slice(UInt8), w : Int32, h : Int32) : ::Slice(Float64)
        total = w * h
        grid = ::Slice(Float64).new(total, 0.0)
        i = 0
        while i < total
          grid[i] = inside[i] == 1_u8 ? INF_DIST_SQ : 0.0
          i += 1
        end

        max_dim = Math.max(w, h)
        f = ::Slice(Float64).new(max_dim, 0.0)
        d = ::Slice(Float64).new(max_dim, 0.0)
        v = ::Slice(Int32).new(max_dim, 0)
        z = ::Slice(Float64).new(max_dim + 1, 0.0)

        # Horizontal pass
        y = 0
        while y < h
          row_base = y * w
          x = 0
          while x < w
            f[x] = grid[row_base + x]
            x += 1
          end
          edt_1d(f, w, d, v, z)
          x = 0
          while x < w
            grid[row_base + x] = d[x]
            x += 1
          end
          y += 1
        end

        # Vertical pass
        x = 0
        while x < w
          y = 0
          while y < h
            f[y] = grid[y * w + x]
            y += 1
          end
          edt_1d(f, h, d, v, z)
          y = 0
          while y < h
            grid[y * w + x] = d[y]
            y += 1
          end
          x += 1
        end

        grid
      end

      private def self.edt_1d(
        f : ::Slice(Float64),
        n : Int32,
        d : ::Slice(Float64),
        v : ::Slice(Int32),
        z : ::Slice(Float64),
      ) : Nil
        k = 0
        v[0] = 0
        z[0] = -INF_DIST_SQ
        z[1] = INF_DIST_SQ

        q = 1
        while q < n
          fq = f[q]
          s = 0.0
          loop do
            vk = v[k]
            s = ((fq + q.to_f64 * q.to_f64) - (f[vk] + vk.to_f64 * vk.to_f64)) / (2.0 * (q - vk).to_f64)
            break if s > z[k] || k == 0
            k -= 1
          end
          if s <= z[k]
            v[0] = q
            z[0] = -INF_DIST_SQ
            z[1] = INF_DIST_SQ
            k = 0
          else
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = INF_DIST_SQ
          end
          q += 1
        end

        k = 0
        q = 0
        while q < n
          while z[k + 1] < q.to_f64
            k += 1
          end
          diff = (q - v[k]).to_f64
          d[q] = diff * diff + f[v[k]]
          q += 1
        end
      end
    end
  end
end
