require "crimage"
require "luster"
require "random/secure"
require "./transforms/quantize"

module Strata
  # Shared internal I/O, filesystem traversal, drawing, and escaping utilities.
  module Util
    def self.write_image_atomic(
      path : String,
      image : Luster::Image,
      format : Luster::Format,
      quality : Int32,
      quantize_colors : Int32? = nil,
      dither : Bool = true,
    ) : Nil
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        if format.png? && (colors = quantize_colors)
          File.open(tmp, "wb") do |file|
            Transforms::Quantize.write_indexed_png(file, image, max_colors: colors, dither: dither)
          end
        else
          Luster.write(tmp, image, format: format, quality: quality)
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
  end
end
