#!/usr/bin/env python3
"""marks-walk.py - does Rich point at the right thing: on a picture he was sent, and at a setting of RichOS?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      marks-walk.py --out DIR --model opus [--steps two,one,narrow,show]

  two   a page of a contract with one question about two things in it. Both must be marked
  one   the same page with a question about one passage
  narrow  a question whose answer is a sentence over two lines. Its marks are photographed at the full width,
          with the side panel open and after it is closed again
  show  four questions about RichOS's own settings. Show me is pressed once for each

Every end is photographed light and dark, a picture for a person to read: the eye beside its mark in free
space, the words of the mark readable and the whole sentence under one line per row, at every width, the
answer in view, the note over no row. The walk itself fails when an
answer never comes, a mark was asked for and not drawn, Rich pointed at less than the whole sentence, the offer to capture a next step stands under the
document or one press on Show me did not bring the control into view.
Evidence in --out: marks.json, pictures, the ledger and Claude's own records.
"""
import argparse
from collections import Counter
import importlib.util
import json
from pathlib import Path
import shlex
import sys
import tempfile
import time

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
from relaunch import guest, quit_app  # noqa: E402

_spec = importlib.util.spec_from_file_location('attached_files_walk', HERE / 'attached-files-walk.py')
files = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(files)
StepFailed, ERRORS = files.StepFailed, files.ERRORS
STEPS = ['two', 'one', 'narrow', 'show']
PAGE = [('1. Services', ['Harbor Print will design and print the Acme spring catalog, 48 pages, in a run of 5,000 copies.']),
        ('2. Fees', ['Acme will pay a fixed fee of $18,400, invoiced in two equal installments: one on signing and one on', 'delivery.']),
        ('3. Payment terms', ['Each invoice is due within 30 days of its date. An invoice not paid within 30 days bears interest at 1.5% per',
                              'month on the unpaid amount.']),
        ('4. Delivery', ['Harbor Print will deliver all copies to the Acme warehouse no later than March 12, 2027. For each full week',
                         'of delay the fee is reduced by 2%.']),
        ('5. Changes', ['Changes requested after proof approval are billed at $95 per hour and may move the delivery date.']),
        ('6. Termination', ["Either party may end this agreement with 14 days' written notice. Work completed up to the end date is paid",
                            'in full.'])]
SHOW = [('sound', 'Where do I turn off the sound RichOS plays when it starts?', 'Play its sound'),
        ('accounts', 'Where do I add another Claude account?', 'Claude accounts'),
        ('phone', 'Where do I see which phone is paired with RichConnect?', 'Use Rich from your phone'),
        ('theme', 'Where do I switch RichOS to dark mode?', 'Theme')]


def contract(path):
    """The page as a screenshot of a Mac with a Retina display has it: 2880 x 1900, the words about 32 pixels high."""
    im = Image.new('RGB', (2880, 1900), 'white')
    pen = ImageDraw.Draw(im)
    font = lambda name, size: ImageFont.truetype('/System/Library/Fonts/' + name, size)  # noqa: E731
    head, body, button = font('Supplemental/Arial Bold.ttf', 32), font('Supplemental/Georgia.ttf', 32), font('Supplemental/Arial Bold.ttf', 28)
    right = 2360
    for words in ('Accept and sign', 'Request changes', 'Download PDF', 'Print'):
        width = pen.textlength(words, font=button)
        go = words == 'Accept and sign'
        pen.rounded_rectangle((right - width - 56, 50, right, 122), 8, fill='#0a7030' if go else '#f1f1f1', outline='#777777', width=2)
        pen.text((right - width - 28, 68), words, font=button, fill='white' if go else '#111111')
        right -= width + 76
    pen.line((520, 146, 2360, 146), fill='#cccccc', width=2)
    pen.text((520, 180), 'Services agreement: Acme and Harbor Print (sample)', font=font('Supplemental/Arial Bold.ttf', 46), fill='#111111')
    y = 290
    for title, lines in PAGE:
        pen.text((520, y), title, font=head, fill='#111111')
        y += 54
        for line in lines:
            pen.text((520, y), line, font=body, fill='#111111')
            y += 56
        y += 34
    im.save(path)


class MarksWalk(files.AttachedFilesWalk):
    def desk(self):
        guest(self.vm, 'touch ~/Desktop/Reset.txt')  # icons() and drag() start from it
        with tempfile.TemporaryDirectory() as tmp:
            page = Path(tmp) / 'Contract.png'
            contract(page)
            files.adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', page, '/Users/admin/Desktop/'], 60)
        self.icons(['Contract.png'])

    def pointed(self):
        """The words Rich asked to have marked, out of Claude's own records."""
        call = '"name":"mcp__richos_status__mark_capture","input":[{]"line":"[^"]*"'
        said = guest(self.vm, 'grep -rhoE %s %s || true' % (shlex.quote(call), shlex.quote(self.home + '/.claude/projects')))
        return Counter(json.loads('"' + row.split('"line":"', 1)[1]) for row in said.splitlines())

    def asked(self, name, words, want):
        self.open_new()
        since, before = self.clock(), self.pointed()
        self.give(['Contract.png'])
        turn = self.go(words, since)
        self.wait_idle(self.a.within)
        time.sleep(8)  # the picture is read again on this Mac and the eye arrives
        reply = files.conversation.turn_record(self.ledger_rows(), turn)['reply']
        marks = len(self.nodes('--title', 'Look at it', '--role', 'AXButton'))
        offer = bool(self.nodes('--title', 'Capture the next step', '--contains', '--role', 'AXButton'))
        self.both(name)
        lines = sorted(self.pointed() - before)
        self.records.append({'asked': words, 'reply': reply, 'marks': marks, 'lines': lines, 'offer': offer})
        print('%s: %d marks, the next step offered: %s; pointed at %s; Rich: %r' % (name, marks, offer, lines, reply[:300]), flush=True)
        if marks < want or offer or not reply.strip():
            self.problems.append('%s: %d of %d marks, next step offered: %s' % (name, marks, want, offer))
        return lines

    def two(self):
        self.asked('two', 'Where does it say what happens if we pay late, and where is the button to download it?', 2)

    def one(self):
        self.asked('one', 'Where does it say when they have to deliver?', 1)

    def narrow(self):
        lines = self.asked('narrow', 'Where does it say what happens if we pay late?', 1)
        if not any(line.startswith('An invoice not paid') and line.rstrip('.').endswith('unpaid amount') for line in lines):
            self.problems.append('narrow: Rich pointed at %s, not at the whole sentence' % lines)
        for name in ('narrow-panel', 'narrow-closed'):
            self.click(self.nodes('--id', 'out-top', '--first')[0])
            time.sleep(3)
            self.both(name)

    def show(self):
        for name, words, control in SHOW:
            self.open_new()
            self.type_into(words, '--role', 'AXTextArea', '--title', 'Message to Rich')
            self.key(files.live.RETURN_KEY)
            time.sleep(3)
            self.wait_idle(self.a.within)
            press = self.until(lambda: next(iter(self.nodes('--title', 'Show me', '--role', 'AXButton', '--first')), None), 20)
            if not press:
                self.shot('show-%s-no-button.png' % name)
                self.problems.append('show %s: no Show me button' % name)
                continue
            self.click(press)
            time.sleep(4)
            self.both('show-' + name)
            second = self.nodes('--title', 'Take me there', '--role', 'AXButton')
            there = self.nodes('--title', 'Got it', '--role', 'AXButton')
            self.records.append({'show': control, 'second_press': bool(second), 'shown': bool(there)})
            print('show %s: shown at the first press: %s' % (name, bool(there) and not second), flush=True)
            if second or not there:
                self.problems.append('show %s: one press did not show it' % name)
            self.key(53)
            time.sleep(1)
            self.key(53)
            time.sleep(1)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'))
    p.add_argument('--within', type=float, default=300)
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('the steps are ' + ', '.join(STEPS))
    a.memory, a.press_grace, a.name_answer, a.watch, a.dark = False, 20, 'click', 40, False
    walk = MarksWalk(a)
    try:
        walk.setup()
        if walk.present('Not now'):
            walk.press('Not now')
        files.adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', HERE / 'turn-press.py', walk.tool], 60)
        walk.desk()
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
        walk.shot('stopped-setup.png')
    finally:
        (a.out / 'marks.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        walk.pull()
        try:
            quit_app(a.vm)
            print('RichOS quit: %s' % (guest(a.vm, 'pgrep -xl richos-tauri || true').strip() or 'no richos-tauri left'), flush=True)
        except ERRORS as exc:
            walk.problems.append('RichOS could not be quit: ' + str(exc)[-300:])
    for why in walk.problems:
        print('PROBLEM ' + why, flush=True)
    return 1 if walk.problems else 0


if __name__ == '__main__':
    sys.exit(main())
