#!/usr/bin/env python3
"""Round 119's capture bars beside RichGlance's, one picture per state, at the same scale.

  glance-capture-bars-beside.py <walk-out-dir> <round-119 captures dir> <out-dir>

Reads the screenshots and the `shot <name> bar X Y W H` lines that glance-capture-bars-walk.sh wrote
(run it with TESTVM_DISPLAY=1440x900, round 119's own size). The app side is cut around the bar's
recorded frame. The design side is cut around the same bar in round 119's capture of that state
(1440 x 900 pt), found by matching the app's bar against it, with the same margin. A menu state takes
the menu below the bar on both sides. Each pair goes through ../qa/beside.py into
<out-dir>/beside-<theme>-<state>.png; the two cut pictures stay beside it (r119-*, app-*).
Exits 1 when a state cannot be paired, naming it.
"""
from pathlib import Path
import subprocess
import sys

from PIL import Image, ImageChops, ImageOps, ImageStat

# The app's screenshot name -> round 119's capture of the same state.
PAIRS = {
    "01-aiming": "01-aiming",
    "05-window-aiming": "05-window-aiming",
    "07-display-aiming": "07-display-aiming",
    "03-selection-made": "03-selection-made",
    "04-space-pressed": "21-space-open-in-editor",
    "21-gold-save": "22-space-save-png",
    "22-gold-pin": "23-space-pin-to-screen",
    "23-gold-scroll": "24-space-scrolling-capture",
    "09-delay-set": "09-delay-set",
    "06-window-chosen": "06-window-chosen",
    "08-display-chosen": "08-display-chosen",
    "25-starts-on-menu": "25-starts-on-menu",
    "28-scrolling-menu": "28-scrolling-menu",
}
MENUS = {"25-starts-on-menu": 110, "28-scrolling-menu": 150}  # pt of menu under the bar
MARGIN = 12  # pt around the bar on both sides


def frames(log):
    found = {}
    for line in log.read_text().splitlines():
        parts = line.split()
        if len(parts) == 7 and parts[0] == "shot" and parts[2] == "bar":
            found[parts[1].removesuffix(".png")] = tuple(int(v) for v in parts[3:])
    return found


def locate(design, bar, scale):
    """The top left corner, in design pixels, where `bar` (already at the design's scale) fits best."""
    gray = ImageOps.grayscale(design)
    template = ImageOps.grayscale(bar)
    coarse = 4
    small, tiny = (gray.resize((gray.width // coarse, gray.height // coarse), Image.BILINEAR),
                   template.resize((template.width // coarse, template.height // coarse), Image.BILINEAR))
    best = None
    for y in range(0, small.height - tiny.height + 1):
        for x in range(0, small.width - tiny.width + 1, 2):
            score = sum(ImageStat.Stat(ImageChops.difference(small.crop((x, y, x + tiny.width, y + tiny.height)), tiny)).sum)
            if best is None or score < best[0]:
                best = (score, x * coarse, y * coarse)
    _, cx, cy = best
    for y in range(max(0, cy - 2 * coarse), min(gray.height - template.height, cy + 2 * coarse) + 1):
        for x in range(max(0, cx - 3 * coarse), min(gray.width - template.width, cx + 3 * coarse) + 1):
            score = sum(ImageStat.Stat(ImageChops.difference(gray.crop((x, y, x + template.width, y + template.height)), template)).sum)
            if score < best[0]:
                best = (score, x, y)
    return best[1], best[2]


def main():
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    walk, captures, out = (Path(a) for a in sys.argv[1:])
    out.mkdir(parents=True, exist_ok=True)
    recorded = frames(walk / "walk.log")
    beside = Path(__file__).resolve().parent.parent / "qa" / "beside.py"
    missing = []
    for theme in ("light", "dark"):
        for state, design_state in PAIRS.items():
            shot = walk / f"{theme}-{state}.png"
            design_path = captures / f"{theme}-{design_state}.jpg"
            frame = recorded.get(f"{theme}-{state}")
            if not shot.exists() or not design_path.exists() or frame is None:
                missing.append(f"{theme}-{state}")
                continue
            app = Image.open(shot).convert("RGB")
            design = Image.open(design_path).convert("RGB")
            points = 1  # the guest's screenshots are 1 px per pt
            scale = design.width / 1440 / points
            x, y, w, h = (round(v * points) for v in frame)
            below = round(MENUS.get(state, 0) * points)
            pad = round(MARGIN * points)
            app_box = (max(0, x - pad), max(0, y - pad), min(app.width, x + w + pad), min(app.height, y + h + pad + below))
            app_cut = app.crop(app_box)
            bar = app.crop((x, y, x + w, y + h)).resize((round(w * scale), round(h * scale)), Image.LANCZOS)
            dx, dy = locate(design, bar, scale)
            design_box = (round(dx - (x - app_box[0]) * scale), round(dy - (y - app_box[1]) * scale),
                          round(dx + (app_box[2] - x) * scale), round(dy + (app_box[3] - y) * scale))
            design_cut = design.crop(design_box)
            left, right = out / f"r119-{theme}-{state}.png", out / f"app-{theme}-{state}.png"
            design_cut.save(left)
            app_cut.resize(design_cut.size, Image.LANCZOS).save(right)
            print(f"{theme}-{state}: app bar {frame}, round 119 bar at {dx / scale / points:.0f},{dy / scale / points:.0f} pt")
            subprocess.run([sys.executable, str(beside), str(left), str(right), str(out / f"beside-{theme}-{state}.png"),
                            "--labels", f"Round 119 {state} ({theme})", f"RichGlance in the test VM, {state} ({theme})",
                            "--height", str(design_cut.height)], check=True)
    if missing:
        print("not paired: " + ", ".join(missing), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
