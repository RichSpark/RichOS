#!/usr/bin/env python3
"""sweep-reveal-frames.py — when a RichDesktop sweep film first shows the windows' own content, and how
long the canvas sat there blank before it did.

    sweep-reveal-frames.py FILM.mov [FILM.mov ...] [--live-contrast N] [--json]

Each FILM is a 1920 x 1080 guest film of the three-window sweep that ../testvm/richdesktop-sweep-film.py
records (Mail top left, Calendar bottom left, Notes bottom right). Every frame is decoded in gray at
its own presentation timestamp (ffprobe), and one row is kept per frame:

    [ms, left, mail, calendar, notes, corner, split, divider]

  left      the first column on row 190 at least 242 bright: the top window's left boundary
  mail, calendar, notes
            the standard deviation of gray in each app's region (45-560 x 85-350, 32-450 x 510-830,
            1190-1480 x 508-830): near 0 over a blank tile, well above 10 over a window's content
  corner    the gray at (1, 190): 215-234 while RichDesktop's canvas is up, below 215 once it is gone
  split     the first row (420-649) darker than 235 in column 290, 0 when none
  divider   the first column (1120-1389) darker than 235 on row 720, 0 when none

From those:
  first motion    the first frame whose corner is 215-234 with a left boundary on screen: the sweep's
                  zoom has started (the first visible answer to the release)
  first content   the first later frame with the canvas corner gone (below 215) and all three regions
                  above --live-contrast (default 10): the windows' own content is on screen
  blank           the frames just before first content in which left, split and divider did not move
                  at all: the layout had arrived and nothing but the empty tiles showed. Counted from
                  the first frame that repeats its predecessor's geometry; a single unrepeated frame is
                  still motion and counts as 0.

The rows go to FILM.frames.json beside the film. Prints one line per film; --json prints one JSON object
per film instead. The regions and thresholds are Codex's frames.py and compare-final.py (evidence
richdesktop-sweep-reveal-20261212-d2f388ce), which tracked the same three edges; they belong to this
fixture and this guest size, so another layout is refused only by its size, not detected.

Exit 0 when every film had both moments; 1 when a film shows no motion or no content after it (said in
a sentence, the frame log still written); 2 for an unreadable film, a size other than 1920 x 1080 or a
missing ffmpeg/ffprobe/Pillow. Never prints a moment it did not find. Added with the nightly 157 walk.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys

W, H = 1920, 1080
REGIONS = ((45, 85, 560, 350), (32, 510, 450, 830), (1190, 508, 1480, 830))


def refuse(message, code=2):
    print(f'sweep-reveal-frames: {message}', file=sys.stderr)
    sys.exit(code)


def rows_of(film):
    from PIL import Image, ImageStat
    probe = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=width,height',
                            '-of', 'csv=p=0', str(film)], capture_output=True, text=True)
    if probe.returncode or not probe.stdout.strip():
        refuse(f'{film}: ffprobe cannot read a video stream ({probe.stderr.strip()[:200]})')
    size = tuple(int(v) for v in probe.stdout.strip().split(',')[:2])
    if size != (W, H):
        refuse(f'{film}: the film is {size[0]} x {size[1]}; the regions are for a {W} x {H} guest')
    times = [float(t.split(',')[0]) for t in subprocess.run(
        ['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'frame=best_effort_timestamp_time',
         '-of', 'csv=p=0', str(film)], capture_output=True, text=True, check=True).stdout.splitlines()
        if t.strip() and t.split(',')[0] not in ('', 'N/A')]
    decoder = subprocess.Popen(['ffmpeg', '-loglevel', 'error', '-threads', '2', '-i', str(film), '-vf', 'format=gray',
                                '-fps_mode', 'passthrough', '-f', 'rawvideo', '-'], stdout=subprocess.PIPE)
    rows = []
    for t in times:
        b = decoder.stdout.read(W * H)
        if len(b) < W * H:
            break
        im = Image.frombytes('L', (W, H), b)
        line = b[W * 190:W * 191]
        left = next((i for i, v in enumerate(line) if v >= 242), W)
        contrast = [int(ImageStat.Stat(im.crop(r)).stddev[0] * 10) / 10 for r in REGIONS]
        split = next((y for y in range(420, 650) if b[W * y + 290] < 235), 0)
        divider = next((x for x in range(1120, 1390) if b[W * 720 + x] < 235), 0)
        rows.append([round(t * 1000), left, *contrast, line[1], split, divider])
    decoder.stdout.close()
    decoder.wait()
    return rows


def moments(rows, live_contrast):
    start = next((i for i, r in enumerate(rows) if 215 <= r[5] < 235 and r[1] < W), None)
    if start is None:
        return {'error': 'no frame shows the sweep starting (canvas corner 215-234 with a window edge on row 190)'}
    live = next((i for i in range(start + 1, len(rows)) if rows[i][5] < 215 and min(rows[i][2:5]) > live_contrast), None)
    if live is None:
        return {'error': f'motion starts at {rows[start][0]} ms but no later frame shows all three windows\' content '
                         f'(canvas corner below 215 and every region above {live_contrast})', 'first_motion_ms': rows[start][0]}
    geometry = lambda r: (r[1], r[6], r[7])
    settled = live - 1
    while settled - 1 > start and geometry(rows[settled - 1]) == geometry(rows[settled]):
        settled -= 1
    still = settled < live - 1                       # at least two frames with the same geometry
    blank_frames = (live - settled) if still else 0
    return {'first_motion_ms': rows[start][0], 'first_content_ms': rows[live][0],
            'motion_to_content_ms': rows[live][0] - rows[start][0],
            'blank_frames': blank_frames, 'blank_ms': (rows[live][0] - rows[settled][0]) if still else 0,
            'frame_interval_ms': round((rows[live][0] - rows[start][0]) / max(live - start, 1), 1),
            'last_rows_before_content': rows[max(start, live - 6):live + 1]}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('films', nargs='+', type=Path)
    p.add_argument('--live-contrast', type=float, default=10.0, help='region contrast that counts as content (default 10)')
    p.add_argument('--json', action='store_true')
    a = p.parse_args()
    for tool in ('ffmpeg', 'ffprobe'):
        if not shutil.which(tool):
            refuse(f'{tool} is not on PATH')
    try:
        import PIL  # noqa: F401
    except ImportError:
        refuse('Pillow is not installed (python3 -m pip install Pillow)')
    missing = [str(f) for f in a.films if not f.is_file()]
    if missing:
        refuse('no such film: ' + ', '.join(missing))
    status = 0
    for film in a.films:
        rows = rows_of(film)
        film.with_suffix('.frames.json').write_text(json.dumps(rows) + '\n')
        found = moments(rows, a.live_contrast)
        found['film'] = str(film)
        if 'error' in found:
            status = 1
            print(json.dumps(found) if a.json else f'{film}: {found["error"]}')
            continue
        if a.json:
            print(json.dumps(found))
        else:
            print(f'{film}: first motion {found["first_motion_ms"]} ms, first content {found["first_content_ms"]} ms '
                  f'({found["motion_to_content_ms"]} ms after first motion), blank {found["blank_frames"]} frames '
                  f'= {found["blank_ms"]} ms, frame interval {found["frame_interval_ms"]} ms')
    sys.exit(status)


if __name__ == '__main__':
    main()
