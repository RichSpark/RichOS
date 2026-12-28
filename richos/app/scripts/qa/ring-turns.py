#!/usr/bin/env python3
"""ring-turns.py — does a drawn ring keep turning in a film? One row a picture: where its arc is.

  ring-turns.py FILM.mov --ring X,Y,R [--from S] [--to S] [--fps 10] [--pictures DIR] [--json]

Written for the restart notice's ring (ui/updates.js `restartRing`), filmed in a guest by
`../testvm/nightly-update-walk.py --film`. X,Y is the ring's middle and R its radius, in the film's
own pixels (read them off one frame of the closing state: its shorter headline moves the ring down). For each picture, --fps a second, it finds the gold pixels in a
band around R and prints the time, the arc's direction in degrees (clockwise, 0 is up), the share of
the circle that is gold and whether anything is drawn in the middle (the countdown's number).

  closing   the middle is empty and the arc is the closing ring's (0.18 to 0.36 of the circle),
            three pictures in a row at least
  still     a closing picture whose arc is within --still degrees (default 3) of the one before it

It ends with the number of closing pictures, how many of them stood still and the longest stretch
without a turn. --pictures writes each picture's crop as a PNG (and one contact sheet, sheet.png).
A ring that turns exactly once between two pictures would read as still: the notice's turns once in
0.8 s, so 10 pictures a second see it move 45 degrees.

Exit 0 when the ring turned in every closing picture, 1 when it stood still or never closed (said in a
sentence), 2 for an unreadable film or a missing ffmpeg/Pillow.
"""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys


def refuse(message, code=2):
    print(f'ring-turns: {message}', file=sys.stderr)
    sys.exit(code)


def gold(r, g, b):
    """The dark theme's #c2a35c and the light theme's gold: red over green over blue, well apart."""
    return r > g > b and r - b > 55 and r > 110


def read(image, radius):
    """(direction in degrees or None, gold share of the circle, whether the middle is drawn on)."""
    side = image.size[0]
    middle = side / 2
    pixels = image.load()
    hit, x, y = 0, 0.0, 0.0
    for step in range(720):
        turn = math.radians(step / 2)
        for band in (-.03, 0, .03):
            px = int(middle + math.sin(turn) * radius * (1 + band))
            py = int(middle - math.cos(turn) * radius * (1 + band))
            if gold(*pixels[px, py]):
                hit += 1
                x += math.sin(turn)
                y += math.cos(turn)
                break
    share = hit / 720
    direction = None if not hit else round(math.degrees(math.atan2(x, y)) % 360, 1)
    half = int(radius * .45)
    levels = [sum(pixels[int(middle) + dx, int(middle) + dy]) for dx in range(-half, half, 2) for dy in range(-half, half, 2)]
    return direction, round(share, 3), max(levels) - min(levels) > 150


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('film', type=Path)
    p.add_argument('--ring', required=True, help='X,Y,R in the film\'s own pixels')
    p.add_argument('--from', dest='start', type=float, default=0)
    p.add_argument('--to', type=float)
    p.add_argument('--fps', type=float, default=10)
    p.add_argument('--still', type=float, default=3)
    p.add_argument('--pictures', type=Path)
    p.add_argument('--json', action='store_true')
    a = p.parse_args()
    try:
        from PIL import Image
    except ImportError:
        refuse('Pillow is not installed for this python3')
    cx, cy, radius = (float(v) for v in a.ring.split(','))
    side = int(radius * 2.6) // 2 * 2
    argv = ['ffmpeg', '-v', 'error', '-ss', str(a.start), *(['-to', str(a.to)] if a.to else []), '-i', str(a.film), '-an',
            '-vf', f'fps={a.fps},crop={side}:{side}:{int(cx - side / 2)}:{int(cy - side / 2)}',
            '-pix_fmt', 'rgb24', '-f', 'rawvideo', '-']
    try:
        raw = subprocess.run(argv, capture_output=True)
    except FileNotFoundError:
        refuse('ffmpeg is not installed')
    size = side * side * 3
    if raw.returncode or len(raw.stdout) < size:
        refuse(f'{a.film}: no picture read: {raw.stderr.decode()[-300:]}')
    rows, images, before = [], [], None
    for n in range(len(raw.stdout) // size):
        image = Image.frombytes('RGB', (side, side), raw.stdout[n * size:(n + 1) * size])
        direction, share, number = read(image, radius)
        closing = not number and .18 <= share <= .36
        moved = None
        if closing and before is not None:
            moved = round(abs((direction - before + 180) % 360 - 180), 1)
        before = direction if closing else None
        rows.append({'at': round(a.start + n / a.fps, 3), 'direction': direction, 'gold': share, 'number': number,
                     'closing': closing, 'moved': moved, 'still': moved is not None and moved <= a.still})
        images.append(image)
    # Closing pictures come in a row; one or two alone are the window going or another screen.
    n = 0
    while n < len(rows):
        end = n
        while end < len(rows) and rows[end]['closing']:
            end += 1
        if 0 < end - n < 3:
            for row in rows[n:end]:
                row.update(closing=False, still=False)
        n = max(end, n + 1)
    if a.pictures:
        a.pictures.mkdir(parents=True, exist_ok=True)
        for row, image in zip(rows, images):
            image.save(a.pictures / f"{row['at']:08.3f}.png")
        small, across = 120, 10
        sheet = Image.new('RGB', (small * across, small * math.ceil(len(images) / across)))
        for n, image in enumerate(images):
            sheet.paste(image.resize((small, small)), (n % across * small, n // across * small))
        sheet.save(a.pictures / 'sheet.png')
    longest = run = 0
    for row in rows:
        run = run + 1 if row['still'] else 0
        longest = max(longest, run)
    closing = sum(row['closing'] for row in rows)
    still = sum(row['still'] for row in rows)
    verdict = {'closing_pictures': closing, 'still': still, 'longest_still_s': round(longest / a.fps, 2)}
    if a.json:
        print(json.dumps({'rows': rows, **verdict}))
    else:
        for row in rows:
            print('%8.2f s  %6s deg  gold %.3f  %s' % (row['at'], row['direction'], row['gold'],
                  'number' if row['number'] else 'STILL' if row['still'] else 'closing' if row['closing'] else '-'))
        print(f"{closing} closing pictures, {still} stood still, longest {verdict['longest_still_s']} s without a turn")
    if not closing:
        refuse('the closing ring is in no picture', 1)
    sys.exit(1 if still else 0)


if __name__ == '__main__':
    main()
