require "json"
require "option_parser"
require "../strata"

module Strata
  module CLI
    def self.run(args : Array(String), stdout : IO = STDOUT, stderr : IO = STDERR) : Int32
      if args.empty? || args[0].in?("-h", "--help")
        print_help(stdout)
        return 0
      end

      if args[0].in?("-v", "--version")
        stdout.puts "strata #{Strata::VERSION}"
        return 0
      end

      cmd = args[0]
      rest = args[1..]

      case cmd
      when "inspect" then handle_inspect(rest, stdout)
      when "cook"    then handle_cook(rest, stdout)
      when "pack"    then handle_pack(rest, stdout)
      when "slice"   then handle_slice(rest, stdout)
      when "tileset" then handle_tileset(rest, stdout)
      when "check"   then handle_check(rest, stdout)
      else
        stderr.puts "Unknown command '#{cmd}'. Run 'strata --help' for usage."
        1
      end
    rescue ex : Strata::Error | Luster::Error | OptionParser::Exception | ArgumentError
      stderr.puts "Error: #{ex.message}"
      1
    end

    private def self.print_help(io : IO) : Nil
      io.puts <<-HELP
        strata #{Strata::VERSION} — 2D sprite, UI art & MaxRects atlas pipeline

        Commands:
          inspect   Analyze sprite dimensions, transparency, trim margins, or .aseprite metadata
          cook      Process 2D sprite/UI/.aseprite textures (trim, resize, bleed, POT, margin, PNG/WebP)
          pack      Pack sprites, sheets, or .aseprite files into MaxRects atlases + JSON / Godot 4 .tres
          slice     Slice grid/strip spritesheets or .aseprite animations into individual frames
          tileset   Cook extruded grid or .aseprite tilesets + non-destructive Godot 4 TileSet .tres
          check     Audit 2D sprite budgets and Godot 4 2D .import sidecars
        HELP
    end

    private def self.handle_inspect(args : Array(String), stdout : IO) : Int32
      alpha_threshold = 0.0_f32
      json_output = false
      help_requested = false
      paths = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata inspect <file...> [--alpha-threshold VAL] [--json]"
        opts.on("--alpha-threshold VAL", "Alpha trim threshold [0..1]") { |v| alpha_threshold = v.to_f32 }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| paths.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata inspect requires at least one file path") if paths.empty?

      reports = paths.map do |path|
        Codec::Aseprite.aseprite_file?(path) ? Codec::Aseprite.inspect_file(path) : Strata.analyze_file(path, alpha_threshold: alpha_threshold)
      end
      if json_output
        if reports.size == 1
          stdout.puts reports[0].to_pretty_json
        else
          stdout.puts reports.map { |report| JSON.parse(report.to_json) }.to_pretty_json
        end
      else
        paths.each_with_index do |path, idx|
          report = reports[idx]
          case report
          when Codec::Aseprite::Info
            stdout.puts "#{path}: #{report.width}x#{report.height} (#{report.file_size} B disk, #{report.color_depth}-bit, #{report.frame_count} frame(s), #{report.layers.size} layer(s), #{report.tags.size} tag(s), #{report.slices.size} slice(s), #{report.tilesets.size} tileset(s))"
          when SpriteMetrics
            stdout.puts "#{path}: #{report.width}x#{report.height} (#{report.file_size} B disk, #{report.ram_bytes} B RAM, alpha=#{report.uses_transparency?}, wasted_margin=#{(report.wasted_margin_ratio * 100.0).round(1)}%)"
          end
        end
      end
      0
    end

    private def self.handle_cook(args : Array(String), stdout : IO) : Int32
      out_path : String? = nil
      opts_cfg = CookOptions.new
      recursive = true
      jobs = Parallel.default_jobs
      frame = 0
      only_layers = [] of String
      exclude_layers = [] of String
      include_hidden = false
      json_output = false
      help_requested = false
      inputs = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata cook <input_file_or_dir> -o <output_file_or_dir> [options]"
        opts.on("-o PATH", "--output PATH", "Output file or directory path") { |v| out_path = v }
        opts.on("--format FMT", "Output format: png, webp, jpg, or tga") { |v| opts_cfg.format = Strata.parse_output_format(v) }
        opts.on("--quality Q", "Encoder quality [1..100]") { |v| opts_cfg.quality = v.to_i32 }
        opts.on("--quantize N", "Quantize PNG output to <= N palette colors [2..256]") { |v| opts_cfg.quantize_colors = v.to_i32 }
        opts.on("--no-dither", "Disable Floyd-Steinberg dithering when quantizing PNG") { opts_cfg.dither = false }
        opts.on("--max-size PX", "Maximum width/height") { |v| opts_cfg.max_size = v.to_i32 }
        opts.on("--width PX", "Target width") { |v| opts_cfg.width = v.to_i32 }
        opts.on("--height PX", "Target height") { |v| opts_cfg.height = v.to_i32 }
        opts.on("--scale FACTOR", "Proportional scale factor (e.g. 0.5 or 2.0)") { |v| opts_cfg.scale = v.to_f64 }
        opts.on("--filter NAME", "Filter: lanczos, bicubic, bilinear, box, nearest") { |v| opts_cfg.filter = Transforms::Resize::Filter.parse(v) }
        opts.on("--fit-mode MODE", "Fit mode when both width & height set: stretch, cover, or contain") { |v| opts_cfg.fit_mode = Transforms::Resize::FitMode.parse(v) }
        opts.on("--sharpen AMOUNT", "Linear-light unsharp mask amount (e.g. 0.4)") { |v| opts_cfg.sharpen_amount = v.to_f64 }
        opts.on("--sharpen-radius PX", "Unsharp mask blur radius in pixels (default: 1.0)") { |v| opts_cfg.sharpen_radius = v.to_f64 }
        opts.on("--sharpen-threshold VAL", "Unsharp mask linear threshold (default: 0.0)") { |v| opts_cfg.sharpen_threshold = v.to_f64 }
        opts.on("--vignette STRENGTH", "Radial edge vignette strength [0..1]") { |v| opts_cfg.vignette = v.to_f64 }
        opts.on("--vignette-softness VAL", "Vignette falloff softness (0..1] (default: 0.5)") { |v| opts_cfg.vignette_softness = v.to_f64 }
        opts.on("--corner-radius PX", "Anti-aliased rounded-corner radius in pixels") { |v| opts_cfg.corner_radius = v.to_f64 }
        opts.on("--outline-width PX", "Bake outer silhouette stroke of N pixels") { |v| opts_cfg.outline_width = v.to_i32 }
        opts.on("--outline-color HEX", "Outline hex color #RRGGBB or #RRGGBBAA (default: #000000ff)") { |v| opts_cfg.outline_color = v }
        opts.on("--no-outline-expand", "Keep canvas dimensions fixed when adding outline") { opts_cfg.outline_expand = false }
        opts.on("--shadow-offset X,Y", "Drop-shadow offset in pixels as X,Y (e.g. 0,4)") do |v|
          parts = v.split(',')
          raise ValidationError.new("--shadow-offset expects X,Y integer pair (got '#{v}')") unless parts.size == 2
          opts_cfg.shadow_offset_x = parts[0].strip.to_i32
          opts_cfg.shadow_offset_y = parts[1].strip.to_i32
        end
        opts.on("--shadow-blur PX", "Drop-shadow Gaussian blur radius in pixels") { |v| opts_cfg.shadow_blur = v.to_f64 }
        opts.on("--shadow-color HEX", "Drop-shadow hex color #RRGGBB or #RRGGBBAA (default: #00000080)") { |v| opts_cfg.shadow_color = v }
        opts.on("--no-shadow-expand", "Keep canvas dimensions fixed when adding drop shadow") { opts_cfg.shadow_expand = false }
        opts.on("--trim", "Trim transparent outer margins") { opts_cfg.trim = true }
        opts.on("--alpha-threshold VAL", "Alpha threshold for trim/bleed [0..1]") { |v| opts_cfg.alpha_threshold = v.to_f32 }
        opts.on("--bleed", "Apply alpha-edge RGB bleed") { opts_cfg.bleed = true }
        opts.on("--bleed-radius PX", "Alpha-bleed dilation radius in pixels (default: 4)") { |v| opts_cfg.bleed_radius = v.to_i32 }
        opts.on("--pot", "Snap dimensions up to power-of-two") { opts_cfg.pot = true }
        opts.on("--pot-mode MODE", "POT mode: stretch, pad, or pad_top_left") { |v| opts_cfg.pot_mode = Transforms::Resize::PotMode.parse(v) }
        opts.on("--margin PX", "Add transparent outer margin in pixels") { |v| opts_cfg.margin = v.to_i32 }
        opts.on("--premultiply-alpha", "Premultiply RGB channels by alpha") { opts_cfg.premultiply_alpha = true }
        opts.on("--frame N", "0-based frame index for .ase/.aseprite inputs (default: 0)") { |v| frame = v.to_i32 }
        opts.on("--layer NAME", "Only composite matching .aseprite layer/group (repeatable)") { |v| only_layers << v }
        opts.on("--exclude-layer NAME", "Exclude matching .aseprite layer/group (repeatable)") { |v| exclude_layers << v }
        opts.on("--include-hidden", "Include hidden/reference .aseprite layers") { include_hidden = true }
        opts.on("--flat", "Non-recursive directory scan when input is a directory") { recursive = false }
        opts.on("-j N", "--jobs N", "Worker threads for directory cooking") { |v| jobs = v.to_i32 }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| inputs.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata cook requires exactly one input file or directory") unless inputs.size == 1
      dest = out_path
      raise ValidationError.new("strata cook requires -o / --output") unless dest

      if File.directory?(inputs[0])
        results = Cooker.cook_directory(inputs[0], dest, opts_cfg, recursive: recursive, jobs: jobs)
        if json_output
          stdout.puts results.to_pretty_json
        else
          stdout.puts "Cooked #{results.size} sprite(s) from #{inputs[0]} -> #{dest}"
        end
      else
        result = Cooker.cook_file(
          inputs[0],
          dest,
          opts_cfg,
          frame: frame,
          only_layers: (only_layers.empty? ? nil : only_layers),
          exclude_layers: (exclude_layers.empty? ? nil : exclude_layers),
          include_hidden: include_hidden
        )
        if json_output
          stdout.puts result.to_pretty_json
        else
          stdout.puts "Cooked #{result.input_path} -> #{result.output_path} (#{result.metrics.width}x#{result.metrics.height}, #{result.metrics.file_size} B)"
        end
      end
      0
    end

    private def self.handle_pack(args : Array(String), stdout : IO) : Int32
      out_dir : String? = nil
      opts_cfg = Atlas::PackOptions.new
      slice_opts = Transforms::Slice::SliceOptions.new
      recursive = true
      group_by_dir = false
      only_layers = [] of String
      exclude_layers = [] of String
      companion_suffixes = [] of String
      include_hidden = false
      extract_slices = false
      json_output = false
      help_requested = false
      sources = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata pack <source_dir_or_sheet_or_aseprite> -o <output_dir> [options]"
        opts.on("-o PATH", "--output PATH", "Output directory") { |v| out_dir = v }
        opts.on("--name NAME", "Atlas base name (default: atlas)") { |v| opts_cfg.name = v }
        opts.on("--max-width PX", "Max page width (default: 2048)") { |v| opts_cfg.max_width = v.to_i32 }
        opts.on("--max-height PX", "Max page height (default: 2048)") { |v| opts_cfg.max_height = v.to_i32 }
        opts.on("--padding PX", "Padding between sprites (default: 2)") { |v| opts_cfg.padding = v.to_i32 }
        opts.on("--extrude PX", "Edge pixel extrusion (default: 1)") { |v| opts_cfg.extrude = v.to_i32 }
        opts.on("--trim", "Trim transparent outer margins") { opts_cfg.trim = true }
        opts.on("--no-trim", "Disable trimming") { opts_cfg.trim = false }
        opts.on("--alpha-threshold VAL", "Alpha threshold for trim/bleed [0..1]") do |v|
          val = v.to_f32
          opts_cfg.alpha_threshold = val
          slice_opts.alpha_threshold = val
        end
        opts.on("--bleed", "Apply alpha-edge RGB bleed") { opts_cfg.bleed = true }
        opts.on("--no-bleed", "Disable alpha-edge RGB bleed") { opts_cfg.bleed = false }
        opts.on("--bleed-radius PX", "Alpha-bleed dilation radius in pixels (default: 4)") { |v| opts_cfg.bleed_radius = v.to_i32 }
        opts.on("--pot", "Snap page dimensions up to power-of-two") { opts_cfg.pot = true }
        opts.on("--format FMT", "Page image format: png, webp, jpg, or tga (default: png)") { |v| opts_cfg.format = Strata.parse_output_format(v) }
        opts.on("--quality Q", "Encoder quality [1..100]") { |v| opts_cfg.quality = v.to_i32 }
        opts.on("--quantize N", "Quantize PNG output to <= N palette colors [2..256]") { |v| opts_cfg.quantize_colors = v.to_i32 }
        opts.on("--no-dither", "Disable Floyd-Steinberg dithering when quantizing PNG") { opts_cfg.dither = false }
        opts.on("--companion-suffix SUFFIX", "Companion map suffix to co-pack (e.g. _n, _s; repeatable)") { |v| companion_suffixes << v }
        opts.on("--res-root PATH", "Godot 4 res:// root for .tres emission") { |v| opts_cfg.res_root = v }
        opts.on("--godot-atlas", "Emit per-sprite Godot 4 AtlasTexture .tres") { opts_cfg.emit_godot_atlas = true }
        opts.on("--godot-frames", "Emit Godot 4 SpriteFrames .tres") { opts_cfg.emit_godot_sprite_frames = true }
        opts.on("--godot-canvas-texture", "Emit Godot 4 CanvasTexture .tres linking companion maps") { opts_cfg.emit_godot_canvas_texture = true }
        opts.on("--godot-polygon-mesh", "Emit Godot 4 Polygon2D .tscn overdraw meshes") { opts_cfg.emit_godot_polygon_mesh = true }
        opts.on("--polygon-max-vertices N", "Max vertices per convex polygon hull (default: 8)") { |v| opts_cfg.polygon_max_vertices = v.to_i32 }
        opts.on("--godot-filter-clip", "Set filter_clip = true on emitted Godot 4 AtlasTexture resources") { opts_cfg.godot_filter_clip = true }
        opts.on("--anim-config PATH", "JSON animation config (per-animation fps, loop, frame_durations)") { |v| opts_cfg.animation_configs = Godot::AtlasEmitter.load_animation_configs(v) }
        opts.on("--nine-slice-config PATH", "JSON 9-slice margin config for Godot StyleBoxTexture .tres") { |v| opts_cfg.nine_slice_configs = Godot::AtlasEmitter.load_nine_slice_configs(v) }
        opts.on("--preserve-subdirs", "Mirror source subdirectories when emitting AtlasTexture .tres") { opts_cfg.preserve_subdirs = true }
        opts.on("--group-by-dir", "Pack each top-level subdirectory into its own atlas") { group_by_dir = true }
        opts.on("--layer NAME", "Only composite matching .aseprite layer/group (repeatable)") { |v| only_layers << v }
        opts.on("--exclude-layer NAME", "Exclude matching .aseprite layer/group (repeatable)") { |v| exclude_layers << v }
        opts.on("--include-hidden", "Include hidden/reference .aseprite layers") { include_hidden = true }
        opts.on("--extract-slices", "Extract named regions from .aseprite Slice chunks") { extract_slices = true }
        opts.on("--tile-width PX", "Spritesheet cell width when packing a sheet file") { |v| slice_opts.tile_width = v.to_i32 }
        opts.on("--tile-height PX", "Spritesheet cell height when packing a sheet file") { |v| slice_opts.tile_height = v.to_i32 }
        opts.on("--columns N", "Spritesheet columns when packing a sheet file") { |v| slice_opts.columns = v.to_i32 }
        opts.on("--rows N", "Spritesheet rows when packing a sheet file") { |v| slice_opts.rows = v.to_i32 }
        opts.on("--sheet-margin PX", "Spritesheet outer margin in pixels") { |v| slice_opts.margin = v.to_i32 }
        opts.on("--sheet-spacing PX", "Spritesheet cell spacing in pixels") { |v| slice_opts.spacing = v.to_i32 }
        opts.on("--prefix NAME", "Frame prefix when packing a sheet file") { |v| slice_opts.prefix = v }
        opts.on("--keep-empty", "Keep empty frames when packing a sheet file") { slice_opts.skip_empty = false }
        opts.on("--heuristic NAME", "MaxRects heuristic: bssf, blsf, baf, or best (default: best)") { |v| opts_cfg.heuristic = Atlas::Heuristic.parse(v) }
        opts.on("--no-compact", "Disable compact auto-sizing") { opts_cfg.compact = false }
        opts.on("--no-deduplicate", "Disable duplicate sprite aliasing") { opts_cfg.deduplicate = false }
        opts.on("--allow-rotation", "Allow 90-degree sprite rotation in atlas pages") { opts_cfg.allow_rotation = true }
        opts.on("--clean-stale", "Remove orphaned files tracked in prior atlas manifest") { opts_cfg.clean_stale = true }
        opts.on("--debug-overlay", "Write <name>_<page>_debug.png wireframes for regions & extrude") { opts_cfg.debug_overlay = true }
        opts.on("-j N", "--jobs N", "Worker threads for parallel sprite prep") { |v| opts_cfg.jobs = v.to_i32 }
        opts.on("--fps FPS", "SpriteFrames FPS (default: 12)") { |v| opts_cfg.fps = v.to_f64 }
        opts.on("--no-json", "Disable JSON manifest output") { opts_cfg.emit_json = false }
        opts.on("--flat", "Non-recursive source directory scan") { recursive = false }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| sources.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata pack requires exactly one source directory or spritesheet file") unless sources.size == 1
      dest = out_dir
      raise ValidationError.new("strata pack requires -o / --output") unless dest
      opts_cfg.output_dir = dest
      opts_cfg.companion_suffixes = companion_suffixes unless companion_suffixes.empty?

      if File.file?(sources[0])
        raise ValidationError.new("--group-by-dir requires a source directory, not a file") if group_by_dir
        result = if Codec::Aseprite.aseprite_file?(sources[0])
                   Atlas::Packer.pack_aseprite(
                     sources[0],
                     opts_cfg,
                     only_layers: (only_layers.empty? ? nil : only_layers),
                     exclude_layers: (exclude_layers.empty? ? nil : exclude_layers),
                     include_hidden: include_hidden,
                     extract_slices: extract_slices,
                     prefix: slice_opts.prefix
                   )
                 else
                   Atlas::Packer.pack_sheet(sources[0], slice_opts, opts_cfg)
                 end
        if json_output
          stdout.puts result.to_pretty_json
        else
          noun = extract_slices ? "slice(s)" : "frame(s)"
          stdout.puts "Packed #{result.manifest.sprites.size} #{noun} into #{result.page_paths.size} page(s) in #{opts_cfg.output_dir}"
        end
      elsif group_by_dir
        results = Atlas::Packer.pack_grouped_directories(sources[0], opts_cfg)
        if json_output
          stdout.puts results.to_pretty_json
        else
          total_sprites = results.sum(&.manifest.sprites.size)
          total_pages = results.sum(&.page_paths.size)
          stdout.puts "Packed #{results.size} atlas group(s) (#{total_sprites} sprite(s), #{total_pages} page(s)) in #{opts_cfg.output_dir}"
        end
      else
        result = Atlas::Packer.pack_directory(sources[0], opts_cfg, recursive: recursive)
        if json_output
          stdout.puts result.to_pretty_json
        else
          stdout.puts "Packed #{result.manifest.sprites.size} sprite(s) into #{result.page_paths.size} page(s) in #{opts_cfg.output_dir}"
        end
      end
      0
    end

    private def self.handle_slice(args : Array(String), stdout : IO) : Int32
      out_dir : String? = nil
      slice_opts = Transforms::Slice::SliceOptions.new
      format = Luster::Format::PNG
      quality = 90
      only_layers = [] of String
      exclude_layers = [] of String
      include_hidden = false
      json_output = false
      help_requested = false
      inputs = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata slice <sheet_or_aseprite> -o <output_dir> [options]"
        opts.on("-o PATH", "--output PATH", "Output directory") { |v| out_dir = v }
        opts.on("--tile-width PX", "Cell width in pixels") { |v| slice_opts.tile_width = v.to_i32 }
        opts.on("--tile-height PX", "Cell height in pixels") { |v| slice_opts.tile_height = v.to_i32 }
        opts.on("--columns N", "Number of columns") { |v| slice_opts.columns = v.to_i32 }
        opts.on("--rows N", "Number of rows") { |v| slice_opts.rows = v.to_i32 }
        opts.on("--margin PX", "Outer sheet margin in pixels (default: 0)") { |v| slice_opts.margin = v.to_i32 }
        opts.on("--spacing PX", "Spacing between cells in pixels (default: 0)") { |v| slice_opts.spacing = v.to_i32 }
        opts.on("--prefix NAME", "Frame filename prefix (default: input stem)") { |v| slice_opts.prefix = v }
        opts.on("--keep-empty", "Keep completely transparent frames") { slice_opts.skip_empty = false }
        opts.on("--alpha-threshold VAL", "Alpha threshold for empty-cell skip [0..1]") { |v| slice_opts.alpha_threshold = v.to_f32 }
        opts.on("--layer NAME", "Only composite matching .aseprite layer/group (repeatable)") { |v| only_layers << v }
        opts.on("--exclude-layer NAME", "Exclude matching .aseprite layer/group (repeatable)") { |v| exclude_layers << v }
        opts.on("--include-hidden", "Include hidden/reference .aseprite layers") { include_hidden = true }
        opts.on("--format FMT", "Output format: png, webp, jpg, or tga (default: png)") { |v| format = Strata.parse_output_format(v) }
        opts.on("--quality Q", "Encoder quality [1..100]") { |v| quality = v.to_i32 }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| inputs.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata slice requires exactly one input spritesheet") unless inputs.size == 1
      dest = out_dir
      raise ValidationError.new("strata slice requires -o / --output") unless dest

      written = Transforms::Slice.slice_file(
        inputs[0],
        dest,
        slice_opts,
        format: format,
        quality: quality,
        only_layers: (only_layers.empty? ? nil : only_layers),
        exclude_layers: (exclude_layers.empty? ? nil : exclude_layers),
        include_hidden: include_hidden
      )
      if json_output
        stdout.puts({"input_path" => inputs[0], "output_dir" => File.expand_path(dest), "frames" => written}.to_pretty_json)
      else
        stdout.puts "Sliced #{written.size} frame(s) from #{inputs[0]} -> #{dest}"
      end
      0
    end

    private def self.handle_tileset(args : Array(String), stdout : IO) : Int32
      out_dir : String? = nil
      opts_cfg = Atlas::TileSetOptions.new
      name_set = false
      slice_margin = 0
      slice_spacing = 0
      slice_columns : Int32? = nil
      slice_rows : Int32? = nil
      preserve_layout = true
      recursive = false
      only_layers = [] of String
      exclude_layers = [] of String
      include_hidden = false
      tileset_index : Int32? = nil
      tileset_name : String? = nil
      json_output = false
      help_requested = false
      inputs = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata tileset <sheet_or_dir_or_aseprite> -o <output_dir> [options]"
        opts.on("-o PATH", "--output PATH", "Output directory") { |v| out_dir = v }
        opts.on("--name NAME", "Tileset base name (default: input stem or tileset)") { |v| opts_cfg.name = v; name_set = true }
        opts.on("--tile-width PX", "Tile width in pixels") { |v| opts_cfg.tile_width = v.to_i32 }
        opts.on("--tile-height PX", "Tile height in pixels") { |v| opts_cfg.tile_height = v.to_i32 }
        opts.on("--columns N", "Grid columns (sheet or output grid)") { |v| slice_columns = v.to_i32; opts_cfg.columns = v.to_i32 }
        opts.on("--rows N", "Grid rows when slicing a sheet") { |v| slice_rows = v.to_i32 }
        opts.on("--sheet-margin PX", "Source sheet outer margin in pixels") { |v| slice_margin = v.to_i32 }
        opts.on("--sheet-spacing PX", "Source sheet cell spacing in pixels") { |v| slice_spacing = v.to_i32 }
        opts.on("--compact-grid", "Re-pack non-empty sheet tiles densely instead of preserving layout") { preserve_layout = false }
        opts.on("--keep-empty", "Keep completely transparent tiles") { opts_cfg.skip_empty = false }
        opts.on("--extrude PX", "Per-tile edge extrusion in pixels (default: 2)") { |v| opts_cfg.extrude = v.to_i32 }
        opts.on("--padding PX", "Extra gap between extruded gutters (default: 0)") { |v| opts_cfg.padding = v.to_i32 }
        opts.on("--no-bleed", "Disable alpha-edge RGB bleed") { opts_cfg.bleed = false }
        opts.on("--bleed-radius PX", "Alpha-bleed dilation radius in pixels (default: 4)") { |v| opts_cfg.bleed_radius = v.to_i32 }
        opts.on("--alpha-threshold VAL", "Alpha threshold for empty skip & bleed [0..1]") { |v| opts_cfg.alpha_threshold = v.to_f32 }
        opts.on("--pot", "Snap tileset texture dimensions up to power-of-two") { opts_cfg.pot = true }
        opts.on("--format FMT", "Output image format: png, webp, jpg, or tga (default: png)") { |v| opts_cfg.format = Strata.parse_output_format(v) }
        opts.on("--quality Q", "Encoder quality [1..100]") { |v| opts_cfg.quality = v.to_i32 }
        opts.on("--quantize N", "Quantize PNG output to <= N palette colors [2..256]") { |v| opts_cfg.quantize_colors = v.to_i32 }
        opts.on("--no-dither", "Disable Floyd-Steinberg dithering when quantizing PNG") { opts_cfg.dither = false }
        opts.on("--res-root PATH", "Godot 4 res:// root for .tres emission") { |v| opts_cfg.res_root = v }
        opts.on("--godot-tileset", "Emit or merge Godot 4 TileSet .tres (<name>.tres)") { opts_cfg.emit_godot_tileset = true }
        opts.on("--godot-atlas-source", "Emit or merge Godot 4 TileSetAtlasSource .tres (<name>_source.tres)") { opts_cfg.emit_godot_atlas_source = true }
        opts.on("--overwrite-tres", "Overwrite existing .tres instead of non-destructive merge") { opts_cfg.merge_existing = false }
        opts.on("--prune-removed-tiles", "Remove missing tile coords when merging existing .tres") { opts_cfg.prune_removed_tiles = true }
        opts.on("--debug-overlay", "Write <name>_debug.png tile & gutter overlay") { opts_cfg.debug_overlay = true }
        opts.on("--no-json", "Disable JSON manifest output") { opts_cfg.emit_json = false }
        opts.on("--recursive", "Recurse into subdirectories when input is a directory") { recursive = true }
        opts.on("--layer NAME", "Only composite matching .aseprite layer/group (repeatable)") { |v| only_layers << v }
        opts.on("--exclude-layer NAME", "Exclude matching .aseprite layer/group (repeatable)") { |v| exclude_layers << v }
        opts.on("--include-hidden", "Include hidden/reference .aseprite layers") { include_hidden = true }
        opts.on("--tileset-index N", "Embedded .aseprite tileset index/ID to extract") { |v| tileset_index = v.to_i32 }
        opts.on("--tileset-name NAME", "Embedded .aseprite tileset name to extract") { |v| tileset_name = v }
        opts.on("-j N", "--jobs N", "Worker threads for parallel tile prep") { |v| opts_cfg.jobs = v.to_i32 }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| inputs.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata tileset requires exactly one input sheet or directory") unless inputs.size == 1
      dest = out_dir
      raise ValidationError.new("strata tileset requires -o / --output") unless dest
      opts_cfg.output_dir = dest

      result = if File.directory?(inputs[0])
                 opts_cfg.name = File.basename(File.expand_path(inputs[0])) unless name_set
                 Atlas::TileSet.pack_directory(inputs[0], opts_cfg, recursive: recursive)
               else
                 opts_cfg.name = File.basename(inputs[0], File.extname(inputs[0])) unless name_set
                 if Codec::Aseprite.aseprite_file?(inputs[0])
                   Atlas::TileSet.pack_aseprite(
                     inputs[0],
                     opts_cfg,
                     tileset_index: tileset_index,
                     tileset_name: tileset_name,
                     only_layers: (only_layers.empty? ? nil : only_layers),
                     exclude_layers: (exclude_layers.empty? ? nil : exclude_layers),
                     include_hidden: include_hidden,
                     slice_margin: slice_margin,
                     slice_spacing: slice_spacing,
                     slice_columns: slice_columns,
                     slice_rows: slice_rows,
                     preserve_layout: preserve_layout
                   )
                 else
                   Atlas::TileSet.pack_sheet(
                     inputs[0],
                     opts_cfg,
                     slice_margin: slice_margin,
                     slice_spacing: slice_spacing,
                     slice_columns: slice_columns,
                     slice_rows: slice_rows,
                     preserve_layout: preserve_layout
                   )
                 end
               end

      if json_output
        stdout.puts result.to_pretty_json
      else
        stdout.puts "Cooked tileset #{result.manifest.name} (#{result.manifest.tiles.size} tile(s), #{result.manifest.width}x#{result.manifest.height}) -> #{result.image_path}"
      end
      0
    end

    private def self.handle_check(args : Array(String), stdout : IO) : Int32
      cfg = Checker::Config.new
      json_output = false
      help_requested = false
      paths = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata check <paths...> [options]"
        opts.on("--max-width PX", "Maximum width") { |v| cfg.max_width = v.to_i32 }
        opts.on("--max-height PX", "Maximum height") { |v| cfg.max_height = v.to_i32 }
        opts.on("--min-width PX", "Minimum width") { |v| cfg.min_width = v.to_i32 }
        opts.on("--min-height PX", "Minimum height") { |v| cfg.min_height = v.to_i32 }
        opts.on("--max-size PX", "Maximum width or height") { |v| cfg.max_size = v.to_i32 }
        opts.on("--max-file-size BYTES", "Maximum disk size in bytes") { |v| cfg.max_file_size = v.to_i64 }
        opts.on("--max-ram BYTES", "Maximum uncompressed RGBA RAM in bytes") { |v| cfg.max_ram_bytes = v.to_i64 }
        opts.on("--require-pot", "Require power-of-two dimensions") { cfg.require_pot = true }
        opts.on("--require-even", "Require even width and height") { cfg.require_even_dimensions = true }
        opts.on("--max-transparent-ratio RATIO", "Maximum transparent pixel ratio [0..1]") { |v| cfg.max_transparent_ratio = v.to_f64 }
        opts.on("--max-wasted-margin RATIO", "Maximum wasted trim margin ratio [0..1]") { |v| cfg.max_wasted_margin_ratio = v.to_f64 }
        opts.on("--forbid-unused-alpha", "Warn if alpha channel is completely opaque") { cfg.forbid_unused_alpha = true }
        opts.on("--forbid-fully-transparent", "Error if image is completely transparent") { cfg.forbid_fully_transparent = true }
        opts.on("--forbid-semitransparent", "Warn if image has semitransparent (0 < a < 1) pixels") { cfg.forbid_semitransparent = true }
        opts.on("--require-lossless", "Warn if Godot .import uses lossy/VRAM compression") { cfg.require_lossless = true }
        opts.on("--max-pages N", "Maximum page count when checking an atlas manifest JSON") { |v| cfg.max_pages = v.to_i32 }
        opts.on("--min-fill-ratio RATIO", "Minimum atlas page fill ratio [0..1]") { |v| cfg.min_fill_ratio = v.to_f64 }
        opts.on("--is-atlas", "Treat audited images as atlas pages (escalates size_limit downscale to error)") { cfg.is_atlas = true }
        opts.on("--expect-premultiplied", "Audit Godot .import process/premult_alpha=true") { cfg.expect_premultiplied = true }
        opts.on("--target NAME", "Target engine (godot4 or generic)") { |v| cfg.target = Strata.parse_target(v) }
        opts.on("--strict", "Treat warnings as errors") { cfg.strict = true }
        opts.on("-j N", "--jobs N", "Worker threads for parallel checking") { |v| cfg.jobs = v.to_i32 }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| paths.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata check requires at least one path") if paths.empty?

      report = Checker.run(paths, cfg)
      if json_output
        stdout.puts report.to_pretty_json
      else
        status = report.passed? ? "PASSED" : "FAILED"
        stdout.puts "Strata check #{status}: #{report.files_checked} file(s), #{report.error_count} error(s), #{report.warning_count} warning(s)"
        report.issues.each do |issue|
          stdout.puts "  [#{issue.severity.label}] #{issue.rule} (#{issue.path}): #{issue.message}"
        end
      end

      report.passed? ? 0 : 2
    end
  end
end
