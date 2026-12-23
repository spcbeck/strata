# Changelog

All notable changes to `strata` are documented in this file.

## [Unreleased]

## [0.8.1] - 2026-12-23

### Changed
* Updated `luster` dependency constraint to `~> 0.15.0`.

## [0.8.0] - 2026-12-22

### Added
* **2D bevel & height-to-normal generation (`Strata::Transforms::BevelNormal`, `cook`, `pack`):** Added 2D normal-map generation with configurable bevel, height, luma weights, filter, and normal-only/auto-normal modes.
* **`.cube` 3D LUT color grading (`Strata::Codec::CubeLut`, `cook`, `pack`, `tileset`):** Added `.cube` LUT loading and trilinear color grading with configurable strength and color space.
* **Fixed palette remapping & Bayer dithering (`Strata::Codec::Palette`, `Transforms::Quantize`):** Added external palette loading, Oklab nearest-color remapping, and ordered Bayer dithering across `cook`, `pack`, and `tileset`.
* **Palette & max-colors auditing (`Strata::Checker`, `CLI`):** Added palette compliance and maximum unique color count budget checks.

### Changed
* **Dependencies:** Updated `luster` requirement to `~> 0.13.0`.

### Added
* **Packing Density, Bleed, Quantization & PNG Compression Quality Upgrades (`MaxRectsBin`, `Packer`, `Rgba8Image`, `Transforms::Quantize`, `Strata::Codec::FastPng`, `CLI`):**
  * Added `Heuristic::CP` (`--heuristic cp`, ContactPoint bin-packing heuristic) and upgraded `--heuristic best` (the default) to evaluate multi-sort candidate orders (`max-side`, `area`, `perimeter`) across `BSSF`/`BLSF`/`BAF` (plus `CP` on sets/pages `<= 350` sprites) with two-phase 2D binary-search page compaction (skipping full overflow pages), lifting benchmark fill ratios to **88.2%** (`small_ui`), **92.0%** (`medium_sprites`), and **91.9%** (`large_atlas`).
  * Upgraded `Rgba8Image#bleed` to distance-weighted (`1.0` cardinal, `0.7071` diagonal) and alpha-weighted linear-light dilation for smoother mipmap/bilinear edge gradients.
  * Upgraded `--quantize` (`Transforms::Quantize`) with perceptual **Oklab** K-means palette refinement (5 weighted iterations), Oklab nearest-color matching, and **serpentine** Floyd-Steinberg dithering to eliminate directional banding.
  * Upgraded `--png-level best` (`FastPng`) to probe all 5 PNG filter strategies (`Adaptive`, `Paeth`, `Sub`, `Up`, `None`) before final max-effort DEFLATE encoding in both pure-Crystal and `-Dlibdeflate` builds (achieving `3,334.0 KB` on `large_atlas` with `-Dlibdeflate`).
* **PNG Compression Presets, Auto-Palette, `-Dlibdeflate` Backend & GPU Containers (`Strata::PngCompressionLevel`, `Strata::Codec::FastPng`, `Transforms::Quantize`, `Strata::Util`, `CLI`):**
  * Added `--png-level fast|default|best` (`PngCompressionLevel`) across `cook`, `pack`, and `tileset`.
  * Added `--png-auto-palette` to losslessly emit 8-bit indexed PNG (`PLTE`+`tRNS`) when an output page/sprite has `<= 256` unique colors (skipped automatically on companion normal maps).
  * Added optional `-Dlibdeflate` native DEFLATE PNG encoder backend (`Strata::Codec::FastPng`) supporting fast single-pass `Sub` filtering (`fast`), adaptive per-row filtering (`default`), and 5-filter search at level 12 (`best`), with zero C dependencies in default builds.
  * Unlocked `ktx2` and `dds` GPU container outputs (`--format ktx2`, `--format dds`, `--ktx2-mode auto|uastc|etc1s`, `--mipmaps`) powered by `luster`, emitting pure-Crystal Zlib KTX2/DDS or BasisU UASTC/ETC1S KTX2 with compressed VRAM telemetry.
* **Cross-Ecosystem Feature Comparison & Benchmark Suite (`benchmarks/`):** Added [benchmarks/README.md](benchmarks/README.md), [benchmarks/setup.sh](benchmarks/setup.sh), [benchmarks/run.cr](benchmarks/run.cr), and JS/Python adapters comparing `strata` across 10 ecosystem tools and benchmarking 6 tools (`strata`, `spright`, `crunch`, `fastpack`, `free-tex-packer-core`, `PyTexturePacker`).

### Performance
* **Low-Memory Fused `Rgba8Image` Atlas Pipeline (`Strata::Atlas::Rgba8Image`, `Strata::Atlas::Packer`, `Transforms::Blit`, `Transforms::Polygon`, `Transforms::Quantize`, `Strata::Util`):** Replaced `Float32` `Luster::Image` buffers (`16 B/px`) inside the atlas packing pipeline with compact 8-bit sRGB `Rgba8Image` (`4 B/px`), decoded PNG inputs directly via `CrImage::PNG`, fused per-file decode/trim/companion-crop/linear-light bleed/hashing inside worker tasks, dropped pixel retention on deduplicated `AliasSprite` entries, bounded concurrent page encoding, and blitted straight to `CrImage::NRGBA` canvases—reducing peak RSS on 1,000-sprite atlases by ~5.5x (from 353–403 MB to 65.9–73.6 MB) while keeping cold baseline pack latency sub-second (`925.8 ms` parallel).

## [0.6.2] - 2026-12-10

### Fixed
* **Godot import audit & quantization (`Strata::Godot::ImportAuditor`, `Strata::Transforms::Quantize`, `Strata::Util`):** Flagged `compress/mode=4` under strict lossless 2D checks, switched sRGB quantization encoding to `Luster::ColorSpace.linear_to_srgb_u8` LUT lookup, and cleaned utility helpers.
* **Dependencies:** Bumped `luster` requirement to `~> 0.8.0`.

## [0.6.1] - 2026-12-09

### Fixed
* **Parallel pooling & Bleed-preserving quantization (`Strata::Parallel`, `Strata::Transforms::Quantize`):** Reused a mutex-guarded `ExecutionContext::Parallel` pool, stopped zeroing transparent RGB channels so prior `--bleed` edge dilation is preserved, and rejected colliding canonical output paths before parallel directory cooking.
* **Normal-map atlas rotation & SpriteFrames completeness (`Strata::Transforms::Blit`, `Strata::Atlas::Packer`):** Transformed tangent-space `(nx, ny)` vectors on 90° CW rotated companion normal maps, disabled atlas rotation when emitting Godot `CanvasTexture`s, and retained single-frame tagless `.aseprite` sprites in `SpriteFrames`.
* **Aseprite & tileset hardening (`Strata::Codec::Aseprite`, `Strata::Atlas::TileSet`):** Added checked `UInt32 -> Int32` conversions, chunk byte bounds validation before preallocation, 6-bit old-palette validation, separated tileset ID vs array index lookup, and fixed `TileSet.pack_aseprite` filtered indexing.
* **Dependencies:** Bumped `luster` requirement to `~> 0.7.1`.

## [0.6.0] - 2026-12-09

### Added
* **Overlay Compositing, Opaque-Alpha Stripping & In-Place Cooking (`Cooker` / `LookDev`):**
  * Added `LookDev.overlay` (`OverlayFit::Stretch | Center | Cover`) and `--overlay PATH` / `--overlay-fit stretch|center|cover` in `strata cook` for single-pass frame, border, and badge compositing.
  * Added `--strip-opaque-alpha` (`CookOptions#strip_opaque_alpha`, `CookResult#alpha_stripped?`) to emit 24-bit RGB PNG/WebP without an alpha channel when every pixel has `alpha == 255`.
  * Added `--in-place` atomic directory/file cooking (`Cooker.cook_directory(..., in_place: true, preserve_format: ...)`).
* **Aspect Ratio, Exact Size, Godot `detect_3d` & Glob-Rule Manifests (`Checker` / `ImportAuditor`):**
  * Added `--aspect-ratio W:H`, `--aspect-tol F` (default `0.01`), and `--exact-size WxH` dimension checks (`strata.aspect_ratio`, `strata.exact_size`).
  * Updated `ImportAuditor` in `--target godot4` mode to flag both non-zero and missing `detect_3d/compress_to=0` on 2D texture `.import` sidecars.
  * Added `--config PATH` JSON/YAML glob-rule manifest support (`Checker::RuleManifest`) for per-folder UI rules.
* **Incremental Build Cache, Anchor Metrics, Caster Masks & Atlas Telemetry (`BuildCache` / `Packer`):**
  * Added content-hash incremental skipping (`--cache DIR`) to `strata cook` (`CookOptions#cache_dir`, `CookResult#cached?`) and `strata pack` (`PackOptions#cache_dir`, `PackResult#cached?`).
  * Added `emit_anchor_metrics` (`opaque_bounds`, `foot_y`, `foot_frac`) and `emit_caster_mask` (`*_mask.png` silhouette masks) in `Packer` / `Trim`.
  * Added per-page and aggregate `vram_bytes` and `file_size` metrics alongside `fill_ratio` in `PageInfo`, `PackManifest`, and `PackResult` `--json` output, plus lossless WebP (`--lossless`) across `Cooker`, `Packer`, and `TileSet`.

### Changed
* Bumped `luster` dependency constraint to `~> 0.7.0`.

## [0.5.1] - 2026-12-09

### Changed
* Bumped `luster` dependency constraint to `~> 0.6.0`.

## [0.5.0] - 2026-12-09

### Added
* **Indexed 8-bit PNG Quantization (`Transforms::Quantize`):**
  * Added exact palette preservation (`<= 256` colors), Median-Cut palette quantization, and Floyd-Steinberg dithering via `CrImage::Paletted` (`PLTE` + `tRNS`), wired into `Util.write_image_atomic`, `Cooker`, `Packer`, `TileSet`, and `--quantize` / `--no-dither` CLI flags.
* **Convex Polygon Overdraw Hulls & `Polygon2D` `.tscn` Emission (`Transforms::Polygon` & `Godot::AtlasEmitter`):**
  * Added Monotone Chain convex hull computation with enclosing minimum-area edge-extension simplification (`max_vertices`), persisted `SpriteEntry#polygon`, and added Godot 4 `Polygon2D` `.tscn` generation (`emit_godot_polygon_mesh`, `--godot-polygon-mesh`, `--polygon-max-vertices`).
* **Companion Atlases (`_n` / `_s`) & `CanvasTexture` `.tres`:**
  * Added companion map discovery and aligned crop/extrude co-packing in `Packer.pack_files` and `Packer.pack` (skipping PNG quantization on normal maps and including companion hashes in deduplication keys), plus `AtlasEmitter.emit_canvas_texture` (`emit_godot_canvas_texture`, `--companion-suffix`, `--godot-canvas-texture`).
* **Per-Sprite Pivots & Aseprite Upgrades (`Codec::Aseprite`):**
  * Added `0x2020` User Data parsing onto `Layer`, `Tag`, and `Slice`, persisted `pivot_x` / `pivot_y` / `user_data` in `SpriteEntry` / `PackManifest`, implemented non-separable HSL blend modes (`Hue`, `Saturation`, `Color`, `Luminosity`), added `0x2008` + `0x2023` external tileset resolution with cycle guards, and added multi-file `.aseprite` tag namespacing (`<stem>/<tag>`) in `Packer.pack_files` / `pack_directory`.

### Changed
* **Performance & Deduplication Audit:** Reduced unnecessary intermediate allocations, extracted `Strata::Util` shared atomic I/O helpers, and deduplicated `Packer.pack_files` / `Packer.pack_directory` workflows.

## [0.4.0] - 2026-12-08

### Added
* **Aspect-Preserving Framing (`Transforms::Resize::FitMode`):**
  * Added `stretch`, `cover` (centered crop-to-fill), and `contain` (centered letterbox-pad) fit modes when both `width` and `height` are specified (`--fit-mode` on `strata cook`).
* **Linear-Light Look-Dev Transforms (`Transforms::LookDev`):**
  * Added `Color.parse` (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA` sRGB-to-linear conversion).
  * Added alpha-weighted separable Gaussian `unsharp_mask` (`sharpen_amount`, `sharpen_radius`, `sharpen_threshold`).
  * Added radial `vignette` (`vignette`, `vignette_softness`), anti-aliased SDF `round_corners` (`corner_radius`), silhouette `outline` (`outline_width`, `outline_color`, `outline_expand`), and Gaussian `drop_shadow` (`shadow_offset_x`, `shadow_offset_y`, `shadow_blur`, `shadow_color`, `shadow_expand`).
  * Wired all look-dev options into `CookOptions`, `Cooker.cook_image`, and `strata cook` CLI flags (`--sharpen`, `--sharpen-radius`, `--sharpen-threshold`, `--vignette`, `--vignette-softness`, `--corner-radius`, `--outline-width`, `--outline-color`, `--no-outline-expand`, `--shadow-offset`, `--shadow-blur`, `--shadow-color`, `--no-shadow-expand`).
* **Roadmap:**
  * Added `ROADMAP.md` documenting upcoming paired `CanvasTexture` multi-channel atlases, SDF/MSDF icon generation, `.cube` 3D LUT / palette enforcement, and perceptual visual regression diffing.

## [0.3.0] - 2026-12-08

### Added
* **TileSets (`Atlas::TileSet` & `Godot::TileSetEmitter`):**
  * Extruded uniform-grid tileset cooker (`Atlas::TileSet`, `strata tileset`) with per-tile edge extrusion (`margins`/`separation` gutters) and non-destructive Godot 4 `TileSet` / `TileSetAtlasSource` `.tres` merging (`Godot::TileSetEmitter`).
* **Aseprite (`Codec::Aseprite`):**
  * Pure-Crystal `.ase` / `.aseprite` reader & compositor (`Strata::Codec::Aseprite`) supporting RGBA, 8-bit Indexed, 16-bit Grayscale, layer groups, blend modes, linked cels, animation tags (`SpriteFrames` loops & per-frame durations), 9-patch slice extraction (`StyleBoxTexture`), and embedded Aseprite tilesets/tilemaps across `inspect`, `cook`, `slice`, `pack`, and `tileset` (`Packer.pack_aseprite`, `TileSet.pack_aseprite`).

## [0.2.0] - 2026-12-08

### Breaking Changes
* Adopted typed `Strata::Severity` and `Strata::Target` aliases (`Luster::Severity` / `Luster::Target`), typed `Transforms::Resize::Filter`, and `Luster::Godot::ImportAuditor.parse` delegation.

### Added
* **Parallel Execution (`Strata::Parallel`):** Multi-core worker pool with `-Dexecution_context` support for `Packer.pack_directory`, `Packer.pack`, `Cooker.cook_directory`, and `Checker.run`.
* **Atlas Packing Upgrades:**
  * `MaxRectsBin` heuristics (`bssf`, `blsf`, `baf`, `best`), O(1) swap-remove free-rect pruning, and optional 90-degree rotation (`allow_rotation`).
  * Compact auto-sizing (`compact: true`) for POT and non-POT pages, duplicate sprite content deduplication (`deduplicate: true`, `SpriteEntry#alias_of`, `PackManifest#deduplicated_count`), and `PackOptions#clean_stale` with manifest `files` tracking.
  * Direct spritesheet-to-atlas packing (`Packer.pack_sheet`) and per-subfolder multi-atlas packing (`Packer.pack_grouped_directories`, `--group-by-dir`).
  * Per-page and aggregate atlas occupancy telemetry (`sprite_count`, `used_pixels`, `fill_ratio`) and `--debug-overlay` (`<name>_<page>_debug.png`).
* **2D Cooking & Spritesheet Workflows:**
  * `Transforms::Resize::Filter` and `PotMode` (`stretch`, `pad`, `pad_top_left`), `scale`, `margin`, `premultiply_alpha`, and batch `Cooker.cook_directory`.
  * Uniform grid/strip spritesheet slicing via `Transforms::Slice` and `strata slice`.
* **Godot 4 & Checking:**
  * `filter_clip`, `AtlasEmitter::AnimationConfig` (`fps`, `loop`, `frame_durations`), `NineSliceConfig` / `StyleBoxTexture` emission (`--nine-slice-config`), and `preserve_subdirs` `.tres` output.
  * Expanded `.import` rules (`godot4.2d_normal_map_enabled`, `godot4.2d_detect_3d_enabled`, `godot4.2d_size_limit_downscale`, `godot4.2d_premult_alpha_mismatch`) and extended sprite/manifest budgets (`min_width`, `min_height`, `require_even_dimensions`, `forbid_fully_transparent`, `forbid_semitransparent`, `max_pages`, `min_fill_ratio`).
  * `Strata.estimate_vram_bytes` supporting lossless RGBA8, BC7, ETC2, ASTC, and mipmaps.
* **CI & Docs:** GitHub Actions workflow (`.github/workflows/ci.yml`), `CHANGELOG.md`, and expanded `README.md`.

### Fixed
* Fixed POT + margin dimension ordering and post-pad bleed in `Cooker`/`Resize`, relative `PageInfo#path` emission and POT compaction guards in `Packer`, sibling `.import` sidecar cleanup, subdirectory animation namespacing in `AtlasEmitter.detect_animations`, empty animation and Godot string-escaping guards in `AtlasEmitter`, `alpha_threshold` forwarding, and `.tres` path collision detection.

## [0.1.0] - 2026-12-07

### Added
- Initial `strata` v0.1.0 release with `inspect`, `cook`, `pack`, `check`, MaxRects packing, and Godot 4 `AtlasTexture` / `SpriteFrames` / `.import` auditing.
