require "luster"

module Strata
  module Transforms
    # Blits a sprite into an atlas page and optionally extrudes edge pixels outward
    # to eliminate texture-bleeding seams during bilinear/GPU sampling.
    module Blit
      def self.blit_with_extrude(
        dst : Luster::Image,
        src : Luster::Image,
        dst_x : Int32,
        dst_y : Int32,
        extrude : Int32 = 0,
        rotated : Bool = false,
        is_normal : Bool = false,
      ) : Nil
        raise ValidationError.new("extrude must be >= 0 (got #{extrude})") if extrude < 0

        sw = src.width
        sh = src.height
        dw = dst.width
        dh = dst.height
        src_pix = src.pixels
        dst_pix = dst.pixels

        unless rotated
          # Fast row-wise memcpy for interior region.
          y0 = Math.max(0, dst_y)
          y1 = Math.min(dh, dst_y + sh)
          x0 = Math.max(0, dst_x)
          x1 = Math.min(dw, dst_x + sw)
          if x0 < x1 && y0 < y1
            copy_elems = (x1 - x0) * 4
            sx_off = x0 - dst_x
            py = y0
            while py < y1
              sy = py - dst_y
              src_pix[(sy * sw + sx_off) * 4, copy_elems].copy_to(dst_pix + (py * dw + x0) * 4)
              py += 1
            end
          end

          return if extrude == 0

          # Extrude border strips around the interior.
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, -extrude, 0, -extrude, sw + extrude)
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, sh, sh + extrude, -extrude, sw + extrude)
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, 0, sh, -extrude, 0)
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, 0, sh, sw, sw + extrude)
          return
        end

        rw = sh
        rh = sw
        dy = -extrude
        while dy < rh + extrude
          py = dst_y + dy
          if py >= 0 && py < dh
            dx = -extrude
            while dx < rw + extrude
              px = dst_x + dx
              if px >= 0 && px < dw
                sx = dy.clamp(0, sw - 1)
                sy = (sh - 1 - dx).clamp(0, sh - 1)
                s_idx = (sy * sw + sx) * 4
                d_idx = (py * dw + px) * 4
                if is_normal
                  # Blit rotates 90 deg CW: source +X maps to +Y_down (-Y_gl), +Y_gl maps to +X
                  dst_pix[d_idx] = src_pix[s_idx + 1]
                  dst_pix[d_idx + 1] = (1.0_f32 - src_pix[s_idx]).clamp(0.0_f32, 1.0_f32)
                else
                  dst_pix[d_idx] = src_pix[s_idx]
                  dst_pix[d_idx + 1] = src_pix[s_idx + 1]
                end
                dst_pix[d_idx + 2] = src_pix[s_idx + 2]
                dst_pix[d_idx + 3] = src_pix[s_idx + 3]
              end
              dx += 1
            end
          end
          dy += 1
        end
      end

      def self.blit_with_extrude_rgba8(
        dst_pix : Bytes,
        dw : Int32,
        dh : Int32,
        src_pix : Bytes,
        sw : Int32,
        sh : Int32,
        dst_x : Int32,
        dst_y : Int32,
        extrude : Int32 = 0,
        rotated : Bool = false,
        is_normal : Bool = false,
      ) : Nil
        raise ValidationError.new("extrude must be >= 0 (got #{extrude})") if extrude < 0

        unless rotated
          y0 = Math.max(0, dst_y)
          y1 = Math.min(dh, dst_y + sh)
          x0 = Math.max(0, dst_x)
          x1 = Math.min(dw, dst_x + sw)
          if x0 < x1 && y0 < y1
            copy_bytes = (x1 - x0) * 4
            sx_off = x0 - dst_x
            py = y0
            while py < y1
              sy = py - dst_y
              src_pix[(sy * sw + sx_off) * 4, copy_bytes].copy_to(dst_pix + (py * dw + x0) * 4)
              py += 1
            end
          end

          return if extrude == 0

          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, -extrude, 0, -extrude, sw + extrude)
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, sh, sh + extrude, -extrude, sw + extrude)
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, 0, sh, -extrude, 0)
          blit_clamped_range(src_pix, sw, sh, dst_pix, dw, dh, dst_x, dst_y, 0, sh, sw, sw + extrude)
          return
        end

        srgb_lut = is_normal ? Luster::ColorSpace.u8_to_f32_lut(true) : ::Slice(Float32).empty
        rw = sh
        rh = sw
        dy = -extrude
        while dy < rh + extrude
          py = dst_y + dy
          if py >= 0 && py < dh
            dx = -extrude
            while dx < rw + extrude
              px = dst_x + dx
              if px >= 0 && px < dw
                sx = dy.clamp(0, sw - 1)
                sy = (sh - 1 - dx).clamp(0, sh - 1)
                s_idx = (sy * sw + sx) * 4
                d_idx = (py * dw + px) * 4
                if is_normal
                  # Blit rotates 90 deg CW: source +X maps to +Y_down (-Y_gl), +Y_gl maps to +X
                  dst_pix[d_idx] = src_pix[s_idx + 1]
                  inv_nx = (1.0_f32 - srgb_lut.unsafe_fetch(src_pix[s_idx].to_i32)).clamp(0.0_f32, 1.0_f32)
                  dst_pix[d_idx + 1] = Luster::ColorSpace.linear_to_srgb_u8(inv_nx)
                else
                  dst_pix[d_idx] = src_pix[s_idx]
                  dst_pix[d_idx + 1] = src_pix[s_idx + 1]
                end
                dst_pix[d_idx + 2] = src_pix[s_idx + 2]
                dst_pix[d_idx + 3] = src_pix[s_idx + 3]
              end
              dx += 1
            end
          end
          dy += 1
        end
      end

      private def self.blit_clamped_range(
        src_pix : ::Slice(T),
        sw : Int32,
        sh : Int32,
        dst_pix : ::Slice(T),
        dw : Int32,
        dh : Int32,
        dst_x : Int32,
        dst_y : Int32,
        dy_start : Int32,
        dy_end : Int32,
        dx_start : Int32,
        dx_end : Int32,
      ) : Nil forall T
        dy = dy_start
        while dy < dy_end
          py = dst_y + dy
          if py >= 0 && py < dh
            sy = dy.clamp(0, sh - 1)
            row_src = sy * sw
            row_dst = py * dw
            dx = dx_start
            while dx < dx_end
              px = dst_x + dx
              if px >= 0 && px < dw
                sx = dx.clamp(0, sw - 1)
                s_idx = (row_src + sx) * 4
                d_idx = (row_dst + px) * 4
                dst_pix[d_idx] = src_pix[s_idx]
                dst_pix[d_idx + 1] = src_pix[s_idx + 1]
                dst_pix[d_idx + 2] = src_pix[s_idx + 2]
                dst_pix[d_idx + 3] = src_pix[s_idx + 3]
              end
              dx += 1
            end
          end
          dy += 1
        end
      end
    end
  end
end
