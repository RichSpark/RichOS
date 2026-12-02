#!/usr/bin/env python3
"""richdesktop-walk.py: canvas_rects places each window where RichDesktop draws it in a
guest (a 1680 x 1050 canvas of five windows: Notes at 257..660, RichOS at 444..1181 and 358..861, read
off the frame), sweep_rect touches exactly the two members it names and not the window in front of
them, exposed_point refuses a wholly covered member, and rect reads Swift's CGRect encoding."""
import importlib.util
import sys
from pathlib import Path
from unittest.mock import patch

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

print('richdesktop-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
