require "compress/zlib"
require "crimage"
require "digest/crc32"
require "json"
require "../errors"

module Strata
  # PNG compression speed vs. size preset.
  enum PngCompressionLevel
    Fast
    Default
    Best

    def self.parse(str : String) : self
      case str.strip.downcase
      when "fast", "speed", "1"       then Fast
      when "default", "balanced", "6" then Default
      when "best", "max", "9"         then Best
      else
        raise ValidationError.new("Unsupported PNG compression level '#{str}' (expected fast, default, or best)")
      end
    end

    def label : String
      case self
      in Fast    then "fast"
      in Default then "default"
      in Best    then "best"
      end
    end

    def to_crimage : CrImage::PNG::CompressionLevel
      case self
      in Fast    then CrImage::PNG::CompressionLevel::BestSpeed
      in Default then CrImage::PNG::CompressionLevel::Default
      in Best    then CrImage::PNG::CompressionLevel::BestCompression
      end
    end

    def libdeflate_level : Int32
      case self
      in Fast    then 1
      in Default then 6
      in Best    then 12
      end
    end

    def to_json(json : JSON::Builder) : Nil
      json.string(label)
    end

    def self.new(pull : JSON::PullParser) : self
      parse(pull.read_string)
    end
  end

  module Codec
    # High-speed PNG writer with multi-strategy filter search on `best` and optional `-Dlibdeflate` backend.
    module FastPng
      PNG_MAGIC = "\x89PNG\r\n\x1a\n".to_slice

      {% if flag?(:libdeflate) %}
        @[Link("libdeflate")]
        lib LibDeflate
          fun alloc_compressor = libdeflate_alloc_compressor(level : LibC::Int) : Void*
          fun zlib_compress_bound = libdeflate_zlib_compress_bound(compressor : Void*, in_nbytes : LibC::SizeT) : LibC::SizeT
          fun zlib_compress = libdeflate_zlib_compress(compressor : Void*, in_ptr : Void*, in_nbytes : LibC::SizeT, out_ptr : Void*, out_nbytes_avail : LibC::SizeT) : LibC::SizeT
          fun free_compressor = libdeflate_free_compressor(compressor : Void*) : Void
        end

        def self.enabled? : Bool
          true
        end

        def self.write_nrgba(
          io : IO,
          nrgba : CrImage::NRGBA,
          level : PngCompressionLevel = PngCompressionLevel::Default,
        ) : Nil
          bounds = nrgba.bounds
          w = bounds.width
          h = bounds.height
          raise Error.new("Invalid PNG dimensions #{w}x#{h}") if w <= 0 || h <= 0

          pix = nrgba.pix
          stride = nrgba.stride
          opaque = nrgba_opaque?(pix, w, h, stride)
          bpp = opaque ? 3 : 4
          color_type = opaque ? 2_u8 : 6_u8
          scanline_len = 1 + w * bpp

          compressed = if level.best?
                         best_raw = select_best_filtered_scanlines(pix, w, h, stride, opaque, bpp, scanline_len)
                         compress_zlib(best_raw, level.libdeflate_level)
                       else
                         raw = Bytes.new(h * scanline_len, 0_u8)
                         if level.fast?
                           fill_fixed_filter_scanlines(pix, w, h, stride, opaque, bpp, scanline_len, raw, 1_u8)
                         else
                           fill_adaptive_scanlines(pix, w, h, stride, opaque, bpp, scanline_len, raw)
                         end
                         compress_zlib(raw, level.libdeflate_level)
                       end

          io.write(PNG_MAGIC)
          write_ihdr(io, w, h, 8_u8, color_type)
          write_idat_chunks(io, compressed)
          write_chunk(io, "IEND", Bytes.empty)
        end

        def self.write_paletted(
          io : IO,
          paletted : CrImage::Paletted,
          level : PngCompressionLevel = PngCompressionLevel::Default,
        ) : Nil
          bounds = paletted.bounds
          w = bounds.width
          h = bounds.height
          raise Error.new("Invalid PNG dimensions #{w}x#{h}") if w <= 0 || h <= 0

          pix = paletted.pix
          stride = paletted.stride
          scanline_len = 1 + w
          raw = Bytes.new(h * scanline_len, 0_u8)
          h.times do |y|
            dst_off = y * scanline_len
            raw[dst_off] = 0_u8
            pix[y * stride, w].copy_to(raw + dst_off + 1)
          end

          compressed = compress_zlib(raw, level.libdeflate_level)
          io.write(PNG_MAGIC)
          write_ihdr(io, w, h, 8_u8, 3_u8)
          write_plte_trns(io, paletted.palette)
          write_idat_chunks(io, compressed)
          write_chunk(io, "IEND", Bytes.empty)
        end

        private def self.probe_compressed_size(raw : Bytes) : Int32
          compressor = LibDeflate.alloc_compressor(4)
          raise Error.new("Failed to allocate libdeflate probe compressor") if compressor.null?
          begin
            bound = LibDeflate.zlib_compress_bound(compressor, raw.size.to_u64)
            out_buf = Bytes.new(bound.to_i32)
            actual = LibDeflate.zlib_compress(
              compressor,
              raw.to_unsafe.as(Void*),
              raw.size.to_u64,
              out_buf.to_unsafe.as(Void*),
              bound
            )
            actual == 0 ? Int32::MAX : actual.to_i32
          ensure
            LibDeflate.free_compressor(compressor)
          end
        end

        private def self.compress_zlib(raw : Bytes, level : Int32) : Bytes
          compressor = LibDeflate.alloc_compressor(level)
          raise Error.new("Failed to allocate libdeflate compressor (level=#{level})") if compressor.null?
          begin
            bound = LibDeflate.zlib_compress_bound(compressor, raw.size.to_u64)
            out_buf = Bytes.new(bound.to_i32)
            actual = LibDeflate.zlib_compress(
              compressor,
              raw.to_unsafe.as(Void*),
              raw.size.to_u64,
              out_buf.to_unsafe.as(Void*),
              bound
            )
            raise Error.new("libdeflate_zlib_compress failed (input #{raw.size} bytes)") if actual == 0
            out_buf[0, actual.to_i32]
          ensure
            LibDeflate.free_compressor(compressor)
          end
        end
      {% else %}
        def self.enabled? : Bool
          false
        end

        def self.write_nrgba(
          io : IO,
          nrgba : CrImage::NRGBA,
          level : PngCompressionLevel = PngCompressionLevel::Default,
        ) : Nil
          unless level.best?
            CrImage::PNG.write(io, nrgba, level.to_crimage)
            return
          end

          bounds = nrgba.bounds
          w = bounds.width
          h = bounds.height
          raise Error.new("Invalid PNG dimensions #{w}x#{h}") if w <= 0 || h <= 0

          pix = nrgba.pix
          stride = nrgba.stride
          opaque = nrgba_opaque?(pix, w, h, stride)
          bpp = opaque ? 3 : 4
          color_type = opaque ? 2_u8 : 6_u8
          scanline_len = 1 + w * bpp

          best_raw = select_best_filtered_scanlines(pix, w, h, stride, opaque, bpp, scanline_len)
          compressed_io = IO::Memory.new
          Compress::Zlib::Writer.open(compressed_io, level: Compress::Zlib::BEST_COMPRESSION) do |zlib|
            zlib.write(best_raw)
          end

          io.write(PNG_MAGIC)
          write_ihdr(io, w, h, 8_u8, color_type)
          write_idat_chunks(io, compressed_io.to_slice)
          write_chunk(io, "IEND", Bytes.empty)
        end

        def self.write_paletted(
          io : IO,
          paletted : CrImage::Paletted,
          level : PngCompressionLevel = PngCompressionLevel::Default,
        ) : Nil
          CrImage::PNG.write(io, paletted, level.to_crimage)
        end

        private def self.probe_compressed_size(raw : Bytes) : Int32
          probe_io = IO::Memory.new
          Compress::Zlib::Writer.open(probe_io, level: Compress::Zlib::BEST_SPEED) do |zlib|
            zlib.write(raw)
          end
          probe_io.size.to_i32
        end
      {% end %}

      private def self.select_best_filtered_scanlines(
        pix : Bytes,
        w : Int32,
        h : Int32,
        stride : Int32,
        opaque : Bool,
        bpp : Int32,
        scanline_len : Int32,
      ) : Bytes
        total_len = h * scanline_len
        best_raw = Bytes.new(total_len, 0_u8)
        cand_raw = Bytes.new(total_len, 0_u8)

        # 1. Adaptive per-row min-SAD filter
        fill_adaptive_scanlines(pix, w, h, stride, opaque, bpp, scanline_len, best_raw)
        best_size = probe_compressed_size(best_raw)

        # 2. Fixed whole-image filters (Paeth, Sub, Up, None)
        [4_u8, 1_u8, 2_u8, 0_u8].each do |filter_type|
          fill_fixed_filter_scanlines(pix, w, h, stride, opaque, bpp, scanline_len, cand_raw, filter_type)
          cand_size = probe_compressed_size(cand_raw)
          if cand_size < best_size
            best_size = cand_size
            best_raw, cand_raw = cand_raw, best_raw
          end
        end

        best_raw
      end

      private def self.nrgba_opaque?(pix : Bytes, w : Int32, h : Int32, stride : Int32) : Bool
        y = 0
        while y < h
          row = y * stride
          x = 0
          while x < w
            return false if pix[row + x * 4 + 3] != 255_u8
            x += 1
          end
          y += 1
        end
        true
      end

      private def self.copy_unfiltered_row(
        pix : Bytes,
        src_row : Int32,
        w : Int32,
        opaque : Bool,
        dst : Bytes,
      ) : Nil
        if opaque
          x = 0
          while x < w
            s = src_row + x * 4
            d = x * 3
            dst[d] = pix[s]
            dst[d + 1] = pix[s + 1]
            dst[d + 2] = pix[s + 2]
            x += 1
          end
        else
          pix[src_row, w * 4].copy_to(dst)
        end
      end

      private def self.fill_fixed_filter_scanlines(
        pix : Bytes,
        w : Int32,
        h : Int32,
        stride : Int32,
        opaque : Bool,
        bpp : Int32,
        scanline_len : Int32,
        raw : Bytes,
        filter_type : UInt8,
      ) : Nil
        row_bytes = w * bpp
        cur = Bytes.new(row_bytes, 0_u8)
        prev = Bytes.new(row_bytes, 0_u8)

        y = 0
        while y < h
          copy_unfiltered_row(pix, y * stride, w, opaque, cur)
          dst_off = y * scanline_len
          raw[dst_off] = filter_type

          case filter_type
          when 0_u8 # None
            cur.copy_to(raw + dst_off + 1)
          when 1_u8 # Sub
            i = 0
            while i < bpp
              raw[dst_off + 1 + i] = cur[i]
              i += 1
            end
            while i < row_bytes
              raw[dst_off + 1 + i] = cur[i] &- cur[i - bpp]
              i += 1
            end
          when 2_u8 # Up
            i = 0
            while i < row_bytes
              raw[dst_off + 1 + i] = cur[i] &- prev[i]
              i += 1
            end
          else # Paeth (4)
            i = 0
            while i < bpp
              raw[dst_off + 1 + i] = cur[i] &- prev[i]
              i += 1
            end
            while i < row_bytes
              raw[dst_off + 1 + i] = cur[i] &- paeth(cur[i - bpp], prev[i], prev[i - bpp])
              i += 1
            end
          end

          cur, prev = prev, cur
          y += 1
        end
      end

      private def self.fill_adaptive_scanlines(
        pix : Bytes,
        w : Int32,
        h : Int32,
        stride : Int32,
        opaque : Bool,
        bpp : Int32,
        scanline_len : Int32,
        raw : Bytes,
      ) : Nil
        row_bytes = w * bpp
        prev = Bytes.new(row_bytes, 0_u8)
        cur = Bytes.new(row_bytes, 0_u8)
        f_sub = Bytes.new(row_bytes, 0_u8)
        f_up = Bytes.new(row_bytes, 0_u8)
        f_avg = Bytes.new(row_bytes, 0_u8)
        f_paeth = Bytes.new(row_bytes, 0_u8)

        y = 0
        while y < h
          copy_unfiltered_row(pix, y * stride, w, opaque, cur)

          # Up (filter 2)
          best_sum = 0
          i = 0
          while i < row_bytes
            v = cur[i] &- prev[i]
            f_up[i] = v
            best_sum += abs8(v)
            i += 1
          end
          best_type = 2_u8
          best_buf = f_up

          # Paeth (filter 4)
          sum = 0
          i = 0
          while i < bpp
            v = cur[i] &- prev[i]
            f_paeth[i] = v
            sum += abs8(v)
            i += 1
          end
          while i < row_bytes
            v = cur[i] &- paeth(cur[i - bpp], prev[i], prev[i - bpp])
            f_paeth[i] = v
            sum += abs8(v)
            break if sum >= best_sum
            i += 1
          end
          if sum < best_sum
            best_sum = sum
            best_type = 4_u8
            best_buf = f_paeth
          end

          # None (filter 0)
          sum = 0
          i = 0
          while i < row_bytes
            sum += abs8(cur[i])
            break if sum >= best_sum
            i += 1
          end
          if sum < best_sum
            best_sum = sum
            best_type = 0_u8
            best_buf = cur
          end

          # Sub (filter 1)
          sum = 0
          i = 0
          while i < bpp
            v = cur[i]
            f_sub[i] = v
            sum += abs8(v)
            i += 1
          end
          while i < row_bytes
            v = cur[i] &- cur[i - bpp]
            f_sub[i] = v
            sum += abs8(v)
            break if sum >= best_sum
            i += 1
          end
          if sum < best_sum
            best_sum = sum
            best_type = 1_u8
            best_buf = f_sub
          end

          # Average (filter 3)
          sum = 0
          i = 0
          while i < bpp
            v = cur[i] &- (prev[i] // 2_u8)
            f_avg[i] = v
            sum += abs8(v)
            i += 1
          end
          while i < row_bytes
            v = cur[i] &- ((cur[i - bpp].to_i32 + prev[i].to_i32) // 2).to_u8
            f_avg[i] = v
            sum += abs8(v)
            break if sum >= best_sum
            i += 1
          end
          if sum < best_sum
            best_type = 3_u8
            best_buf = f_avg
          end

          dst_off = y * scanline_len
          raw[dst_off] = best_type
          best_buf.copy_to(raw + dst_off + 1)

          cur, prev = prev, cur
          y += 1
        end
      end

      @[AlwaysInline]
      private def self.abs8(d : UInt8) : Int32
        d < 128_u8 ? d.to_i32 : 256 - d.to_i32
      end

      @[AlwaysInline]
      private def self.paeth(a : UInt8, b : UInt8, c : UInt8) : UInt8
        ai = a.to_i32
        bi = b.to_i32
        ci = c.to_i32
        p = ai + bi - ci
        pa = (p - ai).abs
        pb = (p - bi).abs
        pc = (p - ci).abs
        if pa <= pb && pa <= pc
          a
        elsif pb <= pc
          b
        else
          c
        end
      end

      private def self.write_ihdr(io : IO, w : Int32, h : Int32, bit_depth : UInt8, color_type : UInt8) : Nil
        ihdr = Bytes.new(13, 0_u8)
        IO::ByteFormat::BigEndian.encode(w.to_u32, ihdr[0, 4])
        IO::ByteFormat::BigEndian.encode(h.to_u32, ihdr[4, 4])
        ihdr[8] = bit_depth
        ihdr[9] = color_type
        write_chunk(io, "IHDR", ihdr)
      end

      private def self.write_plte_trns(io : IO, palette : CrImage::Color::Palette) : Nil
        count = palette.size
        raise Error.new("Invalid palette length: #{count}") if count < 1 || count > 256
        plte = Bytes.new(count * 3, 0_u8)
        trns = Bytes.new(count, 255_u8)
        last_alpha_idx = -1

        palette.each_with_index do |color, idx|
          c = case color
              when CrImage::Color::NRGBA
                color
              else
                CrImage::Color.nrgba_model.convert(color).as(CrImage::Color::NRGBA)
              end
          plte[idx * 3] = c.r
          plte[idx * 3 + 1] = c.g
          plte[idx * 3 + 2] = c.b
          trns[idx] = c.a
          last_alpha_idx = idx if c.a != 255_u8
        end

        write_chunk(io, "PLTE", plte)
        write_chunk(io, "tRNS", trns[0, last_alpha_idx + 1]) if last_alpha_idx >= 0
      end

      private def self.write_idat_chunks(io : IO, compressed : Bytes) : Nil
        chunk_limit = 65536
        offset = 0
        while offset < compressed.size
          len = Math.min(chunk_limit, compressed.size - offset)
          write_chunk(io, "IDAT", compressed[offset, len])
          offset += len
        end
      end

      private def self.write_chunk(io : IO, chunk_type : String, data : Bytes) : Nil
        io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
        type_bytes = chunk_type.to_slice
        io.write(type_bytes)
        io.write(data) unless data.empty?
        crc = Digest::CRC32.checksum(type_bytes)
        crc = Digest::CRC32.update(data, crc) unless data.empty?
        io.write_bytes(crc, IO::ByteFormat::BigEndian)
      end
    end
  end
end
