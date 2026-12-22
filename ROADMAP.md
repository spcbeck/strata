# Strata Roadmap

Upcoming visual-quality and engine-integration milestones for `strata`.

## 1. Post-Downscale Crispness & UI Look-Dev *(Implemented)*
- Aspect-preserving framing (`fit_mode`: `stretch`, `cover`, `contain`)
- Linear-light unsharp mask (`sharpen_amount`, `sharpen_radius`, `sharpen_threshold`)
- Smooth radial edge vignette (`vignette`, `vignette_softness`)
- Anti-aliased SDF rounded corners (`corner_radius`)
- Silhouette outlines (`outline_width`, `outline_color`, `outline_expand`) and Gaussian drop shadows (`shadow_offset_x`, `shadow_offset_y`, `shadow_blur`, `shadow_color`, `shadow_expand`)

## 2. Paired Multi-Channel Atlases & Godot 4 `CanvasTexture` Emission *(Implemented)*
- [x] Discover and pack paired map layers (`--companion-suffix`, e.g. `_n`, `_s`) alongside base albedo sprites using identical MaxRects coordinates and crop bounds (with tangent-space normal vector rotation when rotated).
- [x] Emit Godot 4 `CanvasTexture` `.tres` resources (`--godot-canvas-texture`) pairing `diffuse_texture`, `normal_texture`, and `specular_texture` so 2D sprites receive dynamic 2D rim/directional lighting out of the box.
- [x] Optional 2D height-to-normal / Sobel bevel normal generation (`--emit-normal`, `--normal-only`, `--auto-normal`) for flat painted sprites and UI badges that lack hand-authored normal maps.

## 3. SDF / MSDF Icon Generation *(Planned — v0.9.0)*
- Single-channel Signed Distance Field (SDF) and Multi-Channel SDF (MSDF) baking for HUD emblems, reticles, faction crests, and crisp UI vector badges.
- Keeps icons razor-sharp across arbitrary HUD scales and DPI settings with trivial GPU shader outline/glow support.

## 4. Color Grading (`.cube` 3D LUTs) & Palette Enforcement *(Implemented)*
- Parse and apply `.cube` 3D LUTs (`--lut`, `--lut-strength`, `--lut-space srgb|linear`) to unify painted portraits, props, tiles, and UI cards around shared lighting/faction color keys.
- Fixed palette remapping with Floyd-Steinberg or Bayer ordered dithering (`--palette`, `--dither`, `--dither-strength`), plus `strata check --palette` and `--max-colors` budget verification.

## 5. Perceptual Visual Regression Diffing *(Covered by `geode diff --visual`; standalone `strata diff` deferred)*
- `geode diff --visual` handles sprite-by-sprite atlas diffs, SSIM/FG-SSIM/PSNR/MAE thresholds, diff-heatmap PNGs, and triptych montages for CI gating.
- Standalone `strata diff` is deferred until needed outside `geode` (ideally by sharing core image-diff metrics through `luster`).
