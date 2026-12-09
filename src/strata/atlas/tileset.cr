require "json"
require "luster"
require "random/secure"
require "../geometry"
require "../codec/aseprite"
require "../parallel"
require "../transforms/resize"
require "../transforms/blit"
require "../godot/tileset_emitter"

module Strata
  module Atlas
    struct TileSetOptions
      property output_dir : String
      property name : String
      property tile_width : Int32?
      property tile_height : Int32?
      property columns : Int32?
      property extrude : Int32
      property padding : Int32
      property? bleed : Bool
      property bleed_radius : Int32
      property alpha_threshold : Float32
      property? pot : Bool
      property? skip_empty : Bool
      property format : Luster::Format
      property quality : Int32
      property? emit_json : Bool
      property? emit_godot_tileset : Bool
      property? emit_godot_atlas_source : Bool
      property? merge_existing : Bool
      property? prune_removed_tiles : Bool
      property? debug_overlay : Bool
      property res_root : String?
      property jobs : Int32

      def initialize(
        @output_dir : String = ".",
        @name : String = "tileset",
        @tile_width : Int32? = nil,
        @tile_height : Int32? = nil,
        @columns : Int32? = nil,
        @extrude : Int32 = 2,
        @padding : Int32 = 0,
        @bleed : Bool = true,
        @bleed_radius : Int32 = 4,
        @alpha_threshold : Float32 = 0.0_f32,
        @pot : Bool = false,
        @skip_empty : Bool = true,
        @format : Luster::Format = Luster::Format::PNG,
        @quality : Int32 = 90,
        @emit_json : Bool = true,
        @emit_godot_tileset : Bool = false,
        @emit_godot_atlas_source : Bool = false,
        @merge_existing : Bool = true,
        @prune_removed_tiles : Bool = false,
        @debug_overlay : Bool = false,
        @res_root : String? = nil,
        @jobs : Int32 = Parallel.default_jobs,
      )
      end
    end

    struct TileEntry
      include JSON::Serializable

      getter name : String
      getter col : Int32
      getter row : Int32
      getter region : Rect

      def initialize(@name : String, @col : Int32, @row : Int32, @region : Rect)
      end
    end

    struct TileSetManifest
      include JSON::Serializable

      getter name : String
      getter image_path : String
      getter width : Int32
      getter height : Int32
      getter tile_width : Int32
      getter tile_height : Int32
      getter columns : Int32
      getter rows : Int32
      getter margins : Int32
      getter separation : Int32
      getter extrude : Int32
      getter padding : Int32
      getter tiles : Array(TileEntry)
      getter files : Array(String) = [] of String

      def initialize(
        @name : String,
        @image_path : String,
        @width : Int32,
        @height : Int32,
        @tile_width : Int32,
        @tile_height : Int32,
        @columns : Int32,
        @rows : Int32,
        @margins : Int32,
        @separation : Int32,
        @extrude : Int32,
        @padding : Int32,
        @tiles : Array(TileEntry),
        @files : Array(String) = [] of String,
      )
      end
    end

    struct TileSetResult
      include JSON::Serializable

      getter manifest : TileSetManifest
      getter image_path : String
      getter manifest_path : String?
      getter resource_paths : Array(String)
      getter debug_path : String?
      getter warnings : Array(String)

      def initialize(
        @manifest : TileSetManifest,
        @image_path : String,
        @manifest_path : String? = nil,
        @resource_paths : Array(String) = [] of String,
        @debug_path : String? = nil,
        @warnings : Array(String) = [] of String,
      )
      end
    end

    # Cooks uniform-grid tilesets with per-tile edge extrusion (preventing sub-pixel bleeding)
    # and emits or non-destructively merges Godot 4 `TileSet` / `TileSetAtlasSource` `.tres` files.
    module TileSet
      IMAGE_EXTS = Set{".png", ".webp", ".jpg", ".jpeg", ".tga"}

      def self.pack_sheet(
        sheet_path : String,
        options : TileSetOptions,
        slice_margin : Int32 = 0,
        slice_spacing : Int32 = 0,
        slice_columns : Int32? = nil,
        slice_rows : Int32? = nil,
        preserve_layout : Bool = true,
      ) : TileSetResult
        Strata.validate_output_format!(options.format)
        raise ValidationError.new("Input tileset sheet not found: #{sheet_path}") unless File.file?(sheet_path)

        img = Luster.read(sheet_path, color_space: Luster::ColorSpace::SRGB)
        stem = File.basename(sheet_path, File.extname(sheet_path))
        pack_sheet_image(
          img,
          stem,
          options,
          slice_margin: slice_margin,
          slice_spacing: slice_spacing,
          slice_columns: slice_columns,
          slice_rows: slice_rows,
          preserve_layout: preserve_layout
        )
      rescue ex : Luster::Error
        raise Error.new(ex.message || "Failed to pack tileset sheet '#{sheet_path}'")
      end

      def self.pack_aseprite(
        aseprite_path : String,
        options : TileSetOptions,
        tileset_index : Int32? = nil,
        tileset_name : String? = nil,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
        slice_margin : Int32 = 0,
        slice_spacing : Int32 = 0,
        slice_columns : Int32? = nil,
        slice_rows : Int32? = nil,
        preserve_layout : Bool = true,
      ) : TileSetResult
        Strata.validate_output_format!(options.format)
        raise ValidationError.new("Input Aseprite file not found: #{aseprite_path}") unless File.file?(aseprite_path)

        doc = Codec::Aseprite.read(
          aseprite_path,
          only_layers: only_layers,
          exclude_layers: exclude_layers,
          include_hidden: include_hidden
        )
        stem = File.basename(aseprite_path, File.extname(aseprite_path))
        embedded_sets = doc.tilesets.select(&.info.embedded?)

        if embedded_sets.empty?
          if tileset_index || tileset_name
            raise ValidationError.new("No embedded tilesets found in '#{aseprite_path}'")
          end
          return pack_sheet_image(
            doc.frames[0].image,
            stem,
            options,
            slice_margin: slice_margin,
            slice_spacing: slice_spacing,
            slice_columns: slice_columns,
            slice_rows: slice_rows,
            preserve_layout: preserve_layout
          )
        end

        selected = if ts_name = tileset_name
                     embedded_sets.find { |tileset| tileset.info.name == ts_name } ||
                       raise ValidationError.new("Aseprite tileset '#{ts_name}' not found in '#{aseprite_path}'")
                   elsif ts_idx = tileset_index
                     embedded_sets[ts_idx]? || embedded_sets.find { |tileset| tileset.info.id.to_i32 == ts_idx } ||
                       raise ValidationError.new("Aseprite tileset index #{ts_idx} not found in '#{aseprite_path}'")
                   else
                     embedded_sets[0]
                   end

        kept = [] of {String, Luster::Image}
        selected.tiles.each_with_index do |tile_img, idx|
          next if idx == 0 && selected.info.zero_is_empty? && options.skip_empty?
          if options.skip_empty? && !cell_has_pixels?(tile_img.pixels, tile_img.width, 0, 0, tile_img.width, tile_img.height, options.alpha_threshold)
            next
          end
          kept << {"#{stem}_#{idx}", tile_img}
        end
        raise PackError.new("No non-empty tiles found in Aseprite tileset '#{selected.info.name}'") if kept.empty?

        out_cols = options.columns || Math.sqrt(kept.size.to_f64).ceil.to_i32
        raise ValidationError.new("columns must be > 0") if out_cols <= 0
        out_rows = (kept.size + out_cols - 1) // out_cols
        grid_tiles = kept.map_with_index do |(name, tile_img), idx|
          {name, idx % out_cols, idx // out_cols, tile_img}
        end

        pack_tiles(grid_tiles, out_cols, out_rows, selected.info.tile_width, selected.info.tile_height, options)
      end

      private def self.pack_sheet_image(
        img : Luster::Image,
        stem : String,
        options : TileSetOptions,
        slice_margin : Int32 = 0,
        slice_spacing : Int32 = 0,
        slice_columns : Int32? = nil,
        slice_rows : Int32? = nil,
        preserve_layout : Bool = true,
      ) : TileSetResult
        raise ValidationError.new("slice_margin must be >= 0") if slice_margin < 0
        raise ValidationError.new("slice_spacing must be >= 0") if slice_spacing < 0

        cell_w, cell_h, src_cols, src_rows = resolve_sheet_grid(
          img.width,
          img.height,
          options.tile_width,
          options.tile_height,
          slice_columns || options.columns,
          slice_rows,
          slice_margin,
          slice_spacing
        )

        src_pix = img.pixels
        src_w = img.width
        extracted = [] of {String, Int32, Int32, Luster::Image}

        src_rows.times do |row_idx|
          cy = slice_margin + row_idx * (cell_h + slice_spacing)
          src_cols.times do |col_idx|
            cx = slice_margin + col_idx * (cell_w + slice_spacing)
            if options.skip_empty? && !cell_has_pixels?(src_pix, src_w, cx, cy, cell_w, cell_h, options.alpha_threshold)
              next
            end
            tile = Luster::Image.new(cell_w, cell_h, img.color_space)
            dst_pix = tile.pixels
            y = 0
            while y < cell_h
              src_off = ((cy + y) * src_w + cx) * 4
              dst_off = y * cell_w * 4
              src_pix[src_off, cell_w * 4].copy_to(dst_pix + dst_off)
              y += 1
            end
            extracted << {"#{stem}_#{col_idx}_#{row_idx}", col_idx, row_idx, tile}
          end
        end

        raise PackError.new("No non-empty tiles found in tileset sheet '#{stem}'") if extracted.empty?

        if preserve_layout
          pack_tiles(extracted, src_cols, src_rows, cell_w, cell_h, options)
        else
          out_cols = options.columns || Math.sqrt(extracted.size.to_f64).ceil.to_i32
          raise ValidationError.new("columns must be > 0") if out_cols <= 0
          out_rows = (extracted.size + out_cols - 1) // out_cols
          dense = extracted.map_with_index do |(name, _c, _r, tile), idx|
            {name, idx % out_cols, idx // out_cols, tile}
          end
          pack_tiles(dense, out_cols, out_rows, cell_w, cell_h, options)
        end
      end

      def self.pack_directory(
        source_dir : String,
        options : TileSetOptions,
        recursive : Bool = false,
      ) : TileSetResult
        Strata.validate_output_format!(options.format)
        raise ValidationError.new("Source directory does not exist: #{source_dir}") unless Dir.exists?(source_dir)

        files = [] of String
        collect_images(source_dir, recursive, files)
        files.sort!
        raise PackError.new("No tile images found in '#{source_dir}'") if files.empty?

        expanded_root = File.expand_path(source_dir)
        loaded = Parallel.map(files, jobs: options.jobs) do |path|
          rel = Path[File.expand_path(path)].relative_to(expanded_root).to_s.tr("\\", "/")
          stem = rel.sub(/\.[^.\/]+\z/, "")
          img = Luster.read(path, color_space: Luster::ColorSpace::SRGB)
          {stem, img}
        end

        tile_w = options.tile_width || loaded[0][1].width
        tile_h = options.tile_height || loaded[0][1].height

        loaded.each do |(name, img)|
          if img.width != tile_w || img.height != tile_h
            raise ValidationError.new("Tile '#{name}' has dimensions #{img.width}x#{img.height}, expected uniform #{tile_w}x#{tile_h}")
          end
        end

        out_cols = options.columns || Math.sqrt(loaded.size.to_f64).ceil.to_i32
        raise ValidationError.new("columns must be > 0") if out_cols <= 0
        out_rows = (loaded.size + out_cols - 1) // out_cols

        tiles = loaded.map_with_index do |(name, img), idx|
          {name, idx % out_cols, idx // out_cols, img}
        end

        pack_tiles(tiles, out_cols, out_rows, tile_w, tile_h, options)
      rescue ex : Luster::Error
        raise Error.new(ex.message || "Failed to pack tileset directory '#{source_dir}'")
      end

      def self.pack_tiles(
        tiles : Array({String, Int32, Int32, Luster::Image}),
        columns : Int32,
        rows : Int32,
        tile_w : Int32,
        tile_h : Int32,
        options : TileSetOptions,
      ) : TileSetResult
        Strata.validate_output_format!(options.format)
        raise PackError.new("Cannot pack empty tile list") if tiles.empty?
        raise ValidationError.new("columns, rows, tile_width, and tile_height must be > 0") if columns <= 0 || rows <= 0 || tile_w <= 0 || tile_h <= 0
        raise ValidationError.new("extrude and padding must be >= 0") if options.extrude < 0 || options.padding < 0

        seen_coords = Set({Int32, Int32}).new
        tiles.each do |(name, col, row, img)|
          if img.width != tile_w || img.height != tile_h
            raise ValidationError.new("Tile '#{name}' (#{img.width}x#{img.height}) does not match uniform #{tile_w}x#{tile_h}")
          end
          if col < 0 || col >= columns || row < 0 || row >= rows
            raise ValidationError.new("Tile '#{name}' coordinate (#{col}, #{row}) out of #{columns}x#{rows} grid bounds")
          end
          unless seen_coords.add?({col, row})
            raise ValidationError.new("Duplicate tile coordinate (#{col}, #{row}) for tile '#{name}'")
          end
        end

        prepared = Parallel.map(tiles, jobs: options.jobs) do |(name, col, row, img)|
          bled = options.bleed? ? Luster::Transforms::Bleed.call(img, radius: options.bleed_radius, alpha_threshold: options.alpha_threshold) : img.clone
          {name, col, row, bled}
        end

        margins = options.extrude
        separation = 2 * options.extrude + options.padding
        used_w = 2 * margins + columns * tile_w + Math.max(0, columns - 1) * separation
        used_h = 2 * margins + rows * tile_h + Math.max(0, rows - 1) * separation
        canvas_w = options.pot? ? Transforms::Resize.next_pot(used_w) : used_w
        canvas_h = options.pot? ? Transforms::Resize.next_pot(used_h) : used_h

        out_dir_abs = File.expand_path(options.output_dir)
        Strata.mkdir_p(out_dir_abs)

        canvas = Luster::Image.new(canvas_w, canvas_h, Luster::ColorSpace::SRGB)
        entries = [] of TileEntry
        coords = [] of {Int32, Int32}

        prepared.each do |(name, col, row, tile_img)|
          dst_x = margins + col * (tile_w + separation)
          dst_y = margins + row * (tile_h + separation)
          Transforms::Blit.blit_with_extrude(canvas, tile_img, dst_x, dst_y, extrude: options.extrude)
          entries << TileEntry.new(name: name, col: col, row: row, region: Rect.new(dst_x, dst_y, tile_w, tile_h))
          coords << {col, row}
        end
        entries.sort_by! { |entry| {entry.row, entry.col, entry.name} }

        image_path = File.expand_path(File.join(out_dir_abs, "#{options.name}#{options.format.extension}"))
        write_image_atomic(image_path, canvas, options.format, options.quality)
        emitted_abs = [image_path]

        debug_path : String? = nil
        if options.debug_overlay?
          overlay = canvas.clone
          entries.each do |entry|
            reg = entry.region
            if options.extrude > 0
              draw_rect_outline(overlay, reg.x - options.extrude, reg.y - options.extrude, reg.w + 2 * options.extrude, reg.h + 2 * options.extrude, 1.0_f32, 0.9_f32, 0.0_f32, 1.0_f32)
            end
            draw_rect_outline(overlay, reg.x, reg.y, reg.w, reg.h, 0.0_f32, 1.0_f32, 0.2_f32, 1.0_f32)
          end
          dbg = File.expand_path(File.join(out_dir_abs, "#{options.name}_debug.png"))
          write_image_atomic(dbg, overlay, Luster::Format::PNG, 90)
          debug_path = dbg
          emitted_abs << dbg
        end

        resource_paths = [] of String
        warnings = [] of String

        if options.emit_godot_tileset? || options.emit_godot_atlas_source?
          if res_root = options.res_root
            tex_res = Luster::Godot::MaterialEmitter.res_path(image_path, res_root)

            if options.emit_godot_tileset?
              ts_path = File.expand_path(File.join(out_dir_abs, "#{options.name}.tres"))
              ts_content = if options.merge_existing? && File.file?(ts_path)
                             Godot::TileSetEmitter.merge_tile_set(
                               File.read(ts_path),
                               tex_res,
                               tile_w,
                               tile_h,
                               coords,
                               margins: margins,
                               separation: separation,
                               prune_removed: options.prune_removed_tiles?
                             )
                           else
                             Godot::TileSetEmitter.emit_tile_set(
                               tex_res,
                               tile_w,
                               tile_h,
                               coords,
                               margins: margins,
                               separation: separation
                             )
                           end
              write_text_atomic(ts_path, ts_content)
              resource_paths << ts_path
              emitted_abs << ts_path
            end

            if options.emit_godot_atlas_source?
              src_path = File.expand_path(File.join(out_dir_abs, "#{options.name}_source.tres"))
              src_content = if options.merge_existing? && File.file?(src_path)
                              Godot::TileSetEmitter.merge_atlas_source(
                                File.read(src_path),
                                tex_res,
                                tile_w,
                                tile_h,
                                coords,
                                margins: margins,
                                separation: separation,
                                prune_removed: options.prune_removed_tiles?
                              )
                            else
                              Godot::TileSetEmitter.emit_atlas_source(
                                tex_res,
                                tile_w,
                                tile_h,
                                coords,
                                margins: margins,
                                separation: separation
                              )
                            end
              write_text_atomic(src_path, src_content)
              resource_paths << src_path
              emitted_abs << src_path
            end
          else
            warnings << "Skipping Godot 4 TileSet .tres emission for '#{options.name}' (res_root not specified)"
          end
        end

        manifest_abs = File.expand_path(File.join(out_dir_abs, "#{options.name}.json"))
        files = emitted_abs.map { |abs| Path[abs].relative_to(out_dir_abs).to_s.tr("\\", "/") }
        files << Path[manifest_abs].relative_to(out_dir_abs).to_s.tr("\\", "/") if options.emit_json?
        files.uniq!.sort!

        manifest = TileSetManifest.new(
          name: options.name,
          image_path: image_path,
          width: canvas_w,
          height: canvas_h,
          tile_width: tile_w,
          tile_height: tile_h,
          columns: columns,
          rows: rows,
          margins: margins,
          separation: separation,
          extrude: options.extrude,
          padding: options.padding,
          tiles: entries,
          files: files
        )

        manifest_path : String? = nil
        if options.emit_json?
          write_text_atomic(manifest_abs, manifest.to_pretty_json)
          manifest_path = manifest_abs
        end

        TileSetResult.new(
          manifest: manifest,
          image_path: image_path,
          manifest_path: manifest_path,
          resource_paths: resource_paths,
          debug_path: debug_path,
          warnings: warnings
        )
      end

      private def self.resolve_sheet_grid(
        img_w : Int32,
        img_h : Int32,
        tile_w : Int32?,
        tile_h : Int32?,
        cols : Int32?,
        rows : Int32?,
        margin : Int32,
        spacing : Int32,
      ) : {Int32, Int32, Int32, Int32}
        if (tw = tile_w) && (th = tile_h)
          raise ValidationError.new("tile_width and tile_height must be > 0") if tw <= 0 || th <= 0
          usable_w = img_w - 2 * margin
          usable_h = img_h - 2 * margin
          c = usable_w >= tw ? (usable_w + spacing) // (tw + spacing) : 0
          r = usable_h >= th ? (usable_h + spacing) // (th + spacing) : 0
          raise ValidationError.new("Tile size #{tw}x#{th} does not fit inside #{img_w}x#{img_h} sheet") if c <= 0 || r <= 0
          return {tw, th, c, r}
        end

        if (c = cols) && (r = rows)
          raise ValidationError.new("columns and rows must be > 0") if c <= 0 || r <= 0
          usable_w = img_w - 2 * margin - (c - 1) * spacing
          usable_h = img_h - 2 * margin - (r - 1) * spacing
          if usable_w <= 0 || usable_h <= 0 || usable_w % c != 0 || usable_h % r != 0
            raise ValidationError.new("Sheet #{img_w}x#{img_h} is not evenly divisible into #{c}x#{r} cells")
          end
          return {usable_w // c, usable_h // r, c, r}
        end

        raise ValidationError.new("TileSet.pack_sheet requires either tile_width/tile_height or columns/rows")
      end

      private def self.cell_has_pixels?(
        pixels : ::Slice(Float32),
        stride_w : Int32,
        x0 : Int32,
        y0 : Int32,
        cell_w : Int32,
        cell_h : Int32,
        alpha_threshold : Float32,
      ) : Bool
        y = 0
        while y < cell_h
          row_off = (y0 + y) * stride_w + x0
          x = 0
          while x < cell_w
            return true if pixels[(row_off + x) * 4 + 3] > alpha_threshold
            x += 1
          end
          y += 1
        end
        false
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

      private def self.draw_rect_outline(
        image : Luster::Image,
        x0 : Int32,
        y0 : Int32,
        w : Int32,
        h : Int32,
        r : Float32,
        g : Float32,
        b : Float32,
        a : Float32,
      ) : Nil
        return if w <= 0 || h <= 0
        x1 = x0 + w - 1
        y1 = y0 + h - 1
        iw = image.width
        ih = image.height

        (x0..x1).each do |x|
          next if x < 0 || x >= iw
          image.set_pixel(x, y0, r, g, b, a) if y0 >= 0 && y0 < ih
          image.set_pixel(x, y1, r, g, b, a) if y1 >= 0 && y1 < ih
        end
        (y0..y1).each do |y|
          next if y < 0 || y >= ih
          image.set_pixel(x0, y, r, g, b, a) if x0 >= 0 && x0 < iw
          image.set_pixel(x1, y, r, g, b, a) if x1 >= 0 && x1 < iw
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
