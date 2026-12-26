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
  message  the long chat, far up, with half a message and a file in its box, is left by New chat and a message there: once
           coming back when it is answered, once at once
  beta     the same with the new chat in a second company, Beta (first-message-walk.py adds it), and after RichOS was
           quit and opened again (place and words only across a quit)
  pages    the same after RichFiles and after RichBrief
  race     six times: the first message of a new chat in Acme is sent and a chat of Beta clicked at once, from 0 to 1.2
           seconds after Return, in one command inside the guest. The message must be received once, in Acme; the chat
           of Beta must stay on screen until Acme's answer is over, with its place, its half-typed text and its file
  reply    three times: a long question in a new chat in Acme, another chat of Beta clicked at once and a sum typed and
           sent there while Acme's answer runs: each must be received once and answered in its own chat
Leaving the long chat at its end for the first time, while the walk makes the other chats, is judged the same way.

The place is the words at the upper edge of the conversation and where they stand: after coming back the same words must
stand within --slack (12) pixels of there, and the box must hold the same text; the new chat's box too.
Nothing is written in the long chat meanwhile. With --release, draft changes are recorded only.
Send receipts, the selected conversation and the reading position still count.

Evidence in --out: places.json, a picture before and after each step, the ledger and Claude's own records. Exit 0 only
when every step passed. Added with the nightly 181 walk.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import shlex
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
import walk_receipts  # noqa: E402
from relaunch import guest, quit_app  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


first = load('first_message_walk', 'first-message-walk.py')
one, drop, first_send = first.one, first.drop, first.first_send
live, conversation, adopt_walk = one.live, one.conversation, one.adopt_walk
StepFailed, ERRORS = one.StepFailed, (*one.ERRORS, drop.rail.StepFailed, StopIteration)
STEPS = ['chats', 'search', 'restart', 'files', 'end', 'message', 'beta', 'pages', 'race', 'reply']
HALF, NEW = 'Half a thought about the harbor lamps', 'A new chat begun and left'
HALF_BETA = 'Half a thought about the packing list'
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


class PlaceWalk(first.FirstMessageWalk):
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
        self.lift(end)
        self.type_keys(HALF)
        self.before = self.place()
        if not self.before or moved(end, self.before, 5000) is None or any('part 1' in w for w, _ in self.before):
            raise StepFailed('the long chat stands at its end or at its top, not far up between them: %s' % self.before)
        self.shot('before.png')
        print('place: %s; box: %r; chats: %r, %r' % (self.before[0], self.box(), self.far, self.others), flush=True)

    def lift(self, end):
        for _ in range(12):  # far up, and neither at the end nor at the very top
            adopt_walk.command([HERE / 'pointer-drag.sh', self.vm, '1000,500', '--scroll', '10'], 60)
            time.sleep(0.7)
            up = self.place()
            if up and moved(end, up, 5000) and not any('part 1' in w for w, _ in up):
                break
        time.sleep(1)
        return self.place()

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
        if self.a.release:
            if row['moved']:
                self.problems.append('%s: the place is lost: %s' % (name, row['moved']))
            return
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
            if not self.a.release and box != typed:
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

    # --- a message in a new chat, and the chat that was left ------------------------------------------
    def new_in(self, company):
        """New chat beside COMPANY pressed with the real mouse, its box emptied by hand."""
        self.pressed(self.arm([self.point('--title', 'New chat in ' + company)], 'now'))
        if not self.until(self.new_open):
            raise StepFailed('no new chat in %s: %r is open' % (company, self.heading()))
        if self.box():
            # A forced Unicode 'a' can type a letter instead of invoking Select All.
            guest(self.vm, '{0}0 --cmd >/dev/null && {0}51 --char 08 >/dev/null'.format(first.HID))
        if not self.until(lambda: self.box() == ''):
            raise StepFailed('the new chat in %s did not show an empty message box' % company)

    def got(self, text, since):
        """The company and the chat TEXT was received in, each time it was received."""
        rows = self.ledger_rows()
        homes = {r.get('thread_id'): r.get('entity_id') for r in rows if r.get('event') == 'ThreadCreated'}
        return [(homes.get(r.get('thread_id')), r.get('thread_id'), r['turn_id']) for r in rows if r.get('event') == 'PromptReceived' and r['at'] >= since and r.get('text') == text]

    def judged_view(self, name, want, **more):
        """What is on screen now beside WANT: the chat's name, its place, its box and its files."""
        now = {'chat': self.heading(), 'place': self.place(), 'box': self.box(), 'files': self.tray()}
        self.shot(name + '.png')
        checked = ('chat',) if self.a.release else ('chat', 'box', 'files')
        wrong = [k + ' %r' % now[k] for k in checked if k in want and now[k] != want[k]]
        if (why := moved(want['place'], now['place'], self.a.slack)):
            wrong.append('the place: ' + why)
        self.records.append({'step': name, 'want': want, 'now': now, 'wrong': wrong, **more})
        print('%s: %s %s' % (name, '; '.join(wrong) or 'checked values match', json.dumps(more) if more else ''), flush=True)
        self.problems += ['%s: %s' % (name, w) for w in wrong]

    def view(self, title, text, file):
        """The chat TITLE put far up with half a message and a file in its box, for the steps that follow."""
        self.open_chat(title)
        time.sleep(1)
        self.to_the_end()
        self.lift(self.place())
        if self.box() != text:
            self.type_keys(text)
        if self.tray() != [file]:
            guest(self.vm, 'cd ~/Desktop && touch Reset.txt && echo "Delivery date: March 14." > Brief.txt && echo "# Plan" > Plan.md')
            self.icons(['Brief.txt', 'Plan.md'])
            self.mouse(self.points[file], live.center(self.nodes('--id', 'input', '--first')[0]), flags=['--as-is'])
            if not self.until(lambda: self.tray() == [file], 12):
                raise StepFailed('the file is not in the box: %s' % self.tray())
        time.sleep(1)
        want = {'chat': title, 'place': self.place(), 'box': self.box(), 'files': self.tray()}
        if not want['place'] or (not self.a.release and want['box'] != text):
            raise StepFailed('not ready: %s' % want)
        return want

    def return_to(self, title):
        self.pressed(self.arm([self.point(*self.row(title))], 'now'))
        if not self.until(lambda: self.heading() == title):
            raise StepFailed('The requested chat did not open: %s' % title)
        time.sleep(3)

    def message(self, companies=('Acme',), prefix='message'):
        acme = next(r['entity_id'] for r in self.ledger_rows() if r.get('event') == 'ThreadCreated')
        want = self.view(self.far, HALF, 'Brief.txt')
        self.shot(prefix + '-left.png')
        for company in companies:
            for how in ('answered', 'at-once'):
                self.return_to(self.far)
                self.new_in(company)
                text, sent = self.sum(), self.clock()
                self.keys(text)
                if how == 'answered':
                    self.received(text, sent)
                    self.wait_idle(self.a.within)
                    time.sleep(2)
                self.return_to(self.far)
                self.wait_idle(self.a.within)
                self.received(text, sent)
                got = self.got(text, sent)
                if not walk_receipts.first_prompt(self.ledger_rows(), got, self.beta if company == 'Beta' else acme, sent):
                    self.problems.append('%s %s: wrong first receipt: %s' % (company, how, got))
                self.judged_view('%s-%s-%s' % (prefix, company, how), want, sent_to=[g[0] for g in got])
        return want

    def with_beta(self):
        if not hasattr(self, 'beta'):
            self.second_company()

    def beta_(self):
        self.with_beta()
        want = self.message(('Beta',), 'beta')
        self.reopen()
        if self.until(self.question_up, 5):  # a click beside the question only closes it, so the chat's row needs a second one
            self.shot('beta-restart-question.png')
            self.pressed(self.arm([self.point(*self.row(self.far))], 'now'))
            time.sleep(1)
            print('beta: the company question was open; after a click on the row %r is open' % self.heading(), flush=True)
        self.return_to(self.far)
        self.judged_view('beta-restart', {k: v for k, v in want.items() if k != 'files'})

    def pages(self):
        want = self.view(self.far, HALF, 'Brief.txt')
        for page in ('nr-richfiles', 'nr-brief'):
            self.click_id(page)
            time.sleep(6)
            self.shot('pages-%s.png' % page)
            if self.heading() == self.far and self.nodes('--id', 'input'):
                raise StepFailed(page + ' did not open')
            self.click_id('nr-chats')
            time.sleep(3)
            if self.heading() != self.far:
                print('pages: Chats opened %r' % self.heading(), flush=True)
                self.return_to(self.far)
            self.judged_view('pages-' + page, want)

    def beta_chat(self, about, count):
        self.new_in('Beta')
        for n in range(count):
            turn = self.told(self.long(about) if count > 1 else about)
            self.beta_target = conversation.thread_of(self.ledger_rows(), turn)
        end, title = time.monotonic() + 20, None  # RichOS names it after the first answer
        while (now := self.heading()) != title or now in (about, 'New chat'):
            if time.monotonic() > end:
                break
            title = now
            time.sleep(3)
        return now

    def visible_row(self, title):
        areas = self.nodes('--id', 'rail-nav')
        rows = self.nodes(*self.row(title))
        if len(areas) != 1 or len(rows) != 1 or not walk_receipts.inside(rows[0], areas[0]):
            raise StepFailed('NOT TESTED: expected one fully visible row in the chat list for %r' % title)
        return live.center(rows[0])

    def leave_at_once(self, text, to, delay, more=''):
        """TEXT typed, sent and the row at TO clicked DELAY seconds after Return, in one guest command; pictures are kept in the guest."""
        self.number += 1
        out = '/Users/admin/press-%03d' % self.number
        said = guest(self.vm, 'osascript -e %s; %s; %s36 --char 0d >/dev/null; /usr/bin/python3 -B %s %s %d,%d --on now --delay %s%s' % (
            shlex.quote(first_send.keystrokes(text)), first.NOW, first.HID, self.tool, shlex.quote(self.ledger), *to, delay, more or ' --frames %s.frames --after 2' % out), 120)
        sent = next(int(s) for s in said.splitlines() if s.strip().isdigit())
        press = next(json.loads(s) for s in said.splitlines() if '"down_ms"' in s)
        return out, sent, press['down_ms'] - sent

    def race(self):
        self.with_beta()
        long_one = self.beta_chat('how a packing list is written', 3)
        want = self.view(long_one, HALF_BETA, 'Plan.md')
        acme = next(r['entity_id'] for r in self.ledger_rows() if r.get('event') == 'ThreadCreated')
        for n, delay in enumerate((0, 0, 0.1, 0.3, 0.6, 1.2), 1):
            name = 'race-%d' % n
            self.return_to(long_one)
            self.new_in(self.a.company)
            text, began = self.sum(), self.clock()
            out, sent, after = self.leave_at_once(text, self.visible_row(long_one), delay)
            problems = len(self.problems)
            self.judged_view(name + '-at-once', want, clicked_ms_after_return=after)
            self.received(text, began)
            self.wait_idle(self.a.within)
            time.sleep(4)
            got = self.got(text, began)
            self.judged_view(name + '-answered', want, received_in=[g[0] for g in got])
            if not walk_receipts.first_prompt(self.ledger_rows(), got, acme, began):
                self.problems.append('%s: "%s" was received in %s' % (name, text, got))
            elif conversation.turn_record(self.ledger_rows(), got[0][2])['reply'].strip() != str(2 * self.asked):
                self.problems.append('%s: "%s" was not answered' % (name, text))
            if len(self.problems) > problems:
                print('%s: pictures: %s' % (name, self.keep_frames(out, name)), flush=True)

    def reply(self):
        self.with_beta()
        short = self.beta_chat('Name one use for a brass hook, in one sentence.', 1)
        acme = next(r['entity_id'] for r in self.ledger_rows() if r.get('event') == 'ThreadCreated')
        for n, pause in enumerate((1.0, 0.5, 0.3), 1):
            name = 'reply-%d' % n
            self.new_in(self.a.company)
            question, text, began = self.long('how a brass hook is polished'), self.sum(), self.clock()
            _, sent, after = self.leave_at_once(question, self.visible_row(short), 0, ' ; sleep %s; osascript -e %s; %s36 --char 0d >/dev/null' % (
                pause, shlex.quote(first_send.keystrokes(text)), first.HID))
            self.shot(name + '-sent.png')
            self.records.append({'step': name + '-sent', 'question': question, 'sum': text,
                                 'return_ms': sent, 'clicked_ms_after_return': after,
                                 'chat': self.heading(), 'box': self.box(), 'expected_thread': self.beta_target})
            for words in (question, text):
                self.received(words, began)
            self.wait_idle(self.a.within)
            time.sleep(4)
            rows, asked, said = self.ledger_rows(), self.got(question, began), self.got(text, began)
            if not walk_receipts.first_prompt(rows, asked, acme, began) or len(said) != 1 or not self.beta_target or said[0][:2] != (self.beta, self.beta_target):
                raise StepFailed('%s: expected a new Acme chat and the selected Beta chat %s, got %s and %s' %
                                 (name, self.beta_target, asked, said))
            logs = self.nodes('--subrole', 'AXApplicationLog')
            answers = self.nodes('--role', 'AXStaticText', '--value', str(2 * self.asked))
            visible = len(logs) == 1 and any(walk_receipts.inside(m, logs[0]) for m in answers)
            row = {'step': name, 'clicked_ms_after_return': after, 'question_in': [g[0] for g in asked], 'sum_in': [g[0] for g in said], 'chat': self.heading(), 'box': self.box(),
                   'sum_answer': conversation.turn_record(rows, said[0][2])['reply'], 'question_answer': conversation.turn_record(rows, asked[0][2])['reply'][:80],
                   'question_still_running': walk_receipts.overlapping(rows, asked[0][2], said[0][2]),
                   'own_chats': len(asked) == len(said) == 1 and asked[0][1] != said[0][1], 'sum_on_screen': visible}
            self.shot(name + '-answered.png')
            self.records.append(row)
            print('%s: %s' % (name, json.dumps(row)), flush=True)
            if row['question_in'] != [acme] or row['sum_in'] != [self.beta] or row['chat'] != short or row['box'] or not row['own_chats'] or not row['sum_on_screen'] \
                    or row['sum_answer'].strip() != str(2 * self.asked) or not row['question_answer'] or not row['question_still_running'] \
                    or conversation.turn_record(rows, said[0][2])['state'] != 'completed':
                self.problems.append('%s: %s' % (name, row))
            if not row['question_still_running']:
                print('%s: NOT TESTED: the answer in Acme was over before the sum was received' % name, flush=True)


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
    p.add_argument('--release', action='store_true', help='record unsent draft changes without judging them')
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
                getattr(walk, 'beta_' if step == 'beta' else step)()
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
        if 'reply' in steps or 'race' in steps:
            try:
                adopt_walk.command([HERE / 'guest.sh', a.vm, '--pull', walk.data + '/intake.jsonl', a.out / 'intake.jsonl'], 60)
            except ERRORS as exc:
                walk.problems.append('No durable intake evidence: ' + str(exc)[-300:])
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
