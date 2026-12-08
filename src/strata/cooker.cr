require "json"
require "luster"
require "random/secure"
require "./geometry"
require "./transforms/trim"
require "./transforms/resize"

module Strata
  struct CookOptions
    property format : Luster::Format
    property quality : Int32
    property max_size : Int32?
    property width : Int32?
    property height : Int32?
    property filter : String
    property? trim : Bool
    property alpha_threshold : Float32
    property? bleed : Bool
    property bleed_radius : Int32
    property? pot : Bool

    def initialize(
      @format : Luster::Format = Luster::Format::PNG,
      @quality : Int32 = 90,
      @max_size : Int32? = nil,
      @width : Int32? = nil,
      @height : Int32? = nil,
      @filter : String = "lanczos",
      @trim : Bool = false,
      @alpha_threshold : Float32 = 0.0_f32,
      @bleed : Bool = false,
      @bleed_radius : Int32 = 4,
      @pot : Bool = false,
    )
    end
  end

  struct CookResult
    include JSON::Serializable

    getter input_path : String
    getter output_path : String
    getter metrics : SpriteMetrics
    getter warnings : Array(String)

    def initialize(
      @input_path : String,
      @output_path : String,
      @metrics : SpriteMetrics,
      @warnings : Array(String) = [] of String,
    )
    end
  end

  # Cooks individual 2D sprites and UI textures (trim, resize, bleed, POT, PNG/WebP).
  module Cooker
    def self.cook_image(image : Luster::Image, options : CookOptions) : Luster::Image
      cur = options.trim? ? Transforms::Trim.trim(image, alpha_threshold: options.alpha_threshold)[0] : image.clone

      if options.width || options.height || options.max_size || options.pot? || options.bleed?
        cur = Transforms::Resize.call(
          cur,
          width: options.width,
          height: options.height,
          max_size: options.max_size,
          filter: options.filter,
          bleed: options.bleed?,
          bleed_radius: options.bleed_radius,
          pot: options.pot?
        )
      end

      cur
    end

    def self.cook_file(input_path : String, output_path : String, options : CookOptions = CookOptions.new) : CookResult
      raise ValidationError.new("Input sprite not found: #{input_path}") unless File.file?(input_path)
      img = Luster.read(input_path, color_space: Luster::ColorSpace::SRGB)
      cooked = cook_image(img, options)

      write_atomic(output_path, cooked, options.format, options.quality)
      info = Luster.inspect_file(output_path)
      metrics = Transforms::Trim.analyze(cooked, file_size: info.file_size, has_alpha_channel: info.has_alpha?)

      CookResult.new(input_path: input_path, output_path: output_path, metrics: metrics)
    rescue ex : Luster::Error
      raise Error.new(ex.message || "Failed to cook sprite '#{input_path}'")
    end

    private def self.write_atomic(path : String, image : Luster::Image, format : Luster::Format, quality : Int32) : Nil
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        Luster.write(tmp, image, format: format, quality: quality)
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.file?(tmp)
        raise ex
      end
    end
  end
end
