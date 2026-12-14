#!/usr/bin/env python3
"""richbrief-finish-walk.py — Finish meeting in the packaged app, in the guest: one press ends RichBrief's
recording while the call goes on, a repeated press does nothing, Take Notes at once for the next meeting
in the same call app records until that app lets go of the microphone, and a restart while the notes are
being written leaves one record per recording and starts nothing else.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT --wait 600 -- \\
      richbrief-finish-walk.py --out DIR --expect-sha SHA --model WHISPER.bin \\
      [--corpus YEAR/corpus --year-loader richbrief-year.py]

The call is meeting-walk.py's stand-in: `mic-user` (compiled in the guest) holds the guest's default input,
BlackHole 2ch, as a call app does, and synthetic speech is played into BlackHole. The guest boots with no
sound device, so nothing is played aloud anywhere (CEO §53, §65). No person, no real call.

THE YEAR (optional, private, given at runtime): --corpus is a year of meeting history that
richbrief-year.py (--year-loader, default beside this file) loads into the quit app as finished history.
With it the walk also proves that neither launch takes up any of the year's recordings.

STEPS (in the guest, never on the host's screen):
  identity   the running app says it was built from --expect-sha
  companion  the capture companion is beside the app (meeting-walk.py)
  audio      BlackHole, the default input, the grants and mic-user (meeting-walk.py)
  first-run  a company is added (folders-walk.py's own first run)
  seed       with --corpus: the app quit, the year loaded, the app opened again; after it settles no
             recording of the year was taken up and no notes file was written
  finish     another app takes the microphone; Take Notes; speech; ONE press on Finish meeting: the app
             logs StopCapture(Finished), no confirmation is on screen, the call app still holds the
             microphone. A second press straight after it starts and finishes nothing. 12 s later no new
             prompt and no new recording. Then Take Notes at once on RichBrief's page (Start meeting
             notes) with the microphone still open: StartCapture with manual: false (bound to the call);
             speech; the call app lets go of the microphone and the recording ends by itself,
             StopCapture(CallEnded), with the seconds it took
  restart    as soon as the second recording is closed and its notes are being written, the app is quit
             and opened again; then, within 15 minutes, each of the two new recordings has its notes, no
             other recording was taken up, the first recording's meeting.json does not say "stopped
             early", and the conversations the app opened are listed
  quit       the app quit by its recorded pid, checked gone by that pid

Evidence goes to --out (report.json, facts.json, frames, the meeting lines of each app log). Exit 0 when
every step that ran passed.
"""
import argparse
import importlib.util
import json
import os
import shlex
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

STEPS = ['identity', 'companion', 'audio', 'first-run', 'seed', 'finish', 'restart', 'quit']
LABDIR = '/Users/admin/lab'
SETTLE_S = 90  # after a relaunch, before looking at what the launch took up
UNFINISHED_LINE = 'previous launch left unfinished'
FINISHED = 'StopCapture(Finished)'
CALL_ENDED = 'StopCapture(CallEnded)'
BOUND_START = 'StartCapture { title: None, event_id: None, manual: false }'
MANUAL_START = 'StartCapture { title: None, event_id: None, manual: true }'
CLOSED_LINE = 'meeting notes: recorded '
NOTES_WITHIN_S = 900


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def build(year):
    meeting = load('meeting_walk', HERE / 'meeting-walk.py')
    guest, folders = meeting.host_modules()
    Base, StepFailed = meeting.build_walk(folders, guest)
    from relaunch import quit_app, relaunch

    class Walk(Base):
        def __init__(self, a):
            super().__init__(a)
            self.marker = None
            self.before = None
            self.finish_from_ms = None
            self.app_pid = None

        def lines(self, text):
            out = self.g('grep -F -- ' + shlex.quote(text) + ' ' + shlex.quote(self.applog) + ' || true', 120)
            return [line for line in out.splitlines() if line.strip()]

        def ledger_rows(self):
            text = self.g('cat ' + shlex.quote(self.data + '/conversation-ledger.jsonl') + ' 2>/dev/null || true', 120)
            rows = []
            for raw in text.splitlines():
                try:
                    rows.append(json.loads(raw))
                except ValueError:
                    continue
            return rows

        def opened_since(self, since_ms):
            return [{'thread': r.get('thread_id'), 'title': r.get('title'), 'entity': r.get('entity_id'), 'at': r.get('at')}
                    for r in self.ledger_rows() if r.get('event') == 'ThreadCreated' and r.get('at', 0) >= since_ms]

        def relaunched(self):
            self.app_pid = None
            launched = relaunch(self.vm, None, {})
            self.applog = self.g('ls -t ' + shlex.quote(self.payload) + '/relaunch-*.log | head -1').strip()
            return launched

        def open_brief_page(self):
            """RichBrief's page by its rail icon; from the home screen (no rail) Talk to Rich first."""
            try:
                self.ax('click', '--id', 'nr-brief', '--first')
            except StepFailed:
                self.ax('click', '--title', 'Talk to Rich', '--first')
                end = time.monotonic() + 20
                while time.monotonic() < end and not self.nodes('--id', 'nr-brief'):
                    time.sleep(1)
                self.ax('click', '--id', 'nr-brief', '--first')
            end = time.monotonic() + 20
            while time.monotonic() < end and not self.nodes('--id', 'bp-start'):
                time.sleep(1)

        def written_after_load(self):
            return year.untouched(self.g, self.home, self.marker) if (year and self.marker) else None

        # --- steps ----------------------------------------------------------------------------
        def seed(self):
            if not self.a.corpus:
                return {'skipped': 'no --corpus given: the walk runs without the year'}
            quit_app(self.vm)
            push = lambda local, remote: folders.command([HERE / 'guest.sh', self.vm, '--push', local, remote], 900)
            ev = year.load_into(self.g, push, self.a.corpus, self.home, self.data, LABDIR)
            self.marker = ev['marker']
            started = self.clock()
            ev['launched'] = self.relaunched()
            time.sleep(SETTLE_S)
            ev['taken_up_at_launch'] = self.lines(UNFINISHED_LINE)
            ev['written_after_load'] = self.written_after_load()
            ev['conversations_opened'] = self.opened_since(started)
            self.facts['seed'] = ev
            self.save()
            if not ev['whole']:
                raise StepFailed('the year did not arrive whole: ' + json.dumps({'packed': ev['companies'], 'arrived': ev['arrived']}))
            if ev['taken_up_at_launch'] or ev['written_after_load']['notes_count'] or ev['conversations_opened']:
                raise StepFailed('the launch did work on the year: ' + json.dumps({k: ev[k] for k in ('taken_up_at_launch', 'written_after_load', 'conversations_opened')})[:2000])
            return {k: ev[k] for k in ('companies', 'states', 'arrived', 'taken_up_at_launch', 'conversations_opened')}

        def finish(self):
            ev = {}
            self.finish_from_ms = self.clock()
            self.before = set(self.sessions())
            prompts0, starts0 = len(self.lines('ShowPrompt')), len(self.lines('StartCapture'))
            self.start_mic()
            if not self.wait_log('ShowPrompt', 60, more_than=prompts0):
                self.shot('finish-no-prompt.png')
                self.meeting_log('finish-no-prompt-log.txt')
                raise StepFailed('no prompt after another app took the microphone; mic-user: ' + self.g(f'cat {LABDIR}/mic-user.log'))
            self.panel_press('Take Notes')
            if not self.wait_log('StartCapture', 40, more_than=starts0):
                raise StepFailed('Take Notes pressed, no StartCapture in the log')
            if not self.panel_says('Finish meeting', 40):
                self.shot('finish-no-button.png')
                raise StepFailed('the recording panel shows no Finish meeting')
            self.shot('finish-recording.png')
            self.g(f'nohup {LABDIR}/mac-audio-lab play {LABDIR}/near-track.wav --device "BlackHole 2ch" > {LABDIR}/near.log 2>&1 &')
            time.sleep(30)
            # ONE press. Its own line in the log is the evidence; nothing else may follow from it.
            pressed_ms = self.clock()
            self.panel_press('Finish meeting', seconds=10)
            ev['finished_logged'] = self.wait_log(FINISHED, 20)
            ev['confirmation_on_screen'] = self.text_on_screen('Stop recording?') or self.text_on_screen('Keep recording')
            self.shot('finish-after-one-press.png')
            # The repeated press: straight after the first, whatever the panel still shows.
            try:
                self.ax('click', '--title', 'Finish meeting', '--role', 'AXButton', '--first', '--in', 'window', 'RichOS meeting notes')
                ev['second_press'] = 'a Finish meeting button was still there and was pressed'
            except StepFailed as exc:
                ev['second_press'] = 'no Finish meeting button left to press: ' + str(exc)[-160:]
            ev['mic_user_still_running'] = self.g('pgrep -x mic-user || echo none').strip() != 'none'
            # Take Notes at once for the next meeting in the same call app: RichBrief's page.
            bound0, manual0 = len(self.lines(BOUND_START)), len(self.lines(MANUAL_START))
            self.open_brief_page()
            self.ax('click', '--id', 'bp-start', '--first')
            ev['seconds_finish_to_next_start'] = round((self.clock() - pressed_ms) / 1000, 1)
            ev['bound_start_logged'] = self.wait_log(BOUND_START, 40, more_than=bound0)
            ev['manual_start_logged'] = len(self.lines(MANUAL_START)) - manual0
            self.shot('finish-next-recording.png')
            # Nothing else came of the finish: one Finish, one prompt, his two starts.
            time.sleep(12)
            ev['finished_lines'] = len(self.lines(FINISHED))
            ev['prompts_after_finish'] = len(self.lines('ShowPrompt')) - prompts0
            ev['starts_after_finish'] = len(self.lines('StartCapture')) - starts0
            self.g(f'nohup {LABDIR}/mac-audio-lab play {LABDIR}/near-track.wav --device "BlackHole 2ch" > {LABDIR}/near2.log 2>&1 &')
            time.sleep(20)
            closed0, ended0 = len(self.lines(CLOSED_LINE)), len(self.lines(CALL_ENDED))
            released_ms = self.clock()
            self.stop_mic()
            ev['call_end_logged'] = self.wait_log(CALL_ENDED, 40, more_than=ended0)
            ev['seconds_release_to_stop'] = round((self.clock() - released_ms) / 1000, 1)
            # The recording is closed on disk and its notes are being written: the restart's moment.
            ev['second_closed'] = self.wait_log(CLOSED_LINE, 60, more_than=closed0)
            self.facts['finish'] = ev
            self.meeting_log('finish-meeting-log.txt')
            self.save()
            problems = []
            if not ev['finished_logged'] or ev['finished_lines'] != 1:
                problems.append(f"Finish meeting logged {ev['finished_lines']} times, not once")
            if ev['confirmation_on_screen']:
                problems.append('a confirmation was on screen after one press')
            if not ev['mic_user_still_running']:
                problems.append('the call app no longer held the microphone, so this proves nothing about B5')
            if ev['prompts_after_finish'] != 1 or ev['starts_after_finish'] != 2:
                problems.append(f"{ev['prompts_after_finish']} prompts and {ev['starts_after_finish']} starts, not 1 and 2")
            if not ev['bound_start_logged'] or ev['manual_start_logged']:
                problems.append('Take Notes with the microphone open was not bound to the call')
            if not ev['call_end_logged']:
                problems.append("the call app let go of the microphone and the recording did not end")
            if problems:
                raise StepFailed('; '.join(problems) + ' | ' + json.dumps(ev))
            return ev

        def restart(self):
            if self.finish_from_ms is None:
                raise StepFailed('finish did not run')
            # The notes of the recording that just closed must still be in progress at the quit, or
            # this is not a restart while notes are being written.
            names = sorted({s.rsplit('/', 2)[-2] for s in set(self.sessions()) - self.before})
            ev = {'new_recordings': names, 'state_at_quit': {}}
            for path in self.sessions():
                if path.rsplit('/', 2)[-2] in names:
                    d = path.rsplit('/', 1)[0]
                    ev['state_at_quit'][d.rsplit('/', 1)[-1]] = self.g('cat ' + shlex.quote(d + '/brief-state.json') + ' 2>/dev/null || true').strip() or None
            quit_app(self.vm)
            relaunched_ms = self.clock()
            ev['launched'] = self.relaunched()
            end = time.monotonic() + NOTES_WITHIN_S
            states, dirs = {}, []
            while time.monotonic() < end:
                # Where each recording is now: filing can move a call's folder once its notes are made.
                dirs = sorted(s.rsplit('/', 1)[0] for s in self.sessions() if s.rsplit('/', 2)[-2] in names)
                states = {}
                for d in dirs:
                    raw = self.g('cat ' + shlex.quote(d + '/brief-state.json') + ' 2>/dev/null || true')
                    try:
                        states[d] = json.loads(raw) if raw.strip() else None
                    except ValueError:
                        states[d] = None
                if dirs and all(s and (s.get('delivered') or s.get('failureSaid')) for s in states.values()):
                    break
                time.sleep(10)
            ev['states'] = states
            ev['seconds_to_notes'] = round((self.clock() - relaunched_ms) / 1000, 1)
            ev['briefs'] = {d: self.g('ls ' + shlex.quote(d) + ' | grep -c "^brief.md$" || true').strip() for d in dirs}
            ev['taken_up_after_restart'] = self.lines(UNFINISHED_LINE)
            ev['facts'] = {}
            for d in dirs:
                raw = self.g('cat ' + shlex.quote(d + '/meeting.json') + ' 2>/dev/null || true')
                try:
                    f = json.loads(raw)
                    ev['facts'][d] = {k: f.get(k) for k in ('stoppedEarly', 'manual', 'warnings', 'endedAt', 'startedAt')}
                except ValueError:
                    ev['facts'][d] = None
            ev['conversations_opened'] = self.opened_since(self.finish_from_ms)
            ev['written_after_load'] = self.written_after_load()
            self.facts['restart'] = ev
            self.meeting_log('restart-meeting-log.txt')
            self.shot('restart-after.png')
            self.save()
            problems = []
            if len(names) != 2 or len(dirs) != 2:
                problems.append(f'{len(names)} new recordings in {len(dirs)} folders, not 2 in 2')
            if ev['conversations_opened']:
                problems.append(f"{len(ev['conversations_opened'])} conversations opened that nobody asked for")
            def finished(raw):
                try:
                    st = json.loads(raw) if raw else {}
                except ValueError:
                    return False
                return bool(st.get('delivered') or st.get('failureSaid'))
            if not names or all(finished(raw) for raw in ev['state_at_quit'].values()):
                problems.append('no recording\'s notes were in progress at the quit: ' + json.dumps(ev['state_at_quit']))
            for d in dirs:
                if not (states.get(d) and states[d].get('delivered')):
                    problems.append(f'{d} has no delivered notes: {states.get(d)}')
                if ev['briefs'].get(d) != '1':
                    problems.append(f'{d} has {ev["briefs"].get(d)} brief files, not 1')
                if not (ev['facts'].get(d) and ev['facts'][d].get('endedAt')):
                    problems.append(f'{d} has no end time in meeting.json')
            taken = [line for line in ev['taken_up_after_restart'] if not any(n in line for n in names)]
            if taken:
                problems.append('the relaunch took up recordings that are not this walk\'s: ' + json.dumps(taken[:5]))
            if any(f and f.get('stoppedEarly') for f in ev['facts'].values()):
                problems.append('a recording says it was stopped early')
            year_notes = [f for f in (ev['written_after_load'] or {}).get('notes_files', []) if f.split('/')[-2] not in names]
            if year_notes:
                problems.append('notes files were written for the year: ' + json.dumps(year_notes[:5]))
            if problems:
                raise StepFailed('; '.join(problems) + ' | ' + json.dumps(ev)[:3000])
            return ev

        def quit(self):
            state = Path(os.environ.get('TESTVM_ROOT', str(Path.home() / '.richos-testvm'))) / 'run' / self.vm / 'app.pid'
            pid = state.read_text().strip()
            quit_app(self.vm)
            alive = self.g(f'kill -0 {pid} 2>/dev/null && echo alive || echo gone').strip()
            ev = {'pid': pid, 'after_quit': alive}
            self.facts['quit'] = ev
            self.save()
            if alive != 'gone':
                raise StepFailed(f'the app ({pid}) is still running after quit')
            return ev

    return Walk, StepFailed


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True)
    p.add_argument('--model', type=Path, required=True, help='ggml-large-v3-turbo-q5_0.bin')
    p.add_argument('--corpus', type=Path, help='a private year to load as finished history (richbrief-year.py)')
    p.add_argument('--year-loader', type=Path, default=HERE / 'richbrief-year.py')
    p.add_argument('--steps', default=','.join(STEPS))
    a = p.parse_args()
    steps = a.steps.split(',')
    bad = [s for s in steps if s not in STEPS]
    if bad:
        p.error('unknown step(s): ' + ', '.join(bad))
    year = None
    if a.corpus:
        if not a.year_loader.is_file():
            p.error(f'--corpus needs the year loader, and {a.year_loader} is not a file')
        year = load('richbrief_year', a.year_loader)
        year.summary(a.corpus)  # refuses a corpus it cannot load before a guest is touched
    Walk, StepFailed = build(year)
    walk = Walk(a)
    report = {'vm': a.vm, 'expect_sha': a.expect_sha, 'year': bool(a.corpus), 'steps': []}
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
    except Exception as exc:  # the guest is removed by run-walk.py either way
        print('stop_mic at the end: ' + str(exc)[:200], flush=True)
    if not ok and 'quit' in steps:
        try:
            print('quit after the failure: ' + json.dumps(walk.quit()), flush=True)
        except Exception as exc:
            print('quit after the failure: ' + str(exc)[:200], flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
