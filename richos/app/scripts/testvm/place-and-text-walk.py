#!/usr/bin/env python3
"""place-and-text-walk.py - the place in a long chat and the words in the message box: are they there when the user comes back?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      place-and-text-walk.py --out DIR --model opus [--steps chats,search,restart,files] [--dark]

A long chat is made, scrolled far up with the real wheel, and half a message is typed into its box with real keys. Half
a message is typed into a new chat too. Then the user goes away and comes back:

  chats    through two other chats
  search   to a message of another chat, by the search (Command-K) and a double click on its result
  restart  RichOS quit and opened again
  files    a file dragged into the box of the long chat, then two other chats
  end      the long chat is left at its newest words instead, half a message in its box, three times: by the row of another chat, by New chat, and by New
           chat and a message there. It must open at its newest words again, never at its beginning,
           with the half message in its box
Leaving the long chat at its end for the first time, while the walk makes the other chats, is judged the same way.

The place is the words at the upper edge of the conversation and where they stand: after coming back the same words must
stand within --slack (12) pixels of there, and the box must hold the same text; the new chat's box too.
Nothing is written in the long chat meanwhile.

Evidence in --out: places.json, a picture before and after each step, the ledger and Claude's own records. Exit 0 only
when every step passed. Added with the nightly 181 walk.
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
from relaunch import guest, quit_app  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


one = load('one_answer_walk', 'one-answer-walk.py')
drop = load('chat_drop_walk', 'chat-drop-walk.py')
first_send = load('first_send_walk', 'first-send-walk.py')
live, conversation, adopt_walk = one.live, one.conversation, one.adopt_walk
StepFailed, ERRORS = one.StepFailed, (*one.ERRORS, drop.rail.StepFailed)
STEPS = ['chats', 'search', 'restart', 'files', 'end']
HALF, NEW = 'Half a thought about the harbor lamps', 'A new chat begun and left'
TARGET = 'Please note that the marzipan order goes out on Tuesday. Answer in one short sentence.'


def moved(before, after, slack):
    """What is wrong with the place AFTER, measured as [[words, y], ...] like BEFORE; None when the first words of
    BEFORE that are there again stand where they stood."""
    there = dict(map(tuple, after))
    for words, y in before:
        if words in there:
            away = there[words] - y
            return None if abs(away) <= slack else '%d pixels away' % away
    return 'none of the words are there'


class PlaceWalk(one.OneAnswerWalk, drop.Walk):
    def place(self):
        """The texts in view in the conversation, the upper ones first: [[first words, y], ...]."""
        log = self.nodes('--subrole', 'AXApplicationLog', '--first')[0]
        seen = {}
        for n in self.tree():
            words = next((w for w in live.words(n) if len(w) > 24), None)
            if words and n.get('role') == 'AXStaticText' and n['x'] >= log['x'] and log['y'] <= n['y'] < log['y'] + log['h'] - 40:
                seen.setdefault(words[:60], n['y'])
        return sorted(([w, y] for w, y in seen.items()), key=lambda r: r[1])[:6]

    def box(self):
        return next((n.get('value') or '' for n in self.nodes('--id', 'input')), None)

    def type_keys(self, text):
        x, y = live.center(self.nodes('--id', 'input', '--first')[0])
        self.pressed(self.arm([(x, y)], 'now', 0, '--after', 0.1))
        adopt_walk.command([HERE / 'guest.sh', self.vm, 'osascript', '-e', first_send.keystrokes(text)], 60)
        time.sleep(1)

    def make(self):
        self.far = self.chat(self.long('how a harbor lamp is made'))
        for about in ('how a harbor lamp is cleaned', 'how a harbor lamp is hung', 'how a harbor lamp is sold'):
            self.told(self.long(about))
        time.sleep(2)
        left = self.place()
        self.shot('left-at-the-end.png')
        self.others = [self.chat(TARGET), self.chat('Name one reason to use elm for a shelf, in one sentence.')]
        self.open_new()
        self.type_keys(NEW)
        self.open_chat(self.far)
        time.sleep(3)
        end = self.place()
        self.shot('back-at-the-end.png')
        print('left at the end: %s; after two other chats: %s' % (left[:2], end[:2]), flush=True)
        self.records.append({'left_at_the_end': left, 'after_two_chats': end})
        why = moved(left, end, 200)
        if why:
            self.problems.append('the first return to a chat left at its end: %s, it shows %r' % (why, end[:1]))
        if self.nodes('--title', 'Jump to latest', '--first'):
            self.ax('click', '--title', 'Jump to latest', '--first')
            time.sleep(2)
            end = self.place()
        for _ in range(12):  # far up, and neither at the end nor at the very top
            adopt_walk.command([HERE / 'pointer-drag.sh', self.vm, '1000,500', '--scroll', '10'], 60)
            time.sleep(0.7)
            self.before = self.place()
            if self.before and moved(end, self.before, 5000) and not any('part 1' in w for w, _ in self.before):
                break
        time.sleep(1)
        self.type_keys(HALF)
        self.before = self.place()
        if not self.before or moved(end, self.before, 5000) is None or any('part 1' in w for w, _ in self.before):
            raise StepFailed('the long chat stands at its end or at its top, not far up between them: %s' % self.before)
        self.shot('before.png')
        print('place: %s; box: %r; chats: %r, %r' % (self.before[0], self.box(), self.far, self.others), flush=True)

    def back(self, name, files=None):
        """Back in the long chat, then in the new one: what is there."""
        self.open_chat(self.far)
        time.sleep(3)
        after, box, tray = self.place(), self.box(), self.tray()
        self.shot(name + '-back.png')
        self.ax('click', '--title', 'New chat in ' + self.a.company, '--first')
        time.sleep(2)
        new = self.box()
        self.shot(name + '-new-chat.png')
        row = {'step': name, 'place': after, 'moved': moved(self.before, after, self.a.slack), 'box': box, 'new_chat_box': new, 'files': tray}
        self.records.append(row)
        print('%s: place %s; box %r; new chat %r; files %s' % (name, row['moved'] or 'the same', box, new, tray), flush=True)
        for wrong, why in ((row['moved'], 'the place is lost: %s' % row['moved']), (box != HALF, 'the box holds %r' % box),
                           (new != NEW, "the new chat's box holds %r" % new), (files is not None and tray != files, 'the files are %s' % tray)):
            if wrong:
                self.problems.append('%s: %s' % (name, why))

    def visit(self):
        for title in self.others:
            self.open_chat(title)
            time.sleep(1.5)

    def chats(self):
        self.visit()
        self.back('chats')

    def search(self):
        self.open_chat(self.far)
        time.sleep(1)
        guest(self.vm, '/usr/bin/python3 -B /Users/admin/hid-key.py 40 --cmd --char 6b')
        if not self.until(self.searching, 10):
            raise StepFailed('Command-K opened no search')
        adopt_walk.command([HERE / 'guest.sh', self.vm, 'osascript', '-e', first_send.keystrokes('marzipan order')], 60)
        hit = self.until(lambda: [m for m in self.nodes('--title', 'marzipan order goes out', '--contains') if m['x'] > 300 and m['w'] > 300], 20)
        self.shot('search-results.png')
        if not hit:
            raise StepFailed('the search lists no such message')
        self.pressed(self.arm([live.center(hit[0])], 'now', 0, '--double'))
        if not self.until(lambda: self.heading() == self.others[0]):
            raise StepFailed('the double click opened %r' % self.heading())
        self.shot('search-jumped.png')
        self.back('search')

    def restart(self):
        self.open_chat(self.far)
        time.sleep(1)
        self.reopen()
        self.back('restart')

    def to_the_end(self):
        for _ in range(4):
            adopt_walk.command([HERE / 'pointer-drag.sh', self.vm, '1000,500', '--scroll', '-50'], 60)
            time.sleep(0.5)

    def end(self):
        for how in ('row', 'new', 'new-and-a-message'):
            self.open_chat(self.far)
            time.sleep(1)
            if self.box() != HALF:
                self.type_keys(HALF)
            self.to_the_end()
            left, typed = self.place(), self.box()
            self.shot('end-%s-left.png' % how)
            if how == 'row':
                self.open_chat(self.others[0])
            else:
                self.pressed(self.arm([self.plus()], 'now'))
                if how != 'new':
                    self.told('Name one use for an old oar, version %s, in one sentence.' % how)
            time.sleep(2)
            self.pressed(self.arm([self.point(*self.row(self.far))], 'now'))
            time.sleep(4)
            back, box = self.place(), self.box()
            self.shot('end-%s-back.png' % how)
            why = moved(left, back, 200)
            self.records.append({'step': 'end', 'how': how, 'left': left, 'back': back, 'wrong': why, 'typed': typed, 'box': box})
            print('end, left by %s: %s; it shows %r; the box held %r and holds %r' % (how, why or 'the same words', back[:1], typed, box), flush=True)
            if box != typed:
                self.problems.append('end, left by %s: the half-typed text %r is now %r' % (how, typed, box))
            if why:
                self.problems.append('end, left by %s: %s, it shows %r' % (how, why, back[:1]))

    def files(self):
        guest(self.vm, 'cd ~/Desktop && touch Reset.txt && echo "Delivery date: March 14." > Brief.txt')
        self.icons(['Brief.txt'])
        self.open_chat(self.far)
        time.sleep(1)
        self.mouse(self.points['Brief.txt'], live.center(self.nodes('--id', 'input', '--first')[0]), flags=['--as-is'])
        if not self.until(lambda: self.tray() == ['Brief.txt'], 12):
            raise StepFailed('the file is not in the box: %s' % self.tray())
        self.shot('files-before.png')
        self.visit()
        self.back('files', ['Brief.txt'])


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'))
    p.add_argument('--slack', type=int, default=12)
    p.add_argument('--within', type=float, default=300)
    p.add_argument('--dark', action='store_true')
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('the steps are ' + ', '.join(STEPS))
    a.memory, a.press_grace, a.name_answer, a.watch = False, 20, 'click', 40
    walk, ok = PlaceWalk(a), True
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
        walk.make()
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
        walk.shot('stopped-setup.png')
    finally:
        (a.out / 'places.json').write_text(json.dumps(walk.records, indent=2) + '\n')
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
