require "json"

module Strata
  # Axis-aligned integer rectangle.
  struct Rect
    include JSON::Serializable

    getter x : Int32
    getter y : Int32
    getter w : Int32
    getter h : Int32

    def initialize(@x : Int32, @y : Int32, @w : Int32, @h : Int32)
    end

    def right : Int32
      @x + @w
    end

    def bottom : Int32
      @y + @h
    end

    def area : Int64
      @w.to_i64 * @h.to_i64
    end

    def empty? : Bool
      @w <= 0 || @h <= 0
    end

    def intersects?(other : Rect) : Bool
      @x < other.right && right > other.x && @y < other.bottom && bottom > other.y
    end

    def contains?(other : Rect) : Bool
      other.x >= @x && other.y >= @y && other.right <= right && other.bottom <= bottom
    end
  end

  # Tight opaque bounds and ground-anchor metrics relative to original sprite dimensions.
  struct AnchorMetrics
    include JSON::Serializable

    getter opaque_bounds : Rect
    getter foot_y : Int32
    getter foot_frac : Float64

    def initialize(@opaque_bounds : Rect, @foot_y : Int32, @foot_frac : Float64)
    end
  end

  # Tight opaque crop bounds relative to original sprite dimensions.
  struct TrimBounds
    include JSON::Serializable

    getter orig_w : Int32
    getter orig_h : Int32
    getter crop : Rect

    def initialize(@orig_w : Int32, @orig_h : Int32, @crop : Rect)
    end

    def margin_left : Int32
      @crop.x
    end

    def margin_top : Int32
      @crop.y
    end

    def margin_right : Int32
      Math.max(0, @orig_w - @crop.right)
    end

    def margin_bottom : Int32
      Math.max(0, @orig_h - @crop.bottom)
    end

    def trimmed? : Bool
      @crop.x > 0 || @crop.y > 0 || @crop.w < @orig_w || @crop.h < @orig_h
    end
  end

  # 2D sprite & UI inspection metrics.
  struct SpriteMetrics
    include JSON::Serializable

    getter width : Int32
    getter height : Int32
    getter file_size : Int64
    getter ram_bytes : Int64
    getter? has_alpha_channel : Bool
    getter? uses_transparency : Bool
    getter transparent_pixels : Int64
    getter semitransparent_pixels : Int64 = 0_i64
    getter total_pixels : Int64
    getter transparent_ratio : Float64
    getter trim_bounds : TrimBounds
    getter wasted_margin_ratio : Float64

    def initialize(
      @width : Int32,
      @height : Int32,
      @file_size : Int64,
      @ram_bytes : Int64,
      @has_alpha_channel : Bool,
      @uses_transparency : Bool,
      @transparent_pixels : Int64,
      @total_pixels : Int64,
      @transparent_ratio : Float64,
      @trim_bounds : TrimBounds,
      @wasted_margin_ratio : Float64,
      @semitransparent_pixels : Int64 = 0_i64,
    )
    end
  end

  # Packed sprite entry inside a multi-page atlas manifest.
  struct SpriteEntry
    include JSON::Serializable

    getter name : String
    getter page : Int32
    getter region : Rect
    getter orig_w : Int32
    getter orig_h : Int32
    getter margin_left : Int32
    getter margin_top : Int32
    getter margin_w : Int32
    getter margin_h : Int32
    getter? trimmed : Bool
    getter? rotated : Bool = false
    getter alias_of : String? = nil
    getter pivot_x : Int32? = nil
    getter pivot_y : Int32? = nil
    getter user_data : String? = nil
    getter polygon : Array({Float64, Float64})? = nil
    getter opaque_bounds : Rect? = nil
    getter foot_y : Int32? = nil
    getter foot_frac : Float64? = nil

    def initialize(
      @name : String,
      @page : Int32,
      @region : Rect,
      @orig_w : Int32,
      @orig_h : Int32,
      @margin_left : Int32 = 0,
      @margin_top : Int32 = 0,
      @trimmed : Bool = false,
      @rotated : Bool = false,
      @alias_of : String? = nil,
      @pivot_x : Int32? = nil,
      @pivot_y : Int32? = nil,
      @user_data : String? = nil,
      @polygon : Array({Float64, Float64})? = nil,
      @opaque_bounds : Rect? = nil,
      @foot_y : Int32? = nil,
      @foot_frac : Float64? = nil,
    )
      placed_w = @rotated ? @region.h : @region.w
      placed_h = @rotated ? @region.w : @region.h
      @margin_w = Math.max(0, @orig_w - placed_w)
      @margin_h = Math.max(0, @orig_h - placed_h)
    end
  end
end
