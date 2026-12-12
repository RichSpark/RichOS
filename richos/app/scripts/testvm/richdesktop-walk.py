#!/usr/bin/env python3
"""richdesktop-walk.py — walk RichDesktop (rounds 112-114, PRD v6) with real windows in a disposable guest.

Run it as the command of run-walk.py with the candidate's bundle, so RichOS is running:

  run-walk.py --bundle RichOS.zip --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      richdesktop-walk.py --out DIR [--laptop]

It opens two TextEdit notes, Calculator and a RichFiles window beside the RichOS window, opens
RichDesktop from RichOS's View menu, answers macOS's Accessibility prompt the way a user does
(Open System Settings, RichDesktop's switch, the admin password), and opens New Workspace from the
RichDesktop menu up to three times, recording which windows each sheet lists (the guest's windows
are read beside it, so a window missing from the sheet is visible). On the workspace it creates,
every sweep rectangle is COMPUTED from the saved workspace (Workspaces.json) with the canvas fit
RichDesktop.swift render() uses, so a sweep touches exactly the members it names whatever the sheet
imported. It then checks, each with frames read through System Events and a picture:

  sweep     a rectangle over two members, released: both live in the fitted view
  input     a click in a live member's text and typing reaches it
  esc       Esc while the member has the keyboard leaves the view; a backdrop click then Esc steps
            out to the canvas, the windows back where they were, no "Needs you" on the canvas
  back      the left panel's Back from a focus returns to the canvas
  menu      RichDesktop -> Step Out from a focus returns to the canvas
  shortcut  Control-Option-Up from a focus (recorded as seen; known to be unreliable in the guest)
  save      Save This View, the Desktop, the windows moved away, Return in Saved Views puts them
            back, Step Out returns to the canvas
  recovery  after quitting RichDesktop, park the guest Mail viewer without a tile, restart the
            companion quietly and click the Dock icon. The same process must regain a usable viewer.
  arrange   Arrange, two members clicked, Group (named), Done: the store holds the group; Arrange,
            the group clicked, Ungroup, Done: the store holds no group

--compact-sweep PATH measures three-window handoff in a fresh 1920 x 1080 guest.
--compact-update PATH restarts through the signed update helper before the first sweep.
--compact-lock PATH locks and unlocks the guest with three compact windows before sweeping them.
--compact-recovery PATH runs only the quiet launch check with a standalone signed RichDesktop.app
under run-walk.py --no-app --engine "" in a fresh guest. Mail uses only the loopback account.

--laptop is the 1280 x 800 case (run-walk.py under TESTVM_DISPLAY=1280x800): the primary fixture
(RichOS 1024 x 700, RichFiles 720 x 420, a 560 x 400 note) swept together; each frame read before
and after; the bar giving way; RichDesktop -> Step Out from the menu bar.

--fixes walks only the five RichDesktop looks fixed after a walk found them, once in light and once in
dark, each pass from a quiet start of RichDesktop with its Accessibility and Screen Recording given first
(tcc-grant.py) and the wheel hint not yet seen: the first Overview pictured at once and 2 s later (the
real windows, not an empty Desktop tile); New Workspace's "is a workspace now" notice pictured with the
wheel hint still up; Settings opened over the hint; the canvas once the notice is gone (member labels
never over each other); a sweep saved as a view; Saved Views with the search field empty (the hint, the
drawn focus border) and with a name typed (no icon over the text); then Dock hiding turned on while
RichDesktop runs (the panels give way to the edge tab), the pointer at the bottom edge (the panels come
back with the Dock), the pointer away again and Dock hiding off. Pass --laptop with it for 1280 x 800.

--arrange walks Arrange (rounds 113-114): three tiles dragged with the real pointer, Undo three times
(each step back compared with the picture before that move; Undo then unavailable), one move kept with
Done and read back from Workspaces.json at the canvas scale (the tile lands where the pointer let go);
then the Dock: with no room beside it (this guest's Dock fills the width) the controls are in the menu
bar, with a small Dock (tile size 32) they sit beside it, and they go back to the menu bar when the Dock
is full again; the Dock row is read from the accessibility tree and the menu bar kept as a picture
(the Arrange walk). Each tile is taken hold of beside its name as OCR reads it.
The pictures are judged beside round 112's captures (beside.py) and their text measured (contrast.py).

--save-view-copy checks the short, one-window Save This View sheet in light and dark. It leaves
guest cleanup to its owning run-walk.py process.

Every check goes to DIR/checks.json and every look to DIR/*.png; a failed check is recorded and the
walk goes on. RichDesktop is quit from its own menu at the end and its process confirmed gone.
Nothing plays sound and nothing runs on this Mac's screen. canvas_rects and sweep_rect are tested
in test/richdesktop-walk.test.py.
"""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
RD = "RichDesktop"
TA = "richos-tauri"
STORE = "/Users/admin/Library/Application Support/RichDesktop/Workspaces.json"
APPG = "$(ls -d /Users/admin/testvm/*/RichOS.app | head -1)"


# -------------------------------------------------------------------- canvas geometry (pure)
def rect(value):
    """A CGRect as Swift's Codable writes it ([[x, y], [w, h]]) or as a dict, to (x, y, w, h)."""
    if isinstance(value, dict):
        return (value["x"], value["y"], value["width"], value["height"])
    (x, y), (w, h) = value
    return (float(x), float(y), float(w), float(h))


def items_of(workspace):
    """Top-level canvas items, front to back: (kind, id, frame, name, children)."""
    out = []
    for item in workspace["items"]:
        kind, body = next(iter(item.items()))
        out.append((kind, body["id"], rect(body["frame"]), body.get("name"), body.get("items", [])))
    return out


def canvas_rects(frames, surface, cap):
    """Where each top-level item lands on the canvas, in screen points. frames: [(x, y, w, h)] in
    display coordinates; surface: the backdrop's screen frame (x, y, w, h); cap: 0.72 for a fresh
    canvas, 1 once arranged or while arranging (RichDesktop.swift render())."""
    sx, sy, sw, sh = surface
    cx, cy, cw, ch = sx + 22, sy + 82, max(1, sw - 44), max(1, sh - 106)
    left = min(f[0] for f in frames)
    top = min(f[1] for f in frames)
    right = max(f[0] + f[2] for f in frames)
    bottom = max(f[1] + f[3] for f in frames)
    bw, bh = right - left, bottom - top
    scale = min(cw / bw, ch / bh, cap)
    ox = cx + cw / 2 - bw * scale / 2
    oy = cy + ch / 2 - bh * scale / 2
    return [(ox + (f[0] - left) * scale, oy + (f[1] - top) * scale, f[2] * scale, f[3] * scale) for f in frames]


GRID = (0.1, 0.25, 0.4, 0.55, 0.7, 0.85)


def covered_at(rects, index, px, py):
    return any(r[0] <= px <= r[0] + r[2] and r[1] <= py <= r[1] + r[3] for r in rects[:index])


def exposed_points(rects, index):
    """Points inside rects[index] that no item in front of it covers (rects are front to back)."""
    x, y, w, h = rects[index]
    return [(round(x + w * fx), round(y + h * fy)) for fy in GRID for fx in GRID
            if not covered_at(rects, index, x + w * fx, y + h * fy)]


def exposed_point(rects, index):
    """One exposed point of rects[index], its most central, or None when it is wholly covered."""
    points = exposed_points(rects, index)
    if not points:
        return None
    x, y, w, h = rects[index]
    return min(points, key=lambda p: abs(p[0] - x - w / 2) + abs(p[1] - y - h / 2))


def touched_by(rects, box):
    """Which items a sweep rectangle touches on their exposed parts (CanvasGeometry.SweepTargets)."""
    bx, by, bw, bh = box
    touched = []
    for i, r in enumerate(rects):
        x0, y0 = max(bx, r[0]), max(by, r[1])
        x1, y1 = min(bx + bw, r[0] + r[2]), min(by + bh, r[1] + r[3])
        if x1 <= x0 or y1 <= y0:
            continue
        steps = 12
        if any(not covered_at(rects, i, x0 + (x1 - x0) * a / steps, y0 + (y1 - y0) * b / steps)
               for a in range(steps + 1) for b in range(steps + 1)):
            touched.append(i)
    return touched


def sweep_rect(rects, chosen):
    """A drag between an exposed point of each of the two chosen members whose rectangle touches
    exactly those two; ((start, end), touched), or (None, []) when no such drag exists."""
    a, b = chosen[:2]
    for pa in exposed_points(rects, a):
        for pb in exposed_points(rects, b):
            box = (min(pa[0], pb[0]), min(pa[1], pb[1]), abs(pa[0] - pb[0]) or 1, abs(pa[1] - pb[1]) or 1)
            touched = touched_by(rects, box)
            if sorted(touched) == sorted([a, b]):
                return (pa, pb), touched
    return None, []


# -------------------------------------------------------------------- the guest
def run(argv, timeout=90):
    result = subprocess.run([str(a) for a in argv], capture_output=True, text=True, timeout=timeout)
    return result.returncode, (result.stdout + result.stderr).strip()


def require(result):
    code, text = result
    if code:
        raise RuntimeError(text[-300:] or f"guest command exited {code}")
    return text.strip()


def parked_at_recorded_edge(state, size, saved):
    """The 1920-point fixture permits a one-point strip at either outside edge."""
    x, y, w, h, minimized = state.split(", ")
    frame = tuple(map(int, (x, y, w, h)))
    left, top, width, height = frame
    return (frame == saved and (width, height) == size and minimized == "false"
            and (left + width == 1 or left == 1919) and 0 <= top < 1080)


def sweep_handoff_ms(rows):
    """Both durations are cumulative from release. Never mix two visits."""
    placed = {}
    for row in rows:
        if row.get("outcome") != "complete" or row.get("confirmed") != 3 or row.get("total") != 3:
            continue
        if row["operation"] == "sweepPlacement":
            placed[row["id"]] = row["workerMS"]
        if row["operation"] == "desktopHandoff" and row["id"] in placed:
            return row["workerMS"] - placed[row["id"]]
    return None


class Walk:
    def __init__(self, vm, out):
        self.vm, self.out = vm, out
        self.checks = []

    def guest(self, command, timeout=120):
        return run([HERE / "guest.sh", self.vm, command], timeout)

    def osa(self, *lines):
        return self.guest("osascript " + " ".join("-e " + shlex.quote(line) for line in lines))

    def shot(self, name):
        code, text = run([HERE / "shot.sh", self.vm, self.out / f"{name}.png"], 90)
        if code:
            self.record(f"screenshot {name}", False, text[:300])

    def tree(self, name, app=RD):
        _, text = run([HERE / "ax.sh", self.vm, "tree", "--app", app], 90)
        (self.out / f"{name}.tree").write_text(text + "\n")
        return text

    def record(self, name, ok, detail=""):
        self.checks.append({"check": name, "ok": bool(ok), "detail": detail})
        (self.out / "checks.json").write_text(json.dumps(self.checks, indent=2) + "\n")
        print(("PASS " if ok else "FAIL ") + name + (": " + str(detail)[:400] if detail else ""), flush=True)

    def nodes(self, app, *matchers):
        _, text = run([HERE / "ax.sh", self.vm, "find", *matchers, "--app", app, "--json"], 90)
        found = []
        for line in text.splitlines():
            if line.strip().startswith("{"):
                node = json.loads(line)
                if all(isinstance(node.get(k), (int, float)) for k in ("x", "y", "w", "h")) and node["w"] and node["h"]:
                    found.append(node)
        return found

    def pointer(self, *args, app=RD, asis=True):
        # pointer-drag.sh takes --app NAME (raise that app first) OR --as-is (raise nothing), never both.
        target = ["--as-is"] if asis else ["--app", app]
        code, text = run([HERE / "pointer-drag.sh", self.vm, *args, *target], 60)
        if code:
            print("pointer: " + text[-300:], flush=True)
        return code, text

    def click(self, x, y, app=RD, asis=True):
        return self.pointer(f"{x},{y}", f"{x},{y}", app=app, asis=asis)

    def press(self, app, title, role="AXButton"):
        found = self.nodes(app, "--title", title, "--role", role)
        if not found:
            return False
        n = found[0]
        code, _ = self.click(round(n["x"] + n["w"] / 2), round(n["y"] + n["h"] / 2), app=app)
        return code == 0

    def key(self, code, modifiers=""):
        using = f" using {{{modifiers}}}" if modifiers else ""
        return self.osa(f'tell application "System Events" to key code {code}{using}')

    def keystroke(self, text):
        return self.osa(f'tell application "System Events" to keystroke "{text}"')

    def frontmost(self):
        return self.osa('tell application "System Events" to name of first process whose frontmost is true')[1]

    def frames(self):
        """{(process, title): (x, y, w, h)} for every window of every visible process."""
        script = ('set out to ""\ntell application "System Events"\nrepeat with p in (every process whose visible is true)\n'
                  'repeat with w in (every window of p)\ntry\nset {px, py} to position of w\nset {sw, sh} to size of w\n'
                  'set out to out & (name of p) & "|" & (name of w) & "|" & px & "|" & py & "|" & sw & "|" & sh & linefeed\n'
                  'end try\nend repeat\nend repeat\nend tell\nreturn out')
        code, text = self.guest("osascript -e " + shlex.quote(script))
        if code:
            return {}
        found = {}
        for line in text.splitlines():
            parts = line.split("|")
            if len(parts) == 6:
                try:
                    found[(parts[0], parts[1])] = tuple(float(v) for v in parts[2:])
                except ValueError:
                    pass
        return found

    def set_frame(self, proc, x, y, w=None, h=None, n=1):
        lines = [f'tell application "System Events" to tell process "{proc}" to set position of window {n} to {{{x}, {y}}}']
        if w:
            lines.append(f'tell application "System Events" to tell process "{proc}" to set size of window {n} to {{{w}, {h}}}')
        return self.osa(*lines)

    def status_menu(self, item=None, look=None):
        """RichDesktop's menu bar icon clicked with the real mouse, then one item chosen (or Esc)."""
        icon = self.nodes(RD, "--title", RD, "--in", "app")
        if not icon:
            return False
        n = icon[0]
        self.click(round(n["x"] + n["w"] / 2), round(n["y"] + n["h"] / 2))
        time.sleep(1)
        if look:
            self.shot(look)
            self.tree(look)
        if item is None:
            self.key(53)
            return True
        found = self.nodes(RD, "--title", item, "--role", "AXMenuItem", "--in", "app")
        if not found or found[0].get("enabled") is False:
            # Absent, or disabled (Desktop while already at the Desktop): close the menu, or the
            # next click on the icon only closes it.
            self.key(53)
            return False
        m = found[0]
        self.click(round(m["x"] + m["w"] / 2), round(m["y"] + m["h"] / 2))
        time.sleep(2)
        return True

    def ocr(self, name, pattern):
        code, text = run([HERE.parent / "qa/ocr-find.sh", pattern, self.out / f"{name}.png", "--quiet"], 120)
        return code == 0

    def store(self):
        code, text = self.guest("cat " + shlex.quote(STORE))
        try:
            return json.loads(text) if code == 0 else None
        except json.JSONDecodeError:
            return None

    def backdrop(self):
        """The backdrop panel's screen frame: RichDesktop's largest window."""
        # Asking for both properties of every window at once returns all
        # positions followed by all sizes. Keep each window's four values together.
        code, text = self.osa('''tell application "System Events" to tell process "RichDesktop"
            set boxes to {}
            repeat with w in every window
                set end of boxes to {position, size} of w
            end repeat
            return boxes
        end tell''')
        if code:
            return None
        nums = [float(v) for v in text.replace("{", "").replace("}", "").split(",") if v.strip().lstrip("-").replace(".", "").isdigit()]
        frames = [tuple(nums[i:i + 4]) for i in range(0, len(nums) - 3, 4)]
        return max(frames, key=lambda f: f[2] * f[3]) if frames else None

    # ------------------------------------------------------------------ steps
    def fixture(self, laptop):
        self.guest("mkdir -p /Users/admin/Docs/Folder && cd /Users/admin/Docs && printf 'Morning notes\\n' > Notes.txt && "
                   "printf 'A draft\\n' > Draft.txt && for i in 1 2 3 4 5 6; do printf 'file %s\\n' $i > Folder/file-$i.txt; done && "
                   "defaults write com.apple.TextEdit RichText -int 0")
        rf = APPG + "/Contents/Applications/RichFiles.app"
        self.guest("open -a TextEdit /Users/admin/Docs/Notes.txt; sleep 3; " + ("" if laptop else
                   "open -a TextEdit /Users/admin/Docs/Draft.txt; sleep 3; open -a /System/Applications/Calculator.app; sleep 2; ")
                   + f'open -a "{rf}" /Users/admin/Docs/Folder; sleep 6')
        if laptop:
            self.set_frame("TextEdit", 700, 360, 560, 400)
            self.set_frame("RichFiles", 520, 60, 720, 420)
            self.set_frame(TA, 20, 40, 1024, 700)
        else:
            self.set_frame("TextEdit", 640, 40, 720, 420, 1)
            self.set_frame("TextEdit", 40, 40, 560, 440, 2)
            self.set_frame("Calculator", 1440, 80)
            self.set_frame("RichFiles", 940, 520, 720, 420)
            self.set_frame(TA, 300, 270, 1024, 700)
        self.osa(f'tell application "System Events" to tell process "{TA}" to set frontmost to true')
        windows = self.frames()
        self.home = windows
        (self.out / "windows-before.json").write_text(json.dumps({"|".join(k): v for k, v in windows.items()}, indent=1))
        self.shot("00-windows")
        return windows

    def open_desktop(self):
        self.osa(f'tell application "System Events" to tell process "{TA}" to set frontmost to true',
                 f'tell application "System Events" to tell process "{TA}" to click menu item "Open RichDesktop" of menu "View" of menu bar item "View" of menu bar 1')
        time.sleep(5)
        code, pid = self.guest("pgrep -f 'RichDesktop[.]app/Contents/MacOS/RichDesktop'")
        self.record("RichDesktop opens from RichOS's View menu", code == 0, f"pid {pid}")
        self.shot("01-opened")
        self.status_menu(None, "02-menu")

    def grant(self, t):
        """New Workspace's first press asks; macOS's prompt answered with Open System Settings; the switch; the password."""
        self.status_menu("New Workspace…")
        time.sleep(4)
        self.shot(t + "-prompt")
        prompted = self.press("universalAccessAuthWarn", "Open System Settings")
        self.record("New Workspace's first press shows macOS's Accessibility prompt", prompted)
        time.sleep(5)
        # The pane's window goes to the left edge, clear of the guest's login-item banners at the top right.
        self.osa('tell application "System Events" to tell process "System Settings" to set position of window 1 to {0, 30}')
        time.sleep(1)
        self.shot(t + "-pane")
        tree = self.tree(t + "-pane", "System Settings")
        switches = self.nodes("System Settings", "--role", "AXCheckBox", "--value", "0")
        names = self.nodes("System Settings", "--value", "RichDesktop", "--role", "AXStaticText")
        target = None
        if names:
            row = names[0]["y"] + names[0]["h"] / 2
            target = next((s for s in switches if abs(s["y"] + s["h"] / 2 - row) < 10), None)
        if target:
            self.click(round(target["x"] + target["w"] / 2), round(target["y"] + target["h"] / 2), app="System Settings", asis=False)
            time.sleep(3)
            self.keystroke("admin")
            time.sleep(0.5)
            self.key(36)
            time.sleep(4)
        on = self.nodes("System Settings", "--role", "AXCheckBox", "--value", "1")
        granted = bool(names) and any(abs(s["y"] + s["h"] / 2 - (names[0]["y"] + names[0]["h"] / 2)) < 10 for s in on)
        self.record("RichDesktop's Accessibility switch is turned on in System Settings", granted, "RichDesktop row present" if names else tree[-300:])
        self.shot(t + "-granted")
        self.osa('tell application "System Settings" to quit')
        time.sleep(2)

    def save_framing(self):
        if not self.press(RD, "Save View"):
            return
        time.sleep(1)
        # The first split-aware save can require explicit migration in
        # this disposable guest. A library already upgraded has no prompt.
        self.press(RD, "Upgrade and Save")
        time.sleep(2)

    def picker(self, attempt, windows):
        self.status_menu("New Workspace…")
        time.sleep(3)
        self.shot(f"03-picker-{attempt}")
        boxes = [n["title"] or n["desc"] for n in self.nodes(RD, "--role", "AXCheckBox")]
        listed = [k[1] for k in windows if k[0] in ("TextEdit", "Calculator", "RichFiles", TA)]
        missing = [t for t in listed if not any(t == b.split(" · ")[0] for b in boxes)]
        self.record(f"New Workspace sheet {attempt} lists every open window", boxes and not missing,
                    json.dumps({"listed": boxes, "open": listed, "missing": missing}))
        return boxes

    def workspace(self):
        data = self.store()
        if not data or not data.get("workspaces"):
            return None
        return data["workspaces"][-1]

    def labels(self, workspace):
        return {w["id"]: w["label"] for w in workspace["windows"]}

    def layout(self, cap):
        ws = self.workspace()
        surface = self.backdrop()
        if not ws or not surface:
            return None, None, None
        items = items_of(ws)
        rects = canvas_rects([i[2] for i in items], surface, cap)
        names = self.labels(ws)
        titles = [i[3] if i[0] == "group" else names.get(i[1], "?") for i in items]
        return items, rects, titles

    def sweep(self, wanted, label, cap=0.72):
        items, rects, titles = self.layout(cap)
        if not items:
            self.record(f"{label}: the workspace and its canvas are readable", False)
            return None
        chosen = [i for i, t in enumerate(titles) if any(t.startswith(w) for w in wanted)]
        if len(chosen) < 2:
            self.record(f"{label}: the workspace holds {wanted}", False, json.dumps(titles))
            return None
        drag, touched = sweep_rect(rects, chosen[:2])
        if not drag:
            self.record(f"{label}: a sweep can touch exactly {[titles[i] for i in chosen[:2]]}", False, json.dumps(rects))
            return None
        start, end = drag
        mid = ((start[0] + end[0]) // 2, (start[1] + end[1]) // 2)
        before = self.frames()
        self.pointer(f"{start[0]},{start[1]}", f"{mid[0]},{mid[1]}", f"{end[0]},{end[1]}")
        time.sleep(4)
        self.shot(label)
        after = self.frames()
        moved = []
        for i in chosen[:2]:
            key = next((k for k in after if k[1] == titles[i]), None)
            if key and key in before:
                same_size = before[key][2:] == after[key][2:]
                moved.append({"window": titles[i], "before": before[key], "after": after[key], "same_size": same_size,
                              "moved": before[key][:2] != after[key][:2]})
        self.record(f"{label}: the sweep touches exactly {[titles[i] for i in chosen[:2]]}",
                    sorted(touched) == sorted(chosen[:2]), json.dumps({"drag": [start, end], "touched": [titles[i] for i in touched]}))
        # Focus now scales a pair to fit. Verify the actual documents and
        # the live view, then require their exact original sizes on return.
        tree = self.tree(label)
        live = "In this view" in tree and "Live Focus Unavailable" not in tree and "Open on Desktop" not in tree
        self.record(f"{label}: both swept windows go live in the fitted view",
                    live and len(moved) == 2 and all(m["moved"] and min(m["after"][2:]) > 0 for m in moved),
                    json.dumps(moved))
        return {"titles": [titles[i] for i in chosen[:2]], "before": before, "after": after}

    def check_member_list(self, swept):
        """Opening the list must leave the same live documents above the canvas."""
        def documents():
            script = """ObjC.import('CoreGraphics')
                JSON.stringify(ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(17,0)))
                    .filter(w => w.kCGWindowLayer === 0)
                    .map(w => [w.kCGWindowOwnerName,w.kCGWindowNumber,w.kCGWindowBounds]))"""
            code, text = self.guest("osascript -l JavaScript -e " + shlex.quote(script))
            if code:
                return []
            rows = json.loads(text)
            # The canvas is the largest normal-level RichDesktop window.
            canvas = max((r for r in rows if r[0] == RD),
                         key=lambda r: r[2]["Width"] * r[2]["Height"], default=None)
            if not canvas:
                return []
            return [(number, tuple(box[k] for k in ("X", "Y", "Width", "Height")))
                    for app, number, box in rows[:rows.index(canvas)] if app != RD]

        expected = sorted(r for k, r in swept["after"].items() if k[1] in swept["titles"])
        before = documents()
        if not self.press(RD, "In this view  ⌄"):
            self.record("Open the member list over the live pair", False)
            return
        self.shot("14-members-open")
        opened = "title='In This View'" in self.tree("14-members-open")
        during = documents()
        self.key(53)
        tree = self.tree("14-members-closed")
        closed = "In this view  ⌄" in tree and "title='In This View'" not in tree
        after = documents()
        self.record("The same live pair stays above the canvas while the member list opens and closes",
                    opened and closed and len(expected) == 2 and sorted(r for _, r in before) == expected
                    and before == during == after,
                    json.dumps(dict(before=before, during=during, after=after, opened=opened, closed=closed)))


    def back_on_canvas(self, label, swept, waits=(1, 5)):
        for n, wait in enumerate(waits):
            time.sleep(wait if n == 0 else wait - waits[n - 1])
            self.shot(f"{label}-{wait}s")
        now = self.frames()
        restored = all(now.get(k) == v for k, v in self.home.items() if k[1] in swept["titles"])
        canvas = "Show Live Windows" in self.tree(f"{label}-returned")
        needs = self.ocr(f"{label}-{waits[0]}s", "Needs you") or self.ocr(f"{label}-{waits[-1]}s", "Needs you")
        self.record(f"{label}: back on the canvas with the windows where they were", restored and canvas,
                    json.dumps({"restored": restored, "canvas command present": canvas}))
        self.record(f"{label}: no member the user just worked in shows Needs you", not needs)

    def walk(self):
        windows = self.fixture(False)
        self.open_desktop()
        self.grant("02b-access")
        boxes = []
        for attempt in (1, 2, 3):
            boxes = self.picker(attempt, windows)
            if attempt < 3:
                self.press(RD, "Cancel")
                time.sleep(3)
        self.press(RD, "Create Workspace")
        time.sleep(4)
        self.shot("04-canvas")
        self.tree("04-canvas")
        ws = self.workspace()
        self.record("the new workspace is saved with the windows the sheet listed", ws is not None and len(ws["windows"]) == len(boxes),
                    json.dumps([w["label"] for w in ws["windows"]]) if ws else "no workspace in the store")
        if not ws:
            return
        titles = list(self.labels(ws).values())
        pair_a = [t for t in titles if t in ("Notes.txt", "Draft.txt")]
        if len(pair_a) < 2:
            pair_a = titles[:2]
        pair_b = [t for t in titles if t not in pair_a][:2] or titles[-2:]
        # sweep, input, Esc in the app, then a backdrop click and Esc
        swept = self.sweep(pair_a, "10-sweep-a")
        if swept:
            first = next((k for k in swept["after"] if k[1] == pair_a[0]), None)
            if first:
                x, y, w, h = swept["after"][first]
                self.click(round(x + w / 2), round(y + h * 0.6), app=first[0], asis=True)
                time.sleep(1)
                self.keystroke(" typed in focus")
                time.sleep(1)
                # The window's title gains "Edited" once typed in, so every window's text is read.
                _, text = self.osa(f'tell application "System Events" to tell process "{first[0]}" to get value of text area 1 of scroll area 1 of every window')
                # TextEdit capitalizes a sentence's first word, so the typed words are matched without case.
                self.record("a click in a live window and typing reach that window", "typed in focus" in text.lower(), text[:200])
                self.shot("11-typed")
            self.key(53)
            time.sleep(2)
            self.shot("12-esc-in-app")
            stays = all(self.frames().get(k) == swept["after"][k] for k in swept["after"] if k[1] in swept["titles"])
            self.record("Esc while the live window has the keyboard leaves the view in place", stays)
            surface = self.backdrop()
            # A fitted document can now cover either edge. Click actual
            # background below the toolbar so Escape belongs to RichDesktop.
            members = [r for k, r in swept["after"].items() if k[1] in swept["titles"]]
            point = exposed_point(members + [surface], len(members)) if surface else None
            if not point or self.click(*point)[0] != 0:
                self.record("Reach exposed focus background before Escape", False)
                return
            time.sleep(1)
            self.key(53)
            self.back_on_canvas("13-esc-out", swept)
        # Back
        swept = self.sweep(pair_a, "14-sweep-a-again")
        if swept:
            self.check_member_list(swept)
            self.press(RD, "Back")
            self.back_on_canvas("15-back", swept)
        # the menu's Step Out, with a different pair
        swept = self.sweep(pair_b, "16-sweep-b")
        if swept:
            self.status_menu("Step Out", "17-menu")
            self.back_on_canvas("18-menu-step-out", swept)
        # the shortcut, recorded as seen
        swept = self.sweep(pair_b, "19-sweep-b-again")
        if swept:
            self.key(126, "control down, option down")
            time.sleep(3)
            self.shot("19b-shortcut")
            out = all(self.frames().get(k) == v for k, v in swept["before"].items() if k[1] in swept["titles"])
            self.record("Control-Option-Up steps out of a focus (known unreliable in the guest: a note, not a finding)", out)
            if not out:
                self.status_menu("Step Out")
                time.sleep(2)
        # save, Desktop, move, reopen, step out
        swept = self.sweep(pair_a, "20-sweep-a-save")
        if swept:
            self.saved_view(swept)
        # Arrange, Group, Done; Arrange, Ungroup, Done
        self.arrange()
        self.status_menu("Settings…")
        time.sleep(1)
        self.shot("38-settings")
        self.tree("38-settings")
        self.key(53)  # Settings is a popup. Escape dismisses it.

    def saved_view(self, swept):
        self.status_menu("Save This View…")
        time.sleep(2)
        self.shot("21-save-sheet")
        self.tree("21-save-sheet")
        self.save_framing()
        ws = self.workspace()
        views = ws.get("savedViews", []) if ws else []
        self.record("Save This View writes a saved view", bool(views), json.dumps([v.get("name") for v in views]))
        self.status_menu("Desktop")
        self.shot("22-desktop")
        saved = swept["after"]
        titles = swept["titles"]
        keys = [k for k in saved if k[1] in titles]
        before_move = self.frames()
        move_codes = {}
        for n, k in enumerate(keys):
            x, y = 500 + n * 80, 520 + n * 60
            move_codes[k], _ = self.osa(
                f'tell application "System Events" to tell process "{k[0]}" to set position of window "{k[1]}" to {{{x}, {y}}}'
            )
        time.sleep(1)
        self.shot("23-moved")
        moved = self.frames()
        verified_move = bool(keys) and len(keys) == len(titles) and {k[1] for k in keys} == set(titles) and all(
            move_codes[k] == 0 and k in before_move and k in moved
            and moved[k][:2] != before_move[k][:2] and moved[k][:2] != saved[k][:2]
            for k in keys
        )
        self.status_menu("Saved Views")
        time.sleep(1)
        self.shot("24-saved-views")
        catalog = self.tree("24-saved-views")
        # This fresh guest has one entry. Return opens the highlighted row.
        opened = len(views) == 1 and views[0]["name"] in catalog and self.key(36)[0] == 0
        time.sleep(5)
        self.shot("25-reopened")
        now = self.frames() if verified_move and opened else {}
        back = verified_move and opened and all(now.get(k) == saved[k] for k in keys)
        windows = {"|".join(k): {"move_exit": move_codes[k], "saved": saved[k], "before_move": before_move.get(k),
                                  "moved": moved.get(k), "reopened": now.get(k)} for k in keys}
        self.record("Return in Saved Views puts the saved windows back where the view had them", back,
                    json.dumps({"verified_move": verified_move, "open_pressed": opened, "windows": windows}))
        self.status_menu("Step Out")
        time.sleep(2)
        self.shot("26-out-of-saved")
        self.record("Step Out from a reopened saved view returns to its workspace's canvas",
                    back and "Show Live Windows" in self.tree("26-out-of-saved"))

    def arrange(self):
        if not self.press(RD, "Arrange"):
            self.record("Arrange is on the canvas bar", False)
            return
        time.sleep(2)
        self.shot("30-arrange")
        items, rects, titles = self.layout(1)
        if not items or len(items) < 2:
            self.record("Arrange: two members to group", False)
            return
        picks = [i for i, t in enumerate(titles) if t in ("Notes.txt", "Draft.txt")][:2] or [0, 1]
        for i in picks:
            p = exposed_point(rects, i)
            if p:
                self.click(*p)
                time.sleep(1)
        self.shot("31-two-selected")
        self.press(RD, "Group")
        time.sleep(2)
        self.shot("32-group-name")
        self.tree("32-group-name")
        self.press(RD, "OK")
        time.sleep(2)
        self.press(RD, "Done")
        time.sleep(2)
        self.shot("33-grouped")
        ws = self.workspace()
        groups = [i for i in items_of(ws) if i[0] == "group"] if ws else []
        self.record("Arrange -> Group -> Done saves a named group of the two windows", len(groups) == 1,
                    json.dumps([(g[3], len(g[4])) for g in groups]))
        if not groups:
            return
        self.press(RD, "Arrange")
        time.sleep(2)
        items, rects, titles = self.layout(1)
        index = next(i for i, it in enumerate(items) if it[0] == "group")
        g = rects[index]
        self.click(round(g[0] + 12), round(g[1] - 8))  # the group's name sits on its top edge
        time.sleep(1)
        self.shot("34-group-selected")
        self.tree("34-group-selected")
        ungrouped = self.press(RD, "Ungroup")
        time.sleep(2)
        self.press(RD, "Done")
        time.sleep(2)
        self.shot("35-ungrouped")
        ws = self.workspace()
        left = [i for i in items_of(ws) if i[0] == "group"] if ws else ["?"]
        self.record("Arrange -> the group -> Ungroup -> Done leaves no group", ungrouped and not left)

    def laptop(self):
        windows = self.fixture(True)
        self.open_desktop()
        self.grant("02b-access")
        self.picker(1, windows)
        self.press(RD, "Create Workspace")
        time.sleep(4)
        self.shot("04-canvas")
        ws = self.workspace()
        if not ws:
            self.record("the laptop workspace is saved", False)
            return
        titles = list(self.labels(ws).values())
        items, rects, all_titles = self.layout(0.72)
        before = self.frames()
        xs = [r[0] for r in rects] + [r[0] + r[2] for r in rects]
        ys = [r[1] for r in rects] + [r[1] + r[3] for r in rects]
        start, end = (round(min(xs) - 10), round(min(ys) - 10)), (round(max(xs) + 10), round(max(ys) + 10))
        self.pointer(f"{start[0]},{start[1]}", f"{(start[0] + end[0]) // 2},{(start[1] + end[1]) // 2}", f"{end[0]},{end[1]}")
        time.sleep(5)
        self.shot("05-focus")
        self.tree("05-focus")
        after = self.frames()
        sized = {"|".join(k): [before.get(k), after.get(k)] for k in after if k[1] in titles}
        same = all(v[0] and v[1] and v[0][2:] == v[1][2:] for v in sized.values())
        self.record("1280 x 800: every swept window keeps its own size", same and len(sized) == len(titles), json.dumps(sized))
        panels = self.osa('tell application "System Events" to tell process "RichDesktop" to get {position, size} of every window')[1]
        (self.out / "05-panels.txt").write_text(panels + "\n")
        chat = next((v[1] for k, v in sized.items() if k.startswith(TA)), None)
        self.record("1280 x 800: the RichOS chat is live at 1024 x 700 with its bottom on the screen",
                    bool(chat) and chat[2:] == (1024.0, 700.0) and chat[1] + chat[3] <= 800, json.dumps(chat))
        self.status_menu(None, "06-menu")
        self.status_menu("Step Out")
        time.sleep(2)
        self.shot("07-stepped-out")
        now = self.frames()
        restored = all(now.get(k) == before.get(k) for k in before if k[1] in titles)
        self.record("1280 x 800: RichDesktop -> Step Out returns every window to where it was", restored)

    def save_view_copy(self):
        """Check the drawn sheet copy in both appearances. AX also exposes clipped text."""
        code, detail = run([HERE / "guest.sh", self.vm, "--push", HERE / "tcc-grant.py",
                            "/Users/admin/tcc-grant.py"], 60)
        if code:
            self.record("Install guest permission helper", False, detail)
            return
        self.grant_ahead()
        self.fixture(False)
        self.open_desktop()
        if not self.status_menu("New Workspace…") or not self.press(RD, "Create Workspace"):
            self.record("Create a workspace for the Save This View sheet", False)
            return
        time.sleep(4)
        _, rects, titles = self.layout(0.72)
        point = exposed_point(rects, titles.index("Notes.txt")) if titles and "Notes.txt" in titles else None
        if point is None or self.click(*point)[0]:
            self.record("Focus the Notes.txt tile for a one-window saved view", False)
            return
        time.sleep(3)
        for dark in (False, True):
            theme = "dark" if dark else "light"
            self.appearance(dark)
            if not self.status_menu("Save This View…"):
                self.record(f"{theme}: open the Save This View sheet", False)
                continue
            name = f"{theme}-save-view-copy"
            self.shot(name)
            self.tree(name)
            self.record(f"{theme}: the front-to-back row stays readable",
                        self.ocr(name, r"1[.]\s*Notes[.]txt"))
            self.record(f"{theme}: the Save This View note starts on screen",
                        self.ocr(name, "Unchecked windows stay open"))
            self.record(f"{theme}: the Save This View note is readable to the end",
                        self.ocr(name, "for that visit"))
            self.press(RD, "Cancel")

    # ------------------------------------------------------------ --fixes (the five fixed looks)
    def appearance(self, dark):
        self.osa('tell application "System Events" to tell appearance preferences to set dark mode to ' + ("true" if dark else "false"))
        time.sleep(2)

    def grant_ahead(self):
        rd = APPG + "/Contents/Applications/RichDesktop.app"
        code, text = self.guest(f'python3 /Users/admin/tcc-grant.py "{rd}" --service Accessibility --service ScreenCapture')
        self.record("RichDesktop is given Accessibility and Screen Recording before it opens (tcc-grant.py)", code == 0, text[-300:])

    def hint_frame(self):
        code, text = self.osa('tell application "System Events" to tell process "RichDesktop" to get {name, position, size} of every window')
        return text

    def fixes(self, laptop):
        code, text = run([HERE / "guest.sh", self.vm, "--push", HERE / "tcc-grant.py", "/Users/admin/tcc-grant.py"], 60)
        self.record("tcc-grant.py is in the guest", code == 0, text[-200:])
        self.grant_ahead()
        windows = self.fixture(laptop)
        for dark in (False, True):
            t = "dark" if dark else "light"
            self.appearance(dark)
            self.guest("defaults delete app.richos.richdesktop WheelHintSeen 2>/dev/null; echo reset")
            # A quiet start: RichDesktop opened and left alone before the first Overview.
            self.open_desktop_as(t)
            time.sleep(8)
            self.status_menu("Overview")
            self.shot(f"{t}-10-first-overview-at-once")
            time.sleep(2)
            self.shot(f"{t}-11-first-overview-2s")
            self.tree(f"{t}-11-first-overview-2s")
            (self.out / f"{t}-11-windows.txt").write_text(self.hint_frame() + "\n")
            self.record(f"{t}: the first Overview shows the wheel hint", self.ocr(f"{t}-11-first-overview-2s", "Roll the mouse wheel"))
            # The status menu can still be open after its item was chosen (the guest's menu tracking);
            # Esc then closes the menu only.
            if self.ocr(f"{t}-11-first-overview-2s", "Quit RichDesktop"):
                self.key(53)
                time.sleep(1)
            # New Workspace while the hint is up: the notice and the hint together. The Overview's own
            # New Workspace button, else the menu's item.
            if not self.press(RD, "New Workspace"):
                self.status_menu("New Workspace…")
            time.sleep(3)
            self.shot(f"{t}-12-picker")
            self.press(RD, "Create Workspace")
            time.sleep(1.5)
            self.shot(f"{t}-13-notice-with-hint")
            (self.out / f"{t}-13-windows.txt").write_text(self.hint_frame() + "\n")
            self.record(f"{t}: the 'is a workspace now' notice is drawn", self.ocr(f"{t}-13-notice-with-hint", "is a workspace now"))
            self.status_menu("Settings…")
            time.sleep(2)
            self.shot(f"{t}-14-settings-over-hint")
            (self.out / f"{t}-14-windows.txt").write_text(self.hint_frame() + "\n")
            self.key(53)
            time.sleep(6)
            self.shot(f"{t}-15-canvas")
            canvas = self.tree(f"{t}-15-canvas")
            ready = "RichDesktop Settings" not in canvas and "Show Live Windows" in canvas
            self.record(f"{t}: Escape closes Settings and exposes the canvas", ready)
            if not ready:
                return
            ws = self.workspace()
            titles = list(self.labels(ws).values()) if ws else []
            pair = [x for x in titles if x in ("Notes.txt", "Draft.txt")]
            if len(pair) < 2:
                pair = titles[:2]
            swept = self.sweep(pair, f"{t}-16-sweep") if len(pair) == 2 else None
            if swept:
                self.status_menu("Save This View…")
                time.sleep(2)
                self.save_framing()
                self.status_menu("Step Out")
                time.sleep(3)
            self.status_menu("Desktop")
            time.sleep(2)
            self.status_menu("Saved Views")
            time.sleep(1.5)
            self.shot(f"{t}-20-saved-views-empty-field")
            self.tree(f"{t}-20-saved-views-empty-field")
            self.keystroke("Note")
            time.sleep(1)
            self.shot(f"{t}-21-saved-views-typed")
            self.key(53)
            time.sleep(1.5)
            # The panels give way to a front window that covers where they go, so the windows are first
            # moved clear of the bottom strip, as on a desktop where the Dock has room.
            if laptop:
                self.set_frame(TA, 20, 40, 1024, 560)
                self.set_frame("RichFiles", 520, 60, 720, 420)
                self.set_frame("TextEdit", 700, 200, 560, 400)
            else:
                self.set_frame(TA, 300, 60, 1024, 700)
                self.set_frame("RichFiles", 940, 340, 720, 420)
            time.sleep(1)
            self.shot(f"{t}-29-dock-showing-windows-clear")
            # Dock hiding turned on while RichDesktop runs, the way System Settings' switch does it.
            self.osa('tell application "System Events" to tell dock preferences to set autohide to true')
            time.sleep(4)
            self.shot(f"{t}-30-dock-hidden")
            (self.out / f"{t}-30-windows.txt").write_text(self.hint_frame() + "\n")
            w, h = (1280, 800) if laptop else (1680, 1050)
            self.pointer(f"{w // 2},{h - 200}", f"{w // 2},{h - 1}", "--hover")
            time.sleep(2)
            self.shot(f"{t}-31-dock-revealed")
            (self.out / f"{t}-31-windows.txt").write_text(self.hint_frame() + "\n")
            self.pointer(f"{w // 2},{h // 3}", "--hover")
            time.sleep(4)
            self.shot(f"{t}-32-dock-hidden-again")
            (self.out / f"{t}-32-windows.txt").write_text(self.hint_frame() + "\n")
            self.osa('tell application "System Events" to tell dock preferences to set autohide to false')
            time.sleep(4)
            self.shot(f"{t}-33-dock-back")
            self.record(f"{t}: RichDesktop is quit from its own menu and its process is gone", self.quit())

    # ------------------------------------------------------------ --arrange (Arrange moves, Undo, a full Dock)
    def tile_grips(self, name, wanted):
        """{title: (x, y)}: for each title, the first OCR word that starts with its word, and a point
        `offset` points below (+) or above (-) that word's center: on the tile, clear of its name."""
        sys.path.insert(0, str(HERE.parent / "qa" / "lib"))
        import qaocr
        found = {}
        for word in qaocr.words(str(self.out / f"{name}.png")):
            for title, (start, offset) in wanted.items():
                if title not in found and word["text"].startswith(start):
                    found[title] = (word["l"] + word["w"] // 2, word["t"] + word["h"] // 2 + offset)
        return found

    def undo_enabled(self):
        found = self.nodes(RD, "--title", "Undo", "--role", "AXButton")
        return bool(found) and found[0].get("enabled") is not False

    def menu_bar_controls(self):
        """The accessibility labels of RichDesktop's own status items (DesktopPanels' menu bar controls)."""
        # The status items: System Events gives this agent process no "menu bar 2" in the guest and
        # ax.sh's tree does not reach them, so this reads what it can and the picture is the record.
        return [n.get("desc") or n.get("title") for n in self.nodes(RD, "--role", "AXMenuBarItem", "--in", "menubar")
                if (n.get("desc") or n.get("title")) and n["y"] < 25]

    def dock_row_controls(self):
        return [n.get("desc") for n in self.nodes(RD, "--role", "AXButton")
                if n.get("desc") in ("Overview", "Desktop", "Back", "Forward", "Saved Views") and n["y"] > 700]

    def arrange_moves(self):
        """Arrange: three moves with the real pointer, each tile following the pointer (the
        picture's tile edges before and after, beside the drag); Undo three times steps back
        through them one at a time and is then unavailable; a move kept with Done is saved with
        the drag's offset at the canvas scale. Then the Dock: no room beside it puts the controls
        in the menu bar, room beside a small Dock brings them beside it, and a full Dock again
        sends them back."""
        from PIL import Image, ImageChops
        code, text = run([HERE / "guest.sh", self.vm, "--push", HERE / "tcc-grant.py", "/Users/admin/tcc-grant.py"], 60)
        self.record("tcc-grant.py is in the guest", code == 0, text[-200:])
        self.grant_ahead()
        self.fixture(False)
        self.open_desktop_as("arrange")
        time.sleep(4)
        if not self.press(RD, "New Workspace"):
            self.status_menu("New Workspace…")
        time.sleep(3)
        self.press(RD, "Create Workspace")
        time.sleep(6)
        self.shot("50-canvas")
        self.appearance(True)  # the canvas names, light and dark
        self.shot("50b-canvas-dark")
        self.appearance(False)
        if not self.press(RD, "Arrange"):
            self.record("Arrange is on the canvas bar", False)
            return
        time.sleep(2)
        self.shot("51-arrange")
        self.tree("51-arrange")
        self.record("Undo is unavailable before any change", not self.undo_enabled())
        # Rounds 113-114: Arrange keeps the canvas where it was ("the canvas stays still while you work"),
        # so a fresh canvas's fit (cap 0.72) still places the tiles.
        items, rects, titles = self.layout(0.72)
        if not items or len(items) < 3:
            self.record("Arrange: three members on the canvas", False, json.dumps(titles))
            return
        ws0 = self.workspace()
        frames0 = {i[1]: i[2] for i in items_of(ws0)}

        def picture(name):
            self.shot(name)
            with Image.open(self.out / f"{name}.png") as image:
                return image.convert("RGB")

        from PIL import ImageFilter

        def same(a, b):
            # Tiles in the same places: the canvas below the bar and its hint, with thin lines (a
            # selection outline the move left and Undo clears) eroded away; a tile out of place
            # leaves a whole edge and face behind.
            area = (0, 95, a.width, 900)
            diff = ImageChops.difference(a.crop(area), b.crop(area)).convert("L").point(lambda v: 255 if v > 24 else 0)
            return diff.filter(ImageFilter.MinFilter(5)).getbbox() is None

        frames = [picture("52-before-moves")]
        # Where to take hold of each tile comes from the picture itself: the tile's name as drawn
        # (its "behind" tag, or the name under the icon), a point on the tile beside it that nothing
        # covers. The layout math above places tiles for sweeps; a drag must land on the tile drawn.
        grips = self.tile_grips("52-before-moves", {"Draft.txt": ("Draft.txt", -60), "Notes.txt": ("Notes.txt", -60),
                                                    "Calculator": ("Calculator", 45)})
        self.record("the three tiles to drag are found by their names on the canvas", len(grips) == 3, json.dumps(grips))
        if len(grips) < 3:
            return
        moves = []
        order = [titles.index(t) for t in ("Draft.txt", "Notes.txt", "Calculator") if t in titles]
        if len(order) < 3:
            self.record("Arrange: Draft.txt, Notes.txt and Calculator are members", False, json.dumps(titles))
            return
        for n, (index, (dx, dy)) in enumerate(zip(order, [(-90, 60), (70, -50), (40, 70)]), start=1):
            p = grips[titles[index]]
            end = (p[0] + dx, p[1] + dy)
            self.pointer(f"{p[0]},{p[1]}", f"{(p[0] + end[0]) // 2},{(p[1] + end[1]) // 2}", f"{end[0]},{end[1]}")
            time.sleep(1.5)
            after = picture(f"53-move-{n}")
            changed = ImageChops.difference(frames[-1], after).convert("L").point(lambda v: 255 if v > 24 else 0).getbbox()
            moves.append({"title": titles[index], "id": items[index][1], "from": p, "to": end, "changed_box": changed})
            self.record(f"Arrange move {n}: dragging {titles[index]} by ({dx}, {dy}) changes the canvas", changed is not None, json.dumps(moves[-1]))
            frames.append(after)
        self.record("Undo is available after three moves", self.undo_enabled())
        for n in (1, 2, 3):
            self.press(RD, "Undo")
            time.sleep(1.5)
            back = picture(f"54-undo-{n}")
            target = frames[3 - n]
            self.record(f"Undo {n} puts the canvas back as it was before move {4 - n}", same(back, target),
                        "a difference remains" if not same(back, target) else "")
        self.record("after three Undos, Undo is unavailable again", not self.undo_enabled())
        # One move kept with Done: saved with the drag's offset at the canvas scale.
        index = order[0]
        p = grips[titles[index]]
        dx, dy = (-90, 60)
        end = (p[0] + dx, p[1] + dy)
        self.pointer(f"{p[0]},{p[1]}", f"{(p[0] + end[0]) // 2},{(p[1] + end[1]) // 2}", f"{end[0]},{end[1]}")
        time.sleep(1.5)
        self.shot("55-kept-move")
        self.press(RD, "Done")
        time.sleep(3)
        self.shot("56-after-done")
        ws1 = self.workspace()
        frames1 = {i[1]: i[2] for i in items_of(ws1)} if ws1 else {}
        scale = rects[index][2] / items[index][2][2]
        moved = items[index][1]
        before, after = frames0.get(moved), frames1.get(moved)
        offset = (round((after[0] - before[0]) * scale), round((after[1] - before[1]) * scale)) if before and after else None
        others = [k for k in frames0 if k != moved and frames1.get(k) != frames0[k]]
        ok = offset is not None and abs(offset[0] - dx) <= 6 and abs(offset[1] - dy) <= 6 and not others
        self.record(f"Done saves {titles[index]} moved by the pointer's offset and nothing else moved", ok,
                    json.dumps({"pointer": [dx, dy], "saved_offset_on_canvas": offset, "scale": round(scale, 4), "others_moved": others}))
        # The Dock: this guest's Dock fills the 1680-point width, so there is no room beside it; a small
        # Dock (tile size 32) leaves room; then back to the guest's own Dock (tile size 64).
        self.status_menu("Desktop")
        time.sleep(2)
        states = {}
        for n, (name, size) in enumerate((("full", None), ("room", 32), ("full-again", 64))):
            if size:
                self.guest(f"defaults write com.apple.dock tilesize -int {size} && killall Dock")
                time.sleep(6)
                self.status_menu("Desktop")
                time.sleep(3)
            self.shot(f"6{n}-dock-{name}")
            self.tree(f"6{n}-dock-{name}")
            states[name] = {"dock_row": self.dock_row_controls(), "menu_bar": self.menu_bar_controls()}

        self.record("with no room beside the Dock the controls are not beside it (the menu bar: 60-dock-full.png)",
                    not states["full"]["dock_row"], json.dumps(states["full"]))
        self.record("with room beside a small Dock the controls sit beside it (61-dock-room.png)",
                    len(states["room"]["dock_row"]) >= 3, json.dumps(states["room"]))
        self.record("with the Dock full again the controls leave its side (the menu bar: 62-dock-full-again.png)",
                    not states["full-again"]["dock_row"], json.dumps(states["full-again"]))

    def stage_companion(self, bundle):
        def push(source, target):
            require(run([HERE / "guest.sh", self.vm, "--push", source, target], 90))

        if bundle:
            target = "/Users/admin/RichDesktop.app"
            push(bundle, target)
        else:
            target = require(self.guest(f'echo "{APPG}/Contents/Applications/RichDesktop.app"'))
        app = shlex.quote(target)
        require(self.guest(f'codesign --verify --strict {app} && ! pgrep -x RichDesktop'))
        push(HERE / "tcc-grant.py", "/Users/admin/compact-grant.py")
        require(self.guest(f'python3 /Users/admin/compact-grant.py {app} --service Accessibility'))
        require(run([HERE / "mail-account.sh", self.vm], 240))
        return app

    def lock_compact_windows(self, before, tiles):
        """Use the signed guest's own lock screen and verify both transitions."""
        def locked():
            state = require(self.guest("ioreg -n Root -d1 -a | python3 -c 'import plistlib, sys; "
                                       "s = plistlib.loads(sys.stdin.buffer.read())[\"IOConsoleUsers\"]; "
                                       "print(any(u.get(\"CGSSessionScreenIsLocked\") for u in s))'"))
            return state == "True"

        def confirm(state):
            deadline = time.monotonic() + 20
            while locked() != state:
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"guest lock state never reached {state}")
                time.sleep(0.2)

        if len(before) != 3 or locked():
            raise RuntimeError("expected three compact windows on the unlocked guest")
        require(self.osa('tell application "System Events" to keystroke "q" using {control down, command down}'))
        confirm(True)
        self.shot("locked")
        during = tiles()
        self.record("all three compact records preserved during lock", during == before)
        if not locked():
            raise RuntimeError("guest unlocked unexpectedly")
        require(self.osa('tell application "System Events" to keystroke "admin"', 'delay 0.5',
                         'tell application "System Events" to key code 36'))
        confirm(False)
        self.shot("unlocked")
        after = tiles()
        self.record("same three compact windows after unlock", after == before)
        return after == before

    def restart_compact_windows(self, app, before, tiles):
        """Exercise the replacement helper with the suite's old process already gone."""
        previous = int(require(self.guest("pgrep -x RichDesktop")))
        if len(before) != 3 or not self.quit():
            raise RuntimeError("expected three compact windows and a clean companion exit")
        # launchd is the normal parent of the helper after the old process exits.
        version = require(self.guest(f"plutil -extract RichOSSuiteVersion raw {app}/Contents/Info.plist"))
        require(self.osa('tell application "System Events" to set frontmost of process "Finder" to true'))
        require(self.guest(f"launchctl submit -l app.richos.testvm.reopen -- "
                           f"{app}/Contents/MacOS/RichDesktop --reopen-updated {previous} {shlex.quote(version)}"))
        deadline = time.monotonic() + 20
        wanted = {frame for _, frame in before.values()}
        # Only count on-screen panels. AX can also list hidden windows.
        query = ('ObjC.import("CoreGraphics"); '
                 'var rows = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(17, 0))); '
                 'JSON.stringify(rows.filter(r => r.kCGWindowOwnerName === "RichDesktop").map(r => r.kCGWindowBounds))')
        removed = False
        while True:
            code, text = self.guest("grep updateRestart ~/Library/Logs/RichOS/richdesktop-timing.jsonl")
            if code == 0 and any(json.loads(line).get("outcome") == "complete" for line in text.splitlines()):
                if not removed:
                    # A submitted job is kept alive: launchd would run the exited helper again every
                    # 10 s and reopen RichDesktop mid-sweep. The real update runs the helper once.
                    require(self.guest("launchctl remove app.richos.testvm.reopen"))
                    removed = True
                panels = json.loads(require(self.guest("osascript -l JavaScript -e " + shlex.quote(query))))
                visible = {(r["X"], r["Y"], r["Width"], r["Height"]) for r in panels}
                if wanted <= visible:
                    break
            if time.monotonic() >= deadline:
                self.shot("restart-missing")
                raise RuntimeError("update did not restore all compact icons automatically")
            time.sleep(0.2)
        self.record("same icons after automatic update restart", tiles() == before)
        self.record("quiet restart leaves Finder active",
                    require(self.osa('tell application "System Events" to return name of first process whose frontmost is true')) == "Finder")
        self.shot("restart")

    def compact_sweep(self, bundle, *, lock=False, update=False):
        """Open three compact windows with real gestures in a 1920 x 1080 guest."""
        app = self.stage_companion(bundle)
        require(run([HERE / "guest.sh", self.vm, "--push", HERE / "hid-key.py", "/Users/admin/key.py"], 90))
        require(self.guest(f"open -a {app} && open -a Calendar && open -a Notes"))
        for owner, button in (("Calendar", "Continue"), ("Notes", "Continue"), ("Notes", "Cancel")):
            if self.nodes(owner, "--title", button, "--role", "AXButton"):
                require(run([HERE / "ax.sh", self.vm, "click", "--app", owner, "--title", button,
                             "--role", "AXButton"], 90))

        def shortcut(key):
            require(self.guest(f"python3 /Users/admin/key.py {key} --ctrl --opt"))

        def drag(x, y, end_x, end_y):
            require(self.pointer(f"{x},{y}", f"{end_x},{end_y}", "--step", "13", "--rest", "0.35"))

        def records():
            return json.loads(require(self.guest('cat "$HOME/Library/Application Support/RichDesktop/Compact Windows.json"')))

        def tiles():
            return {row["bundle"]: (row["identity"], tuple(map(int, rect(row["frame"])))) for row in records()}

        shortcut(2)
        original_sizes = {}
        for name, bundle_id, left, top, width, height in (
            ("Calendar", "com.apple.iCal", 1300, 540, 265, 245),
            ("Mail", "com.apple.mail", 1330, 220, 380, 290),
            ("Notes", "com.apple.Notes", 1600, 610, 166, 175),
        ):
            require(self.osa(f'tell application "System Events" to tell process "{name}" to set frontmost to true'))
            require(self.set_frame(name, 120, 120, 960, 610))
            x, y, w, h = map(int, next(frame for (owner, _), frame in self.frames().items() if owner == name))
            original_sizes[name] = (bundle_id, (w, h))
            shortcut(15)
            drag(x+w-2, y+h//2, x+139, y+h//2)
            _, (x, y, w, h) = tiles()[bundle_id]
            drag(x+w//2, y+h-2, x+w//2, y+height-2)
            _, (x, y, w, h) = tiles()[bundle_id]
            drag(x+w-2, y+h//2, x+width-2, y+h//2)
            _, (x, y, w, h) = tiles()[bundle_id]
            drag(x+w//2, y+h//2, left+w//2, top+h//2)

        before = tiles()
        self.shot("compact")
        if update:
            self.restart_compact_windows(app, before, tiles)
        elif lock:
            if not self.lock_compact_windows(before, tiles):
                return
        else:
            # A window may shift behind its icon without coming back on screen.
            # Change only its vertical position, leaving the stored frame stale.
            def mail_origin():
                state = require(self.osa('tell application "System Events" to tell process "Mail" '
                                         'to return position of window 1'))
                return tuple(map(int, state.split(", ")))

            left, top = mail_origin()
            require(self.osa('tell application "System Events" to tell process "Mail" '
                             f'to set position of window 1 to {{{left}, {top - 30}}}'))
            self.record("Mail shifted along its parked edge", mail_origin() == (left, top - 30))
        shortcut(1)
        drag(1260, 175, 1820, 840)
        deadline = time.monotonic() + 10
        while True:
            text = require(self.guest("cat ~/Library/Logs/RichOS/richdesktop-timing.jsonl"))
            rows = [json.loads(line) for line in text.splitlines()]
            if any(r["operation"] == "desktopHandoff" for r in rows) or time.monotonic() >= deadline:
                break
        (self.out / "sweep-timing.jsonl").write_text(text + "\n")
        if update:
            runs = sum(r["operation"] == "updateRestart" for r in rows)
            self.record("the update helper ran once, as in a real update", runs == 1, f"{runs} updateRestart rows")
        self.shot("working")
        delay = sweep_handoff_ms(rows)
        handoff = next((r for r in rows if r["operation"] == "desktopHandoff"), {})
        stages = {r["operation"]: r for r in rows if r["id"] == handoff.get("id")}
        start = stages.get("sweepFromParking", {})
        self.record("three compact windows placed directly from parking",
                    start.get("outcome") == "complete" and start["confirmed"] == start["total"] == 3,
                    f"Release to handoff {handoff.get('workerMS')} ms")
        reveal = stages.get("sweepReveal", {})
        self.record("moving edges presented for the same sweep",
                    reveal.get("outcome") == "complete" and reveal["confirmed"] == reveal["total"] == 3)
        self.record("three verified windows handed off within 50 ms of placement",
                    delay is not None and 0 <= delay <= 50, f"{delay} ms")
        self.record("Step Out", self.status_menu("Step Out"))
        self.shot("returned")
        self.record("same three compact identities and frames after Step Out", len(before) == 3 and tiles() == before)
        parked = {row["bundle"]: rect(row["observed"]) for row in records() if row.get("observed")}
        for name, (bundle_id, size) in original_sizes.items():
            state = require(self.osa(f'tell application "System Events" to tell process "{name}" to return '
                                     '{position of window 1, size of window 1, value of attribute "AXMinimized" of window 1}'))
            self.record(f"{name} parked at original size without minimizing",
                        parked_at_recorded_edge(state, size, parked.get(bundle_id)), state)

        if lock:
            # A real external move must still retire just the reopened window.
            require(self.set_frame("Mail", 120, 120))
            remaining = {key: value for key, value in before.items() if key != "com.apple.mail"}
            deadline = time.monotonic() + 8
            while tiles() != remaining and time.monotonic() < deadline:
                time.sleep(0.2)
            self.record("only reopened Mail loses its icon", len(remaining) == 2 and tiles() == remaining)
            text = require(self.guest("cat ~/Library/Logs/RichOS/richdesktop-timing.jsonl"))
            events = [json.loads(line) for line in text.splitlines()]
            self.record("RichDoctor source confirms the external move",
                        any(r.get("compactReason") == "appReopened" and r.get("confirmed") == 1 for r in events))

    def compact_recovery(self, bundle):
        """Model the state after a lost record. No guest preferences or records are deleted."""
        def mail():
            reply = require(self.osa('tell application "System Events" to tell process "Mail" to return '
                                     '{unix id, position of window 1, size of window 1, '
                                     'value of attribute "AXMinimized" of window 1}'))
            *numbers, minimized = reply.split(", ")
            return (*map(int, numbers), minimized == "true")

        app = self.stage_companion(bundle)
        require(self.guest("""python3 - <<'END'
import json, pathlib
p = pathlib.Path.home() / "Library/Application Support/RichDesktop/Compact Windows.json"
if p.exists() and any(r.get("bundle") == "com.apple.mail" for r in json.loads(p.read_text())):
    raise RuntimeError("Mail already has a saved record")
END"""))
        screen = 'ObjC.import("CoreGraphics"); JSON.stringify($.CGDisplayBounds($.CGMainDisplayID()).size)'
        size = json.loads(require(self.guest("osascript -l JavaScript -e " + shlex.quote(screen))))
        width, height = int(size["width"]), int(size["height"])
        require(self.set_frame("Mail", 120, 90, min(1000, width - 150), min(650, height - 130)))
        pid, _, _, w, h, _ = mail()
        require(self.set_frame("Mail", 1 - w, height - 1))
        before = mail()
        parked = before[0] == pid and before[1] + before[3] == 1 and before[2] >= height - 171 and not before[5]
        self.record("running Mail viewer at the parking origin without a record", parked, str(before))
        if not parked:
            return
        self.shot("41-mail-before")
        require(self.guest(f'open -a Finder && open -g -a {app} --args --suite-background'))
        icon = self.nodes("Dock", "--title", "Mail", "--role", "AXDockItem", "--in", "app")[0]
        require(self.click(round(icon["x"] + icon["w"]/2), round(icon["y"] + icon["h"]/2)))
        deadline = time.monotonic() + 12
        while True:
            current = mail()
            owner, x, y, cw, ch, minimized = current
            usable = (owner == pid and (cw, ch) == (w, h) and not minimized
                      and 0 <= x <= width - cw and 0 < y <= height - ch)
            if usable or time.monotonic() >= deadline:
                break
            time.sleep(.15)
        self.shot("42-mail-after")
        self.record("quiet start restores the same Mail viewer after one Dock click", usable, str(current))
        code, text = self.guest('grep runningWindow ~/Library/Logs/RichOS/richdesktop-timing.jsonl')
        rows = [json.loads(line) for line in text.splitlines()] if code == 0 else []
        self.record("verified recovery reached RichDoctor's timing source",
                    any(r.get("operation") == "desktopReopen" and r.get("compactReason") == "runningWindow"
                        and r.get("outcome") == "complete" and r.get("confirmed") == 1 for r in rows), text[-300:])

    def open_desktop_as(self, t):
        self.osa(f'tell application "System Events" to tell process "{TA}" to set frontmost to true',
                 f'tell application "System Events" to tell process "{TA}" to click menu item "Open RichDesktop" of menu "View" of menu bar item "View" of menu bar 1')
        for _ in range(15):
            time.sleep(1)
            code, pid = self.guest("pgrep -f 'RichDesktop[.]app/Contents/MacOS/RichDesktop'")
            if code == 0:
                break
        time.sleep(2)
        self.record(f"{t}: RichDesktop opens from RichOS's View menu", code == 0, f"pid {pid}")

    def quit(self):
        self.status_menu("Desktop")
        self.status_menu("Quit RichDesktop")
        time.sleep(3)
        for _ in range(10):
            code, reply = self.guest(
                "pgrep -f 'RichDesktop[.]app/Contents/MacOS/RichDesktop' >/dev/null; pgrep_exit=$?; "
                "if [ \"$pgrep_exit\" -eq 1 ]; then echo absent; else exit \"$pgrep_exit\"; fi"
            )
            if code == 0 and reply == "absent":
                return True
            time.sleep(1)
        if code:
            print(f"quit probe: guest exit {code}: {reply[-300:]}", flush=True)
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("vm")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--compact-update", type=Path, help="restore all icons via the update helper and sweep")
    parser.add_argument("--compact-lock", type=Path, help="lock and unlock the guest before the compact sweep")
    parser.add_argument("--compact-sweep", type=Path, help="sweep Mail, Calendar and Notes with a signed app")
    parser.add_argument("--compact-recovery", type=Path, help="only quiet-start Mail recovery with a signed app")
    parser.add_argument("--laptop", action="store_true", help="the 1280 x 800 primary fixture (TESTVM_DISPLAY=1280x800)")
    parser.add_argument("--fixes", action="store_true", help="only the five fixed looks, light then dark (with --laptop at 1280 x 800)")
    parser.add_argument("--save-view-copy", action="store_true", help="check the Save This View note in light and dark")
    parser.add_argument("--arrange", action="store_true", help="Arrange moves with the pointer, Undo through them, and a Dock with no room beside it")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    walk = Walk(args.vm, args.out)
    default = not any((args.save_view_copy, args.laptop, args.arrange, args.fixes, args.compact_recovery, args.compact_sweep, args.compact_lock, args.compact_update))
    gone = False
    try:
        if args.compact_update:
            walk.compact_sweep(args.compact_update, update=True)
        elif args.compact_lock:
            walk.compact_sweep(args.compact_lock, lock=True)
        elif args.compact_sweep:
            walk.compact_sweep(args.compact_sweep)
        elif args.save_view_copy:
            walk.save_view_copy()
        elif args.arrange:
            walk.arrange_moves()
        elif args.fixes:
            walk.fixes(args.laptop)
        elif not args.compact_recovery:
            (walk.laptop if args.laptop else walk.walk)()
    except Exception as error:  # recorded; the quit below still runs
        walk.record("walk step raised", False, repr(error)[:400])
    finally:
        if not args.save_view_copy and not args.compact_recovery:
            gone = walk.quit()
            walk.record("RichDesktop is quit from its own menu and its process is gone", gone)
            walk.shot("40-quit")
    if args.compact_recovery or (default and gone):
        try:
            walk.compact_recovery(args.compact_recovery)
        except Exception as error:
            walk.record("Mail recovery step raised", False, repr(error)[:400])
        finally:
            if walk.guest("pgrep -x RichDesktop")[0] == 0:
                walk.osa('tell application id "app.richos.richdesktop" to quit')
    failed = [c for c in walk.checks if not c["ok"]]
    print(f"{len(walk.checks) - len(failed)} of {len(walk.checks)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
