require "luster"
require "../geometry"

module Strata
  module Godot
    # Emits Godot 4 `AtlasTexture` and `SpriteFrames` `.tres` resource files.
    module AtlasEmitter
      FRAME_SEQ_REGEX = /\A(.+?)[_-](\d+)\z/

      def self.emit_atlas_texture(atlas_res_path : String, entry : SpriteEntry) : String
        String.build do |io|
          io << "[gd_resource type=\"AtlasTexture\" load_steps=2 format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << atlas_res_path << "\" id=\"1_atlas\"]\n\n"
          io << "[resource]\n"
          io << "atlas = ExtResource(\"1_atlas\")\n"
          io << "region = Rect2(" << entry.region.x << ", " << entry.region.y << ", " << entry.region.w << ", " << entry.region.h << ")\n"
          if entry.trimmed?
            io << "margin = Rect2(" << entry.margin_left << ", " << entry.margin_top << ", " << entry.margin_w << ", " << entry.margin_h << ")\n"
          end
        end
      end

      def self.detect_animations(entries : Array(SpriteEntry)) : Hash(String, Array(SpriteEntry))
        grouped = Hash(String, Array({Int32, SpriteEntry})).new { |hash, key| hash[key] = [] of {Int32, SpriteEntry} }
        ungrouped = [] of SpriteEntry

        entries.each do |entry|
          base = File.basename(entry.name)
          if m = FRAME_SEQ_REGEX.match(base)
            anim_name = m[1]
            frame_num = m[2].to_i
            grouped[anim_name] << {frame_num, entry}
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
      ) : String
        used_pages = animations.values.flatten.map(&.page).uniq!.sort!
        total_frames = animations.values.sum(&.size)
        load_steps = 1 + used_pages.size + total_frames

        String.build do |io|
          io << "[gd_resource type=\"SpriteFrames\" load_steps=" << load_steps << " format=3]\n\n"

          used_pages.each do |page_idx|
            res_p = page_res_paths[page_idx]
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
              io << "\n"
              frame_id += 1
            end
          end

          io << "[resource]\n"
          io << "animations = [{\n"
          anim_names = animations.keys.sort!
          anim_names.each_with_index do |anim_name, anim_idx|
            io << "\"frames\": [\n"
            frames = animations[anim_name]
            frames.each_with_index do |_entry, f_idx|
              sub_id = frame_ids["#{anim_name}:#{f_idx}"]
              comma = f_idx + 1 < frames.size ? "," : ""
              io << "{\n\"duration\": 1.0,\n\"texture\": SubResource(\"" << sub_id << "\")\n}" << comma << "\n"
            end
            io << "],\n"
            io << "\"loop\": true,\n"
            io << "\"name\": &\"" << anim_name << "\",\n"
            io << "\"speed\": " << fps << "\n"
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
