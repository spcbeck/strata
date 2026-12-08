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
      when "check"   then handle_check(rest, stdout)
      else
        stderr.puts "Unknown command '#{cmd}'. Run 'strata --help' for usage."
        1
      end
    rescue ex : Strata::Error | Luster::Error | OptionParser::Exception
      stderr.puts "Error: #{ex.message}"
      1
    end

    private def self.print_help(io : IO) : Nil
      io.puts <<-HELP
        strata #{Strata::VERSION} — 2D sprite, UI art & MaxRects atlas pipeline

        Commands:
          inspect   Analyze sprite dimensions, transparency, and trim margins
          cook      Process 2D sprite/UI textures (trim, resize, bleed, POT, PNG/WebP)
          pack      Pack sprites into MaxRects atlas pages + JSON / Godot 4 .tres
          check     Audit 2D sprite budgets and Godot 4 2D .import sidecars
        HELP
    end

    private def self.handle_inspect(args : Array(String), stdout : IO) : Int32
      json_output = false
      help_requested = false
      paths = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata inspect <file...> [--json]"
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| paths.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata inspect requires at least one file path") if paths.empty?

      reports = paths.map { |path| Strata.analyze_file(path) }
      if json_output
        stdout.puts(reports.size == 1 ? reports[0].to_pretty_json : reports.to_pretty_json)
      else
        paths.each_with_index do |path, idx|
          m = reports[idx]
          stdout.puts "#{path}: #{m.width}x#{m.height} (#{m.file_size} B disk, #{m.ram_bytes} B RAM, alpha=#{m.uses_transparency?}, wasted_margin=#{(m.wasted_margin_ratio * 100.0).round(1)}%)"
        end
      end
      0
    end

    private def self.handle_cook(args : Array(String), stdout : IO) : Int32
      out_path : String? = nil
      opts_cfg = CookOptions.new
      json_output = false
      help_requested = false
      inputs = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata cook <input> -o <output> [options]"
        opts.on("-o PATH", "--output PATH", "Output file path") { |v| out_path = v }
        opts.on("--format FMT", "Output format: png or webp") { |v| opts_cfg.format = Luster::Format.parse(v) }
        opts.on("--quality Q", "Encoder quality [1..100]") { |v| opts_cfg.quality = v.to_i32 }
        opts.on("--max-size PX", "Maximum width/height") { |v| opts_cfg.max_size = v.to_i32 }
        opts.on("--width PX", "Target width") { |v| opts_cfg.width = v.to_i32 }
        opts.on("--height PX", "Target height") { |v| opts_cfg.height = v.to_i32 }
        opts.on("--filter NAME", "Filter: lanczos, bicubic, bilinear, box, nearest") { |v| opts_cfg.filter = v }
        opts.on("--trim", "Trim transparent outer margins") { opts_cfg.trim = true }
        opts.on("--bleed", "Apply alpha-edge RGB bleed") { opts_cfg.bleed = true }
        opts.on("--pot", "Snap dimensions up to power-of-two") { opts_cfg.pot = true }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| inputs.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata cook requires exactly one input file") unless inputs.size == 1
      dest = out_path
      raise ValidationError.new("strata cook requires -o / --output") unless dest

      result = Cooker.cook_file(inputs[0], dest, opts_cfg)
      if json_output
        stdout.puts result.to_pretty_json
      else
        stdout.puts "Cooked #{result.input_path} -> #{result.output_path} (#{result.metrics.width}x#{result.metrics.height}, #{result.metrics.file_size} B)"
      end
      0
    end

    private def self.handle_pack(args : Array(String), stdout : IO) : Int32
      out_dir : String? = nil
      opts_cfg = Atlas::PackOptions.new
      recursive = true
      json_output = false
      help_requested = false
      sources = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: strata pack <source_dir> -o <output_dir> [options]"
        opts.on("-o PATH", "--output PATH", "Output directory") { |v| out_dir = v }
        opts.on("--name NAME", "Atlas base name (default: atlas)") { |v| opts_cfg.name = v }
        opts.on("--max-width PX", "Max page width (default: 2048)") { |v| opts_cfg.max_width = v.to_i32 }
        opts.on("--max-height PX", "Max page height (default: 2048)") { |v| opts_cfg.max_height = v.to_i32 }
        opts.on("--padding PX", "Padding between sprites (default: 2)") { |v| opts_cfg.padding = v.to_i32 }
        opts.on("--extrude PX", "Edge pixel extrusion (default: 1)") { |v| opts_cfg.extrude = v.to_i32 }
        opts.on("--trim", "Trim transparent outer margins") { opts_cfg.trim = true }
        opts.on("--no-trim", "Disable trimming") { opts_cfg.trim = false }
        opts.on("--bleed", "Apply alpha-edge RGB bleed") { opts_cfg.bleed = true }
        opts.on("--pot", "Snap page dimensions up to power-of-two") { opts_cfg.pot = true }
        opts.on("--format FMT", "Page image format (default: png)") { |v| opts_cfg.format = Luster::Format.parse(v) }
        opts.on("--res-root PATH", "Godot 4 res:// root for .tres emission") { |v| opts_cfg.res_root = v }
        opts.on("--godot-atlas", "Emit per-sprite Godot 4 AtlasTexture .tres") { opts_cfg.emit_godot_atlas = true }
        opts.on("--godot-frames", "Emit Godot 4 SpriteFrames .tres") { opts_cfg.emit_godot_sprite_frames = true }
        opts.on("--fps FPS", "SpriteFrames FPS (default: 12)") { |v| opts_cfg.fps = v.to_f64 }
        opts.on("--flat", "Non-recursive source directory scan") { recursive = false }
        opts.on("--json", "Emit JSON output") { json_output = true }
        opts.on("-h", "--help", "Show help") { help_requested = true; stdout.puts opts }
        opts.unknown_args { |unknown| sources.concat(unknown) }
      end
      parser.parse(args)
      return 0 if help_requested
      raise ValidationError.new("strata pack requires exactly one source directory") unless sources.size == 1
      dest = out_dir
      raise ValidationError.new("strata pack requires -o / --output") unless dest
      opts_cfg.output_dir = dest

      result = Atlas::Packer.pack_directory(sources[0], opts_cfg, recursive: recursive)
      if json_output
        stdout.puts result.to_pretty_json
      else
        stdout.puts "Packed #{result.manifest.sprites.size} sprite(s) into #{result.page_paths.size} page(s) in #{opts_cfg.output_dir}"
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
        opts.on("--max-size PX", "Maximum width or height") { |v| cfg.max_size = v.to_i32 }
        opts.on("--max-file-size BYTES", "Maximum disk size in bytes") { |v| cfg.max_file_size = v.to_i64 }
        opts.on("--max-ram BYTES", "Maximum uncompressed RGBA RAM in bytes") { |v| cfg.max_ram_bytes = v.to_i64 }
        opts.on("--require-pot", "Require power-of-two dimensions") { cfg.require_pot = true }
        opts.on("--max-wasted-margin RATIO", "Maximum wasted trim margin ratio [0..1]") { |v| cfg.max_wasted_margin_ratio = v.to_f64 }
        opts.on("--forbid-unused-alpha", "Warn if alpha channel is completely opaque") { cfg.forbid_unused_alpha = true }
        opts.on("--require-lossless", "Warn if Godot .import uses lossy/VRAM compression") { cfg.require_lossless = true }
        opts.on("--target NAME", "Target engine (e.g. godot4)") { |v| cfg.target = v }
        opts.on("--strict", "Treat warnings as errors") { cfg.strict = true }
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
          stdout.puts "  [#{issue.severity}] #{issue.rule} (#{issue.path}): #{issue.message}"
        end
      end

      report.passed? ? 0 : 2
    end
  end
end
