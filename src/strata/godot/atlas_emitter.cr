require "json"
require "luster"
require "../geometry"
require "../transforms/polygon"
require "../util"

module Strata
  module Godot
    # Emits Godot 4 `AtlasTexture`, `SpriteFrames`, and `StyleBoxTexture` `.tres` resource files.
    module AtlasEmitter
      FRAME_SEQ_REGEX     = /\A(.+?)[_-](\d+)\z/
      NUMERIC_FRAME_REGEX = /\A(\d+)\z/

      struct AnimationConfig
        include JSON::Serializable

        property fps : Float64?
        @[JSON::Field(key: "loop")]
        property? loop : Bool
        property frame_durations : Hash(Int32, Float64)?

        def initialize(
          @fps : Float64? = nil,
          @loop : Bool = true,
          @frame_durations : Hash(Int32, Float64)? = nil,
        )
        end
      end

      def self.load_animation_configs(path : String) : Hash(String, AnimationConfig)
        raise ValidationError.new("Animation config file not found: #{path}") unless File.file?(path)
        Hash(String, AnimationConfig).from_json(File.read(path))
      rescue ex : JSON::ParseException | File::Error
        raise ValidationError.new("Failed to parse animation config '#{path}': #{ex.message}")
      end

      struct NineSliceConfig
        include JSON::Serializable

        property left : Int32
        property top : Int32
        property right : Int32
        property bottom : Int32

        def initialize(@left : Int32 = 0, @top : Int32 = 0, @right : Int32 = 0, @bottom : Int32 = 0)
        end
      end

      def self.load_nine_slice_configs(path : String) : Hash(String, NineSliceConfig)
        raise ValidationError.new("Nine-slice config file not found: #{path}") unless File.file?(path)
        Hash(String, NineSliceConfig).from_json(File.read(path))
      rescue ex : JSON::ParseException | File::Error
        raise ValidationError.new("Failed to parse nine-slice config '#{path}': #{ex.message}")
      end

      def self.emit_canvas_texture(
        diffuse_res_path : String,
        normal_res_path : String? = nil,
        specular_res_path : String? = nil,
      ) : String
        ext_count = 1 + (normal_res_path ? 1 : 0) + (specular_res_path ? 1 : 0)
        load_steps = 1 + ext_count

        String.build do |io|
          io << "[gd_resource type=\"CanvasTexture\" load_steps=" << load_steps << " format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(diffuse_res_path) << "\" id=\"1_diffuse\"]\n"
          if norm = normal_res_path
            io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(norm) << "\" id=\"2_normal\"]\n"
          end
          if spec = specular_res_path
            io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(spec) << "\" id=\"3_specular\"]\n"
          end
          io << "\n[resource]\n"
          io << "diffuse_texture = ExtResource(\"1_diffuse\")\n"
          io << "normal_texture = ExtResource(\"2_normal\")\n" if normal_res_path
          io << "specular_texture = ExtResource(\"3_specular\")\n" if specular_res_path
        end
      end

      def self.emit_polygon_2d_scene(
        atlas_res_path : String,
        entry : SpriteEntry,
        hull : Transforms::Polygon::Hull,
      ) : String
        origin_x = (px = entry.pivot_x) ? px.to_f64 : (entry.orig_w.to_f64 * 0.5)
        origin_y = (py = entry.pivot_y) ? py.to_f64 : (entry.orig_h.to_f64 * 0.5)

        poly_coords = [] of String
        uv_coords = [] of String
        hull.vertices.each do |(vert_x, vert_y)|
          px = (vert_x + entry.margin_left.to_f64 - origin_x).round(3)
          py = (vert_y + entry.margin_top.to_f64 - origin_y).round(3)
          ux = (entry.region.x.to_f64 + vert_x).round(3)
          uy = (entry.region.y.to_f64 + vert_y).round(3)
          poly_coords << "#{px}, #{py}"
          uv_coords << "#{ux}, #{uy}"
        end

        node_name = entry.name.tr("/\\", "_").gsub(/[^A-Za-z0-9_]/, "_")
        node_name = "SpritePolygon" if node_name.empty?

        String.build do |io|
          io << "[gd_scene load_steps=2 format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(atlas_res_path) << "\" id=\"1_atlas\"]\n\n"
          io << "[node name=\"" << Util.escape_godot_string(node_name) << "\" type=\"Polygon2D\"]\n"
          io << "texture = ExtResource(\"1_atlas\")\n"
          io << "polygon = PackedVector2Array(" << poly_coords.join(", ") << ")\n"
          io << "uv = PackedVector2Array(" << uv_coords.join(", ") << ")\n"
        end
      end

      def self.emit_atlas_texture(atlas_res_path : String, entry : SpriteEntry, filter_clip : Bool = false) : String
        String.build do |io|
          io << "[gd_resource type=\"AtlasTexture\" load_steps=2 format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(atlas_res_path) << "\" id=\"1_atlas\"]\n\n"
          io << "[resource]\n"
          io << "atlas = ExtResource(\"1_atlas\")\n"
          io << "region = Rect2(" << entry.region.x << ", " << entry.region.y << ", " << entry.region.w << ", " << entry.region.h << ")\n"
          if entry.trimmed?
            io << "margin = Rect2(" << entry.margin_left << ", " << entry.margin_top << ", " << entry.margin_w << ", " << entry.margin_h << ")\n"
          end
          io << "filter_clip = true\n" if filter_clip
        end
      end

      def self.emit_style_box_texture(
        texture_res_path : String,
        margin_left : Int32 = 0,
        margin_top : Int32 = 0,
        margin_right : Int32 = 0,
        margin_bottom : Int32 = 0,
        region : Rect? = nil,
      ) : String
        String.build do |io|
          io << "[gd_resource type=\"StyleBoxTexture\" load_steps=2 format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(texture_res_path) << "\" id=\"1_tex\"]\n\n"
          io << "[resource]\n"
          io << "texture = ExtResource(\"1_tex\")\n"
          io << "texture_margin_left = " << margin_left.to_f64 << "\n"
          io << "texture_margin_top = " << margin_top.to_f64 << "\n"
          io << "texture_margin_right = " << margin_right.to_f64 << "\n"
          io << "texture_margin_bottom = " << margin_bottom.to_f64 << "\n"
          if reg = region
            io << "region_rect = Rect2(" << reg.x << ", " << reg.y << ", " << reg.w << ", " << reg.h << ")\n"
          end
        end
      end

      def self.detect_animations(entries : Array(SpriteEntry), namespace_dirs : Bool = true) : Hash(String, Array(SpriteEntry))
        grouped = Hash(String, Array({Int64, SpriteEntry})).new { |hash, key| hash[key] = [] of {Int64, SpriteEntry} }
        ungrouped = [] of SpriteEntry

        entries.each do |entry|
          norm_name = entry.name.tr("\\", "/")
          dir = File.dirname(norm_name)
          base = File.basename(norm_name)
          has_dir = namespace_dirs && dir != "." && !dir.empty?

          if (m = FRAME_SEQ_REGEX.match(base)) && (frame_num = m[2].to_i64?)
            anim_name = has_dir ? "#{dir}/#{m[1]}" : m[1]
            grouped[anim_name] << {frame_num, entry}
          elsif has_dir && (nm = NUMERIC_FRAME_REGEX.match(base)) && (frame_num = nm[1].to_i64?)
            grouped[dir] << {frame_num, entry}
          else
            ungrouped << entry
          end
        end

        animations = {} of String => Array(SpriteEntry)
        grouped.keys.sort!.each do |anim_name|
          items = grouped[anim_name]
          if items.size >= 2
            animations[anim_name] = items.sort_by { |(num, entry)| {num, entry.name} }.map(&.[1])
          else
            ungrouped.concat(items.map(&.[1]))
          end
        end

        if animations.empty?
          return {"default" => entries.sort_by(&.name)}
        end

        unless ungrouped.empty?
          animations["default"] = ungrouped.sort_by(&.name)
        end

        animations
      end

      def self.emit_sprite_frames(
        page_res_paths : Hash(Int32, String),
        animations : Hash(String, Array(SpriteEntry)),
        fps : Float64 = 12.0,
        filter_clip : Bool = false,
        animation_configs : Hash(String, AnimationConfig)? = nil,
      ) : String
        raise ValidationError.new("SpriteFrames requires at least one animation") if animations.empty?

        used_pages = animations.values.flatten.map(&.page).uniq!.sort!
        total_frames = animations.values.sum(&.size)
        load_steps = 1 + used_pages.size + total_frames

        String.build do |io|
          io << "[gd_resource type=\"SpriteFrames\" load_steps=" << load_steps << " format=3]\n\n"

          used_pages.each do |page_idx|
            res_p = Util.escape_godot_string(page_res_paths[page_idx])
            io << "[ext_resource type=\"Texture2D\" path=\"" << res_p << "\" id=\"page_" << page_idx << "\"]\n"
          end
          io << "\n" unless used_pages.empty?

          frame_id = 0
          frame_ids = {} of String => String
          animations.keys.sort!.each do |anim_name|
            animations[anim_name].each_with_index do |entry, idx|
              sub_id = "frame_#{frame_id}"
              frame_ids["#{anim_name}:#{idx}"] = sub_id
              io << "[sub_resource type=\"AtlasTexture\" id=\"" << sub_id << "\"]\n"
              io << "atlas = ExtResource(\"page_" << entry.page << "\")\n"
              io << "region = Rect2(" << entry.region.x << ", " << entry.region.y << ", " << entry.region.w << ", " << entry.region.h << ")\n"
              if entry.trimmed?
                io << "margin = Rect2(" << entry.margin_left << ", " << entry.margin_top << ", " << entry.margin_w << ", " << entry.margin_h << ")\n"
              end
              io << "filter_clip = true\n" if filter_clip
              io << "\n"
              frame_id += 1
            end
          end

          io << "[resource]\n"
          io << "animations = [{\n"
          anim_names = animations.keys.sort!
          anim_names.each_with_index do |anim_name, anim_idx|
            cfg = animation_configs.try(&.[anim_name]?)
            anim_fps = cfg.try(&.fps) || fps
            anim_loop = cfg.nil? ? true : cfg.loop?
            durations = cfg.try(&.frame_durations)

            io << "\"frames\": [\n"
            frames = animations[anim_name]
            frames.each_with_index do |_entry, f_idx|
              sub_id = frame_ids["#{anim_name}:#{f_idx}"]
              dur = durations.try(&.[f_idx]?) || 1.0
              comma = f_idx + 1 < frames.size ? "," : ""
              io << "{\n\"duration\": " << dur << ",\n\"texture\": SubResource(\"" << sub_id << "\")\n}" << comma << "\n"
            end
            io << "],\n"
            io << "\"loop\": " << anim_loop << ",\n"
            io << "\"name\": &\"" << Util.escape_godot_string(anim_name) << "\",\n"
            io << "\"speed\": " << anim_fps << "\n"
            if anim_idx + 1 < anim_names.size
              io << "}, {\n"
            else
              io << "}]\n"
            end
          end
        end
      end
    end
  end
end
