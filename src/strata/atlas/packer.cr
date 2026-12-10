require "digest/sha256"
require "json"
require "luster"
require "../geometry"
require "../cache"
require "../util"
require "../codec/aseprite"
require "../parallel"
require "../transforms/trim"
require "../transforms/resize"
require "../transforms/blit"
require "../transforms/slice"
require "../transforms/polygon"
require "../godot/atlas_emitter"
require "./max_rects"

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
      )
        @heuristic = heuristic.is_a?(Heuristic) ? heuristic : Heuristic.parse(heuristic)
      end

      def heuristic=(value : String) : Heuristic
        @heuristic = Heuristic.parse(value)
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
      image : Luster::Image,
      bounds : TrimBounds,
      trimmed : Bool,
      content_hash : String,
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
        companion_files = [] of {String, String, String}
        suffixes = (options.companion_suffixes || [] of String).reject(&.empty?).uniq!.sort_by! { |suf| -suf.size }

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
              companion_files << {path, m_base, m_suf}
            else
              base_files << {path, stem}
            end
          end
        end

        raise PackError.new("No sprite images found in '#{root_dir}'") if base_files.empty?

        namespace_ase_tags = base_files.size > 1

        per_file_results = Parallel.map(base_files, jobs: options.jobs) do |(path, stem)|
          frames = [] of {String, Luster::Image}
          file_anims = {} of String => Array(String)
          file_anim_cfgs = {} of String => Godot::AtlasEmitter::AnimationConfig
          file_pivots = {} of String => {Int32, Int32}
          file_user_data = {} of String => String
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
            doc.frames.each_with_index { |frame, idx| frames << {frame_names[idx], frame.image} }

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
          else
            img = Luster.read(path, color_space: Luster::ColorSpace::SRGB)
            frames << {stem, img}
          end

          {frames, file_anims, file_anim_cfgs, file_pivots, file_user_data, is_ase}
        end

        inputs = [] of {String, Luster::Image}
        ase_anims = {} of String => Array(String)
        auto_anim_cfgs = {} of String => Godot::AtlasEmitter::AnimationConfig
        auto_pivots = {} of String => {Int32, Int32}
        auto_user_data = {} of String => String
        non_ase_entries = [] of SpriteEntry

        per_file_results.each do |(frames, file_anims, file_anim_cfgs, file_pivots, file_user_data, is_ase)|
          inputs.concat(frames)
          file_anims.each { |key, val| ase_anims[key] = val }
          file_anim_cfgs.each { |key, val| auto_anim_cfgs[key] = val }
          file_pivots.each { |key, val| auto_pivots[key] = val }
          file_user_data.each { |key, val| auto_user_data[key] = val }
          if !is_ase || file_anims.empty?
            frames.each do |(name, img)|
              non_ase_entries << SpriteEntry.new(name: name, page: 0, region: Rect.new(0, 0, img.width, img.height), orig_w: img.width, orig_h: img.height)
            end
          end
        end

        companions_map : Hash(String, Hash(String, Luster::Image))? = nil
        unless companion_files.empty?
          loaded_companions = Parallel.map(companion_files, jobs: options.jobs) do |(path, base_stem, suf)|
            {base_stem, suf, Luster.read(path, color_space: Luster::ColorSpace::SRGB)}
          end
          cmap = Hash(String, Hash(String, Luster::Image)).new { |hash, key| hash[key] = {} of String => Luster::Image }
          loaded_companions.each do |(base_stem, suf, img)|
            cmap[base_stem][suf] = img
          end
          companions_map = cmap unless cmap.empty?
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

        pack(inputs, effective_opts, explicit_animations: explicit_anims, companions: companions_map)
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
        Strata.validate_output_format!(options.format)
        raise PackError.new("Cannot pack empty sprite list") if inputs.empty?
        raise ValidationError.new("max_width and max_height must be > 0") if options.max_width <= 0 || options.max_height <= 0
        raise ValidationError.new("padding and extrude must be >= 0") if options.padding < 0 || options.extrude < 0
        raise ValidationError.new("anchor_min_row_pixels must be >= 1") if options.anchor_min_row_pixels < 1
        has_nine_slice = options.nine_slice_configs.try(&.empty?) == false
        if options.allow_rotation? && (options.emit_godot_atlas? || options.emit_godot_sprite_frames? || has_nine_slice || options.emit_godot_polygon_mesh? || options.emit_godot_canvas_texture?)
          raise ValidationError.new("allow_rotation is not supported when emitting Godot 4 AtlasTexture, SpriteFrames, StyleBoxTexture, CanvasTexture, or Polygon2D resources")
        end

        seen_names = Set(String).new
        inputs.each do |(name, _)|
          unless seen_names.add?(name)
            raise ValidationError.new("Duplicate sprite name '#{name}' in atlas '#{options.name}'")
          end
        end

        ordered_suffixes = [] of String
        if initial_comp_map = companions
          present_suffixes = initial_comp_map.values.flat_map(&.keys).uniq!.sort!
          present_set = present_suffixes.to_set
          seen_suf = Set(String).new
          if opt_sufs = options.companion_suffixes
            opt_sufs.each do |suf|
              ordered_suffixes << suf if present_set.includes?(suf) && seen_suf.add?(suf)
            end
          end
          present_suffixes.each do |suf|
            ordered_suffixes << suf if seen_suf.add?(suf)
          end
        end

        prepared = Parallel.map(inputs, jobs: options.jobs) do |(name, img)|
          if sprite_comps = companions.try(&.[name]?)
            sprite_comps.each do |suf, comp_img|
              if comp_img.width != img.width || comp_img.height != img.height
                raise ValidationError.new("Companion '#{name}#{suf}' (#{comp_img.width}x#{comp_img.height}) does not match sprite '#{name}' (#{img.width}x#{img.height})")
              end
            end
          end

          anchor_metrics = if options.emit_anchor_metrics?
                             Transforms::Trim.compute_anchor_metrics(
                               img,
                               alpha_threshold: options.anchor_alpha_threshold,
                               min_row_pixels: options.anchor_min_row_pixels
                             )
                           end

          trimmed_img, bounds = if options.trim?
                                  Transforms::Trim.trim(img, alpha_threshold: options.alpha_threshold)
                                else
                                  {img.clone, TrimBounds.new(img.width, img.height, Rect.new(0, 0, img.width, img.height))}
                                end
          final_img = options.bleed? ? Luster::Transforms::Bleed.call(trimmed_img, radius: options.bleed_radius, alpha_threshold: options.alpha_threshold) : trimmed_img
          hull = if options.emit_godot_polygon_mesh?
                   Transforms::Polygon.compute_hull(final_img, alpha_threshold: options.alpha_threshold, max_vertices: options.polygon_max_vertices)
                 end

          sprite_comps = companions.try(&.[name]?)
          hash = if sprite_comps && !sprite_comps.empty?
                   hash_image_with_companions(final_img, sprite_comps)
                 else
                   hash_image(final_img)
                 end

          PreparedSprite.new(
            name: name,
            image: final_img,
            bounds: bounds,
            trimmed: options.trim? && bounds.trimmed?,
            content_hash: hash,
            hull: hull,
            anchor_metrics: anchor_metrics
          )
        end

        # Deduplicate deterministically in ascending name order so canonical choice is reproducible.
        canonical_sprites = [] of PreparedSprite
        aliases = Hash(String, Array(PreparedSprite)).new { |hash, key| hash[key] = [] of PreparedSprite }
        dedup_count = 0

        if options.deduplicate?
          by_hash = {} of String => PreparedSprite
          prepared.sort_by(&.name).each do |prep|
            if canonical = by_hash[prep.content_hash]?
              aliases[canonical.name] << prep
              dedup_count += 1
            else
              by_hash[prep.content_hash] = prep
              canonical_sprites << prep
            end
          end
        else
          canonical_sprites.concat(prepared)
        end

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

        heuristics = options.heuristic.best? ? [Heuristic::BSSF, Heuristic::BLSF, Heuristic::BAF] : [options.heuristic]
        best_pages : Array(PageLayout)? = nil
        best_score : {Int32, Int64, Int32, Int32}? = nil

        heuristics.each do |heur|
          candidate_pages = layout_with_heuristic(canonical_sprites, bin_max_w, bin_max_h, padding, extrude, heur, options)
          total_area = candidate_pages.sum { |page| page.width.to_i64 * page.height.to_i64 }
          max_dim = candidate_pages.max_of { |page| Math.max(page.width, page.height) }
          first_w = candidate_pages.first.width
          score = {candidate_pages.size, total_area, max_dim, first_w}
          if best_score.nil? || score < best_score
            best_score = score
            best_pages = candidate_pages
          end
        end

        pages = best_pages || raise PackError.new("Failed to lay out atlas '#{options.name}'")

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
          if page_comp_map = companions
            ordered_suffixes.each do |suf|
              has_any = page.placements.any? { |placed| page_comp_map[placed.sprite.name]?.try(&.has_key?(suf)) == true }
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
        encoded_pages = Parallel.map(indexed_pages, jobs: options.jobs) do |(page_idx, page)|
          canvas = Luster::Image.new(page.width, page.height, Luster::ColorSpace::SRGB)
          page.placements.each do |placed|
            Transforms::Blit.blit_with_extrude(
              canvas,
              placed.sprite.image,
              placed.x,
              placed.y,
              extrude: extrude,
              rotated: placed.rotated
            )
          end
          page_path = page_paths[page_idx]
          Util.write_image_atomic(
            page_path,
            canvas,
            options.format,
            options.quality,
            quantize_colors: options.quantize_colors,
            dither: options.dither?,
            lossless: options.lossless?
          )

          if encode_comp_map = companions
            page_companions[page_idx].each do |(suf, _comp_name, comp_path)|
              comp_canvas = Luster::Image.new(page.width, page.height, Luster::ColorSpace::SRGB)
              is_norm_comp = NORMAL_SUFFIX_REGEX.matches?(suf)
              page.placements.each do |placed|
                next unless sprite_comps = encode_comp_map[placed.sprite.name]?
                next unless comp_src = sprite_comps[suf]?
                cropped_comp = crop_image_rect(comp_src, placed.sprite.bounds.crop)
                Transforms::Blit.blit_with_extrude(
                  comp_canvas,
                  cropped_comp,
                  placed.x,
                  placed.y,
                  extrude: extrude,
                  rotated: placed.rotated,
                  is_normal: is_norm_comp
                )
              end
              comp_quant = is_norm_comp ? nil : options.quantize_colors
              Util.write_image_atomic(
                comp_path,
                comp_canvas,
                options.format,
                options.quality,
                quantize_colors: comp_quant,
                dither: options.dither?,
                lossless: options.lossless?
              )
            end
          end

          mask_path : String? = nil
          if options.emit_caster_mask?
            mask_img = build_caster_mask(canvas, options.caster_alpha_threshold)
            mask = File.expand_path(File.join(out_dir_abs, "#{options.name}_#{page_idx}_mask.png"))
            Util.write_gray_png_atomic(mask, mask_img)
            mask_path = mask
          end

          dbg_path : String? = nil
          if options.debug_overlay?
            overlay = canvas.clone
            page.placements.each do |placed|
              rw = placed.rotated ? placed.sprite.image.height : placed.sprite.image.width
              rh = placed.rotated ? placed.sprite.image.width : placed.sprite.image.height
              if extrude > 0
                Util.draw_rect_outline(overlay, placed.x - extrude, placed.y - extrude, rw + 2 * extrude, rh + 2 * extrude, 1.0_f32, 0.9_f32, 0.0_f32, 1.0_f32)
              end
              Util.draw_rect_outline(overlay, placed.x, placed.y, rw, rh, 0.0_f32, 1.0_f32, 0.2_f32, 1.0_f32)
            end
            dbg = File.expand_path(File.join(out_dir_abs, "#{options.name}_#{page_idx}_debug.png"))
            Util.write_image_atomic(dbg, overlay, Luster::Format::PNG, 90)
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
          page_vram = Strata.estimate_vram_bytes(base_info.width, base_info.height)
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

        pages_placements.map do |placements|
          compact_page(placements, bin_max_w, bin_max_h, padding, extrude, heuristic, options)
        end
      end

      private def self.compact_page(
        placements : Array(PlacedSprite),
        bin_max_w : Int32,
        bin_max_h : Int32,
        padding : Int32,
        extrude : Int32,
        heuristic : Heuristic,
        options : PackOptions,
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

          page_sprites = placements.map(&.sprite)
          best_placements = placements
          best_w = used_w
          best_h = used_h
          best_score = {used_w.to_i64 * used_h.to_i64, Math.max(used_w, used_h), used_w}

          total_slot_area = page_sprites.sum do |sprite|
            (sprite.image.width + 2 * extrude).to_i64 * (sprite.image.height + 2 * extrude).to_i64
          end
          min_w = page_sprites.max_of do |sprite|
            sw = sprite.image.width + 2 * extrude
            sh = sprite.image.height + 2 * extrude
            options.allow_rotation? ? Math.min(sw, sh) : sw
          end
          sqrt_w = Math.sqrt(total_slot_area.to_f64)
          width_candidates = [
            sqrt_w.ceil.to_i32,
            (sqrt_w * 1.1).ceil.to_i32,
            (sqrt_w * 1.25).ceil.to_i32,
          ].map(&.clamp(min_w, bin_max_w)).uniq!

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

          PageLayout.new(best_placements, best_w, best_h)
        end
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
        prep : PreparedSprite,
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

      private def self.build_caster_mask(canvas : Luster::Image, alpha_threshold : UInt8) : CrImage::Gray
        w = canvas.width
        h = canvas.height
        mask = CrImage::Gray.new(CrImage.rect(0, 0, w, h))
        src_pix = canvas.pixels
        dst_pix = mask.pix
        total = w * h
        i = 0
        while i < total
          alpha_u8 = Luster::Codec::Binary.float_to_u8(src_pix[i * 4 + 3])
          dst_pix[i] = alpha_u8 >= alpha_threshold ? 255_u8 : 0_u8
          i += 1
        end
        mask
      end

      private def self.crop_image_rect(img : Luster::Image, rect : Rect) : Luster::Image
        return img.clone if rect.x == 0 && rect.y == 0 && rect.w == img.width && rect.h == img.height
        out = Luster::Image.new(rect.w, rect.h, img.color_space)
        src_pix = img.pixels
        dst_pix = out.pixels
        src_w = img.width
        row_bytes = rect.w * 4
        y = 0
        while y < rect.h
          src_off = ((rect.y + y) * src_w + rect.x) * 4
          dst_off = y * row_bytes
          dst_pix[dst_off, row_bytes].copy_from(src_pix[src_off, row_bytes])
          y += 1
        end
        out
      end

      private def self.hash_image(image : Luster::Image) : String
        digest = Digest::SHA256.new
        digest.update("#{image.width}x#{image.height}:")
        digest.update(image.pixels.to_unsafe_bytes)
        digest.final.hexstring
      end

      private def self.hash_image_with_companions(
        image : Luster::Image,
        companions : Hash(String, Luster::Image),
      ) : String
        digest = Digest::SHA256.new
        digest.update("#{image.width}x#{image.height}:")
        digest.update(image.pixels.to_unsafe_bytes)
        companions.keys.sort!.each do |suf|
          comp = companions[suf]
          digest.update("|#{suf}:#{comp.width}x#{comp.height}:")
          digest.update(comp.pixels.to_unsafe_bytes)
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

      private def self.compute_pack_signature(
        options : PackOptions,
        input_files : Array(String),
        extra_sig : String,
      ) : String
        digest = Digest::SHA256.new
        digest.update("strata-pack-v1:#{Strata::VERSION}\n")
        digest.update("#{options.options_signature}\n")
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
