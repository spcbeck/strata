require "../util"

module Strata
  module Godot
    # Emits and non-destructively merges Godot 4 `TileSetAtlasSource` and `TileSet` `.tres` resources.
    module TileSetEmitter
      TILE_COORD_DEF_REGEX = /\A(\d+):(\d+)\/0\s*=/
      TILE_COORD_ANY_REGEX = /\A(\d+):(\d+)\//
      EXT_TEXTURE_REGEX    = /\A\[ext_resource\b[^\]]*type="Texture2D"[^\]]*\]\z/
      EXT_ID_REGEX         = /\bid="([^"]+)"/
      EXT_PATH_REGEX       = /\bpath="[^"]*"/
      TEXTURE_REF_REGEX    = /\Atexture\s*=\s*ExtResource\("([^"]+)"\)/
      MARGINS_KEY_REGEX    = /\Amargins\s*=/
      SEPARATION_KEY_REGEX = /\Aseparation\s*=/
      REGION_KEY_REGEX     = /\Atexture_region_size\s*=/
      TILE_SIZE_KEY_REGEX  = /\Atile_size\s*=/

      def self.emit_atlas_source(
        texture_res_path : String,
        tile_width : Int32,
        tile_height : Int32,
        coords : Array({Int32, Int32}),
        margins : Int32 = 0,
        separation : Int32 = 0,
      ) : String
        sorted = normalize_coords(coords)
        String.build do |io|
          io << "[gd_resource type=\"TileSetAtlasSource\" load_steps=2 format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(texture_res_path) << "\" id=\"1_atlas\"]\n\n"
          io << "[resource]\n"
          io << "texture = ExtResource(\"1_atlas\")\n"
          io << "margins = Vector2i(" << margins << ", " << margins << ")\n" if margins > 0
          io << "separation = Vector2i(" << separation << ", " << separation << ")\n" if separation > 0
          io << "texture_region_size = Vector2i(" << tile_width << ", " << tile_height << ")\n"
          sorted.each do |(col, row)|
            io << col << ":" << row << "/0 = 0\n"
          end
        end
      end

      def self.emit_tile_set(
        texture_res_path : String,
        tile_width : Int32,
        tile_height : Int32,
        coords : Array({Int32, Int32}),
        margins : Int32 = 0,
        separation : Int32 = 0,
      ) : String
        sorted = normalize_coords(coords)
        String.build do |io|
          io << "[gd_resource type=\"TileSet\" load_steps=3 format=3]\n\n"
          io << "[ext_resource type=\"Texture2D\" path=\"" << Util.escape_godot_string(texture_res_path) << "\" id=\"1_atlas\"]\n\n"
          io << "[sub_resource type=\"TileSetAtlasSource\" id=\"TileSetAtlasSource_0\"]\n"
          io << "texture = ExtResource(\"1_atlas\")\n"
          io << "margins = Vector2i(" << margins << ", " << margins << ")\n" if margins > 0
          io << "separation = Vector2i(" << separation << ", " << separation << ")\n" if separation > 0
          io << "texture_region_size = Vector2i(" << tile_width << ", " << tile_height << ")\n"
          sorted.each do |(col, row)|
            io << col << ":" << row << "/0 = 0\n"
          end
          io << "\n[resource]\n"
          io << "tile_size = Vector2i(" << tile_width << ", " << tile_height << ")\n"
          io << "sources/0 = SubResource(\"TileSetAtlasSource_0\")\n"
        end
      end

      def self.merge_atlas_source(
        existing : String,
        texture_res_path : String,
        tile_width : Int32,
        tile_height : Int32,
        coords : Array({Int32, Int32}),
        margins : Int32 = 0,
        separation : Int32 = 0,
        prune_removed : Bool = false,
      ) : String
        eol = existing.includes?("\r\n") ? "\r\n" : "\n"
        lines = existing.split(/\r?\n/, remove_empty: false)
        res_start, res_end = find_section_range(lines, "[resource]")
        if res_start.nil? || res_end.nil?
          return emit_atlas_source(texture_res_path, tile_width, tile_height, coords, margins: margins, separation: separation)
        end

        body = lines[(res_start + 1)...res_end]
        tex_id = find_texture_ext_id(body)
        updated_lines, updated_ext = replace_texture_ext_path(lines, tex_id, texture_res_path)
        unless updated_ext
          return emit_atlas_source(texture_res_path, tile_width, tile_height, coords, margins: margins, separation: separation)
        end

        sorted = normalize_coords(coords)
        merged_body = merge_atlas_source_body(
          body,
          tile_width,
          tile_height,
          sorted,
          margins,
          separation,
          prune_removed
        )

        final_lines = updated_lines[0..res_start] + merged_body + updated_lines[res_end..]
        final_lines.join(eol)
      end

      def self.merge_tile_set(
        existing : String,
        texture_res_path : String,
        tile_width : Int32,
        tile_height : Int32,
        coords : Array({Int32, Int32}),
        margins : Int32 = 0,
        separation : Int32 = 0,
        prune_removed : Bool = false,
      ) : String
        eol = existing.includes?("\r\n") ? "\r\n" : "\n"
        lines = existing.split(/\r?\n/, remove_empty: false)
        sub_start, sub_end = find_subresource_range(lines, "TileSetAtlasSource")
        if sub_start.nil? || sub_end.nil?
          return emit_tile_set(texture_res_path, tile_width, tile_height, coords, margins: margins, separation: separation)
        end

        sub_body = lines[(sub_start + 1)...sub_end]
        tex_id = find_texture_ext_id(sub_body)
        working_lines, updated_ext = replace_texture_ext_path(lines, tex_id, texture_res_path)
        unless updated_ext
          return emit_tile_set(texture_res_path, tile_width, tile_height, coords, margins: margins, separation: separation)
        end

        sorted = normalize_coords(coords)
        merged_sub_body = merge_atlas_source_body(
          sub_body,
          tile_width,
          tile_height,
          sorted,
          margins,
          separation,
          prune_removed
        )

        working_lines = working_lines[0..sub_start] + merged_sub_body + working_lines[sub_end..]

        res_start, res_end = find_section_range(working_lines, "[resource]")
        if res_start && res_end
          res_body = working_lines[(res_start + 1)...res_end]
          merged_res_body = merge_tileset_resource_body(res_body, tile_width, tile_height)
          working_lines = working_lines[0..res_start] + merged_res_body + working_lines[res_end..]
        end

        working_lines.join(eol)
      end

      private def self.normalize_coords(coords : Array({Int32, Int32})) : Array({Int32, Int32})
        coords.uniq.sort_by! { |(col, row)| {row, col} }
      end

      private def self.find_section_range(lines : Array(String), header : String) : {Int32?, Int32?}
        start_idx : Int32? = nil
        lines.each_with_index do |line, idx|
          stripped = line.strip
          if start_idx.nil?
            start_idx = idx if stripped == header
          elsif stripped.starts_with?('[') && stripped.ends_with?(']')
            return {start_idx, idx}
          end
        end
        start_idx ? {start_idx, lines.size} : {nil, nil}
      end

      private def self.find_subresource_range(lines : Array(String), resource_type : String) : {Int32?, Int32?}
        prefix = "[sub_resource type=\"#{resource_type}\""
        start_idx : Int32? = nil
        lines.each_with_index do |line, idx|
          stripped = line.strip
          if start_idx.nil?
            start_idx = idx if stripped.starts_with?(prefix) && stripped.ends_with?(']')
          elsif stripped.starts_with?('[') && stripped.ends_with?(']')
            return {start_idx, idx}
          end
        end
        start_idx ? {start_idx, lines.size} : {nil, nil}
      end

      private def self.find_texture_ext_id(body : Array(String)) : String?
        body.each do |line|
          if m = TEXTURE_REF_REGEX.match(line.strip)
            return m[1]
          end
        end
        nil
      end

      private def self.replace_texture_ext_path(lines : Array(String), tex_id : String?, new_path : String) : {Array(String), Bool}
        out = lines.dup
        target_idx : Int32? = nil
        fallback_idx : Int32? = nil

        out.each_with_index do |line, idx|
          stripped = line.strip
          next unless EXT_TEXTURE_REGEX.matches?(stripped)
          fallback_idx ||= idx
          if tid = tex_id
            if (id_m = EXT_ID_REGEX.match(stripped)) && id_m[1] == tid
              target_idx = idx
              break
            end
          else
            target_idx = idx
            break
          end
        end

        chosen = target_idx || fallback_idx
        return {out, false} unless chosen

        line = out[chosen]
        if EXT_PATH_REGEX.matches?(line)
          out[chosen] = line.sub(EXT_PATH_REGEX, "path=\"#{Util.escape_godot_string(new_path)}\"")
          {out, true}
        else
          {out, false}
        end
      end

      private def self.merge_atlas_source_body(
        body : Array(String),
        tile_width : Int32,
        tile_height : Int32,
        sorted_coords : Array({Int32, Int32}),
        margins : Int32,
        separation : Int32,
        prune_removed : Bool,
      ) : Array(String)
        trailing_blanks = [] of String
        core = body.dup
        while !core.empty? && core.last.strip.empty?
          trailing_blanks.unshift(core.pop)
        end

        coords_set = sorted_coords.to_set
        defined_coords = Set({Int32, Int32}).new
        seen_margins = false
        seen_separation = false
        seen_region_size = false
        filtered = [] of String

        core.each do |line|
          stripped = line.strip
          if MARGINS_KEY_REGEX.matches?(stripped)
            filtered << "margins = Vector2i(#{margins}, #{margins})"
            seen_margins = true
          elsif SEPARATION_KEY_REGEX.matches?(stripped)
            filtered << "separation = Vector2i(#{separation}, #{separation})"
            seen_separation = true
          elsif REGION_KEY_REGEX.matches?(stripped)
            filtered << "texture_region_size = Vector2i(#{tile_width}, #{tile_height})"
            seen_region_size = true
          elsif m = TILE_COORD_ANY_REGEX.match(stripped)
            coord = {m[1].to_i32, m[2].to_i32}
            next if prune_removed && !coords_set.includes?(coord)
            defined_coords << coord if TILE_COORD_DEF_REGEX.matches?(stripped)
            filtered << line
          else
            filtered << line
          end
        end

        insert_items = [] of String
        insert_items << "margins = Vector2i(#{margins}, #{margins})" if !seen_margins && margins > 0
        insert_items << "separation = Vector2i(#{separation}, #{separation})" if !seen_separation && separation > 0
        insert_items << "texture_region_size = Vector2i(#{tile_width}, #{tile_height})" unless seen_region_size

        unless insert_items.empty?
          tex_idx = filtered.index { |line| TEXTURE_REF_REGEX.matches?(line.strip) }
          insert_pos = tex_idx ? (tex_idx + 1) : 0
          filtered = filtered[0...insert_pos] + insert_items + filtered[insert_pos..]
        end

        sorted_coords.each do |(col, row)|
          next if defined_coords.includes?({col, row})
          filtered << "#{col}:#{row}/0 = 0"
        end

        filtered + trailing_blanks
      end

      private def self.merge_tileset_resource_body(body : Array(String), tile_width : Int32, tile_height : Int32) : Array(String)
        trailing_blanks = [] of String
        core = body.dup
        while !core.empty? && core.last.strip.empty?
          trailing_blanks.unshift(core.pop)
        end

        seen_tile_size = false
        out = core.map do |line|
          stripped = line.strip
          if TILE_SIZE_KEY_REGEX.matches?(stripped)
            seen_tile_size = true
            "tile_size = Vector2i(#{tile_width}, #{tile_height})"
          else
            line
          end
        end

        unless seen_tile_size
          out.unshift("tile_size = Vector2i(#{tile_width}, #{tile_height})")
        end

        out + trailing_blanks
      end
    end
  end
end
