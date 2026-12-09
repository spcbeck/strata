# strata

Crystal 2D sprite, UI art, spritesheet slicing, and MaxRects texture atlas pipeline library and CLI powered by [`luster`](https://github.com/spcbeck/luster), with first-class **Godot 4** and [`geode`](https://github.com/spcbeck/geode) support.

## Build & Test

```sh
shards install
shards build --release -Dexecution_context
crystal spec
crystal spec -Dexecution_context
```

For local co-development alongside `luster`:

```sh
cp shard.override.yml.example shard.override.yml
SHARDS_OVERRIDE=shard.override.yml shards install
```

## CLI Commands

| Command | Purpose |
| :--- | :--- |
| `strata inspect` | Analyze sprite dimensions, transparency, trim bounds, wasted margin, or `.ase`/`.aseprite` metadata |
| `strata cook` | Process single sprites, `.aseprite` frames, or directory trees (trim, scale, resize, bleed, POT pad/stretch, margin, premultiply alpha) |
| `strata pack` | Pack sprites, sheets, or `.aseprite` animations/slices into MaxRects atlases with deduplication, JSON manifest, debug overlays, and Godot 4 `.tres` |
| `strata slice` | Slice uniform grid/strip spritesheets or `.aseprite` animations into individual frame images |
| `strata tileset` | Cook extruded grid or `.aseprite` tilesets + non-destructive Godot 4 `TileSet` / `TileSetAtlasSource` `.tres` |
| `strata check` | Audit 2D sprite budgets, atlas manifest integrity/fill ratios, and Godot 4 2D `.import` sidecars |

Exit codes: `0` on success, `1` on validation/argument/IO error, `2` on check failure.

```sh
# Inspect 2D sprite dimensions, transparency, and trim waste
strata inspect ui/portraits/captain.png --alpha-threshold 0.02 --json

# Cook single sprite or directory tree (aspect-preserving POT pad + margin + bleed)
strata cook raw/icon.png -o cooked/icon.png --scale 0.5 --pot --pot-mode pad --margin 2 --bleed --format png
strata cook raw/ui -o cooked/ui --trim --bleed --jobs 8

# Frame, sharpen, and polish portrait cards or outlined HUD icons in linear light
strata cook raw/portrait.png -o cooked/portrait_card.png \
  --width 256 --height 256 --fit-mode cover --sharpen 0.45 --vignette 0.25 --corner-radius 16
strata cook raw/badge.png -o cooked/badge.png \
  --outline-width 2 --outline-color "#ffffff" --shadow-offset 0,4 --shadow-blur 4 --shadow-color "#00000080"

# Slice a grid spritesheet into frames (skipping empty cells)
strata slice raw/hero_sheet.png -o raw/hero --tile-width 64 --tile-height 64 --margin 1 --spacing 2

# Cook an extruded uniform-grid tileset and non-destructively update Godot 4 TileSet .tres
strata tileset raw/terrain_sheet.png -o cooked/tilesets --tile-width 16 --tile-height 16 \
  --extrude 2 --res-root ./game --godot-tileset --godot-atlas-source

# Pack sprites into compact MaxRects atlas + Godot 4 AtlasTexture / SpriteFrames / StyleBoxTexture .tres
strata pack raw/sprites -o cooked/ui_atlas --res-root ./game \
  --trim --bleed --extrude 2 --pot --clean-stale \
  --godot-atlas --godot-frames --godot-filter-clip --anim-config anims.json --nine-slice-config panels.json

# Pack each top-level subfolder into its own atlas, slice & pack a spritesheet, or pack an .aseprite file directly
strata pack raw/art_packs -o cooked/atlases --group-by-dir --pot
strata pack raw/hero_sheet.png -o cooked/hero --columns 4 --rows 1 --res-root ./game --godot-frames
strata pack raw/hero.aseprite -o cooked/hero --res-root ./game --godot-frames --extrude 1
strata pack raw/ui_panels.aseprite -o cooked/ui --extract-slices --res-root ./game --godot-atlas

# Audit 2D sprite budgets, atlas manifests, and Godot 4 .import sidecars
strata check assets/textures/portraits --max-size 1024 --forbid-unused-alpha --require-lossless --target godot4
strata check cooked/ui_atlas/atlas.json --max-pages 2 --min-fill-ratio 0.5 --target godot4
```

## Library Usage

```crystal
require "strata"

# Cook a single sprite with aspect-preserving POT padding
opts = Strata::CookOptions.new(
  trim: true,
  bleed: true,
  pot: true,
  pot_mode: Strata::Transforms::Resize::PotMode::Pad,
  margin: 2
)
cook_result = Strata::Cooker.cook_file("raw/badge.png", "cooked/badge.png", opts)

# Pack an atlas directory with deduplication and stale output cleanup
pack_opts = Strata::Atlas::PackOptions.new(
  output_dir: "game/assets/atlases",
  name: "ui",
  pot: true,
  clean_stale: true,
  emit_godot_atlas: true,
  emit_godot_sprite_frames: true,
  res_root: "game"
)
pack_result = Strata::Atlas::Packer.pack_directory("raw/ui", pack_opts)
puts "Fill ratio: #{pack_result.manifest.fill_ratio}, deduplicated: #{pack_result.manifest.deduplicated_count}"
```

## Atlas Manifest JSON (`<name>.json`)

`strata pack` emits `<name>.json` containing:
- `name`: Atlas base name.
- `deduplicated_count`: Number of sprites aliased to identical trimmed pixel buffers.
- `fill_ratio`: Aggregate `used_pixels / total_page_area` across all pages.
- `files`: Sorted relative paths of all artifacts emitted for this atlas (pages, `.tres`, debug overlays, manifest).
- `pages[]`: `{index, path, width, height, sprite_count, used_pixels, fill_ratio}`.
- `sprites[]`: `{name, page, region: {x, y, w, h}, orig_w, orig_h, margin_left, margin_top, margin_w, margin_h, trimmed, rotated, alias_of}`.

## Geode Integration

`strata` powers the `strata.sprite`, `strata.atlas`, `strata.tileset`, and `strata.svg` built-in providers and `Strata::Godot::ImportAuditor` in [`geode`](https://github.com/spcbeck/geode).

See [ROADMAP.md](ROADMAP.md) for upcoming visual-quality milestones (paired `CanvasTexture` atlases, SDF/MSDF icons, `.cube` LUT color grading, and perceptual diffing).
