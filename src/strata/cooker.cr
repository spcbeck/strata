require "digest/sha256"
require "json"
require "luster"
require "./geometry"
require "./cache"
require "./util"
require "./codec/aseprite"
require "./parallel"
require "./transforms/trim"
require "./transforms/resize"
require "./transforms/lookdev"

module Strata
  struct CookOptions
    property format : Luster::Format
    property quality : Int32
    property max_size : Int32?
    property width : Int32?
    property height : Int32?
    property scale : Float64?
    property filter : Transforms::Resize::Filter
    property fit_mode : Transforms::Resize::FitMode
    property? trim : Bool
    property alpha_threshold : Float32
    property? bleed : Bool
    property bleed_radius : Int32
    property? pot : Bool
    property pot_mode : Transforms::Resize::PotMode
    property margin : Int32
    property? premultiply_alpha : Bool
    property sharpen_amount : Float64?
    property sharpen_radius : Float64
    property sharpen_threshold : Float64
    property vignette : Float64?
    property vignette_softness : Float64
    property corner_radius : Float64?
    property outline_width : Int32
    property outline_color : String
    property? outline_expand : Bool
    property shadow_offset_x : Int32
    property shadow_offset_y : Int32
    property shadow_blur : Float64
    property shadow_color : String
    property? shadow_expand : Bool
    property quantize_colors : Int32?
    property? dither : Bool
    property? lossless : Bool
    property overlay_path : String?
    property overlay_fit : Transforms::LookDev::OverlayFit
    property? strip_opaque_alpha : Bool
    property cache_dir : String?
    property png_level : PngCompressionLevel
    property? png_auto_palette : Bool
    property ktx2_mode : Luster::Ktx2Mode?
    property? generate_mipmaps : Bool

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
      fit_mode : Transforms::Resize::FitMode | String = Transforms::Resize::FitMode::Stretch,
      @sharpen_amount : Float64? = nil,
      @sharpen_radius : Float64 = 1.0,
      @sharpen_threshold : Float64 = 0.0,
      @vignette : Float64? = nil,
      @vignette_softness : Float64 = 0.5,
      @corner_radius : Float64? = nil,
      @outline_width : Int32 = 0,
      @outline_color : String = "#000000ff",
      @outline_expand : Bool = true,
      @shadow_offset_x : Int32 = 0,
      @shadow_offset_y : Int32 = 0,
      @shadow_blur : Float64 = 0.0,
      @shadow_color : String = "#00000080",
      @shadow_expand : Bool = true,
      @quantize_colors : Int32? = nil,
      @dither : Bool = true,
      @lossless : Bool = false,
      @overlay_path : String? = nil,
      overlay_fit : Transforms::LookDev::OverlayFit | String = Transforms::LookDev::OverlayFit::Stretch,
      @strip_opaque_alpha : Bool = false,
      @cache_dir : String? = nil,
      png_level : PngCompressionLevel | String = PngCompressionLevel::Default,
      @png_auto_palette : Bool = false,
      ktx2_mode : (Luster::Ktx2Mode | String)? = nil,
      @generate_mipmaps : Bool = false,
    )
      @filter = filter.is_a?(Transforms::Resize::Filter) ? filter : Transforms::Resize::Filter.parse(filter)
      @pot_mode = pot_mode.is_a?(Transforms::Resize::PotMode) ? pot_mode : Transforms::Resize::PotMode.parse(pot_mode)
      @fit_mode = fit_mode.is_a?(Transforms::Resize::FitMode) ? fit_mode : Transforms::Resize::FitMode.parse(fit_mode)
      @overlay_fit = overlay_fit.is_a?(Transforms::LookDev::OverlayFit) ? overlay_fit : Transforms::LookDev::OverlayFit.parse(overlay_fit)
      @png_level = png_level.is_a?(PngCompressionLevel) ? png_level : PngCompressionLevel.parse(png_level)
      @ktx2_mode = ktx2_mode.is_a?(String) ? Luster::Ktx2Mode.parse(ktx2_mode) : ktx2_mode
    end

    def filter=(value : String) : Transforms::Resize::Filter
      @filter = Transforms::Resize::Filter.parse(value)
    end

    def pot_mode=(value : String) : Transforms::Resize::PotMode
      @pot_mode = Transforms::Resize::PotMode.parse(value)
    end

    def fit_mode=(value : String) : Transforms::Resize::FitMode
      @fit_mode = Transforms::Resize::FitMode.parse(value)
    end

    def overlay_fit=(value : String) : Transforms::LookDev::OverlayFit
      @overlay_fit = Transforms::LookDev::OverlayFit.parse(value)
    end

    def png_level=(value : String) : PngCompressionLevel
      @png_level = PngCompressionLevel.parse(value)
    end

    def ktx2_mode=(value : String?) : Luster::Ktx2Mode?
      @ktx2_mode = value ? Luster::Ktx2Mode.parse(value) : nil
    end

    def shadow_active? : Bool
      @shadow_blur > 0.0 || @shadow_offset_x != 0 || @shadow_offset_y != 0
    end

    def options_signature : String
      [
        @format.label,
        @quality,
        @max_size,
        @width,
        @height,
        @scale,
        @filter.label,
        @fit_mode.label,
        @trim,
        @alpha_threshold,
        @bleed,
        @bleed_radius,
        @pot,
        @pot_mode.label,
        @margin,
        @premultiply_alpha,
        @sharpen_amount,
        @sharpen_radius,
        @sharpen_threshold,
        @vignette,
        @vignette_softness,
        @corner_radius,
        @overlay_fit.label,
        @outline_width,
        @outline_color,
        @outline_expand,
        @shadow_offset_x,
        @shadow_offset_y,
        @shadow_blur,
        @shadow_color,
        @shadow_expand,
        @quantize_colors,
        @dither,
        @lossless,
        @strip_opaque_alpha,
        @png_level.label,
        @png_auto_palette,
        @ktx2_mode.try(&.label),
        @generate_mipmaps,
      ].join("|")
    end
  end

  struct CookResult
    include JSON::Serializable

    getter input_path : String
    getter output_path : String
    getter metrics : SpriteMetrics
    getter warnings : Array(String)
    getter? alpha_stripped : Bool = false
    getter? cached : Bool = false

    def initialize(
      @input_path : String,
      @output_path : String,
      @metrics : SpriteMetrics,
      @warnings : Array(String) = [] of String,
      @alpha_stripped : Bool = false,
      @cached : Bool = false,
    )
    end
  end

  # Cooks individual 2D sprites and UI textures (trim, resize, overlay, bleed, POT, margin, premul, strip alpha, PNG/WebP).
  module Cooker
    IMAGE_EXTS        = Set{".png", ".webp", ".jpg", ".jpeg", ".tga", ".ase", ".aseprite"}
    RASTER_IMAGE_EXTS = Set{".png", ".webp", ".jpg", ".jpeg", ".tga"}

    def self.cook_image(
      image : Luster::Image,
      options : CookOptions,
      overlay_image : Luster::Image? = nil,
    ) : Luster::Image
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
          scale: options.scale,
          fit_mode: options.fit_mode
        )
      end

      if (amt = options.sharpen_amount) && amt > 0.0
        cur = Transforms::LookDev.unsharp_mask(
          cur,
          amount: amt,
          radius: options.sharpen_radius,
          threshold: options.sharpen_threshold
        )
      end

      if (vig = options.vignette) && vig > 0.0
        cur = Transforms::LookDev.vignette(
          cur,
          strength: vig,
          softness: options.vignette_softness
        )
      end

      alpha_changed = false
      if (cr = options.corner_radius) && cr > 0.0
        cur = Transforms::LookDev.round_corners(cur, radius: cr)
        alpha_changed = true
      end

      resolved_overlay = if ov = overlay_image
                           ov
                         elsif ov_path = options.overlay_path
                           raise ValidationError.new("Overlay image not found: #{ov_path}") unless File.file?(ov_path)
                           Luster.read(ov_path, color_space: Luster::ColorSpace::SRGB)
                         end
      if ov = resolved_overlay
        cur = Transforms::LookDev.overlay(cur, ov, fit: options.overlay_fit, filter: options.filter)
        alpha_changed = true
      end

      if options.outline_width > 0
        cur = Transforms::LookDev.outline(
          cur,
          width: options.outline_width,
          color: options.outline_color,
          expand: options.outline_expand?,
          alpha_threshold: options.alpha_threshold
        )
        alpha_changed = true
      end

      if options.shadow_active?
        cur = Transforms::LookDev.drop_shadow(
          cur,
          offset_x: options.shadow_offset_x,
          offset_y: options.shadow_offset_y,
          blur_radius: options.shadow_blur,
          color: options.shadow_color,
          expand: options.shadow_expand?
        )
        alpha_changed = true
      end

      if options.margin > 0
        cur = Transforms::Resize.add_margin(cur, options.margin)
        alpha_changed = true
      end

      if options.bleed? && !options.pot? && alpha_changed
        cur = Luster::Transforms::Bleed.call(cur, radius: options.bleed_radius, alpha_threshold: options.alpha_threshold)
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
      preloaded_overlay : Luster::Image? = nil,
      overlay_hash : String? = nil,
    ) : CookResult
      Strata.validate_output_format!(options.format)
      raise ValidationError.new("Input sprite not found: #{input_path}") unless File.file?(input_path)
      if preloaded_overlay.nil? && (ov_path = options.overlay_path)
        raise ValidationError.new("Overlay image not found: #{ov_path}") unless File.file?(ov_path)
      end

      cache_dir = options.cache_dir
      ov_hash = ""
      if cache_dir
        ov_hash = overlay_hash || ((ov_path = options.overlay_path) ? BuildCache.file_sha256(ov_path) : "")
        input_hash = BuildCache.file_sha256(input_path)
        sig = compute_cook_signature(input_hash, ov_hash, options, frame, only_layers, exclude_layers, include_hidden)
        if entry = BuildCache.lookup_cook(cache_dir, output_path, sig)
          return CookResult.new(
            input_path: input_path,
            output_path: output_path,
            metrics: entry.metrics,
            alpha_stripped: entry.alpha_stripped?,
            cached: true
          )
        end
      end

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
      cooked = cook_image(img, options, overlay_image: preloaded_overlay)
      is_opaque = Util.opaque_alpha?(cooked)

      Util.write_image_atomic(
        output_path,
        cooked,
        options.format,
        options.quality,
        quantize_colors: options.quantize_colors,
        dither: options.dither?,
        lossless: options.lossless?,
        strip_opaque_alpha: options.strip_opaque_alpha?,
        png_level: options.png_level,
        png_auto_palette: options.png_auto_palette?,
        ktx2_mode: options.ktx2_mode,
        generate_mipmaps: options.generate_mipmaps?
      )
      info = Luster.inspect_file(output_path)
      metrics = Transforms::Trim.analyze(
        cooked,
        file_size: info.file_size,
        has_alpha_channel: info.has_alpha?,
        alpha_threshold: options.alpha_threshold
      )
      stripped = options.strip_opaque_alpha? && is_opaque && !info.has_alpha?

      if cache_dir && sig
        out_hash = BuildCache.file_sha256(output_path)
        post_sig = if File.expand_path(input_path) == File.expand_path(output_path)
                     compute_cook_signature(out_hash, ov_hash, options, frame, only_layers, exclude_layers, include_hidden)
                   end
        BuildCache.store_cook(
          cache_dir,
          output_path,
          BuildCache::CookEntry.new(
            signature: sig,
            output_path: File.expand_path(output_path),
            output_hash: out_hash,
            metrics: metrics,
            post_signature: post_sig,
            alpha_stripped: stripped
          )
        )
      end

      CookResult.new(
        input_path: input_path,
        output_path: output_path,
        metrics: metrics,
        alpha_stripped: stripped,
        cached: false
      )
    rescue ex : Luster::Error
      raise Error.new(ex.message || "Failed to cook sprite '#{input_path}'")
    end

    def self.cook_directory(
      source_dir : String,
      output_dir : String,
      options : CookOptions = CookOptions.new,
      recursive : Bool = true,
      jobs : Int32 = Parallel.default_jobs,
      in_place : Bool = false,
      preserve_format : Bool = false,
    ) : Array(CookResult)
      Strata.validate_output_format!(options.format) unless in_place && preserve_format
      raise ValidationError.new("Source directory does not exist: #{source_dir}") unless Dir.exists?(source_dir)

      overlay_img : Luster::Image? = nil
      ov_hash : String? = nil
      overlay_abs : String? = nil
      if ov_path = options.overlay_path
        raise ValidationError.new("Overlay image not found: #{ov_path}") unless File.file?(ov_path)
        overlay_img = Luster.read(ov_path, color_space: Luster::ColorSpace::SRGB)
        ov_hash = BuildCache.file_sha256(ov_path) if options.cache_dir
        overlay_abs = File.expand_path(ov_path)
      end

      exts = in_place ? RASTER_IMAGE_EXTS : IMAGE_EXTS
      files = [] of String
      Util.collect_files(source_dir, exts, recursive, files)
      if ov_abs = overlay_abs
        files.reject! { |path| File.expand_path(path) == ov_abs }
      end
      files.sort!
      raise ValidationError.new("No sprite images found in '#{source_dir}'") if files.empty?

      src_abs = File.expand_path(source_dir)
      out_abs = File.expand_path(output_dir)
      ext = options.format.extension

      unless in_place
        seen_dests = {} of String => String
        files.each do |input_path|
          rel = Path[File.expand_path(input_path)].relative_to(src_abs).to_s.tr("\\", "/")
          rel_dir = File.dirname(rel)
          stem = File.basename(rel, File.extname(rel))
          dest_dir = rel_dir == "." ? out_abs : File.join(out_abs, rel_dir)
          dest_path = File.expand_path(File.join(dest_dir, "#{stem}#{ext}"))
          if prev_src = seen_dests[dest_path]?
            raise ValidationError.new("Output collision in cook_directory: '#{prev_src}' and '#{input_path}' both target '#{dest_path}'")
          end
          seen_dests[dest_path] = input_path
        end
      end

      Parallel.map(files, jobs: jobs) do |input_path|
        if in_place
          in_fmt = Luster::Format.from_extension(input_path)
          Strata.validate_output_format!(in_fmt)
          file_opts = options
          if preserve_format
            file_opts.format = in_fmt
          elsif in_fmt != options.format
            raise ValidationError.new("--in-place format '#{options.format.label}' does not match input file '#{input_path}' (omit --format to preserve each file's format)")
          end
          cook_file(
            input_path,
            input_path,
            file_opts,
            preloaded_overlay: overlay_img,
            overlay_hash: ov_hash
          )
        else
          rel = Path[File.expand_path(input_path)].relative_to(src_abs).to_s.tr("\\", "/")
          rel_dir = File.dirname(rel)
          stem = File.basename(rel, File.extname(rel))
          dest_dir = rel_dir == "." ? out_abs : File.join(out_abs, rel_dir)
          dest_path = File.join(dest_dir, "#{stem}#{ext}")
          cook_file(
            input_path,
            dest_path,
            options,
            preloaded_overlay: overlay_img,
            overlay_hash: ov_hash
          )
        end
      end
    end

    private def self.compute_cook_signature(
      input_hash : String,
      overlay_hash : String,
      options : CookOptions,
      frame : Int32,
      only_layers : Array(String)?,
      exclude_layers : Array(String)?,
      include_hidden : Bool,
    ) : String
      digest = Digest::SHA256.new
      digest.update("strata-cook-v1:#{Strata::VERSION}\n")
      digest.update("#{input_hash}\n")
      digest.update("#{overlay_hash}\n")
      digest.update("#{options.options_signature}\n")
      digest.update("#{frame}|#{only_layers.try(&.join(','))}|#{exclude_layers.try(&.join(','))}|#{include_hidden}\n")
      digest.final.hexstring
    end
  end
end
