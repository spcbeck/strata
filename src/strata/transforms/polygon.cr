require "json"
require "luster"
require "../errors"

module Strata
  module Transforms
    # Computes minimal enclosing convex polygon hulls to reduce transparent 2D overdraw.
    module Polygon
      struct Hull
        include JSON::Serializable

        getter vertices : Array({Float64, Float64})
        getter area : Float64
        getter saved_overdraw_ratio : Float64

        def initialize(
          @vertices : Array({Float64, Float64}),
          @area : Float64,
          @saved_overdraw_ratio : Float64,
        )
        end
      end

      def self.compute_hull(
        image : Luster::Image,
        alpha_threshold : Float32 = 0.0_f32,
        max_vertices : Int32 = 8,
      ) : Hull
        raise ValidationError.new("polygon max_vertices must be >= 3 (got #{max_vertices})") if max_vertices < 3

        w = image.width
        h = image.height
        pix = image.pixels
        points = [] of {Int32, Int32}
        y = 0
        while y < h
          row_left = w
          row_right = -1
          off = y * w * 4 + 3
          x = 0
          while x < w
            if pix[off] > alpha_threshold
              row_left = x if x < row_left
              row_right = x if x > row_right
            end
            off += 4
            x += 1
          end

          if row_right >= row_left
            points << {row_left, y}
            points << {row_left, y + 1}
            points << {row_right + 1, y}
            points << {row_right + 1, y + 1}
          end
          y += 1
        end

        build_hull_from_points(points, w, h, max_vertices)
      end

      def self.compute_hull_rgba8(
        pixels : Bytes,
        w : Int32,
        h : Int32,
        alpha_threshold : Float32 = 0.0_f32,
        max_vertices : Int32 = 8,
      ) : Hull
        raise ValidationError.new("polygon max_vertices must be >= 3 (got #{max_vertices})") if max_vertices < 3

        min_a : UInt8? = nil
        256.times do |a|
          if (a.to_f32 / 255.0_f32) > alpha_threshold
            min_a = a.to_u8
            break
          end
        end

        points = [] of {Int32, Int32}
        if thresh_a = min_a
          y = 0
          while y < h
            row_left = w
            row_right = -1
            off = y * w * 4 + 3
            x = 0
            while x < w
              if pixels[off] >= thresh_a
                row_left = x if x < row_left
                row_right = x if x > row_right
              end
              off += 4
              x += 1
            end

            if row_right >= row_left
              points << {row_left, y}
              points << {row_left, y + 1}
              points << {row_right + 1, y}
              points << {row_right + 1, y + 1}
            end
            y += 1
          end
        end

        build_hull_from_points(points, w, h, max_vertices)
      end

      private def self.build_hull_from_points(
        points : Array({Int32, Int32}),
        w : Int32,
        h : Int32,
        max_vertices : Int32,
      ) : Hull
        box_area = w.to_f64 * h.to_f64
        if points.empty?
          rect_verts = [{0.0, 0.0}, {w.to_f64, 0.0}, {w.to_f64, h.to_f64}, {0.0, h.to_f64}]
          return Hull.new(vertices: rect_verts, area: box_area, saved_overdraw_ratio: 0.0)
        end

        hull_int = monotone_chain(points)
        if hull_int.size < 3
          rect_verts = [{0.0, 0.0}, {w.to_f64, 0.0}, {w.to_f64, h.to_f64}, {0.0, h.to_f64}]
          return Hull.new(vertices: rect_verts, area: box_area, saved_overdraw_ratio: 0.0)
        end

        verts = hull_int.map { |(pt_x, pt_y)| {pt_x.to_f64, pt_y.to_f64} }
        verts = simplify_enclosing(verts, max_vertices, w.to_f64, h.to_f64)
        poly_area = polygon_area(verts)
        saved = box_area > 0.0 ? Math.max(0.0, 1.0 - (poly_area / box_area)).round(4) : 0.0

        Hull.new(vertices: verts, area: poly_area.round(4), saved_overdraw_ratio: saved)
      end

      private def self.monotone_chain(points : Array({Int32, Int32})) : Array({Int32, Int32})
        sorted = points.uniq.sort!
        return sorted if sorted.size <= 2

        lower = [] of {Int32, Int32}
        sorted.each do |point|
          while lower.size >= 2 && cross_int(lower[-2], lower[-1], point) <= 0_i64
            lower.pop
          end
          lower << point
        end

        upper = [] of {Int32, Int32}
        sorted.reverse_each do |point|
          while upper.size >= 2 && cross_int(upper[-2], upper[-1], point) <= 0_i64
            upper.pop
          end
          upper << point
        end

        lower.pop
        upper.pop
        lower.concat(upper)
        lower
      end

      private def self.cross_int(o : {Int32, Int32}, a : {Int32, Int32}, b : {Int32, Int32}) : Int64
        (a[0].to_i64 - o[0].to_i64) * (b[1].to_i64 - o[1].to_i64) -
          (a[1].to_i64 - o[1].to_i64) * (b[0].to_i64 - o[0].to_i64)
      end

      private def self.cross_f(
        ax : Float64, ay : Float64,
        bx : Float64, by : Float64,
      ) : Float64
        ax * by - ay * bx
      end

      private def self.simplify_enclosing(
        verts : Array({Float64, Float64}),
        max_vertices : Int32,
        bounds_w : Float64,
        bounds_h : Float64,
      ) : Array({Float64, Float64})
        cur = verts.dup
        while cur.size > max_vertices
          n = cur.size
          best_idx = -1
          best_added_area = Float64::INFINITY
          best_pt = {0.0, 0.0}

          n.times do |i|
            a = cur[(i - 1) % n]
            b = cur[i]
            c = cur[(i + 1) % n]
            d = cur[(i + 2) % n]

            abx = b[0] - a[0]
            aby = b[1] - a[1]
            cdx = d[0] - c[0]
            cdy = d[1] - c[1]
            denom = cross_f(abx, aby, cdx, cdy)
            # Edges must turn outward cleanly to form a finite enclosing intersection.
            next if denom <= 1e-9

            acx = c[0] - a[0]
            acy = c[1] - a[1]
            t = cross_f(acx, acy, cdx, cdy) / denom
            next if t < 0.0

            ix = a[0] + t * abx
            iy = a[1] + t * aby
            next if ix < -0.5 || ix > bounds_w + 0.5 || iy < -0.5 || iy > bounds_h + 0.5
            ix = ix.clamp(0.0, bounds_w)
            iy = iy.clamp(0.0, bounds_h)

            added_area = 0.5 * cross_f(ix - b[0], iy - b[1], c[0] - b[0], c[1] - b[1]).abs
            if added_area < best_added_area
              best_added_area = added_area
              best_idx = i
              best_pt = {ix, iy}
            end
          end

          break if best_idx < 0
          i1 = (best_idx + 1) % n
          cur[best_idx] = best_pt
          cur.delete_at(i1)
        end
        cur
      end

      private def self.polygon_area(verts : Array({Float64, Float64})) : Float64
        return 0.0 if verts.size < 3
        sum = 0.0
        n = verts.size
        n.times do |i|
          x1, y1 = verts[i]
          x2, y2 = verts[(i + 1) % n]
          sum += x1 * y2 - x2 * y1
        end
        (sum * 0.5).abs
      end
    end
  end
end
