require "luster"
require "random/secure"
require "../codec/aseprite"

module Strata
  module Transforms
    # Slices uniform grid or strip spritesheets into individual frame images.
    module Slice
      struct SliceOptions
        property tile_width : Int32?
        property tile_height : Int32?
        property columns : Int32?
        property rows : Int32?
        property margin : Int32
        property spacing : Int32
        property? skip_empty : Bool
        property alpha_threshold : Float32
        property prefix : String?

        def initialize(
          @tile_width : Int32? = nil,
          @tile_height : Int32? = nil,
          @columns : Int32? = nil,
          @rows : Int32? = nil,
          @margin : Int32 = 0,
          @spacing : Int32 = 0,
          @skip_empty : Bool = true,
          @alpha_threshold : Float32 = 0.0_f32,
          @prefix : String? = nil,
        )
        end
      end

      def self.slice_image(image : Luster::Image, options : SliceOptions) : Array({String, Luster::Image})
        raise ValidationError.new("margin must be >= 0 (got #{options.margin})") if options.margin < 0
        raise ValidationError.new("spacing must be >= 0 (got #{options.spacing})") if options.spacing < 0

        cell_w, cell_h, cols, rows = resolve_grid(image.width, image.height, options)
        base_prefix = options.prefix || "frame"
        total_cells = cols * rows
        pad_width = Math.max(2, total_cells.to_s.size)

        frames = [] of {String, Luster::Image}
        src_pix = image.pixels
        src_w = image.width
        idx = 0

        rows.times do |row_idx|
          cell_y = options.margin + row_idx * (cell_h + options.spacing)
          cols.times do |col_idx|
            cell_x = options.margin + col_idx * (cell_w + options.spacing)
            if !options.skip_empty? || cell_has_pixels?(src_pix, src_w, cell_x, cell_y, cell_w, cell_h, options.alpha_threshold)
              frame = Luster::Image.new(cell_w, cell_h, image.color_space)
              dst_pix = frame.pixels
              y = 0
              while y < cell_h
                src_off = ((cell_y + y) * src_w + cell_x) * 4
                dst_off = y * cell_w * 4
                src_pix[src_off, cell_w * 4].copy_to(dst_pix + dst_off)
                y += 1
              end
              name = "#{base_prefix}_#{idx.to_s.rjust(pad_width, '0')}"
              frames << {name, frame}
            end
            idx += 1
          end
        end

        frames
      end

      def self.slice_file(
        input_path : String,
        output_dir : String,
        options : SliceOptions,
        format : Luster::Format = Luster::Format::PNG,
        quality : Int32 = 90,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
      ) : Array(String)
        Strata.validate_output_format!(format)
        raise ValidationError.new("Input spritesheet not found: #{input_path}") unless File.file?(input_path)

        effective_opts = options
        if effective_opts.prefix.nil?
          effective_opts.prefix = File.basename(input_path, File.extname(input_path))
        end

        frames = if Codec::Aseprite.aseprite_file?(input_path)
                   doc = Codec::Aseprite.read(
                     input_path,
                     only_layers: only_layers,
                     exclude_layers: exclude_layers,
                     include_hidden: include_hidden
                   )
                   base = effective_opts.prefix || "frame"
                   pad_width = Math.max(2, doc.frames.size.to_s.size)
                   extracted = [] of {String, Luster::Image}
                   doc.frames.each_with_index do |frame, idx|
                     if !effective_opts.skip_empty? || cell_has_pixels?(
                          frame.image.pixels,
                          frame.image.width,
                          0,
                          0,
                          frame.image.width,
                          frame.image.height,
                          effective_opts.alpha_threshold
                        )
                       extracted << {"#{base}_#{idx.to_s.rjust(pad_width, '0')}", frame.image}
                     end
                   end
                   extracted
                 else
                   img = Luster.read(input_path, color_space: Luster::ColorSpace::SRGB)
                   slice_image(img, effective_opts)
                 end

        out_abs = File.expand_path(output_dir)
        Strata.mkdir_p(out_abs)
        ext = format.extension

        frames.map do |(name, frame_img)|
          out_path = File.join(out_abs, "#{name}#{ext}")
          write_atomic(out_path, frame_img, format, quality)
          out_path
        end
      rescue ex : Luster::Error
        raise Error.new(ex.message || "Failed to slice spritesheet '#{input_path}'")
      end

      private def self.resolve_grid(img_w : Int32, img_h : Int32, options : SliceOptions) : {Int32, Int32, Int32, Int32}
        margin = options.margin
        spacing = options.spacing

        if (tw = options.tile_width) && (th = options.tile_height)
          raise ValidationError.new("tile_width and tile_height must be > 0") if tw <= 0 || th <= 0
          usable_w = img_w - 2 * margin
          usable_h = img_h - 2 * margin
          cols = usable_w >= tw ? (usable_w + spacing) // (tw + spacing) : 0
          rows = usable_h >= th ? (usable_h + spacing) // (th + spacing) : 0
          raise ValidationError.new("Tile size #{tw}x#{th} does not fit inside #{img_w}x#{img_h} sheet with margin=#{margin}, spacing=#{spacing}") if cols <= 0 || rows <= 0
          return {tw, th, cols, rows}
        end

        if (cols = options.columns) && (rows = options.rows)
          raise ValidationError.new("columns and rows must be > 0") if cols <= 0 || rows <= 0
          usable_w = img_w - 2 * margin - (cols - 1) * spacing
          usable_h = img_h - 2 * margin - (rows - 1) * spacing
          if usable_w <= 0 || usable_h <= 0 || usable_w % cols != 0 || usable_h % rows != 0
            raise ValidationError.new("Sheet #{img_w}x#{img_h} with margin=#{margin}, spacing=#{spacing} is not evenly divisible into #{cols}x#{rows} cells")
          end
          return {usable_w // cols, usable_h // rows, cols, rows}
        end

        raise ValidationError.new("SliceOptions requires either tile_width/tile_height or columns/rows")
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

      private def self.write_atomic(path : String, image : Luster::Image, format : Luster::Format, quality : Int32) : Nil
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
    end
  end
end
