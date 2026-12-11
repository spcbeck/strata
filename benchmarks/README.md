# `strata` Cross-Ecosystem Comparison & Benchmarks

This directory contains a cross-ecosystem feature comparison and an apples-to-apples benchmark suite comparing **`strata` (Crystal)** against the most widely used 2D sprite/texture-atlas tools from **C++**, **Rust**, **JavaScript/TypeScript**, **Python**, **Java**, and **Zig**.

---

## 1. Cross-Ecosystem Feature Comparison

Most ecosystems treat texture packing as a single-purpose step (pack PNGs -> emit coordinates) and rely on external tools (Aseprite CLI, ImageMagick/Pillow, custom engine importers, and ad-hoc CI scripts) for the rest of the 2D asset pipeline. `strata` combines **packing**, **native `.aseprite` parsing**, **2D/UI look-dev cooking**, **extruded tileset generation**, **direct Godot 4 `.tres`/`.tscn` emission**, and **budget/`.import` CI linting** into one library and CLI binary.

### Legend
* **Yes** — built-in first-class feature
* **Partial** — limited support, requires plugin/template, or subset of capabilities
* **No** — not supported natively

### 1.1 Core Packing & Geometry

| Feature | `strata` (Crystal v0.6.2) | `TexturePacker` (C++ Commercial) | `spright` (C++ v4.0.0) | `crunch` (C++ MIT) | `FastPack` (Rust v0.29.8) | `free-tex-packer` (JS v0.5.0) | `assetpack` (TS v1.7.0) | `PyTexturePacker` (Python v1.2.1) | `libGDX TexturePacker` (Java) | `Packrat` (Zig) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Bin-packing algorithms** | MaxRects (`bssf`/`blsf`/`baf`/`cp` + `best` multi-sort) | MaxRects, Polygon, Grid, Basic | Binpack, Convex Compact, Grid | MaxRects, Guillotine | MaxRects (5 heuristics), Grid, Basic | MaxRects, OptimalPacker | MaxRects (via plugin) | MaxRects, Guillotine | MaxRects, Grid | Binpack |
| **90° sprite rotation** | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes |
| **Transparent border trimming** | Yes | Yes (incl. polygon) | Yes (rect + convex) | Yes | Yes (incl. polygon) | Yes | Yes | Yes | Yes | Yes |
| **Duplicate sprite aliasing / dedup** | Yes | Yes | Yes (`share` / `drop`) | Yes (`-u`) | Yes (alias detection) | Yes (`detectIdentical`) | No | No | Yes | Yes |
| **Edge extrusion** | Yes | Yes | Yes (`clamp`/`mirror`/`repeat`) | No | Yes | Yes | Yes | Yes | Yes | Yes |
| **Alpha-edge RGB bleed** | Yes (distance/alpha-weighted linear dilation) | Yes | Yes (`alpha bleed`) | No | Yes (`--alpha-bleed`) | No | No | Yes | Yes | No |
| **POT & compact auto-sizing** | Both | Both | Both | POT only | Both | Both | Both | POT only | Both | Both |
| **Multipack (multi-page overflow)** | Yes | Yes | Yes | Yes | Yes (`--multipack`) | Yes | Yes | Yes | Yes | Yes |
| **Convex polygon overdraw hulls** | Yes (`Polygon2D` `.tscn`) | Yes | Yes (`trim convex`) | No | Yes (`trim-mode polygon`) | No | No | No | No | No |

### 1.2 Inputs, Formats & Multi-Channel Support

| Feature | `strata` (Crystal) | `TexturePacker` (C++) | `spright` (C++) | `crunch` (C++) | `FastPack` (Rust) | `free-tex-packer` (JS) | `assetpack` (TS) | `PyTexturePacker` (Python) | `libGDX` (Java) | `Packrat` (Zig) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Native `.ase` / `.aseprite` parser** *(no Aseprite binary)* | Yes (RGBA/Indexed/Gray, layers, tags, slices, tilesets, user data) | No (needs export) | No | No | No | No | No | No | No | Yes (frames & tags) |
| **Spritesheet grid/strip slicing** | Yes (`slice` & `pack`) | No | Yes (grid & auto-atlas) | No | Yes (`split` un-packs) | No | No | No | No | No |
| **Companion map co-packing** (`_n`, `_s`, normal rotation) | Yes (lock-step + normal `(nx, ny)` rotation) | Yes (normal maps) | Yes (`maps` suffix) | No | No | No | No | No | No | Partial (glow/normal out) |
| **Lossless WebP output** | Yes | Yes | No (PNG/GIF/TGA/BMP) | No (PNG only) | Yes | No (PNG/JPG) | Yes (WebP/AVIF) | No (PNG/JPG/BMP) | No (PNG/JPG) | No (PNG) |
| **8-bit indexed PNG quantization** | Yes (`<=256` Oklab K-means + serpentine dithering + lossless `--png-auto-palette`) | Yes (PngQuant) | No | No | Partial (RGB565/4444/5551/A8) | No | Partial (imagemin) | No | No | No |
| **GPU container output (KTX2 / DDS)** | Yes (KTX2 Zlib/BasisU UASTC/ETC1S, DDS, mipmaps) | Yes (PVR/ETC2/ASTC/DXT) | No | No | Yes (DXT1/DXT5) | No | No | No | No | No |

### 1.3 Batch 2D/UI Cooking, Tilesets, Engine Export & CI Pipeline

| Feature | `strata` (Crystal) | `TexturePacker` (C++) | `spright` (C++) | `crunch` (C++) | `FastPack` (Rust) | `free-tex-packer` (JS) | `assetpack` (TS) | `PyTexturePacker` (Python) | `libGDX` (Java) | `Packrat` (Zig) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **2D/UI look-dev cooking** *(sharpen, vignette, rounded corners, outline, drop shadow, overlay compositing)* | Yes (`strata cook`, linear-light) | No | Basic (scale/rotate/colorkey) | No | Scale variants only | No | Multi-res resize & mipmaps | No | Resize/scale filters | No |
| **Opaque-alpha stripping** (24-bit RGB auto-detect) | Yes (`--strip-opaque-alpha`) | Partial (RGB888 manual) | No | Auto in `lodepng` | Manual (`rgb888`) | No | No | No | No | No |
| **Extruded Tilesets + non-destructive engine merge** | Yes (`strata tileset` + Godot `TileSet` `.tres`) | No | Partial (via grid + templates) | No | No | Partial (`GodotTileset.mst`) | No | No | No | No |
| **Godot 4 native resources** (`AtlasTexture`, `SpriteFrames`, `StyleBoxTexture`, `CanvasTexture`, `TileSet`) | Yes (direct `.tres`/`.tscn`) | Partial (`.tpsheet` + editor plugin) | Partial (via custom Inja template) | Community plugin | Partial (`.tpsheet` + plugin) | Partial (`GodotAtlas.mst`) | No | No | No | Yes |
| **9-slice metadata / `StyleBoxTexture`** | Yes | Yes | Partial (custom data) | No | Yes | No | No | No | Yes (`.9.png`) | No |
| **Multi-core parallel sprite prep** | Yes (`-Dexecution_context` pool) | Yes | Single-threaded | Single-threaded | Parallel (`oxipng` / prep) | Single-threaded (Node) | Async / worker pipes | Multi-atlas only | Single-threaded | Single-threaded |
| **Incremental build cache** | Yes (`--cache`, SHA-256) | Yes (SmartUpdate) | Yes (`update` mode) | Yes (`.hash`) | Watch mode (no cold CLI cache) | No | Yes (manifest cache) | No | No | Watch mode |
| **CI asset budget & `.import` sidecar linting** | Yes (`strata check`, YAML/JSON globs) | No | No | No | No | No | No | No | No | No |
| **Embeddable library + standalone CLI** | Both (Crystal) | CLI + GUI (proprietary) | CLI + VS Code ext | CLI only | Both (Rust crates + CLI + Tauri GUI) | Both (npm) | Both (npm) | Library only | Both (Java) | CLI + GUI |
| **License** | MIT | Commercial | GPL-3.0 | MIT | MIT / Apache-2.0 | MIT | MIT | MIT | Apache-2.0 | Source-available / Free |

---

## 2. Benchmark Environment & Methodology

### Hardware & Runtimes
* **Host:** Darwin 25.6.0 `arm64` — **Apple M5** (10 CPU cores)
* **Tools Benchmarked (installed via [`benchmarks/setup.sh`](./setup.sh)):**
  * **`strata` (Crystal `0.6.2`)** — built with `shards build --release -Dexecution_context` (Crystal `1.22.3`, LLVM `23.1.7`), tested both single-threaded (`--jobs 1`) and default multi-threaded (`10` workers)
  * **`spright` (C++ `4.0.0`)** — official `Darwin-arm64` release binary
  * **`crunch` (C++)** — `ChevyRay/crunch` compiled from source with `clang++ -O3 -std=c++17` (Apple clang `21.0.0`)
  * **`fastpack` (Rust `0.29.8`)** — built from crates.io via `cargo install --locked`
  * **`free-tex-packer-core` (JavaScript `0.5.0`)** — Node.js `v26.8.1` via [`benchmarks/adapters/free_tex_packer.mjs`](./adapters/free_tex_packer.mjs)
  * **`PyTexturePacker` (Python `1.2.1` + Pillow `13.0.0`)** — Python `3.13.18` via [`benchmarks/adapters/py_texture_packer.py`](./adapters/py_texture_packer.py)

### Deterministic Test Corpora (`Random.new` seeded)
Generated by [`benchmarks/run.cr`](./run.cr) with varied rectangular dimensions, ~20–30% transparent borders, anti-aliased alpha edges, multi-color gradients, and exact pixel-identical duplicates:

| Corpus | Total Sprites | Unique Sprites | Raw Pixels | Trimmed Unique Pixels | Total Input PNG Size |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `small_ui` | 64 | 58 | 0.45 MP | 0.22 MP | 213.8 KB |
| `medium_sprites` | 256 | 218 | 5.14 MP | 2.34 MP | 1,686.1 KB |
| `large_atlas` | 1,000 | 850 | 10.56 MP | 4.76 MP | 4,324.5 KB |

### Measurement Protocol
* **1 warmup run + 5 measured runs** per `(scenario, corpus, tool)` cell.
* Output directory wiped before every iteration in Scenarios A & B so no incremental cache or stale file interferes.
* Wall-clock latency measured via `Time.instant`; peak resident set size (**Peak RSS**) measured via `/usr/bin/time -l` (`maximum resident set size`).
* **Fairness disclosures:**
  * `crunch` and `PyTexturePacker` always grow atlas dimensions in **Power-of-Two (POT)** steps and do not support compact arbitrary sizing in Scenario A.
  * `PyTexturePacker` has **no duplicate sprite deduplication**, so it packs all 64 / 256 / 1,000 sprites rather than 58 / 218 / 850 unique sprites.
  * `free-tex-packer-core` has **no alpha-bleed dilation**, so in Scenario B it runs `POT + extrude 1` without alpha-bleed.
  * `fastpack` runs `oxipng` lossless PNG re-optimization by default on every output page, trading extra CPU time for ~15–20% smaller PNG files. Also note that on multi-page `large_atlas`, `fastpack --data-format json-hash` emitted 952 / 943 entries across `atlas.json` + `atlas1.json` (omitting some cross-page alias references from JSON) while packing all 1,000 sprites (`150 aliases`) per its stdout summary.

---

## 3. Measured Benchmark Results

### Scenario A: Common Baseline (Max `2048x2048`, Padding `2`, Trim On, Extrude `0`, Bleed Off, Rotation Off)

#### `small_ui` (64 sprites / 58 unique)

| Tool | Language | Median Time | vs `strata (par)` | Peak RSS | Pages | Atlas Area (Fill %) | Output PNG |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **`strata (parallel)`** | Crystal | **86.0 ms** | **1.00x** | 12.2 MB | 1 | 252,840 px (88.2%) | 200.6 KB |
| **`strata (1 thread)`** | Crystal | **92.0 ms** | 1.07x | 10.7 MB | 1 | 252,840 px (88.2%) | 200.6 KB |
| `crunch` | C++ | 118.2 ms | 1.37x | 9.4 MB | 1 | 524,288 px (42.5% POT) | 219.4 KB |
| `PyTexturePacker` | Python | 131.2 ms | 1.53x | 29.5 MB | 1 | 524,288 px (45.6% POT, no dedup) | 223.1 KB |
| `spright` | C++ | 227.2 ms | 2.64x | **9.2 MB** | 1 | 257,922 px (86.5%) | 190.8 KB |
| `free-tex-packer` | JavaScript | 286.9 ms | 3.34x | 129.1 MB | 1 | 454,113 px (49.1%) | 245.0 KB |
| `fastpack` | Rust | 577.3 ms | 6.71x | 48.0 MB | 1 | **252,217 px (88.4%)** | **161.5 KB** |

#### `medium_sprites` (256 sprites / 218 unique)

| Tool | Language | Median Time | vs `strata (par)` | Peak RSS | Pages | Atlas Area (Fill %) | Output PNG |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| `free-tex-packer` | JavaScript | **582.8 ms** | 0.89x | 248.1 MB | 1 | 4,190,208 px (56.0%) | 1,959.9 KB |
| `PyTexturePacker` | Python | 597.2 ms | 0.92x | 66.4 MB | 1 | 4,194,304 px (64.9% POT, no dedup) | 1,935.1 KB |
| `crunch` | C++ | 638.1 ms | 0.98x | 53.6 MB | 1 | 4,194,304 px (55.9% POT) | 1,743.7 KB |
| **`strata (parallel)`** | Crystal | **652.1 ms** | **1.00x** | 36.4 MB | 1 | 2,548,965 px (92.0%) | 1,577.9 KB |
| **`strata (1 thread)`** | Crystal | **673.0 ms** | 1.03x | **32.7 MB** | 1 | 2,548,965 px (92.0%) | 1,577.9 KB |
| `spright` | C++ | 1,962.8 ms | 3.01x | 47.1 MB | 1 | **2,503,886 px (93.6%)** | 1,516.8 KB |
| `fastpack` | Rust | 3,914.8 ms | 6.00x | 295.4 MB | 1 | 2,589,748 px (90.5%) | **1,315.2 KB** |

#### `large_atlas` (1,000 sprites / 850 unique)

| Tool | Language | Median Time | vs `strata (par)` | Peak RSS | Pages | Atlas Area (Fill %) | Output PNG |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| `free-tex-packer` | JavaScript | **888.5 ms** | 0.96x | 350.7 MB | 2 | 6,131,712 px (77.6%) | 4,500.6 KB |
| **`strata (parallel)`** | Crystal | **925.8 ms** | **1.00x** | 71.3 MB | 2 | **5,173,836 px (91.9%)** | 4,041.1 KB |
| `PyTexturePacker` | Python | 1,169.3 ms | 1.26x | 103.5 MB | 2 | 6,291,456 px (89.4% POT, no dedup) | 4,713.0 KB |
| **`strata (1 thread)`** | Crystal | **1,242.3 ms** | 1.34x | **65.9 MB** | 2 | **5,173,836 px (91.9%)** | 4,041.1 KB |
| `crunch` | C++ | 1,840.2 ms | 1.99x | 69.5 MB | 2 | 8,388,608 px (56.7% POT) | 4,167.3 KB |
| `spright` | C++ | 3,047.9 ms | 3.29x | 94.9 MB | 2 | 5,242,880 px (90.7%) | 3,838.2 KB |
| `fastpack` | Rust | 12,731.6 ms | 13.75x | 227.1 MB | 2 | 5,211,162 px (91.3%) | **3,288.5 KB** |

---

### Scenario B: Game-Ready Production Pack (POT, Padding `2`, Trim On, Extrude `1`, Alpha-Bleed On*)

#### `medium_sprites` (256 sprites / 218 unique)

| Tool | Language | Alpha Bleed | Median Time | vs `strata (par)` | Peak RSS | Pages | Atlas Area (Fill %) | Output PNG |
| :--- | :--- | :---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **`strata (parallel)`** | Crystal | Yes | **416.9 ms** | **1.00x** | 43.0 MB | 1 | 4,194,304 px (55.9%) | 2,103.0 KB |
| **`strata (1 thread)`** | Crystal | Yes | **504.8 ms** | 1.21x | **39.4 MB** | 1 | 4,194,304 px (55.9%) | 2,103.0 KB |
| `free-tex-packer` | JavaScript | **No** | 517.0 ms | 1.24x | 263.2 MB | 1 | 4,194,304 px (55.9%) | 1,970.2 KB |
| `spright` | C++ | Yes | 1,271.9 ms | 3.05x | 74.5 MB | 1 | 4,194,304 px (55.9%) | 1,852.4 KB |
| `fastpack` | Rust | Yes | 3,655.4 ms | 8.77x | 350.0 MB | 1 | 4,194,304 px (55.9%) | **1,717.5 KB** |

#### `large_atlas` (1,000 sprites / 850 unique)

| Tool | Language | Alpha Bleed | Median Time | vs `strata (par)` | Peak RSS | Pages | Atlas Area (Fill %) | Output PNG |
| :--- | :--- | :---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **`strata (parallel)`** | Crystal | Yes | **807.5 ms** | **1.00x** | 73.6 MB | 2 | **6,291,456 px (75.6%)** | 4,964.2 KB |
| `free-tex-packer` | JavaScript | **No** | 1,058.9 ms | 1.31x | 390.5 MB | 2 | 8,388,608 px (56.7%) | 4,592.9 KB |
| **`strata (1 thread)`** | Crystal | Yes | **1,175.8 ms** | 1.46x | **71.3 MB** | 2 | **6,291,456 px (75.6%)** | 4,964.2 KB |
| `spright` | C++ | Yes | 2,860.7 ms | 3.54x | 124.8 MB | 2 | **6,291,456 px (75.6%)** | 4,399.1 KB |
| `fastpack` | Rust | Yes | 8,530.1 ms | 10.56x | 244.2 MB | 2 | **6,291,456 px (75.6%)** | **4,202.3 KB** |

---

### Scenario C: Incremental Warm-Cache No-Op Rebuild (`large_atlas`, 1,000 sprites)

Measures how quickly a CI job or dev build script exits when none of the 1,000 source PNGs have changed:

| Tool | Mechanism | Median Time | Min–Max | Peak RSS | Notes |
| :--- | :--- | ---: | ---: | ---: | :--- |
| `crunch (.hash)` | Mtime/size + CLI hash | **18.9 ms** | 18.7–20.1 ms | **2.0 MB** | Fastest no-op check via metadata hash |
| **`strata (--cache)`** | SHA-256 content cache | **34.6 ms** | 34.3–34.8 ms | **8.0 MB** | 27x faster than cold build (`925.8 ms -> 34.6 ms`) |
| `spright (update)` | Incremental rebuild check | 445.0 ms | 420.2–465.1 ms | 72.8 MB | Re-parses inputs before skipping PNG encode |

---

### Scenario D: Compression & GPU Format Comparison (`large_atlas`, 1,000 sprites / 850 unique, 2 pages / `5,173,836 px`)

Compares `strata`'s PNG presets (pure-Crystal zlib vs. optional `-Dlibdeflate` backend, with 5-filter PNG strategy search on `--png-level best`), lossless WebP, and GPU texture containers on `large_atlas` (median of 5 runs after 1 warmup; 3 measured runs for `basisu` UASTC):

| Mode / Flags | Build | Median Time | Peak RSS | Disk Size | Estimated VRAM |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `--format dds` *(uncompressed RGBA8)* | Pure Crystal | **225.3 ms** | 167.0 MB | 20,210.6 KB | 19.74 MB |
| `--png-level fast` | `-Dlibdeflate` | **229.1 ms** | 108.4 MB | 5,389.9 KB | 19.74 MB |
| `--format ktx2` *(Zlib supercompression)* | Pure Crystal | 425.7 ms | 190.3 MB | 5,540.0 KB | 19.74 MB |
| `--png-level default` | `-Dlibdeflate` | **437.7 ms** | 109.0 MB | 3,891.0 KB | 19.74 MB |
| `--png-level fast` | Pure Crystal | **455.2 ms** | 71.1 MB | 4,974.2 KB | 19.74 MB |
| `--png-level default` *(baseline)* | Pure Crystal | 1,032.9 ms | **67.8 MB** | 4,041.1 KB | 19.74 MB |
| `--format webp --lossless` | Pure Crystal | 1,282.1 ms | 261.6 MB | 3,555.9 KB | 19.74 MB |
| `--png-level best` *(level 12 + 5-filter search)* | `-Dlibdeflate` | 3,928.6 ms | 153.0 MB | **3,334.0 KB** | 19.74 MB |
| `--png-level best` *(zlib level 9 + 5-filter search)* | Pure Crystal | 7,961.3 ms | 136.4 MB | 3,824.7 KB | 19.74 MB |
| `--format ktx2 --ktx2-mode uastc` *(BasisU)* | `basisu` on `PATH` | 8,973.6 ms | 168.3 MB | **2,237.5 KB** | **4.94 MB** |

---

## 4. Analysis & Tradeoffs

1. **Packing Density + Quality Upgrades:** `strata`'s default `--heuristic best` combines ContactPoint (`CP` on pages `<= 350` sprites) + `BSSF`/`BLSF`/`BAF` across 3 sort orders with two-phase 2D binary-search compaction (skipping wasted repacks on full overflow pages), reaching **88.2%** (`small_ui`), **92.0%** (`medium_sprites`), and **91.9%** (`large_atlas`, **#1 highest fill ratio across all 6 tools**, beating `fastpack` `91.3%` and `spright` `90.7%`). Alpha bleeding uses distance- and alpha-weighted linear-light dilation, and `--quantize` refines Median-Cut palettes with perceptual Oklab K-means + serpentine Floyd-Steinberg dithering.
2. **Throughput & Multi-Core Scaling:** `strata` stays sub-second across every default scenario (**86.0 ms** `small_ui`, **652.1 ms** `medium_sprites`, **925.8 ms** `large_atlas` baseline, **416.9 ms** / **807.5 ms** game-ready POT + bleed). In game-ready Scenario B, `strata` is **1.2x–1.3x faster than `free-tex-packer`** (which lacks alpha bleed and spills `large_atlas` to `56.7%` fill vs `75.6%`), **3.0x–3.5x faster than `spright`**, and **8.8x–10.6x faster than `fastpack`**. Switching `--png-level` to `fast` (or building with `-Dlibdeflate`) cuts `large_atlas` cold latency down to **455.2 ms** (`229.1 ms` fast / `437.7 ms` default with `-Dlibdeflate`).
3. **Memory Footprint (RSS):** By decoding/trimming/bleeding in a fused per-file pipeline using compact 8-bit sRGB `Rgba8Image` buffers (`4 B/px`) and metadata-only duplicate aliases, `strata` uses **the lowest peak RSS on `medium_sprites` (32.7–43.0 MB)** and matches/beats C++ tools on `large_atlas` (**65.9–73.6 MB**), using **~4.9x–5.3x less RAM** than Node.js `free-tex-packer` (`350.7–390.5 MB`) and **~3.2x–3.4x less RAM** than Rust `fastpack` (`227.1–244.2 MB`).
4. **PNG Size vs. Encoding Speed:** `--png-level best` probes all 5 PNG filter strategies (`Adaptive`, `Paeth`, `Sub`, `Up`, `None`) before max compression: pure Crystal drops `large_atlas` to `3,824.7 KB` (`7,961.3 ms`), while `-Dlibdeflate` hits **`3,334.0 KB`** in `3,928.6 ms` (~`3.2x` faster than `fastpack` at nearly identical file size while emitting all `1,000` manifest entries cleanly). For pixel art with `<= 256` colors, `--png-auto-palette` writes lossless indexed PNGs, and `--format ktx2 --ktx2-mode uastc` shrinks both disk (`2,237.5 KB`) and runtime VRAM (**`4.94 MB`**, ~4x lower than RGBA8).
5. **Warm-Cache CI Latency:** `strata --cache` cuts a 1,000-sprite rebuild from `925.8 ms` down to **`34.6 ms`** (`8.0 MB` RSS, `27x` faster), nearly matching C++ `crunch`'s `18.9 ms` while validating full SHA-256 content hashes rather than timestamps alone.

---

## 5. Reproducing the Benchmarks

```sh
# 1. Build strata release binary with parallel ExecutionContext support
shards build --release -Dexecution_context

# 2. Install/build all competitor tools into /tmp/strata-bench/tools
./benchmarks/setup.sh

# 3. Compile and run the benchmark harness (generates fixtures in /tmp/strata-bench/fixtures)
crystal build --release benchmarks/run.cr -o /tmp/strata-bench/bench_runner
/tmp/strata-bench/bench_runner --runs 5
```

Override the scratch directory via `STRATA_BENCH_DIR=/custom/path`. Full raw timing, RSS, and geometry telemetry is written to `$STRATA_BENCH_DIR/results.json`.
