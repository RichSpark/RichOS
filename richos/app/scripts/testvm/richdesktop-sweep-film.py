#!/usr/bin/env python3
"""richdesktop-sweep-film.py — film RichDesktop's three-window sweep in a guest, visit by visit.

Run it as the command of run-walk.py in a fresh 1920 x 1080 guest, with a signed RichDesktop.app
(the one inside a candidate's RichOS.app/Contents/Applications, or a standalone package):

  TESTVM_DISPLAY=1920x1080 run-walk.py --no-app --engine "" --home EMPTY_DIR --report REPORT.json -- \\
      richdesktop-sweep-film.py --app RichDesktop.app --out DIR [--visits 3] [--click]

It sets up the same fixture as Codex's sweep films of 2026-12-12 (evidence
richdesktop-sweep-reveal-20261212-d2f388ce, quiet.py and flight.py): Calendar, Notes and Mail with a
loopback account (mail-account.sh), each window placed at a known native frame, compacted with
Control-Option-R and a drag of its right edge, its icon resized and moved to a known spot. Then, for
each visit, it samples the host CPU once (reserve.py's own in-process sampler, no top), starts
`screencapture -v` in the guest, arms the sweep with Control-Option-S, drags the same rectangle over
the three icons and waits until all three live windows are in front of the canvas, pulls the film
back as sweep-N.mov, pictures the view and Steps Out from RichDesktop's menu. After each Step Out it
checks the three icons came back where they were and every window is at its ORIGINAL size again,
parked with one point showing (x + width == 1), not minimized.

--click adds one more visit after the filmed ones: richdesktop-sweep-click.js clicks the window that
is not frontmost at the first moment all three are in front of the canvas, and the walk checks that
the clicked app is then frontmost (the click landed in the right window). That visit is filmed too
(click-visit.mov) but is not one of the onset visits.

Read the films with ../qa/sweep-reveal-frames.py. The guest's RichDoctor timing rows
(timing.jsonl: release, placement and handoff per sweep) and RichDesktop's log (trace.txt) are pulled
at the end. RichDesktop is quit from its own menu and its process confirmed gone.

Writes DIR/assertions.json (every check, a failed one recorded and the walk goes on), DIR/*.png,
DIR/sweep-N.mov, DIR/capacity-N.json, DIR/click.json, DIR/timing.jsonl, DIR/trace.txt and
DIR/guest-signature.txt. Exit 0 when every check passed, 1 when one failed, 2 for a bad argument
(given before the guest is touched). Nothing plays sound: screencapture records no audio here.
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
ROOT = '/Users/admin/sweep-film'
SWEEP_FROM, SWEEP_TO = (1260, 175), (1820, 840)
# name, native frame (x, y, w, h), icon destination, icon size: Codex's quiet.py fixture.
FIXTURE = (('Calendar', (120, 120, 960, 610), (1300, 540), (265, 245)),
           ('Mail', (275, 130, 930, 560), (1330, 220), (380, 290)),
           ('Notes', (100, 80, 850, 580), (1600, 620), (166, 175)))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--app', type=Path, required=True, help='signed RichDesktop.app on this Mac')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--visits', type=int, default=3, help='filmed sweeps (default 3)')
    p.add_argument('--seconds', type=int, default=15, help='length of each film (default 15)')
    p.add_argument('--click', action='store_true', help='one more visit with a click right after the sweep')
    a = p.parse_args()
    if a.app.suffix != '.app' or not (a.app / 'Contents' / 'MacOS').is_dir():
        p.error(f'--app {a.app}: not an app bundle (no Contents/MacOS)')
    if a.visits < 1:
        p.error('--visits must be 1 or more')
    Film(a).run()


class Film:
    def __init__(self, a):
        self.a, self.vm, self.out = a, a.vm, a.out
        self.out.mkdir(parents=True, exist_ok=True)
        self.checks = []
        spec = importlib.util.spec_from_file_location('richdesktop_walk', HERE / 'richdesktop-walk.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.walk = module.Walk(self.vm, self.out)
        sys.path.insert(0, str(HERE))
        import reserve
        self.host_sample = reserve.host_sample

    # ------------------------------------------------------------------ guest plumbing
    def tool(self, name, *args, timeout=60):
        r = subprocess.run([str(HERE / name), self.vm, *map(str, args)], text=True, capture_output=True, timeout=timeout)
        if r.returncode:
            raise RuntimeError(f'{name}: {r.stdout[-300:]}\n{r.stderr[-300:]}')
        return r.stdout.strip()

    def guest(self, command, timeout=60):
        return self.tool('guest.sh', command, timeout=timeout)

    def osa(self, script, js=False):
        return self.guest(('osascript -l JavaScript -e ' if js else 'osascript -e ') + shlex.quote(script))

    def test(self, name, actual, expected):
        entry = dict(test=name, actual=actual, expected=expected, passed=actual == expected)
        self.checks.append(entry)
        (self.out / 'assertions.json').write_text(json.dumps(self.checks, indent=2) + '\n')
        print(json.dumps(entry), flush=True)

    def shot(self, name):
        try:
            self.tool('shot.sh', self.out / f'{name}.png', timeout=90)
        except RuntimeError as error:
            print(f'shot {name}: {error}', flush=True)

    def key(self, code, modifiers='--ctrl --opt'):
        self.guest(f'/usr/bin/python3 {ROOT}/hid-key.py {code} {modifiers}')

    def drag(self, start, end, rest=.35):
        self.tool('pointer-drag.sh', '%d,%d' % start, '%d,%d' % end, '--as-is', '--step', '13', '--rest', str(rest))

    def ax(self, name):
        text = self.osa(f'tell application "System Events" to tell process "{name}" to return '
                        '{position of window 1, size of window 1, value of attribute "AXMinimized" of window 1}')
        parts = text.split(', ')
        return tuple(int(float(v)) for v in parts[:4]) + (parts[4] == 'true',)

    def rows(self):
        return json.loads(self.osa("""ObjC.import('CoreGraphics');
            JSON.stringify(ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(17,0)))
              .map(w => [w.kCGWindowOwnerName, w.kCGWindowLayer, w.kCGWindowNumber,
                         [w.kCGWindowBounds.X, w.kCGWindowBounds.Y, w.kCGWindowBounds.Width, w.kCGWindowBounds.Height]]))""", True))

    def tiles(self):
        return {n: tuple(f) for o, layer, n, f in self.rows()
                if o == 'RichDesktop' and layer == 0 and 96 <= f[2] < 1350 and f[3] >= 96}

    def live_view(self):
        stack = self.rows()
        edge = next((i for i, (o, layer, _, f) in enumerate(stack)
                     if o == 'RichDesktop' and layer == 0 and f[2] > 1500 and f[3] > 750), None)
        if edge is None:
            return None
        return sorted(o for o, layer, _, f in stack[:edge] if layer == 0 and o in {'Mail', 'Calendar', 'Notes'})

    @staticmethod
    def until(read, done, seconds=6):
        deadline = time.monotonic() + seconds
        while True:
            try:
                state = read()
            except RuntimeError as error:
                state = str(error)
            if done(state) or time.monotonic() >= deadline:
                return state
            time.sleep(0.08)

    def hint(self, text):
        def tree():
            try:
                return self.tool('ax.sh', 'tree', '--app', 'RichDesktop', timeout=90)
            except RuntimeError:
                return ''
        if text not in self.until(tree, lambda value: text in value, 3):
            raise RuntimeError(f'RichDesktop never showed "{text}"')

    def front(self, name):
        self.osa(f'tell application "System Events" to tell process "{name}" to set frontmost to true')

    def dismiss(self, name, *buttons):
        for button in buttons:
            if f"title='{button}'" in self.tool('ax.sh', 'tree', '--app', name, timeout=90):
                self.tool('ax.sh', 'click', '--app', name, '--title', button, '--role', 'AXButton', timeout=90)
                time.sleep(1)

    # ------------------------------------------------------------------ fixture
    def resize_tile(self, number, edge, length):
        x, y, w, h = self.tiles()[number]
        if edge == 'right':
            self.drag((x + w - 2, y + h // 2), (x + length - 2, y + h // 2))
        else:
            self.drag((x + w // 2, y + h - 2), (x + w // 2, y + length - 2))
        frame = self.tiles()[number]
        if abs(frame[2 if edge == 'right' else 3] - length) > 8:
            raise RuntimeError(f'icon resize {edge} to {length} ended at {frame}')

    def compact(self, name, native, destination, size):
        self.front(name)
        x, y, w, h = native
        self.osa(f'tell application "System Events" to tell process "{name}"\nset size of window 1 to {{{w}, {h}}}\n'
                 f'set position of window 1 to {{{x}, {y}}}\nend tell')
        time.sleep(.32)
        x, y, w, h, _ = self.ax(name)
        before = self.tiles()
        self.key(15)
        self.hint('Drag a window edge or anywhere inside the window')
        self.drag((x + w - 2, y + h // 2), (x + 139, y + h // 2), rest=.45)
        now = self.until(self.tiles, lambda t: isinstance(t, dict) and len(t) == len(before) + 1, 7)
        if not isinstance(now, dict) or len(now) <= len(before):
            self.shot(f'{name}-compact-failure')
            raise RuntimeError(f'could not compact {name}: native frame {(x, y, w, h)}, icons {now}')
        number = next(iter(now.keys() - before.keys()))
        self.resize_tile(number, 'bottom', size[1])
        self.resize_tile(number, 'right', size[0])
        x, y, w, h = self.tiles()[number]
        self.drag((x + w // 2, y + h // 2), (destination[0] + w // 2, destination[1] + h // 2))

    def setup(self):
        self.guest(f'mkdir -p {ROOT}')
        for name in ('hid-key.py', 'tcc-grant.py', 'richdesktop-sweep-click.js'):
            self.tool('guest.sh', '--push', HERE / name, f'{ROOT}/{name}', timeout=90)
        target = f'{ROOT}/RichDesktop.app'
        self.tool('guest.sh', '--push', self.a.app, target, timeout=180)
        (self.out / 'guest-signature.txt').write_text(
            self.guest(f'codesign --verify --strict {target} && codesign -dvv {target} 2>&1 && '
                       f'/usr/libexec/PlistBuddy -c "Print :RichOSSuiteVersion" {target}/Contents/Info.plist') + '\n')
        self.guest(f'/usr/bin/python3 {ROOT}/tcc-grant.py {target} --service Accessibility')
        self.guest(f'open -a {target}; open -a Calendar')
        self.until(lambda: self.ax('Calendar'), lambda f: isinstance(f, tuple), 12)
        self.front('Calendar')
        self.dismiss('Calendar', 'Continue')
        print(self.tool('mail-account.sh', timeout=240), flush=True)
        time.sleep(.7)
        self.key(2)                                         # Control-Option-D: the Desktop
        self.guest('open -a Notes')
        self.until(lambda: self.ax('Notes'), lambda f: isinstance(f, tuple), 12)
        time.sleep(.8)
        self.dismiss('Notes', 'Continue', 'Cancel')
        for name, native, destination, size in FIXTURE:
            self.compact(name, native, destination, size)
        return {name: native[2:] for name, native, _, _ in FIXTURE}

    # ------------------------------------------------------------------ visits
    def capacity(self, label):
        try:
            sample = self.host_sample(1.0)
        except BlockingIOError as error:
            sample = {'unavailable': str(error)}
        sample['at'] = time.time()
        (self.out / f'capacity-{label}.json').write_text(json.dumps(sample, indent=2) + '\n')

    def film(self, name, body):
        remote = f'{ROOT}/{name}.mov'
        with (self.out / f'{name}-recorder.log').open('w') as log:
            recorder = subprocess.Popen([str(HERE / 'guest.sh'), self.vm,
                                         f'/usr/sbin/screencapture -x -C -v -V {self.a.seconds} {remote}'],
                                        stdout=log, stderr=subprocess.STDOUT)
            try:
                time.sleep(1.1)
                body()
            except Exception as error:
                self.test(f'{name}: the visit ran', str(error)[:300], 'complete')
            finally:
                recorder.wait(timeout=self.a.seconds + 20)
                try:
                    self.tool('guest.sh', '--pull', remote, self.out / f'{name}.mov', timeout=120)
                except RuntimeError as error:
                    self.test(f'{name}: film pulled back', str(error)[:300], 'pulled')

    def sweep(self):
        self.key(1)
        self.hint('Drag a rectangle around the windows you want')
        self.drag(SWEEP_FROM, SWEEP_TO, rest=.45)
        view = self.until(self.live_view, lambda v: v == ['Calendar', 'Mail', 'Notes'], 12)
        self.test('three live windows in front of the canvas', view, ['Calendar', 'Mail', 'Notes'])

    def click_sweep(self):
        self.key(1)
        self.hint('Drag a rectangle around the windows you want')
        js = f'osascript -l JavaScript {ROOT}/richdesktop-sweep-click.js'
        with subprocess.Popen([str(HERE / 'guest.sh'), self.vm, js], text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as watcher:
            time.sleep(.3)
            self.drag(SWEEP_FROM, SWEEP_TO, rest=.45)
            evidence = watcher.communicate(timeout=30)[0].strip()
        (self.out / 'click.json').write_text(evidence + '\n')
        try:
            clicked = json.loads(evidence.splitlines()[-1])
        except (ValueError, IndexError):
            clicked = {}
        self.test('click went in while all three windows were in front of the canvas', clicked.get('found'), True)
        time.sleep(1)
        self.test('the clicked app is frontmost', self.walk.frontmost(), clicked.get('target'))

    def step_out(self, label, icons, sizes):
        self.shot(f'view-{label}')
        self.test(f'{label}: Step Out from the menu', self.walk.status_menu('Step Out'), True)
        self.test(f'{label}: icons back where they were', self.until(self.tiles, lambda t: t == icons, 8), icons)
        after = {name: self.ax(name) for name in sizes}
        self.test(f'{label}: each window at its original size, parked on a one-point edge, not minimized',
                  {k: [w, h, x + w, mini] for k, (x, y, w, h, mini) in after.items()},
                  {k: [w, h, 1, False] for k, (w, h) in sizes.items()})

    def run(self):
        try:
            sizes = self.setup()
            icons = self.tiles()
            self.shot('before')
            for i in range(self.a.visits):
                label = f'sweep-{i + 1}'
                self.capacity(label)
                self.film(label, self.sweep)
                self.step_out(label, icons, sizes)
            if self.a.click:
                self.capacity('click-visit')
                self.film('click-visit', self.click_sweep)
                self.step_out('click-visit', icons, sizes)
            self.shot('returned')
        except Exception as error:
            self.test('walk step raised', repr(error)[:400], 'no exception')
        finally:
            for name, command in (('timing.jsonl', 'cat ~/Library/Logs/RichOS/richdesktop-timing.jsonl'),
                                  ('trace.txt', "/usr/bin/log show --last 15m --info --predicate "
                                                "'subsystem == \"app.richos.richdesktop\"' | tail -150")):
                try:
                    (self.out / name).write_text(self.guest(command, timeout=120) + '\n')
                except RuntimeError as error:
                    print(f'{name}: {error}', flush=True)
            self.shot('last')
            self.test('RichDesktop quit from its own menu and its process is gone', self.walk.quit(), True)
        failed = [c for c in self.checks if not c['passed']]
        print(f'{len(self.checks) - len(failed)} of {len(self.checks)} checks passed', flush=True)
        sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
