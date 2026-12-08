# strata

Crystal 2D sprite, UI art, and MaxRects texture atlas pipeline library and CLI powered by [`luster`](https://github.com/spcbeck/luster), with **Godot 4** `AtlasTexture`, `SpriteFrames`, and 2D `.import` auditing.

## Build & Test

```sh
shards install
shards build --release -Dexecution_context
crystal spec
```

## CLI Commands

```sh
# Inspect 2D sprite dimensions, transparency, and trim waste
strata inspect ui/portraits/captain.png --json

# Cook 2D sprite/UI texture (trim, resize, alpha-bleed, PNG/WebP)
strata cook raw/icon.png -o cooked/icon.png --max-size 512 --bleed --format png

# Pack sprite directory into MaxRects atlas + Godot 4 AtlasTexture / SpriteFrames .tres
strata pack raw/sprites -o cooked/ui_atlas --res-root ./game --trim --bleed --extrude 2 --godot-atlas --godot-frames

# Audit 2D sprite budgets & Godot 4 2D .import sidecars
strata check assets/textures/portraits --max-size 1024 --require-lossless --target godot4
```
