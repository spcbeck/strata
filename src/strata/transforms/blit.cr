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
      ) : Nil
        raise ValidationError.new("extrude must be >= 0 (got #{extrude})") if extrude < 0

        sw = src.width
        sh = src.height
        dw = dst.width
        dh = dst.height
        src_pix = src.pixels
        dst_pix = dst.pixels
        rw = rotated ? sh : sw
        rh = rotated ? sw : sh

        dy = -extrude
        while dy < rh + extrude
          py = dst_y + dy
          if py >= 0 && py < dh
            dx = -extrude
            while dx < rw + extrude
              px = dst_x + dx
              if px >= 0 && px < dw
                if rotated
                  sx = dy.clamp(0, sw - 1)
                  sy = (sh - 1 - dx).clamp(0, sh - 1)
                else
                  sx = dx.clamp(0, sw - 1)
                  sy = dy.clamp(0, sh - 1)
                end
                s_idx = (sy * sw + sx) * 4
                d_idx = (py * dw + px) * 4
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
