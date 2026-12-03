#!/usr/bin/env python3
"""Put two screenshots side by side in one picture, each scaled to the same height and labeled.

  beside.py LEFT.png RIGHT.png OUT.png [--labels "Mockup" "App"] [--height 900 | --scale N]

For comparing a design round's mockup with the real app on the same screen. Each picture keeps
its aspect ratio; a 40 px strip above each names it (black on white, 16 px). Exits 2 with a
sentence when an input cannot be read.

--scale N keeps the two pictures AT THE SAME SCALE instead: both are multiplied by N (1 leaves
them as captured), top-aligned, and the shorter is padded with white rather than stretched. Give
it when the two were captured at one scale (mockup-shot.js --scale beside a guest capture), so a
difference in height shows as one instead of being scaled away. Added with the round 124 build.
A column is never narrower than its label.
"""
import argparse
import sys

from PIL import Image, ImageDraw, ImageFont


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("left")
    parser.add_argument("right")
    parser.add_argument("out")
    parser.add_argument("--labels", nargs=2, default=["Mockup", "App"])
    parser.add_argument("--height", type=int, default=None)
    parser.add_argument("--scale", type=float, default=None)
    args = parser.parse_args()
    if args.height is not None and args.scale is not None:
        print("give --height or --scale, not both", file=sys.stderr)
        return 2
    if args.scale is not None and not args.scale > 0:
        print("--scale needs a number above 0", file=sys.stderr)
        return 2
    if args.height is None and args.scale is None:
        args.height = 900
    pictures = []
    for path in (args.left, args.right):
        try:
            image = Image.open(path).convert("RGB")
        except OSError as error:
            print(f"cannot read {path}: {error}", file=sys.stderr)
            return 2
        if args.scale is not None:
            size = (max(1, round(image.width * args.scale)), max(1, round(image.height * args.scale)))
        else:
            size = (round(image.width * args.height / image.height), args.height)
        pictures.append(image if size == image.size else image.resize(size, Image.LANCZOS))
    strip, gap = 40, 24
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 16)
    except OSError:
        font = ImageFont.load_default()
    measure = ImageDraw.Draw(Image.new("RGB", (1, 1)))
    columns = [max(p.width, round(measure.textlength(label, font=font)) + 16) for p, label in zip(pictures, args.labels)]
    height = max(p.height for p in pictures)
    canvas = Image.new("RGB", (sum(columns) + gap, height + strip), "white")
    draw = ImageDraw.Draw(canvas)
    x = 0
    for picture, label, column in zip(pictures, args.labels, columns):
        canvas.paste(picture, (x, strip))
        draw.text((x + 8, 11), label, fill="black", font=font)
        x += column + gap
    canvas.save(args.out, optimize=True)
    print(f"{args.out}: {canvas.width} x {canvas.height}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
