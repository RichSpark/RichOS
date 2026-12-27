#!/usr/bin/env python3
"""Scroll a 190-item Desktop in RichFiles' List view every way a user can and check no file is missing.

Run it as the command of run-walk.py --no-app with a standalone RichFiles zip:

  run-walk.py --no-app --home EMPTY_DIR --engine NONE --report REPORT.json -- \\
      richfiles-list-scroll-walk.py --standalone-zip RichFiles.zip --out DIR [--theme daybreak]

The CEO's report of 2026-12-27: a Desktop of 190 items sorted by date created, the scroll bar dragged
to the right, and an empty pane where the newest files belong. The walk uses the names and window of
richfiles-cut-tab-paste-walk.py (drawn as wide as his) and, with the real mouse, drags the scroll bar
half way, to the end and back, turns the wheel, clicks in the bar's track, jumps to a file by typing,
presses Refresh, adds three files while the folder is open (no Refresh), sorts by Name and by Date
created again, switches tabs and makes the window smaller. After each step it reads the rows from the
accessibility tree and checks that they fill the pane from its left to its right edge, that they are
one unbroken run of the folder's order (folders first, then the creation dates read from the guest's
own file system), that the scroll bar stands where the step puts it and, at the end of the bar, that
the last file is there with nothing empty after it. Muted; quits RichFiles at the end.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import sys
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("cuttab", HERE / "richfiles-cut-tab-paste-walk.py")
cuttab = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cuttab)
previous = cuttab.previous
q = shlex.quote
os.environ.setdefault("TESTVM_AX_TIMEOUT", "80")
DESKTOP = cuttab.DESKTOP
NEW_FILES = ["RichGlance2v2.svg", "RichGlance2-icon.svg", "RichGlance2-icon.png"]


def rows_verdict(rows, pane, order, at_end):
    """rows: visible items {name, x, y, w}; pane: {x, w}; order: every name in the folder's order.
    Returns (ok, facts): the rows fill the pane, follow the order without a hole and, at the
    end of the scroll bar, finish with the folder's last file."""
    left, right = pane["x"], pane["x"] + pane["w"]
    rows = sorted(rows, key=lambda r: (r["x"], r["y"]))
    # Rows of a partly shown column can be reported clipped to the pane; nothing else shares an x.
    columns = {}
    for row in rows:
        columns.setdefault(round(row["x"]), []).append(row)
    edges = [(x, max(r["x"] + r["w"] for r in group)) for x, group in sorted(columns.items())]
    holes, reached = [], left
    for start, stop in edges:
        if start - reached > 16:
            holes.append([round(reached), round(start)])
        reached = max(reached, stop)
    if right - reached > 16:
        holes.append([round(reached), round(right)])
    names = [r["name"] for r in rows]
    first = order.index(names[0]) if names and names[0] in order else -1
    unbroken = first >= 0 and names == order[first:first + len(names)]
    ends = bool(names) and names[-1] == order[-1]
    wrong = next((n for i, n in enumerate(names) if order[first + i:first + i + 1] != [n]), None) if first >= 0 else None
    facts = {"rows": len(names), "columns": len(columns), "empty": holes, "in order": unbroken, "out of order": wrong,
             "first": names[:1], "last": names[-1:]}
    return bool(names) and not holes and unbroken and (ends or not at_end), facts


class ListScrollWalk(cuttab.CutTabPasteWalk):
    def wait(self, predicate, label, seconds=10):
        # One accessibility read of a window with this many files can take many seconds on a busy Mac.
        return super().wait(predicate, label, max(seconds, 120))

    def nodes(self, *matchers):
        """A read that fails is said, never taken for an empty window, and gets one more try."""
        for attempt in (1, 2):
            code, text = previous.run([HERE / "ax.sh", self.vm, "find", *matchers, "--app", previous.APP, "--json"], 90)
            found = [json.loads(line) for line in text.splitlines() if line.strip().startswith("{")]
            found = [n for n in found if all(isinstance(n.get(k), (int, float)) for k in ("x", "y", "w", "h"))
                     and n["w"] and n["h"]]
            if found or "notfound" in text or '"matches": 0' in text:
                return found
            print(f"  accessibility read {attempt} of {matchers} exited {code}: {text[-300:]}", flush=True)
        return []

    def settle_guest(self):
        """A freshly booted guest that also draws 190 new Desktop icons is busy for minutes, and RichFiles
        then answers no accessibility read; wait until the guest's own load is down (at most 5 min)."""
        until = time.monotonic() + 300
        while time.monotonic() < until:
            load = float(self.checked("sysctl -n vm.loadavg").split()[1])
            if load < 12:
                return
            time.sleep(10)
        print(f"  the guest is still busy (load {load}); walking anyway", flush=True)

    def order(self, field="created"):
        text = self.checked(f"cd {q(DESKTOP)} && find . -mindepth 1 -maxdepth 1 -print0 | "
                            "xargs -0 stat -f '%FB|%HT|%N'")
        items = []
        for line in text.splitlines():
            birth, kind, name = line.split("|", 2)
            items.append((kind != "Directory", float(birth), name.removeprefix("./")))
        if field == "created":
            return [name for _, _, name in sorted(items)]
        # As Finder orders names: signs and spaces, then numbers by value, then letters.
        def natural(name):
            return [(1, int(p), "") if p.isdigit() else (2 if p.isalpha() else 0, 0, p)
                    for p in re.findall(r"\d+|[^\W\d_]+|[\W_]", name.lower())]
        return [i[2] for i in sorted(items, key=lambda i: (i[0], natural(i[2])))]

    def pane(self):
        return max((n for n in self.nodes("--role", "AXScrollArea") if n["x"] > 200), key=lambda n: n["w"] * n["h"])

    def bar(self):
        return next(n for n in self.nodes("--role", "AXScrollBar") if n["w"] > n["h"] and n["x"] > 200)

    def thumb(self):
        bar = self.bar()
        return next(n for n in self.nodes("--role", "AXValueIndicator")
                    if abs(n["y"] - bar["y"]) < 20 and n["x"] >= bar["x"] - 2), bar

    def drag(self, fraction):
        """Drag the thumb so it ends FRACTION of the way along the bar (1 is past its end)."""
        thumb, bar = self.thumb()
        x, y = self.center(thumb)
        free = bar["w"] - thumb["w"]
        target = round(bar["x"] + thumb["w"] / 2 + free * fraction) + (40 if fraction == 1 else -40 if fraction == 0 else 0)
        code, detail = self.pointer(f"{x},{y}", f"{target},{y}", "--step", "12")
        if code:
            raise RuntimeError(detail)
        time.sleep(1)

    def judge(self, label, at_end=False, field="created", bar=None):
        """`bar`: the least and the most the scroll bar may read (0 to 1) after this step."""
        time.sleep(0.5)
        order = self.order(field)
        listed, pane = set(order), self.pane()
        rows = []
        for node in self.nodes("--role", "AXButton"):
            name = node.get("desc") or node.get("title")
            # Only the pane's own rows: the "RichOS ideas" tab above it has a folder's name too.
            if name in listed and pane["y"] <= node["y"] < pane["y"] + pane["h"] \
                    and node["x"] + node["w"] > pane["x"] + 1 and node["x"] < pane["x"] + pane["w"] - 1:
                rows.append({"name": name, "x": node["x"], "y": node["y"], "w": node["w"]})
        ok, facts = rows_verdict(rows, pane, order, at_end)
        self.number += 1
        low, high = bar or ((0.99, 1) if at_end else (0, 1))
        facts["scroll bar"] = float(self.bar().get("value"))
        ok = ok and low <= facts["scroll bar"] <= high
        self.record(label, ok, json.dumps(facts))
        self.capture(re.sub(r"[^a-z0-9]+", "-", label.lower())[:60])
        return ok

    def sort_by(self, title):
        self.press(self.wait(lambda: self.node("Sort and view options"), "sort button"))
        self.press(self.wait(lambda: self.node(title, "--role", "AXMenuItem"), title))
        time.sleep(1.5)

    def scroll_walk(self, theme):
        self.theme, self.number = theme, 0
        self.launch_session()
        self.guest("osascript -e " + q('tell application "System Events" to tell process "RichFiles" to '
                                       'set size of window 1 to {1463, 756}'))
        self.press(self.wait(lambda: self.tab("Desktop"), "Desktop tab"))
        time.sleep(2)
        self.judge("the Desktop opened", bar=(0, 0.01))
        self.drag(0.5)
        self.judge("the scroll bar dragged half way", bar=(0.4, 0.6))
        self.drag(1)
        self.judge("the scroll bar dragged to the end", at_end=True)
        self.press(self.wait(lambda: self.tab("Refresh"), "Refresh button"))
        time.sleep(2)
        self.judge("Refresh at the end", at_end=True)
        self.drag(0)
        self.judge("the scroll bar dragged back to the start", bar=(0, 0.01))
        pane = self.pane()
        middle = (round(pane["x"] + pane["w"] / 2), round(pane["y"] + pane["h"] / 2))
        for turn in range(1, 4):
            self.wheel(*middle, -25)
            time.sleep(1.5)
            self.judge(f"the wheel turned down {turn}", bar=(0.05 * turn, 0.9))
        for _ in range(8):
            self.wheel(*middle, -50)
        time.sleep(1.5)
        self.judge("the wheel turned to the end", at_end=True)
        for _ in range(12):
            self.wheel(*middle, 50)
        time.sleep(1.5)
        self.judge("the wheel turned back to the start", bar=(0, 0.01))
        thumb, bar = self.thumb()
        for _ in range(8):
            self.click(round(bar["x"] + bar["w"] - 12), self.center(bar)[1])
        time.sleep(1)
        self.judge("clicks in the scroll bar's track to its end", at_end=True)
        self.drag(0)
        self.press(self.wait(self.any_item, "a Desktop item"))
        time.sleep(0.8)
        self.keystroke("RichGlance")
        time.sleep(1.5)
        self.judge("a jump to the last file by typing its name", at_end=True)
        self.checked("cd " + q(DESKTOP) + " && " + " && ".join(
            f"cp /tmp/fixture.png {q(name)} && sleep 0.05" for name in NEW_FILES))
        time.sleep(4)
        self.drag(1)
        self.judge("three files added while the folder is open, at the end", at_end=True)
        self.sort_by("Name")
        self.drag(1)
        self.judge("sorted by Name, at the end", at_end=True, field="name")
        self.sort_by("Date created")
        self.judge("sorted by Date created again")
        self.drag(1)
        self.judge("sorted by Date created again, at the end", at_end=True)
        self.press(self.wait(lambda: self.tab("RichOS ideas"), "RichOS ideas tab"))
        time.sleep(2)
        self.press(self.wait(lambda: self.tab("Desktop"), "Desktop tab"))
        time.sleep(2)
        self.judge("another tab and back, still at the end", at_end=True)
        self.guest("osascript -e " + q('tell application "System Events" to tell process "RichFiles" to '
                                       'set size of window 1 to {1200, 600}'))
        time.sleep(1.5)
        self.judge("the window made smaller")
        self.drag(1)
        self.judge("the smaller window at the end", at_end=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("vm")
    parser.add_argument("--standalone-zip", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--theme", default="daybreak")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    walk = ListScrollWalk(args.vm, args.out)
    try:
        walk.prepare(args.standalone_zip)
        walk.build_fixture()
        walk.settle_guest()
        walk.configure(args.theme)
        walk.scroll_walk(args.theme)
    except (RuntimeError, AssertionError, StopIteration, ValueError) as error:
        walk.record("the walk reached its end", False, f"{type(error).__name__}: {str(error)[:300]}")
        walk.capture("failed")
    finally:
        walk.record("RichFiles is quit and its process is gone", walk.quit())
    failed = [check for check in walk.checks if not check["ok"]]
    print(f"{len(walk.checks) - len(failed)} of {len(walk.checks)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
