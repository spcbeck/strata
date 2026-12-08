require "json"
require "luster"
require "random/secure"
require "../geometry"
require "../transforms/trim"
require "../transforms/resize"
require "../transforms/blit"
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
      property fps : Float64
      property res_root : String?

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
        @fps : Float64 = 12.0,
        @res_root : String? = nil,
      )
      end
    end

    struct PageInfo
      include JSON::Serializable

      getter index : Int32
      getter path : String
      getter width : Int32
      getter height : Int32

      def initialize(@index : Int32, @path : String, @width : Int32, @height : Int32)
      end
    end

    struct PackManifest
      include JSON::Serializable

      getter name : String
      getter pages : Array(PageInfo)
      getter sprites : Array(SpriteEntry)

      def initialize(@name : String, @pages : Array(PageInfo), @sprites : Array(SpriteEntry))
      end
    end

    struct PackResult
      include JSON::Serializable

      getter manifest : PackManifest
      getter page_paths : Array(String)
      getter manifest_path : String?
      getter resource_paths : Array(String)
      getter warnings : Array(String)

      def initialize(
        @manifest : PackManifest,
        @page_paths : Array(String),
        @manifest_path : String? = nil,
        @resource_paths : Array(String) = [] of String,
        @warnings : Array(String) = [] of String,
      )
      end
    end

    private record PreparedSprite,
      name : String,
      image : Luster::Image,
      bounds : TrimBounds,
      trimmed : Bool

    private record PlacedSprite,
      sprite : PreparedSprite,
      x : Int32,
      y : Int32

    # Packs multiple sprites into tight multi-page MaxRects texture atlases with optional
    # alpha-trimming, alpha-bleeding, edge extrusion, JSON manifest, and Godot 4 `.tres` outputs.
    module Packer
      IMAGE_EXTS = Set{".png", ".webp", ".jpg", ".jpeg", ".tga"}

      def self.pack_directory(source_dir : String, options : PackOptions, recursive : Bool = true) : PackResult
        raise ValidationError.new("Source directory does not exist: #{source_dir}") unless Dir.exists?(source_dir)

        files = [] of String
        collect_images(source_dir, recursive, files)
        files.sort!
        raise PackError.new("No sprite images found in '#{source_dir}'") if files.empty?

        inputs = files.map do |path|
          rel = Path[File.expand_path(path)].relative_to(File.expand_path(source_dir)).to_s.gsub('\\', '/')
          stem = rel.sub(/\.[^.\/]+\z/, "")
          img = Luster.read(path, color_space: Luster::ColorSpace::SRGB)
          {stem, img}
        end

        pack(inputs, options)
      end

      def self.pack(inputs : Array({String, Luster::Image}), options : PackOptions) : PackResult
        raise PackError.new("Cannot pack empty sprite list") if inputs.empty?
        raise ValidationError.new("max_width and max_height must be > 0") if options.max_width <= 0 || options.max_height <= 0
        raise ValidationError.new("padding and extrude must be >= 0") if options.padding < 0 || options.extrude < 0

        prepared = inputs.map do |name, img|
          trimmed_img, bounds = if options.trim?
                                  Transforms::Trim.trim(img, alpha_threshold: options.alpha_threshold)
                                else
                                  {img.clone, TrimBounds.new(img.width, img.height, Rect.new(0, 0, img.width, img.height))}
                                end
          final_img = options.bleed? ? Luster::Transforms::Bleed.call(trimmed_img, radius: options.bleed_radius) : trimmed_img
          PreparedSprite.new(name: name, image: final_img, bounds: bounds, trimmed: options.trim? && bounds.trimmed?)
        end

        # Deterministic descending sort by max dimension, then area, then name.
        prepared.sort! do |a, b|
          cmp = Math.max(b.image.width, b.image.height) <=> Math.max(a.image.width, a.image.height)
          cmp = b.image.width.to_i64 * b.image.height <=> a.image.width.to_i64 * a.image.height if cmp == 0
          cmp == 0 ? (a.name <=> b.name) : cmp
        end

        extrude = options.extrude
        padding = options.padding

        pages_placements = [] of Array(PlacedSprite)
        bins = [] of MaxRectsBin

        prepared.each do |prep|
          slot_w = prep.image.width + 2 * extrude
          slot_h = prep.image.height + 2 * extrude
          if slot_w > options.max_width || slot_h > options.max_height
            raise PackError.new("Sprite '#{prep.name}' (#{slot_w}x#{slot_h} with extrude=#{extrude}) exceeds max page size #{options.max_width}x#{options.max_height}")
          end

          req_w = slot_w + padding
          req_h = slot_h + padding

          placed_rect : Rect? = nil
          placed_page = -1

          bins.each_with_index do |bin, idx|
            if rect = bin.insert(req_w, req_h)
              placed_rect = rect
              placed_page = idx
              break
            end
          end

          unless placed_rect
            new_bin = MaxRectsBin.new(options.max_width + padding, options.max_height + padding)
            rect = new_bin.insert(req_w, req_h)
            raise PackError.new("Failed to place sprite '#{prep.name}' into fresh atlas page") unless rect
            bins << new_bin
            pages_placements << [] of PlacedSprite
            placed_rect = rect
            placed_page = bins.size - 1
          end

          pages_placements[placed_page] << PlacedSprite.new(
            sprite: prep,
            x: placed_rect.x + extrude,
            y: placed_rect.y + extrude
          )
        end

        Strata.mkdir_p(options.output_dir)
        ext = options.format.extension
        page_infos = [] of PageInfo
        page_paths = [] of String
        page_res_paths = {} of Int32 => String
        sprite_entries = [] of SpriteEntry
        warnings = [] of String

        pages_placements.each_with_index do |placements, page_idx|
          used_w = placements.max_of { |placed| placed.x + placed.sprite.image.width + extrude }
          used_h = placements.max_of { |placed| placed.y + placed.sprite.image.height + extrude }
          page_w = options.pot? ? Math.min(options.max_width, Transforms::Resize.next_pot(used_w)) : used_w
          page_h = options.pot? ? Math.min(options.max_height, Transforms::Resize.next_pot(used_h)) : used_h

          canvas = Luster::Image.new(page_w, page_h, Luster::ColorSpace::SRGB)
          placements.each do |placed|
            Transforms::Blit.blit_with_extrude(canvas, placed.sprite.image, placed.x, placed.y, extrude: extrude)
            b = placed.sprite.bounds
            sprite_entries << SpriteEntry.new(
              name: placed.sprite.name,
              page: page_idx,
              region: Rect.new(placed.x, placed.y, placed.sprite.image.width, placed.sprite.image.height),
              orig_w: b.orig_w,
              orig_h: b.orig_h,
              margin_left: b.margin_left,
              margin_top: b.margin_top,
              trimmed: placed.sprite.trimmed
            )
          end

          page_path = File.expand_path(File.join(options.output_dir, "#{options.name}_#{page_idx}#{ext}"))
          write_image_atomic(page_path, canvas, options.format, options.quality)
          page_paths << page_path
          page_infos << PageInfo.new(index: page_idx, path: page_path, width: page_w, height: page_h)
          if res_root = options.res_root
            page_res_paths[page_idx] = Luster::Godot::MaterialEmitter.res_path(page_path, res_root)
          end
        end

        sprite_entries.sort_by!(&.name)
        manifest = PackManifest.new(name: options.name, pages: page_infos, sprites: sprite_entries)

        manifest_path : String? = nil
        if options.emit_json?
          mp = File.expand_path(File.join(options.output_dir, "#{options.name}.json"))
          write_text_atomic(mp, manifest.to_pretty_json)
          manifest_path = mp
        end

        resource_paths = [] of String
        if options.emit_godot_atlas? || options.emit_godot_sprite_frames?
          if options.res_root.nil?
            warnings << "Skipping Godot 4 .tres emission for atlas '#{options.name}' (res_root not specified)"
          else
            if options.emit_godot_atlas?
              sprite_entries.each do |entry|
                atlas_res = page_res_paths[entry.page]
                tres = Godot::AtlasEmitter.emit_atlas_texture(atlas_res, entry)
                safe_name = entry.name.tr("/\\", "_")
                tres_path = File.expand_path(File.join(options.output_dir, "#{safe_name}.tres"))
                write_text_atomic(tres_path, tres)
                resource_paths << tres_path
              end
            end

            if options.emit_godot_sprite_frames?
              anims = Godot::AtlasEmitter.detect_animations(sprite_entries)
              frames_tres = Godot::AtlasEmitter.emit_sprite_frames(page_res_paths, anims, fps: options.fps)
              frames_path = File.expand_path(File.join(options.output_dir, "#{options.name}_frames.tres"))
              write_text_atomic(frames_path, frames_tres)
              resource_paths << frames_path
            end
          end
        end

        PackResult.new(
          manifest: manifest,
          page_paths: page_paths,
          manifest_path: manifest_path,
          resource_paths: resource_paths,
          warnings: warnings
        )
      end

      private def self.collect_images(dir : String, recursive : Bool, out_files : Array(String)) : Nil
        Dir.children(dir).sort!.each do |entry|
          next if entry.starts_with?('.')
          full = File.join(dir, entry)
          next if File.symlink?(full)
          if File.directory?(full)
            collect_images(full, recursive, out_files) if recursive
          elsif File.file?(full) && IMAGE_EXTS.includes?(File.extname(entry).downcase)
            out_files << full
          end
        end
      end

      private def self.write_image_atomic(path : String, image : Luster::Image, format : Luster::Format, quality : Int32) : Nil
        dir = File.dirname(path)
        Strata.mkdir_p(dir)
        tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
        begin
          Luster.write(tmp, image, format: format, quality: quality)
          File.rename(tmp, path)
        rescue ex
          File.delete(tmp) if File.file?(tmp)
          raise ex
        end
      end

      private def self.write_text_atomic(path : String, content : String) : Nil
        dir = File.dirname(path)
        Strata.mkdir_p(dir)
        tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
        begin
          File.write(tmp, content)
          File.rename(tmp, path)
        rescue ex
          File.delete(tmp) if File.file?(tmp)
          raise ex
        end
      end
    end
  end
end
