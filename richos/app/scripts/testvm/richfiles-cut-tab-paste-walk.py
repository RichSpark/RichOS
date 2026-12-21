#!/usr/bin/env python3
"""Cut a screenshot on the Desktop, paste it on a subfolder's tab and press Refresh, in standalone RichFiles.

Run it as the command of run-walk.py --no-app with a standalone RichFiles zip:

  run-walk.py --no-app --home EMPTY_DIR --engine NONE --report REPORT.json -- \\
      richfiles-cut-tab-paste-walk.py --standalone-zip RichFiles.zip --out DIR \\
      [--themes daybreak,sovereign] [--views List,Details,Icons,Columns,Gallery] [--cycles 2] [--rounds 3]

The CEO's steps of 2026-12-21 (RichFiles crashed on Refresh after a move, and on Command-V after a
cut), on a muted, disposable guest. The guest's Desktop holds 187 items (11 folders, one of them
"RichOS ideas", two hidden files) and "RichOS ideas" holds 70 files. Their names are synthetic but
draw as wide as his (within 3 px), in date-created order, so the List view's columns are his: one at
the 640 px cap, the list about twice the pane's width. The view is sorted by date created with
folders first and hidden files shown, in a 1440 x 756 window.

Each cycle launches RichFiles on the Desktop and opens a second tab on "RichOS ideas" (Command-T,
Command-L, the path, Return). Each round in it then clicks the Desktop tab, selects the screenshot
"RichGlance Capture 2026-12-21 at 11.43.18 AM.png" by typing, presses Command-X, clicks the
"RichOS ideas" tab, presses Command-V and clicks Refresh twice. After every step RichFiles must keep
answering System Events and write no crash report; after Command-V the screenshot must be in
"RichOS ideas", gone from the Desktop and shown in the "RichOS ideas" tab. Its row must stay inside the
file pane's visible area after the paste, after each Refresh and after a click on the Desktop tab and
back. From the second round on the "RichOS ideas" tab comes back scrolled to where the previous paste
left it, as his did. A hang is sampled (`sample`) and
followed until RichFiles answers or exits; samples and crash reports are pulled into DIR. RichFiles
is quit by its own Apple Event after each cycle and at the end, and the walk confirms the process is
gone. Nothing plays sound and nothing runs on this Mac's screen.
"""
import argparse
import base64
import json
from pathlib import Path
import shlex
import sys
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
import importlib.util
spec = importlib.util.spec_from_file_location("round139", HERE / "richfiles-round139-walk.py")
round139 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(round139)
previous = round139.previous
q = shlex.quote

DESKTOP = "/Users/admin/Desktop"
IDEAS = DESKTOP + "/RichOS ideas"
SCREENSHOT = "RichGlance Capture 2026-12-21 at 11.43.18 AM.png"
REPORTS = "/Users/admin/Library/Logs/DiagnosticReports"
# Synthetic names, in date-created order with folders first, each drawn within 3 px of the width of the
# matching name in the reported Desktop and its "RichOS ideas" subfolder (measured with RichFiles' own
# NameWidths at 16 pt), so the List view's columns are as wide as his. No real name is copied.
DESKTOP_ITEMS = [
    ("d", "RichOS ideas"), ("d", "f1 nnnn"), ("d", "f2 nnnn"), ("d", "f3 nii"), ("d", "f4 nnnnnnnnnnnnnii"),
    ("d", "f5 nnnnnnnnnnnnn"), ("d", "f6 nnnnnnnni"), ("d", "f7 nnnnnnni"), ("d", "f8 nnn"), ("d", "f9 nnnn"),
    ("d", "f10 nnnnnn"), ("f", ".f11 nnnnn"), ("f", "f12 nnnnnnnnnnnnnnnnnnnnnnnnnnni.mp4"),
    ("f", "f13 nnnnnnnnnnnnnnnnnni.csv"),
    ("f", "f14 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.csv"),
    ("f", "f15 nnii.txt"), ("f", "f16 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.csv"), ("f", "f17 .json"),
    ("f", "f18 nnnnnnnnnnnnnnnnnii.txt"), ("f", "f19 nnnnnnnnnnnnnnnnnnnnnnnnnnn.json"),
    ("f", "f20 nnnnnnnnnnnnnnnnnn.md"), ("f", "f21 nnii.txt"), ("f", "f22 nn.txt"),
    ("f", "f23 nnnnnnnnnnnnnnnnnni.md"), ("f", "f24 nnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f25 nnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f26 nnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f27 nnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f28 nnnnnnnnnnnnnnnnnnnnnnnnn.mp3"),
    ("f", "f29 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.mov"), ("f", "f30 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.mov"),
    ("f", "f31 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.mov"), ("f", "f32 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.mov"),
    ("f", "f33 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.mov"), ("f", "f34 nnnnnnnn.png"), ("f", "f35 nnnnnnnnnnnnnn.png"),
    ("f", "f36 nnnnnnnnnnnnnni.png"), ("f", "f37 nnnnnnnnnnnnnni.png"), ("f", "f38 nnnnnnnnnnnnnni.png"),
    ("f", "f39 nnnnnnnnnnnnnni.png"), ("f", "f40 nnnnnnnnnnn.md"), ("f", "f41 nnnnnnnnnii.md"),
    ("f", "f42 nnnnnnnnni.md"), ("f", "f43 nnnnnnni.md"), ("f", "f44 nnnnnnnnnnnnnnni.txt"),
    ("f", "f45 nnnnnnnii.md"), ("f", "f46 nnnnnnnii.md"), ("f", "f47 nnnnnnnnnnnnnnnnnnnnnnn.md"),
    ("f", "f48 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnii.md"), ("f", "f49 nnnnnnnnnnnnnnnnnnnnni.md"),
    ("f", "f50 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.md"), ("f", "f51 nnnnnnnnnnnnnnnn.zip"),
    ("f", "f52 nnnnnnnnnnnnnnnnnnni.md"), ("f", "f53 nnnnnnnnnnnnnnnnnnnnnnnnn.md"),
    ("f", "f54 nnnnnnnnnnnnnnnnnni.md"), ("f", "f55 nnnnnnnnnnnnnnnnnnn"),
    ("f", "f56 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.md"),
    ("f", "f57 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.md"), ("f", ".f58 nnnnii"),
    ("f", "f59 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f60 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f61 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f62 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f63 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f64 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"),
    ("f", "f65 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f66 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f67 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f68 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f69 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f70 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f71 nnnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f72 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f73 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f74 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f75 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f76 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f77 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f78 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f79 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f80 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"),
    ("f", "f81 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f82 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f83 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f84 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f85 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f86 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f87 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f88 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f89 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f90 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f91 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f92 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f93 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f94 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f95 nnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f96 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f97 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f98 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f99 nnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f100 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f101 nnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f102 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f103 nnnnnnnnnnnnnnnnnnnnnnnnnnii.png"), ("f", "f104 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f105 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f106 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f107 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f108 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f109 nnnnnnnnnnnnnnnnnnnnii.mp4"), ("f", "f110 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f111 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f112 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f113 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f114 nnnnnnnnnnnnnnnnnnnnnnni.mp4"),
    ("f", "f115 nnnnnnnnnnnnnnnnnnnnnii.mp4"), ("f", "f116 nnnnnnnnnnnnnnnnnnnnnn.mp4"),
    ("f", "f117 nnnnnnnnnnnnnnnnnnnnnni.mp4"), ("f", "f118 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f119 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f120 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f121 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f122 nnnnnnnnn.png"),
    ("f", "f123 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f124 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f125 nnnnnnnnnnnnnnnnnnnnnii.mp4"), ("f", "f126 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f127 nnnnnnnnnnnnnnnnnnnnnii.mp4"), ("f", "f128 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f129 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f130 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f131 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f132 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f133 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f134 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f135 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f136 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f137 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f138 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f139 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f140 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f141 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f142 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f143 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f144 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnii.png"),
    ("f", "f145 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f146 nnnnnnnnnnnn.png"), ("f", "f147 nnnnnnnnnnnn.pdf"),
    ("f", "f148 nnnnnnnnnnnn.pdf"), ("f", "f149 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.pdf"),
    ("f", "f150 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f151 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f152 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f153 nnnnnnnnnnnnnnnnnnnnnnnnnii.png"),
    ("f", "f154 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f155 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f156 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f157 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f158 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f159 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f160 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f161 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f162 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f163 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f164 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"), ("f", "f165 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f166 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f167 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f168 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f169 nnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f170 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f171 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f172 nnnnnnnii.png"), ("f", "f173 nnnnnnnnnnnnnn.mp4"),
    ("f", "f174 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f175 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.mov"),
    ("f", "f176 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"), ("f", "f177 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f178 nnnnnnnnnnnnn.png"), ("f", "f179 nnnnnnni.png"), ("f", "f180 nnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f181 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.mov"), ("f", "f182 nnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png"),
    ("f", "f183 nnnnnnnnnni.png"), ("f", "f184 nnnnni.png"), ("f", "f185 nnnnnnnnnnnnnnnnnnnnnn.png"),
    ("f", "f186 nii.png")
]
IDEAS_NAMES = [
    "f0 nnnnnnnnnnnnnnnnnn.png", "f1 nn.svg", "f2 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
    "f3 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f4 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f5 nnnnnnnnnnnnnnnnnnnnnnnn.png",
    "f6 nnnnnnnnnnnnnnnnnnnnnnnnni.png", "f7 nnnnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f8 nnnnnnnnnnnni.png",
    "f9 nnnnnnnnnnnnnnn.png", "f10 ni.svg", "f11 nnnnnnnnnnnnnnnn.png", "f12 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
    "f13 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f14 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f15 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png", "f16 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
    "f17 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f18 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f19 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f20 nnnnnnnnnnnnnnnnnnnnnnnnnnnii.png",
    "f21 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f22 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png",
    "f23 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f24 nnnnnnnnnnnnnnnnnnnnnnnnnnnnii.mov",
    "f25 nnnnnnnnnnnnnnnnnnnnnnnn.mov", "f26 nnnnnnnnnnnnnnnni.mov", "f27 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f28 nnnnn.svg", "f29 nnnni.svg", "f30 nnnnn.svg", "f31 nnnnnnn.svg", "f32 nnnnnnn.svg",
    "f33 nnnnnnnnnnnnnnnnnnn.md", "f34 .webp", "f35 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png",
    "f36 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f37 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f38 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f39 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f40 nnnnnnnnnnnnnnnnnnnni.png", "f41 nnnnnnnnnnnnni.png",
    "f42 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
    "f43 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f44 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
    "f45 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
    "f46 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.jpg",
    "f47 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f48 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f49 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f50 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnii.png", "f51 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png",
    "f52 nnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f53 nnnnnnnnnnnnnnnnnnnnnnnnnnnn.png",
    "f54 nnnnnnnnnnnnnnnnnnnnnnnnnnn.png", "f55 nnnnni.png",
    "f56 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnni.md", "f57 nnnnnii.mp3",
    "f58 nnnnnnnnnnnnnnnnnnnnnnnnnnni.md", "f59 nnnnnnnnnnnnnnnnnnnnnnnnnn.png",
    "f60 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.mov", "f61 nnnnnnnnnnnnnnnnnnnnnnnnnnnnnn.mov",
    "f62 nnnnnnnnnnnnnnnnnnnnnn.png", "f63 nnnnnnnnnnnnnnnnnnnnnnnnnnnni.png", "f64 nnnnnnnnnnnnnnnnnnnnni.png",
    "f65 nnnnnnnnnnnnnnni.png", "f66 nnnnnnnnnnnnnnnn.png", "f67 nnnnnnnnnnnnnnnnnnnnnnn.png",
    "f68 nnnnnnnnnnnnnnnnnnnnnnni.png", "f69 nnnnnnnnnnnnnnnnnnnnnnni.png"
]
PREFERENCES = {"global": {"groupByType": False, "mode": "List", "ascending": True, "foldersFirst": True,
                          "column": "created", "iconSize": 112}, "folders": {}, "favorites": [], "showHidden": True}


class CutTabPasteWalk(round139.ReplacementWalk):
    view = "List"

    def capture(self, label):
        self.shot(f"{self.theme}-{self.view}-{self.number:02d}-{label}")

    def build_fixture(self):
        png = base64.b64encode(round139.png_fixture((44, 58, 92), (230, 199, 125), 320)).decode("ascii")
        lines = ["set -e", f"find {q(DESKTOP)} -mindepth 1 -maxdepth 1 -exec rm -rf {{}} +", "cd " + q(DESKTOP),
                 f"printf %s {q(png)} | base64 -D > /tmp/fixture.png"]
        # Created one by one in list order, so date created sorts them as listed.
        for kind, name in DESKTOP_ITEMS:
            lines.append(("mkdir " if kind == "d" else "cp /tmp/fixture.png ") + q(name))
        for name in IDEAS_NAMES:
            lines.append("cp /tmp/fixture.png " + q("RichOS ideas/" + name))
        lines.append("cp /tmp/fixture.png " + q(SCREENSHOT))
        script = "\n".join(lines) + "\n"
        encoded = base64.b64encode(script.encode()).decode("ascii")
        self.checked(f"printf %s {q(encoded)} | base64 -D > /tmp/fixture.sh && bash /tmp/fixture.sh", timeout=300)
        count = self.checked(f"ls -1A {q(DESKTOP)} | wc -l").strip()
        ideas = self.checked(f"ls -1A {q(IDEAS)} | wc -l").strip()
        # The guest's Desktop keeps one item of its own that cannot be removed.
        self.record("fixture: Desktop 188 items or more, RichOS ideas 70 files", int(count) >= 188 and ideas == "70",
                    f"Desktop {count}, RichOS ideas {ideas}")

    def configure(self, theme, view="List"):
        preferences = json.dumps({**PREFERENCES, "global": {**PREFERENCES["global"], "mode": view}},
                                 separators=(",", ":")).encode().hex()
        self.checked(
            f"defaults write {previous.BUNDLE} browser-preferences-v1 -data {preferences} && "
            f"defaults write {previous.BUNDLE} richfiles.theme -string {theme} && "
            f"defaults write {previous.BUNDLE} richfiles.windowsKeys -bool false && "
            f"defaults write {previous.BUNDLE} richfiles.restoreSession -bool false && "
            "osascript -e 'set volume with output muted'")
        assert self.checked("osascript -e 'output muted of (get volume settings)'") == "true"

    def reports(self):
        return len(self.report_paths())

    def report_paths(self):
        code, text = self.guest(f"find {REPORTS} /Library/Logs/DiagnosticReports -maxdepth 1 -name 'RichFiles*' 2>/dev/null; true")
        return [line for line in text.splitlines() if line.startswith("/")]

    def responsive(self):
        code, _ = self.guest("osascript -e " + q(
            'with timeout of 4 seconds\ntell application "System Events" to tell process "RichFiles" '
            'to get name of window 1\nend timeout'), timeout=15)
        return code == 0

    def tab(self, title):
        nodes = [n for n in self.nodes("--title", title, "--role", "AXButton")
                 if title in (n.get("title"), n.get("desc"))]
        return min(nodes, key=lambda n: n["y"]) if nodes else None

    def press(self, node):
        code, detail = self.click(*self.center(node))
        if code:
            raise RuntimeError(detail)

    def healthy(self, before, done=lambda: True, seconds=20):
        """Wait for DONE with RichFiles answering. A hang is sampled once, then followed until RichFiles
        answers again or exits (at most 120 s), so its length and any crash report are counted."""
        began = time.monotonic()
        ok = alive = answered = False
        while time.monotonic() - began < seconds:
            alive = self.guest(f"pgrep -x {previous.APP}")[0] == 0
            answered = alive and self.responsive()
            ok = answered and done()
            if ok or not alive:
                break
            time.sleep(1)
        detail = ""
        if alive and not answered:
            name = f"hang-{self.theme}-{self.view}-{self.number:02d}.txt"
            self.guest(f"sample {previous.APP} 3 -file /tmp/{name} >/dev/null 2>&1", timeout=60)
            previous.run([HERE / "guest.sh", self.vm, "--pull", f"/tmp/{name}", self.out / name])
            until = time.monotonic() + 120
            while time.monotonic() < until:
                if self.guest(f"pgrep -x {previous.APP}")[0] != 0:
                    detail = " exited"
                    break
                if self.responsive():
                    detail = " answered again"
                    break
                time.sleep(2)
            detail = f" hang {time.monotonic() - began:.0f} s,{detail or ' still hung'}, sample {name}"
        time.sleep(3)
        crashed = self.reports() > before
        return ok and not crashed, f"answered={answered} crashed={crashed} seconds={time.monotonic() - began:.1f}{detail}"

    def shown(self, name):
        """NAME's row overlaps the file pane's visible area. A row in a column scrolled out of view can
        still be in the accessibility tree, so its frame is compared with the pane's scroll area."""
        rows = self.nodes("--title", name, "--contains") or self.nodes("--value", name, "--contains")
        areas = [n for n in self.nodes("--role", "AXScrollArea") if n["x"] > 300]

        def overlap(a, b):
            return min(a["x"] + a["w"], b["x"] + b["w"]) > max(a["x"], b["x"]) and \
                min(a["y"] + a["h"], b["y"] + b["h"]) > max(a["y"], b["y"])
        return any(overlap(row, area) for row in rows for area in areas)

    def any_item(self):
        """A file shown on the Desktop tab: a List, Columns, Thumbnails or Gallery item, or a Details cell."""
        names = {name for kind, name in DESKTOP_ITEMS if kind == "f"}
        for role in ("AXButton", "AXStaticText"):
            rows = [n for n in self.nodes("--role", role)
                    if (n.get("desc") or n.get("title") or n.get("value")) in names and n["x"] > 300]
            if rows:
                return min(rows, key=lambda n: (n["x"], n["y"]))
        return None

    def launch_session(self):
        self.checked("open -a /Applications/RichFiles.app " + q(DESKTOP))
        self.wait(lambda: self.tab("Desktop"), "Desktop tab", 30)
        self.guest("osascript -e " + q('tell application "System Events" to tell process "RichFiles" to '
                                       'set position of window 1 to {40, 40}') + " -e " + q(
            'tell application "System Events" to tell process "RichFiles" to set size of window 1 to {1440, 756}'))
        time.sleep(1)
        self.keystroke("t", previous.COMMAND)
        time.sleep(0.5)
        self.keystroke("l", previous.COMMAND)
        time.sleep(0.3)
        self.keystroke(IDEAS)
        self.key(36)
        self.wait(lambda: self.tab("RichOS ideas"), "RichOS ideas tab", 20)
        time.sleep(1)

    def cycle(self, theme, number, rounds):
        """One launch; in it ROUNDS of: cut on the Desktop tab, paste on the RichOS ideas tab, Refresh twice.
        From the second round on, the RichOS ideas tab is left scrolled to the end by the previous paste."""
        self.theme = theme
        self.checked(f"test -e {q(DESKTOP + '/' + SCREENSHOT)} || mv {q(IDEAS + '/' + SCREENSHOT)} {q(DESKTOP)}/")
        self.launch_session()
        for round_number in range(1, rounds + 1):
            self.number = number * 10 + round_number
            label = f"{theme} {self.view} launch {number} round {round_number}"
            self.checked(f"test -e {q(DESKTOP + '/' + SCREENSHOT)} || mv {q(IDEAS + '/' + SCREENSHOT)} {q(DESKTOP)}/")
            self.press(self.wait(lambda: self.tab("Desktop"), "Desktop tab"))
            time.sleep(1.5)
            # A click on a file gives the items keyboard focus; typing then selects the screenshot. Where
            # no item is in the accessibility tree (Details draws a table), a click inside the pane does.
            try:
                self.press(self.wait(self.any_item, "a Desktop item", 5))
            except RuntimeError:
                code, detail = self.click(700, 330)
                if code:
                    raise RuntimeError(detail)
            time.sleep(0.8)
            self.keystroke("RichGlance")
            time.sleep(1)
            self.keystroke("x", previous.COMMAND)
            self.wait(lambda: self.visible("Cut"), "Cut status")
            before = self.reports()
            self.press(self.wait(lambda: self.tab("RichOS ideas"), "RichOS ideas tab"))
            ok, detail = self.healthy(before, seconds=8)
            self.record(f"{label}: the RichOS ideas tab opens after Command-X and RichFiles keeps answering", ok, detail)
            if not ok:
                return False
            self.keystroke("v", previous.COMMAND)
            ok, detail = self.healthy(before, lambda: self.exists(IDEAS + "/" + SCREENSHOT)
                                      and not self.exists(DESKTOP + "/" + SCREENSHOT)
                                      and self.shown(SCREENSHOT))
            self.record(f"{label}: Command-V moves the screenshot into RichOS ideas, it shows there in view and "
                        "RichFiles keeps answering", ok, detail)
            if not ok:
                return False
            self.capture("pasted")
            for press in (1, 2):
                time.sleep(1)
                self.press(self.wait(lambda: self.tab("Refresh"), "Refresh button"))
                ok, detail = self.healthy(before, lambda: self.shown(SCREENSHOT), seconds=8)
                self.record(f"{label}: Refresh {press} after the paste keeps the screenshot in view and "
                            "RichFiles keeps answering", ok, detail)
                if not ok:
                    return False
            self.capture("refreshed")
            self.press(self.wait(lambda: self.tab("Desktop"), "Desktop tab"))
            time.sleep(1.5)
            self.press(self.wait(lambda: self.tab("RichOS ideas"), "RichOS ideas tab"))
            ok, detail = self.healthy(before, lambda: self.shown(SCREENSHOT), seconds=8)
            self.record(f"{label}: back on the RichOS ideas tab the screenshot is still in view and "
                        "RichFiles keeps answering", ok, detail)
            if not ok:
                return False
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("vm")
    parser.add_argument("--standalone-zip", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--themes", default="daybreak,sovereign")
    parser.add_argument("--cycles", type=int, default=2, help="launches of RichFiles per theme")
    parser.add_argument("--rounds", type=int, default=3, help="cut, paste and Refresh rounds per launch")
    parser.add_argument("--views", default="List", help="view modes, comma-separated: List,Details,Icons,Columns,Gallery")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    walk = CutTabPasteWalk(args.vm, args.out)
    try:
        walk.prepare(args.standalone_zip)
        walk.build_fixture()
        for theme in args.themes.split(","):
            for view in args.views.split(","):
                walk.view = view
                walk.configure(theme, view)
                for number in range(1, args.cycles + 1):
                    try:
                        walk.cycle(theme, number, args.rounds)
                        if not walk.quit():
                            raise RuntimeError("RichFiles did not quit in the guest")
                    except (RuntimeError, AssertionError) as error:
                        # A hung RichFiles answers no accessibility query either, so a control that
                        # never appears may be a hang: say which.
                        state = ("RichFiles answers" if walk.responsive() else "RichFiles is NOT answering (hang)") \
                            if walk.guest(f"pgrep -x {previous.APP}")[0] == 0 else "RichFiles is not running"
                        walk.record(f"{theme} {view} launch {number}", False, f"{str(error)[:300]}; {state}")
                        walk.capture("failed")
                        walk.quit()
    finally:
        previous.run([HERE / "guest.sh", args.vm, "--pull",
                      "/Users/admin/Library/Logs/RichOS/richfiles-timing.jsonl", args.out / "timing.jsonl"])
        for path in walk.report_paths():
            previous.run([HERE / "guest.sh", args.vm, "--pull", path, args.out / Path(path).name])
        gone = walk.quit()
        walk.record("RichFiles is quit and its process is gone", gone)
    failed = [check for check in walk.checks if not check["ok"]]
    print(f"{len(walk.checks) - len(failed)} of {len(walk.checks)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
