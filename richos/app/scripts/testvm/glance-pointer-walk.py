#!/usr/bin/env python3
"""glance-pointer-walk.py - RichGlance's crosshair over a password and a keychain window, on the real app.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  swiftc -O glance-scroll-fixture.swift -o CaptureProbe
  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      glance-pointer-walk.py --probe CaptureProbe --out DIR [--dark]

macOS's own dialogs keep their arrow: when the pointer has come to rest inside one, the dialog can
put the arrow back over RichGlance's crosshair a moment later. So every arrival here is a mouse
that comes from outside, crosses one edge and stops (hid-move.py's reports), and the pointer macOS
shows is read every 20 ms from before the move until 1.5 s after it. From the moment the mouse has
stopped, one reading of anything else than the crosshair fails the arrival, however short. What was
shown between the edge and the stop is written down too (`crossing`).

  region   over a password window and a keychain window: 4 points inside each edge and in the
           password field, each at 150, 600 and 3000 points a second. The pointer must rest as a
           crosshair and RichGlance's two guide lines must run through it (measured in a picture of
           the screen, outside the dialog)
  window   Space, then the same places once: an arrow, and Return captures that whole dialog, which
           stays open and unanswered
  normal   a TextEdit window picked and captured, then an area of 500 x 350 points drawn and captured

The dialogs ask for nothing real: a script that wants to run `true` as an administrator and a
keychain item this walk makes in the disposable guest. Nothing is typed into them; each is closed
with Cancel or Deny. Evidence in --out: pointer.json, one picture per arrival and the captures.
Exit 0 only when every arrival and capture passed. Added with the nightly 178 walk.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / 'qa' / 'lib'))
import qaimg  # noqa: E402
from relaunch import guest  # noqa: E402

_spec = importlib.util.spec_from_file_location('conversation_walk', HERE / 'conversation-walk.py')
conversation = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(conversation)
adopt_walk, StepFailed = conversation.adopt_walk, conversation.StepFailed

HOME = '/Users/admin'
SPEEDS = (150, 600, 3000)
INSIDE, OUTSIDE = 4, 140
# What macOS shows now: size and hot spot tell its crosshair and its arrow apart. The arrow's are read once
# with the pointer at rest on the desktop (its argument), the crosshair's from macOS's own.
CURSOR = '''ObjC.import('AppKit');
function sign(c) {
  try { var h = c.hotSpot, s = c.image.size; return [s.width, s.height, h.x, h.y].join(','); } catch (e) { return 'none'; }
}
function run(argv) {
  var names = {}, seen = [], last = null, start = Date.now();
  if (!argv.length) return sign($.NSCursor.currentSystemCursor);
  names[argv[0]] = 'arrow';
  names[sign($.NSCursor.crosshairCursor)] = 'crosshair';
  while (Date.now() - start < Number(argv[1])) {
    var now = sign($.NSCursor.currentSystemCursor);
    if (now !== last) { seen.push([Date.now(), names[now] || now]); last = now; }
    delay(0.02);
  }
  seen.push([Date.now(), 'end']);
  return JSON.stringify(seen);
}'''
DIALOGS = {
    'password': ('try', 'do shell script "true" with administrator privileges', 'end try'),
    'keychain': ('try', 'do shell script "/usr/bin/security add-generic-password -a ray -s RayTest -w harmless -T /usr/bin/true; '
                        '/usr/bin/security find-generic-password -s RayTest -w"', 'end try'),
}


def arrivals(box, field):
    """[(place, from, to)] for a dialog BOX and its password FIELD, both (x, y, w, h)."""
    x, y, w, h = box
    third_x, third_y = x + round(w * 0.36), y + round(h * 0.36)
    return [('left', (x - OUTSIDE, third_y), (x + INSIDE, third_y)),
            ('right', (x + w + OUTSIDE, third_y), (x + w - INSIDE, third_y)),
            ('top', (third_x, max(30, y - OUTSIDE)), (third_x, y + INSIDE)),
            ('bottom', (third_x, y + h + OUTSIDE), (third_x, y + h - INSIDE)),
            ('field', (field[0] + field[2] // 2, y + h + OUTSIDE), (field[0] + field[2] // 2, field[1] + field[3] // 2))]


def readings(samples, began, ended, outside):
    """SAMPLES ([guest ms, pointer] at each change, then 'end') as [ms after the mouse stopped, pointer] and as
    [ms after it crossed the edge, pointer] until the stop. OUTSIDE is the share of the way before the edge."""
    if samples[0][0] > began or samples[-1][0] < ended + 1000:
        raise StepFailed('the pointer was not read over the whole move')
    crossed = began + (ended - began) * outside

    def part(since, until):
        inside = [[max(0, round(at - since)), kind] for at, kind in samples[:-1] if since < at <= until]
        before = [kind for at, kind in samples[:-1] if at <= since]
        return ([[0, before[-1]]] if before else []) + inside
    return part(ended, samples[-1][0]), part(crossed, ended)


def gold(rgb):
    """The guide lines' dashes, over a light window and over a dark one."""
    r, g, b = rgb
    return r > 120 and r - b > 70 and g - b > 35 and r >= g


def line_at(picture, at, across, skip):
    """Where RichGlance's line runs, looked for within 12 pixels of AT: the column (ACROSS 'x') or row
    (ACROSS 'y') with the most gold pixels outside the SKIP boxes, and how many the best one farther than
    2 pixels away has. None when no line is there."""
    length = picture.h if across == 'x' else picture.w
    limit = picture.w if across == 'x' else picture.h
    counts = {}
    for k in range(max(0, at - 12), min(limit, at + 13)):
        n = 0
        for j in range(28, length - 110 if across == 'x' else length, 1):
            x, y = (k, j) if across == 'x' else (j, k)
            if any(a - 2 <= x <= a + c + 2 and b - 2 <= y <= b + d + 2 for a, b, c, d in skip):
                continue
            n += gold(picture.at(x, y))
        counts[k] = n
    best = max(counts, key=counts.get)
    if counts[best] < 60:
        return None
    return {'at': best, 'pixels': counts[best], 'next': max([n for k, n in counts.items() if abs(k - best) > 2] or [0])}


class GlancePointerWalk(conversation.ConversationWalk):
    def __init__(self, a):
        adopt_walk.Walk.__init__(self, a)
        self.company = self.home + '/' + a.company
        self.rows, self.problems, self.arrow = [], [], 'none'

    def g(self, command, timeout=60):
        return guest(self.vm, command, timeout)

    def key(self, code, *extra):
        self.g(shlex.join(['/usr/bin/python3', '-B', HOME + '/hid-key.py', str(code), *extra]))

    def note(self, problem):
        self.problems.append(problem)
        print('PROBLEM ' + problem, flush=True)

    def picture(self, name):
        self.g('screencapture -x -C %s/shot.png' % HOME)
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--pull', HOME + '/shot.png', self.out / (name + '.png')], 60)
        return self.out / (name + '.png')

    def prepare(self):
        for tool in ('hid-key.py', 'hid-move.py', 'tcc-grant.py', 'capture-consent.py'):
            adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', HERE / tool, HOME + '/' + tool], 60)
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', self.a.probe, HOME + '/CaptureProbe'], 60)
        self.g('chmod +x %s/CaptureProbe; printf %%s %s > %s/cursor.js' % (HOME, shlex.quote(CURSOR), HOME))
        app = self.g('find %s -maxdepth 1 -name "*.app" -type d' % shlex.quote(self.payload)).splitlines()[0]
        files = app + '/Contents/Applications/RichFiles.app'
        self.g('/usr/bin/python3 -B %s/capture-consent.py' % HOME)
        for bundle in (app, files, files + '/Contents/Applications/RichGlance.app'):
            self.g('/usr/bin/python3 -B %s/tcc-grant.py %s --service ScreenCapture' % (HOME, shlex.quote(bundle)), 120)
        self.ax('click', '--id', 'nr-glance', '--first')
        time.sleep(4)
        self.arrow = self.g('/usr/bin/python3 -B %s/hid-move.py 60,300 60,500 >/dev/null; sleep 1; osascript -l JavaScript %s/cursor.js' % (HOME, HOME))
        print('the arrow on the desktop: ' + self.arrow, flush=True)
        if self.arrow == 'none':
            raise StepFailed('macOS does not say which pointer it shows')
        for name, script in DIALOGS.items():
            self.g(shlex.join(['osacompile', '-o', '%s/Ask-%s.app' % (HOME, name), *[w for line in script for w in ('-e', line)]]))
        self.g("printf 'A harmless note for the picture.\\n' > %s/note.txt; killall NotificationCenter || true; "
               'open -a TextEdit %s/note.txt; sleep 3' % (HOME, HOME))

    def capture_mode(self, first=False):
        """RichGlance's capture started by its shortcut, Control-Shift-C, in Region mode."""
        self.key(8, '--ctrl', '--shift', '--char', '43')
        time.sleep(2)
        if first:
            self.g('for i in 1 2 3 4 5 6 7 8; do %s/CaptureProbe approve-capture-reminder; sleep 0.4; done' % HOME)
        if not self.g('pgrep -f RichGlance.app || true'):
            raise StepFailed('Control-Shift-C started no RichGlance')

    def leave_capture(self):
        for _ in range(3):
            self.key(53, '--char', '1b')
            time.sleep(0.6)

    def dialog(self):
        """The asking window's box and its password field's, as macOS draws them."""
        script = ('tell application "System Events" to tell process "SecurityAgent" to get {position, size} of window 1 & '
                  '{position, size} of (first text field of window 1 whose subrole is "AXSecureTextField")')
        end = time.monotonic() + 25
        while True:
            try:
                numbers = [int(n) for n in self.g('osascript -e ' + shlex.quote(script)).replace('{', '').replace('}', '').split(',')]
                if len(numbers) == 8:
                    return tuple(numbers[:4]), tuple(numbers[4:])
            except (RuntimeError, ValueError) as exc:
                said = str(exc)
            if time.monotonic() > end:
                raise StepFailed('no password window: ' + self.g('osascript -e \'tell application "System Events" to tell process '
                                                                 '"SecurityAgent" to get entire contents of window 1\' 2>&1 || true')[:900] + said[-200:])
            time.sleep(1)

    def arrive(self, dialog, mode, place, start, stop, speed, box):
        path = ((stop[0] - start[0]) ** 2 + (stop[1] - start[1]) ** 2) ** 0.5
        took = 0.25 + path / speed
        moved = [json.loads(line) for line in self.g(
            'cd %s; osascript -l JavaScript cursor.js %s %d > cursor.out & cd %s; sleep 0.6; '
            '/usr/bin/python3 -B hid-move.py %d,%d %d,%d --speed %d; wait; cat cursor.out'
            % (HOME, self.arrow, round((0.6 + took + 1.9) * 1000), HOME, *start, *stop, speed)).splitlines()]
        seen, crossing = readings(moved[1], moved[0]['start'] * 1000, moved[0]['end'] * 1000, OUTSIDE / path)
        name = '%s-%s-%s-%d' % (dialog, mode, place, speed)
        shot = self.picture(name)
        want = 'crosshair' if mode == 'region' else 'arrow'
        row = {'dialog': dialog, 'mode': mode, 'place': place, 'speed': speed, 'measured_hz': moved[0].get('measured_hz'),
               'from': start, 'to': stop, 'pointer': seen, 'crossing': crossing, 'rests_as': seen[-1][1], 'shot': shot.name}
        ends = [at for at, _ in seen[1:]] + [1500]
        row['other_ms'] = sum(end - at for (at, kind), end in zip(seen, ends) if kind != want)
        row['ok'] = all(kind == want for _, kind in seen)
        if mode == 'region':
            picture = qaimg.load(str(shot))
            row['lines'] = {'x': line_at(picture, stop[0], 'x', [box]), 'y': line_at(picture, stop[1], 'y', [box])}
            row['lines_ok'] = all(line and abs(line['at'] - at) <= 1 and line['pixels'] > 3 * line['next']
                                  for line, at in zip(row['lines'].values(), stop))
            row['ok'] = row['ok'] and row['lines_ok']
        self.rows.append(row)
        (self.out / 'pointer.json').write_text(json.dumps(self.rows, indent=2) + '\n')
        print('%-42s %s%s' % (name, 'ok' if row['ok'] else 'NOT OK', '' if len(seen) == 1 and row['ok'] else ' ' + json.dumps([seen, row.get('lines')])), flush=True)
        if not row['ok']:
            self.note('%s: pointer %s, not the %s for %d ms; lines %s' % (name, seen, want, row['other_ms'], row.get('lines')))

    def captured(self, name, width, height):
        """Return pressed twice (choose, take): the picture on the clipboard is WIDTH x HEIGHT points."""
        self.picture(name + '-before')
        self.key(36, '--char', '0d')
        time.sleep(1.5)
        self.key(36, '--char', '0d')
        time.sleep(2.5)
        size = self.g('%s/CaptureProbe clipboard-size 2>&1; %s/CaptureProbe clipboard-write %s/taken.png 2>&1 || true' % (HOME, HOME, HOME))
        subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', HOME + '/taken.png', str(self.out / (name + '-taken.png'))], capture_output=True, timeout=60)
        self.judge(name, size, width, height)

    def judge(self, name, size, width, height):
        """SIZE is CaptureProbe's own words, "661 × 433 px"."""
        got = [int(n) for n in size.split() if n.isdigit()][:2]
        row = {'capture': name, 'wanted': [width, height], 'clipboard': size[:80]}
        row['ok'] = len(got) == 2 and abs(got[0] - width) <= 2 and abs(got[1] - height) <= 2
        self.rows.append(row)
        (self.out / 'pointer.json').write_text(json.dumps(self.rows, indent=2) + '\n')
        print('%s: %s, wanted %d x %d' % (name, size[:80], width, height), flush=True)
        if not row['ok']:
            self.note('%s: the clipboard holds %s, not %d x %d' % (name, size[:80], width, height))

    def over(self, name, first):
        self.g("osascript -e 'set the clipboard to \"empty\"'")
        self.g('open %s/Ask-%s.app' % (HOME, name))
        box, field = self.dialog()
        self.capture_mode(first)
        try:
            places = arrivals(box, field)
            for speed in SPEEDS:
                for place, start, stop in places:
                    self.arrive(name, 'region', place, start, stop, speed, box)
            self.key(49, '--char', '20')
            time.sleep(1.5)
            for place, start, stop in places:
                self.arrive(name, 'window', place, start, stop, SPEEDS[1], box)
            self.captured(name + '-window', box[2], box[3])
            if not self.g('pgrep -f Ask-%s.app || true' % name):
                self.note(name + ': the window was answered by the capture')
        finally:
            self.leave_capture()
            button = 'Cancel' if name == 'password' else 'Deny'
            self.g('osascript -e ' + shlex.quote('tell application "System Events" to tell process "SecurityAgent" to click '
                                                 '(first button of window 1 whose name is "%s")' % button) + ' 2>&1 || true')
            time.sleep(2)
            left = self.g('pgrep -f Ask-%s.app || true' % name)
            if left:
                self.note('%s: its asker still runs' % name)

    def normal(self):
        self.g('open -a TextEdit; sleep 1')
        x, y, w, h = [int(n) for n in self.g('osascript -e \'tell application "System Events" to tell process "TextEdit" to get '
                                             '{position, size} of window 1\'').split(',')]
        self.g("osascript -e 'set the clipboard to \"empty\"'")
        self.capture_mode()
        self.key(49, '--char', '20')
        time.sleep(1.5)
        middle = (x + w // 2, y + h // 2)
        self.g('/usr/bin/python3 -B %s/hid-move.py %d,%d %d,%d' % (HOME, middle[0] - 80, middle[1], *middle))
        time.sleep(1)
        self.captured('textedit-window', w, h)
        self.leave_capture()
        self.g("osascript -e 'set the clipboard to \"empty\"'")
        self.capture_mode()
        self.g('%s/CaptureProbe drag 300 300 800 650' % HOME)
        time.sleep(1.5)
        self.captured('drawn-area', 500, 350)
        self.leave_capture()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--probe', type=Path, required=True, help='glance-scroll-fixture.swift, compiled')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--company', default='Acme')
    p.add_argument('--dark', action='store_true')
    a = p.parse_args()
    a.memory = False
    walk = GlancePointerWalk(a)
    try:
        walk.setup()
        if a.dark:
            adopt_walk.command([HERE / 'ax.sh', a.vm, 'tell application "System Events" to tell appearance preferences to set dark mode to true'], 60)
        walk.prepare()
        for n, name in enumerate(DIALOGS):
            walk.over(name, n == 0)
        walk.normal()
    except (StepFailed, RuntimeError, ValueError, IndexError, KeyError, qaimg.ImageError, subprocess.TimeoutExpired) as exc:
        walk.note('stopped: ' + str(exc)[-900:])
        try:
            walk.shot('stopped.png')
        except (StepFailed, subprocess.TimeoutExpired):
            pass
    finally:
        (a.out / 'pointer.json').write_text(json.dumps(walk.rows, indent=2) + '\n')
    region = [r for r in walk.rows if r.get('mode') == 'region']
    print('Region mode: %d arrivals, %d with the crosshair and the lines on it; Window mode: %d of %d with the arrow' % (
        len(region), sum(r['ok'] for r in region), sum(r['ok'] for r in walk.rows if r.get('mode') == 'window'),
        sum(r.get('mode') == 'window' for r in walk.rows)), flush=True)
    print('exit %d' % bool(walk.problems), flush=True)
    return 1 if walk.problems else 0


if __name__ == '__main__':
    sys.exit(main())
