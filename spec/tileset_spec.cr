require "./spec_helper"

describe "Strata Grid TileSet & Godot 4 TileSetEmitter" do
  it "cooks a raw tileset sheet with per-tile edge extrusion, preserves layout, and snaps POT" do
    with_temp_dir do |dir|
      # 2x2 grid of 4x4 tiles, leaving cell (1, 0) completely transparent
      sheet = Luster::Image.new(8, 8, Luster::ColorSpace::SRGB)
      4.times do |y|
        4.times do |x|
          sheet.set_pixel(x, y, 0.9_f32, 0.2_f32, 0.2_f32, 1.0_f32)         # (0,0) red
          sheet.set_pixel(x, 4 + y, 0.2_f32, 0.9_f32, 0.2_f32, 1.0_f32)     # (0,1) green
          sheet.set_pixel(4 + x, 4 + y, 0.2_f32, 0.3_f32, 0.9_f32, 1.0_f32) # (1,1) blue
        end
      end
      sheet_path = File.join(dir, "terrain.png")
      Luster.write(sheet_path, sheet)

      out_dir = File.join(dir, "cooked")
      opts = Strata::Atlas::TileSetOptions.new(
        output_dir: out_dir,
        name: "terrain",
        tile_width: 4,
        tile_height: 4,
        extrude: 2,
        padding: 1,
        bleed: false,
        pot: true,
        debug_overlay: true
      )
      res = Strata::Atlas::TileSet.pack_sheet(sheet_path, opts, preserve_layout: true)
      m = res.manifest

      m.margins.should eq(2)
      m.separation.should eq(5) # 2 * extrude + padding
      # used_w = 2*2 + 2*4 + 1*5 = 17 -> next POT 32
      m.width.should eq(32)
      m.height.should eq(32)
      m.tiles.size.should eq(3)
      m.tiles.map { |tile| {tile.col, tile.row} }.should eq([{0, 0}, {0, 1}, {1, 1}])

      # Tile (1, 1) region starts at x = 2 + 1 * (4 + 5) = 11, y = 11
      t11 = m.tiles.find! { |tile| tile.col == 1 && tile.row == 1 }
      t11.region.should eq(Strata::Rect.new(11, 11, 4, 4))

      # Extruded gutter pixels around (0,0) span 0..7 (red), with 1px transparent padding gap at 8
      img = Luster.read(res.image_path, color_space: Luster::ColorSpace::SRGB)
      img.pixel(0, 0)[0].should be_close(0.9_f32, 0.01_f32)
      img.pixel(7, 7)[0].should be_close(0.9_f32, 0.01_f32)
      img.pixel(8, 8)[3].should be_close(0.0_f32, 0.01_f32)

      # Extruded border of (1,1) at (9,9) is blue
      img.pixel(9, 9)[2].should be_close(0.9_f32, 0.01_f32)

      res.debug_path.should_not be_nil
      File.file?(res.debug_path.not_nil!).should be_true
      m.files.should contain("terrain_debug.png")
    end
  end

  it "packs a directory of uniform tiles and rejects mismatched tile dimensions" do
    with_temp_dir do |dir|
      src_dir = File.join(dir, "tiles")
      out_dir = File.join(dir, "out")
      FileUtils.mkdir_p(src_dir)

      Luster.write(File.join(src_dir, "a.png"), make_sprite_with_border(8, 8, 0, 1.0_f32, 0.0_f32, 0.0_f32))
      Luster.write(File.join(src_dir, "b.png"), make_sprite_with_border(8, 8, 0, 0.0_f32, 1.0_f32, 0.0_f32))
      Luster.write(File.join(src_dir, "c.png"), make_sprite_with_border(8, 8, 0, 0.0_f32, 0.0_f32, 1.0_f32))

      res = Strata::Atlas::TileSet.pack_directory(
        src_dir,
        Strata::Atlas::TileSetOptions.new(output_dir: out_dir, name: "props", columns: 2, extrude: 1, bleed: false)
      )
      res.manifest.columns.should eq(2)
      res.manifest.rows.should eq(2)
      res.manifest.tiles.size.should eq(3)

      Luster.write(File.join(src_dir, "bad.png"), make_sprite_with_border(12, 8, 0, 1.0_f32, 1.0_f32, 1.0_f32))
      expect_raises(Strata::ValidationError, /expected uniform 8x8/) do
        Strata::Atlas::TileSet.pack_directory(src_dir, Strata::Atlas::TileSetOptions.new(output_dir: out_dir))
      end
    end
  end

  it "emits and non-destructively merges TileSetAtlasSource and TileSet .tres preserving physics and terrains" do
    fresh_src = Strata::Godot::TileSetEmitter.emit_atlas_source(
      "res://tiles/terrain.png",
      16,
      16,
      [{0, 0}, {1, 0}],
      margins: 2,
      separation: 4
    )
    fresh_src.should contain("[gd_resource type=\"TileSetAtlasSource\" load_steps=2 format=3]")
    fresh_src.should contain("margins = Vector2i(2, 2)")
    fresh_src.should contain("separation = Vector2i(4, 4)")
    fresh_src.should contain("texture_region_size = Vector2i(16, 16)")
    fresh_src.should contain("0:0/0 = 0")
    fresh_src.should contain("1:0/0 = 0")

    existing_tileset = <<-TRES
      [gd_resource type="TileSet" load_steps=3 format=3 uid="uid://tileset123"]

      [ext_resource type="Texture2D" uid="uid://tex456" path="res://raw/old_terrain.png" id="1_abc"]

      [sub_resource type="TileSetAtlasSource" id="TileSetAtlasSource_0"]
      texture = ExtResource("1_abc")
      texture_region_size = Vector2i(8, 8)
      0:0/0 = 0
      0:0/0/terrain_set = 0
      0:0/0/physics_layer_0/polygon_0/points = PackedVector2Array(-8, -8, 8, -8, 8, 8, -8, 8)
      2:2/0 = 0

      [resource]
      tile_size = Vector2i(8, 8)
      physics_layer_0/collision_layer = 1
      terrain_set_0/mode = 0
      sources/0 = SubResource("TileSetAtlasSource_0")
      TRES

    merged = Strata::Godot::TileSetEmitter.merge_tile_set(
      existing_tileset,
      "res://cooked/terrain.png",
      16,
      16,
      [{0, 0}, {1, 0}],
      margins: 2,
      separation: 4,
      prune_removed: false
    )
    merged.should contain("uid=\"uid://tileset123\"")
    merged.should contain("uid=\"uid://tex456\" path=\"res://cooked/terrain.png\"")
    merged.should contain("margins = Vector2i(2, 2)")
    merged.should contain("separation = Vector2i(4, 4)")
    merged.should contain("texture_region_size = Vector2i(16, 16)")
    merged.should contain("tile_size = Vector2i(16, 16)")
    merged.should contain("physics_layer_0/collision_layer = 1")
    merged.should contain("terrain_set_0/mode = 0")
    merged.should contain("0:0/0/physics_layer_0/polygon_0/points = PackedVector2Array(-8, -8, 8, -8, 8, 8, -8, 8)")
    merged.should contain("1:0/0 = 0")
    merged.should contain("2:2/0 = 0")

    pruned = Strata::Godot::TileSetEmitter.merge_tile_set(
      existing_tileset,
      "res://cooked/terrain.png",
      16,
      16,
      [{0, 0}, {1, 0}],
      margins: 2,
      separation: 4,
      prune_removed: true
    )
    pruned.should_not contain("2:2/0 = 0")
    pruned.should contain("0:0/0/physics_layer_0/polygon_0/points")
  end

  it "runs strata tileset CLI and preserves designer metadata across rebuilds" do
    with_temp_dir do |dir|
      res_root = File.join(dir, "game")
      out_dir = File.join(res_root, "tilesets")
      FileUtils.mkdir_p(out_dir)

      sheet = Luster::Image.new(16, 8, Luster::ColorSpace::SRGB)
      8.times do |y|
        8.times do |x|
          sheet.set_pixel(x, y, 0.8_f32, 0.3_f32, 0.2_f32, 1.0_f32)
          sheet.set_pixel(8 + x, y, 0.2_f32, 0.7_f32, 0.9_f32, 1.0_f32)
        end
      end
      sheet_path = File.join(dir, "world_tiles.png")
      Luster.write(sheet_path, sheet)

      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new

      Strata::CLI.run([
        "tileset", sheet_path, "-o", out_dir,
        "--tile-width", "8", "--tile-height", "8",
        "--extrude", "2", "--res-root", res_root,
        "--godot-tileset", "--godot-atlas-source", "--json",
      ], stdout_io, stderr_io).should eq(0)

      ts_path = File.join(out_dir, "world_tiles.tres")
      src_path = File.join(out_dir, "world_tiles_source.tres")
      File.file?(ts_path).should be_true
      File.file?(src_path).should be_true

      # Simulate designer editing physics/terrain properties inside world_tiles.tres
      File.write(ts_path, File.read(ts_path) + "0:0/0/physics_layer_0/polygon_0/points = PackedVector2Array(-4, -4, 4, -4, 4, 4, -4, 4)\n")

      stdout_io.clear
      Strata::CLI.run([
        "tileset", sheet_path, "-o", out_dir,
        "--tile-width", "8", "--tile-height", "8",
        "--extrude", "2", "--res-root", res_root,
        "--godot-tileset", "--godot-atlas-source", "--json",
      ], stdout_io, stderr_io).should eq(0)

      File.read(ts_path).should contain("0:0/0/physics_layer_0/polygon_0/points = PackedVector2Array(-4, -4, 4, -4, 4, 4, -4, 4)")
    end
  end
end
