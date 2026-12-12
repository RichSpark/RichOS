#!/usr/bin/env python3
"""richdesktop-walk.py: canvas_rects places each window where RichDesktop draws it in a
guest (a 1680 x 1050 canvas of five windows: Notes at 257..660, RichOS at 444..1181 and 358..861, read
off the frame), sweep_rect touches exactly the two members it names and not the window in front of
them, exposed_point refuses a wholly covered member, and rect reads Swift's CGRect encoding."""
import importlib.util
import sys
from pathlib import Path
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location(
    'rdwalk', Path(__file__).resolve().parents[1] / 'richdesktop-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


# Front to back as the workspace stores them: RichOS, RichFiles, Calculator, Draft, Notes.
FRAMES = [(300, 270, 1024, 700), (940, 520, 720, 448), (1440, 80, 198, 350), (640, 40, 720, 420), (40, 40, 560, 440)]
SURFACE = (0, 24, 1680, 942)
rects = walk.canvas_rects(FRAMES, SURFACE, 0.72)
notes, chat = rects[4], rects[0]
check('Notes lands at x 257..660 as drawn', abs(notes[0] - 257) <= 3 and abs(notes[0] + notes[2] - 660) <= 3, notes)
check('RichOS lands at x 444..1181, y 358..861 as drawn',
      abs(chat[0] - 444) <= 3 and abs(chat[0] + chat[2] - 1181) <= 3 and abs(chat[1] - 358) <= 4 and abs(chat[1] + chat[3] - 861) <= 4, chat)
check('an arranged canvas may scale up to 1', walk.canvas_rects(FRAMES, SURFACE, 1)[4][2] > notes[2])

(start, end), touched = walk.sweep_rect(rects, [4, 3])
check('a sweep over the two notes touches exactly Notes and Draft', sorted(touched) == [3, 4], (start, end, touched))
check('that sweep stays above the RichOS window in front of them', max(start[1], end[1]) < chat[1], (start, end))
(start, end), touched = walk.sweep_rect(rects, [0, 1])
check('a sweep over RichOS and RichFiles touches exactly those two', sorted(touched) == [0, 1], (start, end, touched))

covered = [(0, 0, 100, 100), (10, 10, 50, 50)]
check('a member wholly behind another has no exposed point', walk.exposed_point(covered, 1) is None)
check('no drag can touch only a wholly covered member and its cover', walk.sweep_rect(covered, [1, 0])[0] is None)
check('Swift CGRect encoding reads as x, y, w, h', walk.rect([[1, 2], [3, 4]]) == (1.0, 2.0, 3.0, 4.0))

desktop = walk.Walk("unused", Path("."))
with patch.object(walk.time, "sleep"), patch.object(desktop, "status_menu"):
    for reply, gone in (
        ((0, "absent"), True),
        ((0, ""), False),
        ((1, "guest not reached"), False),
        ((255, "absent"), False),
    ):
        with patch.object(desktop, "guest", return_value=reply):
            check(f"quit only accepts observed absence: {reply}", desktop.quit() == gone)
    for pgrep_exit, gone in ((1, True), (0, False), (2, False)):
        replies = []

        def guest(command):
            # SSH runs its one command string in the guest user's zsh.
            reply = walk.run(["/bin/zsh", "-f", "-c", f"pgrep() {{ return {pgrep_exit}; }}\n{command}"])
            replies.append(reply)
            return reply

        with patch.object(desktop, "guest", side_effect=guest):
            observed = desktop.quit()
        expected_reply = (0, "absent") if gone else (pgrep_exit, "")
        check(f"zsh quit probe with pgrep exit {pgrep_exit}",
              observed == gone and replies and all(reply == expected_reply for reply in replies), replies)

with patch.object(desktop, "nodes", return_value=[{"x": 0, "y": 0, "w": 10, "h": 10}]), \
     patch.object(desktop, "click", return_value=(255, "guest not reached")):
    check("Open View does not report a failed click as pressed", not desktop.press(walk.RD, "Open View"))

saved = {("TextEdit", "Notes.txt"): (100, 120, 500, 300), ("TextEdit", "Draft.txt"): (500, 200, 500, 300)}
moved = {("TextEdit", "Notes.txt"): (500, 520, 500, 300), ("TextEdit", "Draft.txt"): (580, 580, 500, 300)}
for name, move_exit, position, opened, restored in (
    ("windows moved and Return succeeded", 0, moved, True, True),
    ("move and Return both failed", 1, saved, False, False),
    ("move acknowledged without a change of position", 0, saved, True, False),
    ("windows moved but Return failed", 0, moved, False, False),
):
    desktop = walk.Walk("unused", Path("."))
    desktop.status_menu = desktop.shot = Mock()
    desktop.tree = Mock(return_value="Fixture")
    desktop.workspace = Mock(return_value={"savedViews": [{"name": "Fixture"}]})
    desktop.osa = Mock(return_value=(move_exit, ""))
    desktop.press = Mock(return_value=True)
    desktop.key = Mock(return_value=(0 if opened else 1, ""))
    desktop.frames = Mock(side_effect=[saved, position, saved])
    desktop.ocr = Mock(return_value=True)
    desktop.record = Mock()
    with patch.object(walk.time, "sleep"):
        desktop.saved_view({"after": saved, "titles": ["Notes.txt", "Draft.txt"]})
    verdict = next(args.args[1] for args in desktop.record.call_args_list
                   if args.args[0].startswith("Return in Saved Views"))
    check(name, verdict == restored and desktop.frames.call_count == (3 if restored else 2))

placed = dict(id="a", operation="sweepPlacement", outcome="complete", total=3, confirmed=3, workerMS=400)
handoff = dict(placed, operation="desktopHandoff", workerMS=421)
check("handoff timing excludes placement", walk.sweep_handoff_ms([placed, handoff]) == 21)
for change in (dict(id="b"), dict(confirmed=2), dict(outcome="issues")):
    check(f"unverified sweep rejected {change}", walk.sweep_handoff_ms([placed, dict(handoff, **change)]) is None)

for x, saved_x, valid in ((-959, -959, True), (1919, 1919, True), (1919, -959, False),
                          (-958, -958, False), (1918, 1918, False), (1920, 1920, False)):
    state = f"{x}, 957, 960, 610, false"
    check(f"parking at {x} saved at {saved_x}",
          walk.parked_at_recorded_edge(state, (960, 610), (saved_x, 957, 960, 610)) == valid)

# A record dropped at lock is a failure even if the app recreates it on unlock.
icons = {"Mail": 1, "Calendar": 2, "Notes": 3}
for label, during, after, expected in (
    ("same icons", icons, icons, True),
    ("lost while locked", {}, icons, False),
    ("new identity after unlock", icons, dict(icons, Mail=4), False),
):
    desktop = walk.Walk("unused", Path("."))
    desktop.record = Mock()
    desktop.shot = Mock()
    desktop.osa = Mock(return_value=(0, ""))
    desktop.guest = Mock(side_effect=[(0, str(state)) for state in (False, True, True, False)])
    desktop.lock_compact_windows(icons, Mock(side_effect=[during, after]))
    results = [call.args[1] for call in desktop.record.call_args_list]
    check("compact lock: " + label, len(results) == 2 and all(results) == expected, results)

# A visible sibling, replacement process or successful click alone is insufficient.
for label, after, diagnostic, expected in (
    ("same process and restored size", "42, 460, 185, 1000, 650, false", True, True),
    ("new process", "43, 460, 185, 1000, 650, false", True, False),
    ("still parked", "42, -999, 943, 1000, 650, false", True, False),
    ("minimized", "42, 460, 185, 1000, 650, true", True, False),
    ("different size", "42, 460, 185, 400, 320, false", True, False),
    ("no evidence of companion recovery", "42, 460, 185, 1000, 650, false", False, False),
):
    desktop = walk.Walk("unused", Path("."))
    desktop.record = Mock()
    desktop.shot = Mock()
    desktop.nodes = Mock(return_value=[{"x": 20, "y": 40, "w": 50, "h": 50}])
    desktop.click = Mock(return_value=(0, ""))
    desktop.osa = Mock(side_effect=[
        (0, ""), (0, "42, 120, 90, 1000, 650, false"), (0, ""),
        (0, "42, -999, 943, 1000, 650, false"), (0, after),
    ])
    sample = '{"operation":"desktopReopen","outcome":"complete","compactReason":"runningWindow","confirmed":1}'
    desktop.guest = Mock(side_effect=[
        (0, ""), (0, ""), (0, ""), (0, '{"width":1920,"height":1080}'), (0, ""),
        (0, sample) if diagnostic else (1, ""),
    ])
    with patch.object(walk, "run", return_value=(0, "")), patch.object(walk.time, "monotonic", side_effect=[0, 13]):
        desktop.compact_recovery(Path("RichDesktop.app"))
    results = [call.args[1] for call in desktop.record.call_args_list]
    check("Mail recovery: " + label, len(results) == 3 and all(results) == expected, results)
    desktop.click.assert_called_once_with(45, 65)

print('richdesktop-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
