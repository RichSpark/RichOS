#!/usr/bin/env python3
"""one-answer-walk.py - how often is each message answered, and by whom, on the real app?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      one-answer-walk.py --out DIR --model opus [--sums 20] [--plan plan.json] [--file F ...] [--dark]

--sums N opens N new conversations, each with one sum of its own ("What is 11 plus 11? Just the number."),
and keeps each on screen for --watch seconds (40) after its answer: long enough for a second one.

--plan is a JSON list of conversations, each new, run in order:
  {"name": "freight", "say": ["Compare ...", "What is 14 plus 14? Just the number."], "work": true}
  say    the messages. The first goes into the new conversation, each further one as soon as the app
         has received the one before, whether or not Rich is still answering
  work   true: the team's result is waited for, up to --within seconds (900): a report has come back, no turn is
         open and no line about running work is on screen, for --watch seconds on end. Without any
         report the walk goes on once that was so for 90 seconds, and says so. false: as with a sum
--film-report keeps pictures of the screen (OUT/frames/<name>-report) from about a second before the team's first
result is handed to Rich until --film (25) seconds after: whether the chat's row says that he works, and
whether his words come in one by one, is read off them beside the ledger's own times.
`one-answer-walk.py --check FILE` checks a plan without a guest. The first message after a start can reach Rich before the
step that sorts messages is ready, and he then does the work himself: begin a plan with a small one. --file is a file the company's
folder holds before the company is added (one put there later makes the team ask how to save beside it).

Nothing is judged by this walk but the sums and that every message was answered. The rest is read by
a person: OUT/answers.txt and OUT/answers.json (qa/answer-owners.py: each message with its routing
record, each answer with its seconds, model and tools), one picture per conversation, OUT/company/
(the company's folder afterwards, with what the team saved), the ledger and Claude's own records.

Exit 0 only when every message was answered, every sum exactly once and no other model answered.
Added with the nightly 179 walk.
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
import app_model  # noqa: E402
from relaunch import guest, quit_app  # noqa: E402


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


live = load('live_press_walk', HERE / 'live-press-walk.py')
owners = load('answer_owners', HERE.parent / 'qa' / 'answer-owners.py')
conversation, adopt_walk, StepFailed, ERRORS = live.conversation, live.adopt_walk, live.StepFailed, live.ERRORS
CHIP = '. Open the work summary.'  # how the line about running work ends (ui/main.js renderDrillChip)
NAME_ANSWER = 'RichOS” instead'
RECOMMENDED = 'Your team recommends'
NO_REPORT_S = 90


def plan_problems(path):
    """Every reason the plan cannot be walked, as sentences; [] when it can."""
    try:
        plan = json.loads(Path(path).read_text())
    except (OSError, ValueError) as exc:
        return ['%s: cannot be read as JSON (%s)' % (path, exc)]
    if not isinstance(plan, list) or not plan:
        return ['%s: must be a non-empty JSON list of conversations' % path]
    bad, names = [], set()
    for n, item in enumerate(plan, 1):
        if not isinstance(item, dict) or set(item) != {'name', 'say', 'work'}:
            bad.append('conversation %d: takes exactly name, say and work' % n)
            continue
        if not isinstance(item['name'], str) or not item['name'].replace('-', '').isalnum() or item['name'] in names:
            bad.append('conversation %d: "name" must be letters, digits and dashes, and its own' % n)
        else:
            names.add(item['name'])
        if not isinstance(item['say'], list) or not item['say'] or not all(isinstance(s, str) and s.strip() for s in item['say']):
            bad.append('conversation %d: "say" must be a non-empty list of messages' % n)
        elif len({s.strip() for s in item['say']}) != len(item['say']):
            bad.append('conversation %d: the same words twice cannot be told apart' % n)
        if not isinstance(item['work'], bool):
            bad.append('conversation %d: "work" must be true or false' % n)
    return bad


def running(line, reported):
    """Whether the line about the team's work ("1 done, 2 team jobs, 1 assignment running") names any that is not over.
    "done" and "team jobs" stay after the result; before it "1 team job" is all the line says while
    the finished work is being reviewed, so without a report (REPORTED) every line means work."""
    parts = [part.strip() for part in line.split(CHIP)[0].split(',') if part.strip()]
    return bool(parts) and (not reported or any(not re.fullmatch(r'\d+ (done|team jobs?)', part) for part in parts))


def last_words(reply):
    """A stretch of at most 40 plain characters near the end of REPLY, as the screen shows it: nothing that Markdown,
    a comma the app takes out or a quotation mark could change; None when there is none."""
    runs = re.findall(r"[A-Za-z0-9 ]{12,}", ' '.join(re.sub(r'`[^`]*`|\|[^\n]*\|', '|', reply).split()))
    return runs[-1].strip()[:40].strip() if runs else None


def settled(quiet_s, reported, work, watch):
    """Whether a conversation that has been quiet for QUIET_S seconds is over."""
    return quiet_s >= (watch if reported or not work else max(watch, NO_REPORT_S))


class OneAnswerWalk(live.LivePressWalk):
    def reports(self, thread):
        """How many reports from the team have been answered in THREAD."""
        rows = self.ledger_rows()
        return sum(r.get('event') == 'PromptReceived' and r.get('thread_id') == thread and r.get('source') == 'agent'
                   and bool(conversation.turn_record(rows, r['turn_id'])['reply'].strip()) for r in rows)

    def busy(self, reported):
        rows = self.ledger_rows()
        notices = conversation.notice_turns(rows)
        return any(t['open'] and tid not in notices for tid, t in conversation.turn_states(rows).items()) or \
            any(running(str(n.get('title') or n.get('desc') or ''), reported) for n in self.nodes('--title', CHIP, '--contains'))

    def routed(self, turns):
        """What the sorting step decided about TURNS, from Claude's own records in the guest."""
        text = guest(self.vm, "grep -rhoE '[{][^{}]*execution_routing[^{}]*[}]' %s || true" % shlex.quote(self.home + '/.claude/projects'), 60)
        found = [json.loads(s) for s in {line.replace('\\"', '"') for line in text.splitlines()}]
        return [r for r in found if str(r.get('instruction_ledger_ref')).rsplit(':', 1)[-1] in turns]

    def name_question(self):
        """RichOS's one question before the team's first save, which name goes on it, answered as a user may."""
        if self.shown('--title', NAME_ANSWER, '--contains'):
            self.shot('name-question.png')
            if self.a.name_answer == 'return':
                for field, text in (('Name', 'Dana Whitfield'), ('Email', 'dana@example.invalid')):
                    self.type_into(text, '--role', 'AXTextField', '--title', field)
                self.shot('name-typed.png')
                self.key(live.RETURN_KEY)
            else:
                self.pressed(self.arm([self.point('--title', NAME_ANSWER, '--contains')], 'now'))
            print('answered RichOS\'s question about the name on saved work by %s at %d' % (
                'typing it and Return' if self.a.name_answer == 'return' else 'a real click on "Use RichOS instead"', self.clock()), flush=True)
            time.sleep(2)
            self.shot('name-answered.png')
            print('  focus now: ' + self.focus(), flush=True)

    def team_question(self):
        """A question of the team's own on a card, answered by a real click on what the team recommends."""
        if self.shown('--title', RECOMMENDED, '--contains', '--role', 'AXButton'):
            self.shot('team-question.png')
            self.pressed(self.arm([self.point('--title', RECOMMENDED, '--contains', '--role', 'AXButton')], 'now'))
            print('answered the team\'s question by a real click on its recommendation at %d' % self.clock(), flush=True)
            time.sleep(2)
            self.shot('team-answered.png')
            print('  focus now: ' + self.focus(), flush=True)

    def focus(self):
        """What the keyboard focus is on, in the app's own words."""
        said = subprocess.run([str(HERE / 'ax.sh'), self.vm, 'tell application "System Events" to tell process "richos-tauri"\n'
                               'set f to value of attribute "AXFocusedUIElement"\nset said to value of attribute "AXRole" of f\n'
                               'repeat with k in {"AXTitle", "AXDescription", "AXDOMIdentifier"}\ntry\n'
                               'set said to said & " | " & (value of attribute k of f)\nend try\nend repeat\nreturn said\nend tell'],
                              capture_output=True, text=True, timeout=60)
        return ' '.join((said.stdout or said.stderr).split())[:300]

    def on_screen_now(self, name, rows, thread):
        """The last answer's end must be on screen by itself. When it is not, one real click into the message box,
        and whether that brought it."""
        turns = [r['turn_id'] for r in rows if r.get('event') == 'PromptReceived' and r.get('thread_id') == thread]
        last = next((r for t in reversed(turns) if (r := conversation.turn_record(rows, t)['reply'].strip())), '')
        if re.fullmatch(r'\D?[\d.,]+\D?', last):  # a bare number stands in an element of its own
            seen = self.until(lambda: [n for n in self.nodes('--value', last) if n['x'] > 540], 6)
            print('%s: the number %s is %s' % (name, last, 'on screen' if seen else 'NOT on screen'), flush=True)
            if not seen:
                self.problems.append('%s: the answer %s was not on screen' % (name, last))
            return
        words = next((w for t in reversed(turns) if (w := last_words(conversation.turn_record(rows, t)['reply']))), None)
        log = self.nodes('--subrole', 'AXApplicationLog', '--first')[0]
        # A tree cuts long values, a find does not. What is scrolled away has a place too, so it must overlap the visible part.
        shown = lambda: any(n['y'] < log['y'] + log['h'] and n['y'] + n['h'] > log['y'] for n in self.nodes('--value', words, '--contains'))  # noqa: E731
        if not words:
            print('%s: the last answer holds no plain sentence to look for on screen' % name, flush=True)
        elif not self.until(shown, 6):
            print('%s: NOT on screen; focus: %s' % (name, self.focus()), flush=True)
            self.pressed(self.arm([self.point('--role', 'AXTextArea', '--title', 'Message to Rich')], 'now'))
            came = self.until(shown, 10)
            self.shot(name + '-after-a-click.png')
            self.problems.append('%s: the last answer was not on screen; after a click into the message box it %s' % (name, 'was' if came else 'still was not'))
        else:
            print('%s: the last answer is on screen' % name, flush=True)

    def talk(self, name, messages, work):
        self.open_new()
        turns = []
        for text in messages:
            sent = self.clock()
            self.send(text)
            turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, sent), 30)
            if not turn:
                raise StepFailed('"%s" was never received' % text)
            turns.append(turn)
        thread = conversation.thread_of(self.ledger_rows(), turns[0])
        film = self.arm([(5, 5)], 'report', 0, '--no-press', '--thread', thread, '--after', self.a.film) if work and self.a.film_report else None
        began, ended = time.monotonic(), None
        quiet = began
        while True:
            time.sleep(2)
            now = time.monotonic()
            ends = [r['at'] for r in self.ledger_rows() if r.get('event') in conversation.CLOSED]
            if ends and ends[-1] != ended:  # an answer that ended between two looks starts the watch anew
                ended, quiet = ends[-1], now
            if work:
                self.name_question()
                self.team_question()
            if self.busy(self.reports(thread) or not work):
                quiet = now
            if settled(now - quiet, work and self.reports(thread), work, self.a.watch):
                break
            if now - began > self.a.within + self.a.watch:
                self.problems.append('%s: still working after %d s' % (name, now - began))
                break
        self.shot(name + '.png')
        rows = self.ledger_rows()
        if film and self.reports(thread):
            seen = self.pressed(film)
            print('%s: %d pictures of the first result, handed to Rich at %d: %s' % (name, seen['frames'], seen['event_ms'], self.keep_frames(film, name + '-report')), flush=True)
        elif work and self.a.film_report:
            self.problems.append('%s: no result of the team\'s came, so none was pictured' % name)
        self.on_screen_now(name, rows, thread)
        for text, turn in zip(messages, turns):
            record = conversation.turn_record(rows, turn)
            if record['state'] != 'completed' or not record['reply'].strip():
                self.problems.append('%s: "%s" was not answered (%s)' % (name, text, record['state']))
        reports = self.reports(thread)
        if work and not reports:
            print('%s: no report from the team came back' % name, flush=True)
            if any(r.get('owner') == 'stu' for r in self.routed(turns)):
                self.problems.append('%s: it was handed to Stu and no result came back' % name)
        self.records.append({'name': name, 'thread': thread, 'turns': turns, 'reports': reports, 'watched_s': round(time.monotonic() - began, 1)})
        print('%s: %d messages, %d reports, %d s' % (name, len(messages), reports, time.monotonic() - began), flush=True)


def read_answers(out, model, sums):
    """answers.txt and answers.json written from the pulled records; whether only MODEL answered and, with SUMS,
    whether each sum was answered exactly once."""
    ok = True
    if model:
        found, why = app_model.problem(out / 'native-projects', model)
        print('replies by model: ' + json.dumps(found) + (' - NOT RIGHT: ' + why if why else ''), flush=True)
        ok = not why
    reader = [sys.executable, '-B', str(HERE.parent / 'qa' / 'answer-owners.py'), str(out)]
    for extra, name in ((['--json'], 'answers.json'), ([], 'answers.txt')):
        (out / name).write_text(subprocess.run(reader + extra, capture_output=True, text=True).stdout)
    for wanted, extra in ((sums, ['--sums']), (model, ['--model', model])):
        if wanted:
            said = subprocess.run(reader + extra, capture_output=True, text=True)
            print((said.stdout + said.stderr).strip(), flush=True)
            ok = ok and not said.returncode
    return ok


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm', nargs='?')
    p.add_argument('--out', type=Path)
    p.add_argument('--sums', type=int, default=0)
    p.add_argument('--plan', type=Path)
    p.add_argument('--file', type=Path, action='append', default=[])
    p.add_argument('--late-file', type=Path, action='append', default=[], help='a file put into the company folder after the company was added: '
                   'the team then asks how to save beside it, and its recommendation is clicked')
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'))
    p.add_argument('--watch', type=float, default=40)
    p.add_argument('--within', type=float, default=900)
    p.add_argument('--name-answer', choices=('click', 'return'), default='click', help="how RichOS's question about the name on saved work is answered: "
                   'a real click on "Use RichOS instead", or a name and an email typed and Return')
    p.add_argument('--film-report', action='store_true')
    p.add_argument('--film', type=float, default=25)
    p.add_argument('--dark', action='store_true')
    p.add_argument('--check', type=Path, metavar='FILE')
    a = p.parse_args()
    bad = plan_problems(a.check or a.plan) if a.check or a.plan else []
    if a.check:
        print('\n'.join(bad) or 'ok')
        return 1 if bad else 0
    bad += ['--file %s: no such file' % f for f in a.file + a.late_file if not f.is_file()]
    if not (a.vm and a.out and (a.sums > 0 or a.plan)):
        bad.append('the VM name (run-walk.py gives it), --out and --sums or --plan are required')
    if bad:
        p.error('; '.join(bad))
    a.memory, a.press_grace = False, 20
    walk, ok = OneAnswerWalk(a), True
    planned = json.loads(a.plan.read_text()) if a.plan else []
    try:
        if a.file:  # there before the company is added, and recorded, as the app records a folder's files then
            guest(a.vm, 'mkdir -p ' + shlex.quote(walk.company))
            for f in a.file:
                adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', f, walk.company + '/' + f.name], 120)
            guest(a.vm, 'cd %s && git init -q && git add -A && git -c user.name=QA -c user.email=qa@example.invalid commit -q -m init' % shlex.quote(walk.company))
        walk.setup()
        if walk.present('Not now'):
            walk.press('Not now')
        if a.dark:
            walk.dark()
        for f in a.late_file:
            adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', f, walk.company + '/' + f.name], 120)
        adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', HERE / 'turn-press.py', walk.tool], 60)
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        talks = [('sum-%02d' % n, [walk.sum()], False) for n in range(1, a.sums + 1)]
        talks += [(i['name'], i['say'], i['work']) for i in planned]
        for name, messages, work in talks:
            try:
                walk.talk(name, messages, work)
            except ERRORS as exc:
                walk.problems.append('%s stopped: %s' % (name, str(exc)[-900:]))
                walk.shot('stopped-%s.png' % name)
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
    finally:
        (a.out / 'records.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        walk.pull()
        done = subprocess.run([str(HERE / 'guest.sh'), a.vm, '--pull', walk.company, str(a.out / 'company')], capture_output=True, text=True, timeout=300)
        if done.returncode:
            walk.problems.append('the company folder could not be copied: ' + (done.stderr or done.stdout)[-300:])
        print("company folder: " + guest(a.vm, 'cd %s && find . -type f -not -path "./.git/*" | sort' % shlex.quote(walk.company)).replace('\n', ' '), flush=True)
        ok = read_answers(a.out, a.model, a.sums or any(owners.SUM.search(text) for i in planned for text in i['say']))
        try:
            quit_app(a.vm)
            print('RichOS quit', flush=True)
        except ERRORS as exc:
            walk.problems.append('RichOS could not be quit: ' + str(exc)[-300:])
    for why in walk.problems:
        print('PROBLEM ' + why, flush=True)
    ok = ok and not walk.problems
    print('exit %d' % (0 if ok else 1), flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
