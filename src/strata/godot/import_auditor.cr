module Strata
  module Godot
    # Audits existing Godot 4 `*.import` sidecars for 2D sprites and UI textures.
    module ImportAuditor
      struct ParsedImport
        getter sections : Hash(String, Hash(String, String))

        def initialize(@sections : Hash(String, Hash(String, String)))
        end

        def param(key : String) : String?
          @sections["params"]?.try(&.[key]?)
        end
      end

      def self.parse(content : String) : ParsedImport
        sections = Hash(String, Hash(String, String)).new { |hash, key| hash[key] = {} of String => String }
        current = ""

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?(';') || line.starts_with?('#')

          if line.starts_with?('[') && line.ends_with?(']')
            current = line[1...-1].strip
            next
          end

          if eq_idx = line.index('=')
            key = line[0...eq_idx].strip
            val = line[(eq_idx + 1)..].strip
            sections[current][key] = val
          end
        end

        ParsedImport.new(sections)
      end

      def self.audit(
        image_path : String,
        uses_transparency : Bool,
        require_lossless : Bool = false,
      ) : Array(Checker::Issue)
        issues = [] of Checker::Issue
        import_path = "#{image_path}.import"
        return issues unless File.file?(import_path)

        parsed = parse(File.read(import_path))

        if parsed.param("mipmaps/generate") == "true"
          issues << Checker::Issue.new(
            path: import_path,
            rule: "godot4.2d_mipmaps_enabled",
            severity: "warning",
            message: "2D UI/sprite texture has mipmaps/generate=true in .import"
          )
        end

        if uses_transparency && parsed.param("process/fix_alpha_border") == "false"
          issues << Checker::Issue.new(
            path: import_path,
            rule: "godot4.2d_alpha_border_disabled",
            severity: "warning",
            message: "Transparent 2D sprite has process/fix_alpha_border=false in .import"
          )
        end

        if require_lossless
          comp = parsed.param("compress/mode")
          if comp == "1" || comp == "2"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.2d_lossy_compression",
              severity: "warning",
              message: "2D UI/sprite texture uses compress/mode=#{comp} instead of Lossless (0)"
            )
          end
        end

        issues
      end
    end
  end
end
