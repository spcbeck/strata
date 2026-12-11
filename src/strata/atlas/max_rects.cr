require "json"
require "../geometry"

module Strata
  module Atlas
    enum Heuristic
      BSSF
      BLSF
      BAF
      CP
      Best

      def self.parse(str : String) : Heuristic
        case str.strip.downcase
        when "bssf"                           then BSSF
        when "blsf"                           then BLSF
        when "baf"                            then BAF
        when "cp", "contact", "contact_point" then CP
        when "best"                           then Best
        else
          raise ValidationError.new("Unsupported MaxRects heuristic '#{str}' (expected bssf, blsf, baf, cp, or best)")
        end
      end

      def label : String
        case self
        in BSSF then "bssf"
        in BLSF then "blsf"
        in BAF  then "baf"
        in CP   then "cp"
        in Best then "best"
        end
      end

      def to_json(json : JSON::Builder) : Nil
        json.string(label)
      end

      def self.new(pull : JSON::PullParser) : self
        parse(pull.read_string)
      end
    end

    # MaxRects 2D bin packer supporting BSSF, BLSF, BAF, ContactPoint (CP), and optional 90-degree rotation.
    class MaxRectsBin
      getter width : Int32
      getter height : Int32
      getter heuristic : Heuristic
      getter free_rects : Array(Rect)

      def initialize(@width : Int32, @height : Int32, @heuristic : Heuristic = Heuristic::BSSF)
        @free_rects = [Rect.new(0, 0, @width, @height)]
        @used_rects = [] of Rect
      end

      def insert(w : Int32, h : Int32) : Rect?
        insert_with_rotation(w, h, allow_rotation: false).try(&.[0])
      end

      def insert_with_rotation(w : Int32, h : Int32, allow_rotation : Bool = false) : {Rect, Bool}?
        best_node : Rect? = nil
        best_rotated = false
        best_primary = Int64::MAX
        best_secondary = Int64::MAX
        best_y = Int32::MAX
        best_x = Int32::MAX

        @free_rects.each do |free_rect|
          if free_rect.w >= w && free_rect.h >= h
            primary, secondary = score_fit(free_rect, w, h)
            if better_fit?(primary, secondary, free_rect.y, free_rect.x, false, best_primary, best_secondary, best_y, best_x, best_rotated)
              best_node = Rect.new(free_rect.x, free_rect.y, w, h)
              best_rotated = false
              best_primary = primary
              best_secondary = secondary
              best_y = free_rect.y
              best_x = free_rect.x
            end
          end

          if allow_rotation && w != h && free_rect.w >= h && free_rect.h >= w
            primary, secondary = score_fit(free_rect, h, w)
            if better_fit?(primary, secondary, free_rect.y, free_rect.x, true, best_primary, best_secondary, best_y, best_x, best_rotated)
              best_node = Rect.new(free_rect.x, free_rect.y, h, w)
              best_rotated = true
              best_primary = primary
              best_secondary = secondary
              best_y = free_rect.y
              best_x = free_rect.x
            end
          end
        end

        return unless node = best_node

        added = [] of Rect
        n = @free_rects.size
        i = 0
        while i < n
          if split_free_node(@free_rects[i], node, added)
            n -= 1
            @free_rects[i] = @free_rects[n] if i < n
            next
          end
          i += 1
        end
        @free_rects.truncate(0, n)
        prune_added_and_append(added)
        @used_rects << node if @heuristic.cp?
        {node, best_rotated}
      end

      private def score_fit(free_rect : Rect, rw : Int32, rh : Int32) : {Int64, Int64}
        leftover_h = (free_rect.w - rw).abs.to_i64
        leftover_v = (free_rect.h - rh).abs.to_i64
        short_side = Math.min(leftover_h, leftover_v)
        long_side = Math.max(leftover_h, leftover_v)

        case @heuristic
        in Heuristic::BLSF
          {long_side, short_side}
        in Heuristic::BAF
          {free_rect.area - (rw.to_i64 * rh.to_i64), short_side}
        in Heuristic::CP
          {-contact_point_score(free_rect.x, free_rect.y, rw, rh), short_side}
        in Heuristic::BSSF, Heuristic::Best
          {short_side, long_side}
        end
      end

      private def contact_point_score(x : Int32, y : Int32, rw : Int32, rh : Int32) : Int64
        score = 0_i64
        right = x + rw
        bottom = y + rh
        score += rh.to_i64 if x == 0 || right == @width
        score += rw.to_i64 if y == 0 || bottom == @height

        @used_rects.each do |used|
          if used.x == right || used.right == x
            score += common_interval_length(used.y, used.bottom, y, bottom)
          end
          if used.y == bottom || used.bottom == y
            score += common_interval_length(used.x, used.right, x, right)
          end
        end
        score
      end

      @[AlwaysInline]
      private def common_interval_length(a_start : Int32, a_end : Int32, b_start : Int32, b_end : Int32) : Int64
        return 0_i64 if a_end <= b_start || b_end <= a_start
        (Math.min(a_end, b_end) - Math.max(a_start, b_start)).to_i64
      end

      private def better_fit?(
        p1 : Int64, s1 : Int64, y1 : Int32, x1 : Int32, r1 : Bool,
        p2 : Int64, s2 : Int64, y2 : Int32, x2 : Int32, r2 : Bool,
      ) : Bool
        return p1 < p2 if p1 != p2
        return s1 < s2 if s1 != s2
        return y1 < y2 if y1 != y2
        return x1 < x2 if x1 != x2
        (r1 ? 1 : 0) < (r2 ? 1 : 0)
      end

      private def split_free_node(free_node : Rect, used_node : Rect, out_rects : Array(Rect)) : Bool
        return false unless free_node.intersects?(used_node)

        if used_node.x < free_node.right && used_node.right > free_node.x
          if used_node.y > free_node.y && used_node.y < free_node.bottom
            out_rects << Rect.new(free_node.x, free_node.y, free_node.w, used_node.y - free_node.y)
          end
          if used_node.bottom < free_node.bottom
            out_rects << Rect.new(free_node.x, used_node.bottom, free_node.w, free_node.bottom - used_node.bottom)
          end
        end

        if used_node.y < free_node.bottom && used_node.bottom > free_node.y
          if used_node.x > free_node.x && used_node.x < free_node.right
            out_rects << Rect.new(free_node.x, free_node.y, used_node.x - free_node.x, free_node.h)
          end
          if used_node.right < free_node.right
            out_rects << Rect.new(used_node.right, free_node.y, free_node.right - used_node.right, free_node.h)
          end
        end

        true
      end

      private def prune_added_and_append(added : Array(Rect)) : Nil
        return if added.empty?

        kept = [] of Rect
        added.each do |cand|
          contained = @free_rects.any?(&.contains?(cand))
          kept << cand unless contained
        end

        n = kept.size
        i = 0
        while i < n
          j = i + 1
          removed_i = false
          while j < n
            if kept[j].contains?(kept[i])
              n -= 1
              kept[i] = kept[n] if i < n
              removed_i = true
              break
            elsif kept[i].contains?(kept[j])
              n -= 1
              kept[j] = kept[n] if j < n
              next
            end
            j += 1
          end
          i += 1 unless removed_i
        end

        i = 0
        while i < n
          @free_rects << kept[i]
          i += 1
        end
      end
    end
  end
end
