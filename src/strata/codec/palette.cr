require "json"
require "luster"
require "../atlas/rgba8"
require "../errors"

module Strata
  module Codec
    # Pure-Crystal palette loader supporting `.hex`, `.gpl`, `.pal` (JASC-PAL), `.json`, and `.png`.
    class Palette
      MAX_PNG_COLORS = 1024

      getter colors : Array({UInt8, UInt8, UInt8})
      getter source_label : String

      @rgb_set : Set(UInt32)
      @oklab_cache : Array({Float32, Float32, Float32})? = nil

      def initialize(@colors : Array({UInt8, UInt8, UInt8}), @source_label : String = "<palette>")
        raise ValidationError.new("Palette '#{@source_label}' cannot be empty") if @colors.empty?
        set = Set(UInt32).new(@colors.size)
        @colors.each { |(r, g, b)| set << Palette.pack_rgb(r, g, b) }
        @rgb_set = set
      end

      def size : Int32
        @colors.size
      end

      def contains_rgb?(r : UInt8, g : UInt8, b : UInt8) : Bool
        @rgb_set.includes?(Palette.pack_rgb(r, g, b))
      end

      def oklab_entries : Array({Float32, Float32, Float32})
        if cached = @oklab_cache
          return cached
        end
        srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)
        entries = @colors.map { |(r, g, b)| Palette.rgb_to_oklab(r, g, b, srgb_lut) }
        @oklab_cache = entries
        entries
      end

      def self.load_file(path : String) : Palette
        raise ValidationError.new("Palette file not found: '#{path}'") unless File.file?(path)
        ext = File.extname(path).downcase
        case ext
        when ".hex"  then parse_hex(File.read(path), path)
        when ".gpl"  then parse_gpl(File.read(path), path)
        when ".pal"  then parse_jasc_pal(File.read(path), path)
        when ".json" then parse_json(File.read(path), path)
        when ".png"  then load_png(path)
        else
          raise ValidationError.new("Unsupported palette format '#{ext}' in '#{path}' (expected .hex, .gpl, .pal, .json, or .png)")
        end
      rescue ex : ValidationError
        raise ex
      rescue ex : JSON::ParseException | File::Error | ArgumentError
        raise ValidationError.new("Failed to load palette '#{path}': #{ex.message}")
      end

      def self.parse_hex(content : String, source_label : String = "<hex>") : Palette
        colors = [] of {UInt8, UInt8, UInt8}
        seen = Set(UInt32).new

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?("//") || line.starts_with?(';')
          # Allow "# comment" lines while still accepting "#RRGGBB" / "#RGB" hex tokens.
          if line.starts_with?('#') && (line.size == 1 || line[1].ascii_whitespace?)
            next
          end
          rgb = parse_hex_color(line, source_label)
          key = pack_rgb(rgb[0], rgb[1], rgb[2])
          colors << rgb if seen.add?(key)
        end

        new(colors, source_label)
      end

      def self.parse_gpl(content : String, source_label : String = "<gpl>") : Palette
        colors = [] of {UInt8, UInt8, UInt8}
        seen = Set(UInt32).new
        saw_header = false

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?('#')
          unless saw_header
            if line == "GIMP Palette"
              saw_header = true
              next
            end
            raise ValidationError.new("Invalid GPL palette '#{source_label}' (missing 'GIMP Palette' header)")
          end
          next if line.starts_with?("Name:") || line.starts_with?("Columns:")

          parts = line.split(/\s+/, remove_empty: true)
          unless parts.size >= 3
            raise ValidationError.new("Malformed GPL color entry '#{line}' in '#{source_label}'")
          end
          r = parse_byte_decimal(parts[0], source_label)
          g = parse_byte_decimal(parts[1], source_label)
          b = parse_byte_decimal(parts[2], source_label)
          key = pack_rgb(r, g, b)
          colors << {r, g, b} if seen.add?(key)
        end

        raise ValidationError.new("Invalid GPL palette '#{source_label}' (missing 'GIMP Palette' header)") unless saw_header
        new(colors, source_label)
      end

      def self.parse_jasc_pal(content : String, source_label : String = "<pal>") : Palette
        lines = content.each_line.map(&.strip).reject(&.empty?).to_a
        if lines.size < 3 || lines[0] != "JASC-PAL"
          raise ValidationError.new("Invalid JASC-PAL palette '#{source_label}' (expected 'JASC-PAL' header)")
        end
        count = lines[2].to_i32? || raise ValidationError.new("Invalid JASC-PAL color count '#{lines[2]}' in '#{source_label}'")
        raise ValidationError.new("JASC-PAL color count must be positive in '#{source_label}'") if count <= 0
        if lines.size < 3 + count
          raise ValidationError.new("JASC-PAL palette '#{source_label}' expected #{count} colors, got #{lines.size - 3}")
        end

        colors = [] of {UInt8, UInt8, UInt8}
        seen = Set(UInt32).new
        count.times do |idx|
          entry = lines[3 + idx]
          parts = entry.split(/\s+/, remove_empty: true)
          unless parts.size == 3
            raise ValidationError.new("Malformed JASC-PAL color '#{entry}' in '#{source_label}'")
          end
          r = parse_byte_decimal(parts[0], source_label)
          g = parse_byte_decimal(parts[1], source_label)
          b = parse_byte_decimal(parts[2], source_label)
          key = pack_rgb(r, g, b)
          colors << {r, g, b} if seen.add?(key)
        end

        new(colors, source_label)
      end

      def self.parse_json(content : String, source_label : String = "<json>") : Palette
        raw_list = Array(String).from_json(content)
        colors = [] of {UInt8, UInt8, UInt8}
        seen = Set(UInt32).new
        raw_list.each do |token|
          rgb = parse_hex_color(token, source_label)
          key = pack_rgb(rgb[0], rgb[1], rgb[2])
          colors << rgb if seen.add?(key)
        end
        new(colors, source_label)
      end

      def self.load_png(path : String) : Palette
        img = Atlas::Rgba8Image.decode_file(path)
        pix = img.pixels
        total = img.width * img.height
        colors = [] of {UInt8, UInt8, UInt8}
        seen = Set(UInt32).new

        i = 0
        while i < total
          off = i * 4
          if pix[off + 3] > 0_u8
            r = pix[off]
            g = pix[off + 1]
            b = pix[off + 2]
            key = pack_rgb(r, g, b)
            if seen.add?(key)
              if colors.size >= MAX_PNG_COLORS
                raise ValidationError.new("PNG palette '#{path}' exceeds maximum of #{MAX_PNG_COLORS} unique colors")
              end
              colors << {r, g, b}
            end
          end
          i += 1
        end

        new(colors, path)
      end

      def self.parse_hex_color(raw : String, source_label : String = "<hex>") : {UInt8, UInt8, UInt8}
        hex = raw.strip
        hex = hex[1..] if hex.starts_with?('#')
        case hex.size
        when 3, 4
          {parse_nibble(hex[0]), parse_nibble(hex[1]), parse_nibble(hex[2])}
        when 6, 8
          {hex[0, 2].to_u8(16), hex[2, 2].to_u8(16), hex[4, 2].to_u8(16)}
        else
          raise ValidationError.new("Invalid hex color '#{raw}' in '#{source_label}' (expected #RGB, #RGBA, #RRGGBB, or #RRGGBBAA)")
        end
      rescue ex : ArgumentError
        raise ValidationError.new("Invalid hex color '#{raw}' in '#{source_label}': #{ex.message}")
      end

      def self.rgb_to_oklab(
        r : UInt8,
        g : UInt8,
        b : UInt8,
        srgb_lut : ::Slice(Float32),
      ) : {Float32, Float32, Float32}
        lr = srgb_lut.unsafe_fetch(r.to_i32)
        lg = srgb_lut.unsafe_fetch(g.to_i32)
        lb = srgb_lut.unsafe_fetch(b.to_i32)

        l = 0.4122214708_f32 * lr + 0.5363325363_f32 * lg + 0.0514459929_f32 * lb
        m = 0.2119034982_f32 * lr + 0.6806995451_f32 * lg + 0.1073969566_f32 * lb
        s = 0.0883024619_f32 * lr + 0.2817188376_f32 * lg + 0.6299787005_f32 * lb

        l_ = Math.cbrt(l)
        m_ = Math.cbrt(m)
        s_ = Math.cbrt(s)

        {
          0.2104542553_f32 * l_ + 0.7936177850_f32 * m_ - 0.0040720468_f32 * s_,
          1.9779984951_f32 * l_ - 2.4285922050_f32 * m_ + 0.4505937099_f32 * s_,
          0.0259040371_f32 * l_ + 0.7827717662_f32 * m_ - 0.8086757660_f32 * s_,
        }
      end

      def self.pack_rgb(r : UInt8, g : UInt8, b : UInt8) : UInt32
        (r.to_u32 << 16) | (g.to_u32 << 8) | b.to_u32
      end

      private def self.parse_nibble(ch : Char) : UInt8
        ch.to_i(16).to_u8 * 17_u8
      end

      private def self.parse_byte_decimal(token : String, label : String) : UInt8
        val = token.to_i32? || raise ValidationError.new("Invalid channel integer '#{token}' in '#{label}'")
        if val < 0 || val > 255
          raise ValidationError.new("Palette channel value #{val} out of range 0..255 in '#{label}'")
        end
        val.to_u8
      end
    end
  end
end
