require "digest/sha256"
require "json"
require "luster"
require "../geometry"
require "../cache"
require "../util"
require "../codec/aseprite"
require "../codec/cube_lut"
require "../codec/palette"
require "../parallel"
require "../transforms/trim"
require "../transforms/resize"
require "../transforms/bevel_normal"
require "../transforms/blit"
require "../transforms/slice"
require "../transforms/polygon"
require "../godot/atlas_emitter"
require "./max_rects"
require "./rgba8"

module Strata
  module Atlas
    struct PackOptions
      property output_dir : String
      property name : String
      property max_width : Int32
      property max_height : Int32
      property padding : Int32
      property extrude : Int32
      property? trim : Bool
      property alpha_threshold : Float32
      property? bleed : Bool
      property bleed_radius : Int32
      property? pot : Bool
      property format : Luster::Format
      property quality : Int32
      property? emit_json : Bool
      property? emit_godot_atlas : Bool
      property? emit_godot_sprite_frames : Bool
      property? preserve_subdirs : Bool
      property? godot_filter_clip : Bool
      property animation_configs : Hash(String, Godot::AtlasEmitter::AnimationConfig)?
      property nine_slice_configs : Hash(String, Godot::AtlasEmitter::NineSliceConfig)?
      property heuristic : Heuristic
      property? compact : Bool
      property? deduplicate : Bool
      property? allow_rotation : Bool
      property? clean_stale : Bool
      property? debug_overlay : Bool
      property jobs : Int32
      property fps : Float64
      property res_root : String?
      property quantize_colors : Int32?
      property? dither : Bool
      property dither_mode : Transforms::Quantize::DitherMode
      property dither_strength : Float64
      property palette_path : String?
      property companion_suffixes : Array(String)?
      property? emit_godot_canvas_texture : Bool
      property? emit_godot_polygon_mesh : Bool
      property polygon_max_vertices : Int32
      property pivots : Hash(String, {Int32, Int32})?
      property user_data : Hash(String, String)?
      property? lossless : Bool
      property? emit_anchor_metrics : Bool
      property anchor_alpha_threshold : UInt8
      property anchor_min_row_pixels : Int32
      property? emit_caster_mask : Bool
      property caster_alpha_threshold : UInt8
      property cache_dir : String?
      property png_level : PngCompressionLevel
      property? png_auto_palette : Bool
      property ktx2_mode : Luster::Ktx2Mode?
      property? generate_mipmaps : Bool
      property? auto_normal : Bool
      property normal_strength : Float32
      property normal_bevel_width : Float64
      property normal_luma_weight : Float32
      property normal_filter : Luster::Transforms::Normal::HeightFilter
      property lut_path : String?
      property lut_strength : Float64
      property lut_space : Codec::CubeLut::ColorSpace

      def initialize(
        @output_dir : String = ".",
        @name : String = "atlas",
        @max_width : Int32 = 2048,
        @max_height : Int32 = 2048,
        @padding : Int32 = 2,
        @extrude : Int32 = 1,
        @trim : Bool = true,
        @alpha_threshold : Float32 = 0.0_f32,
        @bleed : Bool = true,
        @bleed_radius : Int32 = 4,
        @pot : Bool = false,
        @format : Luster::Format = Luster::Format::PNG,
        @quality : Int32 = 90,
        @emit_json : Bool = true,
        @emit_godot_atlas : Bool = false,
        @emit_godot_sprite_frames : Bool = false,
        @preserve_subdirs : Bool = false,
        @godot_filter_clip : Bool = false,
        @animation_configs : Hash(String, Godot::AtlasEmitter::AnimationConfig)? = nil,
        @nine_slice_configs : Hash(String, Godot::AtlasEmitter::NineSliceConfig)? = nil,
        heuristic : Heuristic | String = Heuristic::Best,
        @compact : Bool = true,
        @deduplicate : Bool = true,
        @allow_rotation : Bool = false,
        @clean_stale : Bool = false,
        @debug_overlay : Bool = false,
        @jobs : Int32 = Parallel.default_jobs,
        @fps : Float64 = 12.0,
        @res_root : String? = nil,
        @quantize_colors : Int32? = nil,
        @dither : Bool = true,
        dither_mode : (Transforms::Quantize::DitherMode | String)? = nil,
        @dither_strength : Float64 = 1.0,
        @palette_path : String? = nil,
        @companion_suffixes : Array(String)? = nil,
        @emit_godot_canvas_texture : Bool = false,
        @emit_godot_polygon_mesh : Bool = false,
        @polygon_max_vertices : Int32 = 8,
        @pivots : Hash(String, {Int32, Int32})? = nil,
        @user_data : Hash(String, String)? = nil,
        @lossless : Bool = false,
        @emit_anchor_metrics : Bool = false,
        @anchor_alpha_threshold : UInt8 = 200_u8,
        @anchor_min_row_pixels : Int32 = 2,
        @emit_caster_mask : Bool = false,
        @caster_alpha_threshold : UInt8 = 200_u8,
        @cache_dir : String? = nil,
        png_level : PngCompressionLevel | String = PngCompressionLevel::Default,
        @png_auto_palette : Bool = false,
        ktx2_mode : (Luster::Ktx2Mode | String)? = nil,
        @generate_mipmaps : Bool = false,
        @auto_normal : Bool = false,
        @normal_strength : Float32 = 2.0_f32,
        @normal_bevel_width : Float64 = 4.0,
        @normal_luma_weight : Float32 = 0.25_f32,
        normal_filter : Luster::Transforms::Normal::HeightFilter | String = Luster::Transforms::Normal::HeightFilter::Sobel,
        @lut_path : String? = nil,
        @lut_strength : Float64 = 1.0,
        lut_space : Codec::CubeLut::ColorSpace | String = Codec::CubeLut::ColorSpace::SRGB,
      )
        @heuristic = heuristic.is_a?(Heuristic) ? heuristic : Heuristic.parse(heuristic)
        @png_level = png_level.is_a?(PngCompressionLevel) ? png_level : PngCompressionLevel.parse(png_level)
        @ktx2_mode = ktx2_mode.is_a?(String) ? Luster::Ktx2Mode.parse(ktx2_mode) : ktx2_mode
        @normal_filter = case normal_filter
                         when Luster::Transforms::Normal::HeightFilter then normal_filter
                         else                                               parse_normal_filter(normal_filter)
                         end
        @lut_space = lut_space.is_a?(Codec::CubeLut::ColorSpace) ? lut_space : Codec::CubeLut::ColorSpace.parse(lut_space)
        @dither_mode = case dither_mode
                       when Transforms::Quantize::DitherMode
                         @dither = !dither_mode.none?
                         dither_mode
                       when String
                         parsed = Transforms::Quantize::DitherMode.parse(dither_mode)
                         @dither = !parsed.none?
                         parsed
                       else
                         @dither ? Transforms::Quantize::DitherMode::FloydSteinberg : Transforms::Quantize::DitherMode::None
                       end
      end

      def dither=(value : Bool) : Bool
        @dither = value
        if !value
          @dither_mode = Transforms::Quantize::DitherMode::None
        elsif @dither_mode.none?
          @dither_mode = Transforms::Quantize::DitherMode::FloydSteinberg
        end
        value
      end

      def dither_mode=(value : Transforms::Quantize::DitherMode | String) : Transforms::Quantize::DitherMode
        parsed = value.is_a?(Transforms::Quantize::DitherMode) ? value : Transforms::Quantize::DitherMode.parse(value)
        @dither_mode = parsed
        @dither = !parsed.none?
        parsed
      end

      def effective_dither_mode : Transforms::Quantize::DitherMode
        @dither ? @dither_mode : Transforms::Quantize::DitherMode::None
      end

      def lut_space=(value : String) : Codec::CubeLut::ColorSpace
        @lut_space = Codec::CubeLut::ColorSpace.parse(value)
      end

      def normal_filter=(value : String) : Luster::Transforms::Normal::HeightFilter
        @normal_filter = parse_normal_filter(value)
      end

      def bevel_normal_options : Transforms::BevelNormal::Options
        Transforms::BevelNormal::Options.new(
          strength: @normal_strength,
          bevel_width: @normal_bevel_width,
          luma_weight: @normal_luma_weight,
          filter: @normal_filter,
          alpha_threshold: @alpha_threshold
        )
      end

      private def parse_normal_filter(raw : String) : Luster::Transforms::Normal::HeightFilter
        Luster::Transforms::Normal::HeightFilter.parse(raw)
      rescue ex : Luster::Error
        raise ValidationError.new(ex.message || "Unsupported height filter '#{raw}'")
      end

      def heuristic=(value : String) : Heuristic
        @heuristic = Heuristic.parse(value)
      end

      def png_level=(value : String) : PngCompressionLevel
        @png_level = PngCompressionLevel.parse(value)
      end

      def ktx2_mode=(value : String?) : Luster::Ktx2Mode?
        @ktx2_mode = value ? Luster::Ktx2Mode.parse(value) : nil
      end

      def options_signature : String
        anim_sig = if cfgs = @animation_configs
                     cfgs.keys.sort!.map do |anim_key|
                       cfg = cfgs[anim_key]
                       durs = cfg.frame_durations.try do |dur_map|
                         dur_map.keys.sort!.map { |fidx| "#{fidx}:#{dur_map[fidx]}" }.join(",")
                       end
                       "#{anim_key}=#{cfg.fps},#{cfg.loop?},[#{durs}]"
                     end.join(";")
                   else
                     ""
                   end
        ns_sig = if ns_cfgs = @nine_slice_configs
                   ns_cfgs.keys.sort!.map do |ns_key|
                     ns = ns_cfgs[ns_key]
                     "#{ns_key}=#{ns.left},#{ns.top},#{ns.right},#{ns.bottom}"
                   end.join(";")
                 else
                   ""
                 end
        pivots_sig = if pmap = @pivots
                       pmap.keys.sort!.map { |pkey| "#{pkey}=#{pmap[pkey][0]},#{pmap[pkey][1]}" }.join(";")
                     else
                       ""
                     end
        ud_sig = if umap = @user_data
                   umap.keys.sort!.map { |ukey| "#{ukey}=#{umap[ukey]}" }.join(";")
                 else
                   ""
                 end
        [
          File.expand_path(@output_dir),
          @name,
          @max_width,
          @max_height,
          @padding,
          @extrude,
          @trim,
          @alpha_threshold,
          @bleed,
          @bleed_radius,
          @pot,
          @format.label,
          @quality,
          @emit_json,
          @emit_godot_atlas,
          @emit_godot_sprite_frames,
          @preserve_subdirs,
          @godot_filter_clip,
          anim_sig,
          ns_sig,
          @heuristic.label,
          @compact,
          @deduplicate,
          @allow_rotation,
          @clean_stale,
          @debug_overlay,
          @fps,
          @res_root.try { |root| File.expand_path(root) },
          @quantize_colors,
          @dither,
          @dither_mode.label,
          @dither_strength,
          @companion_suffixes.try(&.join(",")),
          @emit_godot_canvas_texture,
          @emit_godot_polygon_mesh,
          @polygon_max_vertices,
          pivots_sig,
          ud_sig,
          @lossless,
          @emit_anchor_metrics,
          @anchor_alpha_threshold,
          @anchor_min_row_pixels,
          @emit_caster_mask,
          @caster_alpha_threshold,
          @png_level.label,
          @png_auto_palette,
          @ktx2_mode.try(&.label),
          @generate_mipmaps,
          @auto_normal,
          @normal_strength,
          @normal_bevel_width,
          @normal_luma_weight,
          @normal_filter.label,
          @lut_strength,
          @lut_space.label,
        ].join("|")
      end
    end

    struct PageInfo
      include JSON::Serializable

      getter index : Int32
      getter path : String
      getter width : Int32
      getter height : Int32
      getter sprite_count : Int32 = 0
      getter used_pixels : Int64 = 0_i64
      getter fill_ratio : Float64 = 0.0
      getter vram_bytes : Int64 = 0_i64
      getter file_size : Int64 = 0_i64
      getter companions : Hash(String, String) = {} of String => String
      getter mask_image : String? = nil

      def initialize(
        @index : Int32,
        @path : String,
        @width : Int32,
        @height : Int32,
        @sprite_count : Int32 = 0,
        @used_pixels : Int64 = 0_i64,
        @fill_ratio : Float64 = 0.0,
        @companions : Hash(String, String) = {} of String => String,
        @mask_image : String? = nil,
        @vram_bytes : Int64 = 0_i64,
        @file_size : Int64 = 0_i64,
      )
      end
    end

    struct PackManifest
      include JSON::Serializable

      getter name : String
      getter pages : Array(PageInfo)
      getter sprites : Array(SpriteEntry)
      getter deduplicated_count : Int32 = 0
      getter fill_ratio : Float64 = 0.0
      getter vram_bytes : Int64 = 0_i64
      getter file_size : Int64 = 0_i64
      getter files : Array(String) = [] of String

      def initialize(
        @name : String,
        @pages : Array(PageInfo),
        @sprites : Array(SpriteEntry),
        @deduplicated_count : Int32 = 0,
        @fill_ratio : Float64 = 0.0,
        @files : Array(String) = [] of String,
        @vram_bytes : Int64 = 0_i64,
        @file_size : Int64 = 0_i64,
      )
      end
    end

    struct PackResult
      include JSON::Serializable

      getter manifest : PackManifest
      getter page_paths : Array(String)
      getter companion_paths : Array(String) = [] of String
      getter mask_paths : Array(String) = [] of String
      getter manifest_path : String?
      getter resource_paths : Array(String)
      getter debug_paths : Array(String) = [] of String
      getter stale_files_removed : Array(String) = [] of String
      getter warnings : Array(String)
      getter vram_bytes : Int64 = 0_i64
      getter fill_ratio : Float64 = 0.0
      getter? cached : Bool = false

      def initialize(
        @manifest : PackManifest,
        @page_paths : Array(String),
        @manifest_path : String? = nil,
        @resource_paths : Array(String) = [] of String,
        @debug_paths : Array(String) = [] of String,
        @stale_files_removed : Array(String) = [] of String,
        @warnings : Array(String) = [] of String,
        @companion_paths : Array(String) = [] of String,
        @mask_paths : Array(String) = [] of String,
        @vram_bytes : Int64 = 0_i64,
        @fill_ratio : Float64 = 0.0,
        @cached : Bool = false,
      )
      end

      def with_cached(flag : Bool) : PackResult
        PackResult.new(
          manifest: @manifest,
          page_paths: @page_paths,
          manifest_path: @manifest_path,
          resource_paths: @resource_paths,
          debug_paths: @debug_paths,
          stale_files_removed: @stale_files_removed,
          warnings: @warnings,
          companion_paths: @companion_paths,
          mask_paths: @mask_paths,
          vram_bytes: @vram_bytes,
          fill_ratio: @fill_ratio,
          cached: flag
        )
      end
    end

    private record PreparedSprite,
      name : String,
      image : Rgba8Image,
      bounds : TrimBounds,
      trimmed : Bool,
      content_hash : String,
      hull : Transforms::Polygon::Hull? = nil,
      anchor_metrics : AnchorMetrics? = nil,
      companions : Hash(String, Rgba8Image)? = nil

    private record AliasSprite,
      name : String,
      bounds : TrimBounds,
      trimmed : Bool,
      hull : Transforms::Polygon::Hull? = nil,
      anchor_metrics : AnchorMetrics? = nil

    private record PlacedSprite,
      sprite : PreparedSprite,
      x : Int32,
      y : Int32,
      rotated : Bool

    private record PageLayout,
      placements : Array(PlacedSprite),
      width : Int32,
      height : Int32

    # Packs multiple sprites into tight multi-page MaxRects texture atlases with optional
    # alpha-trimming, alpha-bleeding, edge extrusion, JSON manifest, and Godot 4 `.tres` outputs.
    module Packer
      IMAGE_EXTS            = Set{".png", ".webp", ".jpg", ".jpeg", ".tga", ".ase", ".aseprite"}
      NORMAL_SUFFIX_REGEX   = /\A_?(?:n|norm|normal)\z/i
      SPECULAR_SUFFIX_REGEX = /\A_?(?:s|spec|specular)\z/i

      def self.read_manifest(path : String) : PackManifest?
        return unless File.file?(path)
        PackManifest.from_json(File.read(path))
      rescue JSON::ParseException
        nil
      end

      def self.pack_directory(source_dir : String, options : PackOptions, recursive : Bool = true) : PackResult
        raise ValidationError.new("Source directory does not exist: #{source_dir}") unless Dir.exists?(source_dir)

        files = [] of String
        Util.collect_files(source_dir, IMAGE_EXTS, recursive, files)
        files.sort!
        raise PackError.new("No sprite images found in '#{source_dir}'") if files.empty?

        pack_files(files, source_dir, options)
      end

      def self.pack_files(
        files : Array(String),
        root_dir : String,
        options : PackOptions,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
      ) : PackResult
        raise PackError.new("No sprite images found in '#{root_dir}'") if files.empty?

        extra_sig = "files|#{only_layers.try(&.join(','))}|#{exclude_layers.try(&.join(','))}|#{include_hidden}"
        with_pack_cache(options, files, extra_sig) do
          pack_files_uncached(
            files,
            root_dir,
            options,
            only_layers: only_layers,
            exclude_layers: exclude_layers,
            include_hidden: include_hidden
          )
        end
      end

      private def self.pack_files_uncached(
        files : Array(String),
        root_dir : String,
        options : PackOptions,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
      ) : PackResult
        validate_pack_options!(options)

        is_single_file = File.file?(root_dir)
        expanded_root = File.expand_path(root_dir)
        file_stems = files.map do |path|
          stem = if is_single_file
                   File.basename(path, File.extname(path))
                 else
                   rel = Path[File.expand_path(path)].relative_to(expanded_root).to_s.tr("\\", "/")
                   rel.sub(/\.[^.\/]+\z/, "")
                 end
          {path, stem}
        end
        all_stems = file_stems.map(&.[1]).to_set

        base_files = [] of {String, String}
        comp_paths_by_base = Hash(String, Array({String, String})).new { |hash, key| hash[key] = [] of {String, String} }
        present_comp_suffixes = Set(String).new
        auto_norm_suf = resolve_auto_normal_suffix(options)
        raw_suffixes = (options.companion_suffixes || [] of String).dup
        raw_suffixes << auto_norm_suf if auto_norm_suf
        suffixes = raw_suffixes.reject(&.empty?).uniq!.sort_by! { |suf| -suf.size }

        if suffixes.empty?
          base_files = file_stems
        else
          file_stems.each do |(path, stem)|
            matched_base : String? = nil
            matched_suf : String? = nil
            unless Codec::Aseprite.aseprite_file?(path)
              suffixes.each do |suf|
                next unless stem.ends_with?(suf) && stem.size > suf.size
                cand_base = stem[0...(stem.size - suf.size)]
                if all_stems.includes?(cand_base)
                  matched_base = cand_base
                  matched_suf = suf
                  break
                end
              end
            end

            if (m_base = matched_base) && (m_suf = matched_suf)
              comp_paths_by_base[m_base] << {m_suf, path}
              present_comp_suffixes << m_suf
            else
              base_files << {path, stem}
            end
          end
        end

        raise PackError.new("No sprite images found in '#{root_dir}'") if base_files.empty?

        present_comp_suffixes << auto_norm_suf if auto_norm_suf
        ordered_suffixes = compute_ordered_suffixes(present_comp_suffixes, options.companion_suffixes)
        namespace_ase_tags = base_files.size > 1
        lut_data = options.lut_path.try { |lut_path| Codec::CubeLut.load_file(lut_path) }

        # Validate duplicate names up front for non-Aseprite inputs; Aseprite multi-frame names
        # are checked cleanly when assembling prepared sprites below.
        per_file_results = Parallel.map(base_files, jobs: options.jobs) do |(path, stem)|
          prepared_list = [] of PreparedSprite
          file_anims = {} of String => Array(String)
          file_anim_cfgs = {} of String => Godot::AtlasEmitter::AnimationConfig
          file_pivots = {} of String => {Int32, Int32}
          file_user_data = {} of String => String
          non_ase_entries = [] of SpriteEntry
          is_ase = false

          if Codec::Aseprite.aseprite_file?(path)
            is_ase = true
            doc = Codec::Aseprite.read(
              path,
              only_layers: only_layers,
              exclude_layers: exclude_layers,
              include_hidden: include_hidden
            )
            frame_names = if doc.frames.size == 1
                            [stem]
                          else
                            pad_w = Math.max(2, doc.frames.size.to_s.size)
                            doc.frames.map_with_index { |_frame, idx| "#{stem}_#{idx.to_s.rjust(pad_w, '0')}" }
                          end

            if doc.frames.size > 1 || !doc.tags.empty?
              raw_anims, raw_cfgs = doc.build_animations(frame_names, default_fps: options.fps)
              raw_anims.each do |tag_name, refs|
                final_tag = namespace_ase_tags ? "#{stem}/#{tag_name}" : tag_name
                file_anims[final_tag] = refs
                if cfg = raw_cfgs[tag_name]?
                  file_anim_cfgs[final_tag] = cfg
                end
              end
            end

            collect_aseprite_frame_metadata(doc, frame_names, file_pivots, file_user_data)

            doc.frames.each_with_index do |frame, idx|
              f_name = frame_names[idx]
              raw_img = Rgba8Image.from_luster(frame.image)
              if file_anims.empty?
                non_ase_entries << SpriteEntry.new(name: f_name, page: 0, region: Rect.new(0, 0, raw_img.width, raw_img.height), orig_w: raw_img.width, orig_h: raw_img.height)
              end
              prepared_list << prepare_rgba8(f_name, raw_img, nil, options, lut_data: lut_data)
            end
          else
            raw_img = Rgba8Image.decode_file(path)
            raw_comps : Hash(String, Rgba8Image)? = nil
            if comp_specs = comp_paths_by_base[stem]?
              unless comp_specs.empty?
                cmap = {} of String => Rgba8Image
                comp_specs.each do |(suf, comp_path)|
                  cmap[suf] = Rgba8Image.decode_file(comp_path)
                end
                raw_comps = cmap
              end
            end
            non_ase_entries << SpriteEntry.new(name: stem, page: 0, region: Rect.new(0, 0, raw_img.width, raw_img.height), orig_w: raw_img.width, orig_h: raw_img.height)
            prepared_list << prepare_rgba8(stem, raw_img, raw_comps, options, lut_data: lut_data)
          end

          {prepared_list, file_anims, file_anim_cfgs, file_pivots, file_user_data, non_ase_entries, is_ase}
        end

        prepared = Array(PreparedSprite).new(per_file_results.sum(&.[0].size))
        ase_anims = {} of String => Array(String)
        auto_anim_cfgs = {} of String => Godot::AtlasEmitter::AnimationConfig
        auto_pivots = {} of String => {Int32, Int32}
        auto_user_data = {} of String => String
        non_ase_entries = [] of SpriteEntry

        per_file_results.each do |(file_preps, file_anims, file_anim_cfgs, file_pivots, file_user_data, file_non_ase, _is_ase)|
          prepared.concat(file_preps)
          file_anims.each { |key, val| ase_anims[key] = val }
          file_anim_cfgs.each { |key, val| auto_anim_cfgs[key] = val }
          file_pivots.each { |key, val| auto_pivots[key] = val }
          file_user_data.each { |key, val| auto_user_data[key] = val }
          non_ase_entries.concat(file_non_ase)
        end
        per_file_results.clear

        seen_names = Set(String).new
        prepared.each do |prep|
          unless seen_names.add?(prep.name)
            raise ValidationError.new("Duplicate sprite name '#{prep.name}' in atlas '#{options.name}'")
          end
        end

        effective_opts = options
        effective_opts.animation_configs = merge_hash(auto_anim_cfgs, options.animation_configs)
        effective_opts.pivots = merge_hash(auto_pivots, options.pivots)
        effective_opts.user_data = merge_hash(auto_user_data, options.user_data)

        explicit_anims : Hash(String, Array(String))? = nil
        unless ase_anims.empty?
          merged_anims = ase_anims.dup
          unless non_ase_entries.empty?
            detected = Godot::AtlasEmitter.detect_animations(non_ase_entries)
            detected.each do |anim_name, entries|
              next if merged_anims.has_key?(anim_name)
              merged_anims[anim_name] = entries.map(&.name)
            end
          end
          explicit_anims = merged_anims
        end

        pack_prepared(prepared, effective_opts, ordered_suffixes, explicit_animations: explicit_anims)
      rescue ex : Luster::Error
        raise Strata::Error.new(ex.message || "Failed reading atlas input image")
      end

      def self.pack_sheet(
        sheet_path : String,
        slice_options : Transforms::Slice::SliceOptions,
        pack_options : PackOptions,
      ) : PackResult
        raise ValidationError.new("Input spritesheet not found: #{sheet_path}") unless File.file?(sheet_path)
        effective_slice = slice_options
        if effective_slice.prefix.nil?
          effective_slice.prefix = File.basename(sheet_path, File.extname(sheet_path))
        end

        extra_sig = [
          "sheet",
          effective_slice.tile_width,
          effective_slice.tile_height,
          effective_slice.columns,
          effective_slice.rows,
          effective_slice.margin,
          effective_slice.spacing,
          effective_slice.prefix,
          effective_slice.skip_empty?,
          effective_slice.alpha_threshold,
        ].join("|")

        with_pack_cache(pack_options, [sheet_path], extra_sig) do
          img = Luster.read(sheet_path, color_space: Luster::ColorSpace::SRGB)
          frames = Transforms::Slice.slice_image(img, effective_slice)
          raise PackError.new("No non-empty frames sliced from '#{sheet_path}'") if frames.empty?

          pack(frames, pack_options)
        end
      rescue ex : Luster::Error
        raise Error.new(ex.message || "Failed to pack spritesheet '#{sheet_path}'")
      end

      def self.pack_grouped_directories(source_dir : String, options : PackOptions) : Array(PackResult)
        raise ValidationError.new("Source directory does not exist: #{source_dir}") unless Dir.exists?(source_dir)

        root_images = [] of String
        subdirs = [] of String

        Dir.children(source_dir).sort!.each do |entry|
          next if entry.starts_with?('.')
          full = File.join(source_dir, entry)
          next if File.symlink?(full)
          if File.directory?(full)
            subdirs << entry
          elsif File.file?(full) && IMAGE_EXTS.includes?(File.extname(entry).downcase)
            root_images << full
          end
        end

        results = [] of PackResult
        unless root_images.empty?
          results << pack_directory(source_dir, options, recursive: false)
        end

        subdirs.each do |sub|
          sub_dir = File.join(source_dir, sub)
          sub_files = [] of String
          Util.collect_files(sub_dir, IMAGE_EXTS, true, sub_files)
          next if sub_files.empty?

          sub_opts = options
          sub_opts.name = sub
          sub_opts.output_dir = File.join(options.output_dir, sub)
          results << pack_directory(sub_dir, sub_opts, recursive: true)
        end

        raise PackError.new("No sprite images found in '#{source_dir}'") if results.empty?
        results
      end

      def self.pack_aseprite(
        aseprite_path : String,
        options : PackOptions,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
        extract_slices : Bool = false,
        prefix : String? = nil,
      ) : PackResult
        raise ValidationError.new("Input Aseprite file not found: #{aseprite_path}") unless File.file?(aseprite_path)

        extra_sig = "ase|#{only_layers.try(&.join(','))}|#{exclude_layers.try(&.join(','))}|#{include_hidden}|#{extract_slices}|#{prefix}"
        with_pack_cache(options, [aseprite_path], extra_sig) do
          pack_aseprite_uncached(
            aseprite_path,
            options,
            only_layers: only_layers,
            exclude_layers: exclude_layers,
            include_hidden: include_hidden,
            extract_slices: extract_slices,
            prefix: prefix
          )
        end
      end

      private def self.pack_aseprite_uncached(
        aseprite_path : String,
        options : PackOptions,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
        extract_slices : Bool = false,
        prefix : String? = nil,
      ) : PackResult
        doc = Codec::Aseprite.read(
          aseprite_path,
          only_layers: only_layers,
          exclude_layers: exclude_layers,
          include_hidden: include_hidden
        )
        effective_opts = options

        if extract_slices
          inputs, auto_nine_slices = doc.extract_slice_images
          auto_pivots = {} of String => {Int32, Int32}
          auto_user_data = {} of String => String
          doc.slices.each do |slice|
            if slice.has_pivot? && (key = slice.primary_key) && (px = key.pivot_x) && (py = key.pivot_y)
              auto_pivots[slice.name] = {px, py}
            end
            if ud = slice.user_data
              auto_user_data[slice.name] = ud
            end
          end
          effective_opts.nine_slice_configs = merge_hash(auto_nine_slices, options.nine_slice_configs)
          effective_opts.pivots = merge_hash(auto_pivots, options.pivots)
          effective_opts.user_data = merge_hash(auto_user_data, options.user_data)
          return pack(inputs, effective_opts)
        end

        base = prefix || File.basename(aseprite_path, File.extname(aseprite_path))
        frame_names = if doc.frames.size == 1 && doc.tags.empty?
                        [base]
                      else
                        pad_w = Math.max(2, doc.frames.size.to_s.size)
                        doc.frames.map_with_index do |_frame, idx|
                          "#{base}_#{idx.to_s.rjust(pad_w, '0')}"
                        end
                      end

        inputs = doc.frames.map_with_index { |frame, idx| {frame_names[idx], frame.image} }
        exp_anims, auto_anim_configs = doc.build_animations(frame_names, default_fps: options.fps)

        effective_opts.animation_configs = merge_hash(auto_anim_configs, options.animation_configs)

        auto_ns = {} of String => Godot::AtlasEmitter::NineSliceConfig
        if doc.frames.size == 1 && !doc.slices.empty?
          full_bounds = Rect.new(0, 0, doc.width, doc.height)
          doc.slices.each do |slice|
            next unless slice.nine_patch?
            key = slice.primary_key
            next unless key && key.frame == 0 && key.bounds == full_bounds
            if ns_cfg = key.nine_slice_config
              auto_ns[frame_names[0]] = ns_cfg
              break
            end
          end
        end
        effective_opts.nine_slice_configs = merge_hash(auto_ns, options.nine_slice_configs)

        auto_pivots = {} of String => {Int32, Int32}
        auto_user_data = {} of String => String
        collect_aseprite_frame_metadata(doc, frame_names, auto_pivots, auto_user_data)
        effective_opts.pivots = merge_hash(auto_pivots, options.pivots)
        effective_opts.user_data = merge_hash(auto_user_data, options.user_data)

        pack(inputs, effective_opts, explicit_animations: exp_anims)
      end

      def self.pack(
        inputs : Array({String, Luster::Image}),
        options : PackOptions,
        explicit_animations : Hash(String, Array(String))? = nil,
        companions : Hash(String, Hash(String, Luster::Image))? = nil,
      ) : PackResult
        validate_pack_options!(options)
        raise PackError.new("Cannot pack empty sprite list") if inputs.empty?

        seen_names = Set(String).new
        inputs.each do |(name, _)|
          unless seen_names.add?(name)
            raise ValidationError.new("Duplicate sprite name '#{name}' in atlas '#{options.name}'")
          end
        end

        ordered_suffixes = [] of String
        present_suffixes = Set(String).new
        if initial_comp_map = companions
          initial_comp_map.each_value { |cmap| cmap.each_key { |suf| present_suffixes << suf } }
        end
        if auto_norm_suf = resolve_auto_normal_suffix(options)
          present_suffixes << auto_norm_suf
        end
        ordered_suffixes = compute_ordered_suffixes(present_suffixes, options.companion_suffixes) unless present_suffixes.empty?
        lut_data = options.lut_path.try { |lut_path| Codec::CubeLut.load_file(lut_path) }

        prepared = Parallel.map(inputs, jobs: options.jobs) do |(name, img)|
          raw_comps : Hash(String, Rgba8Image)? = nil
          if sprite_comps = companions.try(&.[name]?)
            unless sprite_comps.empty?
              cmap = {} of String => Rgba8Image
              sprite_comps.each do |suf, comp_img|
                cmap[suf] = Rgba8Image.from_luster(comp_img)
              end
              raw_comps = cmap
            end
          end
          prepare_rgba8(name, Rgba8Image.from_luster(img), raw_comps, options, lut_data: lut_data)
        end

        pack_prepared(prepared, options, ordered_suffixes, explicit_animations: explicit_animations)
      end

      private def self.validate_pack_options!(options : PackOptions) : Nil
        Strata.validate_output_format!(options.format)
        raise ValidationError.new("max_width and max_height must be > 0") if options.max_width <= 0 || options.max_height <= 0
        raise ValidationError.new("padding and extrude must be >= 0") if options.padding < 0 || options.extrude < 0
        raise ValidationError.new("anchor_min_row_pixels must be >= 1") if options.anchor_min_row_pixels < 1
        has_nine_slice = options.nine_slice_configs.try(&.empty?) == false
        if options.allow_rotation? && (options.emit_godot_atlas? || options.emit_godot_sprite_frames? || has_nine_slice || options.emit_godot_polygon_mesh? || options.emit_godot_canvas_texture?)
          raise ValidationError.new("allow_rotation is not supported when emitting Godot 4 AtlasTexture, SpriteFrames, StyleBoxTexture, CanvasTexture, or Polygon2D resources")
        end
        options.bevel_normal_options.validate! if options.auto_normal?
        if lp = options.lut_path
          Codec::CubeLut.validate_strength!(options.lut_strength)
          raise ValidationError.new("LUT .cube file not found: '#{lp}'") unless File.file?(lp)
        end
        if options.palette_path && options.quantize_colors
          raise ValidationError.new("Cannot combine --palette with --quantize")
        end
        Transforms::Quantize.validate_dither_strength!(options.dither_strength)
        if pal_path = options.palette_path
          raise ValidationError.new("Palette file not found: '#{pal_path}'") unless File.file?(pal_path)
        end
      end

      private def self.resolve_auto_normal_suffix(options : PackOptions) : String?
        return unless options.auto_normal?
        if req = options.companion_suffixes
          existing = req.find { |suf| NORMAL_SUFFIX_REGEX.matches?(suf) }
          return existing if existing
        end
        "_n"
      end

      private def self.compute_ordered_suffixes(
        present_suffixes : Set(String),
        requested_suffixes : Array(String)?,
      ) : Array(String)
        return [] of String if present_suffixes.empty?
        ordered = [] of String
        seen = Set(String).new
        if req = requested_suffixes
          req.each do |suf|
            ordered << suf if present_suffixes.includes?(suf) && seen.add?(suf)
          end
        end
        present_suffixes.to_a.sort!.each do |suf|
          ordered << suf if seen.add?(suf)
        end
        ordered
      end

      private def self.prepare_rgba8(
        name : String,
        img : Rgba8Image,
        raw_companions : Hash(String, Rgba8Image)?,
        options : PackOptions,
        lut_data : Codec::CubeLut::Data? = nil,
      ) : PreparedSprite
        if sprite_comps = raw_companions
          sprite_comps.each do |suf, comp_img|
            if comp_img.width != img.width || comp_img.height != img.height
              raise ValidationError.new("Companion '#{name}#{suf}' (#{comp_img.width}x#{comp_img.height}) does not match sprite '#{name}' (#{img.width}x#{img.height})")
            end
          end
        end

        effective_comps = raw_companions
        if auto_norm_suf = resolve_auto_normal_suffix(options)
          has_norm = effective_comps.try(&.has_key?(auto_norm_suf)) == true
          unless has_norm
            generated = Transforms::BevelNormal.generate_rgba8(img, options.bevel_normal_options)
            cmap = effective_comps ? effective_comps.dup : ({} of String => Rgba8Image)
            cmap[auto_norm_suf] = generated
            effective_comps = cmap
          end
        end

        anchor_metrics = if options.emit_anchor_metrics?
                           img.compute_anchor_metrics(
                             alpha_threshold: options.anchor_alpha_threshold,
                             min_row_pixels: options.anchor_min_row_pixels
                           )
                         end

        trimmed_img, bounds = if options.trim?
                                img.trim(alpha_threshold: options.alpha_threshold)
                              else
                                {img, TrimBounds.new(img.width, img.height, Rect.new(0, 0, img.width, img.height))}
                              end

        cropped_companions : Hash(String, Rgba8Image)? = nil
        if sprite_comps = effective_comps
          unless sprite_comps.empty?
            cmap = {} of String => Rgba8Image
            sprite_comps.each do |suf, comp_src|
              cmap[suf] = comp_src.crop(bounds.crop)
            end
            cropped_companions = cmap
          end
        end

        final_img = trimmed_img
        if ld = lut_data
          final_img = Codec::CubeLut.apply_rgba8(final_img, ld, strength: options.lut_strength, space: options.lut_space)
        end
        final_img = options.bleed? ? final_img.bleed(radius: options.bleed_radius, alpha_threshold: options.alpha_threshold) : final_img
        hull = if options.emit_godot_polygon_mesh?
                 Transforms::Polygon.compute_hull_rgba8(
                   final_img.pixels,
                   final_img.width,
                   final_img.height,
                   alpha_threshold: options.alpha_threshold,
                   max_vertices: options.polygon_max_vertices
                 )
               end

        hash = if c_map = cropped_companions
                 hash_rgba8_with_companions(final_img, c_map)
               else
                 hash_rgba8(final_img)
               end

        PreparedSprite.new(
          name: name,
          image: final_img,
          bounds: bounds,
          trimmed: options.trim? && bounds.trimmed?,
          content_hash: hash,
          hull: hull,
          anchor_metrics: anchor_metrics,
          companions: cropped_companions
        )
      end

      private def self.pack_prepared(
        prepared : Array(PreparedSprite),
        options : PackOptions,
        ordered_suffixes : Array(String),
        explicit_animations : Hash(String, Array(String))? = nil,
      ) : PackResult
        raise PackError.new("Cannot pack empty sprite list") if prepared.empty?
        has_nine_slice = options.nine_slice_configs.try(&.empty?) == false

        # Deduplicate deterministically in ascending name order; aliases retain metadata only (no pixel buffers).
        canonical_sprites = [] of PreparedSprite
        aliases = Hash(String, Array(AliasSprite)).new { |hash, key| hash[key] = [] of AliasSprite }
        dedup_count = 0

        if options.deduplicate?
          by_hash = {} of String => PreparedSprite
          prepared.sort_by(&.name).each do |prep|
            if canonical = by_hash[prep.content_hash]?
              aliases[canonical.name] << AliasSprite.new(
                name: prep.name,
                bounds: prep.bounds,
                trimmed: prep.trimmed,
                hull: prep.hull,
                anchor_metrics: prep.anchor_metrics
              )
              dedup_count += 1
            else
              by_hash[prep.content_hash] = prep
              canonical_sprites << prep
            end
          end
          by_hash.clear
        else
          canonical_sprites.concat(prepared)
        end
        prepared.clear

        # Deterministic descending sort by max dimension, then area, then name.
        canonical_sprites.sort! do |a, b|
          cmp = Math.max(b.image.width, b.image.height) <=> Math.max(a.image.width, a.image.height)
          cmp = b.image.width.to_i64 * b.image.height <=> a.image.width.to_i64 * a.image.height if cmp == 0
          cmp == 0 ? (a.name <=> b.name) : cmp
        end

        extrude = options.extrude
        padding = options.padding
        bin_max_w = options.pot? ? Transforms::Resize.prev_or_equal_pot(options.max_width) : options.max_width
        bin_max_h = options.pot? ? Transforms::Resize.prev_or_equal_pot(options.max_height) : options.max_height

        canonical_sprites.each do |prep|
          slot_w = prep.image.width + 2 * extrude
          slot_h = prep.image.height + 2 * extrude
          fits_normal = slot_w <= bin_max_w && slot_h <= bin_max_h
          fits_rot = options.allow_rotation? && slot_h <= bin_max_w && slot_w <= bin_max_h
          unless fits_normal || fits_rot
            cap_note = options.pot? && (bin_max_w != options.max_width || bin_max_h != options.max_height) ? " (POT cap from #{options.max_width}x#{options.max_height})" : ""
            raise PackError.new("Sprite '#{prep.name}' (#{slot_w}x#{slot_h} with extrude=#{extrude}) exceeds max page size #{bin_max_w}x#{bin_max_h}#{cap_note}")
          end
        end

        candidates = build_layout_candidates(canonical_sprites, options)
        two_phase = candidates.size > 1 && !options.pot? && options.compact?
        screen_deep = !two_phase
        evaluated = if candidates.size > 1 && options.jobs > 1
                      Parallel.map(candidates, jobs: options.jobs) do |(cand_idx, sprites_order, heur)|
                        cand_pages = layout_with_heuristic(sprites_order, bin_max_w, bin_max_h, padding, extrude, heur, options, deep_refine: screen_deep)
                        {cand_idx, cand_pages}
                      end
                    else
                      candidates.map do |(cand_idx, sprites_order, heur)|
                        cand_pages = layout_with_heuristic(sprites_order, bin_max_w, bin_max_h, padding, extrude, heur, options, deep_refine: screen_deep)
                        {cand_idx, cand_pages}
                      end
                    end

        best_pages : Array(PageLayout)? = nil
        best_score : {Int32, Int64, Int32, Int32, Int32}? = nil
        evaluated.each do |(cand_idx, candidate_pages)|
          total_area = candidate_pages.sum { |page| page.width.to_i64 * page.height.to_i64 }
          max_dim = candidate_pages.max_of { |page| Math.max(page.width, page.height) }
          first_w = candidate_pages.first.width
          score = {candidate_pages.size, total_area, max_dim, first_w, cand_idx}
          if best_score.nil? || score < best_score
            best_score = score
            best_pages = candidate_pages
          end
        end

        pages = best_pages || raise PackError.new("Failed to lay out atlas '#{options.name}'")
        pages = refine_winning_pages(pages, bin_max_w, bin_max_h, padding, extrude, options) if two_phase

        out_dir_abs = File.expand_path(options.output_dir)
        manifest_abs = File.expand_path(File.join(out_dir_abs, "#{options.name}.json"))
        prev_tracked = options.clean_stale? ? load_previous_tracked_files(manifest_abs, out_dir_abs) : [] of String

        Strata.mkdir_p(out_dir_abs)
        ext = options.format.extension
        page_infos = Array(PageInfo).new(pages.size)
        page_paths = Array(String).new(pages.size)
        page_res_paths = {} of Int32 => String
        effective_page_res_paths = {} of Int32 => String
        page_companions = Array(Array({String, String, String})).new(pages.size)
        sprite_entries = [] of SpriteEntry
        hulls_by_name = {} of String => Transforms::Polygon::Hull
        warnings = [] of String
        emitted_abs = [] of String
        companion_paths = [] of String

        total_used_pixels = 0_i64
        total_page_area = 0_i64

        pages.each_with_index do |page, page_idx|
          page_name = "#{options.name}_#{page_idx}#{ext}"
          page_path = File.expand_path(File.join(out_dir_abs, page_name))
          page_paths << page_path

          comp_entries = [] of {String, String, String}
          comp_manifest_map = {} of String => String
          unless ordered_suffixes.empty?
            ordered_suffixes.each do |suf|
              has_any = page.placements.any? { |placed| placed.sprite.companions.try(&.has_key?(suf)) == true }
              next unless has_any
              comp_name = "#{options.name}_#{page_idx}#{suf}#{ext}"
              comp_path = File.expand_path(File.join(out_dir_abs, comp_name))
              comp_entries << {suf, comp_name, comp_path}
              comp_manifest_map[suf] = comp_name
              companion_paths << comp_path
              emitted_abs << comp_path
            end
          end
          page_companions << comp_entries

          page_used = page.placements.sum { |placed| placed.sprite.image.width.to_i64 * placed.sprite.image.height.to_i64 }
          page_area = page.width.to_i64 * page.height.to_i64
          page_fill = page_area > 0 ? (page_used.to_f64 / page_area.to_f64).round(4) : 0.0
          total_used_pixels += page_used
          total_page_area += page_area

          mask_name = options.emit_caster_mask? ? "#{options.name}_#{page_idx}_mask.png" : nil

          page_infos << PageInfo.new(
            index: page_idx,
            path: page_name,
            width: page.width,
            height: page.height,
            sprite_count: page.placements.size,
            used_pixels: page_used,
            fill_ratio: page_fill,
            companions: comp_manifest_map,
            mask_image: mask_name
          )
          if res_root = options.res_root
            diffuse_res = Luster::Godot::MaterialEmitter.res_path(page_path, res_root)
            page_res_paths[page_idx] = diffuse_res
            effective_page_res_paths[page_idx] = diffuse_res
          end

          page.placements.each do |placed|
            reg_w = placed.rotated ? placed.sprite.image.height : placed.sprite.image.width
            reg_h = placed.rotated ? placed.sprite.image.width : placed.sprite.image.height
            region = Rect.new(placed.x, placed.y, reg_w, reg_h)
            sprite_entries << build_sprite_entry(placed.sprite, page_idx, region, placed.rotated, nil, options, hulls_by_name)

            aliases[placed.sprite.name].each do |alias_prep|
              sprite_entries << build_sprite_entry(alias_prep, page_idx, region, placed.rotated, placed.sprite.name, options, hulls_by_name)
            end
          end
        end

        sprite_entries.sort_by!(&.name)

        # Validate & stage Godot .tres/.tscn outputs before writing files or cleaning stale files.
        tres_writes = [] of {String, String}
        if options.emit_godot_atlas? || options.emit_godot_sprite_frames? || has_nine_slice || options.emit_godot_canvas_texture? || options.emit_godot_polygon_mesh?
          res_root = options.res_root
          if res_root.nil?
            warnings << "Skipping Godot 4 .tres emission for atlas '#{options.name}' (res_root not specified)"
          else
            frames_path = options.emit_godot_sprite_frames? ? File.expand_path(File.join(out_dir_abs, "#{options.name}_frames.tres")) : nil
            seen_tres = {} of String => String

            if options.emit_godot_canvas_texture?
              pages.size.times do |page_idx|
                diffuse_res = page_res_paths[page_idx]
                normal_res : String? = nil
                specular_res : String? = nil
                page_companions[page_idx].each do |(suf, _comp_name, comp_path)|
                  if normal_res.nil? && NORMAL_SUFFIX_REGEX.matches?(suf)
                    normal_res = Luster::Godot::MaterialEmitter.res_path(comp_path, res_root)
                  elsif specular_res.nil? && SPECULAR_SUFFIX_REGEX.matches?(suf)
                    specular_res = Luster::Godot::MaterialEmitter.res_path(comp_path, res_root)
                  end
                end
                canvas_tres = Godot::AtlasEmitter.emit_canvas_texture(
                  diffuse_res,
                  normal_res_path: normal_res,
                  specular_res_path: specular_res
                )
                canvas_path = File.expand_path(File.join(out_dir_abs, "#{options.name}_#{page_idx}_canvas.tres"))
                if existing = seen_tres[canvas_path]?
                  raise PackError.new("Godot CanvasTexture path collision: '#{existing}' and page #{page_idx} both map to '#{canvas_path}'")
                end
                if frames_path && canvas_path == frames_path
                  raise PackError.new("Godot CanvasTexture for page #{page_idx} collides with SpriteFrames output '#{frames_path}'")
                end
                seen_tres[canvas_path] = "page_#{page_idx}_canvas"
                tres_writes << {canvas_path, canvas_tres}
                effective_page_res_paths[page_idx] = Luster::Godot::MaterialEmitter.res_path(canvas_path, res_root)
              end
            end

            if options.emit_godot_atlas?
              sprite_entries.each do |entry|
                atlas_res = effective_page_res_paths[entry.page]
                tres = Godot::AtlasEmitter.emit_atlas_texture(atlas_res, entry, filter_clip: options.godot_filter_clip?)
                tres_path = resolve_atlas_resource_path(out_dir_abs, entry.name, options.preserve_subdirs?)
                if existing = seen_tres[tres_path]?
                  raise PackError.new("Godot AtlasTexture path collision: sprites '#{existing}' and '#{entry.name}' both map to '#{tres_path}' (enable preserve_subdirs or rename sprites)")
                end
                if frames_path && tres_path == frames_path
                  raise PackError.new("Godot AtlasTexture for sprite '#{entry.name}' collides with SpriteFrames output '#{frames_path}'")
                end
                seen_tres[tres_path] = entry.name
                tres_writes << {tres_path, tres}
              end
            end

            if ns_configs = options.nine_slice_configs
              unless ns_configs.empty?
                sprite_entries.each do |entry|
                  next unless ns = ns_configs[entry.name]?
                  atlas_res = effective_page_res_paths[entry.page]
                  sb_tres = Godot::AtlasEmitter.emit_style_box_texture(
                    atlas_res,
                    margin_left: ns.left,
                    margin_top: ns.top,
                    margin_right: ns.right,
                    margin_bottom: ns.bottom,
                    region: entry.region
                  )
                  sb_path = resolve_atlas_resource_path(out_dir_abs, "#{entry.name}_stylebox", options.preserve_subdirs?)
                  if existing = seen_tres[sb_path]?
                    raise PackError.new("Godot StyleBoxTexture path collision: '#{existing}' and '#{entry.name}' both map to '#{sb_path}'")
                  end
                  if frames_path && sb_path == frames_path
                    raise PackError.new("Godot StyleBoxTexture for sprite '#{entry.name}' collides with SpriteFrames output '#{frames_path}'")
                  end
                  seen_tres[sb_path] = entry.name
                  tres_writes << {sb_path, sb_tres}
                end
              end
            end

            if frames_path
              anims = if explicit = explicit_animations
                        by_name = sprite_entries.index_by(&.name)
                        resolved = {} of String => Array(SpriteEntry)
                        explicit.each do |anim_name, ref_names|
                          resolved[anim_name] = ref_names.map do |sprite_name|
                            by_name[sprite_name]? || raise PackError.new("Animation '#{anim_name}' references missing sprite '#{sprite_name}'")
                          end
                        end
                        resolved
                      else
                        Godot::AtlasEmitter.detect_animations(sprite_entries)
                      end
              frames_tres = Godot::AtlasEmitter.emit_sprite_frames(
                effective_page_res_paths,
                anims,
                fps: options.fps,
                filter_clip: options.godot_filter_clip?,
                animation_configs: options.animation_configs
              )
              tres_writes << {frames_path, frames_tres}
            end

            if options.emit_godot_polygon_mesh?
              sprite_entries.each do |entry|
                next unless hull = hulls_by_name[entry.name]?
                next if hull.vertices.empty?
                atlas_res = effective_page_res_paths[entry.page]
                poly_tscn = Godot::AtlasEmitter.emit_polygon_2d_scene(atlas_res, entry, hull)
                poly_path = resolve_atlas_resource_path(out_dir_abs, "#{entry.name}_polygon", options.preserve_subdirs?, ext: ".tscn")
                if existing = seen_tres[poly_path]?
                  raise PackError.new("Godot Polygon2D path collision: '#{existing}' and '#{entry.name}' both map to '#{poly_path}'")
                end
                seen_tres[poly_path] = entry.name
                tres_writes << {poly_path, poly_tscn}
              end
            end
          end
        end

        indexed_pages = pages.map_with_index { |page, page_idx| {page_idx, page} }
        fixed_palette = options.palette_path.try { |pal_path| Codec::Palette.load_file(pal_path) }
        page_jobs = Math.max(1, Math.min(options.jobs, Math.min(pages.size, 4)))
        encoded_pages = Parallel.map(indexed_pages, jobs: page_jobs) do |(page_idx, page)|
          canvas = CrImage.nrgba(page.width, page.height)
          page.placements.each do |placed|
            Transforms::Blit.blit_with_extrude_rgba8(
              canvas.pix,
              page.width,
              page.height,
              placed.sprite.image.pixels,
              placed.sprite.image.width,
              placed.sprite.image.height,
              placed.x,
              placed.y,
              extrude: extrude,
              rotated: placed.rotated
            )
          end
          page_path = page_paths[page_idx]
          Util.write_nrgba_atomic(
            page_path,
            canvas,
            options.format,
            options.quality,
            quantize_colors: options.quantize_colors,
            dither: options.dither?,
            lossless: options.lossless?,
            png_level: options.png_level,
            png_auto_palette: options.png_auto_palette?,
            ktx2_mode: options.ktx2_mode,
            generate_mipmaps: options.generate_mipmaps?,
            dither_mode: options.effective_dither_mode,
            dither_strength: options.dither_strength,
            fixed_palette: fixed_palette
          )

          page_companions[page_idx].each do |(suf, _comp_name, comp_path)|
            comp_canvas = CrImage.nrgba(page.width, page.height)
            is_norm_comp = NORMAL_SUFFIX_REGEX.matches?(suf)
            if is_norm_comp
              fill_neutral_normal_rgba8(comp_canvas.pix)
            end
            page.placements.each do |placed|
              next unless comp_src = placed.sprite.companions.try(&.[suf]?)
              Transforms::Blit.blit_with_extrude_rgba8(
                comp_canvas.pix,
                page.width,
                page.height,
                comp_src.pixels,
                comp_src.width,
                comp_src.height,
                placed.x,
                placed.y,
                extrude: extrude,
                rotated: placed.rotated,
                is_normal: is_norm_comp
              )
            end
            comp_quant = is_norm_comp ? nil : options.quantize_colors
            comp_pal = is_norm_comp ? nil : fixed_palette
            Util.write_nrgba_atomic(
              comp_path,
              comp_canvas,
              options.format,
              options.quality,
              quantize_colors: comp_quant,
              dither: options.dither?,
              lossless: options.lossless?,
              png_level: options.png_level,
              png_auto_palette: (is_norm_comp ? false : options.png_auto_palette?),
              ktx2_mode: options.ktx2_mode,
              generate_mipmaps: options.generate_mipmaps?,
              is_normal: is_norm_comp,
              dither_mode: options.effective_dither_mode,
              dither_strength: options.dither_strength,
              fixed_palette: comp_pal
            )
          end

          mask_path : String? = nil
          if options.emit_caster_mask?
            mask_img = build_caster_mask_rgba8(canvas.pix, page.width, page.height, options.caster_alpha_threshold)
            mask = File.expand_path(File.join(out_dir_abs, "#{options.name}_#{page_idx}_mask.png"))
            Util.write_gray_png_atomic(mask, mask_img)
            mask_path = mask
          end

          dbg_path : String? = nil
          if options.debug_overlay?
            overlay = CrImage::NRGBA.new(canvas.pix.dup, canvas.stride, canvas.rect)
            page.placements.each do |placed|
              rw = placed.rotated ? placed.sprite.image.height : placed.sprite.image.width
              rh = placed.rotated ? placed.sprite.image.width : placed.sprite.image.height
              if extrude > 0
                Util.draw_rect_outline_rgba8(overlay.pix, page.width, page.height, placed.x - extrude, placed.y - extrude, rw + 2 * extrude, rh + 2 * extrude, 1.0_f32, 0.9_f32, 0.0_f32, 1.0_f32)
              end
              Util.draw_rect_outline_rgba8(overlay.pix, page.width, page.height, placed.x, placed.y, rw, rh, 0.0_f32, 1.0_f32, 0.2_f32, 1.0_f32)
            end
            dbg = File.expand_path(File.join(out_dir_abs, "#{options.name}_#{page_idx}_debug.png"))
            Util.write_nrgba_atomic(dbg, overlay, Luster::Format::PNG, 90)
            dbg_path = dbg
          end

          {page_path, dbg_path, mask_path, File.size(page_path)}
        end

        debug_paths = [] of String
        mask_paths = [] of String
        final_page_infos = Array(PageInfo).new(page_infos.size)
        manifest_vram = 0_i64
        manifest_file_size = 0_i64

        encoded_pages.each_with_index do |(page_path, dbg_path, mask_path, page_file_size), page_idx|
          emitted_abs << page_path
          if dbg = dbg_path
            debug_paths << dbg
            emitted_abs << dbg
          end
          if mask = mask_path
            mask_paths << mask
            emitted_abs << mask
          end

          base_info = page_infos[page_idx]
          page_vram = if options.format.ktx2? && options.ktx2_mode && !options.lossless?
                        Strata.estimate_vram_bytes(
                          base_info.width,
                          base_info.height,
                          has_alpha: true,
                          vram_format: Luster::VramFormat::BC7,
                          mipmaps: options.generate_mipmaps?
                        )
                      else
                        Strata.estimate_vram_bytes(
                          base_info.width,
                          base_info.height,
                          mipmaps: (options.format.gpu_container? && options.generate_mipmaps?)
                        )
                      end
          manifest_vram += page_vram
          manifest_file_size += page_file_size
          final_page_infos << PageInfo.new(
            index: base_info.index,
            path: base_info.path,
            width: base_info.width,
            height: base_info.height,
            sprite_count: base_info.sprite_count,
            used_pixels: base_info.used_pixels,
            fill_ratio: base_info.fill_ratio,
            companions: base_info.companions,
            mask_image: base_info.mask_image,
            vram_bytes: page_vram,
            file_size: page_file_size
          )
        end

        resource_paths = [] of String
        tres_writes.each do |(tres_path, content)|
          Util.write_text_atomic(tres_path, content)
          resource_paths << tres_path
          emitted_abs << tres_path
        end

        manifest_files = emitted_abs.map { |abs| relative_posix_path(abs, out_dir_abs) }
        manifest_files << relative_posix_path(manifest_abs, out_dir_abs) if options.emit_json?
        manifest_files.uniq!.sort!
        manifest_fill = total_page_area > 0 ? (total_used_pixels.to_f64 / total_page_area.to_f64).round(4) : 0.0

        manifest = PackManifest.new(
          name: options.name,
          pages: final_page_infos,
          sprites: sprite_entries,
          deduplicated_count: dedup_count,
          fill_ratio: manifest_fill,
          files: manifest_files,
          vram_bytes: manifest_vram,
          file_size: manifest_file_size
        )

        manifest_path : String? = nil
        if options.emit_json?
          Util.write_text_atomic(manifest_abs, manifest.to_pretty_json)
          manifest_path = manifest_abs
          emitted_abs << manifest_abs
        end

        stale_removed = [] of String
        if options.clean_stale? && !prev_tracked.empty?
          emitted_set = emitted_abs.to_set
          out_prefix = out_dir_abs.ends_with?(File::SEPARATOR) ? out_dir_abs : "#{out_dir_abs}#{File::SEPARATOR}"
          prev_tracked.each do |old_abs|
            next if emitted_set.includes?(old_abs)
            next unless old_abs.starts_with?(out_prefix)
            if File.file?(old_abs)
              File.delete(old_abs)
              stale_removed << old_abs
            end
            import_sidecar = "#{old_abs}.import"
            if File.file?(import_sidecar)
              File.delete(import_sidecar)
              stale_removed << import_sidecar
            end
          end
        end

        PackResult.new(
          manifest: manifest,
          page_paths: page_paths,
          manifest_path: manifest_path,
          resource_paths: resource_paths,
          debug_paths: debug_paths,
          stale_files_removed: stale_removed,
          warnings: warnings,
          companion_paths: companion_paths,
          mask_paths: mask_paths,
          vram_bytes: manifest_vram,
          fill_ratio: manifest_fill,
          cached: false
        )
      end

      private def self.layout_with_heuristic(
        sprites : Array(PreparedSprite),
        bin_max_w : Int32,
        bin_max_h : Int32,
        padding : Int32,
        extrude : Int32,
        heuristic : Heuristic,
        options : PackOptions,
        deep_refine : Bool = true,
      ) : Array(PageLayout)
        pages_placements = [] of Array(PlacedSprite)
        bins = [] of MaxRectsBin

        sprites.each do |prep|
          req_w = prep.image.width + 2 * extrude + padding
          req_h = prep.image.height + 2 * extrude + padding

          placed_rect : Rect? = nil
          placed_rot = false
          placed_page = -1

          bins.each_with_index do |bin, idx|
            if res = bin.insert_with_rotation(req_w, req_h, allow_rotation: options.allow_rotation?)
              placed_rect, placed_rot = res
              placed_page = idx
              break
            end
          end

          unless placed_rect
            new_bin = MaxRectsBin.new(bin_max_w + padding, bin_max_h + padding, heuristic: heuristic)
            res = new_bin.insert_with_rotation(req_w, req_h, allow_rotation: options.allow_rotation?)
            raise PackError.new("Failed to place sprite '#{prep.name}' into fresh atlas page") unless res
            placed_rect, placed_rot = res
            bins << new_bin
            pages_placements << [] of PlacedSprite
            placed_page = bins.size - 1
          end

          pages_placements[placed_page] << PlacedSprite.new(
            sprite: prep,
            x: placed_rect.x + extrude,
            y: placed_rect.y + extrude,
            rotated: placed_rot
          )
        end

        pages_placements.map_with_index do |placements, page_idx|
          compact_page(
            placements,
            bin_max_w,
            bin_max_h,
            padding,
            extrude,
            heuristic,
            options,
            deep_refine: deep_refine,
            is_last_page: page_idx == pages_placements.size - 1
          )
        end
      end

      private def self.full_overflow_page?(
        used_w : Int32,
        used_h : Int32,
        bin_max_w : Int32,
        bin_max_h : Int32,
        is_last_page : Bool,
      ) : Bool
        return false if is_last_page
        used_w.to_i64 * used_h.to_i64 * 100 >= bin_max_w.to_i64 * bin_max_h.to_i64 * 90
      end

      private def self.refine_winning_pages(
        pages : Array(PageLayout),
        bin_max_w : Int32,
        bin_max_h : Int32,
        padding : Int32,
        extrude : Int32,
        options : PackOptions,
      ) : Array(PageLayout)
        tasks = [] of {Int32, Int32, Heuristic}
        pages.each_with_index do |page, page_idx|
          next if full_overflow_page?(page.width, page.height, bin_max_w, bin_max_h, page_idx == pages.size - 1)

          heurs = if page.placements.size <= 350
                    [Heuristic::BSSF, Heuristic::BLSF, Heuristic::BAF, Heuristic::CP]
                  else
                    [Heuristic::BSSF, Heuristic::BLSF, Heuristic::BAF]
                  end
          heurs.each_with_index do |heur, heur_idx|
            tasks << {page_idx, heur_idx, heur}
          end
        end

        refined = if tasks.size > 1 && options.jobs > 1
                    Parallel.map(tasks, jobs: options.jobs) do |(page_idx, heur_idx, heur)|
                      cand_page = compact_page(pages[page_idx].placements, bin_max_w, bin_max_h, padding, extrude, heur, options, deep_refine: true)
                      {page_idx, heur_idx, cand_page}
                    end
                  else
                    tasks.map do |(page_idx, heur_idx, heur)|
                      cand_page = compact_page(pages[page_idx].placements, bin_max_w, bin_max_h, padding, extrude, heur, options, deep_refine: true)
                      {page_idx, heur_idx, cand_page}
                    end
                  end

        best_pages = pages.dup
        best_scores = pages.map do |page|
          {page.width.to_i64 * page.height.to_i64, Math.max(page.width, page.height), page.width, -1}
        end

        refined.each do |(page_idx, heur_idx, cand_page)|
          score = {cand_page.width.to_i64 * cand_page.height.to_i64, Math.max(cand_page.width, cand_page.height), cand_page.width, heur_idx}
          if score < best_scores[page_idx]
            best_scores[page_idx] = score
            best_pages[page_idx] = cand_page
          end
        end

        best_pages
      end

      private def self.compact_page(
        placements : Array(PlacedSprite),
        bin_max_w : Int32,
        bin_max_h : Int32,
        padding : Int32,
        extrude : Int32,
        heuristic : Heuristic,
        options : PackOptions,
        deep_refine : Bool = true,
        is_last_page : Bool = true,
      ) : PageLayout
        used_w, used_h = used_bounds(placements, extrude)
        if options.pot?
          base_w = Math.min(bin_max_w, Transforms::Resize.next_pot(used_w))
          base_h = Math.min(bin_max_h, Transforms::Resize.next_pot(used_h))
          return PageLayout.new(placements, base_w, base_h) unless options.compact?

          base_score = {base_w.to_i64 * base_h.to_i64, Math.max(base_w, base_h), base_w}
          page_sprites = placements.map(&.sprite)
          total_slot_area = page_sprites.sum do |sprite|
            (sprite.image.width + 2 * extrude).to_i64 * (sprite.image.height + 2 * extrude).to_i64
          end

          pot_widths = pot_candidates(bin_max_w)
          pot_heights = pot_candidates(bin_max_h)
          pot_pairs = [] of {Int64, Int32, Int32, Int32}
          pot_widths.each do |pot_w|
            pot_heights.each do |pot_h|
              area = pot_w.to_i64 * pot_h.to_i64
              next if area < total_slot_area
              score = {area, Math.max(pot_w, pot_h), pot_w}
              next if score >= base_score
              pot_pairs << {area, Math.max(pot_w, pot_h), pot_w, pot_h}
            end
          end
          pot_pairs.sort!

          pot_pairs.each do |(_, _, pot_w, pot_h)|
            if repacked = try_pack_single_page(page_sprites, pot_w, pot_h, padding, extrude, heuristic, options.allow_rotation?)
              return PageLayout.new(repacked, pot_w, pot_h)
            end
          end

          PageLayout.new(placements, base_w, base_h)
        else
          return PageLayout.new(placements, used_w, used_h) unless options.compact?
          return PageLayout.new(placements, used_w, used_h) if full_overflow_page?(used_w, used_h, bin_max_w, bin_max_h, is_last_page)

          page_sprites = placements.map(&.sprite)
          best_placements = placements
          best_w = used_w
          best_h = used_h
          best_score = {used_w.to_i64 * used_h.to_i64, Math.max(used_w, used_h), used_w}

          padded_area = page_sprites.sum do |sprite|
            (sprite.image.width + 2 * extrude + padding).to_i64 * (sprite.image.height + 2 * extrude + padding).to_i64
          end
          min_w = page_sprites.max_of do |sprite|
            sw = sprite.image.width + 2 * extrude
            sh = sprite.image.height + 2 * extrude
            options.allow_rotation? ? Math.min(sw, sh) : sw
          end
          min_h = page_sprites.max_of do |sprite|
            sw = sprite.image.width + 2 * extrude
            sh = sprite.image.height + 2 * extrude
            options.allow_rotation? ? Math.min(sw, sh) : sh
          end
          sqrt_w = Math.sqrt(padded_area.to_f64)
          width_candidates = if deep_refine
                               [
                                 (sqrt_w * 0.85).ceil.to_i32,
                                 (sqrt_w * 0.92).ceil.to_i32,
                                 (sqrt_w * 0.96).ceil.to_i32,
                                 sqrt_w.ceil.to_i32,
                                 (sqrt_w * 1.04).ceil.to_i32,
                                 (sqrt_w * 1.08).ceil.to_i32,
                                 (sqrt_w * 1.15).ceil.to_i32,
                                 (sqrt_w * 1.25).ceil.to_i32,
                                 (sqrt_w * 1.40).ceil.to_i32,
                                 (padded_area.to_f64 / bin_max_h.to_f64).ceil.to_i32,
                                 used_w,
                               ]
                             else
                               [
                                 sqrt_w.ceil.to_i32,
                                 (sqrt_w * 1.10).ceil.to_i32,
                                 (sqrt_w * 1.25).ceil.to_i32,
                               ]
                             end.map(&.clamp(min_w, bin_max_w)).uniq!

          width_candidates.each do |cand_w|
            next unless repacked = try_pack_single_page(page_sprites, cand_w, bin_max_h, padding, extrude, heuristic, options.allow_rotation?)
            cw, ch = used_bounds(repacked, extrude)
            score = {cw.to_i64 * ch.to_i64, Math.max(cw, ch), cw}
            if score < best_score
              best_score = score
              best_placements = repacked
              best_w = cw
              best_h = ch
            end
          end

          if deep_refine
            best_placements, best_w, best_h = refine_compact_dims(
              page_sprites,
              best_placements,
              best_w,
              best_h,
              best_score,
              min_w,
              min_h,
              padded_area,
              padding,
              extrude,
              heuristic,
              options.allow_rotation?
            )
          end

          PageLayout.new(best_placements, best_w, best_h)
        end
      end

      private def self.build_layout_candidates(
        canonical_sprites : Array(PreparedSprite),
        options : PackOptions,
      ) : Array({Int32, Array(PreparedSprite), Heuristic})
        unless options.heuristic.best?
          return [{0, canonical_sprites, options.heuristic}]
        end

        sort_orders = [canonical_sprites]
        area_sorted = canonical_sprites.sort do |a, b|
          cmp = b.image.width.to_i64 * b.image.height <=> a.image.width.to_i64 * a.image.height
          cmp = Math.max(b.image.width, b.image.height) <=> Math.max(a.image.width, a.image.height) if cmp == 0
          cmp == 0 ? (a.name <=> b.name) : cmp
        end
        sort_orders << area_sorted if area_sorted != canonical_sprites

        perim_sorted = canonical_sprites.sort do |a, b|
          cmp = (b.image.width + b.image.height) <=> (a.image.width + a.image.height)
          cmp = Math.max(b.image.width, b.image.height) <=> Math.max(a.image.width, a.image.height) if cmp == 0
          cmp == 0 ? (a.name <=> b.name) : cmp
        end
        sort_orders << perim_sorted if sort_orders.none? { |ord| ord == perim_sorted }

        heurs = if canonical_sprites.size <= 350
                  [Heuristic::BSSF, Heuristic::BLSF, Heuristic::BAF, Heuristic::CP]
                else
                  [Heuristic::BSSF, Heuristic::BLSF, Heuristic::BAF]
                end

        candidates = [] of {Int32, Array(PreparedSprite), Heuristic}
        idx = 0
        sort_orders.each do |order|
          heurs.each do |heur|
            candidates << {idx, order, heur}
            idx += 1
          end
        end
        candidates
      end

      private def self.refine_compact_dims(
        page_sprites : Array(PreparedSprite),
        best_placements : Array(PlacedSprite),
        best_w : Int32,
        best_h : Int32,
        best_score : {Int64, Int32, Int32},
        min_w : Int32,
        min_h : Int32,
        padded_area : Int64,
        padding : Int32,
        extrude : Int32,
        heuristic : Heuristic,
        allow_rotation : Bool,
      ) : {Array(PlacedSprite), Int32, Int32}
        # Binary-search tighter height at current best_w
        lo_h = Math.max(min_h, (padded_area.to_f64 / Math.max(1, best_w).to_f64).ceil.to_i32 - padding)
        hi_h = best_h - 1
        steps = 0
        while lo_h <= hi_h && steps < 7
          mid_h = (lo_h + hi_h) // 2
          if repacked = try_pack_single_page(page_sprites, best_w, mid_h, padding, extrude, heuristic, allow_rotation)
            cw, ch = used_bounds(repacked, extrude)
            score = {cw.to_i64 * ch.to_i64, Math.max(cw, ch), cw}
            if score < best_score
              best_score = score
              best_placements = repacked
              best_w = cw
              best_h = ch
            end
            hi_h = ch - 1
          else
            lo_h = mid_h + 1
          end
          steps += 1
        end

        # Binary-search tighter width at current best_h
        lo_w = Math.max(min_w, (padded_area.to_f64 / Math.max(1, best_h).to_f64).ceil.to_i32 - padding)
        hi_w = best_w - 1
        steps = 0
        while lo_w <= hi_w && steps < 7
          mid_w = (lo_w + hi_w) // 2
          if repacked = try_pack_single_page(page_sprites, mid_w, best_h, padding, extrude, heuristic, allow_rotation)
            cw, ch = used_bounds(repacked, extrude)
            score = {cw.to_i64 * ch.to_i64, Math.max(cw, ch), cw}
            if score < best_score
              best_score = score
              best_placements = repacked
              best_w = cw
              best_h = ch
            end
            hi_w = cw - 1
          else
            lo_w = mid_w + 1
          end
          steps += 1
        end

        {best_placements, best_w, best_h}
      end

      private def self.try_pack_single_page(
        sprites : Array(PreparedSprite),
        bin_w : Int32,
        bin_h : Int32,
        padding : Int32,
        extrude : Int32,
        heuristic : Heuristic,
        allow_rotation : Bool,
      ) : Array(PlacedSprite)?
        bin = MaxRectsBin.new(bin_w + padding, bin_h + padding, heuristic: heuristic)
        placed = [] of PlacedSprite
        sprites.each do |prep|
          req_w = prep.image.width + 2 * extrude + padding
          req_h = prep.image.height + 2 * extrude + padding
          res = bin.insert_with_rotation(req_w, req_h, allow_rotation: allow_rotation)
          return unless res
          rect, rot = res
          placed << PlacedSprite.new(sprite: prep, x: rect.x + extrude, y: rect.y + extrude, rotated: rot)
        end
        placed
      end

      private def self.used_bounds(placements : Array(PlacedSprite), extrude : Int32) : {Int32, Int32}
        used_w = placements.max_of do |placed|
          rw = placed.rotated ? placed.sprite.image.height : placed.sprite.image.width
          placed.x + rw + extrude
        end
        used_h = placements.max_of do |placed|
          rh = placed.rotated ? placed.sprite.image.width : placed.sprite.image.height
          placed.y + rh + extrude
        end
        {used_w, used_h}
      end

      private def self.pot_candidates(max_val : Int32) : Array(Int32)
        vals = [] of Int32
        p = 1
        while p <= max_val
          vals << p
          break if p > Int32::MAX // 2
          p <<= 1
        end
        vals
      end

      private def self.merge_hash(auto_map : Hash(K, V), override_map : Hash(K, V)?) : Hash(K, V)? forall K, V
        return override_map if auto_map.empty?
        merged = auto_map.dup
        if existing = override_map
          existing.each { |key, val| merged[key] = val }
        end
        merged.empty? ? nil : merged
      end

      private def self.collect_aseprite_frame_metadata(
        doc : Codec::Aseprite::Document,
        frame_names : Array(String),
        pivots : Hash(String, {Int32, Int32}),
        user_data : Hash(String, String),
      ) : Nil
        return if doc.slices.empty?
        full_bounds = Rect.new(0, 0, doc.width, doc.height)

        frame_names.each_with_index do |frame_name, frame_idx|
          doc.slices.each do |slice|
            active_key : Codec::Aseprite::SliceKey? = nil
            slice.keys.each do |key|
              active_key = key if key.frame <= frame_idx
            end
            next unless active_key
            next unless active_key.bounds == full_bounds || doc.slices.size == 1

            if slice.has_pivot? && !pivots.has_key?(frame_name)
              if (px = active_key.pivot_x) && (py = active_key.pivot_y)
                pivots[frame_name] = {active_key.bounds.x + px, active_key.bounds.y + py}
              end
            end

            if !user_data.has_key?(frame_name)
              if ud = slice.user_data
                user_data[frame_name] = ud
              end
            end
          end
        end
      end

      private def self.build_sprite_entry(
        prep : PreparedSprite | AliasSprite,
        page_idx : Int32,
        region : Rect,
        rotated : Bool,
        alias_of : String?,
        options : PackOptions,
        hulls_by_name : Hash(String, Transforms::Polygon::Hull),
      ) : SpriteEntry
        bounds = prep.bounds
        pivot = options.pivots.try(&.[prep.name]?)
        ud = options.user_data.try(&.[prep.name]?)
        if hull = prep.hull
          hulls_by_name[prep.name] = hull
        end
        SpriteEntry.new(
          name: prep.name,
          page: page_idx,
          region: region,
          orig_w: bounds.orig_w,
          orig_h: bounds.orig_h,
          margin_left: bounds.margin_left,
          margin_top: bounds.margin_top,
          trimmed: prep.trimmed,
          rotated: rotated,
          alias_of: alias_of,
          pivot_x: pivot.try(&.[0]),
          pivot_y: pivot.try(&.[1]),
          user_data: ud,
          polygon: prep.hull.try(&.vertices),
          opaque_bounds: prep.anchor_metrics.try(&.opaque_bounds),
          foot_y: prep.anchor_metrics.try(&.foot_y),
          foot_frac: prep.anchor_metrics.try(&.foot_frac)
        )
      end

      private def self.build_caster_mask_rgba8(pix : Bytes, w : Int32, h : Int32, alpha_threshold : UInt8) : CrImage::Gray
        mask = CrImage::Gray.new(CrImage.rect(0, 0, w, h))
        dst_pix = mask.pix
        total = w * h
        i = 0
        while i < total
          dst_pix[i] = pix[i * 4 + 3] >= alpha_threshold ? 255_u8 : 0_u8
          i += 1
        end
        mask
      end

      private def self.hash_rgba8(image : Rgba8Image) : String
        digest = Digest::SHA256.new
        image.update_digest(digest)
        digest.final.hexstring
      end

      private def self.hash_rgba8_with_companions(
        image : Rgba8Image,
        companions : Hash(String, Rgba8Image),
      ) : String
        digest = Digest::SHA256.new
        image.update_digest(digest)
        companions.keys.sort!.each do |suf|
          digest.update("|#{suf}:")
          companions[suf].update_digest(digest)
        end
        digest.final.hexstring
      end

      private def self.load_previous_tracked_files(manifest_path : String, out_dir_abs : String) : Array(String)
        prev = read_manifest(manifest_path)
        return [] of String unless prev

        paths = if !prev.files.empty?
                  prev.files.map { |rel| File.expand_path(rel, out_dir_abs) }
                else
                  prev.pages.map { |page| File.expand_path(page.path, out_dir_abs) }
                end
        paths << manifest_path
        paths.uniq!
        paths
      end

      private def self.relative_posix_path(abs_path : String, root_abs : String) : String
        Path[abs_path].relative_to(root_abs).to_s.tr("\\", "/")
      end

      private def self.resolve_atlas_resource_path(
        output_dir : String,
        entry_name : String,
        preserve_subdirs : Bool,
        ext : String = ".tres",
      ) : String
        if preserve_subdirs
          rel = entry_name.tr("\\", "/").lstrip('/')
          segments = rel.split('/')
          if segments.empty? || segments.any? { |seg| seg.empty? || seg == "." || seg == ".." }
            raise ValidationError.new("Invalid sprite name '#{entry_name}' for preserve_subdirs")
          end
          File.expand_path(File.join(output_dir, "#{rel}#{ext}"))
        else
          safe_name = entry_name.tr("/\\", "_")
          File.expand_path(File.join(output_dir, "#{safe_name}#{ext}"))
        end
      end

      private def self.with_pack_cache(
        options : PackOptions,
        input_files : Array(String),
        extra_sig : String,
        & : -> PackResult
      ) : PackResult
        cache_dir = options.cache_dir
        return yield unless cache_dir

        sig = compute_pack_signature(options, input_files, extra_sig)
        if cached_entry = BuildCache.lookup_pack(cache_dir, options.output_dir, options.name, sig, PackResult)
          return cached_entry.result.with_cached(true)
        end

        result = yield
        outputs = collect_pack_output_hashes(result)
        BuildCache.store_pack(
          cache_dir,
          options.output_dir,
          options.name,
          BuildCache::PackEntry(PackResult).new(
            signature: sig,
            outputs: outputs,
            result: result
          )
        )
        result
      end

      private def self.fill_neutral_normal_rgba8(pix : Bytes) : Nil
        off = 0
        len = pix.size
        while off + 3 < len
          pix[off] = Transforms::BevelNormal::NEUTRAL_R
          pix[off + 1] = Transforms::BevelNormal::NEUTRAL_G
          pix[off + 2] = Transforms::BevelNormal::NEUTRAL_B
          pix[off + 3] = Transforms::BevelNormal::NEUTRAL_A
          off += 4
        end
      end

      private def self.compute_pack_signature(
        options : PackOptions,
        input_files : Array(String),
        extra_sig : String,
      ) : String
        digest = Digest::SHA256.new
        digest.update("strata-pack-v1:#{Strata::VERSION}\n")
        digest.update("#{options.options_signature}\n")
        if lp = options.lut_path
          abs_lut = File.expand_path(lp)
          digest.update("lut:#{abs_lut}:#{BuildCache.file_sha256(abs_lut)}\n")
        end
        if pal_path = options.palette_path
          abs_pal = File.expand_path(pal_path)
          digest.update("palette:#{abs_pal}:#{BuildCache.file_sha256(abs_pal)}\n")
        end
        digest.update("#{extra_sig}\n")
        input_files.sort.each do |path|
          abs = File.expand_path(path)
          digest.update("#{abs}:#{BuildCache.file_sha256(abs)}\n")
        end
        digest.final.hexstring
      end

      private def self.collect_pack_output_hashes(result : PackResult) : Hash(String, String)
        outputs = {} of String => String
        [
          result.page_paths,
          result.companion_paths,
          result.mask_paths,
          result.debug_paths,
          result.resource_paths,
        ].each do |group|
          group.each do |path|
            abs = File.expand_path(path)
            outputs[abs] = BuildCache.file_sha256(abs) if File.file?(abs)
          end
        end
        if man_path = result.manifest_path
          abs = File.expand_path(man_path)
          outputs[abs] = BuildCache.file_sha256(abs) if File.file?(abs)
        end
        outputs
      end
    end
  end
end
