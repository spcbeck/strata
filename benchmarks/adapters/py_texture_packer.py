import argparse
import os
from PyTexturePacker import Packer, Utils


def main():
    parser = argparse.ArgumentParser(description="PyTexturePacker benchmark adapter")
    parser.add_argument("--input", required=True, help="Input directory of PNG sprites")
    parser.add_argument("--output", required=True, help="Output directory")
    parser.add_argument("--max-size", type=int, default=2048, help="Max atlas width/height")
    parser.add_argument("--padding", type=int, default=2, help="Shape padding between sprites")
    parser.add_argument("--extrude", type=int, default=0, help="Edge extrusion in pixels")
    parser.add_argument("--bleed", action="store_true", help="Enable alpha bleeding")
    args = parser.parse_args()

    os.makedirs(args.output, exist_ok=True)
    packer = Packer.create(
        max_width=args.max_size,
        max_height=args.max_size,
        bg_color=0x00000000,
        enable_rotated=False,
        force_square=False,
        border_padding=0,
        shape_padding=args.padding,
        inner_padding=0,
        trim_mode=1,
        reduce_border_artifacts=args.bleed,
        extrude=args.extrude,
        atlas_format=Utils.ATLAS_FORMAT_JSON,
    )
    packer.pack(args.input, "atlas_%d", output_path=args.output, input_base_path=args.input)


if __name__ == "__main__":
    main()
