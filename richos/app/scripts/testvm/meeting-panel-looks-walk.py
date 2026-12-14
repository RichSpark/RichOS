#!/usr/bin/env python3
"""meeting-panel-looks-walk.py — every RichBrief popup state the packaged app can reach in the guest,
pictured in dark and in light, cropped to the panel's window, for a design round's side-by-side.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT --wait 600 -- \\
      meeting-panel-looks-walk.py --out DIR --expect-sha SHA --model WHISPER.bin

The bundle needs the capture companion (branch-bundle.sh --companion). Added with the round 124 build
(2026-12-03), so a popup design is checked on the real app rather than on its suite's stand-in page.

WHY IT EXISTS. meeting-walk.py proves the popup WORKS (prompt, record, stop, retry) and takes one
full-screen shot per step in whatever theme the guest is in. A design build needs each state LOOKED AT
in both themes, at the panel's own size. This walk reuses meeting-walk.py's guest set-up and its
stand-in for a call (mic-user.swift opening BlackHole 2ch; nothing is played aloud, CEO §53, §65) and
only adds the pictures.

STEPS (in the guest, never on the host's screen):
  identity, companion, audio, first-run   as meeting-walk.py
  looks     for dark, then light (the guest's appearance; the app follows the system theme live):
              call       another app takes the microphone: "Call detected in ...", Take Notes
              bar        Not this one: the voice bar
              starting   the bar brought back, Take Notes: "Starting..." (the recorder held stopped
                         while it is pictured, so the state lasts long enough for a shot)
              recording  "Recording meeting", Finish meeting and its time (it folds five seconds after it
                         opens; a run that pictures it after that reports it missed)
              folded     seven seconds later
              part       the recorder is killed while recording (meetings.rs: a non-zero exit while
                         Recording is capture_failed(..., recorded)): "Only part of this meeting was
                         recorded.", Try again, Not this one
              nothing    a new call whose meetings folder cannot be written, Take Notes: "Nothing
                         was recorded.", Try again
            Each picture is `<state>-<theme>.png` (the panel window's frame from System Events, else
            the accessibility tree; the top right of the screen when neither gives one) beside `<state>-<theme>-screen.png`,
            and `<state>-<theme>-card.png`, the card with 16 px round it, for `qa/beside.py` beside the
            round's own state from `qa/mockup-shot.js ... --pad 16`.
NOT REACHABLE HERE: the calendar prompt ("Starts in 1 minute.") needs a signed-in Google or Microsoft
calendar, which a guest has none of. The walk says so in looks.json rather than faking one.

Exit 0 when every step passes; a state the walk could not reach is recorded in looks.json and fails the
looks step.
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
_spec = importlib.util.spec_from_file_location('meeting_walk', HERE / 'meeting-walk.py')
meeting = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(meeting)

STEPS = ['identity', 'companion', 'audio', 'first-run', 'looks']
WINDOW = 'RichOS meeting notes'
# The panel window's room: the card plus its shadow (meeting-panel.js PAD); the fallback crop.
FALLBACK_W, FALLBACK_H = 520, 330
PAD_LEFT, PAD_TOP, PAD_RIGHT, PAD_BOTTOM = 24, 6, 10, 40   # meeting-panel.js PAD
LABDIR = meeting.LABDIR


def build(folders, guest):
    MeetingWalk, StepFailed = meeting.build_walk(folders, guest)
    command = folders.command

    class Walk(MeetingWalk):
        def screen_points(self):
            """The main screen's width in points, over the guest's shell (osascript there), not ax.sh:
            right after first-run the app is busy and an AppleScript through ax.sh's 20 s deadline
            timed out (the first run of this walk, 2026-12-03)."""
            out = self.g("osascript -l JavaScript -e 'ObjC.import(\"AppKit\"); $.NSScreen.mainScreen.frame.size.width'", 120)
            return float(out.strip().splitlines()[-1])

        def appearance(self, dark):
            """The guest's appearance, over its shell for the same reason; the app follows it live."""
            self.g("osascript -e 'tell application \"System Events\" to tell appearance preferences to set dark mode to "
                   + ('true' if dark else 'false') + "'", 120)
            time.sleep(3)

        def panel_frame(self):
            """The panel window's frame in points, or None when neither read gives one. System Events
            over the guest's shell first (well under a second); the accessibility tree search (about
            three seconds, long enough for the recording pill to fold) only when that has no answer."""
            pid = (getattr(self, 'settled', None) or {}).get('app_pid', '')
            if str(pid).isdigit():
                try:
                    out = self.g("osascript -e 'tell application \"System Events\" to tell (first process whose unix id is "
                                 + str(pid) + ") to get {position, size} of window \"" + WINDOW + "\"' 2>/dev/null || true", 30)
                    nums = [int(float(v)) for v in out.replace(' ', '').split(',') if v.strip().lstrip('-').replace('.', '').isdigit()]
                    if len(nums) == 4 and nums[2] and nums[3]:
                        return tuple(nums)
                except (RuntimeError, subprocess.TimeoutExpired, ValueError):
                    pass
            try:
                found = self.nodes('--title', WINDOW, '--role', 'AXWindow')
            except StepFailed:
                found = []
            for n in found:
                if n.get('w') and n.get('h'):
                    return int(n['x']), int(n['y']), int(n['w']), int(n['h'])
            return None

        def picture(self, state, theme, words=None, words_after=False):
            """The screen, the panel window cropped from it and the card itself with 16 px round it.
            The window's frame is read BEFORE the shot and used for the crop: read after it, the
            recording pill had already folded (the third run of this walk, 2026-12-03: a 145 px
            frame cropped from a picture of the open pill). It is read again after, and a change is
            recorded. `words_after` checks the words after the shot, for a state that changes on its
            own within seconds (the pill folds five seconds after it opens)."""
            name = f'{state}-{theme}'
            caught = self.panel_says(words, 10) if words and not words_after else None
            before = self.panel_frame()
            self.shot(name + '-screen.png')
            after = self.panel_frame()
            if words and words_after:
                caught = self.panel_says(words, 5)
            box = before or after
            s = self.scale
            if box is None:
                box = (int(self.screen_w / s) - FALLBACK_W, 0, FALLBACK_W, FALLBACK_H)
                how = 'top right of the screen (no window frame in the tree)'
            else:
                how = 'the panel window frame'
            x, y, w, h = box
            screen = self.out / (name + '-screen.png')
            crop = lambda out, cx, cy, cw, ch: command(  # noqa: E731
                [sys.executable, HERE.parent / 'qa' / 'frame.py', 'crop', screen, self.out / out,
                 round(cx * s), round(cy * s), round(cw * s), round(ch * s)], 60)
            crop(name + '.png', x, y, w, h)
            row = {'state': state, 'theme': theme, 'picture': name + '.png', 'frame_points': list(box), 'crop': how,
                   'frame_changed_during_shot': bool(before and after and before != after)}
            if how == 'the panel window frame':
                # The card sits in the window at meeting-panel.js PAD (left 24, top 6, right 10,
                # bottom 40); 16 px of the screen round it, as mockup-shot.js --pad 16 takes the round's.
                crop(name + '-card.png', x + PAD_LEFT - 16, y + PAD_TOP - 16, w - PAD_LEFT - PAD_RIGHT + 32,
                     h - PAD_TOP - PAD_BOTTOM + 32)
                row['card'] = name + '-card.png'
            if words:
                row['words'] = words
                row['words_on_screen'] = caught
            self.looks.append(row)
            (self.out / 'looks.json').write_text(json.dumps({'scale': s, 'states': self.looks,
                                                              'not_reachable': self.unreachable}, indent=2) + '\n')
            return caught

        def kill_capture(self):
            # The recorder, this walk's own process in the guest; `captur[e]` so the pattern never
            # matches the shell that carries it.
            out = self.g("pgrep -f 'richos-companion captur[e]' || true")
            pids = [l.strip() for l in out.splitlines() if l.strip().isdigit()]
            if pids:
                self.g('kill -KILL ' + ' '.join(pids))
            return pids

        def press_bar_back(self):
            # The bar's main part is a button whose aria-label is its accessible description.
            self.ax('click', '--title', 'Bring it back', '--contains', '--first', '--in', 'window', WINDOW)

        def wait_hidden(self, seconds=40):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                if not self.text_on_screen('Take Notes') and not self.text_on_screen('Try again') \
                        and not self.text_on_screen('Recording meeting'):
                    return True
                time.sleep(2)
            return False

        def one_theme(self, theme):
            self.appearance(theme == 'dark')
            missing = []
            # call
            before = self.log_has('ShowPrompt')
            self.start_mic()
            if not self.wait_log('ShowPrompt', 60, more_than=before):
                raise StepFailed(f'{theme}: no prompt after another app took the microphone')
            time.sleep(1.5)   # the card's 0.4 s entrance and 0.32 s swap
            if not self.picture('call', theme, 'Take Notes'):
                missing.append('call')
            # bar
            self.panel_press('Not this one')
            time.sleep(1.5)   # the 0.55 s fold and the bar's 0.25 s fade
            self.picture('bar', theme)
            # starting, recording, folded
            self.press_bar_back()
            time.sleep(1.2)
            starts = self.log_has('StartCapture')
            # "Starting..." lasts until the recorder says it is recording, under a second here, and a
            # shot takes seconds (the third and fourth runs caught it once in four). The recorder,
            # this walk's own process in the guest, is held stopped from the moment it appears
            # until the picture is taken, then continued.
            self.g(f'nohup sh -c \'for i in $(seq 1 1500); do p=$(pgrep -f "richos-companion captur[e]"); '
                   f'if [ -n "$p" ]; then kill -STOP $p; echo $p > {LABDIR}/held.pid; break; fi; sleep 0.01; done\' '
                   f'> /dev/null 2>&1 &')
            self.panel_press('Take Notes')
            time.sleep(1)
            self.picture('starting', theme, 'Starting')
            self.g(f'p=$(cat {LABDIR}/held.pid 2>/dev/null); [ -n "$p" ] && kill -CONT $p; rm -f {LABDIR}/held.pid; true')
            if not self.wait_log('StartCapture', 40, more_than=starts):
                raise StepFailed(f'{theme}: Take Notes pressed, no StartCapture in the log')
            # The pill folds five seconds after it opens, and a shot after the guest's slow reads can
            # come after that: the picture goes first, its words after, and a pill that folded while
            # it was pictured (its window changed size) is reported as missed, never passed. Pointing
            # at it does not hold it open here: the guest's synthetic pointer reaches no hover in the
            # panel's window (the fifth run of this walk, 2026-12-03).
            if not self.picture('recording', theme, 'Recording meeting', words_after=True) \
                    or self.looks[-1]['frame_changed_during_shot']:
                missing.append('recording')
            time.sleep(7)
            self.picture('folded', theme)
            # part: the recorder ends with no word while recording
            time.sleep(3)
            killed = self.kill_capture()
            if not killed:
                raise StepFailed(f'{theme}: no capture process to end')
            if not self.picture('part', theme, 'Only part of this meeting'):
                missing.append('part')
            self.stop_mic()
            if self.text_on_screen('Not this one'):
                self.panel_press('Not this one')
            self.wait_hidden()
            time.sleep(5)
            # nothing: a new call whose meetings folder cannot be written
            zone = self.home + '/RichOS/corpus/companies/acme/evidence/meetings'
            before = self.log_has('ShowPrompt')
            self.start_mic()
            if not self.wait_log('ShowPrompt', 60, more_than=before):
                raise StepFailed(f'{theme}: no second prompt')
            self.g(f'mkdir -p {shlex.quote(zone)} && chmod a-w {shlex.quote(zone)}')
            try:
                self.panel_say_and_press('Take Notes')
                if not self.picture('nothing', theme, 'Nothing was recorded'):
                    missing.append('nothing')
            finally:
                self.g(f'chmod u+w {shlex.quote(zone)}')
            self.stop_mic()
            if self.text_on_screen('Not this one'):
                self.panel_press('Not this one')
            self.wait_hidden()
            time.sleep(5)
            return missing

        def panel_say_and_press(self, title):
            self.panel_says(title, 20)
            self.panel_press(title)

        def settle_app(self, seconds=240):
            """Right after first-run the app is busy (185% CPU in the first run of this walk) and every
            accessibility read waits on it; give it up to `seconds` to drop under one core."""
            pid = self.g("pgrep -n -f 'RichOS.app/Contents/MacOS/richos-tauri' || true").strip()
            end, cpu = time.monotonic() + seconds, None
            while pid.isdigit() and time.monotonic() < end:
                try:
                    cpu = float(self.g(f'ps -o %cpu= -p {pid} || echo 0').strip() or 0)
                except ValueError:
                    cpu = None
                if cpu is not None and cpu < 100:
                    break
                time.sleep(5)
            return {'app_pid': pid, 'app_cpu_percent': cpu}

        def looks(self):
            self.settled = self.settle_app()
            self.looks, self.unreachable = [], [
                {'state': 'cal', 'why': 'the calendar prompt needs a signed-in Google or Microsoft calendar; '
                                        'the guest has none'}]
            from PIL import Image  # noqa: E402
            probe = self.out / '_screen.png'
            self.shot(probe.name)
            with Image.open(probe) as im:
                self.screen_w = im.size[0]
            probe.unlink()
            points = self.screen_points()
            self.scale = self.screen_w / points   # captured pixels per point
            missing = {}
            for theme in ('dark', 'light'):
                gone = self.one_theme(theme)
                if gone:
                    missing[theme] = gone
            self.facts['looks'] = {'settled': self.settled, 'scale': self.scale, 'pictures': [r['picture'] for r in self.looks], 'missing': missing}
            self.save()
            if missing:
                raise StepFailed('words not on screen for: ' + json.dumps(missing) + ' (see looks.json and the -screen pictures)')
            return self.facts['looks']

    return Walk, StepFailed


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True)
    p.add_argument('--model', type=Path, required=True, help='ggml-large-v3-turbo-q5_0.bin (meeting-walk.py audio step)')
    p.add_argument('--steps', default=','.join(STEPS))
    a = p.parse_args()
    steps = a.steps.split(',')
    bad = [s for s in steps if s not in STEPS]
    if bad:
        p.error('unknown step(s): ' + ', '.join(bad))
    guest, folders = meeting.host_modules()
    Walk, StepFailed = build(folders, guest)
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
            row['detail'] = str(exc)[:3000]
            ok = False
        row['seconds'] = round(time.monotonic() - began, 1)
        report['steps'].append(row)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(f"{step}: {row['outcome']}" + (f" - {row.get('detail')}" if row['outcome'] != 'PASS' else ''), flush=True)
        if not ok:
            break
    try:
        walk.stop_mic()
        walk.appearance(False)
    except Exception as exc:  # the guest is removed by run-walk.py either way
        print('clean-up at the end: ' + str(exc)[:200], flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
