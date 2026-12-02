#!/usr/bin/env python3
"""pointer-stops.py — where a drawn pointer rests across a timeline capture, and for how long.

  pointer-stops.py <frames-dir> --box X0,Y0,X1,Y1 [--color HEX] [--tol N] [--step N]
                   [--still PX] [--min-ms MS] [--at NAME=X,Y ...] [--clock meta|mtime]
  pointer-stops.py --help

Reads the numbered frames `timeline.py capture` wrote (0000.png, 0001.png, ...)
and finds, in each, the pixels within --tol (default 12) of --color (default
#000000) inside the half-open --box: the drawn pointer's fill. Its top-left
corner is the pointer's tip. Frames in a row whose tip stays within --still
pixels (default 2) of where the run began are one REST. A frame without a
visible pointer ends the rest. Rests shorter than --min-ms (default 300) are
not reported.

For each rest it prints its start and end on the capture's clock (ms since
the first frame the pointer was seen), its length (first to last frame at
that place, so the true rest is up to one frame gap longer), the tip, and,
with --at, the nearest named place (e.g. `--at RichScribe=95,60`). Then the
first and last frame the pointer was seen and the median frame gap, which is
the resolution of every number above: quote it beside them.

THE CLOCK. `--clock meta` (the default) reads each frame's time from the
capture's own `meta.tsv`. A capture copied out before it finished has no
`meta.tsv`; `--clock mtime` then uses each file's modification time, which
is when screencapture finished writing that frame on the same machine's
clock (sub-second on APFS and in a pax tar). The tool never guesses which:
without `meta.tsv` and without `--clock mtime` it refuses.

Exit 0 with at least one rest, 1 when the pointer was never seen or never
rested, 2 when it could not run (no frames, a bad argument, no clock).

WHY IT EXISTS. The round 117.1 teaching pointer (suite-tools.js `tour()`)
is judged by its timing: about 0.8 s after the setup sheet opens, about 1.5 s
on each tool in a given order. A screenshot proves none of that, and
`timeline.py report` answers "when did it first change", not "where did it
stay and how long". Added with the nightly 127 walk.
"""

import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))

import qaimg                                             # noqa: E402


def fail(msg, code=2):
    sys.stderr.write(msg.rstrip("\n") + "\n")
    raise SystemExit(code)


def parse(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        raise SystemExit(0)
    a = {"dir": argv[0], "box": None, "color": "#000000", "tol": 12, "step": 1, "still": 2,
         "min_ms": 300.0, "at": [], "clock": "meta"}
    i = 1
    while i < len(argv):
        k = argv[i]
        if i + 1 >= len(argv):
            fail("%s needs a value" % k)
        v = argv[i + 1]
        try:
            if k == "--box":
                a["box"] = [int(n) for n in v.split(",")]
                if len(a["box"]) != 4 or a["box"][2] <= a["box"][0] or a["box"][3] <= a["box"][1]:
                    raise ValueError
            elif k == "--color":
                a["color"] = v
            elif k in ("--tol", "--step", "--still"):
                a[k[2:]] = int(v)
                if a[k[2:]] < (1 if k == "--step" else 0):
                    raise ValueError
            elif k == "--min-ms":
                a["min_ms"] = float(v)
            elif k == "--at":
                name, xy = v.split("=", 1)
                x, y = (int(n) for n in xy.split(","))
                a["at"].append((name, x, y))
            elif k == "--clock":
                if v not in ("meta", "mtime"):
                    raise ValueError
                a["clock"] = v
            else:
                fail("unknown option %s (see --help)" % k)
        except ValueError:
            fail("%s %s is not a valid value (see --help)" % (k, v))
        i += 2
    if a["box"] is None:
        fail("--box X0,Y0,X1,Y1 is required: the area the pointer moves in, in frame pixels")
    try:
        a["rgb"] = qaimg.parse_color(a["color"])
    except qaimg.ImageError as exc:
        fail(str(exc))
    return a


def frame_times(d, frames, clock):
    meta = os.path.join(d, "meta.tsv")
    if clock == "meta":
        if not os.path.exists(meta):
            fail("%s has no meta.tsv (the capture was copied before it finished?). Pass --clock mtime "
                 "to use each frame's file time instead; the tool will not choose for you." % d)
        times = {}
        with open(meta) as fh:
            for line in fh:
                p = line.rstrip("\n").split("\t")
                if p[0] == "frame" and len(p) == 3:
                    times["%04d.png" % int(p[1])] = float(p[2])
        missing = [f for f in frames if f not in times]
        if missing:
            fail("meta.tsv has no time for %d frame(s), first %s" % (len(missing), missing[0]))
        return [times[f] for f in frames]
    return [os.stat(os.path.join(d, f)).st_mtime * 1000.0 for f in frames]


def tip(img, box, rgb, tol, step):
    x0, y0, x1, y1 = box
    x1, y1 = min(x1, img.w), min(y1, img.h)
    minx = miny = None
    px, w = img.px, img.w
    r, g, b = rgb
    for y in range(max(0, y0), y1, step):
        row = y * w
        for x in range(max(0, x0), x1, step):
            i = (row + x) * 3
            if abs(px[i] - r) <= tol and abs(px[i + 1] - g) <= tol and abs(px[i + 2] - b) <= tol:
                if minx is None or x < minx:
                    minx = x
                if miny is None or y < miny:
                    miny = y
    return None if minx is None else (minx, miny)


def main(argv):
    a = parse(argv)
    d = a["dir"]
    if not os.path.isdir(d):
        fail("%s is not a directory of frames" % d)
    frames = sorted(f for f in os.listdir(d) if re.fullmatch(r"\d{4}\.png", f))
    if len(frames) < 2:
        fail("%s holds %d numbered frame(s); a rest needs at least two" % (d, len(frames)))
    times = frame_times(d, frames, a["clock"])
    seen = []
    runs = []
    missing_frames = 0
    for f, t in zip(frames, times):
        try:
            img = qaimg.load(os.path.join(d, f))
        except qaimg.ImageError as exc:
            fail(str(exc))
        p = tip(img, a["box"], a["rgb"], a["tol"], a["step"])
        if p is None:
            missing_frames += 1
            continue
        seen.append((f, t))
        previous = runs[-1] if runs else None
        if (previous and previous["missing_frames"] == missing_frames
                and abs(p[0] - previous["tip"][0]) <= a["still"]
                and abs(p[1] - previous["tip"][1]) <= a["still"]):
            previous["last"] = (f, t)
        else:
            runs.append({"tip": p, "first": (f, t), "last": (f, t), "missing_frames": missing_frames})
    gaps = sorted(times[i + 1] - times[i] for i in range(len(times) - 1))
    gap = gaps[len(gaps) // 2]
    print("frames %d, median gap %.0f ms (clock: %s), pointer seen in %d"
          % (len(frames), gap, "meta.tsv" if a["clock"] == "meta" else "file times", len(seen)))
    if not seen:
        print("the pointer (%s +/-%d inside %s) was never seen" % (qaimg.hexs(a["rgb"]), a["tol"],
                                                                   ",".join(map(str, a["box"]))))
        return 1
    t0 = seen[0][1]
    print("first seen %s at %.0f (epoch ms), last seen %s at +%.0f ms"
          % (seen[0][0], t0, seen[-1][0], seen[-1][1] - t0))
    rests = [r for r in runs if r["last"][1] - r["first"][1] >= a["min_ms"]]
    for n, r in enumerate(rests, 1):
        near = ""
        if a["at"]:
            name = min(a["at"], key=lambda q: (q[1] - r["tip"][0]) ** 2 + (q[2] - r["tip"][1]) ** 2)[0]
            near = "  at %s" % name
        print("rest %d: +%.0f..+%.0f ms  length %.0f ms  tip %d,%d  frames %s..%s%s"
              % (n, r["first"][1] - t0, r["last"][1] - t0, r["last"][1] - r["first"][1],
                 r["tip"][0], r["tip"][1], r["first"][0], r["last"][0], near))
        if n > 1:
            prev = rests[n - 2]
            transition = "moved for" if r["missing_frames"] == prev["missing_frames"] else "gap of"
            print("        %s %.0f ms (last frame at rest %d to first frame here)"
                  % (transition, r["first"][1] - prev["last"][1], n - 1))
    if not rests:
        print("the pointer never stayed %.0f ms in one place" % a["min_ms"])
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
