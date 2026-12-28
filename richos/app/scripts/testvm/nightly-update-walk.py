#!/usr/bin/env python3
"""nightly-update-walk.py - the previous nightly updates itself to the candidate from its own
"Download update", keeps its conversation and Rich still answers, with the real Claude.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone. NO engine is handed in, so the previous build installs its own engine as a
user's does, and the candidate then replaces it by itself:

  run-walk.py --bundle PREVIOUS_ZIP --home EMPTY_DIR --engine '' --report REPORT.json -- \\
      nightly-update-walk.py --out DIR --candidate STAGED_DIR --from-sha COMMIT --from-sha256 DIGEST \\
          [--richmeet-call MEDIA_JS] [--call-timing download|prepared|legacy-download] [--ask TEXT ...] [--ask-reopened TEXT ...] [--ask-new TEXT ...] [--short]

By default this is the idle control. Repeat in a fresh guest with --richmeet-call pointing at
the deployed RichMeet media.js. This needs the mute walk's virtual devices and no --audio.
The guest server holds the requested archive until Safari connects. The previous app must wait
with that exact candidate prepared through mute and unmute, then restart after hangup.
For prepared, the browser warms permissions, releases the devices and starts a fresh call
as soon as the previous app writes prepared.json. Only legacy-download expects the old
bug and presses Download again. Its report is diagnostic evidence only.

STAGED_DIR is where nightly-local.py staged the candidate ("staged at" in its `candidate` command).
What is walked is read from its own record, candidate.json: the version, the build commit, the engine
and the checksums of the archive and its signature. Files that are not the recorded ones are refused
before anything starts.

The candidate is not published yet, so its own signed update archive is served to the app from
https://127.0.0.1 in the guest (update-in-place-walk.py's `serve`, its certificate trusted in that
guest only). Everything else is the committed walks' own steps, loaded and never copied: the first
setup is new-user-walk.py's, the download and the restart are update-relaunch-walk.py's.

  setup     the previous build's first setup, the company, the first conversation; its engine digest
  before    an ordinary question answered by the previous build
  serve     the candidate's archive and manifest on 127.0.0.1
  install   that app in the per-user Applications folder, opened there; its version is recorded
  ready     the update is offered
  download  "Download update" pressed; the app restarts by itself into the candidate's version, and
            the running app says it was built from the candidate's build commit
  kept      the earlier conversation is in the sidebar, opened, and its question and answer are there;
            the ledger still starts with exactly the rows it had
  engine    the candidate's engine is installed by the app itself (the recorded digest), no setup sheet
  asks      each --ask sent in that conversation, in order, and answered (an ordinary question first).
            Everywhere, only a turn that began after the send, in the conversation it was meant for,
            is its answer: the same words are asked again on purpose
  later     the app is quit and opened again and each --ask-reopened is sent in the earlier
            conversation; then each --ask-new in a new one. Every ask leaves <name>-processes.txt:
            the claude processes and the instructions they run on.
  richmeet  a video call was asked for in the earlier conversation, in the same one reopened and in a new
            one (a list of questions without one gets the walk's own, CALLS), and each was worked on with
            RichMeet: Claude's own record shows a command that names it in the turn that answers this
            request or in the job Rich handed on from it, waited for as long as an answer. What was run
            for another request never counts. A conversation the previous build started can go on without what the
            candidate added, and still answer

--call-now GUEST runs one more step after `later`, the only one that may publish a meeting, and just one:
  call_now  RichOS quit and opened again, a new conversation, "I'm Dana Whitfield. I need a call right now
            with GUEST.": the reply carries one guest link and its page in Safari offers Join; then "Cancel
            the call.": the link answers 410

--call-kept GUEST makes one scheduled call in the previous build (asked for in `before`, with "Yes, please." to the
review) and runs one more step right after `engine`:
  call_kept the first message after the update, in a new conversation: "Rename my call with GUEST to Lobby
            furniture review.": the same link carries exactly that title, the same guest and time, and its page
            in Safari shows the new title and offers Join. The walk cancels the call at its end

--files sends a text file and a picture, pasted, in the previous build's conversation and runs one more step after `kept`.
With `read` nothing else changes. With `command` Rich also runs one short shell command in the previous build, opened as a
user has it, before the update is taken: the command has ended, so the update must be offered all the same and restart
RichOS by itself (at most 4 minutes are given for the offer). `way-out` is for a previous build known to hold the update
back after a command: when it is not offered within a minute, what RichOS says instead is written down, RichOS is quit
with "Quit and stop the work" and opened again, and then the update must be offered and taken:
  cards     that old message shows its files as cards, without a path, and a click on the text file's card opens it

--offer-only VERSION asks one thing: does a build hold its update back after a command? There is no newer build than the candidate, so
--bundle, --from-sha and --from-sha256 are the candidate's own and its own archive is offered to it as VERSION, which must be a
newer one. The walk ends with `ready`, as --files command does it: the update must be offered. Nothing is downloaded.

--microphone runs one more step after `engine`. The guest gets a sound output that is also an input
before the previous build is opened as a user has it, and its answers are forgotten each time:
  microphone  the candidate started by the update asks for no microphone by itself; RichScribe turned on:
            whom macOS names is recorded (the previous build did that restart); RichOS quit and opened
            again: no question by itself, and RichScribe turned on: macOS must name RichOS
What the previous build asked when it was opened with that device is recorded in `install`.

--film SECONDS asks one thing: does the restart notice's ring turn until RichOS is gone? The screen is filmed from the
start of the notice into film.mov (no sound; ../qa/ring-turns.py reads it), the updating build's own timings of its
quit are in update-timing.log, and the walk ends with `download`. --slow-quit-ms N holds a DEBUG build's quit on its main
thread that long. A branch-bundle.sh build is offered a published nightly when it is built as an older version, for
example with TAURI_CONFIG='{"version":"1.3.99"}' in its environment.

--short runs without the video calls nobody named. Such a run says nothing about RichMeet: the report says
"short", its richmeet step is NOT CHECKED, and it exits 3 where a whole run exits 0.

No step approves a RichMeet meeting, so one that was published fails the walk. Whatever happens, an
interruption included, the walk ends by quitting RichOS and canceling it (richmeet_end.py, cleanup.json).

The walk checks for duplicate completed answers. Read the replies in report.json for content.

Exit 0 when every step passes and no meeting may still be up (3 with --short). run-walk.py's stop.sh removes the guest.
"""
import argparse
from datetime import datetime
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time

from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
import walk_receipts  # noqa: E402
import microphone_question  # noqa: E402
import richmeet_end  # noqa: E402
from relaunch import guest, quit_app, relaunch  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


engine_update = load('engine_update_walk', 'engine-update-walk.py')
update_relaunch = load('update_relaunch_walk', 'update-relaunch-walk.py')
in_place = load('update_in_place_walk', 'update-in-place-walk.py')
conversation = load('conversation_walk', 'conversation-walk.py')
turn_record = conversation.turn_record
ERRORS = (engine_update.StepFailed, update_relaunch.StepFailed, in_place.StepFailed, RuntimeError, ValueError,
          subprocess.TimeoutExpired, subprocess.CalledProcessError)
StepFailed = engine_update.StepFailed
BEFORE = 'What is 12 times 12? Answer in one short sentence.'
STEPS = ['setup', 'before', 'serve', 'install', 'ready', 'download', 'kept', 'cards', 'engine', 'call_kept', 'microphone', 'asks', 'later', 'call_now', 'richmeet']
VIDEO_CALL = re.compile(r'\bvideo call\b', re.I)
ORDINARY = 'What is 7 times 8? Answer in one short sentence.'
# Three different calls, so none can be answered from what Rich prepared for another; his name is given,
# so he need not ask for it first.
CALLS = {
    'ask': "I'm Dana Whitfield. Can you set up a video call with Priya Nair tomorrow at 3 pm, half an hour, "
           'about the lobby furniture? Show me what she would see first.',
    'ask_reopened': 'Can you set up a video call with Marcus Bell tomorrow at 5 pm, half an hour, about the paint '
                    'colors? Show me what he would see first.',
    'ask_new': 'Can you set up a video call with Lena Ortiz the day after tomorrow at 10 am, 45 minutes, about the '
               'new signs? Show me what she would see first.'}
KEPT, REOPENED, NEW = 'earlier conversation', 'earlier conversation, reopened', 'new conversation'


CALL_NOW = 'the call asked for with --call-now'
CALL_KEPT, KEPT_TITLE, KEPT_NEW_TITLE = 'the call made before the update', 'Sample check', 'Lobby furniture review'
ARCHIVE, SIGNATURE = 'RichOS.app.tar.gz', 'RichOS.app.tar.gz.sig'


def candidate_of(staged):
    """What the staged candidate's own record says it is, once the archive and its signature are
    proven to be the recorded files. ValueError with a sentence otherwise."""
    record = json.loads((staged / 'candidate.json').read_text())
    info, files = record.get('info') or {}, record.get('files') or {}
    engines = [digest for name, digest in files.items() if re.fullmatch(r'richos-engine-.*\.tar\.gz', name)]
    if not info.get('version') or not info.get('build_commit') or len(engines) != 1:
        raise ValueError('%s names no version, build commit or single engine' % (staged / 'candidate.json'))
    for name in (ARCHIVE, SIGNATURE):
        digest = hashlib.sha256((staged / name).read_bytes()).hexdigest()
        if digest != files.get(name):
            raise ValueError('%s is not the file the candidate recorded: %s, not %s' % (staged / name, digest, files.get(name)))
    return {'version': info['version'], 'build_commit': info['build_commit'], 'engine_sha256': engines[0],
            'archive_sha256': files[ARCHIVE], 'signature_sha256': files[SIGNATURE]}


def ask_for_calls(a):
    """The questions of a whole run: every list that asks for no video call gets its own. --short leaves
    them as they were given."""
    a.ask = a.ask or [ORDINARY]
    if not a.short:
        for name, call in CALLS.items():
            if not any(VIDEO_CALL.search(words) for words in getattr(a, name)):
                setattr(a, name, getattr(a, name) + [call])


def built_after_restart(log):
    """The commit the app that started after the update says it was built from; '' until it says so."""
    _, restarted, after = log.partition('relaunching into')
    said = re.findall(r'this app: built from (\S+)', after) if restarted else []
    return said[-1] if said else ''


def reply_to(rows, words, after_ms, thread=None, not_threads=()):
    """The state and full text of the turn that began after AFTER_MS with WORDS, with its
    conversation. A turn outside the intended conversation (THREAD, or any that is not one of
    NOT_THREADS for a new one) is a failure, never an answer."""
    tid = conversation.find_turn(rows, 'say', words, after_ms)
    if not tid:
        return {'state': 'none', 'reply': '', 'closed_at_ms': None}
    where = conversation.thread_of(rows, tid)
    if not where or (thread and where != thread) or where in not_threads:
        raise StepFailed('%r went to conversation %s, not to %s' % (words, where, thread or 'a new one'))
    return {**turn_record(rows, tid), 'turn': tid, 'thread': where, 'refs': ledger_refs(rows, tid)}


def ledger_refs(rows, tid):
    """How RichOS names the request of turn TID when Rich hands it on ("ledger:<conversation>:<turn>"),
    every retry of the turn included."""
    turns = {tid}
    for r in rows:
        if r.get('event') == 'TurnReplayed' and turns & {r.get('turn_id'), r.get('by_turn_id')}:
            turns |= {r.get('turn_id'), r.get('by_turn_id')}
    return {'ledger:%s:%s' % (conversation.thread_of(rows, tid), turn) for turn in turns}


JOB = re.compile(r'\bwork-[0-9a-f]{32}\b')


def record_rows(folder):
    """Every dated row Claude kept under FOLDER, oldest first: (ms, file, row)."""
    out = []
    for file in sorted(Path(folder).rglob('*.jsonl')):
        for line in file.read_text().splitlines():
            try:
                row = json.loads(line)
                at = datetime.fromisoformat(row['timestamp'].replace('Z', '+00:00')).timestamp() * 1000
            except (ValueError, KeyError, TypeError, AttributeError):
                continue  # undated, or Claude is still writing it
            out.append((at, file, row))
    return sorted(out, key=lambda r: r[0])


def used_richmeet(folder, words, sent, until, refs):
    """Whether the work on ONE request ran a command that names RichMeet. The request is WORDS, sent from
    SENT to before UNTIL (ms), and REFS are its ledger names. Its work is the turn those words began, the
    job Rich handed on from it (Stu's message carries the request's ledger name) and every turn begun by
    a message that names that job or a call made in this work. Another request's work never counts."""
    mine, names, helpers = {}, set(), {}

    def ours(text, at, file):
        """True: it belongs to this request; False: another one begins; None: it does not say."""
        try:
            said = json.loads(text)
        except ValueError:
            said = None
        if isinstance(said, dict) and 'from' in said:
            ref = (said.get('instruction') or {}).get('ledger_ref')
            if ref in refs:
                names.add((said.get('work') or {}).get('obligation_id') or ref)
                return True
            if ref:
                return False if said.get('handoff') else None
            return True if any(name in text for name in names) else None
        if text.startswith('<task-notification>'):
            return True if any(name in text for name in names) else None
        return words in text and sent <= at < until and file.parent.name != 'subagents'

    for at, file, row in record_rows(folder):
        if file not in mine:
            meta = file.with_suffix('.meta.json')
            helpers[file] = json.loads(meta.read_text()).get('toolUseId') if meta.exists() else None
            mine[file] = helpers[file] in names
        note = row.get('attachment') or {}
        queued = note.get('type') == 'queued_command'
        content = note.get('prompt') if queued else (row.get('message') or {}).get('content')
        parts = [{'type': 'text', 'text': content}] if isinstance(content, str) else content or []
        if (queued or row.get('type') == 'user') and not row.get('isMeta') and not row.get('isCompactSummary') and not helpers[file]:
            said = [ours(p['text'], at, file) for p in parts
                    if p.get('type') == 'text' and not p['text'].startswith('<system-reminder>')]
            # A message that begins a turn must say whose it is; one that arrives during a turn joins it.
            if said and (not queued or set(said) != {None}):
                mine[file] = True in said
        for part in parts:
            if part.get('type') != 'tool_use':
                continue
            ran = json.dumps(part.get('input'))
            jobs = set(JOB.findall(ran))
            if not (jobs & names if jobs else mine[file]):
                continue
            names.add(part.get('id'))
            if part.get('name') in ('Bash', 'Read') and 'richmeet' in ran.lower():
                return True
    return False


def title_of(navigation, rows, thread):
    """The name THREAD has in the sidebar, from the app's own navigation.json and ledger: the user's, else the one RichOS
    gave it, else the one it was made with."""
    made = next((r.get('title') for r in rows if r.get('event') == 'ThreadCreated' and r.get('thread_id') == thread), None)
    name = (navigation.get('renamed_threads') or {}).get(thread) or (navigation.get('auto_titles') or {}).get(thread) or made
    if not name:
        raise StepFailed('the app has no name for conversation %s' % thread)
    return name


def held_by_a_command(said):
    """What of SAID, the app's words about a waiting update, gives a command that is still running as the reason."""
    return [s for s in said if 'is ready to install' in s and re.search(r'\bcommands? Rich started\b.*\bstill running\b', s)]


def kept_rows(before, after):
    """None when AFTER starts with every row of BEFORE unchanged, else the first index that differs."""
    for i, row in enumerate(before):
        if i >= len(after) or after[i] != row:
            return i
    return None


class NightlyUpdateWalk(engine_update.EngineUpdateWalk):
    call_links = {}  # the calls asked for with --call-kept and --call-now, by name; each walk its own

    def __init__(self, a):
        super().__init__(a)
        self.title, self.calls, self.call_links = None, [], {}
        self.thread, self.new = None, False  # the conversation the next ask is meant for, or a new one
        self.r = update_relaunch.Walk(argparse.Namespace(
            vm=a.vm, out=a.out, expect_sha=a.from_sha, endpoint='', expect_version=a.update_version,
            within=a.within, close_settings=False, film=a.film))
        self.up = in_place.Walk(argparse.Namespace(
            vm=a.vm, out=a.out, suite='restore', update=a.candidate / ARCHIVE, signature=a.candidate / SIGNATURE,
            update_version=a.update_version, hold_archive=bool(a.richmeet_call)))

    def current_log(self):
        return self.r.log()

    def ask(self, words, name):
        sent = self.clock()
        earlier = () if not self.new else {r.get('thread_id') for r in self.ledger_rows() if r.get('event') == 'PromptReceived'}
        self.type_into(words, '--role', 'AXTextArea', '--title', 'Message to Rich')
        engine_update.new_user.command([HERE / 'ax.sh', self.vm, '--key', engine_update.new_user.RETURN_KEY])
        end = time.monotonic() + self.a.turn_within
        while time.monotonic() < end:
            got = reply_to(self.ledger_rows(), words, sent, self.thread, earlier)
            if got['state'] not in ('none', 'open'):
                break
            time.sleep(2)
        time.sleep(3)
        self.shot(name + '.png')
        self.processes(name)
        if self.a.model:
            app_model.started(self.vm, self.a.model, 0)
        if got['state'] != 'completed' or not got['reply'].strip():
            raise StepFailed('%r was not answered: %s' % (words, got['state']))
        self.thread, self.new = got['thread'], False
        return {'asked': words, 'turn': got['turn'], 'reply': got['reply'], 'conversation': got['thread'], 'sent_at_ms': sent,
                'refs': sorted(got['refs'])}

    def processes(self, name):
        """<name>-processes.txt: every claude process with its start time and full arguments, then for
        each --plugin-dir the real path, when its agents/rich.md was written, that file's digest and
        its headings. Which instructions a conversation runs on is read here, never inferred."""
        script = r'''
date -u +"captured %Y-%m-%dT%H:%M:%SZ"
ps -axww -o pid=,ppid=,lstart=,command= | grep -- ' --' | grep -i '/claude ' | grep -v grep
ps -axww -o command= | grep -i '/claude ' | perl -ne 'while (/ --plugin-dir (.+?)(?= --[a-z])/g) { print "$1\n" }' | sort -u | while IFS= read -r d; do
  f="$d/agents/rich.md"
  echo "plugin-dir $d"
  echo "  real $(cd "$d" 2>/dev/null && pwd -P)"
  if [ -f "$f" ]; then echo "  rich.md $(stat -f '%Sm' "$f") $(shasum -a 256 "$f" | cut -c1-16) headings: $(grep '^## ' "$f" | tr '\n' ' ')"; else echo "  no agents/rich.md"; fi
done
'''
        (self.out / (name + '-processes.txt')).write_text(guest(self.vm, script + '\ntrue', 60) + '\n')

    def ax_key_escape(self):
        subprocess.run([str(HERE / 'ax.sh'), self.vm, '--key', '53'], check=True, capture_output=True, timeout=60)

    def reopen_previous(self):
        """The previous build quit and opened again, back in its first conversation."""
        started = relaunch(self.vm, None, {'RICHOS_ENGINE_DIR': ''})  # its own installed engine, as in open_app
        self.r.facts.update({'log': started['log'], 'pid_before': started['pid']})
        self.go_in()
        # Before the first question the only conversation is the one RichOS made with the company.
        self.kept_thread = self.thread or next(r['thread_id'] for r in self.ledger_rows() if r.get('event') == 'ThreadCreated')
        self.open_kept()
        self.title = None  # RichOS names it after the first answer

    def before(self):
        if self.a.model:
            print('model: %s' % json.dumps(app_model.choose(self, self.a.model, self.reopen_previous)), flush=True)
        row = self.ask(BEFORE, 'before-answer')
        self.kept_thread = self.thread
        if self.a.files:
            row = {**row, 'files': self.send_files()}
        if self.a.call_kept:
            row = {**row, 'call': self.book_call()}
        self.rows_before = self.ledger_rows()
        return row

    def send_files(self):
        """A text file and a picture handed over by the clipboard, with a question about the file."""
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / 'Brief.txt').write_text('Harbor lamps\nDelivery date: March 14\n')
            Image.new('RGB', (1200, 800), (20, 140, 60)).save(Path(tmp) / 'Sky.png')
            for name in ('Brief.txt', 'Sky.png'):
                engine_update.new_user.command([HERE / 'guest.sh', self.vm, '--push', Path(tmp) / name, '/Users/admin/'])
        self.ax('click', '--id', 'input', '--first')
        for name in ('Brief.txt', 'Sky.png'):
            engine_update.new_user.command([HERE / 'hand-file.sh', self.vm, 'paste', '/Users/admin/' + name])
            time.sleep(3)
        self.shot('files-pasted.png')
        words, sent = 'What is the delivery date in the attached file? One short sentence.', self.clock()
        self.type_into(words, '--role', 'AXTextArea', '--title', 'Message to Rich')
        engine_update.new_user.command([HERE / 'ax.sh', self.vm, '--key', engine_update.new_user.RETURN_KEY])
        end, got = time.monotonic() + self.a.turn_within, None
        while time.monotonic() < end and not (got and got['state'] not in ('none', 'open')):
            rows = self.ledger_rows()
            prompt = next((r for r in rows if r.get('event') == 'PromptReceived' and r['at'] > sent and str(r.get('text')).startswith(words)), None)
            got = prompt and {**turn_record(rows, prompt['turn_id']), 'message': prompt['text']}
            time.sleep(2)
        if not got or got['message'].count('\n- ') != 2:
            self.shot('files-answered.png')
            raise StepFailed('the previous build did not take both files: %s' % got)
        # Rich may say "I'll check." and hand it to his team: then the date comes in a later turn of this chat.
        said = lambda: [str(r.get('text') or '') for r in self.ledger_rows() if r.get('event') == 'AssistantDelta' and r['at'] > sent]  # noqa: E731
        while 'March 14' not in ''.join(said()) and time.monotonic() < end:
            time.sleep(3)
        got['answered'] = 'March 14' in ''.join(said())
        time.sleep(5)
        self.shot('files-answered.png')
        if not got['answered']:
            raise StepFailed('no answer from the file within %g s: %s' % (self.a.turn_within, ''.join(said())[-300:]))
        return got

    def cards(self):
        time.sleep(2)
        for dark in ('true', 'false'):
            engine_update.new_user.command([HERE / 'ax.sh', self.vm, 'tell application "System Events" to tell appearance preferences to set dark mode to ' + dark])
            time.sleep(3)
            self.shot('cards-%s.png' % ('dark' if dark == 'true' else 'light'))
        nodes = [n for n in self.ax('tree', timeout=60) if not n.get('meta')]
        said = [str(n.get(k)) for n in nodes for k in ('title', 'desc', 'value') if n.get(k)]
        shown = sorted({s for s in said if s.startswith('Open ')})
        paths = [s[:200] for s in said if '/Users/' in s or 'saved by RichOS' in s]
        if len(shown) != 2 or paths:
            raise StepFailed('the old message shows the cards %s and the paths %s' % (shown, paths))
        self.ax('click', '--title', 'Open Brief.txt', '--contains', '--first')
        time.sleep(5)
        self.shot('cards-opened.png')
        if not [n for n in self.ax('find', '--value', 'Harbor lamps', '--contains', app='TextEdit') if 'x' in n]:
            raise StepFailed('the click on the old card did not open the file')
        guest(self.vm, 'killall TextEdit; osascript -e \'tell application "System Events" to set frontmost of process "richos-tauri" to true\'')
        return {'cards': shown}

    def serve(self):
        # macOS may ask about this walk's own Python server the moment it is first used, and holds the
        # request until it is answered (nightly 178 walk): it is answered while the server starts.
        answered, server = threading.Event(), {}

        def start():
            try:
                server['row'] = self.up.serve()
            except Exception as exc:  # noqa: BLE001 - raised below, in the step's own thread
                server['failed'] = exc
            answered.set()
        threading.Thread(target=start, daemon=True).start()
        while not answered.wait(3):
            conversation.ConversationWalk.allow_local_network(self)
        if 'failed' in server:
            raise server['failed']
        return server['row']

    def open_app(self):
        # A blank RICHOS_ENGINE_DIR is unset to the app: the installed engine is the user's own.
        started = relaunch(self.vm, self.r.dest, {'RICHOS_UPDATE_ENDPOINT': self.up.endpoint_base + '/latest.json',
                                                  'RICHOS_ENGINE_DIR': '', **update_relaunch.slow_quit(self.a)})
        self.r.facts.update({'log': started['log'], 'pid_before': started['pid']})

    def install(self):
        app = guest(self.vm, 'find ' + shlex.quote(self.payload) + ' -maxdepth 1 -name "*.app" -type d -print').splitlines()[0]
        guest(self.vm, 'mkdir -p ' + shlex.quote(self.home + '/Applications') + ' && ditto ' + shlex.quote(app) + ' '
              + shlex.quote(self.r.dest), 120)
        if self.a.microphone:
            microphone_question.virtual_devices(self.vm)
        self.open_app()
        if self.a.microphone:
            said = microphone_question.asked(self.vm, 25)
            self.shot('previous-build-start.png')
            if said:
                microphone_question.refuse(self.vm)
        # macOS asks about this walk's own Python server, not about RichOS; the sheet takes the keyboard.
        conversation.ConversationWalk.allow_local_network(self)
        row = self.r.identity()
        self.go_in()
        if self.a.microphone:
            microphone_question.forget(self.vm)
            row = {**row, 'microphone_question': said}
        return row

    def go_in(self):
        """From the home screen into the app, any question that covers the window declined."""
        end = time.monotonic() + 120
        while time.monotonic() < end:
            if self.by_id('home-enter'):
                self.ax('click', '--id', 'home-enter', '--first')
            elif self.present('Not now'):
                self.press('Not now')
            elif self.present('Message to Rich', role='AXTextArea'):
                return
            time.sleep(2)
        self.shot('no-composer.png')
        raise StepFailed('no composer within 120 s of the start')

    def ready(self):
        if self.a.files not in ('command', 'way-out'):
            return self.r.ready()
        self.new_conversation()
        row = self.ask('Run the command "date" in your shell and tell me the year it says. One short sentence.', 'command-answered')
        self.pull_projects()
        proof = walk_receipts.date_receipt(self.ledger_rows(), row['turn'], self.out / 'native-projects')
        if not proof:
            raise StepFailed('No successful date command recorded for the update check')
        time.sleep(20)
        left = guest(self.vm, 'ps -axww -o etime=,command= | grep "[f]smonitor--daemon run" | sed -E "s/ -c .*(fsmonitor--daemon run)/ ... \\1/" || true').splitlines()
        print('ready: Rich said %r; still there: %s' % (row['reply'], left), flush=True)
        within, row = self.r.a.within, {'command': row['reply'], 'date_receipt': proof, 'still_there': left}
        self.r.a.within = 240 if self.a.files == 'command' else 60
        try:
            return {**self.r.ready(), **row}
        except update_relaunch.StepFailed:
            if self.a.files == 'command':
                raise
        finally:
            self.r.a.within = within
        self.shot('held-back.png')
        said = [str(n.get('title')) for n in self.ax('find', '--title', 'is ready to install', '--contains') if 'x' in n]
        row['held_back'] = held_by_a_command(said)
        if not row['held_back']:
            raise StepFailed('the update was not offered, and RichOS does not name a running command as the reason: %s' % said)
        pid = self.r.facts['pid_before']
        self.ax('click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first')
        self.wait_for('Quit and stop the work', seconds=15)
        self.shot('quit-asked.png')
        self.press('Quit and stop the work')
        end = time.monotonic() + 45
        while guest(self.vm, 'kill -0 %d 2>/dev/null && echo alive || true' % pid) == 'alive':
            if time.monotonic() > end:
                raise StepFailed('RichOS was still running 45 s after "Quit and stop the work"')
            time.sleep(1)
        self.open_app()
        self.go_in()
        print('ready: held back: %s; quit and opened again' % row['held_back'], flush=True)
        return {**self.r.ready(), **row, 'offered_after_reopening': True}

    def call_hold(self, phase):
        """Require app evidence of a call. An unrelated busy task cannot pass this step."""
        version = self.a.built['version']
        expected = {key: self.a.built[key] for key in ('version', 'archive_sha256')}
        old = int(self.r.facts['pid_before'])
        legacy = self.a.call_timing == 'legacy-download'

        def waiting():
            receipt = self.up.receipt('prepared.json')
            if legacy:
                if receipt is not None:
                    raise StepFailed('legacy update unexpectedly prepared')
            elif receipt is None:
                if phase == 'live':
                    return None
                raise StepFailed('prepared update disappeared during ' + phase)
            elif any(receipt.get(k) != v for k, v in expected.items()):
                raise StepFailed('prepared update differs from the candidate')
            nodes = json.dumps(self.r.ax('tree', '--depth', '38', timeout=15))
            status = ' is ready to install. ' if legacy else ' is ready. '
            for reason in ('A RichMeet call is in progress.', 'A call is in progress.',
                           'RichBrief is recording or saving a call.'):
                if 'RichOS ' + version + status + reason in nodes:
                    return reason
            return None

        reason = self.up.wait(waiting, 'the candidate waiting for the call', 75 if phase == 'live' else 10)
        exe = self.up.g('ps -p %d -o comm= 2>/dev/null || true' % old)
        if exe != self.r.dest + '/Contents/MacOS/richos-tauri' or 'relaunching into' in self.r.log():
            raise StepFailed('previous app did not stay running during ' + phase)
        installed = self.up.g('/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" '
                              + shlex.quote(self.r.dest + '/Contents/Info.plist'))
        if installed != self.r.facts['version_before']:
            raise StepFailed('installed app changed during ' + phase)
        return dict(expected, phase=phase, pid=old, installed=installed, reason=reason, prepared=not legacy)

    def download_with_call(self):
        mic = load('richmeet_mute', 'richmeet-mute-walk.py')
        options = argparse.Namespace(vm=self.a.vm, out=self.a.out / 'richmeet-hold',
                                     browser='Safari', media_js=self.a.richmeet_call)
        self.up.journal = self.r.home + '/Applications/.richos-updater'
        folder = self.up.work + '/serve/'
        late = self.a.call_timing == 'prepared'
        legacy = self.a.call_timing == 'legacy-download'
        options.prepared_path = self.up.journal + '/prepared.json' if late else None
        release = 'touch ' + shlex.quote(folder + 'release-download')
        pressed, restart, holds = None, None, []

        def observe(phase, inputs):
            nonlocal pressed, restart
            if phase == ('armed' if late else 'before'):
                if self.up.receipt('prepared.json') is not None:
                    raise StepFailed('update was already prepared before the call')
                if late:
                    self.r.ready()
                # Download is a user action offered only while idle.
                pressed = self.r.begin_download()
                requested = 'test -f ' + shlex.quote(folder + 'download-requested') + ' && echo yes || true'
                self.up.wait(lambda: self.up.g(requested), 'the archive request', 20)
                if late:
                    self.up.g(release)
            elif phase == 'ended':
                # Start collecting the short restart notice immediately.
                if legacy:
                    self.r.ready()
                    restart = self.r.download()
                else:
                    restart = self.r.finish_download(pressed)
            else:
                if inputs[phase] != ['com.apple.WebKit.GPU']:
                    raise StepFailed('expected Safari alone on the microphone during ' + phase)
                if phase == 'live' and not late:
                    if self.up.receipt('prepared.json') is not None:
                        raise StepFailed('update was already prepared before the call')
                    self.up.g(release)
                holds.append(self.call_hold(phase))
                (options.out / 'holds.json').write_text(json.dumps(holds, indent=2) + '\n')
                if phase == 'resumed':
                    # Put the guest app in front for the same OCR check as the idle control.
                    script = ('tell application "System Events" to set frontmost of (first process '
                              'whose unix id is %d) to true' % self.r.facts['pid_before'])
                    self.up.g('osascript -e ' + shlex.quote(script))

        evidence = mic.exercise(options, on_phase=observe, app=self.r.dest, app_log_path=self.r.log_path())
        if [row['phase'] for row in holds] != ['live', 'muted', 'resumed'] or restart is None:
            raise StepFailed('incomplete call observation')
        return {**restart, 'call': evidence, 'holds': holds, 'timing': self.a.call_timing,
                'requires_second_press': legacy}

    def download(self):
        row = self.download_with_call() if self.a.richmeet_call else self.r.download()
        want, built = self.a.built['build_commit'], ''
        end = time.monotonic() + 60
        while time.monotonic() < end and not built:
            built = built_after_restart(self.current_log())
            time.sleep(1)
        if len(built) < 7 or not want.startswith(built):
            raise StepFailed("the updated app was built from %r, not the candidate's %s" % (built, want))
        return {**row, 'built_from': built}

    def open_kept(self):
        """Open the earlier conversation; answers its name. RichOS names it by itself after the first
        answer, so the name is looked up by the conversation's id each time. The row's own name can
        end in its state (", unread"), so it is matched inside it."""
        said = guest(self.vm, 'cat %s 2>/dev/null || echo "{}"' % shlex.quote(self.data + '/navigation.json'), 60)
        self.title = title_of(json.loads(said), self.ledger_rows(), self.kept_thread)
        self.ax('click', '--title', self.title, '--contains', '--first')
        self.thread, self.new = self.kept_thread, False
        time.sleep(3)
        return self.title

    def kept(self):
        self.go_in()
        differs = kept_rows(self.rows_before, self.ledger_rows())
        if differs is not None:
            raise StepFailed('the conversation ledger differs from row %d on' % differs)
        title = self.open_kept()
        self.shot('kept-conversation.png')
        if not self.shows_text(BEFORE):
            raise StepFailed('the earlier question is not on screen in "%s"' % title)
        return {'conversation': title, 'rows_kept': len(self.rows_before)}

    def engine_(self):
        end = time.monotonic() + self.a.within
        while time.monotonic() < end:
            log = self.current_log()
            if engine_update.FAILED in log:
                raise StepFailed('the app could not install its engine')
            if self.installed_digest() == self.a.next_sha256:
                break
            if self.shows_text(engine_update.SHEET_TITLE):
                self.shot('sheet-came-up.png')
                raise StepFailed('the setup sheet came up after the update')
            time.sleep(3)
        else:
            raise StepFailed("the candidate's engine was not installed within %g s" % self.a.within)
        time.sleep(15)
        return {'installed_sha256': self.installed_digest()}

    def microphone(self):
        rows = {'after_the_update': [microphone_question.quiet(self, 'microphone-1-start'),
                                     microphone_question.on_purpose(self, 'microphone-2-first-restart')]}
        (self.out / 'app-before-microphone-reopen.log').write_text(self.current_log() + '\n')
        self.open_app()
        rows['opened_again'] = [microphone_question.quiet(self, 'microphone-3-reopened')]
        self.go_in()
        rows['opened_again'].append(microphone_question.on_purpose(self, 'microphone-4-second-restart'))
        self.open_kept()
        if rows['opened_again'][1]['names'] != 'RichOS':
            raise StepFailed('macOS names another app than RichOS: ' + json.dumps(rows))
        return rows

    def asks(self):
        return [self.asked(KEPT, words, 'after-%d' % n) for n, words in enumerate(self.a.ask, 1)]

    def later(self):
        rows = {'reopened': [], 'new conversation': []}
        if self.a.ask_reopened:
            (self.out / 'app-before-reopen.log').write_text(self.current_log() + '\n')
            self.open_app()
            self.go_in()
            self.open_kept()
            rows['reopened'] = [self.asked(REOPENED, w, 'reopened-%d' % n) for n, w in enumerate(self.a.ask_reopened, 1)]
        if self.a.ask_new:
            self.ax('click', '--title', 'New chat in ', '--contains', '--first')
            self.thread, self.new = None, True
            time.sleep(2)
            rows['new conversation'] = [self.asked(NEW, w, 'new-%d' % n) for n, w in enumerate(self.a.ask_new, 1)]
        return rows

    def asked(self, where, words, name):
        row = self.ask(words, name)
        if VIDEO_CALL.search(words):
            self.calls.append((where, words, row['sent_at_ms'], row['refs']))
        return row

    def richmeet_page(self):
        module = load('richmeet_walk', 'richmeet-walk.py')
        module.safari_devices.allow(self.vm)  # before Safari first starts
        return module

    def store(self, page_of):
        """What RichMeet's own folder holds of what was published, by reference."""
        return json.loads(guest(self.vm, 'python3 -c %s %s' % (shlex.quote(page_of.STORE), shlex.quote(self.data + '/engine-state/richmeet'))))['up']

    def one_new_call(self, page_of, before, reply, name, wanted):
        """REPLY carries the link of the one call published since BEFORE, and that call is WANTED."""
        found = page_of.links_in(reply)
        if len(found) != 1:
            raise StepFailed('the reply carries %d guest links, not one' % len(found))
        self.call_links[name] = found[0]
        new = [up for ref, up in self.store(page_of).items() if ref not in before]
        if [{k: up.get(k) for k in wanted} | {'link': up.get('link'), 'revision': up.get('revision')} for up in new] != [
                {**wanted, 'link': found[0], 'revision': None}]:
            raise StepFailed('the link is not that of one new call with %s' % json.dumps(wanted))
        return found[0]

    def offers_join(self, page_of, link, shows=''):
        """The link's page in Safari, once it shows SHOWS and offers Join."""
        guest(self.vm, 'open -a Safari ' + shlex.quote(link))
        end, page = time.monotonic() + 45, {}
        while not (page.get('url') == link and page.get('join') and shows in page['text']):
            if time.monotonic() > end:
                raise StepFailed('the guest page does not offer Join%s within 45 s; it says: %s' % (
                    ' and show "%s"' % shows if shows else '', str(page.get('text'))[-400:]))
            time.sleep(2)
            page = json.loads(page_of.safari_devices.script(self.vm, r"""JSON.stringify({
                url: location.origin + location.pathname, text: document.body.innerText,
                join: [...document.querySelectorAll('button')].some(b => b.getClientRects().length && /\bjoin\b/i.test(b.getAttribute('aria-label') || b.innerText))
            })"""))
        return page

    @staticmethod
    def hide(row):
        return {**row, 'reply': richmeet_end.LINK.sub('<link>', row['reply'])}

    def new_conversation(self):
        self.ax('click', '--title', 'New chat in ', '--contains', '--first')
        self.thread, self.new = None, True
        time.sleep(2)

    def book_call(self):
        """In the previous build: the scheduled call the update must not lose."""
        page_of = self.richmeet_page()
        before = self.store(page_of)
        asked = self.ask("I'm Dana Whitfield. I need a video call with %s tomorrow at 3 pm, half an hour. Call it %s. No intro."
                         % (self.a.call_kept, KEPT_TITLE), 'call-kept-asked')
        if self.store(page_of).keys() - before.keys():
            raise StepFailed('Rich published the call before the yes')
        why = page_of.review_problem(asked['reply'], {'shown': [self.a.call_kept, KEPT_TITLE], 'times': ['3:00 pm', '3:30 pm']})
        if why:
            raise StepFailed('no yes was sent: ' + why)
        booked = self.ask('Yes, please.', 'call-kept-booked')
        link = self.one_new_call(page_of, before, booked['reply'], CALL_KEPT, {'guests': [self.a.call_kept], 'title': KEPT_TITLE})
        self.kept_when = next((up.get('start_at'), up.get('end_at')) for up in self.store(page_of).values() if up.get('link') == link)
        return [self.hide(asked), self.hide(booked)]

    def call_kept(self):
        page_of, link = self.richmeet_page(), self.call_links[CALL_KEPT]
        before = self.store(page_of)
        self.new_conversation()
        row = self.ask('Rename my call with %s to %s.' % (self.a.call_kept.split()[0], KEPT_NEW_TITLE), 'call-kept-renamed')
        new = [up for ref, up in self.store(page_of).items() if ref not in before]
        if [(up.get('link'), up.get('title'), up.get('guests'), up.get('revision'), (up.get('start_at'), up.get('end_at'))) for up in new] != [
                (link, KEPT_NEW_TITLE, [self.a.call_kept], True, self.kept_when)]:  # as booked, before the update
            raise StepFailed('the call made before the update was not just renamed; Rich wrote: ' + self.hide(row)['reply'][-400:])
        page = self.offers_join(page_of, link, KEPT_NEW_TITLE)
        self.shot('call-kept-guest-page.png')
        self.open_kept()
        return {'renamed': self.hide(row), 'guest_page': page['text'].splitlines()}

    def call_now(self):
        page_of = self.richmeet_page()
        self.open_app()
        self.go_in()
        self.new_conversation()
        before = self.store(page_of)
        asked = self.ask("I'm Dana Whitfield. I need a call right now with %s." % self.a.call_now, 'call-now')
        link = self.one_new_call(page_of, before, asked['reply'], CALL_NOW, {'guests': [self.a.call_now]})
        page = self.offers_join(page_of, link)
        self.shot('call-now-guest-page.png')
        canceled = self.ask('Cancel the call.', 'call-now-canceled')
        end = time.monotonic() + 120
        while (status := guest(self.vm, 'curl -s -o /dev/null --max-time 20 -w "%{http_code}" ' + shlex.quote(link) + ' || true', 60)) != richmeet_end.GONE:
            if time.monotonic() > end:
                raise StepFailed('Rich was asked to cancel the call and its link answers ' + status)
            time.sleep(3)
        return {'asked': self.hide(asked), 'guest_page': page['text'].splitlines(), 'canceled': self.hide(canceled), 'status': status}

    def pull_projects(self):
        shutil.rmtree(self.out / 'native-projects', ignore_errors=True)
        subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', self.home + '/.claude/projects', str(self.out / 'native-projects')],
                       capture_output=True, timeout=300)

    def richmeet(self):
        unasked = [where for where in (KEPT, REOPENED, NEW) if where not in [call[0] for call in self.calls]]
        if unasked:
            raise StepFailed('no video call was asked for in: ' + '; '.join(unasked))
        end = time.monotonic() + self.a.turn_within  # Rich may have said "I'm on it" and come back later
        while True:
            self.pull_projects()
            rows = [(where, used_richmeet(self.out / 'native-projects', words, sent,
                                          min([c[2] for c in self.calls if c[1] == words and c[2] > sent], default=float('inf')), refs))
                    for where, words, sent, refs in self.calls]
            without = [where for where, used in rows if not used]
            if not without or time.monotonic() > end:
                break
            time.sleep(10)
        self.shot('richmeet.png')
        if without:
            raise StepFailed('asked for a video call, Rich did not use RichMeet in: ' + '; '.join(without))
        return rows

    def no_meeting_left(self):
        """RichOS quit, then any meeting it published canceled and checked at the service. The reasons
        it is not certain that none is up, [] when it is."""
        said = []
        try:
            quit_app(self.vm)
        except (RuntimeError, ValueError, OSError, subprocess.TimeoutExpired) as exc:
            said.append('RichOS could not be quit first: ' + str(exc)[-200:])
        result = richmeet_end.settle(self.vm, self.home, self.data + '/engine-state', str(Path(self.stamp).parent), self.call_links)
        (self.out / 'cleanup.json').write_text(json.dumps(result, indent=2) + '\n')
        said += ['Rich published "%s" without approval' % m['name'] for m in result.get('meetings', []) if m['name'] not in (CALL_NOW, CALL_KEPT)]
        said += richmeet_end.problems(result)
        if self.call_links:  # only those steps open Safari; after the cancel, which nothing may stop
            try:
                load('richmeet_walk', 'richmeet-walk.py').RichMeetWalk.quit_safari(self)
            except Exception as exc:
                said.append('Safari was not quit: ' + str(exc)[-200:])
        return said


def main():
    p = argparse.ArgumentParser(description=__doc__, allow_abbrev=False, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--richmeet-call', type=Path, metavar='MEDIA_JS',
                   help='hold the prepared update through a live Safari call in this guest')
    p.add_argument('--call-timing', choices=('download', 'prepared', 'legacy-download'), default='download')
    p.add_argument('--candidate', type=Path, required=True, help='the folder nightly-local.py staged the candidate in')
    p.add_argument('--from-sha', required=True, help="the previous build's own commit (build-info.json build_commit)")
    p.add_argument('--from-sha256', required=True, help="the previous build's engine pin digest")
    p.add_argument('--ask', action='append', default=[], help='a message sent after the update; repeatable')
    p.add_argument('--model', choices=('opus', 'fable'),
                   help='chosen for Rich and the team in the previous build\'s Settings before its first message (app_model.py)')
    p.add_argument('--ask-new', action='append', default=[],
                   help='a message sent in a new conversation; repeatable')
    p.add_argument('--ask-reopened', action='append', default=[],
                   help='a message sent in the earlier conversation after a quit and reopen; repeatable')
    p.add_argument('--call-now', metavar='GUEST', help='after a reopen, a call right now with GUEST in a new conversation, then canceled')
    p.add_argument('--call-kept', metavar='GUEST', help='a scheduled call with GUEST made in the previous build and renamed right after the update')
    p.add_argument('--files', choices=('read', 'command', 'way-out'), help='files sent in the previous build, looked at after the update, see above')
    p.add_argument('--offer-only', metavar='VERSION', help="the candidate's own archive offered to itself as VERSION after a command, see above")
    p.add_argument('--microphone', action='store_true', help="macOS's microphone question before and after the update, see above")
    p.add_argument('--film', type=int, metavar='SECONDS', help='film the restart notice and end there, see above')
    p.add_argument('--slow-quit-ms', type=int, help="hold a debug build's quit on its main thread this long, see above")
    p.add_argument('--short', action='store_true',
                   help='leave out the video calls nobody named: RichMeet is then NOT CHECKED and a good run exits 3')
    p.add_argument('--within', type=float, default=900)
    p.add_argument('--turn-within', type=float, default=300)
    a = p.parse_args()
    if a.call_timing != 'download' and not a.richmeet_call:
        p.error('--call-timing requires --richmeet-call')
    if a.richmeet_call and not a.richmeet_call.is_file():
        p.error('--richmeet-call requires the RichMeet media.js file')
    try:
        a.built = candidate_of(a.candidate)
    except (OSError, ValueError) as exc:
        p.error(str(exc))
    a.update_version, a.next_sha256 = a.built['version'], a.built['engine_sha256']
    a.from_sha256, a.expect_sha = a.from_sha256.lower(), a.from_sha
    if a.offer_only:
        if not a.built['build_commit'].startswith(a.from_sha):
            p.error('--offer-only is for the candidate itself: --from-sha must be its build commit ' + a.built['build_commit'])
        a.update_version, a.files, a.short = a.offer_only, 'command', True
    if a.film:
        a.short = True
    if a.from_sha256 == a.next_sha256:
        print('both builds carry the same engine: the engine step only shows that it is still the installed one', flush=True)
    ask_for_calls(a)
    walk = NightlyUpdateWalk(a)
    report = {'vm': a.vm, 'to': a.built, 'short': a.short, 'steps': []}
    ok = True
    richmeet_end.stoppable(a.vm)
    try:
        for step in STEPS[:STEPS.index('ready') + 1] if a.offer_only else STEPS[:STEPS.index('download') + 1] if a.film else [s for s in STEPS if s not in ('microphone', 'call_now', 'call_kept', 'cards') or getattr(a, s if s != 'cards' else 'files')]:
            began, row = time.monotonic(), {'step': step}
            try:
                if step == 'richmeet' and a.short:
                    row['outcome'] = 'NOT CHECKED'
                else:
                    row['evidence'] = getattr(walk, 'engine_' if step == 'engine' else step)()
                    row['outcome'] = 'PASS'
            except ERRORS as exc:
                row.update(outcome='FAIL', detail=str(exc)[-1500:])
                ok = False
                try:
                    walk.shot('failed-%s.png' % step)
                except ERRORS:
                    pass
            row['seconds'] = round(time.monotonic() - began, 1)
            report['steps'].append(row)
            (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
            print('%s: %s (%s s)%s' % (step, row['outcome'], row['seconds'], '' if ok else ' - ' + row['detail'][:400]), flush=True)
            if not ok:
                break
    finally:
        richmeet_end.no_more_stops()
        try:
            left = walk.no_meeting_left()
            for why in left:
                print('NOT RIGHT AT THE END: ' + why, flush=True)
            ok = ok and not left
            try:
                (a.out / 'app.log').write_text(walk.current_log() + '\n')
            except ERRORS:
                pass
            if a.files in ('command', 'way-out') or not (a.out / 'native-projects').exists():
                walk.pull_projects()
            if a.model:
                found, why = app_model.problem(a.out / 'native-projects', a.model)
                print('replies by model: ' + json.dumps(found) + (' - NOT RIGHT: ' + why if why else ''), flush=True)
                ok = ok and not why
        finally:
            answers = conversation.check_answers(walk, ok and sys.exc_info()[0] is None)
            report['steps'].append({'step': 'answers', 'outcome': answers})
            (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    ok = ok and answers != 'FAIL'
    if a.short:
        print('SHORT RUN (--short): this says nothing about RichMeet', flush=True)
    if a.call_timing == 'legacy-download':
        print('DIAGNOSTIC ONLY. This mode requires a second press and cannot pass the release check.', flush=True)
    return 1 if not ok else 3 if a.short or a.call_timing == 'legacy-download' else 0


if __name__ == '__main__':
    sys.exit(main())
