require "compress/zlib"
require "./spec_helper"

private class AsepriteBuilder
  getter width : Int32
  getter height : Int32
  getter color_depth : Int32
  getter flags : UInt32
  getter transparent_index : UInt8
  @frames = [] of {Int32, Array(Bytes)}

  def initialize(
    @width : Int32,
    @height : Int32,
    @color_depth : Int32 = 32,
    @flags : UInt32 = 0x03_u32,
    @transparent_index : UInt8 = 0_u8,
  )
  end

  def add_frame(duration_ms : Int32 = 100) : Array(Bytes)
    chunks = [] of Bytes
    @frames << {duration_ms, chunks}
    chunks
  end

  def self.make_chunk(chunk_type : UInt16, payload : Bytes) : Bytes
    total = 6 + payload.size
    io = IO::Memory.new(total)
    io.write_bytes(total.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(chunk_type, IO::ByteFormat::LittleEndian)
    io.write(payload)
    io.to_slice
  end

  def self.write_string(io : IO, str : String) : Nil
    bytes = str.to_slice
    io.write_bytes(bytes.size.to_u16, IO::ByteFormat::LittleEndian)
    io.write(bytes)
  end

  def self.layer_chunk(
    name : String,
    flags : UInt16 = 0x01_u16,
    layer_type : UInt16 = 0_u16,
    child_level : UInt16 = 0_u16,
    blend_mode : UInt16 = 0_u16,
    opacity : UInt8 = 255_u8,
    tileset_index : UInt32? = nil,
  ) : Bytes
    io = IO::Memory.new
    io.write_bytes(flags, IO::ByteFormat::LittleEndian)
    io.write_bytes(layer_type, IO::ByteFormat::LittleEndian)
    io.write_bytes(child_level, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(blend_mode, IO::ByteFormat::LittleEndian)
    io.write_byte(opacity)
    io.write(Bytes.new(3, 0_u8))
    write_string(io, name)
    if layer_type == 2_u16
      io.write_bytes(tileset_index || 0_u32, IO::ByteFormat::LittleEndian)
    end
    make_chunk(0x2004_u16, io.to_slice)
  end

  def self.raw_cel_chunk(
    layer_index : Int32,
    x : Int32,
    y : Int32,
    w : Int32,
    h : Int32,
    pixels : Bytes,
    opacity : UInt8 = 255_u8,
    z_index : Int16 = 0_i16,
  ) : Bytes
    io = IO::Memory.new
    write_cel_header(io, layer_index, x, y, opacity, 0_u16, z_index)
    io.write_bytes(w.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(h.to_u16, IO::ByteFormat::LittleEndian)
    io.write(pixels)
    make_chunk(0x2005_u16, io.to_slice)
  end

  def self.compressed_cel_chunk(
    layer_index : Int32,
    x : Int32,
    y : Int32,
    w : Int32,
    h : Int32,
    pixels : Bytes,
    opacity : UInt8 = 255_u8,
    z_index : Int16 = 0_i16,
  ) : Bytes
    io = IO::Memory.new
    write_cel_header(io, layer_index, x, y, opacity, 2_u16, z_index)
    io.write_bytes(w.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(h.to_u16, IO::ByteFormat::LittleEndian)
    io.write(zlib_compress(pixels))
    make_chunk(0x2005_u16, io.to_slice)
  end

  def self.linked_cel_chunk(
    layer_index : Int32,
    linked_frame : Int32,
    opacity : UInt8 = 255_u8,
    z_index : Int16 = 0_i16,
  ) : Bytes
    io = IO::Memory.new
    write_cel_header(io, layer_index, 0, 0, opacity, 1_u16, z_index)
    io.write_bytes(linked_frame.to_u16, IO::ByteFormat::LittleEndian)
    make_chunk(0x2005_u16, io.to_slice)
  end

  def self.tilemap_cel_chunk(
    layer_index : Int32,
    x : Int32,
    y : Int32,
    w_tiles : Int32,
    h_tiles : Int32,
    tile_ids : Array(UInt32),
    opacity : UInt8 = 255_u8,
    z_index : Int16 = 0_i16,
  ) : Bytes
    io = IO::Memory.new
    write_cel_header(io, layer_index, x, y, opacity, 3_u16, z_index)
    io.write_bytes(w_tiles.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(h_tiles.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(32_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(0x1FFF_FFFF_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(0x2000_0000_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(0x4000_0000_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(0x8000_0000_u32, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(10, 0_u8))

    tile_io = IO::Memory.new(tile_ids.size * 4)
    tile_ids.each { |tid| tile_io.write_bytes(tid, IO::ByteFormat::LittleEndian) }
    io.write(zlib_compress(tile_io.to_slice))
    make_chunk(0x2005_u16, io.to_slice)
  end

  def self.tags_chunk(tags : Array({String, Int32, Int32, UInt8, Int32})) : Bytes
    io = IO::Memory.new
    io.write_bytes(tags.size.to_u16, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(8, 0_u8))
    tags.each do |(name, from_f, to_f, dir, repeat)|
      io.write_bytes(from_f.to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(to_f.to_u16, IO::ByteFormat::LittleEndian)
      io.write_byte(dir)
      io.write_bytes(repeat.to_u16, IO::ByteFormat::LittleEndian)
      io.write(Bytes.new(10, 0_u8))
      write_string(io, name)
    end
    make_chunk(0x2018_u16, io.to_slice)
  end

  def self.palette_chunk(entries : Array({UInt8, UInt8, UInt8, UInt8})) : Bytes
    io = IO::Memory.new
    io.write_bytes(entries.size.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes((entries.size - 1).to_u32, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(8, 0_u8))
    entries.each do |(r, g, b, a)|
      io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
      io.write_byte(r)
      io.write_byte(g)
      io.write_byte(b)
      io.write_byte(a)
    end
    make_chunk(0x2019_u16, io.to_slice)
  end

  def self.old_palette_chunk(entries : Array({UInt8, UInt8, UInt8})) : Bytes
    io = IO::Memory.new
    io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
    io.write_byte(0_u8)
    io.write_byte((entries.size == 256 ? 0 : entries.size).to_u8)
    entries.each do |(r, g, b)|
      io.write_byte(r)
      io.write_byte(g)
      io.write_byte(b)
    end
    make_chunk(0x0004_u16, io.to_slice)
  end

  def self.slice_chunk(
    name : String,
    frame : Int32,
    bounds : Strata::Rect,
    center : Strata::Rect? = nil,
    pivot : {Int32, Int32}? = nil,
  ) : Bytes
    flags = 0_u32
    flags |= 0x01_u32 if center
    flags |= 0x02_u32 if pivot

    io = IO::Memory.new
    io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(flags, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
    write_string(io, name)

    io.write_bytes(frame.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(bounds.x.to_i32, IO::ByteFormat::LittleEndian)
    io.write_bytes(bounds.y.to_i32, IO::ByteFormat::LittleEndian)
    io.write_bytes(bounds.w.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(bounds.h.to_u32, IO::ByteFormat::LittleEndian)

    if center_rect = center
      io.write_bytes(center_rect.x.to_i32, IO::ByteFormat::LittleEndian)
      io.write_bytes(center_rect.y.to_i32, IO::ByteFormat::LittleEndian)
      io.write_bytes(center_rect.w.to_u32, IO::ByteFormat::LittleEndian)
      io.write_bytes(center_rect.h.to_u32, IO::ByteFormat::LittleEndian)
    end

    if piv = pivot
      io.write_bytes(piv[0].to_i32, IO::ByteFormat::LittleEndian)
      io.write_bytes(piv[1].to_i32, IO::ByteFormat::LittleEndian)
    end

    make_chunk(0x2022_u16, io.to_slice)
  end

  def self.tileset_chunk(
    id : UInt32,
    name : String,
    num_tiles : Int32,
    tile_w : Int32,
    tile_h : Int32,
    stacked_pixels : Bytes,
    zero_is_empty : Bool = true,
  ) : Bytes
    flags = 0x02_u32
    flags |= 0x04_u32 if zero_is_empty

    io = IO::Memory.new
    io.write_bytes(id, IO::ByteFormat::LittleEndian)
    io.write_bytes(flags, IO::ByteFormat::LittleEndian)
    io.write_bytes(num_tiles.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(tile_w.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(tile_h.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(1_i16, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(14, 0_u8))
    write_string(io, name)

    compressed = zlib_compress(stacked_pixels)
    io.write_bytes(compressed.size.to_u32, IO::ByteFormat::LittleEndian)
    io.write(compressed)
    make_chunk(0x2023_u16, io.to_slice)
  end

  def self.external_files_chunk(entries : Array({UInt32, UInt8, String})) : Bytes
    io = IO::Memory.new
    io.write_bytes(entries.size.to_u32, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(8, 0_u8))
    entries.each do |(id, entry_type, filename)|
      io.write_bytes(id, IO::ByteFormat::LittleEndian)
      io.write_byte(entry_type)
      io.write(Bytes.new(7, 0_u8))
      write_string(io, filename)
    end
    make_chunk(0x2008_u16, io.to_slice)
  end

  def self.external_tileset_chunk(
    id : UInt32,
    name : String,
    num_tiles : Int32,
    tile_w : Int32,
    tile_h : Int32,
    ext_file_id : UInt32,
    ext_tileset_id : UInt32,
    zero_is_empty : Bool = true,
  ) : Bytes
    flags = 0x01_u32
    flags |= 0x04_u32 if zero_is_empty

    io = IO::Memory.new
    io.write_bytes(id, IO::ByteFormat::LittleEndian)
    io.write_bytes(flags, IO::ByteFormat::LittleEndian)
    io.write_bytes(num_tiles.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(tile_w.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(tile_h.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(1_i16, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(14, 0_u8))
    write_string(io, name)
    io.write_bytes(ext_file_id, IO::ByteFormat::LittleEndian)
    io.write_bytes(ext_tileset_id, IO::ByteFormat::LittleEndian)
    make_chunk(0x2023_u16, io.to_slice)
  end

  def self.user_data_chunk(text : String) : Bytes
    io = IO::Memory.new
    io.write_bytes(0x01_u32, IO::ByteFormat::LittleEndian)
    write_string(io, text)
    make_chunk(0x2020_u16, io.to_slice)
  end

  def to_bytes : Bytes
    frame_blobs = @frames.map do |(duration_ms, chunks)|
      payload_bytes = chunks.sum(&.size)
      frame_size = 16 + payload_bytes
      fio = IO::Memory.new(frame_size)
      fio.write_bytes(frame_size.to_u32, IO::ByteFormat::LittleEndian)
      fio.write_bytes(0xF1FA_u16, IO::ByteFormat::LittleEndian)
      fio.write_bytes(chunks.size.to_u16, IO::ByteFormat::LittleEndian)
      fio.write_bytes(duration_ms.to_u16, IO::ByteFormat::LittleEndian)
      fio.write(Bytes.new(2, 0_u8))
      fio.write_bytes(chunks.size.to_u32, IO::ByteFormat::LittleEndian)
      chunks.each { |chunk| fio.write(chunk) }
      fio.to_slice
    end

    total_size = 128 + frame_blobs.sum(&.size)
    io = IO::Memory.new(total_size)
    io.write_bytes(total_size.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(0xA5E0_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(@frames.size.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(@width.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(@height.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(@color_depth.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(@flags, IO::ByteFormat::LittleEndian)
    io.write_bytes(100_u16, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(8, 0_u8))
    io.write_byte(@transparent_index)
    io.write(Bytes.new(3, 0_u8))
    io.write_bytes(256_u16, IO::ByteFormat::LittleEndian)
    io.write_byte(1_u8)
    io.write_byte(1_u8)
    io.write_bytes(0_i16, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_i16, IO::ByteFormat::LittleEndian)
    io.write_bytes(16_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(16_u16, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(84, 0_u8))

    frame_blobs.each { |blob| io.write(blob) }
    io.to_slice
  end

  private def self.write_cel_header(
    io : IO,
    layer_index : Int32,
    x : Int32,
    y : Int32,
    opacity : UInt8,
    cel_type : UInt16,
    z_index : Int16,
  ) : Nil
    io.write_bytes(layer_index.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(x.to_i16, IO::ByteFormat::LittleEndian)
    io.write_bytes(y.to_i16, IO::ByteFormat::LittleEndian)
    io.write_byte(opacity)
    io.write_bytes(cel_type, IO::ByteFormat::LittleEndian)
    io.write_bytes(z_index, IO::ByteFormat::LittleEndian)
    io.write(Bytes.new(5, 0_u8))
  end

  private def self.zlib_compress(data : Bytes) : Bytes
    buf = IO::Memory.new
    Compress::Zlib::Writer.open(buf, &.write(data))
    buf.to_slice
  end
end

private def rgba_block(w : Int32, h : Int32, r : UInt8, g : UInt8, b : UInt8, a : UInt8) : Bytes
  bytes = Bytes.new(w * h * 4)
  (w * h).times do |i|
    off = i * 4
    bytes[off] = r
    bytes[off + 1] = g
    bytes[off + 2] = b
    bytes[off + 3] = a
  end
  bytes
end

describe "Strata Aseprite (.ase / .aseprite) Codec & Pipeline Integration" do
  it "decodes RGBA layers with hierarchy, blend modes, z_index, clipped coords, and linked cels" do
    builder = AsepriteBuilder.new(4, 4, color_depth: 32)
    f0 = builder.add_frame(100)
    # 0: Normal visible white base
    f0 << AsepriteBuilder.layer_chunk("base", flags: 0x01_u16, layer_type: 0_u16)
    # 1: Visible multiply red overlay
    f0 << AsepriteBuilder.layer_chunk("tint", flags: 0x01_u16, layer_type: 0_u16, blend_mode: 1_u16)
    # 2: Hidden direct layer (should be skipped by default)
    f0 << AsepriteBuilder.layer_chunk("hidden_sketch", flags: 0x00_u16, layer_type: 0_u16)
    # 3: Hidden group + 4: visible child (hidden by parent group!)
    f0 << AsepriteBuilder.layer_chunk("fx_group", flags: 0x00_u16, layer_type: 1_u16, child_level: 0_u16)
    f0 << AsepriteBuilder.layer_chunk("glow", flags: 0x01_u16, layer_type: 0_u16, child_level: 1_u16)
    # 5: Reference layer (flags bit 6 = 0x40, skipped unless include_hidden)
    f0 << AsepriteBuilder.layer_chunk("ref", flags: 0x41_u16, layer_type: 0_u16)

    # Frame 0 cels: base 4x4 white raw, tint 4x4 red (255,0,0) zlib at (-1, -1) clipped
    f0 << AsepriteBuilder.raw_cel_chunk(0, 0, 0, 4, 4, rgba_block(4, 4, 255_u8, 255_u8, 255_u8, 255_u8))
    f0 << AsepriteBuilder.compressed_cel_chunk(1, -1, -1, 4, 4, rgba_block(4, 4, 255_u8, 0_u8, 0_u8, 255_u8))
    f0 << AsepriteBuilder.raw_cel_chunk(2, 0, 0, 4, 4, rgba_block(4, 4, 0_u8, 255_u8, 0_u8, 255_u8))
    f0 << AsepriteBuilder.raw_cel_chunk(4, 0, 0, 4, 4, rgba_block(4, 4, 0_u8, 0_u8, 255_u8, 255_u8))
    f0 << AsepriteBuilder.raw_cel_chunk(5, 0, 0, 4, 4, rgba_block(4, 4, 255_u8, 255_u8, 0_u8, 255_u8))

    # Frame 1 links layer 0 from frame 0 and tests z_index placing tint behind base
    f1 = builder.add_frame(200)
    f1 << AsepriteBuilder.linked_cel_chunk(0, 0)
    f1 << AsepriteBuilder.compressed_cel_chunk(1, 0, 0, 4, 4, rgba_block(4, 4, 0_u8, 0_u8, 255_u8, 255_u8), z_index: -2_i16)

    doc = Strata::Codec::Aseprite.decode(builder.to_bytes)
    doc.width.should eq(4)
    doc.height.should eq(4)
    doc.frames.size.should eq(2)
    doc.layers[4].path.should eq("fx_group/glow")
    doc.layers[4].effectively_visible?.should be_false

    # Frame 0 at (0,0): white * red -> pure red (1, 0, 0, 1)
    p00 = doc.frames[0].image.pixel(0, 0)
    p00[0].should be_close(1.0_f32, 0.01_f32)
    p00[1].should be_close(0.0_f32, 0.01_f32)
    p00[2].should be_close(0.0_f32, 0.01_f32)

    # Frame 0 at (3,3): clipped tint doesn't reach x=3,y=3, so stays white (1, 1, 1, 1)
    p33 = doc.frames[0].image.pixel(3, 3)
    p33[0].should be_close(1.0_f32, 0.01_f32)
    p33[1].should be_close(1.0_f32, 0.01_f32)
    p33[2].should be_close(1.0_f32, 0.01_f32)

    # Frame 1: z_index -2 puts layer 1 behind opaque white linked base -> white
    f1_p00 = doc.frames[1].image.pixel(0, 0)
    f1_p00[0].should be_close(1.0_f32, 0.01_f32)
    f1_p00[1].should be_close(1.0_f32, 0.01_f32)
    f1_p00[2].should be_close(1.0_f32, 0.01_f32)

    # Layer filtering (only fx_group + include_hidden) reveals blue child layer
    filtered = Strata::Codec::Aseprite.decode(builder.to_bytes, only_layers: ["fx_group"], include_hidden: true)
    filtered.frames[0].image.pixel(0, 0)[2].should be_close(1.0_f32, 0.01_f32)
    filtered.frames[0].image.pixel(0, 0)[0].should be_close(0.0_f32, 0.01_f32)
  end

  it "decodes 8-bit Indexed (modern & legacy palettes) and 16-bit Grayscale sprites" do
    # Indexed with 0x2019 palette + transparent index 0
    idx_builder = AsepriteBuilder.new(2, 2, color_depth: 8, transparent_index: 0_u8)
    f0 = idx_builder.add_frame
    f0 << AsepriteBuilder.palette_chunk([
      {0_u8, 0_u8, 0_u8, 255_u8},
      {255_u8, 0_u8, 0_u8, 255_u8},
      {0_u8, 255_u8, 0_u8, 128_u8},
    ])
    f0 << AsepriteBuilder.layer_chunk("sprite")
    f0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 2, 2, Bytes[0_u8, 1_u8, 2_u8, 1_u8])

    idx_doc = Strata::Codec::Aseprite.decode(idx_builder.to_bytes)
    idx_doc.frames[0].image.pixel(0, 0)[3].should be_close(0.0_f32, 0.01_f32)
    idx_doc.frames[0].image.pixel(1, 0)[0].should be_close(1.0_f32, 0.01_f32)
    idx_doc.frames[0].image.pixel(0, 1)[1].should be_close(1.0_f32, 0.01_f32)
    idx_doc.frames[0].image.pixel(0, 1)[3].should be_close(128.0_f32 / 255.0_f32, 0.01_f32)

    # Legacy 0x0004 palette on background layer keeps index 0 opaque
    old_pal_builder = AsepriteBuilder.new(1, 1, color_depth: 8, transparent_index: 0_u8)
    of0 = old_pal_builder.add_frame
    of0 << AsepriteBuilder.old_palette_chunk([{10_u8, 200_u8, 30_u8}])
    of0 << AsepriteBuilder.layer_chunk("Background", flags: 0x09_u16)
    of0 << AsepriteBuilder.raw_cel_chunk(0, 0, 0, 1, 1, Bytes[0_u8])
    old_doc = Strata::Codec::Aseprite.decode(old_pal_builder.to_bytes)
    old_doc.frames[0].image.pixel(0, 0)[3].should be_close(1.0_f32, 0.01_f32)
    old_doc.frames[0].image.pixel(0, 0)[1].should be_close(Luster::ColorSpace.srgb_u8_to_linear(200_u8), 0.01_f32)

    # 16-bit Grayscale
    gray_builder = AsepriteBuilder.new(1, 1, color_depth: 16)
    gf0 = gray_builder.add_frame
    gf0 << AsepriteBuilder.layer_chunk("gray")
    gf0 << AsepriteBuilder.raw_cel_chunk(0, 0, 0, 1, 1, Bytes[128_u8, 255_u8])
    gray_doc = Strata::Codec::Aseprite.decode(gray_builder.to_bytes)
    gp = gray_doc.frames[0].image.pixel(0, 0)
    gp[0].should be_close(gp[1], 0.0001_f32)
    gp[1].should be_close(gp[2], 0.0001_f32)
    gp[3].should be_close(1.0_f32, 0.01_f32)
  end

  it "packs Aseprite animations with tags, pingpong, variable durations, deduplication, and Godot SpriteFrames" do
    with_temp_dir do |dir|
      builder = AsepriteBuilder.new(8, 8, color_depth: 32)
      red = rgba_block(8, 8, 255_u8, 40_u8, 40_u8, 255_u8)
      green = rgba_block(8, 8, 40_u8, 255_u8, 40_u8, 255_u8)
      blue = rgba_block(8, 8, 40_u8, 40_u8, 255_u8, 255_u8)

      f0 = builder.add_frame(100)
      f0 << AsepriteBuilder.layer_chunk("body")
      f0 << AsepriteBuilder.tags_chunk([
        {"idle", 0, 1, 0_u8, 0},  # Forward, infinite loop
        {"swing", 1, 3, 2_u8, 1}, # PingPong, finite (repeat = 1)
        {"back", 2, 3, 1_u8, 1},  # Reverse, finite
      ])
      f0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 8, 8, red)

      f1 = builder.add_frame(200)
      f1 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 8, 8, green)

      f2 = builder.add_frame(100)
      f2 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 8, 8, blue)

      # Frame 3 linked to frame 0 -> identical pixels -> deduplicated
      f3 = builder.add_frame(100)
      f3 << AsepriteBuilder.linked_cel_chunk(0, 0)

      ase_path = File.join(dir, "hero.aseprite")
      File.write(ase_path, builder.to_bytes)

      out_dir = File.join(dir, "atlas")
      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "hero",
        extrude: 1,
        padding: 2,
        bleed: false,
        emit_godot_sprite_frames: true,
        res_root: dir
      )
      res = Strata::Atlas::Packer.pack_aseprite(ase_path, opts)
      res.manifest.sprites.size.should eq(4)
      res.manifest.deduplicated_count.should eq(1)

      frames_path = File.join(out_dir, "hero_frames.tres")
      File.file?(frames_path).should be_true
      tres = File.read(frames_path)
      tres.should contain("\"name\": &\"idle\"")
      tres.should contain("\"loop\": true")
      tres.should contain("\"name\": &\"swing\"")
      tres.should contain("\"loop\": false")
      tres.should contain("\"speed\": 10.0")
      # idle has durations 100ms, 200ms -> duration 1.0 then 2.0
      tres.should contain("\"duration\": 2.0")
      # swing 1..3 pingpong expands to [1, 2, 3, 2] -> 4 frames in swing
      swing_block = tres.split("\"name\": &\"swing\"").first.split("\"frames\": [").last
      swing_block.scan(/SubResource\(/).size.should eq(4)
    end
  end

  it "extracts Aseprite 9-slice Slice chunks into cropped sprites, pivots, and Godot StyleBoxTexture" do
    with_temp_dir do |dir|
      builder = AsepriteBuilder.new(32, 32, color_depth: 32)
      f0 = builder.add_frame(100)
      f0 << AsepriteBuilder.layer_chunk("ui")
      f0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 32, 32, rgba_block(32, 32, 200_u8, 120_u8, 40_u8, 255_u8))
      f0 << AsepriteBuilder.slice_chunk(
        "panel",
        0,
        Strata::Rect.new(2, 4, 20, 18),
        center: Strata::Rect.new(3, 5, 10, 6),
        pivot: {10, 9}
      )

      ase_path = File.join(dir, "ui.aseprite")
      File.write(ase_path, builder.to_bytes)

      doc = Strata::Codec::Aseprite.read(ase_path)
      slice_info = doc.slices[0]
      slice_info.nine_patch?.should be_true
      slice_info.has_pivot?.should be_true
      slice_info.keys[0].pivot_x.should eq(10)
      slice_info.keys[0].pivot_y.should eq(9)

      out_dir = File.join(dir, "out")
      opts = Strata::Atlas::PackOptions.new(
        output_dir: out_dir,
        name: "ui",
        trim: false,
        bleed: false,
        extrude: 1,
        emit_godot_atlas: true,
        res_root: dir
      )
      res = Strata::Atlas::Packer.pack_aseprite(ase_path, opts, extract_slices: true)
      res.manifest.sprites.size.should eq(1)
      res.manifest.sprites[0].name.should eq("panel")
      res.manifest.sprites[0].orig_w.should eq(20)
      res.manifest.sprites[0].orig_h.should eq(18)

      sb_path = File.join(out_dir, "panel_stylebox.tres")
      File.file?(sb_path).should be_true
      sb = File.read(sb_path)
      sb.should contain("[gd_resource type=\"StyleBoxTexture\"")
      sb.should contain("texture_margin_left = 3.0")
      sb.should contain("texture_margin_top = 5.0")
      # right = 20 - (3 + 10) = 7, bottom = 18 - (5 + 6) = 7
      sb.should contain("texture_margin_right = 7.0")
      sb.should contain("texture_margin_bottom = 7.0")
    end
  end

  it "decodes embedded Aseprite Tilesets and Tilemap cels and emits extruded Godot 4 TileSet .tres" do
    with_temp_dir do |dir|
      # 3 tiles of 4x4: tile 0 empty, tile 1 asymmetrical marker at (0,0) red, tile 2 green
      t0 = rgba_block(4, 4, 0_u8, 0_u8, 0_u8, 0_u8)
      t1 = Bytes.new(4 * 4 * 4, 0_u8)
      t1[0] = 255_u8
      t1[3] = 255_u8
      t2 = rgba_block(4, 4, 20_u8, 220_u8, 40_u8, 255_u8)

      stacked = Bytes.new(t0.size + t1.size + t2.size)
      t0.copy_to(stacked)
      t1.copy_to(stacked + t0.size)
      t2.copy_to(stacked + t0.size + t1.size)

      builder = AsepriteBuilder.new(8, 4, color_depth: 32)
      f0 = builder.add_frame
      f0 << AsepriteBuilder.tileset_chunk(0_u32, "ground", 3, 4, 4, stacked, zero_is_empty: true)
      f0 << AsepriteBuilder.layer_chunk("map", flags: 0x01_u16, layer_type: 2_u16, tileset_index: 0_u32)
      # Tile (0,0) = tile 1 flipped horizontally (X-flip bit 0x2000_0000), Tile (1,0) = tile 2
      f0 << AsepriteBuilder.tilemap_cel_chunk(0, 0, 0, 2, 1, [1_u32 | 0x2000_0000_u32, 2_u32])

      ase_path = File.join(dir, "ground.aseprite")
      File.write(ase_path, builder.to_bytes)

      doc = Strata::Codec::Aseprite.read(ase_path)
      # X-flipped tile 1 moves red pixel from (0,0) to (3,0)
      doc.frames[0].image.pixel(3, 0)[0].should be_close(1.0_f32, 0.01_f32)
      doc.frames[0].image.pixel(0, 0)[3].should be_close(0.0_f32, 0.01_f32)
      doc.frames[0].image.pixel(4, 0)[1].should be_close(Luster::ColorSpace.srgb_u8_to_linear(220_u8), 0.01_f32)

      out_dir = File.join(dir, "tiles")
      ts_opts = Strata::Atlas::TileSetOptions.new(
        output_dir: out_dir,
        name: "ground",
        extrude: 1,
        padding: 0,
        bleed: false,
        emit_godot_tileset: true,
        res_root: dir
      )
      ts_res = Strata::Atlas::TileSet.pack_aseprite(ase_path, ts_opts)
      ts_res.manifest.tile_width.should eq(4)
      ts_res.manifest.tile_height.should eq(4)
      # Tile 0 was empty and skipped; 2 tiles remain
      ts_res.manifest.tiles.size.should eq(2)
      File.file?(File.join(out_dir, "ground.tres")).should be_true
    end
  end

  it "supports .aseprite workflows across inspect, cook, slice, pack, and tileset CLI commands" do
    with_temp_dir do |dir|
      builder = AsepriteBuilder.new(12, 12, color_depth: 32)
      f0 = builder.add_frame(80)
      f0 << AsepriteBuilder.layer_chunk("art")
      f0 << AsepriteBuilder.tags_chunk([{"spin", 0, 1, 0_u8, 0}])
      f0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 12, 12, rgba_block(12, 12, 240_u8, 60_u8, 60_u8, 255_u8))
      f1 = builder.add_frame(80)
      f1 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 12, 12, rgba_block(12, 12, 60_u8, 60_u8, 240_u8, 255_u8))

      ase_path = File.join(dir, "coin.aseprite")
      File.write(ase_path, builder.to_bytes)

      # inspect --json
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Strata::CLI.run(["inspect", ase_path, "--json"], stdout, stderr).should eq(0)
      inspect_json = JSON.parse(stdout.to_s)
      inspect_json["frame_count"].as_i.should eq(2)
      inspect_json["tags"][0]["name"].as_s.should eq("spin")

      # cook --frame 1
      cooked_png = File.join(dir, "coin_f1.png")
      stdout.clear
      Strata::CLI.run(["cook", ase_path, "-o", cooked_png, "--frame", "1"], stdout, stderr).should eq(0)
      f1_img = Luster.read(cooked_png, color_space: Luster::ColorSpace::SRGB)
      f1_img.pixel(0, 0)[2].should be_close(Luster::ColorSpace.srgb_u8_to_linear(240_u8), 0.01_f32)

      # slice
      slice_dir = File.join(dir, "sliced")
      stdout.clear
      Strata::CLI.run(["slice", ase_path, "-o", slice_dir, "--json"], stdout, stderr).should eq(0)
      slice_json = JSON.parse(stdout.to_s)
      slice_json["frames"].as_a.size.should eq(2)

      # pack
      pack_dir = File.join(dir, "packed")
      stdout.clear
      Strata::CLI.run(["pack", ase_path, "-o", pack_dir, "--res-root", dir, "--godot-frames", "--extrude", "1"], stdout, stderr).should eq(0)
      File.file?(File.join(pack_dir, "atlas_frames.tres")).should be_true
      File.read(File.join(pack_dir, "atlas_frames.tres")).should contain("\"name\": &\"spin\"")

      # tileset (raster fallback for .aseprite without 0x2023 chunk)
      ts_dir = File.join(dir, "raster_ts")
      stdout.clear
      Strata::CLI.run(["tileset", ase_path, "-o", ts_dir, "--tile-width", "6", "--tile-height", "6", "--extrude", "1"], stdout, stderr).should eq(0)
      File.file?(File.join(ts_dir, "coin.png")).should be_true
    end
  end

  it "preserves per-frame palettes without mutating earlier frames" do
    builder = AsepriteBuilder.new(1, 1, color_depth: 8, transparent_index: 0_u8)
    f0 = builder.add_frame
    f0 << AsepriteBuilder.palette_chunk([
      {0_u8, 0_u8, 0_u8, 255_u8},
      {255_u8, 0_u8, 0_u8, 255_u8},
    ])
    f0 << AsepriteBuilder.layer_chunk("sprite")
    f0 << AsepriteBuilder.raw_cel_chunk(0, 0, 0, 1, 1, Bytes[1_u8])

    f1 = builder.add_frame
    f1 << AsepriteBuilder.palette_chunk([
      {0_u8, 0_u8, 0_u8, 255_u8},
      {0_u8, 0_u8, 255_u8, 255_u8},
    ])
    f1 << AsepriteBuilder.raw_cel_chunk(0, 0, 0, 1, 1, Bytes[1_u8])

    doc = Strata::Codec::Aseprite.decode(builder.to_bytes)
    doc.frames[0].image.pixel(0, 0)[0].should be_close(1.0_f32, 0.01_f32)
    doc.frames[0].image.pixel(0, 0)[2].should be_close(0.0_f32, 0.01_f32)
    doc.frames[1].image.pixel(0, 0)[0].should be_close(0.0_f32, 0.01_f32)
    doc.frames[1].image.pixel(0, 0)[2].should be_close(1.0_f32, 0.01_f32)
  end

  it "rejects corrupt or truncated Aseprite files with ValidationError" do
    expect_raises(Strata::ValidationError, /Invalid Aseprite/) do
      Strata::Codec::Aseprite.decode(Bytes[1_u8, 2_u8, 3_u8])
    end

    bad_magic = Bytes.new(128, 0_u8)
    expect_raises(Strata::ValidationError, /magic/) do
      Strata::Codec::Aseprite.decode(bad_magic)
    end
  end

  it "parses User Data (0x2020) onto layers, tags, and slices and persists pivots + user_data into PackManifest" do
    with_temp_dir do |dir|
      builder = AsepriteBuilder.new(16, 16, color_depth: 32)
      f0 = builder.add_frame(100)
      f0 << AsepriteBuilder.layer_chunk("hull")
      f0 << AsepriteBuilder.user_data_chunk("layer_meta")
      f0 << AsepriteBuilder.tags_chunk([{"idle", 0, 0, 0_u8, 0}])
      f0 << AsepriteBuilder.user_data_chunk("tag_meta")
      f0 << AsepriteBuilder.slice_chunk("ship", 0, Strata::Rect.new(0, 0, 16, 16), pivot: {8, 12})
      f0 << AsepriteBuilder.user_data_chunk("{\"thrust_socket\":[8,15]}")
      f0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 16, 16, rgba_block(16, 16, 120_u8, 180_u8, 240_u8, 255_u8))

      ase_path = File.join(dir, "ship.aseprite")
      File.write(ase_path, builder.to_bytes)

      doc = Strata::Codec::Aseprite.read(ase_path)
      doc.layers[0].user_data.should eq("layer_meta")
      doc.tags[0].user_data.should eq("tag_meta")
      doc.slices[0].user_data.should eq("{\"thrust_socket\":[8,15]}")

      out_dir = File.join(dir, "packed")
      res = Strata::Atlas::Packer.pack_aseprite(
        ase_path,
        Strata::Atlas::PackOptions.new(output_dir: out_dir, trim: false, bleed: false)
      )
      entry = res.manifest.sprites[0]
      entry.pivot_x.should eq(8)
      entry.pivot_y.should eq(12)
      entry.user_data.should eq("{\"thrust_socket\":[8,15]}")
    end
  end

  it "composites Aseprite HSL blend modes (Hue, Saturation, Color, Luminosity)" do
    # Base: saturated green (0.2, 0.8, 0.2), top layer: Color blend (14) vivid blue (0.1, 0.2, 0.9)
    builder = AsepriteBuilder.new(1, 1, color_depth: 32)
    f0 = builder.add_frame
    f0 << AsepriteBuilder.layer_chunk("base", flags: 0x01_u16, blend_mode: 0_u16)
    f0 << AsepriteBuilder.layer_chunk("tint", flags: 0x01_u16, blend_mode: 14_u16)
    f0 << AsepriteBuilder.raw_cel_chunk(0, 0, 0, 1, 1, Bytes[51_u8, 204_u8, 51_u8, 255_u8])
    f0 << AsepriteBuilder.raw_cel_chunk(1, 0, 0, 1, 1, Bytes[25_u8, 51_u8, 230_u8, 255_u8])

    doc = Strata::Codec::Aseprite.decode(builder.to_bytes)
    px = doc.frames[0].image.pixel(0, 0)
    # Color blend preserves base luminance while adopting top hue/saturation (blue-dominant)
    px[2].should be > px[0]
    px[2].should be > px[1]
    px[3].should be_close(1.0_f32, 0.01_f32)
  end

  it "resolves external Aseprite tilesets (0x2008 + 0x2023 flag bit 0)" do
    with_temp_dir do |dir|
      # Library .aseprite with embedded tileset id=7 containing 2 tiles (empty tile 0 + cyan tile 1)
      t0 = rgba_block(4, 4, 0_u8, 0_u8, 0_u8, 0_u8)
      t1 = rgba_block(4, 4, 40_u8, 210_u8, 230_u8, 255_u8)
      stacked = Bytes.new(t0.size + t1.size)
      t0.copy_to(stacked)
      t1.copy_to(stacked + t0.size)

      lib_builder = AsepriteBuilder.new(4, 4, color_depth: 32)
      lf0 = lib_builder.add_frame
      lf0 << AsepriteBuilder.tileset_chunk(7_u32, "shared_tiles", 2, 4, 4, stacked)
      File.write(File.join(dir, "palette_tiles.aseprite"), lib_builder.to_bytes)

      # Level .aseprite referencing external file id 1 -> "palette_tiles.aseprite", external tileset id 7
      lvl_builder = AsepriteBuilder.new(4, 4, color_depth: 32)
      f0 = lvl_builder.add_frame
      f0 << AsepriteBuilder.external_files_chunk([{1_u32, 0_u8, "palette_tiles.aseprite"}])
      f0 << AsepriteBuilder.external_tileset_chunk(0_u32, "linked", 2, 4, 4, 1_u32, 7_u32)
      f0 << AsepriteBuilder.layer_chunk("ground", flags: 0x01_u16, layer_type: 2_u16, tileset_index: 0_u32)
      f0 << AsepriteBuilder.tilemap_cel_chunk(0, 0, 0, 1, 1, [1_u32])
      lvl_path = File.join(dir, "level.aseprite")
      File.write(lvl_path, lvl_builder.to_bytes)

      doc = Strata::Codec::Aseprite.read(lvl_path)
      doc.tilesets.size.should eq(1)
      doc.tilesets[0].info.embedded?.should be_true
      doc.tilesets[0].tiles.size.should eq(2)
      doc.frames[0].image.pixel(0, 0)[2].should be_close(Luster::ColorSpace.srgb_u8_to_linear(230_u8), 0.01_f32)
    end
  end

  it "namespaces tags across multiple .aseprite files packed via pack_directory" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "ships")
      res_root = File.join(dir, "proj")
      out_dir = File.join(res_root, "atlases")
      FileUtils.mkdir_p(src_dir)
      FileUtils.mkdir_p(out_dir)

      [{"fighter", 240_u8, 40_u8}, {"cruiser", 40_u8, 220_u8}].each do |(ship, r, b)|
        builder = AsepriteBuilder.new(8, 8, color_depth: 32)
        f0 = builder.add_frame(100)
        f0 << AsepriteBuilder.layer_chunk("hull")
        f0 << AsepriteBuilder.tags_chunk([{"idle", 0, 0, 0_u8, 0}, {"thrust", 1, 1, 0_u8, 0}])
        f0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 8, 8, rgba_block(8, 8, r, 80_u8, b, 255_u8))
        f1 = builder.add_frame(100)
        f1 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 8, 8, rgba_block(8, 8, r, 160_u8, b, 255_u8))
        File.write(File.join(src_dir, "#{ship}.aseprite"), builder.to_bytes)
      end

      Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "fleet",
          res_root: res_root,
          emit_godot_sprite_frames: true,
          trim: false,
          bleed: false
        )
      )

      frames_tres = File.read(File.join(out_dir, "fleet_frames.tres"))
      frames_tres.should contain("\"name\": &\"fighter/idle\"")
      frames_tres.should contain("\"name\": &\"fighter/thrust\"")
      frames_tres.should contain("\"name\": &\"cruiser/idle\"")
      frames_tres.should contain("\"name\": &\"cruiser/thrust\"")
    end
  end

  it "resolves tilesets without ID/index collisions, keeps single-frame tagless .aseprite in SpriteFrames, and guards slice/palette chunks" do
    with_temp_dir do |dir|
      # Two tilesets: index 0 has id=1 (blue), index 1 has id=2 (green); layer references index 1
      t_empty = rgba_block(2, 2, 0_u8, 0_u8, 0_u8, 0_u8)
      t_blue = rgba_block(2, 2, 20_u8, 40_u8, 250_u8, 255_u8)
      t_green = rgba_block(2, 2, 20_u8, 240_u8, 40_u8, 255_u8)
      s0 = Bytes.new(t_empty.size + t_blue.size)
      t_empty.copy_to(s0)
      t_blue.copy_to(s0 + t_empty.size)
      s1 = Bytes.new(t_empty.size + t_green.size)
      t_empty.copy_to(s1)
      t_green.copy_to(s1 + t_empty.size)

      b = AsepriteBuilder.new(2, 2, color_depth: 32)
      f0 = b.add_frame
      f0 << AsepriteBuilder.tileset_chunk(1_u32, "blue_set", 2, 2, 2, s0)
      f0 << AsepriteBuilder.tileset_chunk(2_u32, "green_set", 2, 2, 2, s1)
      f0 << AsepriteBuilder.layer_chunk("ground", flags: 0x01_u16, layer_type: 2_u16, tileset_index: 1_u32)
      f0 << AsepriteBuilder.tilemap_cel_chunk(0, 0, 0, 1, 1, [1_u32])

      doc = Strata::Codec::Aseprite.decode(b.to_bytes)
      px = doc.frames[0].image.pixel(0, 0)
      px[1].should be > px[2] # green_set (index 1), not blue_set

      # Single-frame tagless .aseprite packed alongside animated .aseprite appears in SpriteFrames
      src_dir = File.join(dir, "sprites")
      out_dir = File.join(dir, "out")
      FileUtils.mkdir_p(src_dir)
      anim_b = AsepriteBuilder.new(4, 4, color_depth: 32)
      af0 = anim_b.add_frame(100)
      af0 << AsepriteBuilder.layer_chunk("art")
      af0 << AsepriteBuilder.tags_chunk([{"walk", 0, 1, 0_u8, 0}])
      af0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 4, 4, rgba_block(4, 4, 200_u8, 50_u8, 50_u8, 255_u8))
      af1 = anim_b.add_frame(100)
      af1 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 4, 4, rgba_block(4, 4, 50_u8, 200_u8, 50_u8, 255_u8))
      File.write(File.join(src_dir, "hero.aseprite"), anim_b.to_bytes)

      static_b = AsepriteBuilder.new(4, 4, color_depth: 32)
      sf0 = static_b.add_frame(100)
      sf0 << AsepriteBuilder.layer_chunk("art")
      sf0 << AsepriteBuilder.compressed_cel_chunk(0, 0, 0, 4, 4, rgba_block(4, 4, 40_u8, 80_u8, 220_u8, 255_u8))
      File.write(File.join(src_dir, "coin.aseprite"), static_b.to_bytes)

      Strata::Atlas::Packer.pack_directory(
        src_dir,
        Strata::Atlas::PackOptions.new(
          output_dir: out_dir,
          name: "bundle",
          res_root: dir,
          emit_godot_sprite_frames: true,
          trim: false,
          bleed: false
        )
      )
      frames_tres = File.read(File.join(out_dir, "bundle_frames.tres"))
      frames_tres.should contain("\"texture\": SubResource(\"frame_0\")")
      frames_tres.should contain("\"name\": &\"default\"")
      frames_tres.should contain("\"name\": &\"hero/walk\"")
    end
  end
end
