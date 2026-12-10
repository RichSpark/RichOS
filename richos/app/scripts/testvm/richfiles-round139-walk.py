#!/usr/bin/env python3
"""Check replacement in signed standalone RichFiles with a muted, disposable test VM."""

import argparse
import base64
import hashlib
import importlib.util
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import time
import zlib

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("round107", HERE / "richfiles-round107-walk.py")
previous = importlib.util.module_from_spec(spec)
spec.loader.exec_module(previous)
q = shlex.quote


def png_fixture(background, foreground, width):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    height = 84
    rows = []
    for y in range(height):
        row = [background if x < 20 or (x + y) % 82 > 48 else foreground for x in range(width)]
        rows.append(b"\x00" + b"".join(bytes(pixel) for pixel in row))
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b"")


class ReplacementWalk(previous.Walk):
    def checked(self, cmd, timeout=120):
        code, text = self.guest(cmd, timeout=timeout)
        if code != 0:
            raise RuntimeError(text or f"guest command exited {code}: {cmd}")
        return text

    def wait(self, predicate, label, seconds=10):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            result = predicate()
            if result:
                return result
            time.sleep(0.25)
        raise RuntimeError(f"Timed out waiting for {label}")

    def find(self, text, role="AXButton", *, value=False, contains=False):
        match = ["--value" if value else "--title", text, "--role", role]
        if contains:
            match.append("--contains")
        nodes = self.nodes(*match)
        return next(iter(nodes), None)

    def absent(self, text):
        """True only when an exhaustive read of RichFiles' tree matched nothing; a failed read is not absence."""
        code, out = previous.run([HERE / "ax.sh", self.vm, "find", "--title", text, "--contains",
                                  "--app", previous.APP, "--json"], 90)
        return code == 1 and '"exhaustive": true' in out and '"matches": 0' in out

    def visible(self, text):
        return next(iter(self.nodes("--title", text, "--contains")), None) or \
            next(iter(self.nodes("--value", text, "--contains")), None)

    def click_button(self, title):
        button = self.wait(lambda: self.find(title, contains=True) or self.find(title, "AXLink", contains=True), title)
        code, detail = self.click(*self.center(button))
        if code:
            raise RuntimeError(detail)

    def settings(self, theme):
        self.checked(
            f"defaults write {previous.BUNDLE} richfiles.theme -string {theme} && "
            f"defaults write {previous.BUNDLE} richfiles.windowsKeys -bool false && "
            "osascript -e 'set volume with output muted'"
        )
        assert self.checked("osascript -e 'output muted of (get volume settings)'") == "true"

    def open_folder(self, folder, marker):
        self.checked("open -a /Applications/RichFiles.app " + q(folder))
        self.wait(lambda: self.find(marker), marker)

    def capture(self, label):
        self.shot(f"{self.theme}-{self.number:02d}-{label}")

    def write(self, path, data):
        self.checked(f"printf %s {q(data)} > {q(path)}")

    def exists(self, path):
        return self.guest(f"test -e {q(path)}")[0] == 0

    def read(self, path):
        return self.guest(f"cat {q(path)}")[1]

    def shot_state(self, label, text):
        self.wait(lambda: self.visible(text), text)
        self.capture(label)

    def start(self, number):
        self.number = number
        self.root = f"/Users/admin/round139/{self.theme}/{number:02d}"
        self.source = self.root + "/Downloads"
        self.target = self.source + "/images"
        self.name = "cover-notes.txt"
        self.incoming = self.source + "/" + self.name
        self.existing = self.target + "/" + self.name
        self.checked(f"mkdir -p {q(self.target)} && touch {q(self.target + '/destination-marker')}")
        self.write(self.incoming, "incoming")
        self.write(self.existing, "previous")

    def png_replacement(self):
        self.checked(f"rm {q(self.incoming)} {q(self.existing)}")
        self.name = "richcleaner-headline-banner@2x.png"
        self.incoming, self.existing = (folder + "/" + self.name for folder in (self.source, self.target))
        incoming = png_fixture((44, 58, 92), (230, 199, 125), 320)
        existing = png_fixture((25, 33, 45), (104, 120, 174), 240)
        for path, data in ((self.incoming, incoming), (self.existing, existing)):
            encoded = base64.b64encode(data).decode("ascii")
            self.checked(f"printf %s {q(encoded)} | base64 -D > {q(path)}")
        self.checked(f"touch -t 202612060930 {q(self.existing)} && touch -t 202612091030 {q(self.incoming)}")
        self.select_source()
        self.paste(toolbar=True)
        self.shot_state("review", "Replace the one in")
        assert self.digest(self.existing) == hashlib.sha256(existing).hexdigest()
        self.click_button("Replace the one in")
        self.wait(lambda: self.digest(self.existing) == hashlib.sha256(incoming).hexdigest()
                  and not self.exists(self.incoming), "replacement bytes and removal from source")
        self.wait(lambda: not self.find("Replace the one in", contains=True), "replacement sheet closed")
        self.shot_state("replaced", "Replaced")
        self.click_button("Undo")
        self.wait(lambda: self.digest(self.existing) == hashlib.sha256(existing).hexdigest() and
                  self.digest(self.incoming) == hashlib.sha256(incoming).hexdigest(), "both versions restored")

    def digest(self, path):
        code, output = self.guest(f"shasum -a 256 {q(path)}")
        return output.split()[0] if code == 0 else None

    def select_source(self, copy=False, all_items=False):
        self.open_folder(self.source, self.name)
        self.click_button(self.name)
        if all_items:
            self.keystroke("a", previous.COMMAND)
            # The images directory is nested so it can also be a real drop target.
            # A batch uses a separate destination outside the source selection.
        self.keystroke("c" if copy else "x", previous.COMMAND)
        word = "Copied" if copy else "Cut"
        self.wait(lambda: self.visible(word), word + " status")

    def paste(self, toolbar=False, route=None):
        self.open_folder(self.target, "destination-marker")
        self.click_button("destination-marker")
        if toolbar:
            self.click_button("Paste")
        elif route in ("row", "pane"):
            x, y = self.center(self.wait(lambda: self.find("destination-marker"), "destination marker"))
            if route == "pane":
                y += 100
            code, detail = self.right(x, y)
            if code:
                raise RuntimeError(detail)
            item = self.wait(lambda: self.find("Paste", "AXMenuItem"), "Paste menu item")
            self.click(*self.center(item))
        else:
            self.keystroke("v", previous.CONTROL if route == "control" else previous.COMMAND)

    def assert_replaced(self, data="incoming", copied=False):
        self.wait(lambda: self.read(self.existing) == data and self.exists(self.incoming) == copied, "file contents")
        self.wait(lambda: not self.find("Replace the one in", contains=True), "replacement sheet closed")
        self.wait(lambda: self.visible("Replaced"), "replacement completion message")

    def batch_fixture(self, count, clean=0):
        self.target = self.root + "/images"
        self.checked(f"rmdir {q(self.source + '/images')} 2>/dev/null || "
                     f"mv {q(self.source + '/images')} {q(self.target)}")
        self.incoming = self.source + "/" + self.name
        self.existing = self.target + "/" + self.name
        self.names = [self.name] + [f"draft-{index:02d}.md" for index in range(1, count)]
        fixture = []
        for name in self.names[1:]:
            fixture.append(f"printf incoming > {q(self.source + '/' + name)}")
            fixture.append(f"printf previous > {q(self.target + '/' + name)}")
        for index in range(clean):
            fixture.append(f"printf new > {q(f'{self.source}/new-{index}.txt')}")
        self.checked(" && ".join(fixture))

    def batch_is(self, folder, contents):
        check = " && ".join(f'test "$(cat {q(folder + "/" + name)})" = {q(contents)}' for name in self.names)
        return self.guest(check)[0] == 0

    def review_finding(self, number):
        if number == 15:
            self.select_source()
            self.paste()
            self.click_button("Replace the one in")
            self.assert_replaced()
            toast = self.wait(lambda: self.find("Undo"), "replacement toast Undo")
            self.hover(*self.center(toast))
            rename = """tell application "System Events"
                key code 125
                key code 120
                keystroke "a" using command down
                keystroke "renamed-marker"
                key code 36
            end tell"""
            self.checked("osascript -e " + q(rename))
            renamed = self.target + "/renamed-marker"
            self.wait(lambda: self.exists(renamed), "later rename")
            toast = self.wait(lambda: self.find("Undo"), "replacement toast Undo")
            self.capture("undo-after-rename")
            self.click(*self.center(toast))
            self.wait(lambda: self.read(self.existing) == "previous" and self.read(self.incoming) == "incoming",
                      "replacement undone")
            assert self.exists(renamed), "Toast Undo reverted the unrelated rename"
        elif number == 16:
            self.batch_fixture(1)
            bulk = self.source + "/bulk-fixture"
            self.checked(f"mkdir {q(bulk)} && dd if=/dev/zero of={q(bulk + '/payload')} bs=1m count=1536 2>/dev/null && "
                         f"for i in {{1..24000}}; do : > {q(bulk)}/$i.txt; done", timeout=180)
            self.open_folder(self.source, self.name)
            self.click_button("bulk-fixture")
            self.keystroke("c", previous.COMMAND)
            self.open_folder(self.target, "destination-marker")
            self.click_button("destination-marker")
            self.keystroke("v", previous.COMMAND)
            self.wait(lambda: self.visible("Transfers 0/1") or self.visible("Copying files"), "bulk copy running")
            self.keystroke("v", previous.COMMAND)
            self.wait(lambda: self.visible("Transfer queued") or self.visible("1 queued"), "the second paste was queued")
            self.key(123, "option down")
            self.wait(lambda: self.visible("Downloads — RichFiles"), "navigation before review")
            self.shot_state("queued-review-after-navigation", "Combine them into one folder")
            self.click_button("Don’t copy it")
            self.wait(lambda: not self.visible("Combine them into one folder"), "queued review dismissed")
            assert self.exists(self.target + "/bulk-fixture/payload")
            assert not self.exists(self.target + "/bulk-fixture (2)")
        elif number == 17:
            self.batch_fixture(1)
            for name in ("Project Alpha", "Project Beta"):
                self.checked(f"mkdir {q(self.source + '/' + name)} {q(self.target + '/' + name)}")
                self.write(f"{self.source}/{name}/shared.txt", "incoming child")
                self.write(f"{self.target}/{name}/shared.txt", "previous child")
            self.select_source(all_items=True)
            self.paste()
            self.click_button("Choose for each file")
            for _ in range(2):
                combine = self.wait(lambda: self.find("Combine"), "Combine for next folder pair")
                self.click(*self.center(combine))
            self.shot_state("batch-combine", "Review Folders")
            self.click_button("Review Folders")
            self.shot_state("review-combined-children", "Replace all 2")
            self.click_button("Replace all 2")
            self.wait(lambda: all(self.read(f"{self.target}/{name}/shared.txt") == "incoming child"
                                  for name in ("Project Alpha", "Project Beta")) and self.read(self.existing) == "incoming",
                      "both folder pairs and the outside file resolved")
        elif number == 18:
            self.batch_fixture(1, clean=1)
            self.select_source(all_items=True)
            self.paste()
            self.shot_state("skip-only-clash", "The other 1 item goes")
            self.click_button("Skip this item")
            self.wait(lambda: self.read(self.target + "/new-0.txt") == "new", "clean item moved")
            assert self.read(self.existing) == "previous" and self.read(self.incoming) == "incoming"
        elif number == 19:
            self.name = "Project"
            self.incoming = self.source + "/" + self.name
            self.existing = self.target + "/" + self.name
            self.checked(f"mkdir {q(self.incoming)} {q(self.existing)}")
            self.write(self.incoming + "/shared.txt", "incoming child")
            self.write(self.existing + "/shared.txt", "previous child")
            self.select_source(copy=True)
            self.paste()
            self.click_button("Combine them into one folder")
            self.click_button("Choose for each file")
            self.click_button("Skip all")
            self.shot_state("all-children-skipped", "Nothing to Copy")
            self.key(36)
            assert self.visible("Nothing to Copy"), "Return submitted the disabled combination"
            self.click_button("Cancel")
            assert self.read(self.existing + "/shared.txt") == "previous child"
            assert self.read(self.incoming + "/shared.txt") == "incoming child"

        elif number == 20:
            self.name = "Project"
            self.incoming = self.source + "/" + self.name
            self.existing = self.target + "/" + self.name
            # Match the guest provisioning grant for System Events, scoped to Finder in this clone.
            permission = """INSERT OR REPLACE INTO access
                (service, client, client_type, auth_value, auth_reason, auth_version,
                 indirect_object_identifier_type, indirect_object_identifier, flags, last_modified)
                VALUES
                ('kTCCServiceAppleEvents', '/usr/libexec/sshd-keygen-wrapper', 1, 2, 2, 1, 0, 'com.apple.finder', 0, strftime('%s','now')),
                ('kTCCServiceAppleEvents', 'com.apple.sshd-session', 0, 2, 2, 1, 0, 'com.apple.finder', 0, strftime('%s','now'));"""
            self.checked('test "$(sysctl -n kern.hv_vmm_present)" = 1 && '
                         'sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" ' + q(permission) +
                         ' && sudo -n sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" ' + q(permission) +
                         ' && sudo -n killall tccd')
            for directory in (self.source, self.target):
                folder = directory + "/Project"
                make = f'tell application "Finder" to make new folder at (POSIX file "{directory}" as alias) with properties {{name:"Project"}}'
                self.checked("osascript -e " + q("with timeout of 10 seconds\n" + make + "\nend timeout"))
                name = "incoming.txt" if directory == self.source else "previous.txt"
                self.write(f"{folder}/{name}", name)
                arrange = f"""with timeout of 10 seconds
                    tell application "Finder"
                        activate
                        set fixtureWindow to make new Finder window to (POSIX file "{folder}" as alias)
                        set bounds of fixtureWindow to {{100, 100, 700, 700}}
                        set current view of fixtureWindow to icon view
                        set arrangement of icon view options of fixtureWindow to not arranged
                        set icon size of icon view options of fixtureWindow to {72 if directory == self.source else 104}
                        set position of item "{name}" of (POSIX file "{folder}" as alias) to {{150, 180}}
                        set comment of item "{name}" of (POSIX file "{folder}" as alias) to "Fixture {name}"
                        delay 3
                        close fixtureWindow
                    end tell
                end timeout"""
                self.checked("osascript -e " + q(arrange))
            # Reopen both folders in different views so Finder persists their view settings.
            views = f"""with timeout of 10 seconds
                tell application "Finder"
                    activate
                    set sourceWindow to make new Finder window to (POSIX file "{self.incoming}" as alias)
                    set destinationWindow to make new Finder window to (POSIX file "{self.existing}" as alias)
                    set current view of sourceWindow to list view
                    set current view of destinationWindow to column view
                end tell
            end timeout"""
            self.checked("osascript -e " + q(views))
            for folder in (self.incoming, self.existing):
                self.wait(lambda: self.exists(folder + "/.DS_Store"), "Finder wrote its metadata store", seconds=60)
            previous_store = self.digest(self.existing + "/.DS_Store")
            incoming_store = self.digest(self.incoming + "/.DS_Store")
            assert previous_store != incoming_store, "Finder should have saved two different views"
            self.select_source()
            self.paste()
            self.click_button("Combine them into one folder")
            self.shot_state("finder-folders-combined", "Combined the two")
            assert self.exists(self.existing + "/incoming.txt"), "Incoming child did not move"
            assert self.exists(self.existing + "/previous.txt"), "Destination child was lost"
            assert not self.exists(self.incoming), "Source folder still exists after the move"
            assert self.digest(self.existing + "/.DS_Store") == previous_store, "Destination metadata changed"
            self.click_button("Undo")
            self.wait(lambda: self.digest(self.incoming + "/.DS_Store") == incoming_store, "source Finder metadata restored")
            assert self.digest(self.existing + "/.DS_Store") == previous_store
        elif number == 21:
            self.select_source()
            self.paste()
            self.wait(lambda: self.visible("Replace the one in"), "original window review")
            position = 'tell application "System Events" to tell process "RichFiles" to set position of window 1 to {10, 50}'
            self.checked("osascript -e " + q(position))
            self.keystroke("n", previous.COMMAND)
            window_test = 'tell application "System Events" to tell process "RichFiles" to count windows'
            self.wait(lambda: self.checked("osascript -e " + q(window_test)) == "2", "second RichFiles window")
            position = 'tell application "System Events" to tell process "RichFiles" to set position of window 1 to {625, 80}'
            self.checked("osascript -e " + q(position))
            self.shot_state("review-in-second-window", "Finish the replacement review for")
            self.click_button("Replace the one in")
            self.wait(lambda: self.read(self.existing) == "incoming" and not self.exists(self.incoming),
                      "other window resolved the original request")

    def combination_regression(self, number):
        if number in (22, 23):
            self.batch_fixture(1)
        source = self.source + "/Project"
        target = self.target + "/Project"
        self.checked(f"mkdir {q(source)} {q(target)}")
        if number in (22, 23):
            self.write(source + "/shared.txt", "incoming child")
            self.write(target + "/shared.txt", "previous child")
            self.select_source(all_items=True)
            self.paste()
            self.click_button("Choose for each file")
            self.click_button("Combine")
            self.click_button("Review Folders")
            self.click_button("Choose for each file")
            self.click_button("Skip all")
            self.shot_state("outside-replacement-remains", "Move 1 File")
            if number == 22:
                self.click_button("Move 1 File")
            else:
                self.key(36)
            self.assert_replaced()
            assert self.read(source + "/shared.txt") == "incoming child"
            assert self.read(target + "/shared.txt") == "previous child"
        else:
            self.name = "Project"
            branch = "/Archive/Empty"
            self.checked(f"mkdir -p {q(source + branch)} {q(target + branch)}")
            self.write(source + "/incoming.txt", "incoming child")
            self.select_source()
            self.paste()
            self.click_button("Combine them into one folder")
            self.shot_state("empty-branches-combined", "Combined the two")
            assert not self.exists(source), "Source folder still exists after Combine"
            assert self.exists(target + branch), "Destination hierarchy was lost"
            assert self.read(target + "/incoming.txt") == "incoming child"
            self.click_button("Undo")
            self.wait(lambda: self.exists(source + branch) and self.read(source + "/incoming.txt") == "incoming child",
                      "Undo restored the file and empty source directories")
            assert self.exists(target + branch) and not self.exists(target + "/incoming.txt")

    def window_frame(self):
        # The browser window itself: "window 1" can be a row's hover tooltip, which is a window too.
        script = ('tell application "System Events" to tell process "RichFiles" to get {position, size} of '
                  '(first window whose subrole is "AXStandardWindow")')
        return self.checked("osascript -e " + q(script))

    def replacement_layout(self):
        self.checked(f"touch -t 202612060930 {q(self.existing)} && touch -t 202612091030 {q(self.incoming)}")
        self.select_source()
        self.open_folder(self.target, "destination-marker")
        self.click_button("destination-marker")
        self.capture("before-review")
        before = self.window_frame()
        self.keystroke("v", previous.COMMAND)
        self.wait(lambda: self.visible("Newer") and self.visible("Dec 9, 2026 at 10:30"),
                  "the incoming date in full and the Newer badge")
        self.shot_state("review-open", "Replace the one in")
        during = self.window_frame()
        # The window's position and size, read from System Events, before and with the sheet open.
        self.record(f"{self.theme} state 25 window stays put when the sheet opens", before == during,
                    f"before {before}; with the sheet {during}")
        self.click_button("Replace the one in")
        self.assert_replaced()
        self.capture("review-closed")

    def state(self, number):
        self.start(number)
        if number == 25:
            self.replacement_layout()
        elif number == 26:
            # One clash, Keep both: the incoming file arrives under a new name beside the old one.
            self.select_source()
            self.paste()
            self.shot_state("keep-both-review", "Keep both")
            self.click_button("Keep both")
            kept = self.target + "/cover-notes (2).txt"
            self.wait(lambda: self.read(kept) == "incoming" and self.read(self.existing) == "previous"
                      and not self.exists(self.incoming), "both versions in the destination")
            self.wait(lambda: self.absent("Keep both"), "review closed")
            self.capture("kept-both")
        elif number == 27:
            # One clash, Don't move it: nothing changes on disk and the review closes.
            listing = f"ls -A {q(self.source)} {q(self.target)}"
            before = self.checked(listing)
            self.select_source()
            self.paste()
            self.shot_state("dont-move-review", "move it")
            self.click_button("Don’t move it")
            self.wait(lambda: self.absent("Replace the one in"), "review closed")
            assert self.checked(listing) == before, "a folder's entries changed"
            assert self.read(self.existing) == "previous", "the destination file changed"
            assert self.read(self.incoming) == "incoming", "the cut file left its folder"
            self.capture("not-moved")
        elif number in range(22, 25):
            self.combination_regression(number)
        elif number in range(15, 22):
            self.review_finding(number)
        elif number == 1:
            self.png_replacement()
        elif number == 2:
            self.open_folder(self.source, self.name)
            source = self.wait(lambda: self.find(self.name), self.name)
            target = self.wait(lambda: self.find("images"), "images drop target")
            start, end = self.center(source), self.center(target)
            with subprocess.Popen(
                [str(HERE / "pointer-drag.sh"), self.vm, f"{start[0]},{start[1]}", f"{end[0]},{end[1]}",
                 "--rest", "3", "--app", previous.APP], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
            ) as pointer:
                try:
                    self.wait(lambda: self.visible("Move to images"), "drop target's Move to images label", seconds=8)
                    self.capture("target")
                finally:
                    detail, _ = pointer.communicate(timeout=30)
                if pointer.returncode:
                    raise RuntimeError(detail)
            self.shot_state("drop", "A file with this name")
            self.click_button("Replace the one in")
            self.assert_replaced()
        elif number in (4, 5, 6):
            size = 3 if number == 4 else 18
            self.batch_fixture(size, clean=1 if number == 4 else 0)
            self.select_source(all_items=True)
            self.paste()
            self.shot_state("batch", f"Replace all {size}")
            assert self.read(self.existing) == "previous"
            if number == 6:
                self.click_button("Choose for each file")
                self.shot_state("each", f"For all {size}")
                self.click_button("Keep both for all")
                self.click_button(f"Move {size} Files")
                kept = [name.rsplit(".", 1)[0] + " (2)." + name.rsplit(".", 1)[1] for name in self.names]
                all_kept = " && ".join(f'test "$(cat {q(self.target + "/" + name)})" = incoming' for name in kept)
                self.wait(lambda: self.guest(all_kept)[0] == 0, "all 18 new names and contents")
                self.wait(lambda: self.visible(f"Moved {size} items"), "group operation completed")
                assert self.batch_is(self.target, "previous")
            else:
                if number == 4:
                    self.key(53)
                    assert not self.exists(self.target + "/new-0.txt")
                    self.paste(toolbar=True)
                    self.wait(lambda: self.find("Replace all 3", contains=True), "batch after toolbar Paste")
                self.key(36)
                self.wait(lambda: self.batch_is(self.target, "incoming"), "all files replaced")
                final = f"Replaced {'all ' if number == 5 else ''}{size} files"
                self.wait(lambda: self.visible(final), "group completion")
                self.click_button("Undo")
                self.wait(lambda: self.read(self.existing) == "previous", "undo batch")
                assert self.batch_is(self.source, "incoming")
        elif number in (7, 8):
            self.checked(f"rm {q(self.incoming)} && mkdir {q(self.incoming)}")
            self.write(self.incoming + "/first.md", "incoming")
            if number == 8:
                self.checked(f"rm {q(self.existing)} && mkdir {q(self.existing)}")
                self.write(self.incoming + "/second.md", "incoming")
                self.write(self.existing + "/first.md", "previous")
                self.write(self.existing + "/second.md", "incoming")
                self.checked(f"touch -r {q(self.incoming + '/second.md')} {q(self.existing + '/second.md')}")
            self.select_source()
            self.paste()
            if number == 7:
                self.shot_state("mixed", "A folder and a file")
                self.click_button("Replace the file with this folder")
                self.wait(lambda: self.read(self.existing + "/first.md") == "incoming", "folder replaced file")
                self.wait(lambda: self.visible("Replaced"), "folder replacement completed")
            else:
                self.shot_state("folders", "Combine them into one folder")
                self.click_button("Combine them into one folder")
                self.shot_state("inside-folders", "Same size and date")
                self.click_button("Replace all 2")
                self.wait(lambda: self.read(self.existing + "/first.md") == "incoming", "first folder child")
                self.wait(lambda: not self.exists(self.incoming), "empty source folder moved")
                self.shot_state("combined", "Combined the two")
                self.click_button("Undo")
                self.wait(lambda: self.read(self.incoming + "/second.md") == "incoming", "restored folder child")
                self.wait(lambda: self.visible("Everything is back where it was."), "folder Undo completed")
                assert self.read(self.existing + "/first.md") == "previous"
        else:
            self.select_source(copy=number == 3)
            if number == 10:
                self.checked(f"rm {q(self.incoming)}")
            if number == 11:
                self.write(self.incoming + ".saving", "editor atomic save")
                self.checked(f"mv {q(self.incoming + '.saving')} {q(self.incoming)}")
            if number == 13:
                self.checked(f"chflags uchg {q(self.existing)}")
            self.paste(route={3: "row", 11: "control", 12: "pane"}.get(number))
            if number == 10:
                self.shot_state("missing-before-paste", "Nothing to paste")
                assert self.read(self.existing) == "previous"
                return
            self.wait(lambda: self.visible("Replace the one in"), "replacement choices")
            assert self.read(self.existing) == "previous"
            if number == 12:
                self.checked(f"rm {q(self.existing)}")
                self.shot_state("destination-gone", "Nothing is in the way any more")
                self.click_button("Move it here")
                self.wait(lambda: self.read(self.existing) == "incoming", "file moved")
                self.wait(lambda: self.visible("Moved"), "move completed")
                assert not self.exists(self.incoming)
                return
            if number == 14:
                self.checked(f"rm {q(self.incoming)}")
                self.shot_state("source-gone", "is no longer in")
                self.click_button("OK")
                assert self.read(self.existing) == "previous"
                return
            if number == 13:
                self.shot_state("locked", "It’s locked")
                self.key(36)
                self.wait(lambda: self.exists(self.target + "/cover-notes (2).txt"), "locked version kept")
                self.wait(lambda: self.visible("Both versions are there now."), "keep both completed")
                assert self.read(self.existing) == "previous"
                self.checked(f"chflags nouchg {q(self.existing)}")
                return
            if number == 11:
                self.shot_state("edited", "Edited after you cut it")
            else:
                self.capture("review")
            self.click_button("Replace the one in")
            self.assert_replaced("editor atomic save" if number == 11 else "incoming", copied=number == 3)
            if number == 9:
                self.capture("replaced")
            if number == 9:
                self.click_button("Undo")
                self.wait(lambda: self.read(self.existing) == "previous" and self.read(self.incoming) == "incoming",
                          "both original versions")
                self.shot_state("undo", "Both files are back where they were.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vm")
    parser.add_argument("--standalone-zip", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--themes", default="daybreak,sovereign")
    parser.add_argument("--states", default=",".join(map(str, range(1, 15))),
                        help="comma-separated state numbers; 25 also checks the window's frame does not "
                             "change when the sheet opens, 26 is one clash with Keep both, 27 one clash "
                             "with Don't move it")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    walk = ReplacementWalk(args.vm, args.out)
    walk.prepare(args.standalone_zip)
    for theme in args.themes.split(","):
        walk.theme = theme
        walk.settings(theme)
        for number in map(int, args.states.split(",")):
            try:
                walk.state(number)
                walk.record(f"{theme} state {number}", True)
            except (RuntimeError, AssertionError) as error:
                walk.record(f"{theme} state {number}", False, str(error))
                walk.capture("failed")
            finally:
                if not walk.quit():
                    raise RuntimeError("RichFiles did not quit in the guest")
    previous.run([HERE / "guest.sh", args.vm, "--pull",
                  "/Users/admin/Library/Logs/RichOS/richfiles-timing.jsonl", args.out / "timing.jsonl"])
    return 0 if walk.checks and all(check["ok"] for check in walk.checks) else 1


if __name__ == "__main__":
    sys.exit(main())
