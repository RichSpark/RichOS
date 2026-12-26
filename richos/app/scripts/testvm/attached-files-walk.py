#!/usr/bin/env python3
"""attached-files-walk.py - files given to Rich in a message: does he read them, and do their cards open the original?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      attached-files-walk.py --out DIR --model opus [--steps send,open,gone,volume,blank,copy] [--dark]

Files are dragged from the Desktop with the real mouse, every card is pressed with the real mouse. The ones on
the volume come in through the "+" button and the system's own chooser.

STEPS (open, gone and copy use the chats that send made)
  send    a text file, a mixed handful (file, folder, picture), one picture, two pictures and a long name, each with a question only
          its content answers, and one file without a word. Every message is photographed light and dark
  open    the text file is changed in its own folder; a click on its card must open that file with the change.
          "Show in Finder" must select it there, a folder's card must show the folder and a picture open from its own place
  copy    "Copy" on a message with files, and on one of files only: no path in it
  volume  an ExFAT volume, where macOS marks every file executable: a text file from it opens; one that starts with #! is
          only shown in the Finder and never run
  blank   a sent picture is filmed from before Send until the answer is over, and looked at after another chat,
          a restart and in both themes: it must never be gone
  gone    the original is deleted: the click must open the saved copy, or the card says that it is gone. The copy is
          deleted too: the card must say so and stop being a button
After send, volume and gone everything on screen is searched for a path and for the app's own block of files.

Evidence in --out: files.json, pictures, the ledger and Claude's own records. Exit 0 only when every step passed.
Added with the nightly 181 walk.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import shlex
import sys
import tempfile
import time

from PIL import Image, ImageDraw, ImageFont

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
drop = load('chat_drop_walk', 'chat-drop-walk.py')
live, conversation, adopt_walk = one.live, one.conversation, one.adopt_walk
StepFailed, ERRORS = one.StepFailed, (*one.ERRORS, drop.rail.StepFailed)
STEPS = ['send', 'open', 'copy', 'volume', 'blank', 'gone']
LONG = 'Quarterly planning notes for the harbor lamp workshop and the spring market, version 7, December 19.txt'
TEXTS = {'Brief.txt': 'Harbor lamps\nDelivery date: March 14\nBudget: 4,250 dollars\n', 'Plan.md': '# Plan\n\n1. Paint the gate\n2. Order 36 hinges\n',
         LONG: 'The spring market opens on April 9 at the old quay.\n', 'Alone.txt': 'Please note: the shop closes at 6 pm on Fridays.\n'}
PICTURES = {'Sky.png': ('LEMON 52', (200, 30, 120)), 'Trees.png': ('MANGO 17', (20, 140, 60))}
SENDS = [  # name, files, words, what the answer must hold
    ('single', ['Brief.txt'], 'What is the delivery date in this file? One short sentence.', ['March 14']),
    ('mixed', ['Plan.md', 'Notes', 'Trees.png'], 'Three questions: how many hinges does the plan order, what is the cat in the notes folder called, and which words are in the picture?',
     ['36', 'Biscuit', 'MANGO']),
    ('picture', ['Sky.png'], 'Which words are in this picture? Just the words.', ['LEMON']),
    ('pictures', ['Sky.png', 'Trees.png'], 'Which numbers are in these two pictures? Just the numbers.', ['52', '17']),
    ('long', [LONG], 'When and where does the spring market open? One short sentence.', ['April 9', 'quay']),
    ('alone', ['Alone.txt'], '', [])]
SELECTED = '''var w = Application("System Events").processes.byName("Finder").windows[0], all = w.entireContents(), files = [];
for (var i = 0; i < all.length; ++i) { try {
  if (all[i].attributes.byName("AXSelected").value() === true) { var f = all[i].attributes.byName("AXFilename").value(); if (f) files.push(f); }
} catch (e) {} }
JSON.stringify({window: w.name(), files: files})'''
PRIVATE = re.compile(r'/Users/|/Volumes/|/private/|attachments/|saved by RichOS|read them where they are|, \d+ bytes\)')


def leaks(texts):
    """Every one of TEXTS that shows a path or the app's own block of files."""
    return sorted({t[:160] for t in texts if PRIVATE.search(t)})


def picture_seen(path, color):
    """How many of the sampled pixels of the conversation in PATH wear COLOR, the picture's own. The sidebar, the message
    box and the Desktop beside the window are left out."""
    im = Image.open(path).convert('RGB')
    return sum(max(abs(a - b) for a, b in zip(im.getpixel((x, y)), color)) < 40 for y in range(160, min(790, im.height), 6) for x in range(560, min(1530, im.width), 6))


def picture_problem(counts, in_view, least=0.9):
    """What is wrong with a picture in COUNTS, [frame, pixels of it] in order, or None. It must come, and from then on be whole in
    every frame. IN_VIEW: whether its card was wholly in view at the end; a chat that scrolled says nothing about blanking."""
    if not in_view:
        return 'NOT TESTED: the picture was not wholly in view at the end, so the frames cannot tell blank from scrolled away'
    first = next((i for i, (_, n) in enumerate(counts) if n > 200), None)
    if first is None:
        return 'the picture was never on screen'
    whole = max(n for _, n in counts[first:])
    gone = [name for name, n in counts[first:] if n < whole * least]
    return 'the picture was not whole in %d frames after it had come, the first is %s' % (len(gone), gone[0]) if gone else None


class AttachedFilesWalk(one.OneAnswerWalk, drop.Walk):
    # --- the files ---------------------------------------------------------------------------------
    def desk(self):
        push = lambda f, to: adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', f, to], 60)  # noqa: E731
        guest(self.vm, 'mkdir -p ~/Desktop/Notes && echo "The shop cat is called Biscuit." > ~/Desktop/Notes/ideas.txt && touch ~/Desktop/Reset.txt')
        with tempfile.TemporaryDirectory() as tmp:
            for name, text in TEXTS.items():
                (Path(tmp) / name).write_text(text)
            for name, (words, color) in PICTURES.items():
                im = Image.new('RGB', (1200, 800), color)
                ImageDraw.Draw(im).text((160, 300), words, fill='white', font=ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 180))
                im.save(Path(tmp) / name)
            for path in sorted(Path(tmp).iterdir()):
                push(path, '/Users/admin/Desktop/')
        self.icons([*TEXTS, *PICTURES, 'Notes'])

    def light(self, dark):
        adopt_walk.command([HERE / 'ax.sh', self.vm, 'tell application "System Events" to tell appearance preferences to set dark mode to %s' % str(dark).lower()], 60)
        time.sleep(3)

    def both(self, name):
        for dark in (not self.a.dark, self.a.dark):  # ends in the theme of the run
            self.light(dark)
            self.shot('%s-%s.png' % (name, 'dark' if dark else 'light'))

    def look(self, name):
        found = leaks(w for n in self.tree() for w in live.words(n))
        self.records.append({'look': name, 'paths_on_screen': found})
        if found:
            self.problems.append('%s: a path is on screen: %s' % (name, found[:3]))

    # --- giving them --------------------------------------------------------------------------------
    def give(self, files, area='composer'):
        x, y = live.center(self.nodes('--id', 'input', '--first')[0])
        self.drag(files, (x, y if area == 'composer' else y - 320))
        if not self.until(lambda: self.tray() == sorted(files), 12):
            self.shot('not-attached.png')
            raise StepFailed('the message box holds %s, not %s' % (self.tray(), files))

    def go(self, text, since):
        """TEXT sent with the files already there; its turn. The app's block of files follows the words."""
        if text:
            self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
        else:
            self.click(self.nodes('--id', 'input', '--first')[0])
        self.key(live.RETURN_KEY)
        mine = lambda r: str(r.get('text') or '').startswith(text) and re.search(r'(Attached|Folders) on this Mac', str(r.get('text')))  # noqa: E731
        turn = self.until(lambda: next((r['turn_id'] for r in self.ledger_rows() if r.get('event') == 'PromptReceived' and r['at'] > since and mine(r)), None), 30)
        if not turn:
            self.shot('not-received.png')
            raise StepFailed('"%s" with its files was never received' % text)
        return turn

    def click(self, node):
        return self.pressed(self.arm([live.center(node)], 'now', 0, '--after', 0.1))

    def card(self, name):
        """The card or picture of NAME that stands lowest in the conversation."""
        found = [n for n in self.nodes('--title', name + ', ', '--contains', '--role', 'AXButton') if n['x'] > 540]
        return max(found, key=lambda n: n['y'], default=None)

    def send_(self):
        self.titles = {}
        for name, files, words, holds in SENDS:
            self.open_new()
            since = self.clock()
            self.give(files, 'composer' if name in ('single', 'picture') else 'conversation')
            self.shot('send-%s-before.png' % name)
            turn = self.go(words, since)
            self.shot('send-%s-sent.png' % name)
            self.wait_idle(self.a.within)
            time.sleep(6)
            self.titles[name] = self.heading()
            rows = self.ledger_rows()
            reply = conversation.turn_record(rows, turn)['reply']
            wrong = [h for h in holds if h.lower() not in reply.lower()]
            cards = [f for f in files if self.card(f)]
            self.both('send-%s' % name)
            self.look('send-' + name)
            self.records.append({'send': name, 'files': files, 'words': words, 'reply': reply, 'missing': wrong, 'cards': cards, 'chat': self.titles[name],
                                 'message': next(r['text'] for r in rows if r.get('event') == 'PromptReceived' and r['turn_id'] == turn)})
            print('send %s: cards for %s; Rich: %r%s' % (name, cards, reply[:200], '; NOT IN IT: %s' % wrong if wrong else ''), flush=True)
            if wrong or not reply.strip() or cards != files:
                self.problems.append('send %s: cards %s, missing in the answer %s' % (name, cards, wrong))

    def reopen(self):
        """As conversation-walk.py's, with what RichOS asks before it quits written down and answered."""
        self.wait_idle(self.a.within)
        pid = guest(self.vm, 'pgrep -xo richos-tauri')
        self.ax('click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first')
        gone = lambda: guest(self.vm, 'kill -0 %s 2>/dev/null && echo alive || true' % pid) != 'alive'  # noqa: E731
        if not self.until(gone, 4) and self.present('Quit and stop the work'):
            self.shot('quit-asked-%d.png' % len(self.records))
            said = [w for n in self.nodes('--value', 'You have ', '--contains') for w in live.words(n)]
            running = guest(self.vm, 'ps -axo ppid,etime,command | grep -E "fsmonitor|shell-snapshots" | grep -v grep | sed -E "s/^(.{40}).*(.{40})$/\\1 ... \\2/" || true')
            self.records.append({'quit': said, 'processes': running.splitlines()})
            print('quit: RichOS asked first: %s' % said, flush=True)
            self.press('Quit and stop the work')
        if not self.until(gone, 45):
            raise StepFailed('RichOS was still running 45 s after Quit')
        relaunch(self.vm)
        self.enter()

    # --- pressing them ------------------------------------------------------------------------------
    def document(self, app):
        try:
            return self.script('tell application "System Events" to tell process "%s" to get value of attribute "AXDocument" of window 1' % app)
        except ERRORS as exc:
            return 'none: ' + str(exc)[-120:]

    def close_app(self, app):
        guest(self.vm, 'killall %s 2>/dev/null || true' % app)
        time.sleep(1)
        self.front()

    def front(self):
        self.script('tell application "RichOS" to activate')
        time.sleep(1)

    def selected(self):
        """What the Finder's front window has selected, as FOLDER/NAME, read off its window: asking the Finder itself
        makes macOS ask for a permission in front of everything."""
        said = json.loads(guest(self.vm, 'osascript -l JavaScript -e ' + shlex.quote(SELECTED), 60))
        return '%s/%s' % (said['window'], ', '.join(said['files']))

    def pressed_card(self, label, name, app, text):
        """One click on the card of NAME: whether APP then shows TEXT, and the path of its document."""
        def look():
            try:
                return [n for n in self.ax('find', '--value', text, '--contains', app=app) if 'x' in n]
            except StepFailed:
                return []
        self.click(self.card(name))
        row = {'press': label, 'file': name, 'shows': bool(self.until(look, 20)), 'document': self.document(app)}
        self.shot(label + '.png')
        self.records.append(row)
        print('%s: %s shows "%s": %s; document %s' % (label, app, text, row['shows'], row['document']), flush=True)
        self.close_app(app)
        return row

    def in_finder(self, label, name):
        """The real pointer over the card, then one real click on its "Show in Finder"."""
        x, y = live.center(self.card(name))
        self.pointer(x, y, 'hover')
        time.sleep(1)
        self.shot(label + '-hover.png')
        self.click(self.nodes('--title', 'Show ' + name + ' in Finder', '--role', 'AXButton')[-1])
        time.sleep(3)
        self.shot(label + '.png')
        got = self.selected()
        self.records.append({'press': label, 'file': name, 'selected': got})
        print('%s: the Finder has selected %s' % (label, got), flush=True)
        self.front()
        return got

    def open(self):
        self.open_chat(self.titles['single'])
        guest(self.vm, 'echo "CHANGED after sending" > ~/Desktop/Brief.txt')
        row = self.pressed_card('open-changed', 'Brief.txt', 'TextEdit', 'CHANGED after sending')
        if not row['shows'] or '/Desktop/Brief.txt' not in row['document']:
            self.problems.append('open: the click did not open the original: %s' % row)
        if not self.in_finder('open-reveal', 'Brief.txt').endswith('Desktop/Brief.txt'):
            self.problems.append('open: Show in Finder did not select the original')
        self.open_chat(self.titles['mixed'])
        self.click(self.card('Notes'))
        time.sleep(3)
        self.shot('open-folder.png')
        got = self.selected()
        print('open: the folder card: the Finder has selected ' + got, flush=True)
        self.records.append({'press': 'open-folder', 'selected': got})
        if got != 'Desktop/Notes':
            self.problems.append('open: the folder card did not show the folder: ' + got)
        self.front()
        self.open_chat(self.titles['picture'])
        self.click(self.card('Sky.png'))
        time.sleep(4)
        self.shot('open-picture.png')
        document = self.document('Preview')
        print('open: the picture: Preview has %s' % document, flush=True)
        self.records.append({'press': 'open-picture', 'document': document})
        if '/Desktop/Sky.png' not in document:
            self.problems.append('open: the picture did not open in Preview from its own folder: ' + document)
        self.close_app('Preview')

    def gone(self):
        self.open_chat(self.titles['single'])
        guest(self.vm, 'rm ~/Desktop/Brief.txt')
        row = self.pressed_card('gone-original', 'Brief.txt', 'TextEdit', 'Harbor lamps')
        says = lambda: self.nodes('--title', 'Brief.txt, No longer on this Mac', '--contains')  # noqa: E731
        if not row['shows'] and not says():
            self.problems.append('gone: with the original deleted neither the copy opened nor did the card say so')
        guest(self.vm, 'find %s -name Brief.txt -delete; rm -f ~/Desktop/Sky.png; find %s -name Sky.png -delete' % ((shlex.quote(self.data),) * 2))
        if not says():
            self.click(self.card('Brief.txt'))
            time.sleep(3)
        said = says()
        self.both('gone-both')
        self.records.append({'gone': 'both', 'said': [(live.words(n), n.get('enabled')) for n in said]})
        print('gone: with the copy deleted too the card says %s' % [(live.words(n), n.get('enabled')) for n in said], flush=True)
        if not said or any(n.get('enabled') for n in said if n.get('role') == 'AXButton'):
            self.problems.append('gone: the card does not say that both are gone, or is still a button')
        self.close_app('TextEdit')
        for name in ('picture', 'pictures'):
            self.open_chat(self.titles[name])
            time.sleep(2)
            self.both('gone-' + name)
        self.look('gone')

    def choose_file(self, path):
        self.ax('click', '--id', 'attach-add', '--first')
        if not self.wait_sheet(True, 15):
            self.shot('no-chooser.png')
            raise StepFailed('"+" opened no chooser')
        self.choose(path, 'chooser')
        if not self.until(lambda: Path(path).name in self.tray(), 12):
            self.shot('not-chosen.png')
            raise StepFailed('%s is not in the message box' % path)

    def volume(self):
        guest(self.vm, 'hdiutil create -quiet -size 20m -fs ExFAT -volname Stick /Users/admin/stick && hdiutil attach -quiet /Users/admin/stick.dmg && '
                       'printf "Invoice for the harbor lamps: 980 dollars\\n" > /Volumes/Stick/Invoice.txt && '
                       'printf "#!/bin/sh\\ntouch /tmp/script-ran\\n" > /Volumes/Stick/Setup.txt', 90)
        print('volume: ' + guest(self.vm, 'ls -l /Volumes/Stick').replace('\n', '; '), flush=True)
        self.front()
        self.open_new()
        since = self.clock()
        self.choose_file('/Volumes/Stick/Invoice.txt')
        self.choose_file('/Volumes/Stick/Setup.txt')
        turn = self.go('What does the invoice come to? Just the amount.', since)
        self.wait_idle(self.a.within)
        time.sleep(5)
        self.both('volume-sent')
        print('volume: Rich: %r' % conversation.turn_record(self.ledger_rows(), turn)['reply'], flush=True)
        row = self.pressed_card('volume-open', 'Invoice.txt', 'TextEdit', 'Invoice for the harbor lamps')
        if not row['shows'] or '/Volumes/Stick/Invoice.txt' not in row['document']:
            self.problems.append('volume: the text file did not open from the volume: %s' % row)
        self.click(self.card('Setup.txt'))
        time.sleep(4)
        self.shot('volume-script.png')
        got, ran = self.selected(), guest(self.vm, 'ls /tmp/script-ran 2>/dev/null || true')
        print('volume: the script: the Finder has selected %s; it ran: %s' % (got, bool(ran)), flush=True)
        self.records.append({'press': 'volume-script', 'selected': got, 'ran': bool(ran)})
        if ran or got != 'Stick/Setup.txt':
            self.problems.append('volume: the script was not only shown in the Finder: %s, ran %s' % (got, ran))
        self.front()
        self.look('volume')

    def blank(self):
        color = PICTURES['Trees.png'][1]
        self.open_new()
        since, words = self.clock(), 'What color is this picture? One word.'
        self.give(['Trees.png'])
        film = self.arm([(5, 5)], 'now', 0, '--no-press', '--after', 40)
        turn = self.go(words, since)
        self.pressed(film)
        self.wait_idle(self.a.within)
        time.sleep(5)
        title = self.heading()
        folder = self.out / self.keep_frames(film, 'blank')
        counts = [(f.name, picture_seen(f, color)) for f in sorted(folder.glob('*.jpg'), key=lambda f: int(f.stem))]
        card, log = self.card('Trees.png'), self.nodes('--subrole', 'AXApplicationLog', '--first')[0]
        in_view = bool(card) and card['y'] >= log['y'] and card['y'] + card['h'] <= log['y'] + log['h']
        why = picture_problem(counts, in_view)
        self.records.append({'blank': counts, 'in_view': in_view, 'wrong': why, 'answer_ended_ms': conversation.turn_record(self.ledger_rows(), turn)['closed_at_ms']})
        print('blank: the picture was on screen in %d of %d frames, up to %d pixels: %s' % (
            sum(n > 200 for _, n in counts), len(counts), max(n for _, n in counts), why or 'whole from its first frame on'), flush=True)
        if why:
            self.problems.append('blank: ' + why)
        for name, there in (('after-another-chat', lambda: (self.open_new(), time.sleep(1), self.open_chat(title), time.sleep(2))),
                            ('after-a-restart', lambda: (self.reopen(), self.open_chat(title), time.sleep(3)))):
            there()
            self.both('blank-' + name)
            seen = [picture_seen(self.out / ('blank-%s-%s.png' % (name, t)), color) for t in ('light', 'dark')]
            print('blank: %s: %s pixels of the picture, light and dark' % (name, seen), flush=True)
            self.records.append({'blank': name, 'pixels': seen})
            if min(seen) < 200:
                self.problems.append('blank: the picture is not there %s: %s' % (name, seen))

    def copy(self):
        for name in ('mixed', 'alone'):
            self.open_chat(self.titles[name])
            button = self.nodes('--title', 'Copy your message', '--role', 'AXButton')[-1]
            guest(self.vm, 'printf nothing | pbcopy')
            self.click(button)
            time.sleep(1)
            got = guest(self.vm, 'pbpaste')
            self.records.append({'copy': name, 'got': got})
            print('copy %s: %r' % (name, got), flush=True)
            if got == 'nothing' or leaks([got]):
                self.problems.append('copy %s: %r' % (name, got))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'))
    p.add_argument('--within', type=float, default=300)
    p.add_argument('--dark', action='store_true')
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('the steps are ' + ', '.join(STEPS))
    a.memory, a.press_grace, a.name_answer, a.watch = False, 20, 'click', 40
    walk, ok = AttachedFilesWalk(a), True
    try:
        walk.setup()
        if walk.present('Not now'):
            walk.press('Not now')
        adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', HERE / 'turn-press.py', walk.tool], 60)
        walk.desk()
        if a.dark:
            walk.dark()
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        for step in steps:
            before = len(walk.problems)
            try:
                (walk.send_ if step == 'send' else getattr(walk, step))()
            except ERRORS as exc:
                walk.problems.append('%s stopped: %s' % (step, str(exc)[-900:]))
                walk.shot('stopped-%s.png' % step)
            print('%s: %s' % (step, 'PASS' if len(walk.problems) == before else 'FAIL'), flush=True)
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
        walk.shot('stopped-setup.png')
    finally:
        (a.out / 'files.json').write_text(json.dumps(walk.records, indent=2) + '\n')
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
