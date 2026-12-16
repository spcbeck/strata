# strata

Crystal 2D sprite, UI art, spritesheet slicing, and MaxRects texture atlas pipeline library and CLI powered by [`luster`](https://github.com/spcbeck/luster), with first-class **Godot 4** and [`geode`](https://github.com/spcbeck/geode) support.

## Build & Test

```sh
shards install
shards build --release
# Optional: link libdeflate for 2.5-4x faster PNG compression (requires libdeflate)
shards build --release -Dlibdeflate
crystal spec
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
| `strata cook` | Process single sprites, `.aseprite` frames, or directory trees (trim, scale, resize, overlay compositing, opaque-alpha stripping, bleed, POT pad/stretch, margin, premultiply alpha, atomic `--in-place`, `--cache`) |
| `strata pack` | Pack sprites, sheets, or `.aseprite` animations/slices into MaxRects atlases (`bssf`/`blsf`/`baf`/`cp`, default `best` multi-sort + two-phase compaction) with deduplication, companion `_n`/`_s` maps, convex hulls, PNG level/auto-palette/Oklab quantization, WebP lossless, KTX2/DDS GPU containers, anchor metrics, caster masks, `--cache` incremental builds, VRAM/fill-ratio telemetry, JSON manifest, debug overlays, and Godot 4 `.tres`/`.tscn` |
| `strata slice` | Slice uniform grid/strip spritesheets or `.aseprite` animations into individual frame images |
| `strata tileset` | Cook extruded grid or `.aseprite` tilesets + non-destructive Godot 4 `TileSet` / `TileSetAtlasSource` `.tres` |
| `strata check` | Audit 2D sprite budgets, exact dimensions, aspect ratios, per-folder glob `--config` rules, atlas manifest integrity/fill ratios, and Godot 4 2D `.import` sidecars (`detect_3d/compress_to=0`, etc.) |

Exit codes: `0` on success, `1` on validation/argument/IO error, `2` on check failure.

```sh
# Inspect 2D sprite dimensions, transparency, and trim waste
strata inspect ui/portraits/captain.png --alpha-threshold 0.02 --json

# Cook single sprite or directory tree (aspect-preserving POT pad + margin + bleed)
strata cook raw/icon.png -o cooked/icon.png --scale 0.5 --pot --pot-mode pad --margin 2 --bleed --format png
strata cook raw/ui -o cooked/ui --trim --bleed --jobs 8

# Frame, sharpen, composite a card border overlay, strip opaque alpha, and polish in linear light
strata cook raw/portrait.png -o cooked/portrait_card.png \
  --width 256 --height 192 --fit-mode cover --sharpen 0.45 --vignette 0.25 --corner-radius 16 \
  --overlay assets/card_frame.png --overlay-fit stretch --strip-opaque-alpha --cache .strata-cache
strata cook raw/badge.png -o cooked/badge.png \
  --outline-width 2 --outline-color "#ffffff" --shadow-offset 0,4 --shadow-blur 4 --shadow-color "#00000080"

# Atomic in-place UI directory optimization pass with incremental content-hash caching
strata cook assets/ui/cards --in-place --strip-opaque-alpha --cache .strata-cache --jobs 8

# Slice a grid spritesheet into frames (skipping empty cells)
strata slice raw/hero_sheet.png -o raw/hero --tile-width 64 --tile-height 64 --margin 1 --spacing 2

# Cook an extruded uniform-grid tileset and non-destructively update Godot 4 TileSet .tres
strata tileset raw/terrain_sheet.png -o cooked/tilesets --tile-width 16 --tile-height 16 \
  --extrude 2 --res-root ./game --godot-tileset --godot-atlas-source

# Pack sprites into compact MaxRects atlas + Godot 4 AtlasTexture / SpriteFrames / StyleBoxTexture .tres
strata pack raw/sprites -o cooked/ui_atlas --res-root ./game \
  --format webp --lossless --trim --bleed --extrude 2 --pot --clean-stale --cache .strata-cache \
  --godot-atlas --godot-frames --godot-filter-clip --anim-config anims.json --nine-slice-config panels.json

# Co-pack companion normal/specular maps with CanvasTexture, Polygon2D hulls, anchor metrics, caster masks, or PNG/GPU compression
strata pack raw/chars -o cooked/chars_atlas --res-root ./game \
  --companion-suffix _n --companion-suffix _s --godot-canvas-texture --godot-atlas \
  --godot-polygon-mesh --emit-anchor-metrics --emit-caster-mask
strata pack raw/pixel_ui -o cooked/pixel_ui --png-auto-palette --png-level best --trim --bleed --pot
strata pack raw/pixel_ui -o cooked/pixel_ui_q64 --quantize 64 --trim --bleed --pot
strata pack raw/painted_ui -o cooked/painted_ktx2 --format ktx2 --ktx2-mode uastc --mipmaps --pot

# Pack each top-level subfolder into its own atlas, slice & pack a spritesheet, or pack an .aseprite file directly
strata pack raw/art_packs -o cooked/atlases --group-by-dir --pot
strata pack raw/hero_sheet.png -o cooked/hero --columns 4 --rows 1 --res-root ./game --godot-frames
strata pack raw/hero.aseprite -o cooked/hero --res-root ./game --godot-frames --extrude 1
strata pack raw/ui_panels.aseprite -o cooked/ui --extract-slices --res-root ./game --godot-atlas

# Audit 2D sprite budgets, exact sizes, aspect ratios, per-folder glob rules, and Godot 4 .import sidecars
strata check assets/textures/cards --exact-size 256x192 --aspect-ratio 4:3 --aspect-tol 0.01 --target godot4
strata check assets/textures/ui --config ui_rules.yml --target godot4 --strict
strata check cooked/ui_atlas/atlas.json --max-pages 2 --min-fill-ratio 0.5 --target godot4
```

### Glob-Rule Config Manifest (`--config PATH`)

`strata check --config ui_rules.json` (or `.yml`/`.yaml`) supports `defaults` plus ordered `rules[]` with POSIX globs (`*`, `**`, `?`, `[...]`, `{a,b}`):

```yaml
defaults:
  target: godot4
  require_lossless: true
rules:
  - glob: "cards/**"
    exact_size: "256x192"
    aspect_ratio: "4:3"
  - glob: "portraits/**"
    aspect_ratio: "1:1"
    aspect_tol: 0.01
  - glob: "factions/*.png"
    exact_size: "64x64"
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
- `vram_bytes`: Aggregate estimated uncompressed RGBA8 VRAM bytes across all pages.
- `file_size`: Aggregate encoded disk size in bytes across all pages.
- `files`: Sorted relative paths of all artifacts emitted for this atlas (pages, `.tres`, debug overlays, manifest).
- `pages[]`: `{index, path, width, height, sprite_count, used_pixels, fill_ratio, vram_bytes, file_size, companions, mask_image}`.
- `sprites[]`: `{name, page, region: {x, y, w, h}, orig_w, orig_h, margin_left, margin_top, margin_w, margin_h, trimmed, rotated, alias_of, pivot_x, pivot_y, user_data, polygon, opaque_bounds, foot_y, foot_frac}` (optional fields are omitted unless emitted).

## Benchmarks & Ecosystem Comparison

Measured on macOS (`Darwin 25.6.0 arm64`, Apple M5 10 cores, median of 5 timed runs after 1 warmup) against `free-tex-packer` v0.5.0 (JS/Node), `PyTexturePacker` v1.2.1 (Python), `crunch` (C++), `spright` v4.0.0 (C++), and `fastpack` v0.29.8 (Rust):

| Workload | `strata` (10T) | Closest Competitor Baseline(s) | Result |
| :--- | ---: | :--- | :--- |
| **Small UI Baseline** (64 sprites / 58 unique, trim on) | **86.0 ms** (`12.2 MB` RSS, `88.2%` fill) | `crunch`: 118.2 ms (`42.5%` POT) · `PyTexturePacker`: 131.2 ms · `spright`: 227.2 ms · `free-tex-packer`: 286.9 ms · `fastpack`: 577.3 ms | Fastest overall; **1.37×** faster than `crunch`, **3.34×** faster than `free-tex-packer` |
| **Large Atlas Baseline** (1,000 sprites / 850 unique, 2 pages) | **925.8 ms** (`71.3 MB` RSS, **`91.9%` fill**) | `free-tex-packer`: 888.5 ms (`350.7 MB`, `77.6%`) · `PyTexturePacker`: 1,169.3 ms · `crunch`: 1,840.2 ms · `spright`: 3,047.9 ms · `fastpack`: 12,731.6 ms | **#1 packing density** (`91.9%`); **4.9× lower RSS** than JS; **3.3× faster** than `spright` |
| **Game-Ready Pack** (1,000 sprites, POT + extrude 1 + bleed) | **807.5 ms** (`73.6 MB` RSS, `75.6%` fill) | `free-tex-packer` *(no alpha-bleed)*: 1,058.9 ms (`390.5 MB`, `56.7%`) · `spright`: 2,860.7 ms · `fastpack`: 8,530.1 ms | **1.31× faster** than `free-tex-packer` while adding linear alpha-bleed; **3.54× faster** than `spright` |
| **Warm Cache No-Op** (1,000 sprites, `--cache`) | **34.6 ms** (`8.0 MB` RSS, SHA-256) | `crunch (.hash)`: 18.9 ms (mtime/size) · `spright (update)`: 445.0 ms (`72.8 MB`) | **27×** faster than cold build; **12.9× faster** than `spright` |
| **Fast PNG / GPU Container** (1,000 sprites, 2 pages) | **455.2 ms** (`--png-level fast`) · **229.1 ms** (`-Dlibdeflate`) | `--format ktx2 --ktx2-mode uastc`: `2,237.5 KB` disk / **`4.94 MB` VRAM** (vs `19.74 MB` RGBA8) | **4× VRAM reduction** via BasisU UASTC |

See [`benchmarks/README.md`](benchmarks/README.md) for the full 10-tool cross-ecosystem feature comparison (`TexturePacker`, `spright`, `crunch`, `FastPack`, `free-tex-packer`, `assetpack`, `PyTexturePacker`, `libGDX TexturePacker`, `Packrat`), Scenarios A–D, fairness disclosures, and reproducible benchmark harness.

## Geode Integration

`strata` powers the `strata.sprite`, `strata.atlas`, `strata.tileset`, and `strata.svg` built-in providers and `Strata::Godot::ImportAuditor` in [`geode`](https://github.com/spcbeck/geode).

See [ROADMAP.md](ROADMAP.md) for upcoming visual-quality milestones (height-to-normal bevels, SDF/MSDF icons, `.cube` LUT color grading, and perceptual diffing).
