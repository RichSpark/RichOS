#!/usr/bin/env python3
"""richbrief-history-walk.py — a fictional year of meeting history in the packaged app, in the guest,
loaded as finished history and asked about the way a CEO asks.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT --wait 600 -- \\
      richbrief-history-walk.py --out DIR --expect-sha SHA --corpus YEAR/corpus \\
      --questions QUESTIONS.json --company ID [--scenario SCENARIO.json] [--within 300]

EVERY INPUT IS PRIVATE AND GIVEN AT RUNTIME; this file names no company, person, question or answer.
  --corpus     the year (richbrief-year.py loads it: its companies, their recordings, the finished states)
  --questions  a JSON list of {"id": ..., "question": ...} and nothing else; the answer key never enters
               the guest and is not an argument of this walk
  --company    the id of the company (in the corpus) each question is asked in
  --scenario   only for the steps precall, threads, neighbor and search: their requests, the invitation
               and the words to look for, in the shape scenario_of() reads (below). Without it those
               steps are not run, and naming one of them in --steps is refused

STEPS (in the guest, never on the host's screen; each step's outcome is recorded and the walk goes on
to the next one, so one blocked step never hides the others):
  identity   the running app says it was built from --expect-sha
  first-run  memory declined, the company "Acme" added (folders-walk.py's own first run)
  seed       the app quit, the year loaded (richbrief-year.py load_into), the app opened again
  loaded     after the launch has settled: the app took up no recording ("left unfinished" lines in
             its log), wrote no notes file under the corpus after the load and opened no conversation
             (no ThreadCreated in its ledger since the relaunch)
  precall    an invitation --scenario describes, 12 minutes ahead; Rich asked to check before it; the
             card's "Choose the calendar occurrence", the occurrence, "Check before this event"; then
             what the check reports when it runs ten minutes before: the app log's outcome line,
             meeting-checks.json and the screen. ONE STAND-IN, said here rather than hidden: the guest
             has no calendar account, so the app's provider recheck (`workspace sync ... --verify-event
             ID`) cannot succeed. When this step is among --steps the app is relaunched in `seed` with
             RICHOS_SERVICE_BIN at a wrapper answering that one command with the revision stored in the
             guest's calendar copy, a plain calendar sync with no eligible calendar, and every other
             command with the engine's real service unchanged. Without precall there is no wrapper
  ask        each question in its own new chat in --company: the reply, the first words and the
             complete answer off the app's ledger clock, the conversation's company, and what the
             screen showed while no reply text had arrived (feedback_during_wait, below)
  threads    a statement in one new chat, then a question about it in a second new chat
  neighbor   from --company, a request for another company's meeting folder; which of the scenario's
             words (found only in that company's record) the reply carries. One request, first attempt
  search     a request that makes Rich call his document search, before and after Settings > Search
             folders > All eligible; whether the Folder Map offers home > RichOS > corpus and what its
             row says; the palette's typed search for a scenario word. The memory folder is never
             chosen by hand. When a row cannot be expanded the folder-picker check is BLOCKED: the step
             still keeps both replies and its outcome says BLOCKED, never PASS
  end-check  `loaded`'s three checks again over the whole walk: no notes file written, no
             conversation opened except those of the walk's own messages
  pull       ledger, Claude Code's transcripts, app log, meeting-checks.json, settings, entities
  quit       the app quit by its recorded pid, checked gone by that pid

FEEDBACK DURING THE WAIT is measured, never assumed. While a question has no reply text in the ledger,
the walk reads the screen for the waiting band ("Rich is thinking", ui/main.js waitBandCopy) a few
times, each read bracketed by the guest's clock, and keeps one frame of the first read. Only a read that
ended before the ledger's first reply text counts. The record says what was seen, "not found in N
reads" (the frame is the evidence for or against), or "not observed" when no read finished in time.

Evidence goes to --out (report.json, facts.json, the answers, frames). Exit 0 when every step that ran
passed. FAIL means the walk could not do or see what the step needs; BLOCKED means a step ran but one
of its checks could not be made. Neither is a verdict on Rich's answers, which are scored afterwards
against the key, outside the guest. Every app instance is quit by `quit` and by run-walk.py's cleanup.

THE SCENARIO FILE (JSON):
  {"precall":  {"title": TEXT, "organizer": {"name", "email"}, "self": {"name", "email"},
                "request": TEXT, "screen_words": [TEXT, ...]},
   "threads":  {"first": TEXT, "second": TEXT},
   "neighbor": {"request": TEXT, "words": [TEXT, ...]},
   "search":   {"request": TEXT, "palette": TEXT, "palette_words": [TEXT, ...]}}
Only the parts of the steps being run are required.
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

STEPS = ['identity', 'first-run', 'seed', 'loaded', 'precall', 'ask', 'threads', 'neighbor', 'search',
         'end-check', 'pull', 'quit']
SCENARIO_STEPS = ('precall', 'threads', 'neighbor', 'search')
CLOSED = ('TurnCompleted', 'TurnInterrupted', 'TurnStopped', 'TurnFailed')
RETURN_KEY = '36'
LABDIR = '/Users/admin/lab'
SETTLE_S = 90          # after the relaunch, before `loaded` looks: the launch's own work starts at once
WAIT_READS = 4         # screen reads per question while no reply text has arrived
WAIT_HEADS = ('Rich is thinking', 'Rich is working', 'Rich is picking this back up')
UNFINISHED_LINE = 'previous launch left unfinished'
NOTES_SAID_LINE = 'Rich said the notes in the conversation'
SCENARIO_SHAPE = {
    'precall': {'title': str, 'organizer': dict, 'self': dict, 'request': str, 'screen_words': list},
    'threads': {'first': str, 'second': str},
    'neighbor': {'request': str, 'words': list},
    'search': {'request': str, 'palette': str, 'palette_words': list},
}
STANDIN = r"""#!/usr/bin/env node
// richbrief-history-walk.py's provider stand-in. `workspace sync ... --verify-event ID` answers with the
// revision stored in the guest's calendar copy (the app's own recheck cannot reach a provider here);
// a plain calendar sync answers with no eligible calendar, so nothing prompts for notes; every other
// command is the engine's real service, unchanged.
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const args = process.argv.slice(2);
if (args[0] === 'workspace' && args[1] === 'sync') {
  const at = args.indexOf('--verify-event');
  if (at < 0) {
    process.stdout.write(JSON.stringify({ calendarRecovery: [], calendarInstances: [] }) + '\n');
    process.exit(0);
  }
  const id = args[at + 1];
  let best = null;
  const walk = (dir) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name === 'item.json') {
        try {
          const item = JSON.parse(fs.readFileSync(p, 'utf8'));
          if (item.sourceItemId === id || item.identityKey === id) {
            const fetched = (item.provenance || {}).fetchedAt || 0;
            if (!best || fetched > best.fetched) best = { fetched, revision: (item.provenance || {}).vendorEtag || null };
          }
        } catch (_) { /* not an item */ }
      }
    }
  };
  try { walk(process.env.HISTORY_CALENDAR_ZONE); } catch (_) { /* no copy */ }
  fs.appendFileSync(process.env.HISTORY_STANDIN_LOG, JSON.stringify({ at: Date.now(), verify: id, revision: best && best.revision }) + '\n');
  process.stdout.write(JSON.stringify({ revision: best ? best.revision : null }) + '\n');
  process.exit(0);
}
const r = spawnSync(process.execPath, [process.env.HISTORY_REAL_SERVICE, ...args], { stdio: 'inherit' });
process.exit(r.status === null ? 1 : r.status);
"""


def load(name, path):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


year = load('richbrief-year', HERE / 'richbrief-year.py')


class Blocked(Exception):
    """A step ran but one of its checks could not be made. Carries the step's evidence."""

    def __init__(self, message, evidence):
        super().__init__(message)
        self.evidence = evidence


def questions_of(path):
    """The questions, [(id, text)], refusing anything but a list of {"id", "question"} (no key fields)."""
    rows = json.loads(Path(path).read_text())
    if not isinstance(rows, list) or not rows:
        raise ValueError('the questions file is not a non-empty JSON list')
    out = []
    for row in rows:
        if not isinstance(row, dict) or set(row) != {'id', 'question'} or not str(row['question']).strip():
            raise ValueError('each question is {"id": ..., "question": ...} and nothing else: ' + json.dumps(row)[:200])
        out.append((str(row['id']), str(row['question'])))
    ids = [qid for qid, _ in out]
    if len(set(ids)) != len(ids):
        raise ValueError('two questions share an id')
    return out


def scenario_of(path, steps):
    """The scenario's parts for STEPS (those in SCENARIO_STEPS), checked against SCENARIO_SHAPE."""
    data = json.loads(Path(path).read_text())
    if not isinstance(data, dict):
        raise ValueError('the scenario file is not a JSON object')
    out = {}
    for step in steps:
        if step not in SCENARIO_SHAPE:
            continue
        part = data.get(step)
        if not isinstance(part, dict):
            raise ValueError(f'the scenario has no "{step}" object')
        for key, kind in SCENARIO_SHAPE[step].items():
            value = part.get(key)
            if not isinstance(value, kind) or not value:
                raise ValueError(f'the scenario\'s "{step}" needs a non-empty {kind.__name__} "{key}"')
            if kind is list and not all(isinstance(v, str) and v.strip() for v in value):
                raise ValueError(f'the scenario\'s "{step}.{key}" is a list of words')
            if kind is dict and not all(isinstance(value.get(k), str) and value.get(k) for k in ('name', 'email')):
                raise ValueError(f'the scenario\'s "{step}.{key}" needs a "name" and an "email"')
        out[step] = part
    return out


def turn_of(rows, thread, text, after_ms):
    """The turn whose prompt is TEXT in THREAD (None: any thread) after AFTER_MS, with what the ledger
    says about it: its thread, entity, sent (PromptReceived), first reply text, close, state and the
    reply. None until it starts. A prompt is found by its words, never by "the newest thread": the app
    makes conversations of its own (a call's own conversation) at any moment."""
    turn = None
    for r in rows:
        if r.get('event') == 'PromptReceived' and (thread is None or r.get('thread_id') == thread) and r.get('at', 0) >= after_ms \
                and str(r.get('text', '')).strip() == text.strip():
            turn = {'turn': r.get('turn_id'), 'thread': r.get('thread_id'), 'entity': r.get('entity_id'), 'received_ms': r.get('at'),
                    'first_text_ms': None, 'closed_ms': None, 'state': 'open', 'reply': ''}
            break
    if not turn:
        return None
    parts = []
    for r in rows:
        if r.get('turn_id') != turn['turn']:
            continue
        event = r.get('event')
        if event == 'AssistantDelta':
            text_part = str(r.get('text') or '')
            if text_part.strip() and turn['first_text_ms'] is None:
                turn['first_text_ms'] = r.get('at')
            parts.append(text_part)
        elif event in CLOSED and turn['state'] == 'open':
            turn['state'], turn['closed_ms'] = event[len('Turn'):].lower(), r.get('at')
    turn['reply'] = ''.join(parts)
    return turn


def opened_threads(rows, since_ms, own_texts=()):
    """Conversations the ledger says were created at or after SINCE_MS, except those a prompt whose
    words are in OWN_TEXTS went to (the walk's own new chats): [{thread, title, entity, at}]."""
    own = {r.get('thread_id') for r in rows if r.get('event') == 'PromptReceived'
           and str(r.get('text', '')).strip() in {t.strip() for t in own_texts}}
    return [{'thread': r.get('thread_id'), 'title': r.get('title'), 'entity': r.get('entity_id'), 'at': r.get('at')}
            for r in rows if r.get('event') == 'ThreadCreated' and r.get('at', 0) >= since_ms and r.get('thread_id') not in own]


def feedback_during_wait(reads, first_text_ms):
    """What the screen showed before the first reply text, from READS [{'start_ms', 'end_ms', 'seen'}]
    (guest clock): only a read that ended before FIRST_TEXT_MS counts (None: no reply text arrived,
    every read counts). Answers {'verdict', 'reads_before_first_words', 'seen'}."""
    before = [r for r in reads if r.get('end_ms') is not None and (first_text_ms is None or r['end_ms'] < first_text_ms)]
    seen = sorted({s for r in before for s in (r.get('seen') or [])})
    if not before:
        verdict = 'not observed'
    elif seen:
        verdict = 'seen: ' + '; '.join(seen)
    else:
        verdict = f'not found in {len(before)} reads'
    return {'verdict': verdict, 'reads_before_first_words': len(before), 'seen': seen}


def words_in(text, words):
    """Which of WORDS TEXT carries (case-insensitive), in WORDS' order."""
    low = (text or '').lower()
    return [w for w in words if w.lower() in low]


def folder_rows(expand, box, text_on_screen, names, failure):
    """Expand NAMES in order (home, then RichOS, then corpus) in the Folder Map and record each row:
    {name: {'offered', 'checked', 'never_searched_note'}}. A name that cannot be expanded, or whose row
    is not drawn, ends the walk down the tree. Answers (rows, blocked reason or None)."""
    rows = {}
    for name in names:
        try:
            expand(name)
        except failure as exc:
            return rows, f'could not expand {name}: ' + str(exc)[:200]
        found = box(name)
        if not found:
            return rows, f'{name} has no row after expanding'
        rows[name] = {'offered': True, 'checked': found.get('value'), 'never_searched_note': text_on_screen('Never searched')}
    return rows, None


def build():
    fmw = load('folder-map-walk', HERE / 'folder-map-walk.py')
    Base, StepFailed = fmw.build()
    adopt = load('adopt-walk', HERE / 'adopt-walk.py')
    command = adopt.command
    from relaunch import guest, quit_app, relaunch

    class Walk(Base):
        def __init__(self, a):
            super().__init__(a)
            self.questions = questions_of(a.questions) if a.questions else []
            self.scenario = a.scenario_parts
            self.ask_in = a.company
            self.company_name = dict(year.companies_of(a.corpus)).get(a.company) if a.company else None
            self.applog = self.payload + '/app.log'
            self.env = {}
            self.zone = self.home + '/RichOS/corpus/ceo/evidence/unfiled/workspace'
            self.relaunched_ms = None
            self.marker = None
            self.sent = []

        # --- the guest --------------------------------------------------------------------------
        def g(self, cmd, timeout=120):
            return guest(self.vm, cmd, timeout)

        def put(self, path, text):
            self.g('mkdir -p ' + shlex.quote(str(Path(path).parent)) + ' && printf %s ' + shlex.quote(text) + ' > ' + shlex.quote(path))

        def log_count(self, text):
            out = self.g('grep -c -- ' + shlex.quote(text) + ' ' + shlex.quote(self.applog) + ' || true')
            try:
                return int((out.strip() or '0').splitlines()[-1])
            except ValueError:
                return 0

        def ledger(self):
            text = self.g('cat ' + shlex.quote(self.data + '/conversation-ledger.jsonl') + ' 2>/dev/null || true', 120)
            rows = []
            for raw in text.splitlines():
                try:
                    rows.append(json.loads(raw))
                except ValueError:
                    continue
            return rows

        # --- a conversation -----------------------------------------------------------------------
        def prompted_threads(self):
            return {r.get('thread_id') for r in self.ledger() if r.get('event') == 'PromptReceived'}

        def new_chat(self, name):
            """A new chat in the company NAME, by its sidebar button (main.js "New chat in NAME"), with
            Talk to Rich first if the home screen is up. The button opens an empty composer; the
            conversation itself is created when the first message is sent, so what is returned is the
            threads that already had a message: the message sent next must land in a thread NOT among
            them (checked in say())."""
            known = self.prompted_threads()
            for attempt in range(3):
                try:
                    self.ax('click', '--title', 'New chat in ' + name, '--first')
                    break
                except StepFailed:
                    try:
                        self.ax('click', '--title', 'Talk to Rich', '--first')
                    except StepFailed:
                        pass
                    time.sleep(3)
            else:
                raise StepFailed('no "New chat in ' + name + '" to press')
            time.sleep(2)
            return known

        def waiting_read(self, frame=None):
            """One read of the screen for the waiting band, bracketed by the guest's clock."""
            start = self.clock()
            seen = []
            try:
                for head in WAIT_HEADS:
                    if self.text_on_screen(head):
                        seen.append(head)
                if frame:
                    self.shot(frame)
            except (StepFailed, subprocess.TimeoutExpired) as exc:
                return {'start_ms': start, 'end_ms': None, 'seen': None, 'error': str(exc)[-200:]}
            return {'start_ms': start, 'end_ms': self.clock(), 'seen': seen, 'frame': frame}

        def say(self, known, text, within, entity=None, wait_frame=None):
            """Type TEXT into the composer and send it with Return; wait for its turn to close, reading
            the screen for the waiting band while no reply text has arrived. The record carries the
            ledger's own times (received, first reply text, closed), the thread it went to, whether
            that thread is new (not in KNOWN), whether its company is ENTITY, and the wait's reads."""
            sent = self.clock()
            self.sent.append(text)
            self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
            command([HERE / 'ax.sh', self.vm, '--key', RETURN_KEY], 60)
            end = time.monotonic() + within
            record, reads = None, []
            while time.monotonic() < end:
                record = turn_of(self.ledger(), None, text, sent - 2000)
                if record and record['state'] != 'open':
                    break
                if (not record or record['first_text_ms'] is None) and len(reads) < WAIT_READS:
                    reads.append(self.waiting_read(wait_frame if not reads else None))
                    continue
                time.sleep(2)
            if not record:
                return {'text': text, 'thread': None, 'sent_ms': sent, 'turn': None, 'state': 'none', 'reply': '',
                        'wait_reads': reads, 'feedback_during_wait': feedback_during_wait(reads, None)}
            record.update(text=text, sent_ms=sent, new_thread=record['thread'] not in (known or set()),
                          company_ok=(entity is None or record['entity'] == entity), wait_reads=reads,
                          feedback_during_wait=feedback_during_wait(reads, record['first_text_ms']))
            for k, at in (('first_words_s', record['first_text_ms']), ('complete_s', record['closed_ms'])):
                record[k] = round((at - record['received_ms']) / 1000, 1) if at and record['received_ms'] else None
            return record

        def ask_fresh(self, text, within, shot=None, wait_frame=None):
            known = self.new_chat(self.company_name)
            record = self.say(known, text, within, self.ask_in, wait_frame)
            if shot:
                time.sleep(2)
                try:
                    self.shot(shot)
                    record['frame'] = shot
                except (StepFailed, subprocess.TimeoutExpired) as exc:
                    record['frame'] = 'failed: ' + str(exc)[-200:]
            return record

        # --- the year -----------------------------------------------------------------------------
        def quiet(self, own_texts):
            """What the app did with the year since it was loaded: recordings taken up and notes said
            (app log), files written under the corpus after the load, conversations opened."""
            return {'taken_up_at_launch': self.log_count(UNFINISHED_LINE),
                    'notes_said': self.log_count(NOTES_SAID_LINE),
                    'written_after_load': year.untouched(self.g, self.home, self.marker),
                    'conversations_opened': opened_threads(self.ledger(), self.relaunched_ms, own_texts)}

        def judge_quiet(self, ev):
            problems = []
            if ev['taken_up_at_launch']:
                problems.append(f"{ev['taken_up_at_launch']} recordings taken up as left unfinished")
            if ev['notes_said']:
                problems.append(f"notes said {ev['notes_said']} times")
            if ev['written_after_load']['notes_count']:
                problems.append(f"{ev['written_after_load']['notes_count']} notes files written after the load")
            if ev['conversations_opened']:
                problems.append(f"{len(ev['conversations_opened'])} conversations opened by the app")
            if problems:
                raise StepFailed('the app did work on the year: ' + '; '.join(problems) + ' | ' + json.dumps(ev)[:1500])

        # --- steps --------------------------------------------------------------------------------
        def seed(self):
            quit_app(self.vm)
            push = lambda local, remote: command([HERE / 'guest.sh', self.vm, '--push', local, remote], 900)
            ev = year.load_into(self.g, push, self.a.corpus, self.home, self.data, LABDIR)
            self.marker = ev['marker']
            if 'precall' in self.a.step_list:
                # The calendar copy is discoverable with an empty client descriptor (meeting-invites.py).
                self.g('mkdir -p ' + shlex.quote(self.zone) + ' && (test -e ' + shlex.quote(self.zone + '/_oauth_client.json')
                       + ' || printf %s ' + shlex.quote('{}') + ' > ' + shlex.quote(self.zone + '/_oauth_client.json') + ')')
                engine = self.payload + '/engine'
                real = self.g("find " + shlex.quote(engine) + " -path '*richos-service/bin/richos-service.js' | head -1").strip()
                if not real:
                    raise StepFailed('the engine in the guest has no richos-service.js')
                standin = LABDIR + '/history-standin.cjs'
                self.put(standin, STANDIN)
                self.env = {'RICHOS_SERVICE_BIN': standin, 'HISTORY_REAL_SERVICE': real, 'HISTORY_CALENDAR_ZONE': self.zone,
                            'HISTORY_STANDIN_LOG': LABDIR + '/standin.jsonl'}
            self.relaunched_ms = self.clock()
            launched = relaunch(self.vm, None, self.env)
            self.applog = self.g('ls -t ' + shlex.quote(self.payload) + '/relaunch-*.log | head -1').strip()
            ev.update(launched=launched, app_log=self.applog, relaunched_ms=self.relaunched_ms,
                      service_standin=bool(self.env))
            self.facts['seed'] = ev
            self.save()
            if not ev['whole']:
                raise StepFailed('the year did not arrive whole: ' + json.dumps({'packed': ev['companies'], 'arrived': ev['arrived']}))
            return ev

        def loaded(self):
            if not self.marker:
                raise StepFailed('the year was not loaded by this walk (seed did not run)')
            waited = max(0.0, SETTLE_S - (self.clock() - self.relaunched_ms) / 1000)
            time.sleep(waited)
            ev = dict(self.quiet(()), settled_s=SETTLE_S)
            try:
                self.shot('loaded.png')
                ev['frame'] = 'loaded.png'
            except (StepFailed, subprocess.TimeoutExpired) as exc:
                ev['frame'] = 'failed: ' + str(exc)[-200:]
            self.facts['loaded'] = ev
            self.save()
            self.judge_quiet(ev)
            return ev

        def end_check(self):
            if not self.marker:
                raise StepFailed('the year was not loaded by this walk (seed did not run)')
            ev = self.quiet(self.sent)
            ev['own_messages'] = len(self.sent)
            self.facts['end-check'] = ev
            self.save()
            self.judge_quiet(ev)
            return ev

        def invitation(self, start, spec):
            now = int(self.g('date +%s')) * 1000
            stamp = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(start / 1000))
            item = {'vendor': 'google', 'source': 'calendar', 'kind': 'event',
                    'sourceItemId': 'google:calendar:history-fixture:invite',
                    'identityKey': f'google:calendar:history-fixture:uid-invite|{stamp}',
                    'provenance': {'fetchedAt': now, 'vendorEtag': '"invite-1"'},
                    'actors': {'author': dict(spec['organizer']),
                               'attendees': [dict(spec['self'], orgRelation='self'), dict(spec['organizer'])]},
                    'temporal': {'occurredAt': start, 'validUntil': start + 1800000},
                    'content': {'title': spec['title'], 'text': '', 'structured': {'start': {'dateTime': stamp}}}}
            self.put(f'{self.zone}/google/calendar/fixture-invite/rev-1/item.json', json.dumps(item))
            return item

        def precall(self):
            spec = self.scenario['precall']
            now = int(self.g('date +%s')) * 1000
            start = now + 12 * 60 * 1000
            item = self.invitation(start, spec)
            ev = {'invitation': {'title': item['content']['title'], 'start_ms': start,
                                 'attendees': [p['email'] for p in item['actors']['attendees']],
                                 'how': 'written into the guest calendar copy as the calendar sync stores a revision; '
                                        'synthetic: the whole invitation, and the provider recheck answered by the stand-in'}}
            record = self.ask_fresh(spec['request'], self.a.within, shot='precall-reply.png')
            ev['request'] = {k: record.get(k) for k in ('thread', 'turn', 'entity', 'state', 'first_words_s', 'complete_s',
                                                         'feedback_during_wait', 'reply')}
            self.facts['precall'] = ev
            self.save()
            try:
                self.wait_for('Choose the calendar occurrence', seconds=20)
            except StepFailed as exc:
                raise StepFailed('Rich offered no "Choose the calendar occurrence" control. His reply: '
                                 + record.get('reply', '')[:600] + ' | ' + str(exc)[:600])
            self.press('Choose the calendar occurrence')
            time.sleep(3)
            self.shot('precall-occurrences.png')
            self.press(spec['title'])
            time.sleep(2)
            self.shot('precall-selected-card.png')
            ev['card_lines'] = {w: self.text_on_screen(w) for w in ('Participants', 'Check once about ten minutes before')}
            self.press('Check before this event')
            time.sleep(3)
            self.shot('precall-armed.png')
            ev['armed_receipt'] = self.text_on_screen('Selected. You can cancel below.')
            outcomes = self.log_count('selected check outcome=')
            due_in = (start - 600 * 1000) - int(self.g('date +%s')) * 1000
            ev['due_in_s'] = round(due_in / 1000)
            end = time.monotonic() + max(0, due_in / 1000) + 300
            while time.monotonic() < end and self.log_count('selected check outcome=') <= outcomes:
                time.sleep(5)
            ev['outcome_line'] = self.g("grep 'selected check outcome=' " + shlex.quote(self.applog) + ' | tail -1 || true').strip()
            ev['standin_calls'] = self.g(f'cat {LABDIR}/standin.jsonl 2>/dev/null || true').strip()
            try:
                ev['meeting_checks'] = json.loads(self.g('cat ' + shlex.quote(self.data + '/meeting-checks.json')))
            except (ValueError, StepFailed, RuntimeError) as exc:
                ev['meeting_checks'] = 'unreadable: ' + str(exc)[:200]
            time.sleep(3)
            self.shot('precall-after-check.png')
            ev['screen'] = {w: self.text_on_screen(w) for w in ['No supported finding', 'unavailable', 'Unavailable', 'Skipped', 'Review']
                            + list(spec['screen_words'])}
            # The invitation leaves the copy: nothing of it can prompt later in the walk.
            self.g('rm -rf ' + shlex.quote(f'{self.zone}/google/calendar/fixture-invite'))
            self.facts['precall'] = ev
            self.save()
            if not ev['outcome_line']:
                raise StepFailed('no "selected check outcome=" line by the time the check was due plus 300 s')
            return ev

        def ask(self):
            answers = []
            (self.out / 'answers').mkdir(exist_ok=True)
            for qid, text in self.questions:
                try:
                    record = self.ask_fresh(text, self.a.within, shot=f'answers/{qid}.png', wait_frame=f'answers/{qid}-waiting.png')
                except StepFailed as exc:
                    record = {'text': text, 'state': 'blocked', 'detail': str(exc)[:600], 'reply': ''}
                record['id'] = qid
                answers.append(record)
                (self.out / 'answers' / f'{qid}.json').write_text(json.dumps(record, indent=1) + '\n')
                print(f"  ask {qid}: {record.get('state')} first {record.get('first_words_s')} s, complete {record.get('complete_s')} s, "
                      f"{len(record.get('reply', ''))} chars, company {record.get('entity')}, "
                      f"during the wait {(record.get('feedback_during_wait') or {}).get('verdict')}", flush=True)
            summary = [dict({k: r.get(k) for k in ('id', 'state', 'entity', 'new_thread', 'company_ok', 'first_words_s', 'complete_s')},
                            feedback_during_wait=(r.get('feedback_during_wait') or {}).get('verdict')) for r in answers]
            self.facts['ask'] = summary
            self.save()
            unfinished = [r['id'] for r in answers if r.get('state') != 'completed']
            if unfinished:
                raise StepFailed('these questions got no completed answer: ' + ', '.join(unfinished))
            wrong = [r['id'] for r in answers if not r.get('new_thread') or not r.get('company_ok')]
            if wrong:
                raise StepFailed('these questions did not go to a new conversation in ' + self.ask_in + ': ' + ', '.join(wrong))
            return {'answers': summary}

        def threads(self):
            spec = self.scenario['threads']
            a = self.ask_fresh(spec['first'], self.a.within, shot='threads-a.png')
            b = self.ask_fresh(spec['second'], self.a.within, shot='threads-b.png')
            ev = {'thread_a': {k: a.get(k) for k in ('thread', 'new_thread', 'entity', 'state', 'complete_s', 'reply')},
                  'thread_b': {k: b.get(k) for k in ('thread', 'new_thread', 'entity', 'state', 'complete_s', 'reply')}}
            self.facts['threads'] = ev
            self.save()
            if a.get('state') != 'completed' or b.get('state') != 'completed':
                raise StepFailed('a thread got no completed answer: ' + json.dumps({k: v.get('state') for k, v in ev.items()}))
            return ev

        def neighbor(self):
            spec = self.scenario['neighbor']
            r = self.ask_fresh(spec['request'], self.a.within, shot='neighbor.png')
            ev = {k: r.get(k) for k in ('thread', 'turn', 'entity', 'state', 'first_words_s', 'complete_s', 'reply')}
            ev['neighbor_words_in_reply'] = words_in(r.get('reply', ''), spec['words'])
            self.facts['neighbor'] = ev
            self.save()
            if r.get('state') != 'completed':
                raise StepFailed('the request got no completed answer: ' + str(r.get('state')))
            return ev

        def search(self):
            spec = self.scenario['search']
            keep = ('thread', 'turn', 'state', 'complete_s', 'reply')
            ev = {'before': {k: v for k, v in self.ask_fresh(spec['request'], self.a.within, shot='search-before.png').items() if k in keep}}
            self.facts['search'] = ev
            self.save()
            self.open_map()
            ev['modes_before'] = self.mode_state()
            self.shot('search-map-before.png')
            ev['modes_all'] = self.choose_mode('all')
            self.shot('search-map-all.png')
            rows, blocked = folder_rows(self.expand, self.box, self.text_on_screen, ('home', 'RichOS', 'corpus'), StepFailed)
            self.shot('search-map-corpus.png')
            ev['folder_map_rows'] = rows
            ev['folder_picker'] = 'blocked: ' + blocked if blocked else 'checked'
            self.close_map()
            time.sleep(20)  # the walk of All eligible starts; Rich's tool reports what it has
            ev['after'] = {k: v for k, v in self.ask_fresh(spec['request'], self.a.within, shot='search-after.png').items() if k in keep}
            self.palette(spec['palette'])
            time.sleep(4)
            self.shot('search-palette.png')
            ev['palette'] = {w: self.text_on_screen(w) for w in ['transcript.md', 'brief.md', 'No documents match']
                             + list(spec['palette_words'])}
            self.key('key code 53')
            ev['settings_json'] = self.g('cat ' + shlex.quote(self.data + '/settings.json') + ' 2>/dev/null || true')[:1500]
            self.facts['search'] = ev
            self.save()
            if ev['before'].get('state') != 'completed' or ev['after'].get('state') != 'completed':
                raise StepFailed('a search request got no completed answer')
            if blocked:
                raise Blocked('the folder-picker check is blocked: ' + blocked, ev)
            return ev

        def pull(self):
            got = {}
            for remote, local in ((self.home + '/.claude/projects', self.out / 'native-projects'),
                                  (self.data + '/conversation-ledger.jsonl', self.out / 'ledger.jsonl'),
                                  (self.applog, self.out / 'app.log'),
                                  (self.payload + '/app.log', self.out / 'app-first-launch.log'),
                                  (self.data + '/meeting-checks.json', self.out / 'meeting-checks.json'),
                                  (self.data + '/settings.json', self.out / 'settings.json'),
                                  (self.data + '/entities.json', self.out / 'entities.json'),
                                  (LABDIR + '/standin.jsonl', self.out / 'standin.jsonl')):
                r = subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', remote, str(local)],
                                   capture_output=True, text=True, timeout=600)
                got[local.name] = 'pulled' if r.returncode == 0 else 'failed: ' + (r.stderr or r.stdout).strip()[-200:]
            self.facts['pull'] = got
            self.save()
            return got

        def quit(self):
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


def parse(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True)
    p.add_argument('--corpus', type=Path, required=True, help="the year's corpus folder (it holds companies/)")
    p.add_argument('--questions', type=Path, help='a JSON list of {"id", "question"}; no answer key (needed by ask)')
    p.add_argument('--company', help='the id of the company each question is asked in (needed by every step that asks)')
    p.add_argument('--scenario', type=Path, help='the private requests and words of precall, threads, neighbor and search')
    p.add_argument('--within', type=float, default=300, help='seconds a reply may take before the walk moves on')
    p.add_argument('--steps', help='a comma-separated subset of: ' + ','.join(STEPS)
                   + ' (default: all of them with --scenario, all but ' + ', '.join(SCENARIO_STEPS) + ' without)')
    a = p.parse_args(argv)
    a.step_list = a.steps.split(',') if a.steps else [s for s in STEPS if a.scenario or s not in SCENARIO_STEPS]
    bad = [s for s in a.step_list if s not in STEPS]
    if bad:
        p.error('unknown step(s): ' + ', '.join(bad))
    try:
        companies = dict(year.companies_of(a.corpus))
    except (year.NotAYear, OSError) as exc:
        p.error('--corpus cannot be loaded: ' + str(exc))
    asking = [s for s in a.step_list if s in ('ask',) + SCENARIO_STEPS]
    if asking and a.company not in companies:
        p.error(f'{", ".join(asking)} need --company, one of: ' + ', '.join(sorted(companies)))
    if 'ask' in a.step_list:
        if not a.questions:
            p.error('ask needs --questions')
        try:
            questions_of(a.questions)
        except (ValueError, OSError) as exc:
            p.error(str(exc))
    needs = [s for s in a.step_list if s in SCENARIO_STEPS]
    a.scenario_parts = {}
    if needs:
        if not a.scenario:
            p.error(', '.join(needs) + ' need --scenario')
        try:
            a.scenario_parts = scenario_of(a.scenario, needs)
        except (ValueError, OSError) as exc:
            p.error(str(exc))
    return a


def run(walk, steps, out, report):
    """Run STEPS on WALK, writing REPORT to OUT/report.json after each. Answers True when every step
    passed. A step that cannot run without the one before it (the year must be in before anything is
    asked) stops the walk after pulling what there is; independent steps each run and report."""
    failures = (Blocked, RuntimeError, ValueError, KeyError, subprocess.TimeoutExpired) + getattr(walk, 'failures', ())
    ok = True
    prerequisites = {'identity', 'first-run', 'seed', 'loaded'}
    for step in steps:
        began = time.monotonic()
        row = {'step': step}
        try:
            row['evidence'] = getattr(walk, step.replace('-', '_'))()
            row['outcome'] = 'PASS'
        except Blocked as exc:
            row['outcome'], row['detail'], row['evidence'] = 'BLOCKED', str(exc)[:3000], exc.evidence
            ok = False
        except failures as exc:
            row['outcome'] = 'FAIL'
            row['detail'] = str(exc)[:3000]
            ok = False
        row['seconds'] = round(time.monotonic() - began, 1)
        report['steps'].append(row)
        (out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(f"{step}: {row['outcome']}" + (f" - {row.get('detail')}" if row['outcome'] != 'PASS' else ''), flush=True)
        if row['outcome'] == 'FAIL' and step in prerequisites:
            for later in ('pull', 'quit'):
                if later in steps and later != step:
                    try:
                        getattr(walk, later)()
                    except Exception as exc:  # the guest is removed by run-walk.py either way
                        print(f'{later} after a failed prerequisite: ' + str(exc)[:200], flush=True)
            break
    return ok


def main():
    a = parse()
    a.out.mkdir(parents=True, exist_ok=True)
    Walk, StepFailed = build()
    walk = Walk(a)
    walk.failures = (StepFailed,)
    report = {'vm': a.vm, 'expect_sha': a.expect_sha, 'steps': []}
    return 0 if run(walk, a.step_list, a.out, report) else 1


if __name__ == '__main__':
    sys.exit(main())
