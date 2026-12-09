require "json"
require "luster"
require "random/secure"
require "./geometry"
require "./codec/aseprite"
require "./parallel"
require "./transforms/trim"
require "./transforms/resize"

module Strata
  struct CookOptions
    property format : Luster::Format
    property quality : Int32
    property max_size : Int32?
    property width : Int32?
    property height : Int32?
    property scale : Float64?
    property filter : Transforms::Resize::Filter
    property? trim : Bool
    property alpha_threshold : Float32
    property? bleed : Bool
    property bleed_radius : Int32
    property? pot : Bool
    property pot_mode : Transforms::Resize::PotMode
    property margin : Int32
    property? premultiply_alpha : Bool

    def initialize(
      @format : Luster::Format = Luster::Format::PNG,
      @quality : Int32 = 90,
      @max_size : Int32? = nil,
      @width : Int32? = nil,
      @height : Int32? = nil,
      @scale : Float64? = nil,
      filter : Transforms::Resize::Filter | String = Transforms::Resize::Filter::Lanczos,
      @trim : Bool = false,
      @alpha_threshold : Float32 = 0.0_f32,
      @bleed : Bool = false,
      @bleed_radius : Int32 = 4,
      @pot : Bool = false,
      pot_mode : Transforms::Resize::PotMode | String = Transforms::Resize::PotMode::Stretch,
      @margin : Int32 = 0,
      @premultiply_alpha : Bool = false,
    )
      @filter = filter.is_a?(Transforms::Resize::Filter) ? filter : Transforms::Resize::Filter.parse(filter)
      @pot_mode = pot_mode.is_a?(Transforms::Resize::PotMode) ? pot_mode : Transforms::Resize::PotMode.parse(pot_mode)
    end

    def filter=(value : String) : Transforms::Resize::Filter
      @filter = Transforms::Resize::Filter.parse(value)
    end

    def pot_mode=(value : String) : Transforms::Resize::PotMode
      @pot_mode = Transforms::Resize::PotMode.parse(value)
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

  # Cooks individual 2D sprites and UI textures (trim, resize, bleed, POT, margin, premul, PNG/WebP).
  module Cooker
    IMAGE_EXTS = Set{".png", ".webp", ".jpg", ".jpeg", ".tga", ".ase", ".aseprite"}

    def self.cook_image(image : Luster::Image, options : CookOptions) : Luster::Image
      raise ValidationError.new("margin must be >= 0 (got #{options.margin})") if options.margin < 0

      cur = options.trim? ? Transforms::Trim.trim(image, alpha_threshold: options.alpha_threshold)[0] : image.clone

      if options.width || options.height || options.max_size || options.scale || options.bleed?
        cur = Transforms::Resize.call(
          cur,
          width: options.width,
          height: options.height,
          max_size: options.max_size,
          filter: options.filter,
          bleed: options.bleed?,
          bleed_radius: options.bleed_radius,
          pot: false,
          alpha_threshold: options.alpha_threshold,
          scale: options.scale
        )
      end

      if options.margin > 0
        cur = Transforms::Resize.add_margin(cur, options.margin)
        if options.bleed? && !options.pot?
          cur = Luster::Transforms::Bleed.call(cur, radius: options.bleed_radius, alpha_threshold: options.alpha_threshold)
        end
      end

      if options.pot?
        cur = Transforms::Resize.call(
          cur,
          max_size: options.max_size,
          filter: options.filter,
          bleed: options.bleed?,
          bleed_radius: options.bleed_radius,
          pot: true,
          alpha_threshold: options.alpha_threshold,
          pot_mode: options.pot_mode
        )
      end

      if options.premultiply_alpha?
        cur = Transforms::Resize.premultiply_alpha(cur)
      end

      cur
    end

    def self.cook_file(
      input_path : String,
      output_path : String,
      options : CookOptions = CookOptions.new,
      frame : Int32 = 0,
      only_layers : Array(String)? = nil,
      exclude_layers : Array(String)? = nil,
      include_hidden : Bool = false,
    ) : CookResult
      Strata.validate_output_format!(options.format)
      raise ValidationError.new("Input sprite not found: #{input_path}") unless File.file?(input_path)
      img = if Codec::Aseprite.aseprite_file?(input_path)
              doc = Codec::Aseprite.read(
                input_path,
                only_layers: only_layers,
                exclude_layers: exclude_layers,
                include_hidden: include_hidden
              )
              if frame < 0 || frame >= doc.frames.size
                raise ValidationError.new("Requested frame #{frame} out of range for '#{input_path}' (0..#{doc.frames.size - 1})")
              end
              doc.frames[frame].image
            else
              Luster.read(input_path, color_space: Luster::ColorSpace::SRGB)
            end
      cooked = cook_image(img, options)

      write_atomic(output_path, cooked, options.format, options.quality)
      info = Luster.inspect_file(output_path)
      metrics = Transforms::Trim.analyze(
        cooked,
        file_size: info.file_size,
        has_alpha_channel: info.has_alpha?,
        alpha_threshold: options.alpha_threshold
      )

      CookResult.new(input_path: input_path, output_path: output_path, metrics: metrics)
    rescue ex : Luster::Error
      raise Error.new(ex.message || "Failed to cook sprite '#{input_path}'")
    end

    def self.cook_directory(
      source_dir : String,
      output_dir : String,
      options : CookOptions = CookOptions.new,
      recursive : Bool = true,
      jobs : Int32 = Parallel.default_jobs,
    ) : Array(CookResult)
      Strata.validate_output_format!(options.format)
      raise ValidationError.new("Source directory does not exist: #{source_dir}") unless Dir.exists?(source_dir)

      files = [] of String
      collect_images(source_dir, recursive, files)
      files.sort!
      raise ValidationError.new("No sprite images found in '#{source_dir}'") if files.empty?

      src_abs = File.expand_path(source_dir)
      out_abs = File.expand_path(output_dir)
      ext = options.format.extension

      Parallel.map(files, jobs: jobs) do |input_path|
        rel = Path[File.expand_path(input_path)].relative_to(src_abs).to_s.tr("\\", "/")
        rel_dir = File.dirname(rel)
        stem = File.basename(rel, File.extname(rel))
        dest_dir = rel_dir == "." ? out_abs : File.join(out_abs, rel_dir)
        dest_path = File.join(dest_dir, "#{stem}#{ext}")
        cook_file(input_path, dest_path, options)
      end
    end

    private def self.collect_images(dir : String, recursive : Bool, out_files : Array(String)) : Nil
      Dir.children(dir).sort!.each do |entry|
        next if entry.starts_with?('.')
        full = File.join(dir, entry)
        next if File.symlink?(full)
        if File.directory?(full)
          collect_images(full, recursive, out_files) if recursive
        elsif File.file?(full) && IMAGE_EXTS.includes?(File.extname(entry).downcase)
          out_files << full
        end
      end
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
