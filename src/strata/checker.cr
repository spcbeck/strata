require "json"
require "luster"
require "./geometry"
require "./transforms/trim"
require "./godot/import_auditor"

module Strata
  module Checker
    struct Issue
      include JSON::Serializable

      getter path : String
      getter rule : String
      getter severity : String
      getter message : String

      def initialize(
        @path : String,
        @rule : String,
        @severity : String,
        @message : String,
      )
      end
    end

    struct Config
      property max_width : Int32?
      property max_height : Int32?
      property max_size : Int32?
      property max_file_size : Int64?
      property max_ram_bytes : Int64?
      property? require_pot : Bool
      property max_transparent_ratio : Float64?
      property max_wasted_margin_ratio : Float64?
      property? forbid_unused_alpha : Bool
      property? require_lossless : Bool
      property target : String?
      property? strict : Bool

      def initialize(
        @max_width : Int32? = nil,
        @max_height : Int32? = nil,
        @max_size : Int32? = nil,
        @max_file_size : Int64? = nil,
        @max_ram_bytes : Int64? = nil,
        @require_pot : Bool = false,
        @max_transparent_ratio : Float64? = nil,
        @max_wasted_margin_ratio : Float64? = nil,
        @forbid_unused_alpha : Bool = false,
        @require_lossless : Bool = false,
        @target : String? = nil,
        @strict : Bool = false,
      )
      end

      def needs_pixel_decode? : Bool
        !@max_transparent_ratio.nil? ||
          !@max_wasted_margin_ratio.nil? ||
          @forbid_unused_alpha ||
          @target == "godot4"
      end
    end

    struct Report
      include JSON::Serializable

      getter files_checked : Int32
      getter error_count : Int32
      getter warning_count : Int32
      getter? passed : Bool
      getter issues : Array(Issue)

      def initialize(
        @files_checked : Int32,
        @error_count : Int32,
        @warning_count : Int32,
        @passed : Bool,
        @issues : Array(Issue),
      )
      end
    end

    IMAGE_EXTS = Set{".png", ".webp", ".jpg", ".jpeg", ".tga"}

    def self.run(paths : Array(String), config : Config = Config.new) : Report
      files = collect_images(paths)
      issues = [] of Issue

      files.each do |path|
        check_file(path, config, issues)
      end

      error_count = issues.count { |issue| issue.severity == "error" }
      warning_count = issues.count { |issue| issue.severity == "warning" }
      passed = error_count == 0 && (!config.strict? || warning_count == 0)

      Report.new(
        files_checked: files.size,
        error_count: error_count,
        warning_count: warning_count,
        passed: passed,
        issues: issues
      )
    end

    private def self.check_file(path : String, config : Config, issues : Array(Issue)) : Nil
      info = Luster.inspect_file(path)
      ram_bytes = info.width.to_i64 * info.height.to_i64 * 4_i64

      if mw = config.max_width
        if info.width > mw
          issues << Issue.new(path, "strata.max_width", "error", "Width #{info.width}px exceeds max #{mw}px")
        end
      end

      if mh = config.max_height
        if info.height > mh
          issues << Issue.new(path, "strata.max_height", "error", "Height #{info.height}px exceeds max #{mh}px")
        end
      end

      if ms = config.max_size
        if info.width > ms || info.height > ms
          issues << Issue.new(path, "strata.max_size", "error", "Dimensions #{info.width}x#{info.height} exceed max_size #{ms}px")
        end
      end

      if max_fs = config.max_file_size
        if info.file_size > max_fs
          issues << Issue.new(path, "strata.max_file_size", "error", "Disk size #{info.file_size} bytes exceeds max #{max_fs} bytes")
        end
      end

      if max_ram = config.max_ram_bytes
        if ram_bytes > max_ram
          issues << Issue.new(path, "strata.max_ram", "error", "Uncompressed RGBA RAM #{ram_bytes} bytes exceeds max #{max_ram} bytes")
        end
      end

      if config.require_pot? && !info.power_of_two?
        issues << Issue.new(path, "strata.require_pot", "error", "Dimensions #{info.width}x#{info.height} are not power-of-two")
      end

      uses_transparency = info.has_alpha?
      if config.needs_pixel_decode?
        img = Luster.read(path, color_space: Luster::ColorSpace::SRGB)
        metrics = Transforms::Trim.analyze(img, file_size: info.file_size, has_alpha_channel: info.has_alpha?)
        uses_transparency = metrics.uses_transparency?

        if max_tr = config.max_transparent_ratio
          if metrics.transparent_ratio > max_tr
            issues << Issue.new(path, "strata.max_transparent_ratio", "warning", "Transparent pixel ratio #{metrics.transparent_ratio.round(3)} exceeds #{max_tr}")
          end
        end

        if max_wm = config.max_wasted_margin_ratio
          if metrics.wasted_margin_ratio > max_wm
            issues << Issue.new(path, "strata.max_wasted_margin_ratio", "warning", "Wasted trim margin ratio #{metrics.wasted_margin_ratio.round(3)} exceeds #{max_wm}")
          end
        end

        if config.forbid_unused_alpha? && info.has_alpha? && !metrics.uses_transparency?
          issues << Issue.new(path, "strata.unused_alpha", "warning", "Image has an alpha channel but all pixels are opaque")
        end
      end

      if config.target == "godot4"
        issues.concat(Godot::ImportAuditor.audit(path, uses_transparency, require_lossless: config.require_lossless?))
      end
    rescue ex : Luster::Error | Strata::Error
      issues << Issue.new(path, "strata.decode_error", "error", ex.message || "Failed to inspect 2D image")
    end

    private def self.collect_images(paths : Array(String)) : Array(String)
      files = [] of String
      paths.each do |path|
        if File.directory?(path)
          walk_images(path, files)
        elsif File.file?(path)
          files << path
        else
          raise ValidationError.new("Path does not exist: #{path}")
        end
      end
      files.uniq!.sort!
      files
    end

    private def self.walk_images(dir : String, out_files : Array(String)) : Nil
      Dir.children(dir).sort!.each do |entry|
        next if entry.starts_with?('.')
        full = File.join(dir, entry)
        next if File.symlink?(full)
        if File.directory?(full)
          walk_images(full, out_files)
        elsif File.file?(full) && IMAGE_EXTS.includes?(File.extname(entry).downcase)
          out_files << full
        end
      end
    end
  end
end
