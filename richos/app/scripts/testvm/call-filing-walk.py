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
  dismiss   another app takes the microphone with nothing due; he picks the second company on the
            prompt and dismisses it, Not this one then the voice bar's x (review rv-20261211T024857Z-9101bd54-ce8e #1: that pick
            must not reach the next, unrelated call, which the held step then is)
  held      another app takes the microphone with nothing due: "Rich files it after the call."
            (pictured); recorded ("No company yet", pictured); the notes stay in RichBrief and Rich
            asks which company (the panel's question pictured), or files it from what was said
  answer    RichBrief's page lists the call on top (pictured); its page shows the question card and
            the notes (pictured); answering the second company files it there, the app following it
            ("You answered Rich's question.", pictured)
  move      Change on that line, the list (pictured), the first company: the whole call moves
            (pictured), its recording folder is in the first company's meetings folder and in no
            other, and the ledger withdrew its notes from the conversation it left
  series    the recorded Weekly sync, one week of a series whose next two weeks are in the calendar
            copy, moved to the second company; RichOS quit, the first week gone from the copy and
            next week's occurrence underway; relaunched, the calendar sync runs and next week
            prompts "Notes go to <second company>" (review rv-20261210T234739Z-4587586f-cbc1 #1,
            rv-20261211T030127Z-9101bd54-076b #2), dismissed with Not this one
  twins     RichOS quit; two separately booked "Board sync" invitations at one start, one at his
            first company's address, the other at the second company's labeled with its name;
            relaunched, the prompt (the first invitation) says "Notes go to <first company>", never
            the other invitation's label (review rv-20261211T024857Z-9101bd54-ce8e #2), dismissed
  copies    RichOS quit; ONE invitation on two of his calendars, his label on each copy naming a
            different company of his; relaunched, the prompt asks after the call between the two
            ("... or .... Rich asks after the call."), whichever copy comes first (review
            rv-20261211T030127Z-9101bd54-076b #3), dismissed
  heldquit  RichOS quit with a held call whose notes were made and whose filing never finished (the
            state a quit leaves between the notes and Rich filing or asking: its recording, notes
            and delivered brief state written as the app writes them, no call record); relaunched,
            the app takes it up: "taking up a held call" in its log, then the question or Rich's
            filing, and the call in calls.json (review rv-20261211T014840Z-aec07559-0fae #2)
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

STEPS = ['identity', 'companion', 'audio', 'first-run', 'seed', 'decided', 'filed', 'dismiss', 'held', 'answer', 'move',
         'series', 'twins', 'copies', 'heldquit', 'calls', 'quit']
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

        def event(self, key, title, start, invited, others, uid=None, label=None, rev=1, fetched=None):
            """One meeting of his calendar copy, as the calendar sync stores a revision of it."""
            now = int(self.g('date +%s')) * 1000
            attendees = [{'name': 'Alex', 'email': invited, 'orgRelation': 'self'}] + [{'name': n, 'email': e, 'orgRelation': 'unknown'} for e, n in others]
            stamp = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(start / 1000))
            structured = {'start': {'dateTime': stamp}, 'meetingLinks': ['https://meet.google.com/abc-defg-hij']}
            if label:
                structured['label'] = label
            item = {'vendor': 'google', 'source': 'calendar', 'kind': 'event',
                    'sourceItemId': f'google:calendar:{INSTANCE}:{key}',
                    'identityKey': f'google:calendar:{INSTANCE}:{uid or "uid-" + key}|{stamp}',
                    'provenance': {'fetchedAt': fetched or now, 'vendorEtag': f'"{key}-{rev}"'},
                    'actors': {'author': {'name': others[0][1], 'email': others[0][0], 'orgRelation': 'unknown'}, 'attendees': attendees},
                    'temporal': {'occurredAt': start, 'validUntil': start + 3600 * 1000},
                    'content': {'title': title, 'text': '', 'structured': structured}}
            self.put(f'{self.zone}/google/calendar/fixture-{key}/rev-{rev}/item.json', json.dumps(item))

        def forget_event(self, key):
            self.g('rm -rf ' + shlex.quote(f'{self.zone}/google/calendar/fixture-{key}'))

        def relaunch_app(self):
            """Quit RichOS, then open it again with the sync stand-in; wait for its first calendar
            sync to decide the copy. Returns the new app log."""
            launched = relaunch(self.vm, None, self.env)
            self.applog = self.g('ls -t ' + shlex.quote(self.payload) + '/relaunch-*.log | head -1').strip()
            if not self.wait_log('call filing: synced meetings decided', 180):
                raise StepFailed('the relaunched app never decided its calendar: ' + self.tail('call filing', 5))
            self.measure()
            return {'launched': launched, 'app_log': self.applog,
                    'decided': self.g("grep 'synced meetings decided' " + shlex.quote(self.applog) + " | tail -1").strip()}

        def panel_has(self, words):
            """`words` on the meeting panel itself, never the main window behind it (its sidebar
            names every company: the first run of these steps read a company there as the prompt's)."""
            inside = ('--in', 'window', 'RichOS meeting notes')
            return bool(self.nodes('--value', words, '--contains', *inside) or self.nodes('--title', words, '--contains', *inside))

        def prompt_names(self, state, expected, other, seconds=180):
            """The calendar prompt's company line names `expected` and never `other`, read on the
            panel; pictured in both themes."""
            if not self.panel_says('Notes go to', seconds):
                self.shot(state + '-no-prompt.png')
                raise StepFailed('no calendar prompt with "Notes go to": ' + self.tail())
            self.both(state, 'Notes go to')
            return self.panel_has(expected), self.panel_has(other)

        def panel_click(self, title, seconds=30):
            """Press a control on the meeting panel whatever its role: the company line's button opens
            a list (a pop-up button) whose entries are options, not buttons (meeting-panel.js)."""
            end = time.monotonic() + seconds
            last = None
            while time.monotonic() < end:
                try:
                    self.ax('click', '--title', title, '--contains', '--first', '--in', 'window', 'RichOS meeting notes')
                    return
                except StepFailed as exc:
                    last = exc
                    time.sleep(2)
            raise StepFailed(f'no "{title}" on the meeting panel: {last}')

        def dismiss_prompt(self):
            """Not this one sets the prompt aside as the voice bar; its x closes it for good, the
            app's not-this-one answer (meeting-panel.js)."""
            self.panel_press('Not this one')
            time.sleep(1)
            self.panel_click('Close this prompt for good')
            if not self.wait_hidden(30):
                raise StepFailed('the prompt did not go away after its x was pressed')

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

            self.zone, self.me = zone, (me_first, me_second, me_any)
            # Underway now: it prompts as soon as the calendar is read (an app opened late in a
            # meeting still offers notes, meeting_calendar.rs `due`). Its next two weeks are in the
            # copy too, as a calendar sync stores a recurring series (the series step).
            event = self.event
            week = 7 * 24 * hour
            self.weekly_start = now - 60 * 1000
            for n, key in enumerate(('weekly', 'weekly-2', 'weekly-3')):
                event(key, 'Weekly sync', self.weekly_start + n * week, me_first, [(f'maya@{domain}', 'Maya Chen')], uid='uid-weekly')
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
            self.env = {'RICHOS_SERVICE_BIN': standin, 'CALLCO_REAL_SERVICE': real, 'CALLCO_INSTANCE': INSTANCE}
            launched = relaunch(self.vm, None, self.env)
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

        def dismiss(self):
            """A company picked on a no-calendar prompt that he then dismisses."""
            sid, sname, _ = SECOND
            self.wait_hidden(60)
            self.start_mic()
            if not self.panel_says('Rich files it after the call', 90):
                self.shot('dismiss-no-line.png')
                raise StepFailed('a call on no calendar did not prompt: ' + self.tail())
            self.panel_click('Choose now')
            time.sleep(1)
            self.panel_click(sname)
            if not self.panel_says('Notes go to', 20):
                self.shot('dismiss-not-chosen.png')
                raise StepFailed('picking ' + sname + ' on the prompt did not say "Notes go to"')
            chose = self.both('b-nocal-chose', sname)
            self.dismiss_prompt()
            self.stop_mic()
            ev = {'chose_on_prompt': chose, 'chosen_logged': self.log_has('chosen on the prompt (chose)')}
            self.facts['dismiss'] = ev
            self.save()
            if not ev['chosen_logged']:
                raise StepFailed('the pick on the prompt was never recorded: ' + self.tail('call filing', 5))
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

        def series(self):
            """His correction of a recurring series holds for next week through the next sync."""
            fid, fname, _ = self.first
            sid, sname, _ = SECOND
            weekly = next((c for c in self.calls_json() if c.get('title') == 'Weekly sync'), None)
            if not weekly:
                raise StepFailed('no recorded Weekly sync to correct')
            self.open_brief()
            self.click_text('Weekly sync', contains=True)
            time.sleep(3)
            before = self.log_has('the whole call moved (moved)')
            self.press_rightmost('Change')
            time.sleep(1)
            self.press_option(sname)
            if not self.wait_log('the whole call moved (moved)', 120, more_than=before):
                self.shot('series-not-moved.png')
                raise StepFailed('moving the Weekly sync did not finish: ' + self.tail('call filing', 5))
            facts_after_move = self.read_json(self.corpus() + '/ceo/call-filing/facts.json').get('series', {}).get('uid-weekly')
            # Quit; next week is underway now, the recorded week gone from the copy (it would prompt
            # again first), the week after still cached; open RichOS again: the sync runs at launch.
            quit_app(self.vm)
            self.forget_event('weekly')
            now = int(self.g('date +%s')) * 1000
            self.event('weekly-2', 'Weekly sync', now - 60 * 1000, self.me[0], [(f'maya@{self.first[2]}', 'Maya Chen')],
                       uid='uid-weekly', rev=2, fetched=now + 1)
            ev = self.relaunch_app()
            seen, wrong = self.prompt_names('s-next-week', sname, fname)
            self.dismiss_prompt()
            ev.update({'series_after_move': facts_after_move, 'prompt_named_second': seen, 'prompt_named_first': wrong,
                       'series_after_sync': self.read_json(self.corpus() + '/ceo/call-filing/facts.json').get('series', {}).get('uid-weekly')})
            self.facts['series'] = ev
            self.save()
            if not seen or wrong:
                raise StepFailed('next week did not prompt for ' + sname + ' after the sync: ' + json.dumps(ev)[:2000])
            return ev

        def twins(self):
            """Two invitations with one title and one start, booked by two companies."""
            fid, fname, fdomain = self.first
            sid, sname, sdomain = SECOND
            quit_app(self.vm)
            self.forget_event('weekly-2')
            now = int(self.g('date +%s')) * 1000
            start = now - 60 * 1000
            # Sorted by start, then event id, the prompt keeps twin-a (meeting_calendar.rs `meetings`).
            self.event('twin-a', 'Board sync', start, self.me[0], [(f'ana@{fdomain}', 'Ana Ortiz')])
            self.event('twin-b', 'Board sync', start, self.me[1], [(f'tom@{sdomain}', 'Tom Okafor')], label=sname)
            ev = self.relaunch_app()
            seen, wrong = self.prompt_names('t-twins', fname, sname)
            self.dismiss_prompt()
            ev.update({'prompt_named_first': seen, 'prompt_named_second': wrong})
            self.facts['twins'] = ev
            self.save()
            if not seen or wrong:
                raise StepFailed("the first invitation's prompt took the other invitation's label: " + json.dumps(ev)[:2000])
            return ev

        def copies(self):
            """One invitation on two calendars whose labels name two of his companies."""
            fid, fname, fdomain = self.first
            sid, sname, _ = SECOND
            quit_app(self.vm)
            self.forget_event('twin-a')
            self.forget_event('twin-b')
            now = int(self.g('date +%s')) * 1000
            start = now - 60 * 1000
            self.event('copy-a', 'Supplier check-in', start, self.me[0], [('pat@supplier.example', 'Pat Lee')], uid='uid-copies', label=fname)
            self.event('copy-b', 'Supplier check-in', start, self.me[1], [('pat@supplier.example', 'Pat Lee')], uid='uid-copies', label=sname)
            ev = self.relaunch_app()
            if not self.panel_says('Rich asks after the call', 180):
                self.shot('c-copies-no-question.png')
                ev['prompt'] = 'no "Rich asks after the call" line'
                self.facts['copies'] = ev
                self.save()
                raise StepFailed('copies labeled for two companies did not prompt as a two-company call: ' + self.tail())
            seen = self.both('c-copies', 'Rich asks after the call')
            names = {'first': self.panel_has(fname), 'second': self.panel_has(sname)}
            self.dismiss_prompt()
            ev.update({'two_company_line': seen, 'names_on_prompt': names})
            self.facts['copies'] = ev
            self.save()
            if not all(seen.values()) or not all(names.values()):
                raise StepFailed('the two-company prompt does not name both companies: ' + json.dumps(ev)[:2000])
            return ev

        def heldquit(self):
            """A held call whose filing a quit cut short is taken up at the next launch."""
            quit_app(self.vm)
            self.forget_event('copy-a')
            self.forget_event('copy-b')
            now = int(self.g('date +%s')) * 1000
            name = time.strftime('%Y-%m-%dT%H-%M-%SZ', time.gmtime(now / 1000 - 1800)) + '--system--call'
            folder = self.corpus() + '/ceo/evidence/unfiled/meetings/' + name
            self.put(folder + '/meeting.json', json.dumps({
                'title': None, 'eventId': None, 'dateLine': time.strftime('%-d %B %Y', time.gmtime(now / 1000)),
                'startedAt': now - 1800 * 1000, 'endedAt': now - 1200 * 1000, 'stoppedEarly': True, 'manual': False,
                'entity': None, 'thread': None, 'warnings': [], 'filing': {'home': None, 'rung': None, 'two': None, 'meeting': None}}))
            self.put(folder + '/brief.md', '**Supplier terms · ' + time.strftime('%-d %B %Y', time.gmtime(now / 1000)) + '**\n\n'
                     '**Decisions:** None recorded.\n\n**Discussion:** Delivery dates for the spring order.\n')
            self.put(folder + '/brief-state.json', json.dumps({'attempts': 1, 'delivered': True, 'failure_said': False}))
            ev = self.relaunch_app()
            if not self.wait_log('taking up a held call a previous launch left unfiled', 60):
                raise StepFailed('the held call was not taken up at launch: ' + self.tail('call filing', 8))
            end = time.monotonic() + 600
            call = None
            while time.monotonic() < end:
                call = next((c for c in self.calls_json() if c['id'] == name), None)
                if call and (call.get('question') or call.get('state', {}).get('state') == 'filed'):
                    break
                time.sleep(3)
            ev.update({'call': call, 'log': self.tail('call filing', 8)})
            self.facts['heldquit'] = ev
            self.save()
            if not call or not (call.get('question') or call.get('state', {}).get('state') == 'filed'):
                raise StepFailed('the held call was neither asked about nor filed after the relaunch: ' + json.dumps(ev)[:2000])
            if call.get('question'):
                ev['asked_on_panel'] = self.both('h-relaunch-q', 'Which company')
                self.click_text('Later', seconds=20)
                self.wait_hidden(30)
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
