#!/usr/bin/env python3
"""question-card-walk.py - Rich asks on a card and writes on: does the card hold still, and does everything show?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      question-card-walk.py --out DIR --model opus [--steps answer,typed,rest,change] [--dark]

Every click is ONE click of the real mouse (turn-press.py), every word typed comes from real key events.

STEPS, each in a new chat, on a card Rich puts up ("Blue" or "Green")
  answer   he waits for the answer. "Blue" is clicked, then nothing is touched for --watch (90) seconds
           after his reply has ended: the reply must be on screen by itself
  typed    he writes a long text under the open card. "Other answer" is clicked and half an answer typed:
           while his text goes on arriving the words and the focus must stay. Then the rest is
           typed and sent
  rest     the same, the pointer resting on the second option: both options must stay where they are, and one click
           there must give that answer
  change   the same: "Blue" is clicked, then "Change answer" and "Other answer", and a new answer typed while
           he writes on: the words and the focus must stay until it is sent, and it is the one that counts

"Arriving" is read from the app's ledger: at least --pieces (8) pieces of his text between the first and the last
look at the card. Fewer, and the step is asked again, three times at most; then it fails as
not tested. After typed, rest and change his whole text and his reply to the answer must be on screen by
themselves, untouched.

Evidence in --out: cards.json (every look at the card with its time, the clicks, the answer the app saved), pictures, the
ledger and Claude's own records. Exit 0 only when every step passed. Added with the nightly 180 walk.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
from relaunch import quit_app  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


one = load('one_answer_walk', 'one-answer-walk.py')
first_send = load('first_send_walk', 'first-send-walk.py')
live, conversation, adopt_walk, StepFailed, ERRORS = one.live, one.conversation, one.adopt_walk, one.StepFailed, one.ERRORS
STEPS = ['answer', 'typed', 'rest', 'change']
OTHER = ('--title', 'Other answer', '--role', 'AXTextArea')
THINGS = ['door sign', 'shop window', 'delivery van', 'garden bench', 'front gate', 'market stall', 'paper bags', 'name badges', 'price tags', 'gift boxes']


def held_problems(looks, key, pieces):
    """What the LOOKS at a card say: None when KEY was the same in every one of them while at least
    PIECES pieces of Rich's text arrived, 'too few' when they did not, else what changed."""
    if len(looks) < 2 or looks[-1]['pieces'] - looks[0]['pieces'] < pieces:
        return 'too few'
    for look in looks[1:]:
        if look[key] != looks[0][key]:
            return '%s was %s and became %s after %d more pieces of text' % (key, looks[0][key], look[key], look['pieces'] - looks[0]['pieces'])
    return None


class QuestionCardWalk(one.OneAnswerWalk):
    def card(self, *args):
        """The first element of the conversation (not of the sidebar) that matches."""
        return next((n for n in self.nodes(*args) if n['x'] > 540), None)

    def option(self, word):
        """An option of the last card on screen: a chat can hold an answered one above it."""
        return next(iter(sorted((n for n in self.nodes('--title', word, '--contains', '--role', 'AXButton') if n['x'] > 540 and n['w'] > 250),
                                key=lambda n: -n['y'])), None)

    def click(self, node):
        return self.pressed(self.arm([live.center(node)], 'now'))

    def type_keys(self, text):
        adopt_walk.command([HERE / 'guest.sh', self.vm, 'osascript', '-e', first_send.keystrokes(text)], 120)

    def pieces(self, turn):
        return sum(r.get('event') == 'AssistantDelta' and r.get('turn_id') == turn for r in self.ledger_rows())

    def ask(self, writes):
        self.asked_things = getattr(self, 'asked_things', 0) + 1
        thing = THINGS[(self.asked_things - 1) % len(THINGS)]
        text = 'Ask me on a question card whether the %s should be blue or green, with just the two options Blue and Green. ' % thing
        text += ('Do not wait for my answer: right after asking, write about 1500 words yourself on the history of street lamps, part %d, plain paragraphs, '
                 'right here in the chat, no file.' % self.asked_things) if writes else 'Once I have answered, tell me in two sentences how to order the paint.'
        self.open_new()
        sent = self.clock()
        self.send(text)
        turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, sent), 30)
        if not turn:
            raise StepFailed('"%s" was never received' % text)
        if not self.until(lambda: self.option('Green'), 90):
            raise StepFailed('no card with "Green" came')
        if writes and not self.until(lambda: self.pieces(turn) > 2, 60):
            raise StepFailed('Rich wrote nothing under the card')
        return thing, turn, conversation.thread_of(self.ledger_rows(), turn)

    def watch(self, turn, keys, seconds):
        """The card looked at again and again for SECONDS, or until Rich's text ends: KEYS() and how much had arrived."""
        looks, end = [], time.monotonic() + seconds
        while time.monotonic() < end:
            looks.append({'at_ms': round(self.clock()), **keys(), 'pieces': self.pieces(turn)})
            if conversation.turn_record(self.ledger_rows(), turn)['state'] != 'open':
                break
        return looks

    def judge(self, name, looks, keys):
        """True when every one of KEYS held, None when too little arrived to say."""
        self.records.append({'step': name, 'looks': looks})
        said = {k: held_problems(looks, k, self.a.pieces) for k in keys}
        if 'too few' in said.values():
            print('%s: only %d pieces of text arrived over %d looks: asked again' % (name, looks[-1]['pieces'] - looks[0]['pieces'] if looks else 0, len(looks)), flush=True)
            return None
        for why in filter(None, said.values()):
            self.problems.append('%s: %s' % (name, why))
        print('%s: %d looks while %d pieces of text arrived: %s' % (name, len(looks), looks[-1]['pieces'] - looks[0]['pieces'],
                                                                 'held' if not any(said.values()) else said), flush=True)
        return not any(said.values())

    def finish(self, name, turn, thread, answer, after_ms):
        """Untouched until everything has ended and --watch seconds more: his whole text and his reply are on screen, and the
        app saved ANSWER."""
        quiet = time.monotonic()
        while time.monotonic() - quiet < self.a.watch:
            time.sleep(2)
            if self.busy(1):
                quiet = time.monotonic()
        self.shot(name + '-end.png')
        rows = self.ledger_rows()
        self.on_screen_now(name, rows, thread)
        first = one.last_words(conversation.turn_record(rows, turn)['reply'])
        if first and not self.nodes('--value', first, '--contains'):
            self.problems.append('%s: the end of the text he wrote under the card is not in the conversation' % name)
        later = [r for r in rows if r.get('event') == 'PromptReceived' and r.get('thread_id') == thread and r.get('at', 0) > after_ms]
        self.records.append({'step': name, 'answered_with': answer, 'prompts_after': [r.get('text') for r in later],
                             'replies_after': [conversation.turn_record(rows, r['turn_id'])['reply'] for r in later]})
        whole = json.dumps([r.get('text') for r in later]) + conversation.turn_record(rows, turn)['reply']
        print('%s: answered "%s"; what Rich got afterwards names it: %s' % (name, answer, answer in whole), flush=True)

    def tries(self, name, once):
        for _ in range(3):
            if once() is not None:
                return
            self.wait_idle(self.a.within)
        self.problems.append('%s: NOT TESTED, his text had ended too early three times' % name)

    # --- the steps ----------------------------------------------------------------------------------
    def answer(self):
        _, turn, thread = self.ask(False)
        self.shot('answer-card.png')
        self.wait_idle(self.a.within) if self.pieces(turn) else None
        at = self.clock()
        self.click(self.option('Blue'))
        time.sleep(2)
        self.shot('answer-clicked.png')
        print('  focus now: ' + self.focus(), flush=True)
        self.finish('answer', turn, thread, 'Blue', at)

    def draft(self):
        box = self.nodes(*OTHER, '--first')
        focus = self.focus()
        return {'words': box[0].get('value') if box else None, 'focus': 'the box' if focus.startswith('AXTextArea') and 'Other answer' in focus else focus}

    def open_box(self):
        if not self.until(lambda: self.card('--title', 'Other answer', '--role', 'AXButton'), 10):
            raise StepFailed('the card offers no "Other answer"')
        self.click(self.card('--title', 'Other answer', '--role', 'AXButton'))
        if not self.until(lambda: self.nodes(*OTHER), 10):
            raise StepFailed('"Other answer" opened no box')

    def typed(self):
        def once():
            thing, turn, thread = self.ask(True)
            self.open_box()
            self.type_keys('Blue with a thin ')
            looks = self.watch(turn, self.draft, 20)
            held = self.judge('typed', looks, ('words', 'focus'))
            self.shot('typed-held.png')
            at = self.clock()
            self.type_keys('white border')
            self.shot('typed-whole.png')
            self.click(self.card('--title', 'Send answer', '--role', 'AXButton'))
            if held is not None:
                self.finish('typed', turn, thread, 'Blue with a thin white border', at)
            return held
        self.tries('typed', once)

    def rest(self):
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', HERE / 'hid-move.py', '/Users/admin/hid-move.py'], 60)

        def places():
            return {'options': [[n['x'], n['y']] if n else None for n in (self.option('Blue'), self.option('Green'))]}

        def once():
            thing, turn, thread = self.ask(True)
            x, y = live.center(self.option('Green'))
            adopt_walk.guest(self.vm, '/usr/bin/python3 -B /Users/admin/hid-move.py %d,%d %d,%d' % (x + 300, y + 200, x, y), 60)
            looks = self.watch(turn, places, 15)
            held = self.judge('rest', looks, ('options',))
            self.shot('rest-held.png')
            at = self.clock()
            self.pressed(self.arm([(x, y)], 'now'))  # where the pointer already is, wherever the option may be by now
            time.sleep(1)
            self.shot('rest-clicked.png')
            if held is not None:
                self.finish('rest', turn, thread, 'Green', at)
            return held
        self.tries('rest', once)

    def change(self):
        def once():
            thing, turn, thread = self.ask(True)
            self.click(self.option('Blue'))
            again = self.until(lambda: self.card('--title', 'Change answer', '--role', 'AXButton'), 10)
            if not again:
                self.shot('change-not-offered.png')
                return None  # his text had ended, so the answer is with him already
            self.click(again)
            self.open_box()
            self.type_keys('Green with a thin ')
            looks = self.watch(turn, self.draft, 15)
            held = self.judge('change', looks, ('words', 'focus'))
            self.shot('change-held.png')
            at = self.clock()
            self.type_keys('gold border')
            send = self.card('--title', 'Send answer', '--role', 'AXButton')
            if not send:
                if held is not None:
                    self.problems.append('change: the box was gone before the new answer could be sent')
                return held
            self.click(send)
            self.shot('change-sent.png')
            if held is not None:
                self.finish('change', turn, thread, 'Green with a thin gold border', at)
            return held
        self.tries('change', once)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'))
    p.add_argument('--watch', type=float, default=90)
    p.add_argument('--within', type=float, default=300)
    p.add_argument('--pieces', type=int, default=8)
    p.add_argument('--dark', action='store_true')
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('the steps are ' + ', '.join(STEPS))
    a.memory, a.press_grace, a.name_answer = False, 20, 'click'
    walk, ok = QuestionCardWalk(a), True
    try:
        walk.setup()
        if walk.present('Not now'):
            walk.press('Not now')
        adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', HERE / 'turn-press.py', walk.tool], 60)
        if a.dark:
            walk.dark()
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        for step in steps:
            before = len(walk.problems)
            try:
                getattr(walk, step)()
            except ERRORS as exc:
                walk.problems.append('%s stopped: %s' % (step, str(exc)[-900:]))
                walk.shot('stopped-%s.png' % step)
            print('%s: %s' % (step, 'PASS' if len(walk.problems) == before else 'FAIL'), flush=True)
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
    finally:
        (a.out / 'cards.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        walk.pull()
        ok = one.read_answers(a.out, a.model, False)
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
