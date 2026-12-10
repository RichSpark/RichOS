#!/usr/bin/env python3
"""window-close-walk.py — closing the RichOS window and quitting RichOS never crash, in the guest.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT --wait 600 -- \\
      window-close-walk.py --out DIR --expect-sha SHA [--rounds N] [--steps a,b,c]

The bundle needs RichCleaner's tools (branch-bundle.sh --cleaner, or a release zip).

THE QUESTION (the report this walk was written for): he closed the RichOS window after turning RichCleaner on,
RichOS aborted in the same second (EXC_CRASH SIGABRT, a foreign exception in tao's event loop) and
macOS then asked whether to reopen its windows. This walk does what he did, on the real app, and
then does it again and again.

STEPS (in the guest, never on the host's screen, CEO section 65):
  identity, first-run   as rail-walk.py
  cleaner-on   RichCleaner is on: RichOS is quit, `cleaner_on` is written into its settings file as
               RichCleaner's own Turn on writes it, and RichOS is started again, which builds
               RichCleaner's hidden panel (its log says "startup panel ready"). The setup sheet is
               not walked: it asks for Accessibility in System Settings, which a guest does not give
  close        the RichOS window is closed with a real click on its red button, with RichCleaner on
               (its hidden panel exists). RichOS may quit or stay with no window; it must not crash
  rounds       --rounds times (default 3), alternating: RichOS is started again and its window closed
               with the red button; RichOS is started again and quit with its own Quit
  reopen       RichOS, running, is ended the way a crash ends it (SIGABRT to its own process) and
               started again, twice: macOS must not ask "Do you want to try to reopen its windows
               again?" (read off the screen 4 s and 12 s after each start), and RichOS's window comes
Every close and quit records whether the process is still there, every crash report the guest wrote
for richos-tauri since the walk began (copied whole into --out) and the app's own last lines. A crash
report, or a line saying Rust could not catch a foreign exception, fails the step.
Exit 0 when every step passes.
"""
import argparse
import importlib.util
import json
import shlex
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest, relaunch  # noqa: E402

_spec = importlib.util.spec_from_file_location('rail_walk', HERE / 'rail-walk.py')
rail = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(rail)
StepFailed = rail.StepFailed
command = rail.command

STEPS = ['identity', 'first-run', 'cleaner-on', 'close', 'rounds', 'reopen']
REPORTS = '~/Library/Logs/DiagnosticReports'
WINDOWS = 'tell application "System Events" to tell process "RichOS" to get name of every window'


class Walk(rail.Walk):
    def __init__(self, a):
        super().__init__(a)
        self.log = self.payload + '/app.log'
        self.began = self.payload + '/window-close-walk.began'
        guest(self.vm, 'touch ' + shlex.quote(self.began))

    # --- what the guest holds ------------------------------------------------------------------
    def app_pid(self):
        """The RichOS process itself (LaunchServices' child), never one of its helpers."""
        rows = guest(self.vm, 'ps -axo pid=,ppid=,comm=')
        for line in rows.splitlines():
            parts = line.split(None, 2)
            if len(parts) == 3 and parts[1] == '1' and self.payload in parts[2] and parts[2].endswith('/richos-tauri'):
                return int(parts[0])
        return None

    def crash_reports(self):
        """Every richos-tauri crash report written since the walk began, copied into --out."""
        names = guest(self.vm, f'find {REPORTS} /Library/Logs/DiagnosticReports -type f -name "richos-tauri*" '
                               '-newer ' + shlex.quote(self.began) + ' 2>/dev/null || true', 60).split()
        for name in names:
            dest = self.out / Path(name).name
            if not dest.exists():
                command([HERE / 'guest.sh', self.vm, '--pull', name, dest], 60)
        return [Path(n).name for n in names]

    def log_tail(self, label):
        text = guest(self.vm, 'tail -c 60000 ' + shlex.quote(self.log) + ' 2>/dev/null || true', 60)
        (self.out / (label + '.app.log')).write_text(text)
        return text

    def after(self, label, pid):
        """What a close or a quit left: the process, crash reports, the app's own last lines."""
        gone_after = None
        began = time.monotonic()
        while time.monotonic() - began < 20:
            if guest(self.vm, f'kill -0 {pid} 2>/dev/null && echo alive || true') != 'alive':
                gone_after = round(time.monotonic() - began, 1)
                break
            time.sleep(1)
        time.sleep(8)  # ReportCrash writes its report a few seconds after the process is gone
        text = self.log_tail(label)
        ev = {'pid': pid, 'process_gone_after_s': gone_after, 'crash_reports': self.crash_reports(),
              'foreign_exception_line': 'foreign exception' in text,
              'objc_throw_lines': [l[:400] for l in text.splitlines() if 'OBJC-THROW' in l][-5:],
              'last_lines': [l[:300] for l in text.splitlines() if l.startswith('[richos]')][-6:],
              'window_close_log': guest(self.vm, 'tail -n 2 ' + shlex.quote(self.home + '/Library/Logs/RichOS/window-close.log')
                                        + ' 2>/dev/null || true')}
        self.shot(label + '.png')
        self.facts[label] = ev
        self.save()
        if ev['crash_reports'] or ev['foreign_exception_line']:
            raise StepFailed('RichOS crashed: ' + json.dumps(ev))
        return ev

    def close_main(self, label):
        pid = self.app_pid()
        if not pid:
            raise StepFailed('RichOS is not running before the close')
        self.script('tell application "RichOS" to activate')
        time.sleep(1)
        box = self.script('tell application "System Events" to tell process "RichOS" to get {position, size} of '
                          '(first button of window "RichOS" whose subrole is "AXCloseButton")')
        x, y, w, h = (int(float(v)) for v in box.split(','))
        self.pointer(x + w // 2, y + h // 2)
        return self.after(label, pid)

    def start_again(self, label):
        """RichOS started again as run.sh started it, its output kept in a file of its own."""
        if self.app_pid():
            raise StepFailed('RichOS is still running; this walk starts it again only once it is gone')
        got = relaunch(self.vm)
        self.log = got['log']
        end = time.monotonic() + 90
        while time.monotonic() < end:
            try:
                if 'RichOS' in self.script(WINDOWS):
                    time.sleep(6)  # the opening plays out and the page takes over
                    return got['pid']
            except (StepFailed, RuntimeError):
                pass
            time.sleep(2)
        self.log_tail(label + '-no-window')
        raise StepFailed('RichOS showed no window within 90 s of being started again')

    # --- steps -----------------------------------------------------------------------------------
    def cleaner_on(self):
        """RichCleaner on, as its Turn on leaves it: `cleaner_on` in the app's settings file, written
        while RichOS is not running. RichOS then builds RichCleaner's hidden panel as it starts."""
        ev = {}
        pid = self.app_pid()
        if pid:
            guest(self.vm, "osascript -e 'tell application id \"com.richos.app\" to quit'", 60)
            ev['quit_before'] = self.after('cleaner-on-quit', pid)
        config = self.data + '/config.json'
        edit = ('import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["cleaner_on"]=True; c["cleaner_set_up"]=True; '
                'json.dump(c,open(p,"w"),indent=2); print(c["cleaner_on"])')
        ev['written'] = guest(self.vm, 'python3 -c ' + shlex.quote(edit) + ' ' + shlex.quote(config), 60)
        self.start_again('cleaner-on')
        text = self.log_tail('cleaner-on')
        ev['log'] = [l[:300] for l in text.splitlines() if 'RichCleaner' in l][-6:]
        self.facts['cleaner_on'] = ev
        self.save()
        if not any('startup panel ready' in l for l in ev['log']):
            raise StepFailed('RichOS did not build RichCleaner\'s panel as it started: ' + json.dumps(ev))
        return ev

    def close(self):
        return self.close_main('close')

    def rounds(self):
        ev = []
        for n in range(1, self.a.rounds + 1):
            label = f'round-{n}'
            pid = self.app_pid()
            if pid:  # RichOS stayed, with no window: its own Quit ends it before the next start
                guest(self.vm, "osascript -e 'tell application id \"com.richos.app\" to quit'", 60)
                ev.append({'round': n, 'quit_of_resident': self.after(label + '-resident-quit', pid)})
            pid = self.start_again(label)
            if n % 2:
                ev.append({'round': n, 'how': 'red button', **self.close_main(label + '-close')})
            else:
                guest(self.vm, "osascript -e 'tell application id \"com.richos.app\" to quit'", 60)
                ev.append({'round': n, 'how': 'Quit', **self.after(label + '-quit', pid)})
        return ev


    def reopen(self):
        ev = []
        for n in (1, 2):
            pid = self.app_pid()
            if not pid:
                pid = self.start_again(f'reopen-{n}-before')
            guest(self.vm, f'kill -ABRT {pid}')
            time.sleep(8)
            row = {'aborted_pid': pid, 'asked': []}
            try:
                row['new_pid'] = self.start_again(f'reopen-{n}')
            except StepFailed as exc:
                row['no_window'] = str(exc)[:300]
            for wait in (4, 8):
                time.sleep(wait)
                frame = f'reopen-{n}-{len(row["asked"])}.png'
                self.shot(frame)
                row['asked'].append(self.ocr(frame, 'reopen its windows'))
            ev.append(row)
            self.facts['reopen'] = ev
            self.save()
            if any(row['asked']) or 'no_window' in row:
                raise StepFailed('after RichOS was ended abruptly, macOS asked to reopen its windows or no window came: ' + json.dumps(ev))
        return ev

def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True)
    p.add_argument('--rounds', type=int, default=3)
    p.add_argument('--steps', default=','.join(STEPS))
    a = p.parse_args()
    steps = a.steps.split(',')
    bad = [s for s in steps if s not in STEPS]
    if bad:
        p.error('unknown step(s): ' + ', '.join(bad))
    walk = Walk(a)
    report = {'vm': a.vm, 'expect_sha': a.expect_sha, 'steps': []}
    ok = True
    for step in steps:
        began = time.monotonic()
        row = {'step': step}
        try:
            row['evidence'] = getattr(walk, step.replace('-', '_'))()
            row['outcome'] = 'PASS'
        except (StepFailed, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
            row['outcome'] = 'FAIL'
            row['detail'] = str(exc)[:6000]
            ok = False
        row['seconds'] = round(time.monotonic() - began, 1)
        report['steps'].append(row)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(f"{step}: {row['outcome']}" + (f" - {row.get('detail')}" if row['outcome'] != 'PASS' else ''), flush=True)
        if not ok:
            break
    # A test instance is closed when the test ends (CEO section 54): its own Quit, read back.
    pid = walk.app_pid()
    if pid:
        guest(a.vm, "osascript -e 'tell application id \"com.richos.app\" to quit' 2>/dev/null || true", 60)
        time.sleep(5)
    print('RichOS process at the end: ' + str(walk.app_pid()), flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
