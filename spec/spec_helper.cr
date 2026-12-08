require "file_utils"
require "json"
require "random/secure"
require "spec"
require "../src/strata"
require "../src/strata/cli"

def with_temp_dir(& : String ->) : Nil
  dir = File.join(Dir.tempdir, "strata_spec_#{Random::Secure.hex(6)}")
  FileUtils.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

def make_sprite_with_border(w : Int32, h : Int32, pad : Int32, r : Float32, g : Float32, b : Float32) : Luster::Image
  img = Luster::Image.new(w, h, Luster::ColorSpace::SRGB)
  (pad...(h - pad)).each do |y|
    (pad...(w - pad)).each do |x|
      img.set_pixel(x, y, r, g, b, 1.0_f32)
    end
  end
  img
end

def write_opaque_rgba_tga(path : String, w : Int32, h : Int32) : Nil
  header = Bytes.new(18, 0_u8)
  header[2] = 2_u8 # Uncompressed true-color
  IO::ByteFormat::LittleEndian.encode(w.to_u16, header[12, 2])
  IO::ByteFormat::LittleEndian.encode(h.to_u16, header[14, 2])
  header[16] = 32_u8 # 32-bit RGBA
  header[17] = 8_u8  # 8 alpha bits

  pixels = Bytes.new(w * h * 4, 255_u8)
  File.open(path, "wb") do |io|
    io.write(header)
    io.write(pixels)
  end
end
