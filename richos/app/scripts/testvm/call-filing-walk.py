#!/usr/bin/env python3
"""call-filing-walk.py — every call filed under the right company, in the packaged app, in the guest
(richos-hq docs/prds/2026-12-10-call-to-company.md; the CEO's chosen screens, design round 146).

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT --wait 600 -- \\
      call-filing-walk.py --out DIR --expect-sha SHA --model WHISPER.bin --speech WAV --engine-app DIR

It reuses meeting-walk.py's guest set-up and its call stand-in (mic-user.swift opening BlackHole 2ch, a
WAV played into it; the guest has no sound device, so nothing is audible anywhere: CEO sections 53, 65)
and meeting-panel-looks-walk.py's panel pictures, in dark and in light.

THE FIXTURE, written into the guest while the app is quit: a second company beside the one the first
run adds, each company's website in its notes (`~/myrichos/companies/<id>/company.md`), his calendar
copy (four meetings, the stored revisions the calendar sync writes) and one outside person already known
for the second company (`ceo/call-filing/facts.json`). The four meetings are decided by four different
rungs: his own address (the first company), an outside person he knows (the second), two of his
companies, and nothing (held). ONE STAND-IN, said here rather than hidden: the guest has no calendar
account, and without a sync report naming the account as healthy the app (rightly) never prompts from
a cached calendar (meeting_calendar.rs `cached_meetings`). The app is relaunched with RICHOS_SERVICE_BIN
pointing at a wrapper that answers `workspace sync` with that report and hands every other command to
the engine's real service unchanged.

STEPS (in the guest, never on the host's screen):
  identity, companion, audio, first-run   as meeting-walk.py (audio also pushes the --speech WAV)
  seed      the fixture above; the app relaunched with the sync stand-in and this branch's engine app
            files (--engine-app: call-filing.md, meeting-history.md)
  decided   the app log's "synced meetings decided" line names all four rungs
  filed     the meeting underway prompts with "Notes go to <first company>" (pictured, both themes);
            Take Notes; the recording panel says "Recording for" it (pictured); the near end speaks;
            Stop; the notes arrive in that meeting's own conversation in that company with the line
            "Filed under ... The invitation went to your ... address." (pictured)
  held      another app takes the microphone with nothing due: "Rich files it after the call."
            (pictured); recorded ("No company yet", pictured); the notes stay in RichBrief and Rich
            asks which company (the panel's question pictured), or files it from what was said
  answer    RichBrief's page lists the call on top (pictured); its page shows the question card and
            the notes (pictured); answering the second company files it there, the app following it
            ("You answered Rich's question.", pictured)
  move      Change on that line, the list (pictured), the first company: the whole call moves
            (pictured), its recording folder is in the first company's meetings folder and in no
            other, and the ledger withdrew its notes from the conversation it left
  calls     RichBrief's page lists every call with its company and the reason (pictured)
  quit      the app quit in the guest; `pgrep` finds no richos-tauri there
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
_spec = importlib.util.spec_from_file_location('looks_walk', HERE / 'meeting-panel-looks-walk.py')
looks = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(looks)
meeting = looks.meeting
LABDIR = meeting.LABDIR

STEPS = ['identity', 'companion', 'audio', 'first-run', 'seed', 'decided', 'filed', 'held', 'answer', 'move', 'calls', 'quit']
SECOND = ('lumen-labs', 'Lumen Labs', 'lumenlabs.example')
INSTANCE = 'callco-fixture'
STANDIN = r"""#!/usr/bin/env node
// call-filing-walk.py's calendar sync stand-in: `workspace sync` answers with a report naming the
// fixture account as healthy; every other command is the engine's real service, unchanged.
const { spawnSync } = require('node:child_process');
const args = process.argv.slice(2);
if (args[0] === 'workspace' && args[1] === 'sync') {
  process.stdout.write(JSON.stringify({ calendarRecovery: [], calendarInstances: [process.env.CALLCO_INSTANCE] }) + '\n');
  process.exit(0);
}
const r = spawnSync(process.execPath, [process.env.CALLCO_REAL_SERVICE, ...args], { stdio: 'inherit' });
process.exit(r.status === null ? 1 : r.status);
"""


def build(folders, guest):
    LooksWalk, StepFailed = looks.build(folders, guest)
    command = folders.command
    from relaunch import quit_app, relaunch

    class Walk(LooksWalk):
        def __init__(self, a):
            super().__init__(a)
            self.looks, self.unreachable = [], []
            self.first = None   # (id, name, domain) of the company the first run added
            self.held_call = None
            self.speech_seconds = a.speech_seconds

        # ---- the guest's files -----------------------------------------------------------------
        def put(self, path, text):
            self.g('mkdir -p ' + shlex.quote(str(Path(path).parent)) + ' && printf %s ' + shlex.quote(text) + ' > ' + shlex.quote(path))

        def read_json(self, path):
            return json.loads(self.g('cat ' + shlex.quote(path)))

        def app_data(self):
            return self.home + '/Library/Application Support/com.richos.app'

        def corpus(self):
            return self.home + '/RichOS/corpus'

        def calls_json(self):
            try:
                return self.read_json(self.corpus() + '/ceo/call-filing/calls.json').get('calls', [])
            except (RuntimeError, ValueError):
                return []

        def tail(self, pattern='meeting notes|call filing', n=8):
            return self.g("grep -E " + shlex.quote(pattern) + " " + shlex.quote(self.applog) + f" | tail -{n} || true")

        def measure(self):
            """The screen's scale, once, as the looks step measures it."""
            if getattr(self, 'scale', None):
                return
            from PIL import Image  # noqa: E402
            probe = self.out / '_screen.png'
            self.shot(probe.name)
            with Image.open(probe) as im:
                self.screen_w = im.size[0]
            probe.unlink()
            self.scale = self.screen_w / self.screen_points()

        def both(self, state, words=None, panel=True):
            """One state pictured in dark, then light: the panel cropped (meeting-panel-looks-walk.py
            picture) or the whole screen for a main-window state."""
            caught = {}
            for theme in ('dark', 'light'):
                self.appearance(theme == 'dark')
                if panel:
                    caught[theme] = self.picture(state, theme, words)
                else:
                    time.sleep(2)
                    self.shot(f'{state}-{theme}.png')
                    caught[theme] = self.text_on_screen(words) if words else None
                    self.looks.append({'state': state, 'theme': theme, 'picture': f'{state}-{theme}.png', 'words': words, 'words_on_screen': caught[theme]})
            (self.out / 'looks.json').write_text(json.dumps({'scale': getattr(self, 'scale', None), 'states': self.looks,
                                                              'not_reachable': self.unreachable}, indent=2) + '\n')
            return caught

        def click_text(self, title, role='AXButton', seconds=30, contains=False):
            end = time.monotonic() + seconds
            last = None
            while time.monotonic() < end:
                try:
                    self.ax(*(['click', '--title', title, '--role', role, '--first'] + (['--contains'] if contains else [])))
                    return
                except StepFailed as exc:
                    last = exc
                    time.sleep(2)
            raise StepFailed(f'no "{title}" ({role}) to press: {last}')

        def press_rightmost(self, title, seconds=30):
            """Press the right-most button carrying `title`: the card's answer or the filing line's
            list entry, never the sidebar's company row of the same name (the first walk's answer
            went there)."""
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                found = self.nodes('--title', title, '--role', 'AXButton', '--contains')
                sized = [(i, n) for i, n in enumerate(found) if n.get('w') and n.get('h')]
                if sized:
                    # At its center: an index into the tree's matches is not this list's order
                    # (a run pressed the sidebar's company row that way).
                    _, n = max(sized, key=lambda p: p[1]['x'])
                    self.click_at(n['x'] + n['w'] / 2, n['y'] + n['h'] / 2)
                    return n
                loose = [n for n in self.nodes('--title', title, '--contains') + self.nodes('--value', title, '--contains')
                         if n.get('w') and n.get('h') and n.get('w') < 400]
                if loose:
                    n = max(loose, key=lambda n: n['x'])
                    self.click_at(n['x'] + n['w'] / 2, n['y'] + n['h'] / 2)
                    return n
                time.sleep(2)
            raise StepFailed(f'no "{title}" button to press')

        def press_option(self, title, seconds=30):
            """Press the filing line's list entry named exactly `title`: the list's entries are
            options, not buttons, to the accessibility tree, and the sidebar carries the same name
            (walk 7 pressed its hidden "New chat in Acme"). The right-most exact match in the main pane."""
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                found = [n for n in self.nodes('--title', title) + self.nodes('--value', title)
                         if n.get('w') and n.get('h') and n.get('x', 0) > 480 and not n.get('role') == 'AXWindow']
                if found:
                    n = max(found, key=lambda n: n['x'])
                    self.click_at(n['x'] + n['w'] / 2, n['y'] + n['h'] / 2)
                    return n
                time.sleep(2)
            raise StepFailed(f'no list entry "{title}" in the main pane')

        def open_brief(self):
            # The rail item's accessible name is "RichBrief" (nav-rail.js), and with a question
            # waiting it reads "RichBrief, ..." too; the tree carries no element id for it. The
            # home screen has no rail: Talk to Rich enters the conversation view first.
            try:
                self.click_text('RichBrief', contains=True, seconds=6)
            except StepFailed:
                self.click_text('Talk to Rich', seconds=20)
                time.sleep(3)
                self.click_text('RichBrief', contains=True)
            time.sleep(2)

        # ---- steps -----------------------------------------------------------------------------
        def seed(self):
            entities = self.read_json(self.app_data() + '/entities.json')
            first = entities['entities'][0]
            domain = ''.join(ch for ch in first['display_name'].lower() if ch.isalnum()) + '.example'
            self.first = (first['id'], first['display_name'], domain)
            quit_app(self.vm)
            sid, sname, sdomain = SECOND
            root = '/Users/admin/' + sid + '-fixture'
            self.g('mkdir -p ' + shlex.quote(root))
            entities['entities'].append({'id': sid, 'display_name': sname, 'status': 'active', 'roots': [root]})
            self.put(self.app_data() + '/entities.json', json.dumps(entities, indent=1))
            central = self.home + '/myrichos/companies'
            self.put(f'{central}/{first["id"]}/company.md',
                     f'# {first["display_name"]}\n\n{first["display_name"]} makes outdoor furniture for hotels.\n\nWebsite: https://www.{domain}\n')
            self.put(f'{central}/{sid}/company.md', f'# {sname}\n\n{sname} builds seat-based analytics for retailers.\n\nWebsite: https://{sdomain}\n')
            # His calendar copy, as the calendar sync stores it.
            zone = self.corpus() + '/ceo/evidence/unfiled/workspace'
            me_first, me_second, me_any = f'alex@{domain}', f'alex@{sdomain}', 'alex.b@gmail.com'
            self.put(zone + '/_oauth_client.json', json.dumps({'clientId': 'fixture', 'accounts': [
                {'accountId': a, 'sources': ['calendar']} for a in (me_first, me_second, me_any)]}))
            now = int(self.g('date +%s')) * 1000
            hour = 3600 * 1000

            def event(key, title, start, invited, others):
                attendees = [{'name': 'Alex', 'email': invited, 'orgRelation': 'self'}] + [{'name': n, 'email': e, 'orgRelation': 'unknown'} for e, n in others]
                stamp = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(start / 1000))
                item = {'vendor': 'google', 'source': 'calendar', 'kind': 'event',
                        'sourceItemId': f'google:calendar:{INSTANCE}:{key}',
                        'identityKey': f'google:calendar:{INSTANCE}:uid-{key}|{stamp}',
                        'provenance': {'fetchedAt': now, 'vendorEtag': f'"{key}-1"'},
                        'actors': {'author': {'name': others[0][1], 'email': others[0][0], 'orgRelation': 'unknown'}, 'attendees': attendees},
                        'temporal': {'occurredAt': start, 'validUntil': start + hour},
                        'content': {'title': title, 'text': '', 'structured': {'start': {'dateTime': stamp},
                                                                                'meetingLinks': ['https://meet.google.com/abc-defg-hij']}}}
                self.put(f'{zone}/google/calendar/fixture-{key}/rev-1/item.json', json.dumps(item))

            # Underway now: it prompts as soon as the calendar is read (an app opened late in a
            # meeting still offers notes, meeting_calendar.rs `due`).
            event('weekly', 'Weekly sync', now - 60 * 1000, me_first, [(f'maya@{domain}', 'Maya Chen')])
            event('pilot', 'Pilot review', now + 2 * hour, me_any, [('priya@customer.example', 'Priya Shah')])
            event('pricing', 'Pricing review', now + 3 * hour, me_any, [(f'maya@{domain}', 'Maya Chen'), (f'tom@{sdomain}', 'Tom Okafor')])
            event('intro', 'Intro call', now + 4 * hour, me_any, [('dana@newco.example', 'Dana Li')])
            self.put(self.corpus() + '/ceo/call-filing/facts.json', json.dumps({'people': {
                'priya@customer.example': {'name': 'Priya Shah', 'homes': [{'kind': 'company', 'id': sid}]}}, 'series': {}}))
            # This branch's engine app files (rung 7's instructions; Rich's two tools) over the
            # published engine's, and the sync stand-in.
            engine = self.payload + '/engine'
            for f in ('call-filing.md', 'meeting-history.md'):
                command([HERE / 'guest.sh', self.vm, '--push', Path(self.a.engine_app) / f, engine + '/app/' + f], 60)
            real = self.g("find " + shlex.quote(engine) + " -path '*richos-service/bin/richos-service.js' | head -1").strip()
            if not real:
                raise StepFailed('the engine in the guest has no richos-service.js')
            standin = LABDIR + '/sync-standin.cjs'
            self.put(standin, STANDIN)
            launched = relaunch(self.vm, None, {'RICHOS_SERVICE_BIN': standin, 'CALLCO_REAL_SERVICE': real, 'CALLCO_INSTANCE': INSTANCE})
            self.applog = self.g('ls -t ' + shlex.quote(self.payload) + '/relaunch-*.log | head -1').strip()
            if not self.wait_log('meeting notes: companion', 60):
                raise StepFailed('the relaunched app has no meeting notes: ' + self.applog)
            self.measure()
            ev = {'first': self.first, 'second': SECOND, 'real_service': real, 'launched': launched, 'app_log': self.applog}
            self.facts['seed'] = ev
            self.save()
            return ev

        def decided(self):
            if not self.wait_log('call filing: synced meetings decided', 180):
                raise StepFailed('no "synced meetings decided" line: ' + self.tail('call filing', 5))
            line = self.g("grep 'synced meetings decided' " + shlex.quote(self.applog) + " | tail -1").strip()
            counts = json.loads(line.split('decided ', 1)[1])
            ev = {'line': line, 'counts': counts}
            self.facts['decided'] = ev
            self.save()
            if not all(counts.get(k) for k in ('own_address', 'known_person', 'two_companies', 'held')):
                raise StepFailed('not every rung decided a meeting: ' + json.dumps(counts))
            return ev

        def filed(self):
            fid, fname, _ = self.first
            if not self.panel_says('Notes go to', 120):
                self.shot('no-company-line.png')
                raise StepFailed('the meeting underway did not prompt with "Notes go to": ' + self.tail())
            seen = self.both('b-sure', fname)
            self.start_mic()
            self.panel_press('Take Notes')
            if not self.wait_log('recording starts own_address', 40):
                raise StepFailed('Take Notes: the recording did not start under his own address: ' + self.tail('call filing', 3))
            rec = self.both('d-sure', 'Recording for')
            self.g(f'nohup {LABDIR}/mac-audio-lab play {LABDIR}/speech.wav --device "BlackHole 2ch" > {LABDIR}/near.log 2>&1 &')
            time.sleep(self.speech_seconds + 5)
            self.panel_press('Stop')
            self.panel_press('Stop recording')
            self.stop_mic()
            if not self.wait_log('notes filed (own_address)', 900):
                self.shot('filed-no-notes.png')
                raise StepFailed('the notes were never filed: ' + self.tail())
            call = next((c for c in self.calls_json() if c.get('state', {}).get('home', {}).get('id') == fid), None)
            if not call:
                raise StepFailed('calls.json has no call filed under ' + fid + ': ' + json.dumps(self.calls_json())[:1500])
            self.open_brief()
            self.click_text('Weekly sync', contains=True)
            time.sleep(4)
            line = self.both('a-sure', 'The invitation went to your', panel=False)
            folder = self.g('ls -d ' + shlex.quote(f'{self.corpus()}/companies/{fid}/evidence/meetings/{call["id"]}') + ' 2>&1 || true')
            ev = {'prompt_named_it': seen, 'recording_for': rec, 'call': call, 'line_on_screen': line, 'folder': folder}
            self.facts['filed'] = ev
            self.save()
            if not all(line.values()) or 'No such file' in folder:
                raise StepFailed('the filing line or the folder is missing: ' + json.dumps(ev)[:2000])
            return ev

        def held(self):
            self.wait_hidden(60)
            before = {c['id'] for c in self.calls_json()}
            self.start_mic()
            if not self.panel_says('Rich files it after the call', 90):
                self.shot('held-no-line.png')
                raise StepFailed('a call on no calendar did not say "Rich files it after the call.": ' + self.tail())
            line = self.both('b-nocal', 'Rich files it after the call')
            self.panel_press('Take Notes')
            if not self.wait_log('recording starts held', 40):
                raise StepFailed('the call on no calendar did not start held: ' + self.tail('call filing', 3))
            rec = self.both('d-held', 'No company yet')
            self.g(f'nohup {LABDIR}/mac-audio-lab play {LABDIR}/speech.wav --device "BlackHole 2ch" > {LABDIR}/near2.log 2>&1 &')
            time.sleep(self.speech_seconds + 5)
            self.panel_press('Stop')
            self.panel_press('Stop recording')
            self.stop_mic()
            end = time.monotonic() + 900
            outcome = None
            while time.monotonic() < end and not outcome:
                outcome = 'asked' if self.log_has('the company question is asked') else 'guessed' if self.log_has('filed from what was said') else None
                time.sleep(3)
            if not outcome:
                self.shot('held-nothing.png')
                raise StepFailed('the held call was neither asked about nor filed: ' + self.tail())
            new = [c for c in self.calls_json() if c['id'] not in before]
            self.held_call = new[0]['id'] if new else None
            asked = self.both('q-card', 'Which company') if outcome == 'asked' else None
            ev = {'line': line, 'recording': rec, 'outcome': outcome, 'asked_on_panel': asked, 'call': new[0] if new else None}
            self.facts['held'] = ev
            self.save()
            if not self.held_call:
                raise StepFailed('calls.json has no new call for the held recording')
            if outcome == 'asked' and not all(asked.values()):
                raise StepFailed('the panel did not show the question: ' + json.dumps(ev)[:1500])
            return ev

        def answer(self):
            sid, sname, _ = SECOND
            if self.facts['held']['outcome'] != 'asked':
                self.unreachable.append({'state': 'q-sheet', 'why': 'Rich filed the held call from what was said, so there was no question to answer'})
                return {'skipped': 'Rich filed it from what was said; the move step corrects it'}
            self.click_text('Later', seconds=20)
            self.wait_hidden(30)
            self.open_brief()
            listed = self.both('q-brief', 'Which company?', panel=False)
            self.click_text('Which company?', contains=True)
            time.sleep(3)
            page = self.both('q-sheet', 'Not filed yet', panel=False)
            self.press_rightmost(sname)
            if not self.wait_log('the whole call moved (answered)', 120):
                raise StepFailed('answering the card did not file the call: ' + self.tail('call filing', 5))
            time.sleep(4)
            filed = self.both('q-filed', 'You answered Rich', panel=False)
            call = next((c for c in self.calls_json() if c['id'] == self.held_call), {})
            ev = {'listed_on_top': listed, 'page': page, 'filed_line': filed, 'call': call}
            self.facts['answer'] = ev
            self.save()
            if call.get('state', {}).get('home', {}).get('id') != sid or not all(filed.values()):
                raise StepFailed('the answered call is not filed under ' + sid + ': ' + json.dumps(ev)[:2000])
            return ev

        def move(self):
            fid, fname, _ = self.first
            call = next((c for c in self.calls_json() if c['id'] == self.held_call), None)
            if not call:
                raise StepFailed('no held call to move')
            was = call.get('state', {}).get('home', {}).get('id')
            if self.facts['held']['outcome'] != 'asked':
                self.open_brief()
                self.click_text(call['title'], contains=True)
                time.sleep(3)
            target_id, target_name = (fid, fname) if was != fid else (SECOND[0], SECOND[1])
            self.press_rightmost('Change')
            time.sleep(1)
            listed = self.both('a-pick', 'Move the whole call to', panel=False)
            pressed = self.press_option(target_name)
            time.sleep(1)
            self.shot('move-pressed.png')
            if not self.wait_log('the whole call moved (moved)', 120):
                self.shot('move-not-finished.png')
                self.facts['move_pressed'] = pressed
                self.save()
                raise StepFailed('the move did not finish: ' + self.tail('call filing', 5))
            time.sleep(4)
            moved = self.both('a-moved', 'You moved it here from', panel=False)
            after = next((c for c in self.calls_json() if c['id'] == self.held_call), {})
            here = self.g('ls -d ' + shlex.quote(f'{self.corpus()}/companies/{target_id}/evidence/meetings/{self.held_call}') + ' 2>&1 || true')
            there = self.g('ls -d ' + shlex.quote(f'{self.corpus()}/companies/{was}/evidence/meetings/{self.held_call}') + ' 2>&1 || true') if was else 'none'
            withdrawn = self.g("grep -c MessagesWithdrawn " + shlex.quote(self.app_data() + '/conversation-ledger.jsonl') + " || true").strip()
            ev = {'from': was, 'to': target_id, 'list': listed, 'moved_line': moved, 'call': after, 'folder_there_now': here,
                  'folder_where_it_was': there, 'withdrawn_records': withdrawn, 'learned': after.get('learned')}
            self.facts['move'] = ev
            self.save()
            if after.get('state', {}).get('home', {}).get('id') != target_id or 'No such file' in here \
                    or (was and 'No such file' not in there) or withdrawn in ('', '0') or not all(moved.values()):
                raise StepFailed('the whole call did not move: ' + json.dumps(ev)[:2000])
            return ev

        def calls(self):
            self.open_brief()
            time.sleep(2)
            listed = self.both('l-brief', 'Your calls', panel=False)
            ev = {'list': listed, 'calls': [{'title': c['title'], 'state': c['state']} for c in self.calls_json()]}
            self.facts['calls'] = ev
            self.save()
            if not all(listed.values()):
                raise StepFailed("Your calls is not on RichBrief's page")
            return ev

        def quit(self):
            """The app this walk launched, quit by its recorded pid and checked gone by that pid.
            Never a name match: a Rich session's own supervisor, still reaping itself, carries the
            app's name in its arguments (walk 8)."""
            self.appearance(False)
            import os
            state = Path(os.environ.get('TESTVM_ROOT', str(Path.home() / '.richos-testvm'))) / 'run' / self.vm
            pid = (state / 'app.pid').read_text().strip()
            quit_app(self.vm)
            left = self.g(f'ps -p {pid} -o comm= 2>/dev/null || true').strip() if pid.isdigit() else 'unknown pid'
            ev = {'app_pid': pid, 'still_running': left or 'none'}
            self.facts['quit'] = ev
            self.save()
            if left:
                raise StepFailed(f'the app (pid {pid}) is still running in the guest: {left}')
            return ev

    return Walk, StepFailed


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True)
    p.add_argument('--model', type=Path, required=True, help='ggml-large-v3-turbo-q5_0.bin (meeting-walk.py audio step)')
    p.add_argument('--speech', type=Path, required=True, help='the near end, a WAV from qa/speech-wav.py at 48 kHz')
    p.add_argument('--speech-seconds', type=float, default=40)
    p.add_argument('--engine-app', type=Path, required=True, help="this branch's engine/app folder")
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
            if step == 'audio':
                folders.command([HERE / 'guest.sh', a.vm, '--push', a.speech, LABDIR + '/speech.wav'], 180)
            row['outcome'] = 'PASS'
        except (StepFailed, RuntimeError, ValueError, KeyError, subprocess.TimeoutExpired) as exc:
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
