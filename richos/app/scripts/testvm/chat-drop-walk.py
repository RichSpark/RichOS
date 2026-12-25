#!/usr/bin/env python3
"""Finder to the Mac composer, through the guest's real mouse and the packaged app.

run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --wait 600 --report RUN.json -- \
  chat-drop-walk.py --out DIR --expect-sha SHA --pictures safari,preview,photos

Use an empty test home. The default run takes Finder files from the Desktop
to both the input and conversation in the first chat, then reopens the app
in the same process and starts a new chat in dark mode. Inspect the images
alongside facts.json. To isolate a failure use --windows fresh or rebuilt,
--targets composer or conversation and --cases single,files,folder,picture,
pictures,mixed,leave,unsupported (a comma-separated subset).

Use a bundle containing Contents/Resources/Splash for the native start. For a
branch-bundle.sh build, copy that folder from the matching release before
ad-hoc signing and zipping, or pass --without-pack to exercise ordinary startup.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
from pathlib import Path
import shlex
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("rail_walk", HERE / "rail-walk.py")
rail = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rail)
guest = rail.folders.guest
CASES = {
    "single": ["Brief.txt"],
    "files": ["Brief.txt", "Plan.md"],
    "folder": ["Notes"],
    "picture": ["Sky.png"],
    "pictures": ["Sky.png", "Trees.png"],
    "unsupported": ["Unknown.xyzzy"],
    "mixed": ["Plan.md", "Notes", "Trees.png"],
}


def seed(w):
    # An idle close quits. An open question keeps this process resident
    # without sending a prompt, so reopening must build a new window.
    now = int(time.time()*1000)
    row = dict(id="drop-question", set_id="drop-set", thread_id="drop-other",
               turn_id="drop-turn", entity_id="drop-company", asker="Rich",
               session_id="drop-session", text="Keep this question open?", options=[],
               multiple=False, free_answer=True, state="open", revision=1,
               delivered=False, created_at=now, updated_at=now)
    directory = shlex.quote(w.data + "/engine-state/questions")
    payload = shlex.quote(json.dumps({"questions": [row]}))
    guest(w.vm, f"mkdir -p {directory} && cd {directory} && echo {payload} > seed.json && mv seed.json store.json")


class Walk(rail.Walk):
    def remote(self, command):
        return guest(self.vm, command)

    def ready(self):
        end = time.monotonic() + 60
        while time.monotonic() < end:
            if self.present("Not now"):
                self.press("Not now")
            elif self.center("home-enter"):
                self.ax("click", "--id", "home-enter", "--first")
            elif self.center("input") and self.center("attach-add"):
                return
        raise rail.StepFailed("no chat composer with a plus")

    def rebuild(self):
        seed(self)
        self.script('tell application "RichOS" to activate')
        self.script('tell application "System Events" to tell process "RichOS" to click '
                    '(first button of front window whose subrole is "AXCloseButton")')
        end = time.monotonic() + 20
        while "RichOS" in self.script('tell application "System Events" to tell process "RichOS" to get name of every window'):
            if time.monotonic() > end:
                raise rail.StepFailed("window did not close")
        end = time.monotonic() + 20
        while "window closed with pending questions" not in self.remote("grep 'window closed' " + shlex.quote(self.payload + "/app.log") + " || true"):
            if time.monotonic() > end:
                raise rail.StepFailed("close did not leave the process resident")
        self.remote("open " + shlex.quote(self.payload + "/RichOS.app"))
        self.ready()
        if "launch kind second-window" not in self.launches():
            raise rail.StepFailed("no second window recorded")

    def launches(self):
        return self.remote("grep -E 'window: launch kind|splash shown|native splash: frame zero' "
                           + shlex.quote(self.payload + "/app.log"))

    def fixtures(self):
        # The screenshot tool sets Finder's hidden-extension flag. A fresh
        # byte copy keeps AX names identical to the files we ask it to drag.
        self.remote("""set -e
cd "$HOME/Desktop"
printf 'The proposal' > Brief.txt
printf '# Plan' > Plan.md
mkdir Notes
touch Reset.txt Unknown.xyzzy
screencapture -x -R50,40,160,110 "$HOME/source.png"
cat "$HOME/source.png" > Sky.png
screencapture -x -R200,40,160,110 "$HOME/source.png"
cat "$HOME/source.png" > Trees.png""")
        end = time.monotonic() + 15
        while time.monotonic() < end:
            icons = self.remote("osascript -l JavaScript -e " + shlex.quote("""
var icons = Application("System Events").processes.byName("Finder").scrollAreas[0].groups[0].images;
var points = {};
for (var i = 0; i < icons.length; ++i) {
  var p = icons[i].position(), s = icons[i].size();
  points[icons[i].name()] = [p[0] + s[0]/2, p[1] + s[1]/2];
}
JSON.stringify(points)"""))
            points = json.loads(icons)
            if 'Reset.txt' in points and all(name in points for files in CASES.values() for name in files):
                self.points = points
                self.facts["icons"] = points
                return
        raise rail.StepFailed("Finder icons missing: " + icons)

    def mouse(self, *points, flags=()):
        coords = ["%d,%d" % tuple(p) for p in points]
        return rail.command([HERE / "pointer-drag.sh", self.vm, *coords, "--step", "16", *flags], 45)

    def drag(self, files, target):
        # A wallpaper click can put all windows aside. Clear the previous
        # Finder selection by selecting a different, never dragged icon.
        reset = self.points["Reset.txt"]
        self.mouse(reset, reset, flags=["--as-is"])
        for i, name in enumerate(files):
            point = self.points[name]
            if len(files) > 1:
                self.mouse(point, point, flags=["--as-is"] + (["--cmd"] if i else []))
        return self.mouse(self.points[files[0]], target, flags=["--as-is"])

    def check_title(self, label):
        # A late launch restore can change the destination during the walk.
        # Match the header in the main pane of the standard guest, never a
        # sidebar row, the "New chat in Acme" button or the composer hint.
        matches = self.nodes("--value", self.expected_title)
        header = [n for n in matches if n["x"] > 490 and 100 <= n["y"] < 170]
        if not header:
            self.facts[label + "-title-matches"] = matches
            raise rail.StepFailed(f"{label}: no {self.expected_title!r} in the chat header")
        self.facts[label + "-title"] = self.expected_title
        self.facts[label + "-header"] = [header[0]["x"], header[0]["y"]]

    def leave(self, label):
        x, y = self.center("input")
        point = self.points["Brief.txt"]
        # The pointer driver holds the button down at each waypoint.
        # An actual visible target is required while the pointer is inside.
        with ThreadPoolExecutor(max_workers=1) as pool:
            drag = pool.submit(self.mouse, point, (x, y - 320), point,
                               flags=["--rest", "5"])
            end = time.monotonic() + 10
            while not self.text_on_screen("Drop files or folders here"):
                if time.monotonic() > end or drag.done():
                    raise rail.StepFailed("no target during drag")
            self.shot(label + "-over.png")
            drag.result()
        self.expect(label + "-left", [])
        if self.text_on_screen("Drop files or folders here"):
            raise rail.StepFailed("target stayed after leaving")

    def held_drop(self, start, target, source):
        # Record while the mouse is down. A sender can clear the drag
        # pasteboard immediately after the button comes up.
        with ThreadPoolExecutor(max_workers=1) as pool:
            drag = pool.submit(self.mouse, start, target, flags=["--as-is", "--rest", "5"])
            end = time.monotonic() + 12
            while not self.text_on_screen("Drop files or folders here"):
                if drag.done() or time.monotonic() > end:
                    raise rail.StepFailed(source + " did not show the drop target")
            self.facts[source + "-offers"] = json.loads(self.remote("osascript -l JavaScript -e " + shlex.quote(
                'ObjC.import("AppKit"); JSON.stringify(ObjC.deepUnwrap($.NSPasteboard.pasteboardWithName($.NSPasteboardNameDrag).types))')))
            self.shot(source + "-over.png")
            drag.result()

    def picture(self, source):
        target = (1320, 470)
        if source == "safari":
            self.remote("cd " + shlex.quote(self.payload) + """ && cp ~/Desktop/Sky.png Picture.png &&
echo '<body style="margin:0"><img width="460" height="460" src="Picture.png">' > page.html &&
open -a Safari page.html""")
            self.script('''tell application "System Events" to tell process "Safari"
repeat 60 times
if (count of windows) > 0 then exit repeat
delay 0.2
end repeat
set position of window 1 to {0, 30}
set size of window 1 to {630, 680}
end tell''')
            start = (300, 340)
        elif source == "photos":
            # Import into the clean guest library. On first launch Photos
            # puts its Get Started button over the selected thumbnail.
            self.remote('open -a Photos "$HOME/Desktop/Sky.png"')
            self.script('''tell application "System Events" to tell process "Photos"
repeat 60 times
if (count of windows) > 0 then exit repeat
delay 0.2
end repeat
set position of window 1 to {0, 28}
set size of window 1 to {900, 740}
end tell''')
            self.wait_for("Get Started", app="Photos")
            self.press("Get Started", app="Photos")
            # The first item in Recently Saved on the standard clean guest.
            start = (232, 220)
        else:
            self.script('tell application "RichOS" to activate')
            self.remote("screencapture -x -u -R40,80,360,240 " +
                        shlex.quote(self.payload + "/Floating.png") + " >/dev/null 2>&1 &")
            start = (1560, 911)
        time.sleep(1)  # Allow the guest to place the floating preview or load the local page.
        self.shot(source + "-source.png")
        self.held_drop(start, target, source)
        self.shot(source + "-after.png")
        self.check_title(source)
        self.facts[source] = self.tray()
        print(source, self.facts[source], flush=True)
        self.save()
        labels = ("PNG image", "JPEG photo", "HEIC photo") if source == "photos" else ("PNG image",)
        if len(self.facts[source]) != 1 or not any(self.text_on_screen(label) for label in labels):
            raise rail.StepFailed(source + " did not produce a picture chip")
        self.press("Remove " + self.facts[source][0], contains=False)

    def tray(self):
        buttons = self.nodes("--role", "AXButton", "--title", "Remove ", "--contains")
        return sorted(label[7:] for b in buttons if b.get("enabled")
                      for label in (b.get("desc") or b.get("title", ""),) if label.startswith("Remove "))

    def expect(self, label, files, note=None):
        end = time.monotonic() + 12
        while True:
            actual = self.tray()
            if actual == sorted(files) or time.monotonic() > end:
                break
        self.shot(label + ".png")
        self.check_title(label)
        if actual != sorted(files):
            self.facts[label + "-buttons"] = self.nodes("--role", "AXButton", "--title", "Remove", "--contains")
        self.facts[label] = actual
        self.save()
        print(label, actual, flush=True)
        if actual != sorted(files) or self.center("attach-drop") or not self.center("input"):
            raise rail.StepFailed(f"{label}: expected {files} in chat, found {actual}")
        if note and not self.text_on_screen(note):
            raise rail.StepFailed(f"expected a line containing {note!r}")

    def run_cases(self, window):
        if "leave" in self.a.cases.split(","):
            self.leave(window)
        for area in self.a.targets.split(","):
            for case in self.a.cases.split(","):
                if case == "leave":
                    continue
                files = CASES[case]
                label = f"{window}-{area}-{case}"
                x, y = self.center("input")
                target = x, y if area == "composer" else y - 320
                self.facts[label + "-drag"] = self.drag(files, target)
                if case == "unsupported":
                    self.expect(label, [], "can't take this kind of file")
                    continue
                self.expect(label, files)
                if case == "single" and area == "composer":
                    self.drag(files, target)
                    self.expect(label + "-again", files, "is attached to your next message")
                for name in files:
                    self.press("Remove " + name, contains=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vm")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--expect-sha", required=True)
    parser.add_argument("--windows", default="fresh,rebuilt")
    parser.add_argument("--cases", default=",".join([*CASES, "leave"]))
    parser.add_argument("--targets", default="composer,conversation")
    parser.add_argument("--without-pack", action="store_true")
    parser.add_argument("--pictures", default="", help="safari,preview,photos")
    a = parser.parse_args()
    for items, allowed in [(a.cases, [*CASES, "leave"]), (a.targets, ["conversation", "composer"]),
                           (a.windows, ["fresh", "rebuilt"]), (a.pictures, ["safari", "preview", "photos"])]:
        if items and set(items.split(",")) - set(allowed):
            parser.error("unknown selection: " + items)
    if not a.windows or not a.targets or not (a.cases or a.pictures):
        parser.error("select a window, target and at least one drag")
    walk = Walk(a)
    try:
        walk.identity()
        rail.folders.adopt.Walk.first_run(walk)
        walk.ready()
        if not a.without_pack and "native splash: frame zero" not in walk.launches():
            raise rail.StepFailed("prepared splash did not run")
        walk.fixtures()
        for window in a.windows.split(","):
            if window == "rebuilt":
                walk.rebuild()
                walk.appearance(True)
                walk.ax("click", "--id", "rail-new-thread", "--first")
                walk.press("New chat in Acme", role="AXMenuItem")
                walk.ready()
                if not walk.nodes("--value", "New chat in Acme", "--contains"):
                    raise rail.StepFailed("new chat did not open")
            walk.expected_title = "New chat" if window == "rebuilt" else walk.facts["thread_title"]
            walk.check_title(window + "-start")
            walk.facts["launches"] = walk.launches()
            if a.cases:
                walk.run_cases(window)
        errors = []
        for source in filter(None, a.pictures.split(",")):
            try:
                walk.picture(source)
            except rail.StepFailed as exc:
                errors.append(str(exc))
        if errors:
            raise rail.StepFailed(", ".join(errors))
    finally:
        walk.shot("last.png")
        walk.save()


if __name__ == "__main__":
    main()
