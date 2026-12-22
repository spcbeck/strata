require "crimage"
require "luster"
require "random/secure"
require "./codec/fast_png"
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
      png_level : PngCompressionLevel = PngCompressionLevel::Default,
      png_auto_palette : Bool = false,
      ktx2_mode : Luster::Ktx2Mode? = nil,
      generate_mipmaps : Bool = false,
      is_normal : Bool = false,
      dither_mode : Transforms::Quantize::DitherMode? = nil,
      dither_strength : Float64 = 1.0,
      fixed_palette : Codec::Palette? = nil,
    ) : Nil
      if fixed_palette && quantize_colors && !is_normal
        raise ValidationError.new("Cannot combine --palette with --quantize")
      end
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        encoded_image = (strip_opaque_alpha && opaque_alpha?(image)) ? normalize_opaque_alpha(image) : image
        if (pal = fixed_palette) && !is_normal
          eff_mode = dither_mode || (dither ? Transforms::Quantize::DitherMode::FloydSteinberg : Transforms::Quantize::DitherMode::None)
          encoded_image = Transforms::Quantize.remap_image_to_palette(
            encoded_image,
            pal,
            dither_mode: eff_mode,
            dither_strength: dither_strength
          )
        end
        if format.png?
          nrgba = Luster::Codec::CrImageAdapter.to_nrgba(encoded_image)
          auto_idx = png_auto_palette || (!fixed_palette.nil? && !is_normal)
          write_png_nrgba_file(tmp, nrgba, quantize_colors, dither, png_level, auto_idx, dither_mode, dither_strength)
        elsif format.gpu_container?
          write_gpu_container_file(tmp, encoded_image, format, quality, lossless, ktx2_mode, generate_mipmaps, is_normal)
        else
          effective_quality = (format.web_p? && lossless) ? 100 : quality
          webp_lossless : Bool? = lossless ? true : nil
          Luster.write(tmp, encoded_image, format: format, quality: effective_quality, lossless: webp_lossless)
        end
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.file?(tmp)
        raise ex
      end
    end

    def self.write_nrgba_atomic(
      path : String,
      nrgba : CrImage::NRGBA,
      format : Luster::Format,
      quality : Int32,
      quantize_colors : Int32? = nil,
      dither : Bool = true,
      lossless : Bool = false,
      png_level : PngCompressionLevel = PngCompressionLevel::Default,
      png_auto_palette : Bool = false,
      ktx2_mode : Luster::Ktx2Mode? = nil,
      generate_mipmaps : Bool = false,
      is_normal : Bool = false,
      dither_mode : Transforms::Quantize::DitherMode? = nil,
      dither_strength : Float64 = 1.0,
      fixed_palette : Codec::Palette? = nil,
    ) : Nil
      if fixed_palette && quantize_colors && !is_normal
        raise ValidationError.new("Cannot combine --palette with --quantize")
      end
      dir = File.dirname(path)
      Strata.mkdir_p(dir) unless dir.empty? || dir == "."
      tmp = File.join(dir, ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        work_nrgba = if (pal = fixed_palette) && !is_normal
                       eff_mode = dither_mode || (dither ? Transforms::Quantize::DitherMode::FloydSteinberg : Transforms::Quantize::DitherMode::None)
                       remapped = Transforms::Quantize.remap_rgba8_to_palette(
                         nrgba.pix,
                         nrgba.bounds.width,
                         nrgba.bounds.height,
                         pal,
                         dither_mode: eff_mode,
                         dither_strength: dither_strength
                       )
                       CrImage::NRGBA.new(remapped, nrgba.stride, nrgba.bounds)
                     else
                       nrgba
                     end
        if format.png?
          auto_idx = png_auto_palette || (!fixed_palette.nil? && !is_normal)
          write_png_nrgba_file(tmp, work_nrgba, quantize_colors, dither, png_level, auto_idx, dither_mode, dither_strength)
        elsif format.jpeg?
          File.open(tmp, "wb") { |file| CrImage::JPEG.write(file, work_nrgba, quality.clamp(1, 100)) }
        elsif format.web_p? && (lossless || quality >= 100)
          File.open(tmp, "wb") { |file| CrImage::WEBP.write(file, work_nrgba, CrImage::WEBP::Options.new(quality: 100)) }
        elsif format.gpu_container?
          cs = is_normal ? Luster::ColorSpace::Linear : Luster::ColorSpace::SRGB
          encoded_image = Luster::Codec::CrImageAdapter.from_crimage(work_nrgba, cs)
          write_gpu_container_file(tmp, encoded_image, format, quality, lossless, ktx2_mode, generate_mipmaps, is_normal)
        else
          encoded_image = Luster::Codec::CrImageAdapter.from_crimage(work_nrgba, Luster::ColorSpace::SRGB)
          effective_quality = (format.web_p? && lossless) ? 100 : quality
          webp_lossless : Bool? = lossless ? true : nil
          Luster.write(tmp, encoded_image, format: format, quality: effective_quality, lossless: webp_lossless)
        end
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.file?(tmp)
        raise ex
      end
    end

    private def self.write_png_nrgba_file(
      tmp_path : String,
      nrgba : CrImage::NRGBA,
      quantize_colors : Int32?,
      dither : Bool,
      png_level : PngCompressionLevel,
      png_auto_palette : Bool,
      dither_mode : Transforms::Quantize::DitherMode? = nil,
      dither_strength : Float64 = 1.0,
    ) : Nil
      w = nrgba.bounds.width
      h = nrgba.bounds.height
      if colors = quantize_colors
        File.open(tmp_path, "wb") do |file|
          Transforms::Quantize.write_indexed_png_rgba8(
            file,
            nrgba.pix,
            w,
            h,
            max_colors: colors,
            dither: dither,
            png_level: png_level,
            dither_mode: dither_mode,
            dither_strength: dither_strength
          )
        end
      elsif png_auto_palette && (pal = Transforms::Quantize.try_exact_paletted_rgba8(nrgba.pix, w, h))
        File.open(tmp_path, "wb") do |file|
          Codec::FastPng.write_paletted(file, pal, png_level)
        end
      else
        File.open(tmp_path, "wb") do |file|
          Codec::FastPng.write_nrgba(file, nrgba, png_level)
        end
      end
    end

    private def self.write_gpu_container_file(
      tmp_path : String,
      image : Luster::Image,
      format : Luster::Format,
      quality : Int32,
      lossless : Bool,
      ktx2_mode : Luster::Ktx2Mode?,
      generate_mipmaps : Bool,
      is_normal : Bool,
    ) : Nil
      if format.ktx2? && (mode = ktx2_mode) && !lossless
        File.open(tmp_path, "wb") do |file|
          Luster::Codec::BasisU.encode_ktx2(
            image,
            file,
            mode: mode,
            is_data: is_normal,
            is_normal: is_normal,
            quality: quality,
            gen_mips: generate_mipmaps
          )
        end
        return
      end

      mips = generate_mipmaps ? Luster::Transforms::Mips.generate(image, normal_map: is_normal) : [image]
      px_fmt = is_normal ? Luster::GPUPixelFormat::RGBA8Unorm : Luster::GPUPixelFormat::RGBA8SRGB
      File.open(tmp_path, "wb") do |file|
        if format.ktx2?
          Luster.encode_gpu_container(
            mips,
            file,
            Luster::Format::KTX2,
            pixel_format: px_fmt,
            supercompression: Luster::Codec::KTX2::Supercompression::Zlib
          )
        else
          Luster.encode_gpu_container(mips, file, Luster::Format::DDS, pixel_format: px_fmt)
        end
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

    def self.draw_rect_outline_rgba8(
      pix : Bytes,
      iw : Int32,
      ih : Int32,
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
      r_u8 = Luster::ColorSpace.linear_to_srgb_u8(r)
      g_u8 = Luster::ColorSpace.linear_to_srgb_u8(g)
      b_u8 = Luster::ColorSpace.linear_to_srgb_u8(b)
      a_u8 = Luster::Codec::Binary.float_to_u8(a)
      x1 = x0 + w - 1
      y1 = y0 + h - 1

      (x0..x1).each do |x|
        next if x < 0 || x >= iw
        if y0 >= 0 && y0 < ih
          off = (y0 * iw + x) * 4
          pix[off] = r_u8
          pix[off + 1] = g_u8
          pix[off + 2] = b_u8
          pix[off + 3] = a_u8
        end
        if y1 >= 0 && y1 < ih
          off = (y1 * iw + x) * 4
          pix[off] = r_u8
          pix[off + 1] = g_u8
          pix[off + 2] = b_u8
          pix[off + 3] = a_u8
        end
      end
      (y0..y1).each do |y|
        next if y < 0 || y >= ih
        if x0 >= 0 && x0 < iw
          off = (y * iw + x0) * 4
          pix[off] = r_u8
          pix[off + 1] = g_u8
          pix[off + 2] = b_u8
          pix[off + 3] = a_u8
        end
        if x1 >= 0 && x1 < iw
          off = (y * iw + x1) * 4
          pix[off] = r_u8
          pix[off + 1] = g_u8
          pix[off + 2] = b_u8
          pix[off + 3] = a_u8
        end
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
