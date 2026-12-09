require "crimage"
require "luster"
require "random/secure"
require "./transforms/quantize"

module Strata
  # Shared internal I/O, filesystem traversal, drawing, and escaping utilities.
  module Util
    def self.opaque_alpha?(image : Luster::Image) : Bool
      !image.has_transparency?
    end

    def self.normalize_opaque_alpha(image : Luster::Image) : Luster::Image
      out = image.clone
      pix = out.pixels
      total = out.width * out.height
      i = 0
      while i < total
        pix[i * 4 + 3] = 1.0_f32
        i += 1
      end
      out
    end

    def self.write_image_atomic(
      path : String,
      image : Luster::Image,
      format : Luster::Format,
      quality : Int32,
      quantize_colors : Int32? = nil,
      dither : Bool = true,
      lossless : Bool = false,
      strip_opaque_alpha : Bool = false,
    ) : Nil
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        encoded_image = (strip_opaque_alpha && opaque_alpha?(image)) ? normalize_opaque_alpha(image) : image
        if format.png? && (colors = quantize_colors)
          File.open(tmp, "wb") do |file|
            Transforms::Quantize.write_indexed_png(file, encoded_image, max_colors: colors, dither: dither)
          end
        else
          effective_quality = (format.web_p? && lossless) ? 100 : quality
          {% if Luster.class.methods.any? { |method| method.name == "write" && method.args.any? { |arg| arg.name == "lossless" } } %}
            Luster.write(tmp, encoded_image, format: format, quality: effective_quality, lossless: lossless)
          {% else %}
            Luster.write(tmp, encoded_image, format: format, quality: effective_quality)
          {% end %}
        end
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.file?(tmp)
        raise ex
      end
    end

    def self.write_gray_png_atomic(path : String, image : CrImage::Gray) : Nil
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        File.open(tmp, "wb") do |file|
          CrImage::PNG.write(file, image)
        end
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.file?(tmp)
        raise ex
      end
    end

    def self.write_text_atomic(path : String, content : String) : Nil
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        File.write(tmp, content)
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.file?(tmp)
        raise ex
      end
    end

    def self.collect_files(
      dir : String,
      exts : Set(String),
      recursive : Bool,
      out_files : Array(String),
    ) : Nil
      Dir.children(dir).sort!.each do |entry|
        next if entry.starts_with?('.')
        full = File.join(dir, entry)
        next if File.symlink?(full)
        if File.directory?(full)
          collect_files(full, exts, recursive, out_files) if recursive
        elsif File.file?(full) && exts.includes?(File.extname(entry).downcase)
          out_files << full
        end
      end
    end

    def self.draw_rect_outline(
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

    def self.escape_godot_string(value : String) : String
      value.gsub('\\', "\\\\").gsub('"', "\\\"")
    end

    def self.compile_glob(pattern : String) : Regex
      norm = pattern.tr("\\", "/")
      regex_src = String.build do |io|
        io << "\\A"
        i = 0
        len = norm.size
        while i < len
          ch = norm[i]
          if ch == '*'
            if i + 1 < len && norm[i + 1] == '*'
              if i + 2 < len && norm[i + 2] == '/'
                io << "(?:.*/)?"
                i += 3
              else
                io << ".*"
                i += 2
              end
            else
              io << "[^/]*"
              i += 1
            end
          elsif ch == '?'
            io << "[^/]"
            i += 1
          elsif ch == '['
            close_idx = norm.index(']', i + 1)
            if close_idx
              inner = norm[(i + 1)...close_idx]
              io << '['
              if inner.starts_with?('!') || inner.starts_with?('^')
                io << '^' << inner[1..]
              else
                io << inner
              end
              io << ']'
              i = close_idx + 1
            else
              io << "\\["
              i += 1
            end
          elsif ch == '{'
            close_idx = norm.index('}', i + 1)
            if close_idx
              alts = norm[(i + 1)...close_idx].split(',').map { |part| Regex.escape(part) }
              io << "(?:" << alts.join('|') << ')'
              i = close_idx + 1
            else
              io << "\\{"
              i += 1
            end
          else
            io << Regex.escape(ch.to_s)
            i += 1
          end
        end
        io << "\\z"
      end
      Regex.new(regex_src)
    end

    def self.glob_match?(pattern : String, path : String) : Bool
      compile_glob(pattern).matches?(path.tr("\\", "/"))
    end
  end
end
