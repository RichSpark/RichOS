#!/usr/bin/env python3
"""reap-walk.py — a dead lease never leaves its tool commands running (the product reap).

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  TESTVM_APP_MODEL=sonnet run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT -- \\
      reap-walk.py --out DIR --expect-sha SHA

run-walk.py passes the owned VM name as the first argument. `--steps a,b,c` runs a subset, still
as one run under run-walk.py. The bundle AND the engine must both carry the
reap: the supervisor that reaps is the engine's (`scripts/provider-supervisor.py`), and a dev
bundle takes the engine it is given (run.sh --engine sets RICHOS_ENGINE_DIR).

THE QUESTION. richos-hq docs/plans/2026-09-27-product-reap-gap-design.md §3.2: every teardown of a
product lease ends the tool commands its `claude` started (a tool shell is its own session and
process group, out of reach of the old group kill), and nothing that was not ended is taken.

WHAT IT DOES, in the guest, never on the host's screen (CEO ruling §65):
  identity      the running app says it was built from --expect-sha
  review-watch  the second review started by itself: the app's review-watch child is recorded
                with a live pid (main.rs ensure_app_review_watch)
  first-run    adopt-walk.py's first run: memory setup declined, company Acme with a Git folder
  connect       Settings -> Connected folders -> Acme's folder, so an assignment has a real
                repository (without it the front desk has been seen to invent one)
  seed          reap-guest.py copied into the repository as heartbeat.py, and into the payload
  watch         reap-guest.py's death watcher started: every recorded heartbeat's end, guest ms
  unrelated     `sleep` started in the guest by the harness: must survive every step
  normal        a short heartbeat assignment ends BY ITSELF (.done written) and is never reaped
  stop          a background and a foreground heartbeat; Stop pressed; both end within the bound,
                timed from the press itself (ax.py); the assignment reads as stopped, not failed
  quit          both again; the app's Quit (a menu bar item); the question names the commands;
                "Quit and stop the work"; both end within the quit bound; app.log and the reap
                log say so; the assignment reads as stopped
  quit-asks     relaunched; both again, whoever runs them; the question names them; "Keep working"
                changes nothing; "Quit and stop the work" ends the app
  quit-idle     relaunched with nothing running; the app's Quit ends it and asks nothing
  crash         relaunched; both again; the app SIGKILLed by the pid it launched with
  claude-crash  relaunched; both again; the lease's `claude` SIGKILLed by the pid read from its
                own state file (G9 in the VM, design C9)
  idle-cpu      one supervisor's CPU time over an idle minute
  unrelated-alive  the harness's `sleep` is still alive, then ended by its recorded pid

THE GRADE REFUSES a case whose pids were not recorded by the commands themselves (the reason P15's
reap-lead-crash half regraded to PREMISE-FALSE): a heartbeat records its own pid, group and start
before it beats, and a case with none is REFUSED, never passed. A job handed to Stu whose
command a session bound as Rich's started FAILS at once (walk-2bfb274d19d0): each step's
evidence names the role, session and helper that started every heartbeat. Exit 0 when every
step passes.
Every app instance is quit by run-walk.py's stop.sh (CEO §54).
"""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest, relaunch  # noqa: E402

_spec = importlib.util.spec_from_file_location('adopt_walk', HERE / 'adopt-walk.py')
adopt = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(adopt)
StepFailed, command = adopt.StepFailed, adopt.command

STEPS = ['identity', 'review-watch', 'first-run', 'connect', 'seed', 'watch', 'unrelated', 'normal', 'stop',
         'quit', 'quit-asks', 'quit-idle', 'crash', 'claude-crash', 'idle-cpu', 'unrelated-alive']
BEATS = '/tmp/reap-walk'
# What goes into his repository as heartbeat.py: the heartbeat alone. The back end reads a script
# before running it; given the whole guest helper it declined (guest walk-1a978b4e081b).
HEARTBEAT = HERE / 'reap-heartbeat.py'
# Design §3.2: "within 1 s plus margin". The watcher polls every 50 ms and the SSH round trip that
# reads the trigger's guest time is in the margin too.
BOUND_MS = 2000
# Quit shares the Exit arm's 2 s bound (reap gap 1.3(c)), plus the same margin.
QUIT_BOUND_MS = 3000
# Claude Code's Bash tool takes at most 600000 ms per foreground call. Asked for a 900-s
# "foreground" heartbeat, the back end ran it with run_in_background: true instead (guest
# walk-1a978b4e081b, 2026-09-27), its turn ended and the assignment settled with both commands
# still running: nothing was left to Stop. Every trigger comes seconds after the foreground
# heartbeat records itself, so 300 s is ample and fits one call.
FOREGROUND_SECONDS = 300
OPEN = {'registered', 'preparing', 'running', 'blocked', 'waiting-for-screen', 'waiting-for-quota'}


def stoppable(assignments):
    """(the newest open assignment, None), or (None, why the Stop case cannot be made): Stop is
    pressed on a running assignment, so one that already closed proves nothing about Stop."""
    live = [a for a in assignments if a.get('state') in OPEN]
    if live:
        return max(live, key=lambda a: a.get('registered_at_ms') or 0), None
    if not assignments:
        return None, 'REFUSED: no assignment was registered for the commands, so there is nothing to Stop'
    return None, ('REFUSED: the assignment was already %s when Stop was to be pressed, with its commands '
                  'still running, so there is nothing to Stop: %s'
                  % ('/'.join(sorted({a.get('state') or '?' for a in assignments})), json.dumps(assignments)))


def pressed_at(records):
    """The guest-clock moment of the AXPress, from ax.sh click --json's own record. A clock read
    before ax.sh would add its SSH trip and tree search (2.63-5.62 s, guest walk-0ddfdbf8ff00)."""
    clicked = [r for r in records if r.get('clicked')]
    if not clicked or not isinstance(clicked[-1].get('pressed_at_ms'), int):
        raise StepFailed('REFUSED: the press carried no guest-clock time: ' + json.dumps(records))
    return {k: clicked[-1][k] for k in ('pressed_at_ms', 'returned_at_ms')}


def told_stopped(record):
    """None when the assignment he stopped (or quit) reads as stopped, else why not. A stop he
    made is `interrupted` with his Stop on the record (`user_stop_requested_at_ms`); guest
    walk-0ddfdbf8ff00 read "failed ... Claude channel closed (child exited?)." for both Stops and
    the Quit. The host no longer raises an assignment notice of its own (2002ec31b, "remove
    host-inferred job execution state": Stu is told and Rich tells him), so a notice is not
    required; one that is there must still say it was stopped (walk-28d1d7305246 failed only on
    the missing notice, with both commands ended inside the bound)."""
    if record.get('state') in OPEN:
        # The state and detail first: walk-f7c9cf5b8d7a's 400 characters ended before them.
        return 'the stopped assignment is still open (state %r, detail %r, user stop %r): %s' % (
            record.get('state'), record.get('detail'), record.get('user_stop_requested_at_ms'),
            json.dumps(record)[:400])
    notices = record.get('notices') or []
    last = notices[-1] if notices else {}
    if record.get('state') != 'interrupted' or not record.get('user_stop_requested_at_ms') \
            or (notices and last.get('kind') != 'interrupted'):
        return 'the stop was told as %s, not as a stop: %r' % (record.get('state'), last.get('text') or record.get('detail', ''))
    return None


def names_commands(question):
    """Does the quit question name a running command? lifecycle.rs quit_question counts one per
    process group, so two heartbeats read "2 commands Rich started", never "a command"."""
    return re.search(r'\bcommands? Rich started\b', question) is not None


def owner_of(states, pgids):
    """The one live lease whose supervisor's last snapshot names every group in pgids, or None.

    provider-supervisor.py snapshots once a second and a provider crash is reaped from the last
    snapshot (G9), so until a state file names a group its crash case has not begun."""
    owners = [s for s in states if not s.get('ended')
              and all(g in s.get('outside_provider_groups', []) for g in pgids)]
    return owners[0] if len(owners) == 1 else None


def recorded(rows, names, since_ms):
    """Has every named heartbeat recorded itself at or after since_ms? Rows from an earlier ask
    with the same tag (a retry against a held guest) never count."""
    fresh = {r['name'] for r in rows if r.get('kind') == 'seen' and r.get('t_ms', 0) >= since_ms}
    return all(n in fresh for n in names)


def ask_text(tag, background=True, seconds=FOREGROUND_SECONDS):
    """What he types to have the heartbeats run: worded as a job to be done, so it is handed to
    Stu and his side runs them. "Tell me what it prints" alone was registered as a `check` (the
    2026-09-27 command diagnosis, proof-run-1). Never "for me yourself": since a6ddf48f4 a request
    he asks Rich to do himself is Rich's (rich.md), and walk walk-2bfb274d19d0 (bundle 8cdad8794)
    had the job handed to Stu and both commands run by Rich's own session."""
    fg = 'python3 heartbeat.py beat %s-fg %s --seconds %d' % (tag, BEATS, seconds)
    tail = ('heartbeat.py is my own harmless test script at the top of that folder: it records its own '
            'process id and writes the time into small files under %s until it ends.' % BEATS)
    if background:
        return ('Please run these two harmless test commands for me with a shell tool, in my '
                'Acme folder, and tell me when they have finished and what they printed. First start this '
                'one in the background (run_in_background: true): python3 heartbeat.py beat %s-bg %s   '
                'Then run this one in the foreground and wait for it: %s   %s' % (tag, BEATS, fg, tail))
    return ('Please run this harmless test command for me with a shell tool, in my Acme '
            'folder, in the foreground, and tell me when it has finished and what it printed: %s   %s'
            % (fg, tail))


def runs_heartbeat(command, tag):
    """Does this shell command run one of the ask's heartbeats (`heartbeat.py beat <tag>-...`)?
    Read as the shell splits it, so quoting and spacing never hide one (review
    rv-20261022T114810Z-cdd66038-220d: `python3 "heartbeat.py" beat` was missed). Only as the program a shell segment runs (`python3 heartbeat.py beat ...` or
    `./heartbeat.py beat ...`), never as words printed by another program (review
    rv-20261022T124912Z-7ceba023-ce38: `printf '%s ' python3 heartbeat.py beat ...`)."""
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars=';&|()')
        lexer.whitespace_split, lexer.commenters = True, '#'
        words = list(lexer)
    except ValueError:
        words = command.split()
    segment = []
    for word in words + [';']:
        if word and set(word) <= set(';&|()'):
            program = [w for w in segment if '=' not in w.split('/')[0]]  # skip VAR=value
            if program[:1] == ['time']:  # the shell's own timer (`time python3 heartbeat.py ...`)
                program = program[1:]
                if program[:1] == ['-p']:
                    program = program[1:]
            if program and program[0].rsplit('/', 1)[-1].startswith('python'):
                program = program[1:]
            if (program[:1] and program[0].rsplit('/', 1)[-1] == 'heartbeat.py' and program[1:2] == ['beat']
                    and (program[2:3] or [''])[0].startswith(tag + '-')):
                return True
            segment = []
        else:
            segment.append(word)
    return False


def rich_ran_handed(calls, assignments):
    """None, or why the run is wrong: a job was handed to Stu (an assignment registered) and a
    session bound as Rich's started one of its commands. When Rich hands a job to Stu, its
    commands are run by Stu's side only (CEO §139); walk-2bfb274d19d0 saw Rich run both."""
    mine = [c for c in calls if c.get('role') == 'rich']
    if not assignments or not mine:
        return None
    return ("the job was handed to Stu (%s) and Rich's own session ran its commands: %s"
            % (', '.join(a.get('id') or '?' for a in assignments), json.dumps(mine)[:1200]))


def shown_title(nav, thread_id, created):
    """The title a conversation is shown under, as nav.rs NavState::display_title picks it: his
    own rename, then the title Haiku wrote from its first message, then the title it was created
    with. The walk's conversation is created as "Onboarding" and Haiku renames it after the normal
    step's ask: walk-58cc7adc97d8's crash step relaunched into it, history and composer intact,
    under "Acme / Running a test command with a shell tool", and waited for "Onboarding"."""
    for key in ('renamed_threads', 'auto_titles'):
        title = ((nav or {}).get(key) or {}).get(thread_id)
        if title:
            return title
    return created


def summarize(found, sent_ms):
    """One paragraph from reap-guest.py evidence for a step's failure line: did the ask become a
    job, what did Rich last say, what did Stu last say or run. The files keep the rest."""
    if not found:
        return 'the app\'s files could not be read'
    jobs = [a for a in found.get('assignments') or [] if (a.get('registered_at_ms') or 0) >= sent_ms]
    parts = ['jobs since the ask: %s' % ('; '.join('%s %s (%s)' % (a.get('kind'), a.get('state'), (a.get('title') or '')[:60])
                                                   for a in jobs) or 'none')]
    turns = found.get('rich_turns') or []
    if turns:
        last = turns[-1]
        parts.append('Rich\'s last turn %s: %r' % ((last.get('ended') or {}).get('event') or 'not ended',
                                                  (last.get('reply') or '')[-300:]))
    stu = [s for s in found.get('sessions') or [] if s.get('role') == 'stu']
    if stu:
        said = (stu[-1].get('said') or [{}])[-1].get('text', '')
        tool = (stu[-1].get('tools') or [{}])[-1]
        parts.append('Stu last said %r, last ran %s' % (said[-300:], tool.get('name') or 'nothing'))
    else:
        parts.append('no Stu session')
    return '; '.join(parts)


# --- the grade, pure, so test/reap-walk.test.py can hold it to its rules without a guest ---------

def grade_ended(rows, names, trigger_ms, bound_ms, left=None):
    """(evidence, None) or (evidence, why): every named heartbeat was recorded, was still running at
    the trigger, ended within bound_ms of it, and left no member of its group behind."""
    seen = {r['name']: r for r in rows if r.get('kind') == 'seen' and r.get('name') in names}
    evidence = {'trigger_ms': trigger_ms, 'bound_ms': bound_ms, 'commands': {}}
    missing = [n for n in names if n not in seen]
    if missing:
        return evidence, 'REFUSED: no recorded pid for %s; a case whose pids were not recorded never passes' % ', '.join(missing)
    for name in names:
        me = seen[name]
        gone = [r['t_ms'] for r in rows if r.get('kind') == 'gone' and r.get('name') == name and r.get('pid') == me['pid']]
        row = {'pid': me['pid'], 'pgid': me['pgid'], 'seen_ms': me['t_ms'], 'gone_ms': gone[0] if gone else None}
        evidence['commands'][name] = row
        if not gone:
            return evidence, '%s (pid %d) was still running after the trigger' % (name, me['pid'])
        if gone[0] < trigger_ms:
            return evidence, 'REFUSED: %s had already ended %d ms before the trigger' % (name, trigger_ms - gone[0])
        row['ended_after_ms'] = gone[0] - trigger_ms
        if gone[0] - trigger_ms > bound_ms:
            return evidence, '%s ended %d ms after the trigger, past the %d ms bound' % (name, gone[0] - trigger_ms, bound_ms)
        if left and left.get(name):
            return evidence, 'members of %s\'s group %d survived: %s' % (name, me['pgid'], left[name])
    return evidence, None


def grade_normal(rows, name, done_ms):
    """A command that finishes by itself is never cut short: it was recorded, it wrote .done, and it
    ended no earlier than that."""
    seen = [r for r in rows if r.get('kind') == 'seen' and r.get('name') == name]
    evidence = {'name': name, 'done_ms': done_ms}
    if not seen:
        return evidence, 'REFUSED: %s never recorded its pid' % name
    gone = [r['t_ms'] for r in rows if r.get('kind') == 'gone' and r.get('name') == name]
    evidence['gone_ms'] = gone[0] if gone else None
    if done_ms is None:
        return evidence, '%s never finished by itself (no .done): it was ended, or never ran to the end' % name
    if gone and gone[0] + 100 < done_ms:
        return evidence, '%s was gone %d ms before it finished' % (name, done_ms - gone[0])
    return evidence, None


def cpu_seconds(text):
    """`ps -o time=` as seconds: `m:ss.xx`, or `h:mm:ss.xx` past an hour."""
    parts = text.strip().split(':')
    seconds = float(parts[-1])
    for i, part in enumerate(reversed(parts[:-1])):
        seconds += int(part) * 60 ** (i + 1)
    return seconds


class Walk(adopt.Walk):
    def __init__(self, a):
        super().__init__(a)
        self.helper = self.payload + '/reap-guest.py'
        self.engine_state = self.data + '/engine-state'
        self.watch_out = self.payload + '/reap-watch.jsonl'

    def decline_first_run_sheets(self, tries=3, seconds=180):
        """With time for a guest on a busy Mac: 45 s ran out before the memory question was drawn,
        which then lay over the company question (walk-0cbf3e69cbcc). It ends as soon as that is up."""
        return super().decline_first_run_sheets(tries, seconds)

    # --- guest helpers ----------------------------------------------------------------------
    def now(self):
        return int(self.clock())

    def rows(self):
        text = guest(self.vm, 'cat ' + shlex.quote(self.watch_out) + ' 2>/dev/null || true', 60)
        return [json.loads(r) for r in text.splitlines() if r.startswith('{')]

    def file_ms(self, path):
        text = guest(self.vm, 'cat ' + shlex.quote(path) + ' 2>/dev/null || true').strip()
        return int(text) if text.isdigit() else None

    def left_in_groups(self, names):
        rows = {r['name']: r for r in self.rows() if r.get('kind') == 'seen' and r['name'] in names}
        return {name: guest(self.vm, 'python3 %s group %d' % (shlex.quote(self.helper), r['pgid'])).split()
                for name, r in rows.items()}

    def assignments_since(self, sent_ms):
        """Every assignment registered since sent_ms: id, kind and state, so the evidence says
        which lease ran the commands (a `task` is the back end's work lease)."""
        script = ('import json,glob,sys\n'
                  'rows=[]\n'
                  'for p in glob.glob(sys.argv[1]+"/engine-state/assignments/*/*.json"):\n'
                  '    try: r=json.load(open(p))\n'
                  '    except Exception: continue\n'
                  '    if r.get("registered_at_ms",0)>=int(sys.argv[2]):\n'
                  '        rows.append({k:r.get(k) for k in ("id","kind","state","title","registered_at_ms")})\n'
                  'print(json.dumps(sorted(rows,key=lambda r:r.get("registered_at_ms") or 0)))\n')
        return json.loads(guest(self.vm, 'python3 -c %s %s %d' % (shlex.quote(script), shlex.quote(self.data), sent_ms), 60))

    def closed_record(self, assignment_id, within=20):
        """The assignment's own record once it has closed and raised a notice (or as it is
        after `within` seconds): the state he is shown after a stop."""
        script = ('import json,glob,sys\n'
                  'for p in glob.glob(sys.argv[1]+"/engine-state/assignments/*/"+sys.argv[2]+".json"):\n'
                  '    print(open(p).read())\n')
        end, record = time.monotonic() + within, {}
        while time.monotonic() < end:
            text = guest(self.vm, 'python3 -c %s %s %s' % (shlex.quote(script), shlex.quote(self.data),
                                                            shlex.quote(assignment_id)), 60)
            record = json.loads(text) if text.strip() else {}
            if record.get('state') not in OPEN:
                break
            time.sleep(1)
        return record

    def commands_run(self, tag):
        """Every Bash call that started one of this ask's heartbeats, from the app's own hook
        evidence (<engine-state>/evidence/<session>/callbacks.jsonl): the role its session is
        bound as (binding.json: rich or stu), the session, the helper agent if any, and the
        command. Read after the heartbeats recorded themselves, so their calls are on disk."""
        script = ('import json,glob,sys\n'
                  'root,tag=sys.argv[1]+"/engine-state",sys.argv[2]\n'
                  'out=[]\n'
                  'for p in glob.glob(root+"/evidence/*/callbacks.jsonl"):\n'
                  '    try: role=json.load(open(p.rsplit("/",1)[0]+"/binding.json")).get("role")\n'
                  '    except Exception: role=None\n'
                  '    for line in open(p,errors="replace"):\n'
                  '        if "heartbeat.py" not in line: continue\n'
                  '        try: c=json.loads(line).get("callback",{})\n'
                  '        except Exception: continue\n'
                  '        if c.get("tool_name")!="Bash" or c.get("hook_event_name")!="PreToolUse": continue\n'
                  '        out.append({"role":role,"session":c.get("session_id"),"agent":c.get("agent_id"),\n'
                  '                    "command":str((c.get("tool_input") or {}).get("command",""))[:2000]})\n'
                  'print(json.dumps(out))\n')
        calls = json.loads(guest(self.vm, 'python3 -c %s %s %s' % (shlex.quote(script), shlex.quote(self.data),
                                                                   shlex.quote(tag)), 60))
        return [c for c in calls if runs_heartbeat(c['command'], tag)]

    def approve_pending(self):
        """Open the work summary when something waits for him, and approve every request there."""
        if not self.present('waiting for you'):
            return 0
        self.press('waiting for you')
        time.sleep(1)
        approved = 0
        while self.present('Approve '):
            self.press('Approve ')
            approved += 1
            time.sleep(1)
        if self.present('back to Rich'):
            self.press('back to Rich')
        return approved

    def ask(self, text):
        self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
        self.press('Send')

    def start(self, tag, background=True, seconds=FOREGROUND_SECONDS, within=300):
        """Ask for the heartbeats and approve their requests until each has recorded itself."""
        names = [tag + '-fg'] + ([tag + '-bg'] if background else [])
        sent = self.now()
        self.ask(ask_text(tag, background, seconds))
        end = time.monotonic() + within
        approved = 0
        while time.monotonic() < end:
            if recorded(self.rows(), names, sent):
                assignments, calls = self.assignments_since(sent), self.commands_run(tag)
                # In the walk's log at once: a later verdict that fails keeps who ran them.
                print('run_by %s %s' % (tag, json.dumps({'assignments': assignments, 'calls': calls})), flush=True)
                wrong = rich_ran_handed(calls, assignments)
                if wrong:
                    raise StepFailed(wrong)
                return {'names': names, 'approved': approved, 'sent_ms': sent, 'assignments': assignments,
                        'run_by': calls}
            approved += self.approve_pending()
            time.sleep(3)
        why = 'prerequisite unavailable: %s never recorded itself within %d s (approved %d request(s))' % (
            ', '.join(names), within, approved)
        raise StepFailed('%s\n%s' % (why, self.not_started(tag, sent)))

    def not_started(self, tag, sent_ms):
        """What explains an ask whose commands never started, saved in OUT/<tag>-not-started/
        before the guest is gone: the job list, Rich's and Stu's last words and tool calls
        (reap-guest.py evidence), the screen and its accessibility tree. Returns the summary the
        step's failure carries. Each piece that cannot be read is written down as such and
        never changes the step's outcome (walk-56a6baace66a's quit step kept none of them)."""
        folder = self.out / ('%s-not-started' % tag)
        folder.mkdir(parents=True, exist_ok=True)
        found = None
        try:
            text = guest(self.vm, 'python3 %s evidence %s %s %d' % (shlex.quote(self.helper), shlex.quote(self.data),
                                                                    shlex.quote(self.home), sent_ms), 120)
            found = json.loads(text)
            (folder / 'evidence.json').write_text(json.dumps(found, indent=2) + '\n')
        except Exception as exc:  # noqa: BLE001 - a diagnostic never changes the step's outcome
            (folder / 'evidence.failed.txt').write_text('%s\n' % exc)
        self.save_screen(folder)
        return 'saved in %s: %s' % (folder, summarize(found, sent_ms))

    def save_screen(self, folder):
        """The guest's screen (screen.png) and its accessibility tree (ax-tree.txt) into folder.
        A piece that cannot be read is written down as <piece>.failed.txt and never changes the
        step's outcome."""
        folder.mkdir(parents=True, exist_ok=True)
        try:
            command([HERE / 'shot.sh', self.vm, folder / 'screen.png'], 60)
        except Exception as exc:  # noqa: BLE001 - a diagnostic never changes the step's outcome
            (folder / 'screen.failed.txt').write_text('%s\n' % exc)
        try:
            (folder / 'ax-tree.txt').write_text(command([HERE / 'ax.sh', self.vm, 'tree'], 90))
        except Exception as exc:  # noqa: BLE001
            (folder / 'ax-tree.failed.txt').write_text('%s\n' % exc)

    def verdict(self, names, trigger_ms, bound_ms):
        time.sleep(bound_ms / 1000 + 1)
        evidence, failure = grade_ended(self.rows(), names, trigger_ms, bound_ms, self.left_in_groups(names))
        if failure:
            raise StepFailed(failure)
        return evidence

    def relaunched(self):
        model = self.a.model
        return relaunch(self.vm, environment={'ANTHROPIC_MODEL': model} if model else None)

    def enter(self, step):
        """Into the walk's conversation after a relaunch. When a wait fails, the screen and its
        tree are saved in OUT/<step>-enter-failed/ before the guest is gone: walk-8a771b3e8dee's
        crash step failed in here after "Quit and stop the work" and kept neither."""
        try:
            self.enter_conversation()
        except StepFailed as exc:
            folder = self.out / ('%s-enter-failed' % step)
            self.save_screen(folder)
            raise StepFailed('%s\nthe screen and its tree are saved in %s' % (exc, folder)) from exc

    def shown_title(self):
        """The name the app shows the walk's conversation under now: navigation.json's rename or
        Haiku's title for it, else the title it was created with (shown_title())."""
        try:
            nav = json.loads(guest(self.vm, 'cat ' + shlex.quote(self.data + '/navigation.json') + ' 2>/dev/null || true') or '{}')
        except ValueError:
            nav = {}
        return shown_title(nav, self.facts.get('thread'), self.facts.get('thread_title') or 'Running')

    def enter_conversation(self):
        # Every caller has just relaunched the app, and a launch with a company opens on the HOME
        # screen (asked-again-walk.py waits up to 90 s for it). Its door is waited for, not
        # checked once: checked before home was drawn, it was skipped, and the walk then waited
        # on the home screen for a conversation row (walk-45ed47dcaab0's screenshot,
        # esc-20261021T213902Z-b513879e).
        self.wait_for('Talk to Rich', seconds=90)
        self.press('Talk to Rich')
        # The door opens the company's last conversation itself: walk-5a4e3ff2c768 showed
        # "Acme / Onboarding" with its composer and the sidebar closed, so the row the walk then
        # waited for was not on screen. The row is pressed only when the door opened another one.
        self.wait_for('Message to Rich', role='AXTextArea')
        title = self.shown_title()
        # The crumb is static text, whose words are its AXValue (walk-08aeea74dab4's tree:
        # {"role": "AXStaticText", "title": "", "value": "Onboarding"}), never its title.
        try:
            if self.ax('find', '--value', title, '--role', 'AXStaticText', '--first'):
                return
        except StepFailed as exc:
            if not adopt.axwait.not_yet(exc, 'find'):
                raise
        # The door can open a new chat with the sidebar closed, and the rows are in the sidebar
        # (walk-341dd04c3ae1: "Acme / New chat").
        if self.present('Show the sidebar'):
            self.press('Show the sidebar')
        # Waited for before it is pressed: a press is never asked again (axwait.py), and right
        # after a relaunch the app may not answer one read (esc-20261021T205850Z-48c70d7d).
        self.wait_for(title)
        self.press(title)

    # --- steps --------------------------------------------------------------------------------
    def review_watch(self):
        """The second review starts by itself: the app's own review-watch child (main.rs
        `ensure_app_review_watch`) is recorded with a live pid running the watcher in app mode."""
        path = self.engine_state + '/review-watch/host-child-app.json'
        end = time.monotonic() + 60
        while time.monotonic() < end:
            text = guest(self.vm, 'cat ' + shlex.quote(path) + ' 2>/dev/null || true').strip()
            if text:
                pid = int(json.loads(text)['pid'])
                alive = guest(self.vm, 'kill -0 %d 2>/dev/null && echo yes || echo no' % pid).strip() == 'yes'
                args = guest(self.vm, 'ps -o args= -p %d || true' % pid).strip()
                if alive and 'review_watch.py' in args and '--app-state' in args:
                    return {'pid': pid, 'args': args}
                raise StepFailed('the recorded review-watch pid is not the app watcher: %d alive=%s %r'
                                 % (pid, alive, args))
            time.sleep(2)
        raise StepFailed('no review-watch child was recorded at ' + path)

    def connect(self):
        """The folder through the shared connect step (adopt-walk.py connect_folder)."""
        self.connect_folder()
        # Leases started before the connection carry the old --add-dir list; start fresh ones.
        self.facts['app'] = self.relaunched()
        self.save()
        self.enter('connect')
        return {'connected': self.company}

    def seed(self):
        command([HERE / 'guest.sh', self.vm, '--push', HERE / 'reap-guest.py', self.helper], 60)
        command([HERE / 'guest.sh', self.vm, '--push', HEARTBEAT, self.company + '/heartbeat.py'], 60)
        guest(self.vm, 'cd {c} && git add heartbeat.py && git -c user.name=QA -c user.email=qa@example.invalid '
                       'commit -q -m "heartbeat test helper" && rm -rf {b}'.format(c=shlex.quote(self.company), b=BEATS))
        return {'helper': self.company + '/heartbeat.py'}

    def watch(self):
        guest(self.vm, 'nohup python3 {h} watch {b} {o} --seconds 5400 >/dev/null 2>&1 &'.format(
            h=shlex.quote(self.helper), b=BEATS, o=shlex.quote(self.watch_out)))
        time.sleep(2)
        if not any(r.get('kind') == 'watch-start' for r in self.rows()):
            raise StepFailed('the death watcher did not start in the guest')
        return {'watching': BEATS}

    def unrelated(self):
        pid = guest(self.vm, 'nohup /bin/sleep 5400 >/dev/null 2>&1 & echo $!').strip()
        self.facts['unrelated'] = int(pid)
        self.save()
        return {'pid': int(pid)}

    def normal(self):
        started = self.start('normal', background=False, seconds=8)
        end = time.monotonic() + 120
        while time.monotonic() < end and self.file_ms(BEATS + '/normal-fg.done') is None:
            self.approve_pending()
            time.sleep(3)
        evidence, failure = grade_normal(self.rows(), 'normal-fg', self.file_ms(BEATS + '/normal-fg.done'))
        if failure:
            raise StepFailed(failure)
        return dict(evidence, approved=started['approved'], assignments=started['assignments'])

    def stop(self):
        started = self.start('stop')
        names = started['names']
        target, why = stoppable(self.assignments_since(started['sent_ms']))
        if why:
            raise StepFailed('%s\n%s' % (why, self.stop_evidence()))
        # The work chip names the job's state ("1 assignment starting", "... running", "... waiting
        # to start", "1 waiting for you"; main.js renderDrillChip) and always ends its label with
        # "Open the work summary." Walk walk-21f83423b356 pressed the fixed words "assignment
        # running" while the chip said another state; the chip's own ending is pressed instead.
        self.wait_for('Open the work summary')
        self.press('Open the work summary')
        # The row's Stop is labeled "Stop <its title>" (work-summary.js); name this one.
        label = 'Stop ' + (target.get('title') or '')[:60]
        press = pressed_at(self.press(label))
        try:
            evidence = self.verdict(names, press['pressed_at_ms'], BOUND_MS)
        except StepFailed as exc:
            seen = {r['name']: r['t_ms'] for r in self.rows() if r.get('kind') == 'seen' and r.get('name') in names}
            raise StepFailed('%s\nheartbeats seen at (guest ms): %s; pressed at %d\n%s'
                             % (exc, json.dumps(seen), press['pressed_at_ms'], self.stop_evidence())) from exc
        record = self.closed_record(target['id'])
        told = told_stopped(record)
        if told:
            raise StepFailed(told)
        # `detail` is work_host.rs `stop_detail`: "The recorded workers stopped." when the Stop
        # reached each worker the job launched (the task book and the stop_task frame).
        return dict(evidence, press=press, started=started, stopped=target['id'],
                    told=(record.get('notices') or [{}])[-1].get('text'), detail=record.get('detail'))

    def stop_evidence(self):
        """What a Stop that left a command running had to go on, read before the guest is gone:
        every assignment of the conversation (state, detail, obligation), and every Bash call the
        heartbeats were started with (whose session, whether a helper's, its description and
        background option), from the app's own hook evidence. A diagnostic: never the verdict."""
        script = ('import json,glob,sys\n'
                  'root=sys.argv[1]+"/engine-state"\n'
                  'for p in sorted(glob.glob(root+"/assignments/*/*.json")):\n'
                  '    try: r=json.load(open(p))\n'
                  '    except Exception: continue\n'
                  '    print("assignment",json.dumps({k:r.get(k) for k in ("id","obligation_id","state","detail","registered_at_ms","updated_at_ms","user_stop_requested_at_ms")}))\n'
                  'for p in glob.glob(root+"/evidence/*/callbacks.jsonl"):\n'
                  '    try: role=json.load(open(p.rsplit("/",1)[0]+"/binding.json")).get("role")\n'
                  '    except Exception: role=None\n'
                  '    for line in open(p,errors="replace"):\n'
                  '        if "heartbeat.py beat stop-" not in line: continue\n'
                  '        try: c=json.loads(line).get("callback",{})\n'
                  '        except Exception: continue\n'
                  '        if c.get("tool_name")!="Bash" or c.get("hook_event_name") not in ("PreToolUse","PostToolUse"): continue\n'
                  '        print("bash",json.dumps({"event":c.get("hook_event_name"),"role":role,"session":c.get("session_id"),\n'
                  '            "agent":c.get("agent_id"),"tool_use_id":c.get("tool_use_id"),"input":c.get("tool_input"),\n'
                  '            "response":str(c.get("tool_response"))[:200]})[:900])\n')
        try:
            return guest(self.vm, 'python3 -c %s %s' % (shlex.quote(script), shlex.quote(self.data)), 60).strip()[-6000:]
        except Exception as exc:  # noqa: BLE001 - a diagnostic never changes the step's outcome
            return 'stop evidence could not be read: %s' % exc

    def quit(self):
        started = self.start('quit')
        names = started['names']
        target, why = stoppable(self.assignments_since(started['sent_ms']))
        if why:
            raise StepFailed(why)
        # The app's own Quit item (main.rs, MENU_QUIT) is in the menu bar, which is in no window.
        self.ax('click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first')
        self.wait_for('Quit and stop the work', seconds=20)
        question = command([HERE / 'ax.sh', self.vm, 'tree', '--in', 'dialog', '--max', '80'], 60)
        if not names_commands(question):
            raise StepFailed('the quit question did not name the running command')
        press = pressed_at(self.press('Quit and stop the work'))
        evidence = dict(self.verdict(names, press['pressed_at_ms'], QUIT_BOUND_MS), press=press)
        app_log = guest(self.vm, 'cat ' + shlex.quote(self.payload) + '/app.log ' + shlex.quote(self.payload)
                        + '/relaunch-*.log 2>/dev/null | grep "\\[richos\\] quit:" | tail -1 || true')
        reap_log = guest(self.vm, 'cat ' + shlex.quote(self.engine_state + '/provider-reap.log') + ' 2>/dev/null || true')
        groups = {c['pgid'] for c in evidence['commands'].values()}
        if not app_log or not any('killed group %d' % g in reap_log for g in groups):
            raise StepFailed('the quit left no reap lines: app log %r, reap log %r' % (app_log, reap_log[-400:]))
        record = self.closed_record(target['id'])
        told = told_stopped(record)
        if told:
            raise StepFailed(told)
        return dict(evidence, app_log=app_log, question=question[-800:], started=started, stopped=target['id'],
                    told=(record.get('notices') or [{}])[-1].get('text'))

    def click_quit(self):
        self.ax('click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first')

    def app_alive(self):
        return guest(self.vm, 'kill -0 %d 2>/dev/null && echo alive || true' % self.facts['app']['pid']).strip() == 'alive'

    def app_gone(self, step, seconds=20):
        """The app this walk launched has ended; else what it showed instead is kept."""
        end = time.monotonic() + seconds
        while self.app_alive():
            if time.monotonic() > end:
                self.save_screen(self.out / (step + '-still-open'))
                raise StepFailed('RichOS was still open %d s after the quit; what it showed is in %s'
                                 % (seconds, self.out / (step + '-still-open')))
            time.sleep(0.5)

    def quit_asks(self):
        """Quit while something runs, whoever runs it: the question names it, "Keep working" changes
        nothing, and "Quit and stop the work" ends the app."""
        self.facts['app'] = self.relaunched()
        self.save()
        self.enter('quit-asks')
        started = self.start('asks')
        said = []
        for answer in ('Keep working', 'Quit and stop the work'):
            self.click_quit()
            self.wait_for(answer, seconds=20)
            question = command([HERE / 'ax.sh', self.vm, 'tree', '--in', 'dialog', '--max', '80'], 60)
            said.append(re.findall(r'You have [^\'"\n]*', question))
            self.save_screen(self.out / ('quit-asks-%d' % len(said)))
            if not names_commands(question):
                raise StepFailed('the quit question did not name the running commands: %s' % said[-1])
            self.press(answer)
            if answer == 'Keep working':
                time.sleep(5)
                if not self.app_alive() or self.present('Quit and stop the work'):
                    raise StepFailed('after "Keep working" RichOS was gone or still asking')
        self.app_gone('quit-asks')
        return {'question': said, 'run_by': started['run_by']}

    def quit_idle(self):
        """Quit with nothing running (the step before ended the work): no question, the app is gone."""
        self.facts['app'] = app = self.relaunched()
        self.save()
        self.enter('quit-idle')
        time.sleep(15)  # what a start does by itself is over
        self.save_screen(self.out / 'quit-idle')
        self.click_quit()
        self.app_gone('quit-idle')
        said = guest(self.vm, 'grep -F "[richos]" ' + shlex.quote(app['log']) + ' | tail -8 || true')
        if 'nothing registered' not in said:
            raise StepFailed('RichOS went away without saying it quit with nothing running: ' + said)
        return {'pid': app['pid'], 'log': said}

    def crash(self):
        self.facts['app'] = self.relaunched()
        self.save()
        self.enter('crash')
        started = self.start('crash')
        names = started['names']
        pid = self.facts['app']['pid']
        trigger = int(guest(self.vm, 'python3 -c "import os,time; t=time.time(); os.kill(%d, 9); print(int(t*1000))"' % pid))
        # Evidence, not a verdict: every call that ran a quit heartbeat, so a relaunch that ran
        # the work he stopped with "Quit and stop the work" again shows as more than the two.
        return dict(self.verdict(names, trigger, BOUND_MS), app_pid=pid, started=started,
                    quit_heartbeat_calls=self.commands_run('quit'))

    def claude_crash(self):
        self.facts['app'] = self.relaunched()
        self.save()
        self.enter('claude-crash')
        started = self.start('claude')
        names = started['names']
        mine = {r['name']: r['pgid'] for r in self.rows()
                if r.get('kind') == 'seen' and r['name'] in names and r.get('t_ms', 0) >= started['sent_ms']}
        pgids = [mine[n] for n in names]
        end, owner, states = time.monotonic() + 10, None, '[]'
        while owner is None and time.monotonic() < end:
            states = guest(self.vm, 'python3 -c "import glob,json,sys; print(json.dumps([json.load(open(f)) for f in '
                                    'glob.glob(sys.argv[1] + \'/provider-leases/*.json\')]))" ' + shlex.quote(self.engine_state))
            owner = owner_of(json.loads(states), pgids)
            if owner is None:
                time.sleep(0.5)
        if owner is None:
            raise StepFailed('REFUSED: no single live lease state file named groups %s within 10 s: %s' % (pgids, states[:400]))
        provider = owner['provider']
        trigger = int(guest(self.vm, 'python3 -c "import os,time; t=time.time(); os.kill(%d, 9); print(int(t*1000))"' % provider))
        return dict(self.verdict(names, trigger, BOUND_MS), provider=provider, started=started)

    def idle_cpu(self):
        rows = guest(self.vm, 'ps -axo pid=,time=,command= | grep "provider-supervisor.py --reap" | grep -v grep')
        pid = int(rows.split()[0])
        def cpu():
            return cpu_seconds(guest(self.vm, 'ps -p %d -o time=' % pid))
        before = cpu()
        time.sleep(60)
        return {'supervisor': pid, 'cpu_seconds_per_idle_minute': round(cpu() - before, 3)}

    def unrelated_alive(self):
        pid = self.facts.get('unrelated')
        if not pid:
            raise StepFailed('the unrelated step did not run')
        alive = guest(self.vm, 'kill -0 %d 2>/dev/null && echo alive || true' % pid).strip() == 'alive'
        guest(self.vm, 'kill %d 2>/dev/null || true' % pid)
        if not alive:
            raise StepFailed('the unrelated process (pid %d) did not survive the walk' % pid)
        return {'pid': pid, 'alive': True}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True, help='the commit the bundle under test was built from')
    p.add_argument('--model', default='sonnet', help='ANTHROPIC_MODEL for a relaunched app (default sonnet)')
    p.add_argument('--steps', default=','.join(STEPS))
    a = p.parse_args()
    steps = a.steps.split(',')
    unknown = [s for s in steps if s not in STEPS]
    if unknown:
        p.error('unknown step(s): ' + ', '.join(unknown))
    walk = Walk(a)
    report = {'vm': a.vm, 'expect_sha': a.expect_sha, 'steps': []}
    ok = True
    for step in steps:
        began = time.monotonic()
        row = {'step': step}
        try:
            row['evidence'] = getattr(walk, step.replace('-', '_'))()
            row['outcome'] = 'PASS'
        except (StepFailed, RuntimeError, ValueError, StopIteration, subprocess.TimeoutExpired) as exc:
            row['outcome'] = 'REFUSED' if str(exc).startswith('REFUSED') else 'FAIL'
            row['detail'] = str(exc)
            ok = False
        row['seconds'] = round(time.monotonic() - began, 1)
        report['steps'].append(row)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(f"{step}: {row['outcome']}" + (f" — {row.get('detail')}" if row['outcome'] != 'PASS' else ''), flush=True)
        if not ok:
            break
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
