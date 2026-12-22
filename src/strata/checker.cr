require "json"
require "yaml"
require "luster"
require "./geometry"
require "./codec/palette"
require "./util"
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

    struct AspectRatio
      getter width : Float64
      getter height : Float64
      getter label : String

      def initialize(@width : Float64, @height : Float64, @label : String)
      end

      def ratio : Float64
        @width / @height
      end

      def self.parse(raw : String) : AspectRatio
        trimmed = raw.strip
        parts = trimmed.split(':')
        raise ValidationError.new("Invalid aspect ratio '#{raw}' (expected W:H, e.g. 4:3 or 1:1)") unless parts.size == 2
        w = parts[0].strip.to_f64
        h = parts[1].strip.to_f64
        if !w.finite? || !h.finite? || w <= 0.0 || h <= 0.0
          raise ValidationError.new("Aspect ratio components must be positive numbers (got '#{raw}')")
        end
        new(w, h, "#{parts[0].strip}:#{parts[1].strip}")
      rescue ex : ArgumentError
        raise ValidationError.new("Invalid aspect ratio '#{raw}': #{ex.message}")
      end
    end

    struct ExactSize
      getter width : Int32
      getter height : Int32

      def initialize(@width : Int32, @height : Int32)
        raise ValidationError.new("Exact size dimensions must be positive (got #{@width}x#{@height})") if @width <= 0 || @height <= 0
      end

      def label : String
        "#{@width}x#{@height}"
      end

      def self.parse(raw : String) : ExactSize
        parts = raw.strip.downcase.split('x')
        raise ValidationError.new("Invalid exact size '#{raw}' (expected WxH, e.g. 256x192)") unless parts.size == 2
        w = parts[0].strip.to_i32
        h = parts[1].strip.to_i32
        new(w, h)
      rescue ex : ArgumentError
        raise ValidationError.new("Invalid exact size '#{raw}': #{ex.message}")
      end
    end

    # :nodoc:
    macro define_rule_override_properties
      property max_width : Int32? = nil
      property max_height : Int32? = nil
      property min_width : Int32? = nil
      property min_height : Int32? = nil
      property max_size : Int32? = nil
      property exact_size : String? = nil
      property aspect_ratio : String? = nil
      property aspect_tol : Float64? = nil
      property max_file_size : Int64? = nil
      property max_ram_bytes : Int64? = nil
      property require_pot : Bool? = nil
      property require_even_dimensions : Bool? = nil
      property max_transparent_ratio : Float64? = nil
      property max_wasted_margin_ratio : Float64? = nil
      property forbid_unused_alpha : Bool? = nil
      property forbid_fully_transparent : Bool? = nil
      property forbid_semitransparent : Bool? = nil
      property require_lossless : Bool? = nil
      property max_pages : Int32? = nil
      property min_fill_ratio : Float64? = nil
      property target : String? = nil
      property strict : Bool? = nil
      property is_atlas : Bool? = nil
      property expect_premultiplied : Bool? = nil
      property palette : String? = nil
      property palette_tolerance : Float64? = nil
      property palette_alpha_threshold : Int32? = nil
      property max_colors : Int32? = nil
    end

    struct RuleOverride
      include JSON::Serializable
      include YAML::Serializable

      Checker.define_rule_override_properties

      def initialize
      end

      def validate! : Nil
        if es = @exact_size
          ExactSize.parse(es)
        end
        if ar = @aspect_ratio
          AspectRatio.parse(ar)
        end
        if tol = @aspect_tol
          raise ValidationError.new("aspect_tol must be finite and >= 0 (got #{tol})") if !tol.finite? || tol < 0.0
        end
        if tgt = @target
          Strata.parse_target(tgt)
        end
        if tol = @palette_tolerance
          raise ValidationError.new("palette_tolerance must be finite and >= 0 (got #{tol})") if !tol.finite? || tol < 0.0
        end
        if thr = @palette_alpha_threshold
          raise ValidationError.new("palette_alpha_threshold must be between 0 and 255 (got #{thr})") if thr < 0 || thr > 255
        end
        if mc = @max_colors
          raise ValidationError.new("max_colors must be >= 1 (got #{mc})") if mc < 1
        end
      end

      def apply_to(config : Config) : Config
        out = config
        if val = @max_width
          out.max_width = val
        end
        if val = @max_height
          out.max_height = val
        end
        if val = @min_width
          out.min_width = val
        end
        if val = @min_height
          out.min_height = val
        end
        if val = @max_size
          out.max_size = val
        end
        if val = @exact_size
          out.exact_size = val
        end
        if val = @aspect_ratio
          out.aspect_ratio = val
        end
        if val = @aspect_tol
          out.aspect_tolerance = val
        end
        if val = @max_file_size
          out.max_file_size = val
        end
        if val = @max_ram_bytes
          out.max_ram_bytes = val
        end
        unless @require_pot.nil?
          out.require_pot = @require_pot == true
        end
        unless @require_even_dimensions.nil?
          out.require_even_dimensions = @require_even_dimensions == true
        end
        if val = @max_transparent_ratio
          out.max_transparent_ratio = val
        end
        if val = @max_wasted_margin_ratio
          out.max_wasted_margin_ratio = val
        end
        unless @forbid_unused_alpha.nil?
          out.forbid_unused_alpha = @forbid_unused_alpha == true
        end
        unless @forbid_fully_transparent.nil?
          out.forbid_fully_transparent = @forbid_fully_transparent == true
        end
        unless @forbid_semitransparent.nil?
          out.forbid_semitransparent = @forbid_semitransparent == true
        end
        unless @require_lossless.nil?
          out.require_lossless = @require_lossless == true
        end
        if val = @max_pages
          out.max_pages = val
        end
        if val = @min_fill_ratio
          out.min_fill_ratio = val
        end
        if val = @target
          out.target = val
        end
        unless @strict.nil?
          out.strict = @strict == true
        end
        unless @is_atlas.nil?
          out.is_atlas = @is_atlas == true
        end
        unless @expect_premultiplied.nil?
          out.expect_premultiplied = @expect_premultiplied
        end
        if val = @palette
          out.palette = val
        end
        if val = @palette_tolerance
          out.palette_tolerance = val
        end
        if val = @palette_alpha_threshold
          out.palette_alpha_threshold = val
        end
        if val = @max_colors
          out.max_colors = val
        end
        out
      end
    end

    struct RuleEntry
      include JSON::Serializable
      include YAML::Serializable

      getter glob : String
      Checker.define_rule_override_properties

      def to_override : RuleOverride
        ovr = RuleOverride.new
        ovr.max_width = @max_width
        ovr.max_height = @max_height
        ovr.min_width = @min_width
        ovr.min_height = @min_height
        ovr.max_size = @max_size
        ovr.exact_size = @exact_size
        ovr.aspect_ratio = @aspect_ratio
        ovr.aspect_tol = @aspect_tol
        ovr.max_file_size = @max_file_size
        ovr.max_ram_bytes = @max_ram_bytes
        ovr.require_pot = @require_pot
        ovr.require_even_dimensions = @require_even_dimensions
        ovr.max_transparent_ratio = @max_transparent_ratio
        ovr.max_wasted_margin_ratio = @max_wasted_margin_ratio
        ovr.forbid_unused_alpha = @forbid_unused_alpha
        ovr.forbid_fully_transparent = @forbid_fully_transparent
        ovr.forbid_semitransparent = @forbid_semitransparent
        ovr.require_lossless = @require_lossless
        ovr.max_pages = @max_pages
        ovr.min_fill_ratio = @min_fill_ratio
        ovr.target = @target
        ovr.strict = @strict
        ovr.is_atlas = @is_atlas
        ovr.expect_premultiplied = @expect_premultiplied
        ovr.palette = @palette
        ovr.palette_tolerance = @palette_tolerance
        ovr.palette_alpha_threshold = @palette_alpha_threshold
        ovr.max_colors = @max_colors
        ovr
      end
    end

    private struct RuleManifestFile
      include JSON::Serializable
      include YAML::Serializable

      getter defaults : RuleOverride? = nil
      getter rules : Array(RuleEntry)? = nil
    end

    class RuleManifest
      record CompiledRule, glob : String, regex : Regex, has_slash : Bool, override : RuleOverride

      getter base_dir : String?
      getter defaults : RuleOverride?
      getter rules : Array(CompiledRule)

      def initialize(
        @defaults : RuleOverride? = nil,
        @rules : Array(CompiledRule) = [] of CompiledRule,
        @base_dir : String? = nil,
      )
      end

      def self.load(path : String) : RuleManifest
        raise ValidationError.new("Check rule config file not found: #{path}") unless File.file?(path)
        raw = File.read(path)
        ext = File.extname(path).downcase
        parsed = if ext == ".yml" || ext == ".yaml"
                   RuleManifestFile.from_yaml(raw)
                 else
                   RuleManifestFile.from_json(raw)
                 end

        manifest_base_dir = File.dirname(File.expand_path(path))
        defaults = parsed.defaults
        if defs = defaults
          if (pal = defs.palette) && !Path[pal].absolute?
            defs.palette = File.expand_path(pal, manifest_base_dir)
          end
          defs.validate!
          defaults = defs
        end

        compiled = (parsed.rules || [] of RuleEntry).map do |entry|
          raise ValidationError.new("Check rule config glob cannot be empty") if entry.glob.strip.empty?
          ovr = entry.to_override
          if (pal = ovr.palette) && !Path[pal].absolute?
            ovr.palette = File.expand_path(pal, manifest_base_dir)
          end
          ovr.validate!
          norm_glob = entry.glob.tr("\\", "/")
          CompiledRule.new(
            glob: norm_glob,
            regex: Util.compile_glob(norm_glob),
            has_slash: norm_glob.includes?('/'),
            override: ovr
          )
        end

        new(
          defaults: defaults,
          rules: compiled,
          base_dir: manifest_base_dir
        )
      rescue ex : ValidationError
        raise ex
      rescue ex : JSON::ParseException | YAML::ParseException | File::Error
        raise ValidationError.new("Failed to parse check rule config '#{path}': #{ex.message}")
      end

      def matching_overrides(file_path : String, root_dir : String? = nil) : Array(RuleOverride)
        return [] of RuleOverride if @rules.empty?

        abs_file = File.expand_path(file_path)
        abs_posix = abs_file.tr("\\", "/")
        base_name = File.basename(abs_posix)

        candidates = [] of String
        if rdir = root_dir
          append_relative_candidate(candidates, abs_file, File.expand_path(rdir))
        end
        if bdir = @base_dir
          append_relative_candidate(candidates, abs_file, bdir)
        end
        append_relative_candidate(candidates, abs_file, Dir.current)
        candidates << abs_posix
        candidates.uniq!

        matched = [] of RuleOverride
        @rules.each do |rule|
          hits = if rule.has_slash
                   candidates.any? { |cand| rule.regex.matches?(cand) }
                 else
                   rule.regex.matches?(base_name) || candidates.any? { |cand| rule.regex.matches?(cand) }
                 end
          matched << rule.override if hits
        end
        matched
      end

      private def append_relative_candidate(candidates : Array(String), abs_file : String, base : String) : Nil
        rel = Path[abs_file].relative_to(base).to_s.tr("\\", "/")
        return if rel == "." || rel == ".." || rel.starts_with?("../")
        candidates << rel
      end
    end

    struct Config
      property max_width : Int32?
      property max_height : Int32?
      property min_width : Int32?
      property min_height : Int32?
      property max_size : Int32?
      property exact_size : ExactSize?
      property aspect_ratio : AspectRatio?
      property aspect_tolerance : Float64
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
      property palette : String?
      property palette_tolerance : Float64
      property palette_alpha_threshold : Int32
      property max_colors : Int32?
      property jobs : Int32
      property rule_manifest : RuleManifest?

      def initialize(
        @max_width : Int32? = nil,
        @max_height : Int32? = nil,
        @min_width : Int32? = nil,
        @min_height : Int32? = nil,
        @max_size : Int32? = nil,
        exact_size : (ExactSize | String)? = nil,
        aspect_ratio : (AspectRatio | String)? = nil,
        @aspect_tolerance : Float64 = 0.01,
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
        @palette : String? = nil,
        @palette_tolerance : Float64 = 0.0,
        @palette_alpha_threshold : Int32 = 128,
        @max_colors : Int32? = nil,
        @jobs : Int32 = Parallel.default_jobs,
        @rule_manifest : RuleManifest? = nil,
      )
        @target = Strata.parse_target(target)
        @exact_size = exact_size.is_a?(ExactSize) ? exact_size : exact_size.try { |raw| ExactSize.parse(raw) }
        @aspect_ratio = aspect_ratio.is_a?(AspectRatio) ? aspect_ratio : aspect_ratio.try { |raw| AspectRatio.parse(raw) }
        if !@aspect_tolerance.finite? || @aspect_tolerance < 0.0
          raise ValidationError.new("aspect_tolerance must be finite and >= 0 (got #{@aspect_tolerance})")
        end
        if !@palette_tolerance.finite? || @palette_tolerance < 0.0
          raise ValidationError.new("palette_tolerance must be finite and >= 0 (got #{@palette_tolerance})")
        end
        if @palette_alpha_threshold < 0 || @palette_alpha_threshold > 255
          raise ValidationError.new("palette_alpha_threshold must be between 0 and 255 (got #{@palette_alpha_threshold})")
        end
        if (mc = @max_colors) && mc < 1
          raise ValidationError.new("max_colors must be >= 1 (got #{mc})")
        end
      end

      def target=(value : String?) : Target?
        @target = Strata.parse_target(value)
      end

      def exact_size=(value : String?) : ExactSize?
        @exact_size = value.try { |raw| ExactSize.parse(raw) }
      end

      def aspect_ratio=(value : String?) : AspectRatio?
        @aspect_ratio = value.try { |raw| AspectRatio.parse(raw) }
      end

      def resolve_for_path(path : String, root_dir : String? = nil) : Config
        manifest = @rule_manifest
        return self unless manifest

        resolved = self
        manifest.matching_overrides(path, root_dir).each do |ovr|
          resolved = ovr.apply_to(resolved)
        end
        resolved
      end

      def needs_pixel_decode? : Bool
        !@max_transparent_ratio.nil? ||
          !@max_wasted_margin_ratio.nil? ||
          @forbid_unused_alpha ||
          @forbid_fully_transparent ||
          @forbid_semitransparent ||
          !@palette.nil? ||
          !@max_colors.nil? ||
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

      files_with_roots = collect_images_with_roots(paths)
      resolved_items = files_with_roots.map do |(path, root_dir)|
        {path, config.resolve_for_path(path, root_dir)}
      end
      palette_cache = {} of String => Codec::Palette
      resolved_items.each do |(_, file_cfg)|
        if pal_path = file_cfg.palette
          abs_pal = File.expand_path(pal_path)
          palette_cache[abs_pal] ||= Codec::Palette.load_file(pal_path)
        end
      end
      per_file_results = Parallel.map(resolved_items, jobs: config.jobs) do |(path, file_cfg)|
        {file_cfg.strict?, check_file(path, file_cfg, palette_cache)}
      end
      issues = [] of Issue
      strict_warning_failed = false
      per_file_results.each do |(file_strict, file_issues)|
        issues.concat(file_issues)
        if file_strict && file_issues.any?(&.severity.warning?)
          strict_warning_failed = true
        end
      end

      build_report(files_with_roots.size, issues, config, strict_warning_failed: strict_warning_failed)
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

    private def self.build_report(
      files_checked : Int32,
      issues : Array(Issue),
      config : Config,
      strict_warning_failed : Bool = false,
    ) : Report
      error_count = issues.count(&.severity.error?)
      warning_count = issues.count(&.severity.warning?)
      passed = error_count == 0 && !strict_warning_failed && (!config.strict? || warning_count == 0)

      Report.new(
        files_checked: files_checked,
        error_count: error_count,
        warning_count: warning_count,
        passed: passed,
        issues: issues
      )
    end

    private def self.check_file(
      path : String,
      config : Config,
      palette_cache : Hash(String, Codec::Palette)? = nil,
    ) : Array(Issue)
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

        if exact = config.exact_size
          if info.width != exact.width || info.height != exact.height
            issues << Issue.new(path, "strata.exact_size", Severity::Error, "Dimensions #{info.width}x#{info.height} do not match required exact size #{exact.label}")
          end
        end

        if ar = config.aspect_ratio
          actual = info.width.to_f64 / info.height.to_f64
          if (actual - ar.ratio).abs > config.aspect_tolerance
            issues << Issue.new(
              path,
              "strata.aspect_ratio",
              Severity::Error,
              "Aspect ratio #{actual.round(4)} (#{info.width}x#{info.height}) deviates from #{ar.label} (#{ar.ratio.round(4)}) by more than #{config.aspect_tolerance}"
            )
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

        needs_palette_check = !config.palette.nil? || !config.max_colors.nil?
        needs_metrics = !config.max_transparent_ratio.nil? ||
                        !config.max_wasted_margin_ratio.nil? ||
                        config.forbid_unused_alpha? ||
                        config.forbid_fully_transparent? ||
                        config.forbid_semitransparent? ||
                        needs_palette_check
        import_path = "#{path}.import"
        parsed_import = if config.target == Target::Godot4 && File.file?(import_path)
                          Godot::ImportAuditor.parse(File.read(import_path))
                        end
        needs_alpha_for_import = !parsed_import.nil? && parsed_import.param("process/fix_alpha_border") == "false"
        skip_decode = info.format.jpeg? && !needs_metrics

        uses_transparency = info.format.jpeg? ? false : info.has_alpha?
        if !skip_decode && (needs_metrics || needs_alpha_for_import)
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

          if needs_palette_check
            check_palette_and_colors(path, img, config, palette_cache, issues)
          end
        end

        if parsed_import
          issues.concat(
            Godot::ImportAuditor.audit(
              path,
              uses_transparency,
              require_lossless: config.require_lossless?,
              width: info.width,
              height: info.height,
              is_atlas: config.is_atlas?,
              expect_premultiplied: config.expect_premultiplied,
              parsed_import: parsed_import
            )
          )
        end
      rescue ex : Luster::Error | Strata::Error
        issues << Issue.new(path, "strata.decode_error", Severity::Error, ex.message || "Failed to inspect 2D image")
      end
      issues
    end

    private def self.check_palette_and_colors(
      path : String,
      img : Luster::Image,
      config : Config,
      palette_cache : Hash(String, Codec::Palette)?,
      issues : Array(Issue),
    ) : Nil
      pal_path = config.palette
      pal : Codec::Palette? = if pp = pal_path
        abs_pp = File.expand_path(pp)
        palette_cache.try(&.[abs_pp]?) || Codec::Palette.load_file(pp)
      end
      max_c = config.max_colors
      alpha_thr = config.palette_alpha_threshold
      tol = config.palette_tolerance
      tol_sq = (tol * tol).to_f32
      srgb_source = img.color_space.srgb?
      srgb_lut = (pal && tol > 0.0) ? Luster::ColorSpace.u8_to_f32_lut(true) : nil
      pal_oklab = (pal && tol > 0.0) ? pal.oklab_entries : nil

      unique_rgbs = max_c ? Set(UInt32).new : nil
      offending_rgbs = pal ? Set(UInt32).new : nil
      match_cache = (pal && tol > 0.0) ? ({} of UInt32 => Bool) : nil
      checked_pixels = 0_i64
      bad_pixels = 0_i64

      pix = img.pixels
      total = img.width * img.height
      i = 0
      while i < total
        off = i * 4
        a_u8 = (pix[off + 3].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
        if a_u8.to_i32 >= alpha_thr
          checked_pixels += 1_i64
          r_u8, g_u8, b_u8 = if srgb_source
                               {
                                 Luster::ColorSpace.linear_to_srgb_u8(pix[off]),
                                 Luster::ColorSpace.linear_to_srgb_u8(pix[off + 1]),
                                 Luster::ColorSpace.linear_to_srgb_u8(pix[off + 2]),
                               }
                             else
                               {
                                 (pix[off].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8,
                                 (pix[off + 1].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8,
                                 (pix[off + 2].clamp(0.0_f32, 1.0_f32) * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8,
                               }
                             end
          key = Codec::Palette.pack_rgb(r_u8, g_u8, b_u8)
          unique_rgbs << key if unique_rgbs

          if active_pal = pal
            matched = if tol == 0.0
                        active_pal.contains_rgb?(r_u8, g_u8, b_u8)
                      elsif (cache = match_cache) && (cached = cache[key]?) != nil
                        cached
                      elsif (labs = pal_oklab) && (lut = srgb_lut)
                        cl, ca, cb = Codec::Palette.rgb_to_oklab(r_u8, g_u8, b_u8, lut)
                        ok = labs.any? do |(kl, ka, kb)|
                          dl = cl - kl
                          da = ca - ka
                          db = cb - kb
                          dl * dl + da * da + db * db <= tol_sq
                        end
                        match_cache[key] = ok if match_cache
                        ok
                      else
                        false
                      end
            unless matched
              bad_pixels += 1_i64
              offending_rgbs << key if offending_rgbs
            end
          end
        end
        i += 1
      end

      if max_c && unique_rgbs && unique_rgbs.size > max_c
        issues << Issue.new(
          path,
          "strata.max_colors",
          Severity::Error,
          "Unique RGB color count #{unique_rgbs.size} exceeds max_colors #{max_c}"
        )
      end

      if (pp = pal_path) && offending_rgbs && bad_pixels > 0
        pct = checked_pixels > 0 ? ((bad_pixels.to_f64 / checked_pixels.to_f64) * 100.0).round(2) : 0.0
        samples = offending_rgbs.to_a.sort!.first(5).map { |rgb_key| "##{rgb_key.to_s(16).rjust(6, '0')}" }
        issues << Issue.new(
          path,
          "strata.palette_mismatch",
          Severity::Error,
          "#{bad_pixels}/#{checked_pixels} pixel(s) (#{pct}%) in #{offending_rgbs.size} off-palette color(s) (e.g. #{samples.join(", ")}) not in palette '#{pp}'"
        )
      end
    end

    private def self.collect_images_with_roots(paths : Array(String)) : Array({String, String?})
      entries = [] of {String, String?}
      seen = Set(String).new
      paths.each do |path|
        if File.directory?(path)
          collected = [] of String
          Util.collect_files(path, IMAGE_EXTS, true, collected)
          collected.each do |file_path|
            abs = File.expand_path(file_path)
            if seen.add?(abs)
              entries << {file_path, path}
            end
          end
        elsif File.file?(path)
          abs = File.expand_path(path)
          if seen.add?(abs)
            entries << {path, nil}
          end
        else
          raise ValidationError.new("Path does not exist: #{path}")
        end
      end
      entries.sort_by!(&.[0])
      entries
    end
  end
end
