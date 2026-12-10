require "compress/zlib"
require "json"
require "luster"
require "../errors"
require "../geometry"
require "../godot/atlas_emitter"

module Strata
  module Codec
    # Pure-Crystal `.ase` / `.aseprite` binary reader, metadata inspector, and frame compositor.
    module Aseprite
      FILE_MAGIC   = 0xA5E0_u16
      FRAME_MAGIC  = 0xF1FA_u16
      EXTENSIONS   = Set{".ase", ".aseprite"}
      HEADER_BYTES = 128

      CHUNK_OLD_PALETTE_8  = 0x0004_u16
      CHUNK_OLD_PALETTE_6  = 0x0011_u16
      CHUNK_LAYER          = 0x2004_u16
      CHUNK_CEL            = 0x2005_u16
      CHUNK_EXTERNAL_FILES = 0x2008_u16
      CHUNK_TAGS           = 0x2018_u16
      CHUNK_PALETTE        = 0x2019_u16
      CHUNK_USER_DATA      = 0x2020_u16
      CHUNK_SLICE          = 0x2022_u16
      CHUNK_TILESET        = 0x2023_u16

      def self.aseprite_file?(path : String) : Bool
        EXTENSIONS.includes?(File.extname(path).downcase)
      end

      enum ColorDepth
        Indexed   =  8
        Grayscale = 16
        RGBA      = 32

        def bytes_per_pixel : Int32
          case self
          in Indexed   then 1
          in Grayscale then 2
          in RGBA      then 4
          end
        end
      end

      enum LayerType
        Normal  = 0
        Group   = 1
        Tilemap = 2
      end

      enum BlendMode
        Normal     =  0
        Multiply   =  1
        Screen     =  2
        Overlay    =  3
        Darken     =  4
        Lighten    =  5
        ColorDodge =  6
        ColorBurn  =  7
        HardLight  =  8
        SoftLight  =  9
        Difference = 10
        Exclusion  = 11
        Hue        = 12
        Saturation = 13
        Color      = 14
        Luminosity = 15
        Addition   = 16
        Subtract   = 17
        Divide     = 18
      end

      enum LoopDirection
        Forward         = 0
        Reverse         = 1
        PingPong        = 2
        PingPongReverse = 3

        def label : String
          to_s.underscore
        end
      end

      struct Layer
        include JSON::Serializable

        getter index : Int32
        getter name : String
        getter path : String
        getter type : LayerType
        getter child_level : Int32
        getter blend_mode : BlendMode
        getter opacity : UInt8
        getter effective_opacity : UInt8
        @[JSON::Field(key: "visible")]
        getter? visible : Bool
        @[JSON::Field(key: "effectively_visible")]
        getter? effectively_visible : Bool
        @[JSON::Field(key: "background")]
        getter? background : Bool
        @[JSON::Field(key: "reference")]
        getter? reference : Bool
        getter tileset_index : UInt32?
        getter user_data : String? = nil

        def initialize(
          @index : Int32,
          @name : String,
          @path : String,
          @type : LayerType,
          @child_level : Int32,
          @blend_mode : BlendMode,
          @opacity : UInt8,
          @effective_opacity : UInt8,
          @visible : Bool,
          @effectively_visible : Bool,
          @background : Bool = false,
          @reference : Bool = false,
          @tileset_index : UInt32? = nil,
          @user_data : String? = nil,
        )
        end
      end

      struct Tag
        include JSON::Serializable

        getter name : String
        getter from_frame : Int32
        getter to_frame : Int32
        getter direction : LoopDirection
        getter repeat : Int32
        getter user_data : String? = nil

        def initialize(
          @name : String,
          @from_frame : Int32,
          @to_frame : Int32,
          @direction : LoopDirection = LoopDirection::Forward,
          @repeat : Int32 = 0,
          @user_data : String? = nil,
        )
        end

        def with_user_data(text : String?) : Tag
          Tag.new(@name, @from_frame, @to_frame, @direction, @repeat, user_data: text)
        end

        def loop? : Bool
          @repeat == 0
        end

        def frame_sequence : Array(Int32)
          base = case @direction
                 in .forward?
                   (@from_frame..@to_frame).to_a
                 in .reverse?
                   (@from_frame..@to_frame).to_a.reverse
                 in .ping_pong?
                   forward = (@from_frame..@to_frame).to_a
                   forward.size > 2 ? (forward + forward[1..-2].reverse) : forward
                 in .ping_pong_reverse?
                   rev = (@from_frame..@to_frame).to_a.reverse
                   rev.size > 2 ? (rev + rev[1..-2].reverse) : rev
                 end

          if @repeat > 1
            repeated = [] of Int32
            @repeat.times { repeated.concat(base) }
            repeated
          else
            base
          end
        end
      end

      struct SliceKey
        include JSON::Serializable

        getter frame : Int32
        getter bounds : Rect
        getter center : Rect?
        getter pivot_x : Int32?
        getter pivot_y : Int32?

        def initialize(
          @frame : Int32,
          @bounds : Rect,
          @center : Rect? = nil,
          @pivot_x : Int32? = nil,
          @pivot_y : Int32? = nil,
        )
        end

        def nine_slice_config : Godot::AtlasEmitter::NineSliceConfig?
          center_rect = @center
          return unless center_rect
          left = Math.max(0, center_rect.x)
          top = Math.max(0, center_rect.y)
          right = Math.max(0, @bounds.w - center_rect.right)
          bottom = Math.max(0, @bounds.h - center_rect.bottom)
          Godot::AtlasEmitter::NineSliceConfig.new(left: left, top: top, right: right, bottom: bottom)
        end
      end

      struct Slice
        include JSON::Serializable

        getter name : String
        @[JSON::Field(key: "nine_patch")]
        getter? nine_patch : Bool
        @[JSON::Field(key: "has_pivot")]
        getter? has_pivot : Bool
        getter keys : Array(SliceKey)
        getter user_data : String? = nil

        def initialize(
          @name : String,
          @nine_patch : Bool,
          @has_pivot : Bool,
          @keys : Array(SliceKey),
          @user_data : String? = nil,
        )
        end

        def with_user_data(text : String?) : Slice
          Slice.new(@name, @nine_patch, @has_pivot, @keys, user_data: text)
        end

        def primary_key : SliceKey?
          @keys.first?
        end
      end

      struct TilesetInfo
        include JSON::Serializable

        getter id : UInt32
        getter name : String
        getter tile_count : Int32
        getter tile_width : Int32
        getter tile_height : Int32
        getter base_index : Int32
        @[JSON::Field(key: "zero_is_empty")]
        getter? zero_is_empty : Bool
        @[JSON::Field(key: "embedded")]
        getter? embedded : Bool

        def initialize(
          @id : UInt32,
          @name : String,
          @tile_count : Int32,
          @tile_width : Int32,
          @tile_height : Int32,
          @base_index : Int32 = 1,
          @zero_is_empty : Bool = true,
          @embedded : Bool = false,
        )
        end
      end

      struct Tileset
        getter info : TilesetInfo
        getter tiles : Array(Luster::Image)

        def initialize(@info : TilesetInfo, @tiles : Array(Luster::Image))
        end
      end

      struct Frame
        getter index : Int32
        getter duration_ms : Int32
        getter image : Luster::Image

        def initialize(@index : Int32, @duration_ms : Int32, @image : Luster::Image)
        end
      end

      struct Info
        include JSON::Serializable

        getter path : String?
        getter file_size : Int64
        getter width : Int32
        getter height : Int32
        getter color_depth : Int32
        getter frame_count : Int32
        getter frame_durations_ms : Array(Int32)
        getter layers : Array(Layer)
        getter tags : Array(Tag)
        getter slices : Array(Slice)
        getter tilesets : Array(TilesetInfo)

        def initialize(
          @path : String?,
          @file_size : Int64,
          @width : Int32,
          @height : Int32,
          @color_depth : Int32,
          @frame_count : Int32,
          @frame_durations_ms : Array(Int32),
          @layers : Array(Layer),
          @tags : Array(Tag),
          @slices : Array(Slice),
          @tilesets : Array(TilesetInfo),
        )
        end
      end

      struct Document
        getter width : Int32
        getter height : Int32
        getter color_depth : ColorDepth
        getter layers : Array(Layer)
        getter frames : Array(Frame)
        getter tags : Array(Tag)
        getter slices : Array(Slice)
        getter tilesets : Array(Tileset)

        def initialize(
          @width : Int32,
          @height : Int32,
          @color_depth : ColorDepth,
          @layers : Array(Layer),
          @frames : Array(Frame),
          @tags : Array(Tag),
          @slices : Array(Slice),
          @tilesets : Array(Tileset),
        )
        end

        def info(path : String? = nil, file_size : Int64 = 0_i64) : Info
          Info.new(
            path: path,
            file_size: file_size,
            width: @width,
            height: @height,
            color_depth: @color_depth.value,
            frame_count: @frames.size,
            frame_durations_ms: @frames.map(&.duration_ms),
            layers: @layers,
            tags: @tags,
            slices: @slices,
            tilesets: @tilesets.map(&.info)
          )
        end

        def build_animations(
          frame_names : Array(String),
          default_fps : Float64 = 12.0,
        ) : {Hash(String, Array(String)), Hash(String, Godot::AtlasEmitter::AnimationConfig)}
          if frame_names.size != @frames.size
            raise ValidationError.new("frame_names size (#{frame_names.size}) does not match frame count (#{@frames.size})")
          end
          raise ValidationError.new("Aseprite document has no frames") if @frames.empty?

          animations = {} of String => Array(String)
          configs = {} of String => Godot::AtlasEmitter::AnimationConfig

          if @tags.empty?
            seq = (0...@frames.size).to_a
            animations["default"] = seq.map { |frame_idx| frame_names[frame_idx] }
            configs["default"] = build_animation_config(seq, loop_anim: true, default_fps: default_fps)
            return {animations, configs}
          end

          seen_tags = Set(String).new
          @tags.each do |tag|
            unless seen_tags.add?(tag.name)
              raise ValidationError.new("Duplicate Aseprite tag name '#{tag.name}'")
            end
            if tag.from_frame < 0 || tag.to_frame < tag.from_frame || tag.to_frame >= @frames.size
              raise ValidationError.new("Aseprite tag '#{tag.name}' frame range #{tag.from_frame}..#{tag.to_frame} is out of bounds (0..#{@frames.size - 1})")
            end

            seq = tag.frame_sequence
            animations[tag.name] = seq.map { |frame_idx| frame_names[frame_idx] }
            configs[tag.name] = build_animation_config(seq, loop_anim: tag.loop?, default_fps: default_fps)
          end

          {animations, configs}
        end

        def extract_slice_images : {Array({String, Luster::Image}), Hash(String, Godot::AtlasEmitter::NineSliceConfig)}
          raise ValidationError.new("Aseprite document contains no slices") if @slices.empty?

          images = [] of {String, Luster::Image}
          nine_slices = {} of String => Godot::AtlasEmitter::NineSliceConfig
          seen_names = Set(String).new

          @slices.each do |slice|
            unless seen_names.add?(slice.name)
              raise ValidationError.new("Duplicate Aseprite slice name '#{slice.name}'")
            end
            key = slice.primary_key
            raise ValidationError.new("Aseprite slice '#{slice.name}' has no keys") unless key
            if key.frame < 0 || key.frame >= @frames.size
              raise ValidationError.new("Aseprite slice '#{slice.name}' references out-of-range frame #{key.frame}")
            end

            src = @frames[key.frame].image
            bounds = key.bounds
            if bounds.w <= 0 || bounds.h <= 0
              raise ValidationError.new("Aseprite slice '#{slice.name}' has invalid dimensions #{bounds.w}x#{bounds.h}")
            end

            cropped = crop_image(src, bounds)
            images << {slice.name, cropped}

            if slice.nine_patch? && (ns_cfg = key.nine_slice_config)
              nine_slices[slice.name] = ns_cfg
            end
          end

          {images, nine_slices}
        end

        private def build_animation_config(
          sequence : Array(Int32),
          loop_anim : Bool,
          default_fps : Float64,
        ) : Godot::AtlasEmitter::AnimationConfig
          durations_ms = sequence.map { |frame_idx| Math.max(1, @frames[frame_idx].duration_ms) }
          min_ms = durations_ms.min? || 100
          fps = min_ms > 0 ? (1000.0 / min_ms.to_f64).round(4) : default_fps

          frame_durations : Hash(Int32, Float64)? = nil
          if durations_ms.any? { |dur_ms| dur_ms != min_ms }
            per_frame = {} of Int32 => Float64
            durations_ms.each_with_index do |dur_ms, idx|
              per_frame[idx] = (dur_ms.to_f64 / min_ms.to_f64).round(4)
            end
            frame_durations = per_frame
          end

          Godot::AtlasEmitter::AnimationConfig.new(
            fps: fps,
            loop: loop_anim,
            frame_durations: frame_durations
          )
        end

        private def crop_image(src : Luster::Image, bounds : Rect) : Luster::Image
          cropped = Luster::Image.new(bounds.w, bounds.h, src.color_space)
          src_pix = src.pixels
          dst_pix = cropped.pixels

          y0 = Math.max(0, bounds.y)
          y1 = Math.min(src.height, bounds.bottom)
          x0 = Math.max(0, bounds.x)
          x1 = Math.min(src.width, bounds.right)
          return cropped if x0 >= x1 || y0 >= y1

          copy_w = x1 - x0
          y = y0
          while y < y1
            src_off = (y * src.width + x0) * 4
            dst_off = ((y - bounds.y) * bounds.w + (x0 - bounds.x)) * 4
            src_pix[src_off, copy_w * 4].copy_to(dst_pix + dst_off)
            y += 1
          end

          cropped
        end
      end

      private record RawLayer,
        flags : UInt16,
        type : LayerType,
        child_level : Int32,
        blend_mode : BlendMode,
        opacity : UInt8,
        name : String,
        tileset_index : UInt32?,
        user_data : String? = nil

      private record RawCel,
        layer_index : Int32,
        x : Int32,
        y : Int32,
        opacity : UInt8,
        cel_type : Int32,
        z_index : Int32,
        width : Int32,
        height : Int32,
        linked_frame : Int32,
        pixels : Bytes,
        tilemap_w : Int32,
        tilemap_h : Int32,
        bits_per_tile : Int32,
        mask_id : UInt32,
        mask_x_flip : UInt32,
        mask_y_flip : UInt32,
        mask_diag_flip : UInt32,
        tilemap_bytes : Bytes

      private record ParsedTileset,
        info : TilesetInfo,
        pixel_bytes : Bytes,
        pixel_depth : ColorDepth,
        external_file_id : UInt32? = nil,
        external_tileset_id : UInt32? = nil

      private record ParsedData,
        width : Int32,
        height : Int32,
        color_depth : ColorDepth,
        transparent_index : UInt8,
        layers : Array(Layer),
        frame_durations : Array(Int32),
        frame_cels : Array(Array(RawCel)),
        frame_palettes : Array(::Slice(UInt8)),
        tags : Array(Tag),
        slices : Array(Slice),
        tilesets : Array(ParsedTileset),
        external_files : Hash(UInt32, String)

      private struct ByteCursor
        getter pos : Int32
        getter data : Bytes

        def initialize(@data : Bytes, @pos : Int32 = 0)
        end

        def seek(new_pos : Int32) : Nil
          if new_pos < 0 || new_pos > @data.size
            raise ValidationError.new("Unexpected EOF while seeking Aseprite stream")
          end
          @pos = new_pos
        end

        def skip(count : Int32) : Nil
          raise ValidationError.new("Unexpected negative skip in Aseprite stream") if count < 0
          seek(@pos + count)
        end

        def remaining : Int32
          @data.size - @pos
        end

        def u8 : UInt8
          ensure_available(1)
          val = @data.unsafe_fetch(@pos)
          @pos += 1
          val
        end

        def u16 : UInt16
          ensure_available(2)
          val = IO::ByteFormat::LittleEndian.decode(UInt16, @data[@pos, 2])
          @pos += 2
          val
        end

        def i16 : Int16
          ensure_available(2)
          val = IO::ByteFormat::LittleEndian.decode(Int16, @data[@pos, 2])
          @pos += 2
          val
        end

        def u32 : UInt32
          ensure_available(4)
          val = IO::ByteFormat::LittleEndian.decode(UInt32, @data[@pos, 4])
          @pos += 4
          val
        end

        def i32 : Int32
          ensure_available(4)
          val = IO::ByteFormat::LittleEndian.decode(Int32, @data[@pos, 4])
          @pos += 4
          val
        end

        def bytes(count : Int32) : Bytes
          raise ValidationError.new("Invalid negative byte read in Aseprite stream") if count < 0
          ensure_available(count)
          slice = @data[@pos, count]
          @pos += count
          slice
        end

        def string : String
          len = u16.to_i32
          raw = bytes(len)
          String.new(raw)
        end

        private def ensure_available(count : Int32) : Nil
          if @pos + count > @data.size
            raise ValidationError.new("Unexpected EOF reading Aseprite file (need #{count} bytes at offset #{@pos}, size #{@data.size})")
          end
        end
      end

      def self.inspect_file(path : String) : Info
        raise ValidationError.new("Aseprite file not found: #{path}") unless File.file?(path)
        bytes = File.read(path).to_slice
        parsed = parse_binary(bytes, decode_pixels: false)
        build_info(parsed, path: path, file_size: bytes.size.to_i64)
      rescue ex : File::Error
        raise Error.new("Cannot inspect '#{path}': #{ex.message}")
      end

      def self.inspect(bytes : Bytes, path : String? = nil) : Info
        parsed = parse_binary(bytes, decode_pixels: false)
        build_info(parsed, path: path, file_size: bytes.size.to_i64)
      end

      def self.read(
        path : String,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
      ) : Document
        raise ValidationError.new("Aseprite file not found: #{path}") unless File.file?(path)
        abs_path = File.expand_path(path)
        visited = Set{abs_path}
        read_internal(
          abs_path,
          only_layers: only_layers,
          exclude_layers: exclude_layers,
          include_hidden: include_hidden,
          visited: visited
        )
      end

      protected def self.read_internal(
        path : String,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
        visited : Set(String) = Set(String).new,
      ) : Document
        bytes = File.read(path).to_slice
        decode_internal(
          bytes,
          only_layers: only_layers,
          exclude_layers: exclude_layers,
          include_hidden: include_hidden,
          base_dir: File.dirname(path),
          visited: visited
        )
      rescue ex : File::Error
        raise Error.new("Cannot read '#{path}': #{ex.message}")
      end

      def self.decode(
        bytes : Bytes,
        only_layers : Array(String)? = nil,
        exclude_layers : Array(String)? = nil,
        include_hidden : Bool = false,
      ) : Document
        decode_internal(
          bytes,
          only_layers: only_layers,
          exclude_layers: exclude_layers,
          include_hidden: include_hidden,
          base_dir: nil,
          visited: Set(String).new
        )
      end

      private def self.decode_internal(
        bytes : Bytes,
        only_layers : Array(String)?,
        exclude_layers : Array(String)?,
        include_hidden : Bool,
        base_dir : String?,
        visited : Set(String),
      ) : Document
        parsed = parse_binary(bytes, decode_pixels: true)
        if dir = base_dir
          parsed = resolve_external_tilesets(parsed, dir, visited)
        end
        tilesets = decode_tilesets(parsed)
        frames = composite_frames(
          parsed,
          only_layers: only_layers,
          exclude_layers: exclude_layers,
          include_hidden: include_hidden
        )

        Document.new(
          width: parsed.width,
          height: parsed.height,
          color_depth: parsed.color_depth,
          layers: parsed.layers,
          frames: frames,
          tags: parsed.tags,
          slices: parsed.slices,
          tilesets: tilesets
        )
      end

      private def self.build_info(parsed : ParsedData, path : String?, file_size : Int64) : Info
        Info.new(
          path: path,
          file_size: file_size,
          width: parsed.width,
          height: parsed.height,
          color_depth: parsed.color_depth.value,
          frame_count: parsed.frame_durations.size,
          frame_durations_ms: parsed.frame_durations,
          layers: parsed.layers,
          tags: parsed.tags,
          slices: parsed.slices,
          tilesets: parsed.tilesets.map(&.info)
        )
      end

      private def self.parse_binary(bytes : Bytes, decode_pixels : Bool) : ParsedData
        if bytes.size < HEADER_BYTES
          raise ValidationError.new("Invalid Aseprite file: expected >= #{HEADER_BYTES}-byte header, got #{bytes.size} bytes")
        end

        cursor = ByteCursor.new(bytes)
        _file_size = cursor.u32
        magic = cursor.u16
        raise ValidationError.new("Invalid Aseprite magic header (expected 0xA5E0)") unless magic == FILE_MAGIC

        frame_count = cursor.u16.to_i32
        width = cursor.u16.to_i32
        height = cursor.u16.to_i32
        raw_depth = cursor.u16.to_i32
        flags = cursor.u32
        default_speed = cursor.u16.to_i32
        cursor.skip(8)
        transparent_index = cursor.u8
        cursor.skip(3)
        _num_colors = cursor.u16
        cursor.skip(94)

        raise ValidationError.new("Invalid Aseprite dimensions #{width}x#{height}") if width <= 0 || height <= 0
        raise ValidationError.new("Aseprite file has 0 frames") if frame_count <= 0

        color_depth = case raw_depth
                      when 32 then ColorDepth::RGBA
                      when 16 then ColorDepth::Grayscale
                      when  8 then ColorDepth::Indexed
                      else
                        raise ValidationError.new("Unsupported Aseprite color depth: #{raw_depth}")
                      end

        layer_opacity_valid = (flags & 0x01_u32) != 0
        group_opacity_valid = (flags & 0x02_u32) != 0

        palette = ::Slice(UInt8).new(256 * 4, 0_u8)
        256.times do |idx|
          gray = idx.to_u8
          off = idx * 4
          palette[off] = gray
          palette[off + 1] = gray
          palette[off + 2] = gray
          palette[off + 3] = 255_u8
        end
        has_modern_palette = false

        raw_layers = [] of RawLayer
        frame_durations = Array(Int32).new(frame_count, default_speed > 0 ? default_speed : 100)
        frame_cels = Array(Array(RawCel)).new(frame_count) { [] of RawCel }
        frame_palettes = Array(::Slice(UInt8)).new(frame_count)
        tags = [] of Tag
        slices = [] of Slice
        parsed_tilesets = [] of ParsedTileset
        external_files = {} of UInt32 => String
        last_target = :none
        pending_tag_indices = Deque(Int32).new

        frame_count.times do |frame_idx|
          raise ValidationError.new("Truncated Aseprite frame #{frame_idx}") if cursor.remaining < 16
          frame_start = cursor.pos
          frame_bytes = checked_u32_to_i32(cursor.u32, "frame size")
          raise ValidationError.new("Invalid Aseprite frame size #{frame_bytes}") if frame_bytes < 16
          frame_end = frame_start + frame_bytes
          raise ValidationError.new("Truncated Aseprite frame #{frame_idx} beyond EOF") if frame_end > bytes.size

          f_magic = cursor.u16
          raise ValidationError.new("Invalid Aseprite frame magic in frame #{frame_idx}") unless f_magic == FRAME_MAGIC

          old_chunks = cursor.u16.to_i32
          duration = cursor.u16.to_i32
          cursor.skip(2)
          new_chunks = checked_u32_to_i32(cursor.u32, "chunk count")
          chunk_count = new_chunks == 0 ? old_chunks : new_chunks
          frame_durations[frame_idx] = duration > 0 ? duration : (default_speed > 0 ? default_speed : 100)
          cloned_palette_for_frame = false

          chunk_count.times do
            break if cursor.pos >= frame_end
            raise ValidationError.new("Truncated chunk header in frame #{frame_idx}") if frame_end - cursor.pos < 6
            chunk_start = cursor.pos
            chunk_size = checked_u32_to_i32(cursor.u32, "chunk size")
            raise ValidationError.new("Invalid chunk size #{chunk_size} in frame #{frame_idx}") if chunk_size < 6
            chunk_end = chunk_start + chunk_size
            raise ValidationError.new("Chunk overflows frame #{frame_idx}") if chunk_end > frame_end

            chunk_type = cursor.u16
            case chunk_type
            when CHUNK_LAYER
              raw_layers << parse_layer_chunk(cursor, chunk_end, layer_opacity_valid)
              last_target = :layer
              pending_tag_indices.clear
            when CHUNK_CEL
              frame_cels[frame_idx] << parse_cel_chunk(cursor, chunk_end, color_depth, decode_pixels)
              last_target = :cel
              pending_tag_indices.clear
            when CHUNK_EXTERNAL_FILES
              parse_external_files_chunk(cursor, external_files)
              last_target = :other
              pending_tag_indices.clear
            when CHUNK_TAGS
              start_idx = tags.size
              parse_tags_chunk(cursor, tags)
              pending_tag_indices.clear
              (start_idx...tags.size).each { |tag_idx| pending_tag_indices << tag_idx }
              last_target = pending_tag_indices.empty? ? :other : :tag
            when CHUNK_PALETTE
              if frame_idx > 0 && !cloned_palette_for_frame
                palette = palette.dup
                cloned_palette_for_frame = true
              end
              has_modern_palette = true
              palette = parse_palette_chunk(cursor, palette)
              last_target = :other
            when CHUNK_OLD_PALETTE_8
              unless has_modern_palette
                if frame_idx > 0 && !cloned_palette_for_frame
                  palette = palette.dup
                  cloned_palette_for_frame = true
                end
                parse_old_palette_chunk(cursor, palette, six_bit: false)
              end
              last_target = :other
            when CHUNK_OLD_PALETTE_6
              unless has_modern_palette
                if frame_idx > 0 && !cloned_palette_for_frame
                  palette = palette.dup
                  cloned_palette_for_frame = true
                end
                parse_old_palette_chunk(cursor, palette, six_bit: true)
              end
              last_target = :other
            when CHUNK_USER_DATA
              ud_text = parse_user_data_chunk(cursor)
              case last_target
              when :layer
                if !raw_layers.empty? && ud_text
                  prev = raw_layers[-1]
                  raw_layers[-1] = RawLayer.new(
                    prev.flags, prev.type, prev.child_level, prev.blend_mode, prev.opacity, prev.name, prev.tileset_index, ud_text
                  )
                end
                last_target = :other
              when :tag
                unless pending_tag_indices.empty?
                  t_idx = pending_tag_indices.shift
                  tags[t_idx] = tags[t_idx].with_user_data(ud_text) if ud_text
                  last_target = :other if pending_tag_indices.empty?
                end
              when :slice
                if !slices.empty? && ud_text
                  slices[-1] = slices[-1].with_user_data(ud_text)
                end
                last_target = :other
              end
            when CHUNK_SLICE
              slices << parse_slice_chunk(cursor)
              last_target = :slice
              pending_tag_indices.clear
            when CHUNK_TILESET
              parsed_tilesets << parse_tileset_chunk(cursor, chunk_end, color_depth, decode_pixels)
              last_target = :other
              pending_tag_indices.clear
            end

            cursor.seek(chunk_end)
          end

          frame_palettes << palette
          cursor.seek(frame_end)
        end

        layers = resolve_layer_hierarchy(raw_layers, group_opacity_valid)

        ParsedData.new(
          width: width,
          height: height,
          color_depth: color_depth,
          transparent_index: transparent_index,
          layers: layers,
          frame_durations: frame_durations,
          frame_cels: frame_cels,
          frame_palettes: frame_palettes,
          tags: tags,
          slices: slices,
          tilesets: parsed_tilesets,
          external_files: external_files
        )
      end

      private def self.parse_layer_chunk(cursor : ByteCursor, chunk_end : Int32, layer_opacity_valid : Bool) : RawLayer
        flags = cursor.u16
        raw_type = cursor.u16.to_i32
        layer_type = case raw_type
                     when 0 then LayerType::Normal
                     when 1 then LayerType::Group
                     when 2 then LayerType::Tilemap
                     else
                       LayerType::Normal
                     end
        child_level = cursor.u16.to_i32
        cursor.skip(4)
        raw_blend = cursor.u16.to_i32
        blend_mode = BlendMode.from_value?(raw_blend) || BlendMode::Normal
        raw_opacity = cursor.u8
        opacity = layer_opacity_valid ? raw_opacity : 255_u8
        cursor.skip(3)
        name = cursor.string
        tileset_idx : UInt32? = nil
        if layer_type.tilemap? && cursor.pos + 4 <= chunk_end
          tileset_idx = cursor.u32
        end

        RawLayer.new(
          flags: flags,
          type: layer_type,
          child_level: child_level,
          blend_mode: blend_mode,
          opacity: opacity,
          name: name,
          tileset_index: tileset_idx
        )
      end

      private def self.resolve_layer_hierarchy(raw_layers : Array(RawLayer), group_opacity_valid : Bool) : Array(Layer)
        layers = Array(Layer).new(raw_layers.size)
        stack = [] of {Int32, String, Bool, UInt8}

        raw_layers.each_with_index do |raw, idx|
          while !stack.empty? && stack.last[0] >= raw.child_level
            stack.pop
          end

          visible = (raw.flags & 0x01_u16) != 0
          background = (raw.flags & 0x08_u16) != 0
          reference = (raw.flags & 0x40_u16) != 0

          parent_path = stack.empty? ? nil : stack.last[1]
          parent_vis = stack.empty? ? true : stack.last[2]
          parent_op = stack.empty? ? 255_u8 : stack.last[3]

          full_path = parent_path ? "#{parent_path}/#{raw.name}" : raw.name
          eff_visible = parent_vis && visible
          eff_opacity = if group_opacity_valid && !stack.empty?
                          ((parent_op.to_u32 * raw.opacity.to_u32 + 127_u32) // 255_u32).to_u8
                        else
                          raw.opacity
                        end

          layers << Layer.new(
            index: idx,
            name: raw.name,
            path: full_path,
            type: raw.type,
            child_level: raw.child_level,
            blend_mode: raw.blend_mode,
            opacity: raw.opacity,
            effective_opacity: eff_opacity,
            visible: visible,
            effectively_visible: eff_visible,
            background: background,
            reference: reference,
            tileset_index: raw.tileset_index,
            user_data: raw.user_data
          )

          if raw.type.group?
            group_op = group_opacity_valid ? eff_opacity : 255_u8
            stack << {raw.child_level, full_path, eff_visible, group_op}
          end
        end

        layers
      end

      private def self.parse_cel_chunk(
        cursor : ByteCursor,
        chunk_end : Int32,
        color_depth : ColorDepth,
        decode_pixels : Bool,
      ) : RawCel
        layer_index = cursor.u16.to_i32
        x = cursor.i16.to_i32
        y = cursor.i16.to_i32
        opacity = cursor.u8
        cel_type = cursor.u16.to_i32
        z_index = cursor.i16.to_i32
        cursor.skip(5)

        empty_bytes = Bytes.empty
        case cel_type
        when 0
          w = cursor.u16.to_i32
          h = cursor.u16.to_i32
          pixels = if decode_pixels
                     expected = checked_pixel_bytes(w, h, color_depth.bytes_per_pixel)
                     raise ValidationError.new("Truncated raw cel pixel data") if cursor.pos + expected > chunk_end
                     cursor.bytes(expected)
                   else
                     empty_bytes
                   end
          RawCel.new(layer_index, x, y, opacity, cel_type, z_index, w, h, -1, pixels, 0, 0, 0, 0_u32, 0_u32, 0_u32, 0_u32, empty_bytes)
        when 1
          linked_frame = cursor.u16.to_i32
          RawCel.new(layer_index, x, y, opacity, cel_type, z_index, 0, 0, linked_frame, empty_bytes, 0, 0, 0, 0_u32, 0_u32, 0_u32, 0_u32, empty_bytes)
        when 2
          w = cursor.u16.to_i32
          h = cursor.u16.to_i32
          pixels = if decode_pixels
                     expected = checked_pixel_bytes(w, h, color_depth.bytes_per_pixel)
                     compressed = cursor.bytes(chunk_end - cursor.pos)
                     inflate_exact(compressed, expected, "cel image")
                   else
                     empty_bytes
                   end
          RawCel.new(layer_index, x, y, opacity, cel_type, z_index, w, h, -1, pixels, 0, 0, 0, 0_u32, 0_u32, 0_u32, 0_u32, empty_bytes)
        when 3
          tw = cursor.u16.to_i32
          th = cursor.u16.to_i32
          bits_per_tile = cursor.u16.to_i32
          mask_id = cursor.u32
          mask_x = cursor.u32
          mask_y = cursor.u32
          mask_diag = cursor.u32
          cursor.skip(10)
          tile_bytes = if decode_pixels
                         unless bits_per_tile.in?(8, 16, 32)
                           raise ValidationError.new("Unsupported Aseprite tilemap bits_per_tile: #{bits_per_tile}")
                         end
                         expected = checked_pixel_bytes(tw, th, bits_per_tile // 8)
                         compressed = cursor.bytes(chunk_end - cursor.pos)
                         inflate_exact(compressed, expected, "tilemap cel")
                       else
                         empty_bytes
                       end
          RawCel.new(layer_index, x, y, opacity, cel_type, z_index, 0, 0, -1, empty_bytes, tw, th, bits_per_tile, mask_id, mask_x, mask_y, mask_diag, tile_bytes)
        else
          raise ValidationError.new("Unsupported Aseprite cel type: #{cel_type}")
        end
      end

      private def self.parse_tags_chunk(cursor : ByteCursor, tags : Array(Tag)) : Nil
        num_tags = cursor.u16.to_i32
        cursor.skip(8)
        num_tags.times do
          from_frame = cursor.u16.to_i32
          to_frame = cursor.u16.to_i32
          raw_dir = cursor.u8.to_i32
          direction = LoopDirection.from_value?(raw_dir) || LoopDirection::Forward
          repeat = cursor.u16.to_i32
          cursor.skip(10)
          name = cursor.string
          tags << Tag.new(
            name: name,
            from_frame: from_frame,
            to_frame: to_frame,
            direction: direction,
            repeat: repeat
          )
        end
      end

      private def self.checked_u32_to_i32(val : UInt32, label : String) : Int32
        raise ValidationError.new("Invalid Aseprite #{label} (#{val})") if val > Int32::MAX.to_u32
        val.to_i32
      end

      private def self.parse_palette_chunk(cursor : ByteCursor, existing : ::Slice(UInt8)) : ::Slice(UInt8)
        new_size = checked_u32_to_i32(cursor.u32, "palette size")
        first_idx = checked_u32_to_i32(cursor.u32, "palette first index")
        last_idx = checked_u32_to_i32(cursor.u32, "palette last index")
        cursor.skip(8)

        if new_size < 0 || first_idx < 0 || new_size > 65_536 || last_idx > 65_535
          raise ValidationError.new("Invalid Aseprite palette chunk range (#{first_idx}..#{last_idx}, size=#{new_size})")
        end
        if last_idx >= first_idx && (last_idx - first_idx + 1).to_i64 * 6_i64 > cursor.remaining.to_i64
          raise ValidationError.new("Truncated Aseprite palette chunk payload")
        end
        needed = Math.max(existing.size // 4, Math.max(new_size, last_idx + 1))
        palette = if needed * 4 > existing.size
                    buf = ::Slice(UInt8).new(needed * 4, 0_u8)
                    existing.copy_to(buf)
                    buf
                  else
                    existing
                  end

        (first_idx..last_idx).each do |idx|
          entry_flags = cursor.u16
          r = cursor.u8
          g = cursor.u8
          b = cursor.u8
          a = cursor.u8
          _name = (entry_flags & 0x01_u16) != 0 ? cursor.string : nil
          if idx >= 0
            off = idx * 4
            palette[off] = r
            palette[off + 1] = g
            palette[off + 2] = b
            palette[off + 3] = a
          end
        end

        palette
      end

      private def self.parse_old_palette_chunk(cursor : ByteCursor, palette : ::Slice(UInt8), six_bit : Bool) : Nil
        num_packets = cursor.u16.to_i32
        cur_idx = 0
        num_packets.times do
          cur_idx += cursor.u8.to_i32
          raw_count = cursor.u8.to_i32
          count = raw_count == 0 ? 256 : raw_count
          count.times do
            r = cursor.u8
            g = cursor.u8
            b = cursor.u8
            if six_bit
              raise ValidationError.new("Invalid 6-bit Aseprite palette channel value") if r > 63_u8 || g > 63_u8 || b > 63_u8
              r = ((r.to_u32 * 255_u32) // 63_u32).to_u8
              g = ((g.to_u32 * 255_u32) // 63_u32).to_u8
              b = ((b.to_u32 * 255_u32) // 63_u32).to_u8
            end
            if cur_idx < palette.size // 4
              off = cur_idx * 4
              palette[off] = r
              palette[off + 1] = g
              palette[off + 2] = b
              palette[off + 3] = 255_u8
            end
            cur_idx += 1
          end
        end
      end

      private def self.parse_slice_chunk(cursor : ByteCursor) : Slice
        num_keys = checked_u32_to_i32(cursor.u32, "slice key count")
        flags = cursor.u32
        cursor.skip(4)
        name = cursor.string

        nine_patch = (flags & 0x01_u32) != 0
        has_pivot = (flags & 0x02_u32) != 0
        min_key_bytes = 20_i64 + (nine_patch ? 16_i64 : 0_i64) + (has_pivot ? 8_i64 : 0_i64)
        if num_keys.to_i64 * min_key_bytes > cursor.remaining.to_i64
          raise ValidationError.new("Truncated Aseprite slice chunk payload")
        end

        keys = Array(SliceKey).new(num_keys) do
          frame = checked_u32_to_i32(cursor.u32, "slice key frame")
          x = cursor.i32
          y = cursor.i32
          w = checked_u32_to_i32(cursor.u32, "slice width")
          h = checked_u32_to_i32(cursor.u32, "slice height")

          center : Rect? = nil
          if nine_patch
            cx = cursor.i32
            cy = cursor.i32
            cw = cursor.u32.to_i32
            ch = cursor.u32.to_i32
            center = Rect.new(cx, cy, cw, ch)
          end

          px : Int32? = nil
          py : Int32? = nil
          if has_pivot
            px = cursor.i32
            py = cursor.i32
          end

          SliceKey.new(frame: frame, bounds: Rect.new(x, y, w, h), center: center, pivot_x: px, pivot_y: py)
        end

        Slice.new(name: name, nine_patch: nine_patch, has_pivot: has_pivot, keys: keys)
      end

      private def self.parse_external_files_chunk(cursor : ByteCursor, external_files : Hash(UInt32, String)) : Nil
        num_entries = checked_u32_to_i32(cursor.u32, "external files count")
        cursor.skip(8)
        if num_entries.to_i64 * 14_i64 > cursor.remaining.to_i64
          raise ValidationError.new("Truncated Aseprite external files chunk payload")
        end
        num_entries.times do
          id = cursor.u32
          _entry_type = cursor.u8
          cursor.skip(7)
          filename = cursor.string
          external_files[id] = filename
        end
      end

      private def self.parse_user_data_chunk(cursor : ByteCursor) : String?
        flags = cursor.u32
        text = (flags & 0x01_u32) != 0 ? cursor.string : nil
        cursor.skip(4) if (flags & 0x02_u32) != 0
        text
      end

      private def self.resolve_external_tilesets(
        parsed : ParsedData,
        base_dir : String,
        visited : Set(String),
      ) : ParsedData
        return parsed if parsed.tilesets.all?(&.info.embedded?)

        resolved = parsed.tilesets.map do |raw_ts|
          if raw_ts.info.embedded? || raw_ts.external_file_id.nil?
            next raw_ts
          end

          ext_file_id = raw_ts.external_file_id
          ext_rel = ext_file_id ? parsed.external_files[ext_file_id]? : nil
          next raw_ts unless ext_rel

          ext_path = File.expand_path(ext_rel, base_dir)
          next raw_ts if !File.file?(ext_path) || visited.includes?(ext_path)

          next_visited = visited.dup
          next_visited << ext_path
          ext_doc = read_internal(ext_path, visited: next_visited)
          ext_ts_id = raw_ts.external_tileset_id || 0_u32
          ext_ts = ext_doc.tilesets.find { |cand| cand.info.id == ext_ts_id } || ext_doc.tilesets.first?
          next raw_ts if ext_ts.nil? || !ext_ts.info.embedded? || ext_ts.tiles.empty?

          tw = ext_ts.info.tile_width
          th = ext_ts.info.tile_height
          tile_bytes = tw * th * 4
          stacked = Bytes.new(ext_ts.tiles.size * tile_bytes, 0_u8)
          ext_ts.tiles.each_with_index do |tile_img, idx|
            luster_to_rgba8(tile_img, stacked[idx * tile_bytes, tile_bytes])
          end

          new_info = TilesetInfo.new(
            id: raw_ts.info.id,
            name: raw_ts.info.name.empty? ? ext_ts.info.name : raw_ts.info.name,
            tile_count: ext_ts.tiles.size,
            tile_width: tw,
            tile_height: th,
            base_index: raw_ts.info.base_index,
            zero_is_empty: ext_ts.info.zero_is_empty?,
            embedded: true
          )
          ParsedTileset.new(info: new_info, pixel_bytes: stacked, pixel_depth: ColorDepth::RGBA)
        end

        ParsedData.new(
          width: parsed.width,
          height: parsed.height,
          color_depth: parsed.color_depth,
          transparent_index: parsed.transparent_index,
          layers: parsed.layers,
          frame_durations: parsed.frame_durations,
          frame_cels: parsed.frame_cels,
          frame_palettes: parsed.frame_palettes,
          tags: parsed.tags,
          slices: parsed.slices,
          tilesets: resolved,
          external_files: parsed.external_files
        )
      end

      private def self.luster_to_rgba8(image : Luster::Image, dst : Bytes) : Nil
        pix = image.pixels
        srgb = image.color_space.srgb?
        count = image.width * image.height
        i = 0
        while i < count
          off = i * 4
          r_f = srgb ? Luster::ColorSpace.linear_to_srgb(pix[off]) : pix[off]
          g_f = srgb ? Luster::ColorSpace.linear_to_srgb(pix[off + 1]) : pix[off + 1]
          b_f = srgb ? Luster::ColorSpace.linear_to_srgb(pix[off + 2]) : pix[off + 2]
          a_f = pix[off + 3]
          dst[off] = (r_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          dst[off + 1] = (g_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          dst[off + 2] = (b_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          dst[off + 3] = (a_f * 255.0_f32 + 0.5_f32).clamp(0.0_f32, 255.0_f32).to_u8
          i += 1
        end
      end

      private def self.parse_tileset_chunk(
        cursor : ByteCursor,
        chunk_end : Int32,
        color_depth : ColorDepth,
        decode_pixels : Bool,
      ) : ParsedTileset
        id = cursor.u32
        flags = cursor.u32
        num_tiles = checked_u32_to_i32(cursor.u32, "tileset count")
        tile_w = cursor.u16.to_i32
        tile_h = cursor.u16.to_i32
        base_index = cursor.i16.to_i32
        cursor.skip(14)
        name = cursor.string

        has_external = (flags & 0x01_u32) != 0
        embedded = (flags & 0x02_u32) != 0
        zero_is_empty = (flags & 0x04_u32) != 0

        external_file_id : UInt32? = nil
        external_tileset_id : UInt32? = nil
        if has_external && cursor.pos + 8 <= chunk_end
          external_file_id = cursor.u32
          external_tileset_id = cursor.u32
        end

        pixel_bytes = Bytes.empty
        if embedded && cursor.pos + 4 <= chunk_end
          comp_len = cursor.u32.to_i32
          if decode_pixels && num_tiles > 0 && tile_w > 0 && tile_h > 0
            raise ValidationError.new("Invalid Aseprite tileset compressed size #{comp_len}") if comp_len < 0 || cursor.pos + comp_len > chunk_end
            expected = checked_pixel_bytes(tile_w, tile_h.to_i64 * num_tiles.to_i64, color_depth.bytes_per_pixel)
            compressed = cursor.bytes(comp_len)
            pixel_bytes = inflate_exact(compressed, expected, "tileset '#{name}'")
          end
        end

        info = TilesetInfo.new(
          id: id,
          name: name,
          tile_count: num_tiles,
          tile_width: tile_w,
          tile_height: tile_h,
          base_index: base_index,
          zero_is_empty: zero_is_empty,
          embedded: embedded
        )
        ParsedTileset.new(
          info: info,
          pixel_bytes: pixel_bytes,
          pixel_depth: color_depth,
          external_file_id: external_file_id,
          external_tileset_id: external_tileset_id
        )
      end

      private def self.decode_tilesets(parsed : ParsedData) : Array(Tileset)
        base_palette = parsed.frame_palettes.first? || ::Slice(UInt8).empty
        parsed.tilesets.map do |raw_ts|
          info = raw_ts.info
          tiles = if info.embedded? && !raw_ts.pixel_bytes.empty? && info.tile_width > 0 && info.tile_height > 0
                    tile_rgba_bytes = info.tile_width * info.tile_height
                    bpp = raw_ts.pixel_depth.bytes_per_pixel
                    tile_raw_bytes = tile_rgba_bytes * bpp
                    Array(Luster::Image).new(info.tile_count) do |tile_idx|
                      tile_slice = raw_ts.pixel_bytes[tile_idx * tile_raw_bytes, tile_raw_bytes]
                      rgba = decode_pixels_to_rgba8(
                        tile_slice,
                        info.tile_width,
                        info.tile_height,
                        raw_ts.pixel_depth,
                        base_palette,
                        parsed.transparent_index,
                        is_background: false
                      )
                      rgba8_to_luster(rgba, info.tile_width, info.tile_height)
                    end
                  else
                    [] of Luster::Image
                  end
          Tileset.new(info: info, tiles: tiles)
        end
      end

      private def self.composite_frames(
        parsed : ParsedData,
        only_layers : Array(String)?,
        exclude_layers : Array(String)?,
        include_hidden : Bool,
      ) : Array(Frame)
        only_set = only_layers ? only_layers.to_set : nil
        exclude_set = exclude_layers ? exclude_layers.to_set : nil

        tileset_by_id = {} of UInt32 => ParsedTileset
        parsed.tilesets.each do |tileset|
          tileset_by_id[tileset.info.id] = tileset
        end

        frames = Array(Frame).new(parsed.frame_cels.size)
        pixel_count = parsed.width * parsed.height

        parsed.frame_cels.each_with_index do |cels, frame_idx|
          canvas = Bytes.new(pixel_count * 4, 0_u8)
          frame_palette = parsed.frame_palettes[frame_idx]

          sorted_cels = cels.sort_by do |cel|
            {cel.layer_index + cel.z_index, cel.z_index, cel.layer_index}
          end

          sorted_cels.each do |cel|
            layer = parsed.layers[cel.layer_index]?
            next unless layer
            next if layer.type.group?
            next if layer.reference? && !include_hidden
            next if !include_hidden && !layer.effectively_visible?
            next unless layer_selected?(layer, only_set, exclude_set)

            resolved = resolve_linked_cel(parsed.frame_cels, cel, frame_idx)
            next unless resolved

            combined_opacity = ((layer.effective_opacity.to_u32 * cel.opacity.to_u32 + 127_u32) // 255_u32).to_u8
            next if combined_opacity == 0_u8

            if resolved.cel_type == 3
              ts_id = layer.tileset_index || 0_u32
              tileset = (ts_id <= Int32::MAX.to_u32 ? parsed.tilesets[ts_id.to_i32]? : nil) || tileset_by_id[ts_id]?
              if tileset
                composite_tilemap_cel(
                  canvas,
                  parsed.width,
                  parsed.height,
                  resolved,
                  tileset,
                  tileset.pixel_depth,
                  frame_palette,
                  parsed.transparent_index,
                  layer.blend_mode,
                  combined_opacity
                )
              end
            elsif resolved.width > 0 && resolved.height > 0 && !resolved.pixels.empty?
              rgba = decode_pixels_to_rgba8(
                resolved.pixels,
                resolved.width,
                resolved.height,
                parsed.color_depth,
                frame_palette,
                parsed.transparent_index,
                is_background: layer.background?
              )
              composite_rgba_buffer(
                canvas,
                parsed.width,
                parsed.height,
                rgba,
                resolved.x,
                resolved.y,
                resolved.width,
                resolved.height,
                layer.blend_mode,
                combined_opacity
              )
            end
          end

          img = rgba8_to_luster(canvas, parsed.width, parsed.height)
          frames << Frame.new(index: frame_idx, duration_ms: parsed.frame_durations[frame_idx], image: img)
        end

        frames
      end

      private def self.layer_selected?(layer : Layer, only_set : Set(String)?, exclude_set : Set(String)?) : Bool
        ancestors = ancestor_tokens(layer)
        if excl = exclude_set
          return false if ancestors.any? { |token| excl.includes?(token) }
        end
        if only = only_set
          return ancestors.any? { |token| only.includes?(token) }
        end
        true
      end

      private def self.ancestor_tokens(layer : Layer) : Array(String)
        tokens = [layer.name, layer.path]
        parts = layer.path.split('/')
        if parts.size > 1
          acc = ""
          parts[0..-2].each do |part|
            tokens << part
            acc = acc.empty? ? part : "#{acc}/#{part}"
            tokens << acc unless tokens.includes?(acc)
          end
        end
        tokens
      end

      private def self.resolve_linked_cel(
        frame_cels : Array(Array(RawCel)),
        cel : RawCel,
        current_frame : Int32,
      ) : RawCel?
        cur = cel
        hops = 0
        while cur.cel_type == 1
          target_frame = cur.linked_frame
          if target_frame < 0 || target_frame >= current_frame || target_frame >= frame_cels.size
            raise ValidationError.new("Invalid Aseprite linked cel reference to frame #{target_frame} from frame #{current_frame}")
          end
          linked = frame_cels[target_frame].find { |candidate| candidate.layer_index == cur.layer_index }
          return unless linked
          cur = linked
          hops += 1
          raise ValidationError.new("Cyclic linked cel detected in Aseprite frame #{current_frame}") if hops > frame_cels.size
        end
        cur
      end

      private def self.decode_pixels_to_rgba8(
        src : Bytes,
        width : Int32,
        height : Int32,
        color_depth : ColorDepth,
        palette : ::Slice(UInt8),
        transparent_index : UInt8,
        is_background : Bool,
      ) : Bytes
        count = width * height
        return src[0, count * 4] if color_depth.rgba?

        rgba = Bytes.new(count * 4, 0_u8)

        case color_depth
        in .rgba?
          # Returned above without allocation.
        in .grayscale?
          idx = 0
          while idx < count
            v = src[idx * 2]
            a = src[idx * 2 + 1]
            off = idx * 4
            rgba[off] = v
            rgba[off + 1] = v
            rgba[off + 2] = v
            rgba[off + 3] = a
            idx += 1
          end
        in .indexed?
          pal_count = palette.size // 4
          idx = 0
          while idx < count
            pal_idx = src[idx].to_i32
            off = idx * 4
            if !is_background && src[idx] == transparent_index
              rgba[off] = 0_u8
              rgba[off + 1] = 0_u8
              rgba[off + 2] = 0_u8
              rgba[off + 3] = 0_u8
            elsif pal_idx < pal_count
              poff = pal_idx * 4
              rgba[off] = palette[poff]
              rgba[off + 1] = palette[poff + 1]
              rgba[off + 2] = palette[poff + 2]
              rgba[off + 3] = palette[poff + 3]
            end
            idx += 1
          end
        end

        rgba
      end

      private def self.composite_tilemap_cel(
        canvas : Bytes,
        canvas_w : Int32,
        canvas_h : Int32,
        cel : RawCel,
        tileset : ParsedTileset,
        color_depth : ColorDepth,
        palette : ::Slice(UInt8),
        transparent_index : UInt8,
        blend_mode : BlendMode,
        opacity : UInt8,
      ) : Nil
        info = tileset.info
        return if tileset.pixel_bytes.empty? || !info.embedded?
        tw = info.tile_width
        th = info.tile_height
        return if tw <= 0 || th <= 0

        bpp = color_depth.bytes_per_pixel
        tile_raw_bytes = tw * th * bpp
        stride_bytes = cel.bits_per_tile // 8
        flipped_buf : Bytes? = nil

        cel.tilemap_h.times do |tile_y|
          cel.tilemap_w.times do |tile_x|
            t_idx = (tile_y * cel.tilemap_w + tile_x) * stride_bytes
            raw_val = case stride_bytes
                      when 1 then cel.tilemap_bytes[t_idx].to_u32
                      when 2 then IO::ByteFormat::LittleEndian.decode(UInt16, cel.tilemap_bytes[t_idx, 2]).to_u32
                      when 4 then IO::ByteFormat::LittleEndian.decode(UInt32, cel.tilemap_bytes[t_idx, 4])
                      else        0_u32
                      end

            tile_id = (raw_val & cel.mask_id).to_i32
            next if info.zero_is_empty? && tile_id == 0
            next if tile_id < 0 || tile_id >= info.tile_count

            tile_slice = tileset.pixel_bytes[tile_id * tile_raw_bytes, tile_raw_bytes]
            tile_rgba = decode_pixels_to_rgba8(
              tile_slice,
              tw,
              th,
              color_depth,
              palette,
              transparent_index,
              is_background: false
            )

            flip_x = (raw_val & cel.mask_x_flip) != 0_u32
            flip_y = (raw_val & cel.mask_y_flip) != 0_u32
            flip_d = (raw_val & cel.mask_diag_flip) != 0_u32

            src_buf = if !flip_x && !flip_y && !flip_d
                        tile_rgba
                      else
                        buf = flipped_buf ||= Bytes.new(tw * th * 4, 0_u8)
                        buf.fill(0_u8)
                        y = 0
                        while y < th
                          x = 0
                          while x < tw
                            sx = flip_d ? y : x
                            sy = flip_d ? x : y
                            sx = tw - 1 - sx if flip_x
                            sy = th - 1 - sy if flip_y
                            if sx >= 0 && sx < tw && sy >= 0 && sy < th
                              p_off = (sy * tw + sx) * 4
                              d_off = (y * tw + x) * 4
                              buf[d_off] = tile_rgba[p_off]
                              buf[d_off + 1] = tile_rgba[p_off + 1]
                              buf[d_off + 2] = tile_rgba[p_off + 2]
                              buf[d_off + 3] = tile_rgba[p_off + 3]
                            end
                            x += 1
                          end
                          y += 1
                        end
                        buf
                      end

            composite_rgba_buffer(
              canvas,
              canvas_w,
              canvas_h,
              src_buf,
              cel.x + tile_x * tw,
              cel.y + tile_y * th,
              tw,
              th,
              blend_mode,
              opacity
            )
          end
        end
      end

      private def self.composite_rgba_buffer(
        canvas : Bytes,
        canvas_w : Int32,
        canvas_h : Int32,
        src : Bytes,
        x_off : Int32,
        y_off : Int32,
        src_w : Int32,
        src_h : Int32,
        blend_mode : BlendMode,
        opacity : UInt8,
      ) : Nil
        x0 = Math.max(0, x_off)
        y0 = Math.max(0, y_off)
        x1 = Math.min(canvas_w, x_off + src_w)
        y1 = Math.min(canvas_h, y_off + src_h)
        return if x0 >= x1 || y0 >= y1

        op_f = opacity.to_f64 / 255.0
        normal_blend = blend_mode.normal?
        y = y0
        while y < y1
          sy = y - y_off
          x = x0
          while x < x1
            sx = x - x_off
            soff = (sy * src_w + sx) * 4
            sa_raw = src[soff + 3]
            if sa_raw > 0_u8
              sa = (sa_raw.to_f64 / 255.0) * op_f
              doff = (y * canvas_w + x) * 4
              da = canvas[doff + 3].to_f64 / 255.0

              if da == 0.0 || (normal_blend && sa >= 1.0)
                canvas[doff] = src[soff]
                canvas[doff + 1] = src[soff + 1]
                canvas[doff + 2] = src[soff + 2]
                canvas[doff + 3] = (sa * 255.0).round.clamp(0.0, 255.0).to_u8
              elsif normal_blend
                sr = src[soff].to_f64 / 255.0
                sg = src[soff + 1].to_f64 / 255.0
                sb = src[soff + 2].to_f64 / 255.0
                out_a = sa + da * (1.0 - sa)
                if out_a > 1e-6
                  inv_a = 1.0 / out_a
                  da_inv_sa = da * (1.0 - sa)
                  out_r = (sa * sr + da_inv_sa * (canvas[doff].to_f64 / 255.0)) * inv_a
                  out_g = (sa * sg + da_inv_sa * (canvas[doff + 1].to_f64 / 255.0)) * inv_a
                  out_b = (sa * sb + da_inv_sa * (canvas[doff + 2].to_f64 / 255.0)) * inv_a

                  canvas[doff] = (out_r * 255.0).round.clamp(0.0, 255.0).to_u8
                  canvas[doff + 1] = (out_g * 255.0).round.clamp(0.0, 255.0).to_u8
                  canvas[doff + 2] = (out_b * 255.0).round.clamp(0.0, 255.0).to_u8
                  canvas[doff + 3] = (out_a * 255.0).round.clamp(0.0, 255.0).to_u8
                end
              else
                sr = src[soff].to_f64 / 255.0
                sg = src[soff + 1].to_f64 / 255.0
                sb = src[soff + 2].to_f64 / 255.0
                dr = canvas[doff].to_f64 / 255.0
                dg = canvas[doff + 1].to_f64 / 255.0
                db = canvas[doff + 2].to_f64 / 255.0

                br, bg, bb = if blend_mode.hue? || blend_mode.saturation? || blend_mode.color? || blend_mode.luminosity?
                               blend_hsl_rgb(blend_mode, dr, dg, db, sr, sg, sb)
                             else
                               {
                                 blend_channel(blend_mode, dr, sr),
                                 blend_channel(blend_mode, dg, sg),
                                 blend_channel(blend_mode, db, sb),
                               }
                             end

                # Porter-Duff source-over with backdrop-blended foreground color.
                mr = (1.0 - da) * sr + da * br
                mg = (1.0 - da) * sg + da * bg
                mb = (1.0 - da) * sb + da * bb

                out_a = sa + da * (1.0 - sa)
                if out_a > 1e-6
                  inv_a = 1.0 / out_a
                  da_inv_sa = da * (1.0 - sa)
                  out_r = (sa * mr + da_inv_sa * dr) * inv_a
                  out_g = (sa * mg + da_inv_sa * dg) * inv_a
                  out_b = (sa * mb + da_inv_sa * db) * inv_a

                  canvas[doff] = (out_r * 255.0).round.clamp(0.0, 255.0).to_u8
                  canvas[doff + 1] = (out_g * 255.0).round.clamp(0.0, 255.0).to_u8
                  canvas[doff + 2] = (out_b * 255.0).round.clamp(0.0, 255.0).to_u8
                  canvas[doff + 3] = (out_a * 255.0).round.clamp(0.0, 255.0).to_u8
                end
              end
            end
            x += 1
          end
          y += 1
        end
      end

      private def self.blend_channel(mode : BlendMode, b : Float64, s : Float64) : Float64
        case mode
        in .normal?, .hue?, .saturation?, .color?, .luminosity?
          s
        in .multiply?
          b * s
        in .screen?
          b + s - b * s
        in .overlay?
          b < 0.5 ? (2.0 * b * s) : (1.0 - 2.0 * (1.0 - b) * (1.0 - s))
        in .darken?
          Math.min(b, s)
        in .lighten?
          Math.max(b, s)
        in .color_dodge?
          if b == 0.0
            0.0
          elsif s >= 1.0
            1.0
          else
            Math.min(1.0, b / (1.0 - s))
          end
        in .color_burn?
          if b >= 1.0
            1.0
          elsif s == 0.0
            0.0
          else
            1.0 - Math.min(1.0, (1.0 - b) / s)
          end
        in .hard_light?
          s < 0.5 ? (2.0 * b * s) : (1.0 - 2.0 * (1.0 - b) * (1.0 - s))
        in .soft_light?
          if s <= 0.5
            b - (1.0 - 2.0 * s) * b * (1.0 - b)
          else
            d = b <= 0.25 ? (((16.0 * b - 12.0) * b + 4.0) * b) : Math.sqrt(b)
            b + (2.0 * s - 1.0) * (d - b)
          end
        in .difference?
          (b - s).abs
        in .exclusion?
          b + s - 2.0 * b * s
        in .addition?
          Math.min(1.0, b + s)
        in .subtract?
          Math.max(0.0, b - s)
        in .divide?
          s <= 0.0 ? 1.0 : Math.min(1.0, b / s)
        end
      end

      private def self.blend_hsl_rgb(
        mode : BlendMode,
        dr : Float64, dg : Float64, db : Float64,
        sr : Float64, sg : Float64, sb : Float64,
      ) : {Float64, Float64, Float64}
        case mode
        when .hue?
          set_lum(*set_sat(sr, sg, sb, rgb_sat(dr, dg, db)), rgb_lum(dr, dg, db))
        when .saturation?
          set_lum(*set_sat(dr, dg, db, rgb_sat(sr, sg, sb)), rgb_lum(dr, dg, db))
        when .color?
          set_lum(sr, sg, sb, rgb_lum(dr, dg, db))
        when .luminosity?
          set_lum(dr, dg, db, rgb_lum(sr, sg, sb))
        else
          {sr, sg, sb}
        end
      end

      private def self.rgb_lum(r : Float64, g : Float64, b : Float64) : Float64
        0.3 * r + 0.59 * g + 0.11 * b
      end

      private def self.rgb_sat(r : Float64, g : Float64, b : Float64) : Float64
        Math.max(r, Math.max(g, b)) - Math.min(r, Math.min(g, b))
      end

      private def self.clip_color(r : Float64, g : Float64, b : Float64) : {Float64, Float64, Float64}
        l = rgb_lum(r, g, b)
        n = Math.min(r, Math.min(g, b))
        x = Math.max(r, Math.max(g, b))
        if n < 0.0 && (l - n) > 1e-9
          f = l / (l - n)
          r = l + (r - l) * f
          g = l + (g - l) * f
          b = l + (b - l) * f
        end
        if x > 1.0 && (x - l) > 1e-9
          f = (1.0 - l) / (x - l)
          r = l + (r - l) * f
          g = l + (g - l) * f
          b = l + (b - l) * f
        end
        {r.clamp(0.0, 1.0), g.clamp(0.0, 1.0), b.clamp(0.0, 1.0)}
      end

      private def self.set_lum(r : Float64, g : Float64, b : Float64, l : Float64) : {Float64, Float64, Float64}
        d = l - rgb_lum(r, g, b)
        clip_color(r + d, g + d, b + d)
      end

      private def self.set_sat(r : Float64, g : Float64, b : Float64, s : Float64) : {Float64, Float64, Float64}
        vals = [r, g, b]
        order = [0, 1, 2].sort_by! { |idx| vals[idx] }
        min_i, mid_i, max_i = order[0], order[1], order[2]
        if vals[max_i] > vals[min_i]
          vals[mid_i] = ((vals[mid_i] - vals[min_i]) * s) / (vals[max_i] - vals[min_i])
          vals[max_i] = s
        else
          vals[mid_i] = 0.0
          vals[max_i] = 0.0
        end
        vals[min_i] = 0.0
        {vals[0], vals[1], vals[2]}
      end

      private def self.rgba8_to_luster(rgba : Bytes, width : Int32, height : Int32) : Luster::Image
        img = Luster::Image.new(width, height, Luster::ColorSpace::SRGB)
        pix = img.pixels
        lut = Luster::ColorSpaceLUT::SRGB_U8
        count = width * height
        i = 0
        while i < count
          off = i * 4
          pix[off] = lut.unsafe_fetch(rgba.unsafe_fetch(off).to_i32)
          pix[off + 1] = lut.unsafe_fetch(rgba.unsafe_fetch(off + 1).to_i32)
          pix[off + 2] = lut.unsafe_fetch(rgba.unsafe_fetch(off + 2).to_i32)
          pix[off + 3] = rgba.unsafe_fetch(off + 3).to_f32 / 255.0_f32
          i += 1
        end
        img
      end

      private def self.checked_pixel_bytes(w : Int32 | Int64, h : Int32 | Int64, bpp : Int32) : Int32
        raise ValidationError.new("Invalid Aseprite bitmap dimensions #{w}x#{h}") if w <= 0 || h <= 0
        total = w.to_i64 * h.to_i64 * bpp.to_i64
        if total <= 0 || total > 256_i64 * 1024_i64 * 1024_i64
          raise ValidationError.new("Aseprite bitmap exceeds 256 MB safety limit (#{w}x#{h}, bpp=#{bpp})")
        end
        total.to_i32
      end

      private def self.inflate_exact(compressed : Bytes, expected_len : Int32, label : String) : Bytes
        io = IO::Memory.new(compressed, writable: false)
        buf = Bytes.new(expected_len)
        Compress::Zlib::Reader.open(io) do |zlib|
          offset = 0
          while offset < expected_len
            n = zlib.read(buf[offset, expected_len - offset])
            break if n == 0
            offset += n
          end
          if offset != expected_len
            raise ValidationError.new("Truncated zlib stream for Aseprite #{label}: expected #{expected_len} bytes, got #{offset}")
          end
        end
        buf
      rescue ex : Compress::Zlib::Error
        raise ValidationError.new("Corrupt zlib stream for Aseprite #{label}: #{ex.message}")
      end
    end
  end
end
