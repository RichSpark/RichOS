#!/usr/bin/env python3
"""glance-scroll-beside.py - put each RichGlance scrolling capture state from the browser walk beside
the design round's own capture of that state, at the same height, for a person to compare.

  glance-scroll-beside.py <walk-evidence-dir> <rounds-dir> <out-dir> [--theme light|dark] [--before DIR]

<walk-evidence-dir> is a glance-browser-scroll-walk.sh output directory; <rounds-dir> is
design/mockups/rounds in richos-hq (round 120, 120.1 and 120.2 captures are read from it). Each walk
screenshot whose stage names a design state (STATES below) becomes <out-dir>/<theme>-<state>-<shot>.png:
the design's capture on the left, the app on the right, each labeled. With --before DIR (a walk of an
older build with the same scenario names), a third column shows that build at the same stage.
Prints one line per picture written. EXIT STATUS: 0 when at least one picture was written.
"""
import argparse
import pathlib
import re
import sys

from PIL import Image, ImageDraw, ImageFont

# Walk stage (and scenario words) -> the design's capture of that state, newest round first.
STATES = [
    ('gold-on-open-in-editor', None, ['round-120.2/captures/{t}-40-gold-on-open-in-editor.jpg']),
    ('gold-on-save-png', None, ['round-120.2/captures/{t}-41-gold-on-save-png.jpg']),
    ('gold-on-capture-again', None, ['round-120.2/captures/{t}-42-gold-on-capture-again.jpg']),
    ('maximum-gold-on-continue-manually', None, ['round-120.2/captures/{t}-43-maximum-gold-on-continue-manually.jpg']),
    ('too-fast', None, ['round-120/captures/{t}-07-too-fast.jpg']),
    ('parts-everything-selected', None, ['round-120.2/captures/{t}-22-window-everything-selected.jpg', 'round-120.2/captures/{t}-09-parts-everything-selected.jpg']),
    ('parts-page-only', None, ['round-120.2/captures/{t}-10-parts-page-only.jpg']),
    ('part-2-canceled', None, ['round-120.2/captures/{t}-38-part-2-canceled.jpg']),
    ('copied', None, ['round-120/captures/{t}-21-copied.jpg']),
    ('ways', None, ['round-120.1/captures/{t}-27-middle-ways.jpg', 'round-120.1/captures/{t}-02-ways-to-scroll.jpg']),
    ('arrow-pointed-at', None, ['round-120.1/captures/{t}-23-arrow-pointed-at.jpg']),
    ('menu', None, ['round-120.1/captures/{t}-02-ways-to-scroll.jpg']),
    ('selection', 'middle', ['round-120.1/captures/{t}-26-middle-selected.jpg']),
    ('selection', None, ['round-120/captures/{t}-01-selected.jpg']),
    ('scrolling', 'right', ['round-120/captures/{t}-11-did-not-scroll-by-itself.jpg']),
    ('scrolling', 'manual', ['round-120/captures/{t}-05-manual-start.jpg']),
    ('scrolling', 'middle', ['round-120.1/captures/{t}-28-middle-auto-scrolling.jpg']),
    ('scrolling', None, ['round-120/captures/{t}-03-auto-scrolling.jpg']),
    ('scrolled', 'manual', ['round-120/captures/{t}-06-manual-scrolling.jpg']),
    ('ended', 'toofast', ['round-120.2/captures/{t}-16-stopped-while-too-fast.jpg']),
    ('ended', 'switch', ['round-120.2/captures/{t}-15-switched-apps.jpg']),
    ('ended', 'right', ['round-120.2/captures/{t}-12-nothing-scrolled.jpg']),
    ('ended', 'cancel', ['round-120/captures/{t}-20-canceled.jpg']),
    ('ended', 'continue', ['round-120.2/captures/{t}-30-maximum-reached.jpg']),
    ('ended', 'manual', ['round-120.2/captures/{t}-08-manual-result.jpg']),
    ('ended', 'middle', ['round-120.2/captures/{t}-29-middle-result.jpg']),
    ('ended', None, ['round-120.2/captures/{t}-04-auto-result.jpg']),
    ('maximum-reached', None, ['round-120.2/captures/{t}-30-maximum-reached.jpg']),
    ('part-2-start', 'continue-manual', ['round-120.1/captures/{t}-32-part-2-manual-start.jpg']),
    ('part-2-start', None, ['round-120.1/captures/{t}-31-part-2-auto.jpg']),
    ('part-2-scrolled', None, ['round-120.1/captures/{t}-33-part-2-manual-scrolling.jpg']),
    ('two-pictures-part-2', None, ['round-120.2/captures/{t}-34-two-pictures-part-2.jpg']),
    ('two-pictures-part-1', None, ['round-120.2/captures/{t}-35-two-pictures-part-1.jpg']),
]
HEIGHT = 900


def font(size):
    for path in ('/System/Library/Fonts/SFNS.ttf', '/System/Library/Fonts/Helvetica.ttc'):
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            continue
    return ImageFont.load_default()


def column(path, label):
    image = Image.open(path).convert('RGB')
    image = image.resize((round(image.width * HEIGHT / image.height), HEIGHT))
    framed = Image.new('RGB', (image.width, HEIGHT + 44), 'white')
    framed.paste(image, (0, 44))
    ImageDraw.Draw(framed).text((10, 10), label, fill='black', font=font(24))
    return framed


def design_for(stage, scenario, rounds, theme):
    for wanted, words, captures in STATES:
        if wanted != stage or (words and words not in scenario):
            continue
        for capture in captures:
            path = rounds / capture.format(t=theme)
            if path.exists():
                return path
    return None


def numbered_shots(directory):
    shots = []
    for shot in directory.glob('*.png'):
        # The walk's %02d format pads the sequence to a minimum of two digits.
        match = re.fullmatch(r'([0-9]{2,})-(.+)', shot.stem)
        if match:
            shots.append((int(match[1]), shot, match[2]))
    return sorted(shots)


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('evidence', type=pathlib.Path)
    p.add_argument('rounds', type=pathlib.Path)
    p.add_argument('out', type=pathlib.Path)
    p.add_argument('--theme', choices=['light', 'dark'], default='light')
    p.add_argument('--before', type=pathlib.Path)
    args = p.parse_args(argv)
    args.out.mkdir(parents=True, exist_ok=True)
    before = {}
    if args.before:
        for _, shot, rest in numbered_shots(args.before):
            before.setdefault(rest, shot)
    written = 0
    for _, shot, rest in numbered_shots(args.evidence):
        stage = next((s for s, _, _ in sorted(STATES, key=lambda row: -len(row[0])) if rest.endswith('-' + s)), None)
        if not stage:
            continue
        scenario = rest[:-len(stage) - 1]
        design = design_for(stage, scenario, args.rounds, args.theme)
        if not design:
            continue
        columns = [column(design, f'Design: {design.parent.parent.name} {design.stem}'),
                   column(shot, f'App: {scenario} · {stage}')]
        older = before.get(rest)
        if older:
            columns.append(column(older, f'Before: {scenario} · {stage}'))
        width = sum(c.width for c in columns) + 24 * (len(columns) - 1)
        sheet = Image.new('RGB', (width, HEIGHT + 44), (90, 90, 90))
        x = 0
        for c in columns:
            sheet.paste(c, (x, 0))
            x += c.width + 24
        target = args.out / f'{args.theme}-{design.stem.split("-", 1)[1]}-{shot.stem}.png'
        sheet.save(target)
        print(target)
        written += 1
    return 0 if written else 1


if __name__ == '__main__':
    sys.exit(main())
