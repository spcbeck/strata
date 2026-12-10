require "luster"

module Strata
  module Godot
    # Audits existing Godot 4 `*.import` sidecars for 2D sprites and UI textures.
    module ImportAuditor
      alias ParsedImport = Luster::Godot::ImportAuditor::ParsedImport

      def self.parse(content : String) : ParsedImport
        Luster::Godot::ImportAuditor.parse(content)
      end

      def self.audit(
        image_path : String,
        uses_transparency : Bool,
        require_lossless : Bool = false,
        width : Int32? = nil,
        height : Int32? = nil,
        is_atlas : Bool = false,
        expect_premultiplied : Bool? = nil,
        parsed_import : ParsedImport? = nil,
      ) : Array(Checker::Issue)
        issues = [] of Checker::Issue
        import_path = "#{image_path}.import"
        parsed = parsed_import || (File.file?(import_path) ? parse(File.read(import_path)) : nil)
        return issues unless parsed

        if parsed.param("mipmaps/generate") == "true"
          issues << Checker::Issue.new(
            path: import_path,
            rule: "godot4.2d_mipmaps_enabled",
            severity: Severity::Warning,
            message: "2D UI/sprite texture has mipmaps/generate=true in .import"
          )
        end

        if uses_transparency && parsed.param("process/fix_alpha_border") == "false"
          issues << Checker::Issue.new(
            path: import_path,
            rule: "godot4.2d_alpha_border_disabled",
            severity: Severity::Warning,
            message: "Transparent 2D sprite has process/fix_alpha_border=false in .import"
          )
        end

        if require_lossless
          comp = parsed.param("compress/mode")
          if comp == "1" || comp == "2" || comp == "4"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.2d_lossy_compression",
              severity: Severity::Warning,
              message: "2D UI/sprite texture uses compress/mode=#{comp} instead of Lossless (0)"
            )
          end
        end

        if nm = parsed.param("compress/normal_map")
          if nm != "0"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.2d_normal_map_enabled",
              severity: Severity::Error,
              message: "2D UI/sprite texture has compress/normal_map=#{nm} in .import (expected 0)"
            )
          end
        end

        if d3d = parsed.param("detect_3d/compress_to")
          if d3d != "0"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.2d_detect_3d_enabled",
              severity: Severity::Warning,
              message: "2D UI/sprite texture has detect_3d/compress_to=#{d3d} in .import (expected 0)"
            )
          end
        else
          importer = parsed.sections["remap"]?.try(&.["importer"]?)
          if importer.nil? || importer == "\"texture\"" || importer == "texture"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.2d_detect_3d_enabled",
              severity: Severity::Warning,
              message: "2D UI/sprite texture is missing detect_3d/compress_to=0 in .import (Godot 4 defaults to 1 / VRAM Compressed on 3D detection)"
            )
          end
        end

        if (w = width) && (h = height)
          if limit = parsed.param("process/size_limit").try(&.to_i?)
            if limit > 0 && (w > limit || h > limit)
              sev = is_atlas ? Severity::Error : Severity::Warning
              msg = if is_atlas
                      "Atlas page #{w}x#{h} exceeds process/size_limit=#{limit} in .import, which silently downscales the page and breaks AtlasTexture coordinates"
                    else
                      "2D texture #{w}x#{h} exceeds process/size_limit=#{limit} in .import"
                    end
              issues << Checker::Issue.new(
                path: import_path,
                rule: "godot4.2d_size_limit_downscale",
                severity: sev,
                message: msg
              )
            end
          end
        end

        unless expect_premultiplied.nil?
          if raw = parsed.param("process/premult_alpha")
            if raw == "true" || raw == "false"
              actual = (raw == "true")
              if actual != expect_premultiplied
                issues << Checker::Issue.new(
                  path: import_path,
                  rule: "godot4.2d_premult_alpha_mismatch",
                  severity: Severity::Warning,
                  message: "2D texture has process/premult_alpha=#{raw} in .import (expected #{expect_premultiplied})"
                )
              end
            end
          end
        end

        issues
      end
    end
  end
end
