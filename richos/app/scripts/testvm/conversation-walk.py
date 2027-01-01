#!/usr/bin/env python3
"""conversation-walk.py - a fresh app's first setup, then a given conversation with Rich, pulled back.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (run-walk.py passes the owned VM name as the first argument). Do NOT pass
--new-user to run-walk.py: that flag skips copying the engine payload in (run.sh), and the engine
is how a branch's instruction files (rich.md, the bootstrap-interview skill) reach the app.

  # 1. The engine of the branch under test. Engine 1.2.0 needs a verified runtime; the nightly
  #    keeps them read-only at ~/.richos-nightly/runtime-<recipe sha256[:12]>. The one the
  #    nightly uses for THIS checkout's recipe:
  #      RUNTIME=$(python3 richos/app/scripts/lib/runtime_cache.py path ~/.richos-nightly \\
  #                        richos/app/scripts/runtime-sources.json)
  richos/app/scripts/make-engine-asset.sh --out ENGINE_DIR --runtime-dir "$RUNTIME"
  #    -> ENGINE_DIR/richos-engine-1.2.0.tar.gz (check: it lists engine/app/agents/rich.md)

  # 2. The conversation (see below), and one run. The app is any built bundle, e.g. the latest
  #    nightly's ~/.richos-nightly/releases/<tag>/RichOS-<version>-macos-aarch64.zip
  richos/app/scripts/testvm/run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR \\
      --report REPORT.json --wait 600 -- \\
      richos/app/scripts/testvm/conversation-walk.py --conversation conversation.json \\
      --out OUT_DIR [--within 300]
  #    (the walk is given as a path: run-walk.py refuses a bare name that is not on PATH)

  #    With --site SITE (a stand-in LinkedIn built by linkedin-standin.py from saved pages in
  #    scratch, never committed; see linkedin-app-walk.py) the guest's default browser (Safari)
  #    is also signed in to the stand-in before the conversation, as linkedin-profile-walk.py's
  #    steps do it, and RichOS is given Accessibility as linkedin-app-walk.py's `tcc` step does
  #    (without that row the guest refuses the tool), so Rich's read_profile reads it. The profile is
  #    http://127.0.0.1:18766/in/SLUG/ (SLUG is linkedin-standin.py's --slug; the walk prints it).
  #    Add `--site SITE` after conversation-walk.py. Without it, nothing LinkedIn is set up.

  #    With --reader-site, the local site of browser-page-guest.py is served in the guest at
  #    http://127.0.0.1:18765 (its /store is a store admin only a signed-in browser is shown, with a
  #    "Shipping" panel that is closed until its button is pressed), the guest's default browser
  #    (Safari) is signed in to it and RichOS is given Accessibility as with --site, so the team's
  #    browser reader (richos_browser) can read it. A message may say {reader_site} for that address.

  #    With --action NAME=TOOL[~TEXT] and --expect NAME=ROLE (native-transcript.py --actors's own
  #    arguments, repeatable), the walk also says WHO performed each declared action from the
  #    pulled transcripts, into OUT_DIR/actors.json, and fails when an expectation fails. The
  #    onboarding reads: --action linkedin=mcp__richos_linkedin__read_profile
  #    --action website=WebFetch~<company host> --expect linkedin=specialist --expect website=specialist

  #    With --model opus, that model is chosen for Rich and the team in RichOS's own Settings before the
  #    first message, and a reply of Fable, or a session started on another model, fails the walk
  #    (app_model.py). RichOS is reopened for it, which also declines the first-run card, so the
  #    conversation cannot press that card then.

  # 3. Read what Rich did, with the committed readers, unchanged:
  richos/app/scripts/qa/native-transcript.py OUT_DIR/native-projects --text
  richos/app/scripts/qa/ledger-timeline.py OUT_DIR/ledger.jsonl --turns

THE CONVERSATION FILE is a JSON list, one item per step, run in order. An item is a message to
type, `{"say": "Alex"}` (a bare string is the same), or a button to press by its label,
`{"press": "Start the questions"}`. Each step starts only after the previous reply has finished:
no turn is open on the app's ledger. A message must get a reply (its turn ends with text from
Rich) or the walk fails. A press waits --press-grace seconds for a turn to start and, if one does,
for its reply; a press that starts no turn is reported as such and passes, unless the item says
`"expect_reply": true`, which makes a reply required. A step `{"wait_for_rich": 900}` sends
nothing and waits up to that many seconds for the next turn Rich starts by himself (Stu's research
coming back to him); its reply is recorded like any other step's, and no turn within the time fails
the walk. With --site, a message may say {linkedin_profile} and the walk puts the stand-in profile's
address there. A list is checked without a guest, and
run-walk.py checks it before a guest is booted: `conversation-walk.py --check FILE...`.

WHAT IT DOES, in the guest, never on the host's screen (CEO ruling 65):
  setup      first setup as adopt-walk.py does it: the first-run sheets declined ("Not now"), the
             company question answered (--company, a folder that is a repository), and the app's
             first conversation created. The first-run card is left on screen, unpressed: pressing
             it, or not, is the conversation's business. With --memory the memory question is
             answered "Set it up" instead, as a user who keeps his memory on this Mac does
  loro       with --memory: the user's loro memory count, read by loro's own census in the guest
             (the engine's `loro-context.mjs corpus` on ~/RichOS/corpus), once after setup and
             once after the last step (waiting up to --loro-settle seconds for it to change, since
             the app copies onboarding's saved files at the end of a turn). Both, and the records
             the corpus holds, go to --out/loro.json and one line on stdout
  turns      the conversation file, one step at a time. A message is typed with the accessibility
             paste that focuses and verifies the composer and sent with the Return key; a reply is
             read off the app's own ledger (PromptReceived, AssistantDelta, TurnCompleted)
  pull       whatever happened, even a failed step, is pulled into --out:
               native-projects/   Claude Code's own transcripts (the guest's ~/.claude/projects):
                                  Rich's, Stu's and every worker's
               ledger.jsonl       the app's conversation-ledger.jsonl
               companies/         the guest's ~/myrichos/companies (the company notes)
               app.log, final.png, turns.json (one record per step, with Rich's reply text)
               step-<n>.png       with --shot-each-step: the screen after each step's reply
               actors.json        with --action: native-transcript.py --actors --json over
                                  native-projects (who performed each action, and the verdicts)

OUTPUT: one line per step on stdout: `<n> say|press|wait_for_rich "<what>": reply yes|NO|none (<state>), <s> s,
<chars> chars`, then the exit code: 0 only when every step passed.
"""
import argparse
import datetime
import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
from relaunch import guest, relaunch  # noqa: E402

RETURN_KEY = '36'
CLOSED = ('TurnCompleted', 'TurnInterrupted', 'TurnStopped', 'TurnFailed')
ITEM_KEYS = {'say': {'say'}, 'press': {'press', 'expect_reply'}, 'wait_for_rich': {'wait_for_rich'}}
PROFILE_PLACEHOLDER = '{linkedin_profile}'
READER_PLACEHOLDER = '{reader_site}'


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def plan_problems(path):
    """Every reason the conversation file cannot be walked, as sentences; [] when it can."""
    try:
        plan = json.loads(Path(path).read_text())
    except (OSError, ValueError) as exc:
        return ['%s: cannot be read as JSON (%s)' % (path, exc)]
    if not isinstance(plan, list) or not plan:
        return ['%s: must be a non-empty JSON list of steps' % path]
    bad = []
    for n, item in enumerate(plan, 1):
        if isinstance(item, str):
            item = {'say': item}
        if not isinstance(item, dict):
            bad.append('step %d: must be a string or an object with "say" or "press"' % n)
            continue
        kinds = [k for k in ITEM_KEYS if k in item]
        if len(kinds) != 1:
            bad.append('step %d: needs exactly one of "say" or "press"' % n)
            continue
        extra = sorted(set(item) - ITEM_KEYS[kinds[0]])
        if extra:
            bad.append('step %d: unknown key(s) %s for "%s"' % (n, ', '.join(extra), kinds[0]))
        if kinds[0] == 'wait_for_rich':
            if isinstance(item[kinds[0]], bool) or not isinstance(item[kinds[0]], (int, float)) or item[kinds[0]] <= 0:
                bad.append('step %d: "wait_for_rich" must be a number of seconds above 0' % n)
        elif not isinstance(item[kinds[0]], str) or not item[kinds[0]].strip():
            bad.append('step %d: "%s" must be a non-empty string' % (n, kinds[0]))
        if 'expect_reply' in item and not isinstance(item['expect_reply'], bool):
            bad.append('step %d: "expect_reply" must be true or false' % n)
    return bad


def steps_of(path):
    """The normalized steps: [{'kind': 'say'|'press', 'text': str, 'expect_reply': bool}]."""
    out = []
    for item in json.loads(Path(path).read_text()):
        if isinstance(item, str):
            item = {'say': item}
        kind = next(k for k in ITEM_KEYS if k in item)
        out.append({'kind': kind, 'text': item[kind], 'expect_reply': kind != 'press' or bool(item.get('expect_reply'))})
    return out


def find_turn(rows, kind, text, after_ms):
    """The id of the first turn that started after AFTER_MS and, for a message, carried TEXT; None
    until there is one. Replays (an overload retry gets the original's prompt) are followed by
    qa/wait-turn.py's own turn_states."""
    for tid, t in turn_states(rows).items():
        if not t['start'] > after_ms:
            continue
        if kind == 'say' and t['prompt'].strip() != text.strip():
            continue
        # Rich's own turn is started by a delivered prompt (Stu's report). An app notice the
        # ledger files under its own turn id (a ProactiveMessage, such as the weekly quota
        # digest) has no prompt and never closes: waiting on it failed the 2026-11-10 walk.
        if kind == 'wait_for_rich' and not t['prompt'].strip():
            continue
        return tid
    return None


def thread_of(rows, tid):
    """The conversation turn TID belongs to. An overload retry has the original's (TurnReplayed)."""
    for r in rows:
        if r.get('event') == 'PromptReceived' and r.get('turn_id') == tid:
            return r.get('thread_id')
        if r.get('event') == 'TurnReplayed' and r.get('by_turn_id') == tid:
            return thread_of(rows, r.get('turn_id'))
    return None


def notice_turns(rows):
    """Turn ids that are only an app notice: a ProactiveMessage and no delivered prompt."""
    notices, prompted = set(), set()
    for r in rows:
        if r.get('event') == 'ProactiveMessage':
            notices.add(r.get('turn_id'))
        elif r.get('event') == 'PromptReceived':
            prompted.add(r.get('turn_id'))
    return notices - prompted


def turn_record(rows, tid):
    """What the ledger says about turn TID: state (completed|interrupted|stopped|failed|open),
    Rich's reply text, and the time its closing row was written (guest ms)."""
    reply, state, closed_at = [], 'open', None
    for r in rows:
        if r.get('turn_id') != tid:
            continue
        event = r.get('event')
        if event == 'AssistantDelta':
            reply.append(str(r.get('text') or ''))
        elif event in CLOSED and state == 'open':
            state, closed_at = event[len('Turn'):].lower(), r.get('at')
        elif event == 'TurnReplayed':
            # Carried on by another turn, as when one model's limit is reached in the middle of an
            # answer and the app goes on with the next: the user reads that turn's answer.
            if r.get('by_turn_id') not in (None, tid):
                return turn_record(rows, r['by_turn_id'])
            state, closed_at = 'open', None
    return {'state': state, 'reply': ''.join(reply), 'closed_at_ms': closed_at}


def answer_problems(rows, since=0):
    """Group by the user input in each chat, following retries before counting answers.
    An independent report can legitimately add new information. Keep it for review."""
    prompts, replacements, text, closed = {}, {}, {}, {}
    for r in rows:
        tid, event = r.get('turn_id'), r.get('event')
        if event == 'PromptReceived':
            prompts[tid] = r
        elif event == 'TurnReplayed':
            replacements[tid] = r.get('by_turn_id')
        elif event == 'AssistantDelta':
            text.setdefault(tid, []).append(str(r.get('text') or ''))
        elif event in CLOSED:
            closed.setdefault(tid, event)

    questions, answers, failures, doubts = {}, {}, [], []
    for tid in closed.keys() - prompts.keys() - set(replacements.values()) - notice_turns(rows):
        if closed[tid] == 'TurnCompleted' and tid in text:
            doubts.append(f'completed answer without a prompt or replay: {tid}')
    for original, prompt in prompts.items():
        thread, source = prompt.get('thread_id'), prompt.get('source')
        if source in ('internal', 'proactive') or prompt.get('at', 0) < since:
            continue
        if not thread or not original or source not in ('text', 'jam', 'user', 'agent'):
            doubts.append(f'missing prompt provenance for {original}')
            continue
        if prompt.get('pressed'):
            questions.pop(thread, None)
            continue
        # Two deliveries of the same intake are still just one question. A
        # fresh input can legitimately elicit the very same words again.
        if source in ('text', 'jam', 'user'):
            intake = prompt.get('intake_id')
            questions[thread] = (thread, intake if intake is not None else original)
        if thread not in questions:
            continue
        tid, seen = original, set()
        while tid in replacements and tid not in seen:
            seen.add(tid)
            tid = replacements[tid]
        if not tid or tid in seen:
            doubts.append(f'invalid replay of {original}')
            continue
        reply = ''.join(text.get(tid, ())).strip()
        if closed.get(tid) != 'TurnCompleted' or not reply:
            continue
        previous = answers.setdefault(questions[thread], {})
        if tid in previous.values():
            continue
        if reply in previous or (previous and source != 'agent'):
            first = previous.get(reply) or next(iter(previous.values()))
            failures.append(f'duplicate completed answers in {thread}: {first} and {tid}')
        elif previous:
            doubts.append(f'additional answer in {thread}: {tid}')
        previous[reply] = tid
    return failures, doubts


def final_ledger(walk):
    return subprocess.check_output([str(HERE / 'guest.sh'), walk.vm, 'cat',
                                    walk.data + '/conversation-ledger.jsonl'], timeout=60)


def check_answers(walk, ok, since=0):
    """Inspect the final ledger, including replies after the step returned or the app restarted."""
    path = walk.out / 'ledger.jsonl'
    try:
        data = final_ledger(walk)
        path.write_bytes(data)
    except (OSError, subprocess.SubprocessError) as exc:
        print(f'Answer check failed: ledger unavailable ({exc})', flush=True)
        return 'FAIL'
    rows, unreadable = [], []
    for number, line in enumerate(data.splitlines(), 1):
        try:
            row = json.loads(line)
            if (isinstance(row, dict) and isinstance(row.get('event'), str)
                    and isinstance(row.get('at', 0), int) and isinstance(row.get('intake_id', 0), (int, type(None)))
                    and all(isinstance(row.get(k), (str, type(None))) for k in ('turn_id', 'thread_id', 'by_turn_id'))):
                rows.append(row)
                continue
        except ValueError:
            pass
        unreadable.append(number)
    failures, doubts = answer_problems(rows, since)
    if unreadable or not rows:
        failures.append(f'empty or unreadable ledger, invalid lines {unreadable}')
    if ok and not failures and not doubts:
        return 'PASS'
    for problem in failures + doubts:
        print(problem, flush=True)
    for row in rows:
        event = row.get('event')
        if event in ('PromptReceived', 'TurnReplayed', *CLOSED):
            fields = {k: row.get(k) for k in ('event', 'thread_id', 'turn_id', 'at')}
            if event == 'PromptReceived':
                fields.update(source=row.get('source'), channel=row.get('channel'),
                              pressed=row.get('pressed', False), intake_id=row.get('intake_id'))
            elif event == 'TurnReplayed':
                fields['by_turn_id'] = row.get('by_turn_id')
            print(json.dumps(fields), flush=True)
    if report := os.environ.get('RICHOS_WALK_REPORT'):
        report = Path(report)
        report.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=report.parent, prefix=report.stem + '-', suffix='.ledger.jsonl',
                                         delete=False) as saved:
            saved.write(data)
            path = Path(saved.name)
    print(f'Answer evidence: {path}', flush=True)
    return 'FAIL' if failures else 'REVIEW' if doubts else 'PASS'


def verdict(step, record):
    """None when the step did what its item asked, else the sentence saying what did not."""
    if record.get('turn') is None:
        if step['expect_reply']:
            return 'no turn started within %g s of the %s' % (record['waited_s'], step['kind'])
        return None
    if record['state'] != 'completed':
        return 'the turn ended %s, not completed' % record['state']
    if not record['reply'].strip():
        return 'the turn completed with no text from Rich'
    return None


def line(n, step, record):
    got = 'none (no turn started)' if record.get('turn') is None else \
        '%s (%s)' % ('yes' if record['reply'].strip() else 'NO', record['state'])
    secs = '-' if record.get('seconds') is None else '%.1f' % record['seconds']
    return '%d %s %s: reply %s, %s s, %d chars' % (n, step['kind'], json.dumps(step['text']), got, secs, len(record.get('reply', '')))


adopt_walk = load('adopt_walk', HERE / 'adopt-walk.py')
turn_states = load('wait_turn', HERE.parent / 'qa' / 'wait-turn.py').turn_states
StepFailed = adopt_walk.StepFailed


class ConversationWalk(adopt_walk.Walk):
    def __init__(self, a):
        super().__init__(a)
        self.company = self.home + '/' + a.company
        self.steps = steps_of(a.conversation)
        self.records = []
        self.began_ms = None

    def ledger_rows(self):
        text = adopt_walk.guest(self.vm, 'cat ' + shlex.quote(self.data + '/conversation-ledger.jsonl') + ' 2>/dev/null || true', 60)
        rows = []
        for raw in text.splitlines():
            try:
                rows.append(json.loads(raw))
            except ValueError:
                pass
        return rows

    def setup(self):
        """adopt-walk.py's first run, up to the app's first conversation, and no further: its
        Not now on the business-questions card is left out, because that card is the thing a
        conversation may press."""
        if self.a.memory:
            self.accept_memory_then_decline()
        else:
            self.decline_first_run_sheets()
        adopt_walk.guest(self.vm, 'mkdir -p {c} && cd {c} && if [ ! -d .git ]; then printf "notes\\n" > README.md '
                                  '&& git init -q && git add README.md && git -c user.name=QA -c user.email=qa@example.invalid '
                                  'commit -q -m init; fi'.format(c=shlex.quote(self.company)))
        self.wait_for('Add this company')
        self.type_into(self.a.company, '--role', 'AXTextField', '--title', "What's the company called?")
        self.type_into(self.company, '--role', 'AXTextField', '--title', 'Its folder on this Mac')
        self.press('Add this company')
        end = time.monotonic() + 60
        while time.monotonic() < end:
            created = [r for r in self.ledger_rows() if r.get('event') == 'ThreadCreated']
            if created:
                return {'thread': created[0].get('thread_id'), 'title': created[0].get('title')}
            time.sleep(1)
        raise StepFailed('no conversation was created after the company was added')

    def accept_memory_then_decline(self, tries=4, seconds=60):
        """--memory: the first-run sheets as decline_first_run_sheets presses them, except the memory
        question, which gets its own "Set it up" (by its DOM id, `memory-setup-go`: the setup
        sheet's button carries the same words)."""
        presses, answered = 0, False
        end = time.monotonic() + seconds
        while presses < tries and time.monotonic() < end:
            if self.present('Add this company'):
                break
            if not answered and self.memory_question_up():
                self.ax('click', '--id', 'memory-setup-go', '--first')
                answered, presses = True, presses + 1
                time.sleep(5)
            elif self.present('Not now'):
                self.press('Not now')
                presses += 1
                time.sleep(3)
            else:
                time.sleep(1)
        print('memory question: %s' % ('answered Set it up' if answered else 'NOT seen'), flush=True)
        if not answered:
            raise StepFailed('--memory: the memory question never came up, so there is no loro to count')

    def memory_question_up(self):
        """Whether the memory question's own "Set it up" is on screen. A find that matches nothing
        exits non-zero (ax.sh), which here means "not up yet", never a failed step."""
        try:
            return bool(self.ax('find', '--id', 'memory-setup-go', '--first'))
        except StepFailed:
            return False

    def loro_census(self):
        """The user's loro memory count, from loro's own census of ~/RichOS/corpus with the engine the
        app runs (run.sh puts it at <payload>/engine), and the record files with their supersededBy
        line. {'corpus': False} when there is no corpus."""
        corpus = self.home + '/RichOS/corpus'
        engine = self.payload + '/engine'
        script = ('C=%s; E=%s; if [ ! -d "$C" ]; then echo \'{"corpus": false}\'; exit 0; fi; '
                  '"$E/runtime/bin/node" "$E/loro/bin/loro-context.mjs" corpus --corpus "$C" --format json'
                  % (shlex.quote(corpus), shlex.quote(engine)))
        census = json.loads(adopt_walk.guest(self.vm, script, 120))
        files = adopt_walk.guest(self.vm, 'cd %s 2>/dev/null && for f in $(find . -path "*/records/*.md" | sort); do '
                                 'printf "%%s %%s\\n" "$f" "$(grep -m1 "^supersededBy:" "$f" || echo "supersededBy: (none)")"; done || true'
                                 % shlex.quote(corpus), 120)
        return {'census': census, 'records': [line for line in files.splitlines() if line.strip()]}

    def prepare_site(self):
        """--site: the guest's default browser signed in to the stand-in LinkedIn, by
        linkedin-profile-walk.py's own steps (loaded, never copied): its `site` step serves SITE in
        the guest; its `default` makes Safari the default browser; and the browser's sign-in is the
        stand-in's /sign-in, opened as that walk's `judged` does. Returns the profile's address."""
        profile_walk = load('linkedin_profile_walk', HERE / 'linkedin-profile-walk.py')
        li = profile_walk.Walk(argparse.Namespace(vm=self.vm, out=self.out, site=self.a.site, exe=Path('/dev/null')))
        try:
            li.site()
            li.default(profile_walk.SAFARI)
        except profile_walk.StepFailed as exc:
            raise StepFailed('the stand-in site: %s' % str(exc)[:500])
        if getattr(self.a, "no_accessibility", False):
            # The guest image carries a com.richos.app row with auth_value 0. macOS still put its
            # request up with it (walk of 2026-11-12, final.png), but tccutil forgets it anyway so
            # the run does not depend on what the image holds: never asked, as on a new Mac.
            before = self.accessibility_rows() or 'none'
            reset = adopt_walk.guest(self.vm, 'sudo -n tccutil reset Accessibility com.richos.app 2>&1 || true', 60).strip()
            print("Accessibility: not granted to RichOS (--no-accessibility); its rows before: %s; %s; after: %s"
                  % (before, reset, self.accessibility_rows() or 'none'), flush=True)
        else:
            self.grant_accessibility()
        adopt_walk.guest(self.vm, 'open -g -b %s %s/sign-in' % (profile_walk.SAFARI, li.base), 60)
        time.sleep(4)
        self.allow_local_network()
        return li.profile

    def prepare_reader_site(self):
        """--reader-site: browser-page-guest.py's local site served in the guest by
        browser-page-walk.py's own `site` step (loaded, never copied), Safari the default browser
        and signed in to it (its /sign-in), RichOS given Accessibility. Returns the site's address."""
        page_walk = load('browser_page_walk', HERE / 'browser-page-walk.py')
        profile_walk = load('linkedin_profile_walk', HERE / 'linkedin-profile-walk.py')
        site = page_walk.Walk(argparse.Namespace(vm=self.vm, out=self.out))
        try:
            site.site()
        except page_walk.StepFailed as exc:
            raise StepFailed('the local site: %s' % str(exc)[:500])
        row = json.loads(adopt_walk.guest(self.vm, 'python3 %s default-browser --bundle %s || true'
                                          % (shlex.quote(site.helper), profile_walk.SAFARI), 90).splitlines()[-1])
        if row.get('after') != profile_walk.SAFARI.lower():
            raise StepFailed('Safari could not be made the default browser in the guest: %s' % row)
        self.grant_accessibility()
        adopt_walk.guest(self.vm, 'open -g -b %s %s/sign-in' % (profile_walk.SAFARI, site.base), 60)
        time.sleep(4)
        self.allow_local_network()
        return site.base

    def grant_accessibility(self):
        """Accessibility for com.richos.app in the guest's TCC database, by linkedin-app-walk.py's
        own `tcc` step (loaded, never copied; its methods run on a stand-in carrying the three it
        uses). Needed on this guest image: without the row the app's read_profile answered that the
        Mac had not given RichOS Accessibility (walk-63b0ad52b8e4)."""
        import types
        app_walk = load('linkedin_app_walk', HERE / 'linkedin-app-walk.py')
        shim = types.SimpleNamespace(g=lambda cmd, timeout=60: adopt_walk.guest(self.vm, cmd, timeout))
        shim.flush_tcc = lambda: app_walk.Walk.flush_tcc(shim)
        shim.ax_clients = lambda: app_walk.Walk.ax_clients(shim)
        app_walk.Walk.tcc(shim)

    def accessibility_rows(self):
        """com.richos.app's Accessibility rows in the guest's system TCC database, by
        linkedin-app-walk.py's own query helper; '' when there are none."""
        app_walk = load('linkedin_app_walk', HERE / 'linkedin-app-walk.py')
        query = app_walk.sql(app_walk.SYS_DB, "select client, auth_value from access where "
                             "service = 'kTCCServiceAccessibility' and client = 'com.richos.app'", True)
        return adopt_walk.guest(self.vm, query + ' 2>&1 || true', 60).strip()

    def allow_local_network(self):
        """macOS asks 'Allow "Python" to find devices on local networks?' once the stand-in's server
        is used, a sheet that takes the keyboard from the composer (walk-62ef6dacabd8: the next
        message was refused focusfailed). Allowed when it is there, in the guest only, so the
        conversation can type. Best effort: no sheet is not a failure."""
        script = ('tell application "System Events" to tell process "UserNotificationCenter" to '
                  'click button "Allow" of window 1')
        for _ in range(5):
            r = subprocess.run([str(HERE / 'ax.sh'), self.vm, script], capture_output=True, text=True, timeout=60)
            if not r.returncode:
                print('local-network sheet allowed', flush=True)
                return
            time.sleep(2)
        print('no local-network sheet to allow: %s' % (r.stderr or r.stdout).strip()[-200:], file=sys.stderr)

    def wait_idle(self, seconds):
        """Until no turn on the ledger is open: the previous reply has finished. An app notice
        (a ProactiveMessage under its own turn id, never closed) is not a turn anyone is waiting
        on: counting it blocked every later step (review rv-20261110T222955Z-e9dfb1b6-c63e #2)."""
        end = time.monotonic() + seconds
        while True:
            rows = self.ledger_rows()
            notices = notice_turns(rows)
            open_turns = [tid for tid, t in turn_states(rows).items() if t['open'] and tid not in notices]
            if not open_turns:
                return
            if time.monotonic() >= end:
                raise StepFailed('a turn was still open %g s later: %s' % (seconds, ', '.join(t[-6:] for t in open_turns)))
            time.sleep(2)

    def act(self, step):
        if step['kind'] == 'wait_for_rich':
            return  # sends nothing: the next turn is Rich's own
        if step['kind'] == 'say':
            # ax.sh `type` focuses the composer and verifies it before anything is sent.
            self.type_into(step['text'], '--role', 'AXTextArea', '--title', 'Message to Rich')
            adopt_walk.command([HERE / 'ax.sh', self.vm, '--key', RETURN_KEY], 60)
        else:
            self.wait_for(step['text'], seconds=30)
            self.press(step['text'])

    def run_step(self, n, step):
        self.wait_idle(self.a.within)
        sent = self.clock()
        self.act(step)
        grace = float(step['text']) if step['kind'] == 'wait_for_rich' else \
            self.a.within if step['expect_reply'] else self.a.press_grace
        begun = time.monotonic()
        tid, record = None, {'waited_s': grace}
        while time.monotonic() - begun < grace:
            tid = find_turn(self.ledger_rows(), step['kind'], step['text'], sent)
            if tid:
                break
            time.sleep(2)
        if tid:
            # The reply budget starts when the turn does: a wait_for_rich turn that begins late in
            # its wait still gets the whole --within to finish.
            end = (time.monotonic() if step['kind'] == 'wait_for_rich' else begun) + self.a.within
            while True:
                rows = self.ledger_rows()
                record = turn_record(rows, tid)
                # The turn that carries an interrupted one on is a row of its own, a moment later.
                carried = record['state'] == 'interrupted' and self.clock() - record['closed_at_ms'] < 20000
                if (record['state'] != 'open' and not carried) or time.monotonic() >= end:
                    break
                time.sleep(2)
            record.update(turn=tid, waited_s=grace,
                          seconds=((record['closed_at_ms'] - sent) / 1000) if record['closed_at_ms'] else None)
        else:
            record.update(turn=None, state='none', reply='', seconds=None)
        record.update(n=n, kind=step['kind'], text=step['text'], sent_at_ms=sent)
        return record

    def step_shot(self, n):
        """--shot-each-step: the screen once step n's reply has finished, as step-<n>.png. What sits
        on screen between turns (a card under Rich's note, the line above the message box) is
        never in the ledger. Best effort: a failed frame is named in the record, never a failed step."""
        name = 'step-%d.png' % n
        try:
            self.shot(name)
            return name
        except (StepFailed, subprocess.TimeoutExpired) as exc:
            return 'failed: %s' % str(exc)[-200:]

    def ax_key_escape(self):
        adopt_walk.command([HERE / 'ax.sh', self.vm, '--key', '53'], 60)

    def enter(self):
        """From the home screen to the conversation, as a user goes in, any first-run sheet declined."""
        end = time.monotonic() + 90
        while time.monotonic() < end:
            if self.on_screen('home-enter'):
                self.ax('click', '--id', 'home-enter', '--first')
            elif self.present('Not now'):
                self.press('Not now')
            elif self.present('Message to Rich', role='AXTextArea'):
                return
            time.sleep(2)
        self.shot('reopen-stuck.png')
        raise StepFailed('no composer within 90 s of opening RichOS')

    def on_screen(self, dom_id):
        try:
            return bool(self.ax('find', '--id', dom_id, '--first'))
        except StepFailed:
            return False

    def reopen(self):
        self.wait_idle(self.a.within)
        state = Path(os.environ.get('TESTVM_ROOT', str(Path.home() / '.richos-testvm'))) / 'run' / self.vm
        old = (state / 'app.pid').read_text().strip()
        self.ax('click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first')
        end = time.monotonic() + 45
        while guest(self.vm, 'kill -0 %s 2>/dev/null && echo alive || true' % old) == 'alive':
            if time.monotonic() > end:
                self.shot('quit-stuck.png')
                raise StepFailed('RichOS (pid %s) was still running 45 s after Quit' % old)
            time.sleep(1)
        started = relaunch(self.vm)
        self.enter()
        self.shot('reopened.png')
        return {'quit_pid': old, 'pid': started['pid']}

    def stop_job(self):
        """--stop-job: Stop on the running job, pressed in the work summary as a user does, by
        reap-walk.py's helpers (loaded, never copied); then Safari is quit, so that a read that
        still opens a page starts it again. The job's own record once it has closed."""
        reap = load('reap_walk', HERE / 'reap-walk.py')
        target, why = reap.stoppable(reap.Walk.assignments_since(self, 0))
        if why:
            raise StepFailed(why)
        self.wait_for('Open the work summary')
        self.press('Open the work summary')
        press = reap.pressed_at(self.press('Stop ' + (target.get('title') or '')[:60]))
        record = reap.Walk.closed_record(self, target['id'])
        self.shot('job-stopped.png')
        told = reap.told_stopped(record)
        if told:
            raise StepFailed(told)
        adopt_walk.guest(self.vm, 'pkill -x Safari; while pgrep -x Safari >/dev/null; do sleep 0.5; done', 60)
        print('stopped the job %r at guest %s' % (target.get('title'), iso_utc(press['pressed_at_ms'])), flush=True)
        return dict(press, id=target['id'], title=target.get('title'), detail=record.get('detail'))

    def browser_starts(self, seconds):
        """Whether Safari, the guest's default browser, starts within SECONDS."""
        return adopt_walk.guest(self.vm, 'for i in $(seq %d); do pgrep -x Safari >/dev/null && echo yes && exit; sleep 1; done; '
                                         'echo no' % seconds, seconds + 60).strip() == 'yes'

    def pull(self):
        """Everything the run left, pulled even when a step failed. Each is best effort and says
        so on stderr, so a missing piece is never mistaken for an empty one."""
        native = self.out / 'native-projects'
        shutil.rmtree(native, ignore_errors=True)  # scp -r nests into a directory that exists
        for remote, local in ((self.home + '/.claude/projects', native),
                              (self.data + '/conversation-ledger.jsonl', self.out / 'ledger.jsonl'),
                              (self.payload + '/app.log', self.out / 'app.log'),
                              (self.home + '/myrichos/companies', self.out / 'companies'),
                              # The user's own details (person.rs) and the app's company list
                              # (a company Rich added with add_company is in it).
                              (self.home + '/myrichos/person.md', self.out / 'person.md'),
                              (self.data + '/entities.json', self.out / 'entities.json')):
            if (remote.endswith('/myrichos/companies') or remote.endswith('/person.md')) and \
                    adopt_walk.guest(self.vm, 'test -e %s && echo yes || echo no' % shlex.quote(remote), 60).strip() != 'yes':
                continue  # Rich saved nothing there: nothing to pull, nothing to say
            r = subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', remote, str(local)],
                               capture_output=True, text=True, timeout=300)
            if r.returncode:
                print('pull of %s failed: %s' % (remote, (r.stderr or r.stdout).strip()[-200:]), file=sys.stderr)
        try:
            self.shot('final.png')
        except (StepFailed, subprocess.TimeoutExpired) as exc:
            print('final screenshot failed: %s' % str(exc)[-200:], file=sys.stderr)


def iso_utc(ms):
    """Guest milliseconds as the transcript's own stamp: 2026-11-10T10:00:00.123Z."""
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%f')[:-3] + 'Z'


class AccessibilityRequests(threading.Thread):
    """With --no-accessibility: each time macOS's Accessibility request for RichOS comes up (the
    window of `universalAccessAuthWarn`), its guest time, a screenshot and its words, kept as
    accessibility-requests.json; with --deny-accessibility it is answered Deny, as a user who
    refuses would; with --allow-accessibility SECONDS the first one is answered that long after it
    came, as a user who allows it would (`allow_by_hand`). A request is counted when its window appears after a look without it, so a
    second request after a refusal, or a second process asking, is a second entry: the record
    of whether the user was asked again. Looks every 3 s from the guest's ssh session."""
    OWNER = 'universalAccessAuthWarn'
    # Not the window list: CGWindowList read from the guest's ssh session lists none of the GUI
    # session's windows, so a watcher built on it counted 0 while the request sat on screen (both
    # no-grant walks of 2026-11-12, their final.png). Accessibility from the ssh session does see
    # it, as ax.py sees SecurityAgent's window.
    PIDS = 'pgrep -x universalAccessAuthWarn || true'
    allowed = False  # RichOS's row says allowed after --allow-accessibility's steps
    browser_after_stop = None  # with --stop-job: whether a browser started although the job was stopped

    def __init__(self, walk, deny, allow_after=None, stop_job=False):
        super().__init__(daemon=True)
        self.walk, self.deny, self.seen, self.done, self.up = walk, deny, [], threading.Event(), set()
        self.allow_after, self.stop_job = allow_after, stop_job
        self.settled = threading.Event()  # the first request has had its --stop-job and --allow-accessibility
        # Held during the steps: a message typed meanwhile took the front from System Settings and
        # the press was refused (walk-direct of 2027-01-01). A person does one thing at a time too.
        self.hands = threading.Lock()

    def run(self):
        while not self.done.wait(3):
            try:
                pids = adopt_walk.guest(self.walk.vm, self.PIDS, 30).split()
                self.look(pids if pids and self.showing() else [])
            except (StepFailed, RuntimeError, subprocess.TimeoutExpired):
                continue

    def showing(self):
        """Whether macOS's request window is up: its Deny button, found through Accessibility."""
        try:
            return self.walk.present('Deny', app=self.OWNER)
        except (StepFailed, subprocess.TimeoutExpired):
            return False

    def look(self, pids):
        """One look's request windows (their owners' pids): a window after none, or one owned by a
        process the last look did not show (a replacement request), is a new request. The same
        window brought forward again by another reader cannot be seen this way; no-grant-reader.py's
        TCC summary shows that one."""
        if set(pids) - self.up:
            self.record(pids)
        self.up = set(pids)

    def record(self, pids):
        n = len(self.seen) + 1
        entry = {'n': n, 'at_ms': self.walk.clock(), 'pids': pids, 'shot': 'accessibility-request-%d.png' % n}
        try:
            self.walk.shot(entry['shot'])
        except (StepFailed, subprocess.TimeoutExpired) as exc:
            entry['shot'] = 'failed: %s' % str(exc)[-200:]
        try:
            entry['words'] = [node.get('title') or node.get('value') or node.get('desc')
                              for node in self.walk.ax('tree', app=self.OWNER) if isinstance(node, dict) and not node.get('meta')]
        except (StepFailed, subprocess.TimeoutExpired, ValueError) as exc:
            entry['words'] = 'unread: %s' % str(exc)[-200:]
        if self.deny:
            try:
                self.walk.ax('click', '--title', 'Deny', '--role', 'AXButton', '--first', app=self.OWNER)
                entry['answered'] = 'Deny'
            except (StepFailed, subprocess.TimeoutExpired) as exc:
                entry['answered'] = 'Deny failed: %s' % str(exc)[-200:]
        self.seen.append(entry)
        print('Accessibility request %d at guest %s: %s' % (n, iso_utc(entry['at_ms']), entry.get('answered', 'left up')), flush=True)
        if n == 1 and self.allow_after is not None:
            entry['steps'] = []
            try:
                if self.stop_job:
                    with self.hands:
                        entry['stopped'] = self.walk.stop_job()
                if not self.done.wait(self.allow_after):
                    with self.hands:
                        self.allow_by_hand(entry['steps'])
                    if self.stop_job:
                        entry['browser_after_stop'] = self.browser_after_stop = self.walk.browser_starts(90)
                        print('a browser started in the 90 s after RichOS was allowed: %s' % self.browser_after_stop, flush=True)
            except Exception as exc:  # whatever failed, the walk goes on and its record says so
                entry['allow_failed'] = str(exc)[-400:]
                print('allow FAILED: %s' % entry['allow_failed'], flush=True)
            self.settled.set()

    def allow_by_hand(self, steps):
        """The two steps macOS asks of the user: the request's own Open System Settings, then
        RichOS's switch in the list that opens and the Mac password, by dictation-sheet-walk.py's
        helpers (loaded, never copied). Each step and its guest time goes into STEPS. Ends on
        RichOS's row in macOS's own record, or raises."""
        sheet = load('dictation_sheet_walk', HERE / 'dictation-sheet-walk.py')
        settings = object.__new__(sheet.SheetWalk)  # only its System Settings helpers are used
        settings.vm, settings.out = self.walk.vm, self.walk.out

        def note(what):
            steps.append({'at_ms': self.walk.clock(), 'what': what})
            print('allow: %s at guest %s' % (what, iso_utc(steps[-1]['at_ms'])), flush=True)

        self.walk.ax('click', '--title', 'Open System Settings', '--role', 'AXButton', '--first', app=self.OWNER)
        note('pressed Open System Settings')
        switch, last, end = None, '', time.monotonic() + 60
        while not switch and time.monotonic() < end:
            time.sleep(0.5)
            try:  # System Settings is in front before its window is drawn
                if settings.front_bundle() == 'com.apple.systempreferences':
                    names = [node for node in settings.ax('find', '--value', 'RichOS', '--role', 'AXStaticText',
                                                          app=sheet.SYSTEM_SETTINGS) if not node.get('meta')]
                    switch = (sheet.switch_on_the_row(names, settings.settings_find('AXCheckBox')) or [None])[0]
            except (sheet.StepFailed, RuntimeError, subprocess.TimeoutExpired) as exc:
                last = str(exc)[-200:]
        self.walk.shot('allow-list.png')
        if not switch:
            raise StepFailed("no RichOS switch in the Accessibility list within 60 s: %s" % last)
        x, y = sheet.center_of(switch)
        settings.ax('click', '--at', '%.0f,%.0f' % (x, y), app=sheet.SYSTEM_SETTINGS)
        note("pressed RichOS's switch")
        time.sleep(1.5)
        if settings.password_sheet_up():
            self.walk.shot('allow-password.png')
            note('macOS asked for the Mac password; pressed %s' % settings.enter_password())
            time.sleep(1)
        rows = self.walk.accessibility_rows()
        self.walk.shot('allow-on.png')
        if not rows.endswith('|2'):
            raise StepFailed("RichOS is not allowed in macOS's record after the steps: %s" % (rows or 'no row'))
        note("RichOS is allowed in macOS's record: %s" % rows)
        self.allowed = True

    def finish(self, out):
        """Stop looking and save the record. False when --allow-accessibility asked for the permission
        and it was not given: the walk then proves nothing, whatever Rich answered."""
        self.done.set()
        self.join(timeout=60)
        (out / 'accessibility-requests.json').write_text(json.dumps(self.seen, indent=2) + '\n')
        print('Accessibility requests while RichOS had no permission: %d' % len(self.seen), flush=True)
        if self.allow_after is not None and not self.allowed:
            print("Accessibility was to be allowed and RichOS is not in macOS's record as allowed - FAILED", flush=True)
            return False
        if self.stop_job and self.browser_after_stop is not False:
            print('the job was stopped and a browser started, or nobody looked - FAILED', flush=True)
            return False
        return True


def actors(a, since_ms=None):
    """Who performed each declared action, from the pulled transcripts, by the committed reader.
    Saved as actors.json; its PASS/FAIL lines are printed. True when every expectation passed.
    SINCE_MS (the guest clock just before the walk's first step) keeps only calls this walk's conversation made:
    an earlier read in the pulled history never answers for it."""
    args = [sys.executable, str(HERE.parent / 'qa' / 'native-transcript.py'), str(a.out / 'native-projects'), '--actors', '--json']
    if since_ms is not None:
        args += ['--since', iso_utc(since_ms)]
    for spec in a.action:
        args += ['--action', spec]
    for spec in a.expect:
        args += ['--expect', spec]
    r = subprocess.run(args, capture_output=True, text=True, timeout=300)
    if r.returncode not in (0, 1) or not r.stdout.strip():
        print('actors: the transcript reader could not judge (%d): %s' % (r.returncode, (r.stderr or r.stdout).strip()[-300:]), flush=True)
        return False
    (a.out / 'actors.json').write_text(r.stdout)
    for name, v in json.loads(r.stdout)['verdicts'].items():
        print('actor %s: %s (%s)' % (name, v['verdict'], v['why']), flush=True)
    return r.returncode == 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm', nargs='?')
    p.add_argument('--conversation', type=Path)
    p.add_argument('--out', type=Path)
    p.add_argument('--company', default='Acme', help='the company the first run adds (default Acme)')
    p.add_argument('--within', type=float, default=300, help='seconds for a reply, and for the previous reply to finish (default 300)')
    p.add_argument('--press-grace', type=float, default=20, help='seconds a press waits for a turn to start (default 20)')
    p.add_argument('--site', type=Path, help='the stand-in LinkedIn site linkedin-standin.py built: served in the guest, the '
                   "default browser (Safari) signed in to it before the conversation, so Rich's LinkedIn tool can read it")
    p.add_argument('--reader-site', action='store_true', help="browser-page-guest.py's local site served in the guest, "
                   "Safari signed in to it, so the team's browser reader can read it ({reader_site} in a message)")
    p.add_argument('--no-accessibility', action='store_true', help='with --site: leave RichOS without the macOS '
                   'Accessibility permission, as on a Mac where it was never asked (the first-run case): any '
                   'earlier decision is reset with tccutil, its rows before and after are printed; every '
                   'Accessibility request macOS puts '
                   'up during the walk is kept (accessibility-requests.json, a screenshot each)')
    p.add_argument('--deny-accessibility', action='store_true', help='with --no-accessibility: answer each '
                   'request Deny, as a user who refuses it')
    p.add_argument('--allow-accessibility', type=float, metavar='SECONDS', help='with --no-accessibility: allow the '
                   'first request that many seconds after it came, by hand as a user does: Open System Settings, '
                   "RichOS's switch, the Mac password (0: at once)")
    p.add_argument('--stop-job', action='store_true', help="with --allow-accessibility: press Stop on the running job when "
                   "macOS's request comes, quit Safari, allow RichOS that many seconds later; a browser that starts "
                   'within 90 s of it fails the walk')
    p.add_argument('--shot-each-step', action='store_true', help='a frame of the screen after each step\'s reply, '
                   'step-<n>.png in --out (what shows between turns is not in the ledger)')
    p.add_argument('--memory', action='store_true', help='answer the memory question "Set it up" and count the user\'s '
                   'loro before and after the conversation (loro.json)')
    p.add_argument('--model', choices=('opus', 'fable'), help='chosen for Rich and the team in Settings before the first message')
    p.add_argument('--loro-settle', type=float, default=90, help='with --memory: seconds the after-count may take to change')
    p.add_argument('--check', nargs='+', type=Path, metavar='FILE', help='check conversation files without a guest')
    p.add_argument('--action', action='append', default=[], help='NAME=TOOL[~TEXT]: an action whose actor is reported '
                   '(native-transcript.py --actors)')
    p.add_argument('--expect', action='append', default=[], help='NAME=ROLE[|ROLE]: who may perform it; a failed '
                   'expectation fails the walk')
    a = p.parse_args()
    if a.check:
        found = [sentence for f in a.check for sentence in plan_problems(f)]
        print('\n'.join(found) if found else 'ok')
        return 1 if found else 0
    if not (a.vm and a.conversation and a.out):
        p.error('the VM name (run-walk.py gives it), --conversation and --out are required')
    bad = plan_problems(a.conversation)
    if bad:
        p.error('; '.join(bad))
    walk = ConversationWalk(a)
    if not a.site and any(PROFILE_PLACEHOLDER in st['text'] for st in walk.steps if st['kind'] == 'say'):
        p.error('%s is in a message but there is no --site to name it' % PROFILE_PLACEHOLDER)
    if not a.reader_site and any(READER_PLACEHOLDER in st['text'] for st in walk.steps if st['kind'] == 'say'):
        p.error('%s is in a message but there is no --reader-site to name it' % READER_PLACEHOLDER)
    if a.deny_accessibility and not a.no_accessibility:
        p.error('--deny-accessibility answers the request --no-accessibility leaves RichOS to raise')
    if a.allow_accessibility is not None and (a.deny_accessibility or not a.no_accessibility):
        p.error('--allow-accessibility answers the request --no-accessibility leaves RichOS to raise, without --deny-accessibility')
    if a.stop_job and a.allow_accessibility is None:
        p.error('--stop-job stops the job that waits for the permission --allow-accessibility gives')
    ok = True
    requests = None
    if a.no_accessibility:
        requests = AccessibilityRequests(walk, a.deny_accessibility, a.allow_accessibility, a.stop_job)  # from the first look: one at launch counts
        requests.start()
    try:
        walk.setup()
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        if a.site:
            profile = walk.prepare_site()
            print('stand-in profile: %s' % profile, flush=True)
            for step in walk.steps:
                if step['kind'] == 'say':
                    step['text'] = step['text'].replace(PROFILE_PLACEHOLDER, profile)
        loro = None
        if a.memory:
            loro = {'before': walk.loro_census()}
            print('loro before the conversation: %s memories' % loro['before']['census'].get('counts', {}).get('total'), flush=True)
        if a.reader_site:
            base = walk.prepare_reader_site()
            print('local signed-in site: %s' % base, flush=True)
            for step in walk.steps:
                if step['kind'] == 'say':
                    step['text'] = step['text'].replace(READER_PLACEHOLDER, base)
        walk.began_ms = walk.clock()  # the actor verdicts cover this conversation from here on
        for n, step in enumerate(walk.steps, 1):
            if requests:
                with requests.hands:
                    pass  # the permission is being given: the next message waits for it
            try:
                record = walk.run_step(n, step)
            except (StepFailed, RuntimeError, subprocess.TimeoutExpired) as exc:
                record = {'n': n, 'kind': step['kind'], 'text': step['text'], 'turn': None, 'state': 'none',
                          'reply': '', 'seconds': None, 'failure': str(exc)}
                walk.records.append(record)
                print('%d %s %s: FAILED: %s' % (n, step['kind'], json.dumps(step['text']), str(exc)[:300]), flush=True)
                ok = False
                break
            record['failure'] = verdict(step, record)
            if a.model and not record['failure']:
                try:
                    app_model.started(a.vm, a.model, 0)
                except (RuntimeError, subprocess.TimeoutExpired) as exc:
                    record['failure'] = str(exc)
            if a.shot_each_step:
                record['shot'] = walk.step_shot(n)
            walk.records.append(record)
            print(line(n, step, record) + ('' if not record['failure'] else ' - FAILED: ' + record['failure']), flush=True)
            if record['failure']:
                ok = False
                break
        if a.stop_job and ok:
            requests.settled.wait(900)  # the last reply comes before the teammate's read asks macOS
        if loro is not None:
            before = loro['before']['census'].get('counts', {}).get('total')
            end = time.monotonic() + a.loro_settle
            while True:
                loro['after'] = walk.loro_census()
                after = loro['after']['census'].get('counts', {}).get('total')
                if after != before or time.monotonic() >= end:
                    break
                time.sleep(10)
            (a.out / 'loro.json').write_text(json.dumps(loro, indent=2) + '\n')
            print('loro after the conversation: %s memories (before: %s)' % (after, before), flush=True)
    except (StepFailed, RuntimeError, subprocess.TimeoutExpired) as exc:
        print('setup FAILED: %s' % str(exc)[:600], flush=True)
        ok = False
    finally:
        (a.out / 'turns.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        if requests and not requests.finish(a.out):
            ok = False
        try:
            walk.pull()
            if a.action and not actors(a, walk.began_ms):
                ok = False
            if a.model:
                found, why = app_model.problem(a.out / 'native-projects', a.model, walk.records)
                print('replies by model: ' + json.dumps(found) + (' - NOT RIGHT: ' + why if why else ''), flush=True)
                ok = ok and not why
        finally:
            answers = check_answers(walk, ok and sys.exc_info()[0] is None, walk.began_ms or 0)
    ok = ok and answers != 'FAIL'
    print('exit %d' % (0 if ok else 1), flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
