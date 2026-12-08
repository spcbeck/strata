require "json"
require "luster"
require "./geometry"
require "./parallel"
require "./transforms/trim"
require "./godot/import_auditor"

module Strata
  module Checker
    struct Issue
      include JSON::Serializable

      getter path : String
      getter rule : String
      getter severity : Severity
      getter message : String

      def initialize(
        @path : String,
        @rule : String,
        severity : Severity | String,
        @message : String,
      )
        @severity = severity.is_a?(Severity) ? severity : Severity.parse(severity)
      end
    end

    struct Config
      property max_width : Int32?
      property max_height : Int32?
      property min_width : Int32?
      property min_height : Int32?
      property max_size : Int32?
      property max_file_size : Int64?
      property max_ram_bytes : Int64?
      property? require_pot : Bool
      property? require_even_dimensions : Bool
      property max_transparent_ratio : Float64?
      property max_wasted_margin_ratio : Float64?
      property? forbid_unused_alpha : Bool
      property? forbid_fully_transparent : Bool
      property? forbid_semitransparent : Bool
      property? require_lossless : Bool
      property max_pages : Int32?
      property min_fill_ratio : Float64?
      property target : Target?
      property? strict : Bool
      property? is_atlas : Bool
      property expect_premultiplied : Bool?
      property jobs : Int32

      def initialize(
        @max_width : Int32? = nil,
        @max_height : Int32? = nil,
        @min_width : Int32? = nil,
        @min_height : Int32? = nil,
        @max_size : Int32? = nil,
        @max_file_size : Int64? = nil,
        @max_ram_bytes : Int64? = nil,
        @require_pot : Bool = false,
        @require_even_dimensions : Bool = false,
        @max_transparent_ratio : Float64? = nil,
        @max_wasted_margin_ratio : Float64? = nil,
        @forbid_unused_alpha : Bool = false,
        @forbid_fully_transparent : Bool = false,
        @forbid_semitransparent : Bool = false,
        @require_lossless : Bool = false,
        @max_pages : Int32? = nil,
        @min_fill_ratio : Float64? = nil,
        target : (Target | String)? = nil,
        @strict : Bool = false,
        @is_atlas : Bool = false,
        @expect_premultiplied : Bool? = nil,
        @jobs : Int32 = Parallel.default_jobs,
      )
        @target = Strata.parse_target(target)
      end

      def target=(value : String?) : Target?
        @target = Strata.parse_target(value)
      end

      def needs_pixel_decode? : Bool
        !@max_transparent_ratio.nil? ||
          !@max_wasted_margin_ratio.nil? ||
          @forbid_unused_alpha ||
          @forbid_fully_transparent ||
          @forbid_semitransparent ||
          @target == Target::Godot4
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
      if paths.size == 1 && File.file?(paths[0]) && File.extname(paths[0]).downcase == ".json"
        return check_atlas_manifest(paths[0], config)
      end

      files = collect_images(paths)
      per_file_issues = Parallel.map(files, jobs: config.jobs) do |path|
        check_file(path, config)
      end
      issues = [] of Issue
      per_file_issues.each { |file_issues| issues.concat(file_issues) }

      build_report(files.size, issues, config)
    end

    def self.check_atlas_manifest(manifest_path : String, config : Config = Config.new) : Report
      issues = [] of Issue
      manifest = Atlas::Packer.read_manifest(manifest_path)
      unless manifest
        issues << Issue.new(manifest_path, "strata.manifest_invalid", Severity::Error, "Invalid or unreadable atlas manifest '#{manifest_path}'")
        return build_report(0, issues, config)
      end

      if max_pages = config.max_pages
        if manifest.pages.size > max_pages
          issues << Issue.new(manifest_path, "strata.max_pages", Severity::Error, "Atlas page count #{manifest.pages.size} exceeds max_pages #{max_pages}")
        end
      end

      manifest_dir = File.dirname(File.expand_path(manifest_path))
      pages_by_index = {} of Int32 => Atlas::PageInfo
      existing_pages = [] of String

      manifest.pages.each do |page|
        pages_by_index[page.index] = page
        resolved_page = File.expand_path(page.path, manifest_dir)
        if File.file?(resolved_page)
          existing_pages << resolved_page
        else
          issues << Issue.new(resolved_page, "strata.missing_atlas_page", Severity::Error, "Atlas manifest references missing page file '#{page.path}'")
        end

        if min_fill = config.min_fill_ratio
          effective_fill = if page.fill_ratio > 0.0
                             page.fill_ratio
                           else
                             page_area = page.width.to_i64 * page.height.to_i64
                             if page_area > 0
                               unique_area = manifest.sprites
                                 .select { |entry| entry.page == page.index && entry.alias_of.nil? }
                                 .sum(&.region.area)
                               unique_area.to_f64 / page_area.to_f64
                             else
                               0.0
                             end
                           end
          if effective_fill < min_fill
            issues << Issue.new(
              resolved_page,
              "strata.min_fill_ratio",
              Severity::Warning,
              "Atlas page #{page.index} fill ratio #{effective_fill.round(4)} is below min_fill_ratio #{min_fill}"
            )
          end
        end
      end

      manifest.sprites.each do |entry|
        page = pages_by_index[entry.page]?
        if page.nil? || entry.region.x < 0 || entry.region.y < 0 || entry.region.right > page.width || entry.region.bottom > page.height
          issues << Issue.new(
            manifest_path,
            "strata.sprite_out_of_bounds",
            Severity::Error,
            "Sprite '#{entry.name}' region #{entry.region.x},#{entry.region.y} #{entry.region.w}x#{entry.region.h} is out of bounds for page #{entry.page}"
          )
        end
      end

      unless existing_pages.empty?
        page_cfg = config
        page_cfg.is_atlas = true
        page_report = run(existing_pages, page_cfg)
        issues.concat(page_report.issues)
      end

      build_report(existing_pages.size, issues, config)
    end

    private def self.build_report(files_checked : Int32, issues : Array(Issue), config : Config) : Report
      error_count = issues.count(&.severity.error?)
      warning_count = issues.count(&.severity.warning?)
      passed = error_count == 0 && (!config.strict? || warning_count == 0)

      Report.new(
        files_checked: files_checked,
        error_count: error_count,
        warning_count: warning_count,
        passed: passed,
        issues: issues
      )
    end

    private def self.check_file(path : String, config : Config) : Array(Issue)
      issues = [] of Issue
      begin
        info = Luster.inspect_file(path)
        ram_bytes = info.width.to_i64 * info.height.to_i64 * 4_i64

        if mw = config.max_width
          if info.width > mw
            issues << Issue.new(path, "strata.max_width", Severity::Error, "Width #{info.width}px exceeds max #{mw}px")
          end
        end

        if mh = config.max_height
          if info.height > mh
            issues << Issue.new(path, "strata.max_height", Severity::Error, "Height #{info.height}px exceeds max #{mh}px")
          end
        end

        if min_w = config.min_width
          if info.width < min_w
            issues << Issue.new(path, "strata.min_width", Severity::Error, "Width #{info.width}px is below min #{min_w}px")
          end
        end

        if min_h = config.min_height
          if info.height < min_h
            issues << Issue.new(path, "strata.min_height", Severity::Error, "Height #{info.height}px is below min #{min_h}px")
          end
        end

        if ms = config.max_size
          if info.width > ms || info.height > ms
            issues << Issue.new(path, "strata.max_size", Severity::Error, "Dimensions #{info.width}x#{info.height} exceed max_size #{ms}px")
          end
        end

        if max_fs = config.max_file_size
          if info.file_size > max_fs
            issues << Issue.new(path, "strata.max_file_size", Severity::Error, "Disk size #{info.file_size} bytes exceeds max #{max_fs} bytes")
          end
        end

        if max_ram = config.max_ram_bytes
          if ram_bytes > max_ram
            issues << Issue.new(path, "strata.max_ram", Severity::Error, "Uncompressed RGBA RAM #{ram_bytes} bytes exceeds max #{max_ram} bytes")
          end
        end

        if config.require_pot? && !info.power_of_two?
          issues << Issue.new(path, "strata.require_pot", Severity::Error, "Dimensions #{info.width}x#{info.height} are not power-of-two")
        end

        if config.require_even_dimensions? && (info.width.odd? || info.height.odd?)
          issues << Issue.new(path, "strata.require_even_dimensions", Severity::Error, "Dimensions #{info.width}x#{info.height} are not even")
        end

        needs_metrics = !config.max_transparent_ratio.nil? ||
                        !config.max_wasted_margin_ratio.nil? ||
                        config.forbid_unused_alpha? ||
                        config.forbid_fully_transparent? ||
                        config.forbid_semitransparent?
        needs_import_audit = config.target == Target::Godot4 && File.file?("#{path}.import")
        skip_decode = info.format.jpeg? && !needs_metrics

        uses_transparency = info.format.jpeg? ? false : info.has_alpha?
        if !skip_decode && (needs_metrics || needs_import_audit)
          img = Luster.read(path, color_space: Luster::ColorSpace::SRGB)
          metrics = Transforms::Trim.analyze(img, file_size: info.file_size, has_alpha_channel: info.has_alpha?)
          uses_transparency = metrics.uses_transparency?

          if max_tr = config.max_transparent_ratio
            if metrics.transparent_ratio > max_tr
              issues << Issue.new(path, "strata.max_transparent_ratio", Severity::Warning, "Transparent pixel ratio #{metrics.transparent_ratio.round(3)} exceeds #{max_tr}")
            end
          end

          if max_wm = config.max_wasted_margin_ratio
            if metrics.wasted_margin_ratio > max_wm
              issues << Issue.new(path, "strata.max_wasted_margin_ratio", Severity::Warning, "Wasted trim margin ratio #{metrics.wasted_margin_ratio.round(3)} exceeds #{max_wm}")
            end
          end

          if config.forbid_unused_alpha? && info.has_alpha? && !metrics.uses_transparency?
            issues << Issue.new(path, "strata.unused_alpha", Severity::Warning, "Image has an alpha channel but all pixels are opaque")
          end

          if config.forbid_fully_transparent? && metrics.total_pixels > 0 && metrics.transparent_pixels == metrics.total_pixels
            issues << Issue.new(path, "strata.fully_transparent", Severity::Error, "Image is completely transparent")
          end

          if config.forbid_semitransparent? && metrics.semitransparent_pixels > 0
            issues << Issue.new(path, "strata.semitransparent_pixels", Severity::Warning, "Image contains #{metrics.semitransparent_pixels} semitransparent pixel(s)")
          end
        end

        if needs_import_audit
          issues.concat(
            Godot::ImportAuditor.audit(
              path,
              uses_transparency,
              require_lossless: config.require_lossless?,
              width: info.width,
              height: info.height,
              is_atlas: config.is_atlas?,
              expect_premultiplied: config.expect_premultiplied
            )
          )
        end
      rescue ex : Luster::Error | Strata::Error
        issues << Issue.new(path, "strata.decode_error", Severity::Error, ex.message || "Failed to inspect 2D image")
      end
      issues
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
