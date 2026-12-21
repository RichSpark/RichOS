#!/usr/bin/env python3
"""Round 162's tab strip on the real RichFiles: overflow, the wheel, the counts and dragging, light and dark.

Run it as the command of run-walk.py --no-app with a packaged standalone RichFiles zip:

  run-walk.py --no-app --home EMPTY_DIR --engine NONE --report REPORT.json -- \\
      richfiles-tab-strip-walk.py --standalone-zip RichFiles.zip --out DIR [--themes daybreak,sovereign]

The CEO's order of 2026-12-21: with many tabs the + disappeared off the strip's end, the last tab was
cut through its close button, the wheel did nothing and tabs could not be dragged into a new order.
On a muted, disposable guest the walk makes fixture folders named as his eight tabs and the round's six
more, opens RichFiles on the first and the other seven as tabs (Command-T, then the folder opened from
outside, which RichFiles shows in the active tab),
in a 1400 px window and then a 1000 px one (the round's Wide and Narrow), opens six more, turns the
wheel over the strip, presses the left count, then at 1400 px drags a tab two places to the right with
the real mouse (pointer-drag.sh), drags a tab one place left and lets go the moment it crosses the
neighbor's middle (no pause, the quick release of review rv-20261221T154553Z finding 2), and presses the
close button of a tab that is not selected. Before all that, in RichFiles' narrowest (720 px) window with
two and three long-named tabs, and four at 150% text (360 px each, also at 1000 px), the first selected, the
wheel notch by notch and the right count press by press bring every tab wholly into view, and back, with the
selected tab whole and + inside the window throughout (finding 1; a trackpad's precise deltas are not something
the guest's pointer tool can send, so BrowserTabStripTests covers the swipe). After every step it reads the strip back from the accessibility tree:
+ and the selected tab's close button inside the strip, before Workspaces; every tab drawn wholly in
the strip or not at all (whether a tab is drawn is read from the screenshot's pixels: SwiftUI keeps a tab
that is not drawn in the accessibility tree). It quits RichFiles, opens it again with "Restore tabs" on and checks the
dragged order came back. Each state is a screenshot (DIR/<theme>-<state>.png) to put beside the
round's design window. RichFiles is quit by its own Apple Event and the walk confirms the process is
gone. Nothing plays sound and nothing runs on this Mac's screen.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import shlex
import sys
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("round107", HERE / "richfiles-round107-walk.py")
previous = importlib.util.module_from_spec(spec)
spec.loader.exec_module(previous)
q = shlex.quote

ROOT = "/Users/admin/TabStrip"
# His eight tabs (docs/ceo-input/2026-12-21-richfiles-tab-strip) and the round's "Open 6 more tabs".
EIGHT = ["screen-recordings", "Desktop", "images", "video-files", "2026-12-12_2", "ab", "RichOS ideas", "gohighlevel"]
SIX = ["Downloads", "Q4 board pack", "Invoices 2026", "Client photos", "Contracts", "Podcast edits"]
# Two names long enough for the widest (240 px) tab at 100% text.
LONG = ["Quarterly board meeting materials 2026 final", "Client onboarding recordings and transcripts",
        "Supplier contracts and signed agreements archive", "Quarterly tax filings and accountant letters"]
WIDE, NARROW, MINIMUM, HEIGHT = 1400, 1000, 720, 820
LEFT, TOP = 40, 40


class TabStripWalk(previous.Walk):
    def checked(self, cmd, timeout=120):
        code, text = self.guest(cmd, timeout)
        if code:
            raise RuntimeError(f"guest command failed ({code}): {text[:300]}")
        return text.strip()

    def wait(self, predicate, label, seconds=15):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            found = predicate()
            if found:
                return found
            time.sleep(0.5)
        raise RuntimeError(f"timed out waiting for {label}")

    def build_fixture(self):
        lines = [f"rm -rf {q(ROOT)}", f"mkdir -p {q(ROOT)}"]
        for name in EIGHT + SIX + LONG:
            folder = f"{ROOT}/{name}"
            lines.append(f"mkdir -p {q(folder)} && printf 'fixture\\n' > {q(folder + '/notes.txt')}")
        self.checked(" && ".join(lines))
        count = self.checked(f"ls -1 {q(ROOT)} | wc -l")
        self.record("fixture: 18 tab folders", count == "18", count)

    def configure(self, theme):
        self.checked(
            f"defaults write {previous.BUNDLE} richfiles.theme -string {theme} && "
            f"defaults write {previous.BUNDLE} richfiles.windowsKeys -bool false && "
            f"defaults write {previous.BUNDLE} richfiles.restoreSession -bool true && "
            f"(defaults delete {previous.BUNDLE} richfiles.lastBrowserSession.v1 2>/dev/null; true) && "
            "osascript -e 'set volume with output muted'")
        assert self.checked("osascript -e 'output muted of (get volume settings)'") == "true"

    # -- the strip, read back ---------------------------------------------------------------
    def window(self):
        code, text = self.guest("osascript -e " + q(
            'tell application "System Events" to tell process "RichFiles" to '
            'get {position, size} of window 1'))
        values = [int(v) for v in text.replace(" ", "").split(",")] if code == 0 else []
        return dict(zip(("x", "y", "w", "h"), values)) if len(values) == 4 else None

    def window_title(self):
        code, text = self.guest("osascript -e " + q(
            'tell application "System Events" to tell process "RichFiles" to get name of window 1'))
        return text.strip() if code == 0 else None

    def size(self, width):
        self.guest("osascript -e " + q(
            f'tell application "System Events" to tell process "RichFiles" to set position of window 1 to {{{LEFT}, {TOP}}}')
            + " -e " + q(
            f'tell application "System Events" to tell process "RichFiles" to set size of window 1 to {{{width}, {HEIGHT}}}'))
        time.sleep(1.2)

    def row(self, labels):
        """The buttons with these labels in the tab strip's row (the sidebar has a Desktop and a Downloads too,
        so only the row counts), by label; the window is read once. A tab that is not drawn is not in the tree."""
        window = self.window()
        found = {}
        for label in labels:
            nodes = [n for n in self.nodes("--title", label, "--role", "AXButton")
                     if label in (n.get("title"), n.get("desc")) and window
                     and window["y"] + 28 <= n["y"] + n["h"] / 2 <= window["y"] + 80]
            if nodes:
                found[label] = min(nodes, key=lambda n: n["x"])
        return window, found

    def button(self, label):
        return self.row([label])[1].get(label)

    def strip(self, names, selected):
        """The strip as drawn: where + and Workspaces are, and for each tab its frame (None when not drawn)."""
        window, row = self.row(["Workspaces", "New Tab", *names, f"Close {selected} tab"])
        return (window, row.get("Workspaces"), row.get("New Tab"), {n: row.get(n) for n in names},
                {n: row.get(f"Close {n} tab") for n in names})

    def count(self, side):
        found = [n for n in self.nodes("--title", f"to the {side}", "--contains", "--role", "AXButton")
                 if f"to the {side}" in (n.get("desc") or n.get("title") or "")]
        return found[0] if found else None

    def judge(self, label, names, selected, shot):
        window, workspaces, plus, tabs, closes = self.strip(names, selected)
        if not (window and workspaces and plus):
            self.record(f"{label}: strip read back", False, f"window {window} Workspaces {workspaces} + {plus}")
            return None
        left, end = window["x"], workspaces["x"]
        self.record(f"{label}: + is inside the strip, before Workspaces",
                    plus["x"] >= left and plus["x"] + plus["w"] <= end + 1,
                    f"+ {plus['x']}..{plus['x'] + plus['w']}, Workspaces at {end}, window from {left}")
        sel, close = tabs.get(selected), closes.get(selected)
        whole = bool(sel and close) and sel["x"] >= left and close["x"] + close["w"] <= plus["x"] + 1
        self.record(f"{label}: the selected tab \"{selected}\" and its close button are wholly in view", whole,
                    f"tab {sel and (sel['x'], sel['w'])} close {close and (close['x'], close['w'])} + at {plus['x']}")
        # SwiftUI keeps a tab that is not drawn in the accessibility tree at its place, so whether a tab is
        # drawn is read from the screenshot: ink in its place between the two counts (the selected tab's
        # own place left out, as a held tab sits over others' places). A drawn tab must lie wholly inside.
        lcount, rcount = self.count("left"), self.count("right")
        lo = lcount["x"] + lcount["w"] if lcount else left
        hi = rcount["x"] if rcount else plus["x"]
        cut = []
        for name, t in tabs.items():
            if not t or name == selected:
                continue
            full = t["w"] + 30   # the name button, then the 18 px close button and the 12 px after it
            x0, x1 = max(t["x"], lo), min(t["x"] + full, hi)
            if sel and close:
                s0, s1 = sel["x"], close["x"] + close["w"] + 12
                if s0 <= x0 < s1:
                    x0 = s1
                if x0 < s0 < x1:
                    x1 = s0
            if x1 - x0 < 3:
                continue
            code, _ = previous.run([HERE.parent / "qa" / "frame.py", "extent", shot, x0, t["y"] + 4, x1,
                                    t["y"] + t["h"] - 4, "--tol", "40"])
            if code == 0 and not (t["x"] >= lo - 1 and t["x"] + full <= hi + 1):
                cut.append(f"{name} {t['x']}..{t['x'] + full} drawn in {x0}..{x1}")
        self.record(f"{label}: every tab drawn is drawn whole, between the counts", not cut,
                    f"strip {lo}..{hi}; cut: {cut}")
        return tabs

    def order(self, names):
        row = self.row(names)[1]
        return [n for n in sorted((n for n in names if n in row), key=lambda n: row[n]["x"])]

    def open_tab(self, name):
        """Command-T, then the folder opened from outside, which RichFiles shows in the active tab."""
        self.keystroke("t", previous.COMMAND)
        time.sleep(0.8)
        self.checked("open -a /Applications/RichFiles.app " + q(f"{ROOT}/{name}"))
        self.wait(lambda: self.button(f"Close {name} tab"), f"the {name} tab")
        time.sleep(0.6)

    def launch(self):
        self.checked("open -a /Applications/RichFiles.app " + q(f"{ROOT}/{EIGHT[0]}"))
        self.wait(lambda: self.window(), "the RichFiles window", 30)
        pid = self.guest(f"pgrep -x {previous.APP}")[1].strip()
        self.size(WIDE)
        return pid

    def capture(self, theme, state):
        time.sleep(1.0)   # the strip's motion eases out within half a second
        self.shot(f"{theme}-{state}")
        return self.out / f"{theme}-{state}.png"

    def look(self, theme, state, label, names, selected):
        return self.judge(label, names, selected, self.capture(theme, state))

    def hidden(self, side):
        """How many tabs the count on that side says are out of sight (0 when it says none)."""
        node = self.count(side)
        label = (node and (node.get("desc") or node.get("title"))) or ""
        return int(label.split()[2]) if label.startswith("Show the ") else 0

    def long_state(self, theme, state, names):
        """Each named tab: "whole" (ink in its place, wholly between the counts), "cut" or "hidden"."""
        shot = self.capture(theme, state)
        window, row = self.row(["New Tab", *names])
        left, right = self.hidden("left"), self.hidden("right")
        # At rest an overflowing strip always counts a hidden tab; a strip that fits has no counts drawn.
        overflow = bool(left or right)
        lcount, rcount, plus = self.count("left"), self.count("right"), row.get("New Tab")
        lo = lcount["x"] + lcount["w"] if overflow and lcount else window["x"]
        # The window's own edge bounds it too: at 720 px RichFiles lays its content out wider than the window.
        hi = min(rcount["x"] if overflow and rcount else plus["x"], window["x"] + window["w"])
        drawn = {}
        # The selected (first) tab may be held at an end, over the places of the tabs scrolled under it: those
        # places are read without its span.
        first = row.get(names[0])
        for name in names:
            t = row.get(name)
            if not t:
                drawn[name] = "hidden"
                continue
            full = t["w"] + 30   # the name button, then the 18 px close button and the 12 px after it
            x0, x1 = max(t["x"], lo), min(t["x"] + full, hi)
            if first and name != names[0]:
                s0, s1 = first["x"], first["x"] + first["w"] + 30
                if s0 <= x0 < s1:
                    x0 = s1
                if x0 < s0 < x1:
                    x1 = s0
            ink = x1 - x0 >= 3 and previous.run([HERE.parent / "qa" / "frame.py", "extent", shot, x0, t["y"] + 4, x1,
                                                 t["y"] + t["h"] - 4, "--tol", "40"])[0] == 0
            drawn[name] = ("whole" if t["x"] >= lo - 1 and t["x"] + full <= hi + 1 else "cut") if ink else "hidden"
        viewport = (rcount["x"] - 4 - lo) if overflow and rcount else None
        self.plus_inside = bool(plus) and plus["x"] + plus["w"] <= window["x"] + window["w"] + 1
        return drawn, (f"{drawn} strip {lo}..{hi} viewport {viewport} left {left} right {right} "
                       f"+ at {plus and plus['x']}, window to {window['x'] + window['w']}")

    def narrow_long(self, theme, names, text=0, width=MINIMUM):
        """RichFiles' narrowest window with long-named tabs, the first selected: one wheel notch at a time
        toward the last tab, then the right count a press at a time, each tab comes wholly into view, and back.
        In every state the selected tab is drawn whole (held at the end it was scrolled past) and + is inside
        the window."""
        states = []

        def state(label):
            drawn, detail = self.long_state(theme, label, names)
            states.append((label, drawn[names[0]] == "whole" and self.plus_inside, detail))
            return drawn, detail

        tag = f"{width}px-{len(names)}-long" + (f"-text{text}" if text else "")
        self.checked(f"defaults write {previous.BUNDLE} richfiles.textSize -int {text}")
        self.checked("open -a /Applications/RichFiles.app " + q(f"{ROOT}/{names[0]}"))
        self.wait(lambda: self.window(), "the RichFiles window", 30)
        pid = self.guest(f"pgrep -x {previous.APP}")[1].strip()
        self.size(width)
        for name in names[1:]:
            self.open_tab(name)
        window = self.window()
        self.record(f"{theme} {tag}: the window is {width} px wide", bool(window) and window["w"] == width,
                    str(window))
        # The last tab is selected now; the left count brings the first back and a press on it selects it.
        for _ in names:
            left = self.count("left")
            if not (left and self.hidden("left")):
                break
            self.click(*self.center(left))
            time.sleep(1)
        tab = self.button(names[0])
        if tab:
            self.click(*self.center(tab))
            time.sleep(1)
        drawn, detail = state(f"{tag}-first")
        self.record(f"{theme} {tag}, the first selected: it is drawn whole and every other tab is drawn whole or counted",
                    (self.window_title() or "").startswith(names[0]) and drawn[names[0]] == "whole"
                    and all(v in ("whole", "hidden") for v in drawn.values())
                    and self.hidden("right") == sum(v == "hidden" for v in drawn.values()), detail)
        plus = self.button("New Tab")
        over = (window["x"] + 150, plus["y"] + plus["h"] // 2)
        seen = {n for n, v in drawn.items() if v == "whole"}
        if len(seen) < len(names):
            # One notch toward the last tab. Which sign that is depends on the guest's scroll direction, so the
            # other sign is used only if the first notch moved nothing (at the first stop, toward it is a no-op).
            lines, log = -1, []
            for i in range(len(names)):
                self.wheel(*over, lines)
                drawn, detail = state(f"{tag}-wheel-{i + 1}")
                if i == 0 and drawn[names[0]] == "whole" and not (set(n for n, v in drawn.items() if v == "whole") - seen):
                    lines = -lines
                    self.wheel(*over, lines)
                    drawn, detail = state(f"{tag}-wheel-{i + 1}")
                log.append(detail)
                seen |= {n for n, v in drawn.items() if v == "whole"}
                if "cut" in drawn.values():
                    break
            self.record(f"{theme} {tag}: notch by notch the wheel brings every tab wholly into view, none cut",
                        seen == set(names) and "cut" not in " ".join(log), f"lines {lines}: " + " | ".join(log))
            for _ in names:
                self.wheel(*over, -lines)
            drawn, detail = state(f"{tag}-wheel-back")
            self.record(f"{theme} {tag}: notches back bring the first tab back", drawn[names[0]] == "whole", detail)
            seen, log = {n for n, v in drawn.items() if v == "whole"}, []
            for i in range(len(names)):
                right = self.count("right")
                if not (right and self.hidden("right")):
                    break
                self.click(*self.center(right))
                time.sleep(1)
                drawn, detail = state(f"{tag}-count-right-{i + 1}")
                log.append(detail)
                seen |= {n for n, v in drawn.items() if v == "whole"}
            self.record(f"{theme} {tag}: press by press the right count brings every tab wholly into view, none cut",
                        seen == set(names) and "cut" not in " ".join(log), " | ".join(log))
            for _ in names:
                left = self.count("left")
                if not (left and self.hidden("left")):
                    break
                self.click(*self.center(left))
                time.sleep(1)
            drawn, detail = state(f"{tag}-count-left")
            self.record(f"{theme} {tag}: the left count brings the first tab back", drawn[names[0]] == "whole", detail)
        bad = [f"{label}: {detail}" for label, ok, detail in states if not ok]
        self.record(f"{theme} {tag}: in all {len(states)} states the selected tab is drawn whole and + is inside the window",
                    bool(states) and not bad, " | ".join(bad))
        quit_ok = self.quit()
        gone = self.guest(f"pgrep -x {previous.APP}")[0] != 0
        self.record(f"{theme} {tag}: RichFiles quit and its process is gone", quit_ok and gone, f"pid {pid}")

    def run(self, theme):
        # Two and three long tabs in the narrowest window; then four at 150% text (360 px tabs), in the
        # narrowest window and in the round's Narrow one.
        for count, text, width in ((2, 0, MINIMUM), (3, 0, MINIMUM), (4, 6, MINIMUM), (4, 6, NARROW)):
            self.configure(theme)   # forget the previous session
            self.narrow_long(theme, LONG[:count], text, width)
        self.checked(f"defaults write {previous.BUNDLE} richfiles.textSize -int 0")
        self.configure(theme)
        pid = self.launch()
        self.record(f"{theme}: RichFiles opened", bool(pid), f"pid {pid}")
        for name in EIGHT[1:]:
            self.open_tab(name)
        names = EIGHT[:]
        self.look(theme, "wide-8", f"{theme} wide, his eight tabs", names, "gohighlevel")
        self.size(NARROW)
        self.look(theme, "narrow-8", f"{theme} narrow, eight tabs", names, "gohighlevel")
        for name in SIX:
            self.open_tab(name)
        names = EIGHT + SIX
        self.look(theme, "narrow-14", f"{theme} narrow, fourteen tabs", names, "Podcast edits")
        left = [n for n in self.nodes("--role", "AXButton")
                if (n.get("desc") or n.get("title") or "").startswith("Show the ") and "to the left" in
                (n.get("desc") or n.get("title") or "")]
        self.record(f"{theme} narrow, fourteen tabs: the left count says how many are hidden", bool(left),
                    (left[0].get("desc") or left[0].get("title")) if left else "no left count")

        # The wheel over the strip: three notches one way, the selected tab stays whole.
        window = self.window()
        plus = self.button("New Tab")
        over = (window["x"] + 300, plus["y"] + plus["h"] // 2)
        before = self.order(names)
        code, detail = self.wheel(*over, 3)
        self.record(f"{theme}: three wheel notches over the strip", code == 0, detail[:200])
        self.look(theme, "narrow-14-wheel", f"{theme} narrow, after three wheel notches", names, "Podcast edits")
        code, detail = self.wheel(*over, -3)
        self.look(theme, "narrow-14-wheel-back", f"{theme} narrow, three notches back", names, "Podcast edits")
        self.record(f"{theme}: the wheel leaves the tab order alone", self.order(names) == before, str(self.order(names)))

        # A press on the left count brings the hidden tabs on that side into view.
        if left:
            code, detail = self.click(*self.center(left[0]))
            self.record(f"{theme}: press the left count", code == 0, detail[:200])
            self.look(theme, "narrow-14-count", f"{theme} narrow, after the left count", names, "Podcast edits")

        # Wide again, then drag "Desktop" two places to the right with the real mouse.
        self.size(WIDE)
        self.look(theme, "wide-14", f"{theme} wide, fourteen tabs", names, "Podcast edits")
        # Bring the first tabs into view: press the left count until nothing is hidden there.
        for _ in range(4):
            count = [n for n in self.nodes("--role", "AXButton")
                     if (n.get("desc") or "").startswith("Show the ") and "to the left" in (n.get("desc") or "")]
            if not count:
                break
            self.click(*self.center(count[0]))
            time.sleep(1)
        row = self.row(["Desktop", "images", "video-files", "2026-12-12_2"])[1]
        desktop, images, videos, after = (row.get(n) for n in ("Desktop", "images", "video-files", "2026-12-12_2"))
        if desktop and images and videos and after:
            y = desktop["y"] + desktop["h"] // 2
            # Exactly two places: Desktop's leading edge moves by images' and video-files' widths and their
            # gaps, from images' start to the start of the tab after video-files, so it lands on that gap and
            # never near halfway between two. (A tab's frame here is its name button, which starts at its edge.)
            start = (desktop["x"] + 30, y)
            finish = (start[0] + after["x"] - images["x"], y)
            code, detail = self.pointer(f"{start[0]},{start[1]}", f"{start[0] + 12},{y}", f"{finish[0]},{y}",
                                        "--step", "6", "--pause", "0.02", "--rest", "0.3")
            time.sleep(1)
            order = self.order(names)
            self.record(f"{theme}: dragging Desktop past images and video-files moves it there", code == 0
                        and order[:4] == ["screen-recordings", "images", "video-files", "Desktop"], f"{order[:5]} {detail[:120]}")
            self.look(theme, "wide-14-dragged", f"{theme} wide, after the drag", names, "Desktop")
            # A quick drag: "2026-12-12_2" one place left over Desktop, released the moment its last move takes
            # it past the crossing point, with no pause (a frame of the strip's motion need not come between).
            # It crosses once its leading edge is nearer Desktop's start than its own: half Desktop's width
            # (name button, close button and the 12 px after it) and the 4 px gap.
            row = self.row(["Desktop", "2026-12-12_2"])[1]
            desktop, moved = row.get("Desktop"), row.get("2026-12-12_2")
            if desktop and moved:
                y = moved["y"] + moved["h"] // 2
                cross = (desktop["w"] + 30 + 4) / 2
                x = moved["x"] + 30
                code, detail = self.pointer(f"{x},{y}", f"{x - 12},{y}", f"{x - round(cross) + 14},{y}",
                                            f"{x - round(cross) - 24},{y}", "--step", "48", "--pause", "0.02",
                                            "--rest", "0")
                time.sleep(1)
                order = self.order(names)
                self.record(f"{theme}: a quick drag of 2026-12-12_2 past Desktop's middle, released at once, lands there",
                            code == 0 and order[:5] == ["screen-recordings", "images", "video-files", "2026-12-12_2",
                                                        "Desktop"], f"crossing {cross:.1f} px: {order[:5]} {detail[:120]}")
                self.look(theme, "wide-14-quick-drag", f"{theme} wide, after the quick drag", names, "2026-12-12_2")
            else:
                self.record(f"{theme}: tabs for the quick drag found", False, f"Desktop {desktop} 2026-12-12_2 {moved}")
        else:
            self.record(f"{theme}: tabs to drag found", False, f"Desktop {desktop} images {images} video-files {videos} 2026-12-12_2 {after}")
            order = self.order(names)

        # Quit and open again with "Restore tabs" on: the dragged order is the order.
        quit_ok = self.quit()
        self.record(f"{theme}: RichFiles quit", quit_ok, f"pid {pid}")
        self.checked("open -a /Applications/RichFiles.app")
        try:
            self.wait(lambda: self.button("Desktop"), "restored tabs", 30)
            time.sleep(1.5)
            self.size(WIDE)
            for _ in range(4):
                count = [n for n in self.nodes("--role", "AXButton")
                         if (n.get("desc") or "").startswith("Show the ") and "to the left" in (n.get("desc") or "")]
                if not count:
                    break
                self.click(*self.center(count[0]))
                time.sleep(1)
            again = self.order(names)
            self.record(f"{theme}: after relaunch the tabs come back in the dragged order", again[:4] == order[:4],
                        f"{again[:6]}")
            self.capture(theme, "relaunched")
            # The close button of a tab that is not selected closes it and leaves the selection alone.
            selected = self.window_title()
            close = self.button("Close images tab")
            if close:
                self.click(*self.center(close))
                time.sleep(1)
            self.record(f"{theme}: the close button closes its tab and the selected tab stays selected",
                        bool(close) and not self.button("images") and self.window_title() == selected,
                        f"before {selected!r}, after {self.window_title()!r}, images still shown: {bool(self.button('images'))}")
        except RuntimeError as error:
            self.record(f"{theme}: after relaunch the tabs come back in the dragged order", False, str(error))
        quit_ok = self.quit()
        gone = self.guest(f"pgrep -x {previous.APP}")[0] != 0
        self.record(f"{theme}: RichFiles quit and its process is gone", quit_ok and gone, "")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("vm")
    parser.add_argument("--standalone-zip", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--themes", default="daybreak,sovereign")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    walk = TabStripWalk(args.vm, args.out)
    try:
        walk.prepare(args.standalone_zip)
        walk.build_fixture()
        for theme in args.themes.split(","):
            try:
                walk.run(theme)
            except (RuntimeError, AssertionError) as error:
                walk.record(f"{theme}: walk", False, str(error)[:300])
                walk.shot(f"{theme}-failed")
                walk.quit()
    finally:
        walk.quit()
        gone = walk.guest(f"pgrep -x {previous.APP}")[0] != 0
        walk.record("RichFiles is not running at the end", gone, "")
    failed = [c for c in walk.checks if not c["ok"]]
    print(json.dumps({"checks": len(walk.checks), "failed": len(failed)}))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
