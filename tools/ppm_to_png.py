#!/usr/bin/env python3
"""Convert a P3 ASCII PPM frame captured from simulation to PNG and print stats."""
import sys
from collections import Counter
from pathlib import Path


def parse_ppm(path: Path):
    tokens = path.read_text().split()
    if not tokens or tokens[0] != "P3":
        raise ValueError(f"Unsupported PPM format in {path}")
    width, height, maxval = int(tokens[1]), int(tokens[2]), int(tokens[3])
    vals = [int(v) for v in tokens[4:]]
    expected = width * height * 3
    if len(vals) != expected:
        raise ValueError(f"Expected {expected} channel values, got {len(vals)}")
    pixels = [(vals[i], vals[i + 1], vals[i + 2]) for i in range(0, expected, 3)]
    return width, height, pixels


def main():
    if len(sys.argv) < 2:
        print("Usage: python ppm_to_png.py <input.ppm> [output.png]")
        sys.exit(1)

    in_path = Path(sys.argv[1])
    out_path = Path(sys.argv[2]) if len(sys.argv) >= 3 else in_path.with_suffix(".png")
    width, height, pixels = parse_ppm(in_path)
    counts = Counter(pixels)
    print(f"Frame {in_path.name}: {width}x{height}, {len(counts)} unique RGB colors")
    for color, cnt in counts.most_common(8):
        print(f"  RGB{color}: {cnt} px ({100.0 * cnt / len(pixels):.2f}%)")

    try:
        from PIL import Image
        img = Image.new("RGB", (width, height))
        img.putdata(pixels)
        img.save(out_path)
        print(f"Saved PNG: {out_path}")
    except ImportError:
        print("Pillow not installed; skipped PNG export (PPM stats printed above).")


if __name__ == "__main__":
    main()
