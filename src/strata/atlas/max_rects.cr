require "../geometry"

module Strata
  module Atlas
    # Best-Short-Side-Fit (BSSF) MaxRects 2D bin packer.
    class MaxRectsBin
      getter width : Int32
      getter height : Int32
      getter free_rects : Array(Rect)

      def initialize(@width : Int32, @height : Int32)
        @free_rects = [Rect.new(0, 0, @width, @height)]
      end

      def insert(w : Int32, h : Int32) : Rect?
        best_node : Rect? = nil
        best_short = Int32::MAX
        best_long = Int32::MAX

        @free_rects.each do |free_rect|
          next unless free_rect.w >= w && free_rect.h >= h
          leftover_h = (free_rect.w - w).abs
          leftover_v = (free_rect.h - h).abs
          short_side = Math.min(leftover_h, leftover_v)
          long_side = Math.max(leftover_h, leftover_v)

          if short_side < best_short || (short_side == best_short && long_side < best_long)
            best_node = Rect.new(free_rect.x, free_rect.y, w, h)
            best_short = short_side
            best_long = long_side
          end
        end

        return unless node = best_node

        i = 0
        while i < @free_rects.size
          if split_free_node(@free_rects[i], node)
            @free_rects.delete_at(i)
            next
          end
          i += 1
        end

        prune_free_list
        node
      end

      private def split_free_node(free_node : Rect, used_node : Rect) : Bool
        return false unless free_node.intersects?(used_node)

        if used_node.x < free_node.right && used_node.right > free_node.x
          if used_node.y > free_node.y && used_node.y < free_node.bottom
            @free_rects << Rect.new(free_node.x, free_node.y, free_node.w, used_node.y - free_node.y)
          end
          if used_node.bottom < free_node.bottom
            @free_rects << Rect.new(free_node.x, used_node.bottom, free_node.w, free_node.bottom - used_node.bottom)
          end
        end

        if used_node.y < free_node.bottom && used_node.bottom > free_node.y
          if used_node.x > free_node.x && used_node.x < free_node.right
            @free_rects << Rect.new(free_node.x, free_node.y, used_node.x - free_node.x, free_node.h)
          end
          if used_node.right < free_node.right
            @free_rects << Rect.new(used_node.right, free_node.y, free_node.right - used_node.right, free_node.h)
          end
        end

        true
      end

      private def prune_free_list : Nil
        i = 0
        while i < @free_rects.size
          j = i + 1
          removed_i = false
          while j < @free_rects.size
            if @free_rects[j].contains?(@free_rects[i])
              @free_rects.delete_at(i)
              removed_i = true
              break
            elsif @free_rects[i].contains?(@free_rects[j])
              @free_rects.delete_at(j)
              next
            end
            j += 1
          end
          i += 1 unless removed_i
        end
      end
    end
  end
end
