#!/usr/bin/env python3
"""first-message-walk.py - the first message after a start: is it sorted, and how soon is it answered?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      first-message-walk.py --out DIR --model opus [--starts open,new,open,new,work] [--slow 720]

Each start: RichOS is quit and opened again, the home screen is left with its own Return key the moment it is
there, and the message is typed at once with real key events and sent with Return, all in one go inside the guest, so
as early as a quick person could.

  open   a sum, into the chat RichOS opens by itself
  new    a sum, into a new chat, opened with one real click on "New chat"
  work   real work for the team into a new chat, and a sum right behind it: the sum must be answered before the
         work's result is there
--slow SECONDS adds one more start: a sum begun in a new chat, left lying half written, finished and sent SECONDS
after it was begun.

For every message: seconds from Return to the first word of the answer (the guest's clock) and the routing
record. Run the same on the build before to compare. Whether each sum was answered once is
answer-owners.py's to say; each chat is watched --watch (40) seconds after the answer.

Evidence in --out: starts.json, pictures, answers.txt, the ledger and Claude's own records. Exit 0 only when every first message was
received as typed, sorted and answered, every sum once. Added with the nightly 180 walk.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import shlex
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
from relaunch import guest, quit_app, relaunch  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


one = load('one_answer_walk', 'one-answer-walk.py')
first_send = load('first_send_walk', 'first-send-walk.py')
live, conversation, adopt_walk, StepFailed, ERRORS = one.live, one.conversation, one.adopt_walk, one.StepFailed, one.ERRORS
KINDS = ['open', 'new', 'work']
HID = '/usr/bin/python3 -B /Users/admin/hid-key.py '
NOW = '/usr/bin/python3 -c "import time; print(round(time.time() * 1000))"'
WORK = ('Compare three made-up office cleaning companies for me, with prices, strengths and weaknesses, and save the comparison as '
        'Cleaning companies.md in my company folder.')


def told(rows, turn, sent_ms):
    """Seconds from SENT_MS until TURN's message was received and until the first word of its answer came; None for what did not."""
    turns, first = {turn}, None
    for r in rows:
        if r.get('event') == 'TurnReplayed' and r.get('turn_id') in turns:
            turns.add(r.get('by_turn_id'))
        elif r.get('event') == 'AssistantDelta' and r.get('turn_id') in turns and str(r.get('text') or '').strip():
            first = r['at']
            break
    got = next((r['at'] for r in rows if r.get('event') == 'PromptReceived' and r.get('turn_id') == turn), None)
    return {'received_s': None if got is None else round((got - sent_ms) / 1000, 2), 'first_word_s': None if first is None else round((first - sent_ms) / 1000, 2)}


def answered_at(rows, turn, right):
    """When TURN's answer carried the number RIGHT, in whichever turn carried it on; None when it never did."""
    turns, said = {turn}, ''
    for r in rows:
        if r.get('event') == 'TurnReplayed' and r.get('turn_id') in turns:
            turns.add(r.get('by_turn_id'))
        elif r.get('event') == 'AssistantDelta' and r.get('turn_id') in turns:
            said += str(r.get('text') or '')
            if re.search(r'(?<!\d)%s(?!\d)' % right, said):
                return r['at']
    return None


def work_problem(result, answered):
    """What is wrong when the team's result reached Rich at RESULT and the sum behind the work was right at ANSWERED."""
    if result is None:
        return "no result of the team's came"
    if answered is None:
        return 'the sum was not answered rightly'
    return None if answered < result else 'the sum was answered only after the team was done'


class FirstMessageWalk(one.OneAnswerWalk):
    def at_home(self, seconds=90):
        """RichOS opened again; returns when its home screen offers the way in, and when RichOS was opened."""
        quit_app(self.vm)
        opened = self.clock()
        relaunch(self.vm)
        end = time.monotonic() + seconds
        while not self.on_screen('home-enter'):
            if time.monotonic() > end:
                raise StepFailed('no home screen within %d s' % seconds)
        return opened

    def keys(self, text, enter=True):
        """TEXT typed into what has the focus and sent, in one guest command; the moment Return was pressed."""
        said = guest(self.vm, 'osascript -e %s; %s%s' % (shlex.quote(first_send.keystrokes(text)), NOW, '; ' + HID + '36 --char 0d >/dev/null' if enter else ''), 120)
        return int(said.split()[-1])

    def leave_home(self):
        guest(self.vm, HID + '36 --char 0d >/dev/null; sleep 0.6')

    def new_chat_by_hand(self):
        self.pressed(self.arm([self.plus()], 'now'))

    def received(self, text, since):
        turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, since), 45)
        if not turn:
            raise StepFailed('"%s" was never received as typed' % text)
        return turn

    def settle(self, name, turn, work):
        """Watched until all is over and the watch has passed, as one-answer-walk.py's talk does."""
        thread = conversation.thread_of(self.ledger_rows(), turn)
        began, ended = time.monotonic(), None
        quiet = began
        while time.monotonic() - began < self.a.within:
            time.sleep(2)
            if work:
                self.name_question()
                self.team_question()
            ends = [r['at'] for r in self.ledger_rows() if r.get('event') in conversation.CLOSED]
            if ends and ends[-1] != ended:  # an answer that ended between two looks starts the watch anew
                ended, quiet = ends[-1], time.monotonic()
            if self.busy(self.reports(thread) or not work):
                quiet = time.monotonic()
            if one.settled(time.monotonic() - quiet, work and self.reports(thread), work, self.a.watch):
                break
        else:
            self.problems.append('%s: still working after %d s' % (name, self.a.within))
        self.shot(name + '.png')
        self.on_screen_now(name, self.ledger_rows(), thread)

    def start(self, n, kind):
        name = '%d-%s' % (n, kind)
        opened = self.at_home()
        messages = [WORK, self.sum()] if kind == 'work' else [self.sum()]
        self.leave_home()
        if kind != 'open':
            self.new_chat_by_hand()
        sent = [self.keys(messages[0])]
        self.shot(name + '-sent.png')
        for text in messages[1:]:
            self.received(messages[0], opened)
            sent.append(self.keys(text))
        self.after(name, kind, opened, messages, sent)

    def after(self, name, kind, opened, messages, sent, **more):
        turns = [self.received(text, opened) for text in messages]
        self.settle(name, turns[0], kind == 'work')
        rows, routes = self.ledger_rows(), self.routed(turns)
        if kind == 'work':
            thread = conversation.thread_of(rows, turns[0])
            result = next((r['at'] for r in rows if r.get('event') == 'PromptReceived' and r.get('source') == 'agent' and r.get('thread_id') == thread), None)
            why = work_problem(result, answered_at(rows, turns[1], str(2 * self.asked)))
            print('%s: the team\'s result reached Rich at %s' % (name, result), flush=True)
            if why:
                self.problems.append('%s: %s' % (name, why))
        for text, turn, at in zip(messages, turns, sent):
            route = next((r for r in routes if str(r.get('instruction_ledger_ref')).endswith(turn)), None)
            row = {'start': name, 'message': text, 'return_after_opening_s': round((at - opened) / 1000, 1), **told(rows, turn, at),
                   'owner': route and route.get('owner'), 'classifier': route and route.get('classifier'), 'sorted': route is not None, **more}
            self.records.append(row)
            print('%s: Return %.1f s after opening; first word %s s after Return; %s; "%s"' % (
                name, row['return_after_opening_s'], row['first_word_s'], 'sorted: ' + str(row['owner']) if route else 'NOT SORTED', text[:60]), flush=True)
            if route and text == WORK and route.get('owner') != 'stu':
                self.problems.append('%s: the work stayed with %s' % (name, route.get('owner')))
            if route and text != WORK and route.get('owner') != 'rich':
                self.problems.append('%s: the sum was given to %s' % (name, route.get('owner')))
            if not route:
                self.problems.append('%s: "%s" was not sorted' % (name, text[:60]))
            if row['first_word_s'] is None:
                self.problems.append('%s: "%s" was not answered' % (name, text[:60]))
        (self.out / 'starts.json').write_text(json.dumps(self.records, indent=2) + '\n')

    def slow(self, seconds):
        opened, text = self.at_home(), self.sum()
        self.leave_home()
        self.new_chat_by_hand()
        cut = text.index('Just')
        began = self.keys(text[:cut], enter=False)
        self.shot('slow-half.png')
        while self.clock() - began < seconds * 1000:
            time.sleep(min(10, max(1, seconds - (self.clock() - began) / 1000)))
        sent = self.keys(text[cut:])
        self.after('slow', 'new', opened, [text], [sent], written_over_s=round((sent - began) / 1000))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--starts', default='open,new,open,new,work')
    p.add_argument('--slow', type=float, default=0)
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'))
    p.add_argument('--watch', type=float, default=40)
    p.add_argument('--within', type=float, default=900)
    p.add_argument('--dark', action='store_true')
    a = p.parse_args()
    starts = [s for s in a.starts.split(',') if s]
    if [s for s in starts if s not in KINDS]:
        p.error('a start is one of ' + ', '.join(KINDS))
    a.memory, a.press_grace, a.name_answer = False, 20, 'click'
    walk, ok = FirstMessageWalk(a), True
    try:
        walk.setup()
        if walk.present('Not now'):
            walk.press('Not now')
        for tool in ('turn-press.py', 'hid-key.py'):
            adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', HERE / tool, '/Users/admin/' + tool], 60)
        if a.dark:
            walk.dark()
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        for n, kind in enumerate(starts, 1):
            try:
                walk.start(n, kind)
            except ERRORS as exc:
                walk.problems.append('start %d (%s) stopped: %s' % (n, kind, str(exc)[-900:]))
                walk.shot('stopped-%d.png' % n)
        if a.slow:
            try:
                walk.slow(a.slow)
            except ERRORS as exc:
                walk.problems.append('slow stopped: ' + str(exc)[-900:])
                walk.shot('stopped-slow.png')
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
    finally:
        walk.pull()
        ok = one.read_answers(a.out, a.model, True)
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
