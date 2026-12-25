#!/usr/bin/env python3
"""live-press-walk.py - is a click lost when the screen updates under it, on the real app?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone (it passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      live-press-walk.py --out DIR --model opus [--steps new-plain,new-pinned,...] [--dark]

Every press is ONE click of the real mouse, made by turn-press.py inside the guest at a chosen
moment of Rich's answer: as a message is received (the chat's row turns to "Working"), while the
text arrives, or as the answer ends and up to about a second later. It is never repeated. A press
that did nothing is counted, pictured (turn-press.py's own frames are kept) and named at the end,
and the walk fails; the walk then goes on by the accessibility press, so one lost click never
hides the next.

STEPS
  new-plain      --clicks (10) clicks on "New chat" beside the company. Each must show one empty
                 new chat, and the next message must be the first of a chat of its own
  new-pinned     the same with a pinned chat above, which is the one that is working
  new-technical  the same in Technical view, where a working chat's row grows a line
  others         one click each, three times, on: another chat in the list, a chat's actions, Output, a
                 file's actions in it, Settings, Add another Claude account and its Cancel, a call under
                 "Your calls" in RichBrief and Keep chat alive with the context meter on
  hold           while an answer arrives the button is held: over text (a selection), on the
                 conversation's scrollbar and on the sidebar's divider. The answer must go on, on
                 screen, while the button is down
  companies      a RichBrief finding is open in a chat of the first company: a chat of the second
                 shows nothing of it, and it is still the first one's when he comes back
  marks          how long after the message was received, and after the answer ended, the row in the
                 sidebar shows it (pictures of the sidebar, on the guest's clock): run it on the
                 build before as well
  fresh          --starts (5) fresh starts of the app: Command-K, Escape, one click on Settings

`others` and `companies` need a second company with recorded calls: a small fictional one is written
into the guest while the app is quit (richbrief-year.py's own load), with one finding for the
first company in the app's own meeting-checks.json. No model is asked to make either.

Evidence in --out: presses.json (every press with its moment, what was expected and what came), a
picture after each press, the ledger and Claude's own records. Exit 0 only when no press was lost,
none acted twice and every other check passed. Added with the nightly 178 walk.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / 'qa' / 'lib'))
import app_model  # noqa: E402
import qaimg  # noqa: E402
from relaunch import guest, quit_app, relaunch  # noqa: E402

RETURN_KEY = '36'
ESCAPE_KEY = '53'
STEPS = ['new-plain', 'new-pinned', 'new-technical', 'others', 'hold', 'companies', 'marks', 'fresh']
SECOND = ('harborview', 'Harborview Lamps')
FINDING = 'The decision and your draft use different dates.'
FINDING_WORDS = 'We agreed on March 14 for the shelf delivery.'
CALL = 'Lamp shades review'
# When the button goes down: (the ledger's row, seconds after it). The end of an answer changes the
# screen several times within about a second (the row, the title, the files), its start at once.
MOMENTS = [('completed', 0.0), ('prompt', 0.0), ('completed', 1.0), ('prompt', 0.1), ('completed', 0.3),
           ('prompt', 0.3), ('completed', 0.05), ('prompt', 0.6), ('completed', 0.7), ('prompt', 0.03)]


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


conversation = load('conversation_walk', 'conversation-walk.py')
year = load('richbrief_year', 'richbrief-year.py')
adopt_walk = conversation.adopt_walk
StepFailed = conversation.StepFailed
ERRORS = (StepFailed, RuntimeError, ValueError, KeyError, TypeError, IndexError, subprocess.TimeoutExpired,
          subprocess.CalledProcessError)


def placed(node):
    """A real element with a place on the screen; one drawn a moment ago can answer without."""
    return not node.get('meta') and all(isinstance(node.get(k), (int, float)) for k in 'xywh')


def center(node):
    return round(node['x'] + node['w'] / 2), round(node['y'] + node['h'] / 2)


def words(node):
    return [w for w in (node.get('title'), node.get('desc'), node.get('value')) if isinstance(w, str) and w not in ('', 'null', 'undefined')]


def drafts(nodes):
    """How many "New chat" rows the sidebar shows: the row of a chat without a message."""
    return sum(n.get('role') == 'AXButton' and (n.get('title') or n.get('desc') or '') == 'New chat' for n in nodes)


def first_of_its_thread(rows, turn):
    """Whether TURN's message is the first in its conversation, and that conversation."""
    thread = conversation.thread_of(rows, turn)
    first = next((r.get('turn_id') for r in rows if r.get('event') == 'PromptReceived' and r.get('thread_id') == thread), None)
    return thread is not None and first == turn, thread


def big_changes(folder, least=100):
    """When the right third of a chat's row, where its mark is, changed: the names (guest ms) of the
    pictures in FOLDER that differ from the one before in LEAST pixels or more. The mark's own
    movement changes up to about 40. A picture is taken within about 0.1 s of its name."""
    times, before = [], None
    for path in sorted(Path(folder).glob('*.png'), key=lambda f: int(f.stem)):
        try:
            now = qaimg.load(str(path))
        except qaimg.ImageError:
            continue
        if before and (before.w, before.h) == (now.w, now.h):
            moved = sum(max(abs(a - b) for a, b in zip(now.at(x, y), before.at(x, y))) > 25
                        for y in range(now.h) for x in range(now.w * 2 // 3, now.w))
            if moved >= least:
                times.append(int(path.stem))
        before = now
    return times


def small_year(folder, now):
    """A fictional second company with three recorded calls, in the shape richbrief-year.py loads."""
    base = Path(folder) / 'companies' / SECOND[0]
    base.mkdir(parents=True)
    (base / 'company.yaml').write_text('id: %s\nname: %s\nrole: owner\nstatus: active\n' % SECOND)
    for n, title in enumerate((CALL, 'Window display plan', 'Packing list check')):
        start = (now - (n + 1) * 86400) * 1000
        day = time.strftime('%Y-%m-%d', time.gmtime(start / 1000))
        d = base / 'evidence' / 'meetings' / ('%s_1000_%s' % (day, title.lower().replace(' ', '-')))
        d.mkdir(parents=True)
        (d / 'meeting.json').write_text(json.dumps({
            'title': title, 'eventId': None, 'dateLine': time.strftime('%d %B %Y', time.gmtime(start / 1000)),
            'startedAt': start, 'endedAt': start + 1500000, 'stoppedEarly': False, 'manual': False,
            'entity': SECOND[0], 'thread': None, 'warnings': []}))
        (d / 'transcript.md').write_text('# %s\n\n**[00:01] Near:** We keep the green shade.\n' % title)
        (d / 'brief.md').write_text('# %s\n\n## Decisions\n\n- Keep the green shade.\n\n## Your actions\n\n- None.\n' % title)
    return folder


def finding_book(entity, thread, path, text):
    """The app's own meeting-checks.json with one unread finding about a draft of this company."""
    old = 'March 3'
    row = {'id': hashlib.sha256(b'live-press-finding').hexdigest(), 'entity': entity, 'thread': thread,
           'target': {'Draft': {'path': path, 'revision': hashlib.sha256(text.encode()).hexdigest(), 'topic': 'delivery date',
                                'dir': '/nonexistent/recording',
                                'budget': {'count': 1, 'last': None, 'context': None, 'pending': [], 'ready': False,
                                           'consumed': 0, 'busy': False, 'closed': True}}},
           'status': 'Finding ready.', 'armed': False,
           'finding': {'old': old, 'new': 'March 14', 'count': 1, 'offsets': [text.index(old)], 'summary': FINDING,
                       'evidence': {'at': 1000, 'words': FINDING_WORDS, 'source': 'brief-live fixture 1 00:01'}},
           'revealed': False, 'dismissed': False, 'notified': True, 'saved': None}
    return {'rows': {row['id']: row}}


class LivePressWalk(conversation.ConversationWalk):
    def __init__(self, a):
        adopt_walk.Walk.__init__(self, a)
        self.company = self.home + '/' + a.company
        self.presses, self.problems, self.records, self.number = [], [], [], 0
        self.tool = '/Users/admin/turn-press.py'
        self.ledger = self.data + '/conversation-ledger.jsonl'
        self.began_ms = None

    # --- reading the screen -----------------------------------------------------------------------
    def nodes(self, *args):
        """What AX finds; [] when it is not there."""
        try:
            return [n for n in self.ax('find', *args) if placed(n)]
        except StepFailed as exc:
            if adopt_walk.axwait.not_yet(exc, 'find'):
                return []
            raise

    def tree(self):
        for attempt in range(4):
            try:
                return [n for n in self.ax('tree', timeout=60) if placed(n)]
            except StepFailed:
                if attempt == 3:
                    raise
                time.sleep(1)

    def point(self, *args, seconds=20):
        end = time.monotonic() + seconds
        while True:
            found = self.nodes(*args, '--first')
            if found:
                return center(found[0])
            if time.monotonic() > end:
                raise StepFailed('nothing on screen to press: ' + ' '.join(args))
            time.sleep(0.5)

    def until(self, test, seconds=6):
        """TEST's first true answer, or its last."""
        end = time.monotonic() + seconds
        while True:
            got = test()
            if got or time.monotonic() > end:
                return got
            time.sleep(0.3)

    def heading(self):
        """The chat's name in the conversation's header ("New chat" for one without a message)."""
        said = sorted((n['x'], str(n['value'])) for n in self.nodes('--role', 'AXStaticText')
                      if 104 < n['y'] < 156 and n['x'] > 540 and n.get('value') not in (None, '', '/'))
        return said[1][1] if len(said) > 1 else ''

    def key(self, code):
        adopt_walk.command([HERE / 'ax.sh', self.vm, '--key', code], 60)

    # --- one press --------------------------------------------------------------------------------
    def send(self, text):
        self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
        self.key(RETURN_KEY)
        return text

    def arm(self, points, on, delay=0.0, *extra):
        """turn-press.py started in the guest; it prints when it waits. The answer is read by pressed()."""
        self.number += 1
        out = '/Users/admin/press-%03d' % self.number
        cmd = ['/usr/bin/python3', '-B', self.tool, self.ledger, *['%d,%d' % p for p in points], '--on', on, '--delay', str(delay),
               '--frames', out + '.frames', '--timeout', str(self.a.within), *map(str, extra)]
        guest(self.vm, 'nohup %s > %s.json 2> %s.err < /dev/null &' % (shlex.join(cmd), out, out))
        for _ in range(20):
            if 'armed_ms' in guest(self.vm, 'cat %s.json %s.err 2>/dev/null || true' % (out, out)):
                return out
            time.sleep(0.2)
        raise StepFailed('turn-press.py did not start: ' + guest(self.vm, 'cat %s.err || true' % out))

    def pressed(self, out):
        end = time.monotonic() + self.a.within + 20
        while time.monotonic() < end:
            text = guest(self.vm, 'cat %s.json; cat %s.err >&2; pgrep -f %s.frames >/dev/null && echo running || true'
                         % (out, out, out))
            row = next((json.loads(s) for s in text.splitlines() if '"down_ms"' in s), None)
            if row:
                return row
            if 'running' not in text:
                raise StepFailed('nothing was pressed: ' + guest(self.vm, 'cat %s.err || true' % out))
            time.sleep(0.5)
        raise StepFailed('turn-press.py did not end')

    def keep_frames(self, out, name):
        target = self.out / 'frames' / name
        target.parent.mkdir(exist_ok=True)
        subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', out + '.frames', str(target)], capture_output=True, timeout=300)
        return 'frames/' + name

    def judged(self, out, label, moment, test, wrong=None, keep=False):
        """The press read back and judged: TEST() is what must be on screen after one press; WRONG() is
        what two presses, or another one, would leave."""
        row = {'label': label, 'moment': moment, **self.pressed(out)}
        row['acted'] = bool(self.until(test))
        row['wrong'] = wrong() if wrong else None
        name = '%03d-%s' % (self.number, label.replace(' ', '-').lower())
        try:
            self.shot(name + '.png')
            row['shot'] = name + '.png'
        except (StepFailed, subprocess.TimeoutExpired) as exc:
            row['shot'] = 'failed: ' + str(exc)[-200:]
        if keep or not row['acted'] or row['wrong']:
            row['frames_kept'] = self.keep_frames(out, name)
        if not row['acted'] or row['wrong']:
            self.problems.append('%s %s: %s' % (name, moment, row['wrong'] or 'THE CLICK DID NOTHING'))
        guest(self.vm, 'rm -rf %s.frames' % out)
        self.presses.append(row)
        (self.out / 'presses.json').write_text(json.dumps(self.presses, indent=2) + '\n')
        print('press %03d %-28s %-16s %s  held %d ms, %d ledger rows under it' % (
            self.number, label, '%s+%.2f' % tuple(moment), 'once' if row['acted'] and not row['wrong'] else
            'LOST' if not row['acted'] else 'WRONG: ' + row['wrong'], row['up_ms'] - row['down_ms'], len(row['rows_during'])), flush=True)
        return row

    # --- New chat -----------------------------------------------------------------------------------
    def plus(self):
        return self.point('--title', 'New chat in ' + self.a.company)

    def new_open(self):
        return self.heading() == 'New chat'

    def new_wrong(self):
        n = drafts(self.tree())
        return None if n == 1 else '%d new chats in the sidebar' % n

    def open_new(self):
        """Put a new chat on screen without the mouse, to begin or to go on after a lost click."""
        for _ in range(3):
            self.ax('click', '--title', 'New chat in ' + self.a.company, '--first')
            if self.until(self.new_open):
                return
        raise StepFailed('no new chat opens')

    def lands_alone(self, text, sent):
        """The message must be the first of a conversation of its own."""
        turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, sent), 30)
        if not turn:
            self.problems.append('"%s" was never received' % text)
            return None
        alone, thread = first_of_its_thread(self.ledger_rows(), turn)
        if not alone:
            self.problems.append('"%s" went into an existing chat' % text)
        self.records.append({'text': text, 'turn': turn, 'thread': thread, 'first_message_of_its_chat': alone})
        return turn

    def sum(self):
        self.asked = getattr(self, 'asked', 10) + 1
        return 'What is %d plus %d? Just the number.' % (self.asked, self.asked)

    def new_chats(self, kind, pinned=None):
        self.open_new()
        for n in range(self.a.clicks):
            on, delay = MOMENTS[n % len(MOMENTS)]
            if pinned:
                self.open_chat(pinned)
            sent = self.clock()
            out = self.arm([self.plus()], on, delay)
            text = self.send(self.sum())
            row = self.judged(out, 'new-' + kind, (on, delay), self.new_open, self.new_wrong)
            if not row['acted']:
                self.open_new()
            if not pinned:
                self.lands_alone(text, sent)
            self.wait_idle(self.a.within)
            if pinned:  # its own message, in the chat the click opened
                sent, text = self.clock(), self.send(self.sum())
                self.lands_alone(text, sent)
                self.wait_idle(self.a.within)
        if not pinned:
            sent, text = self.clock(), self.send(self.sum())
            self.lands_alone(text, sent)
            self.wait_idle(self.a.within)

    def new_plain(self):
        self.new_chats('plain')

    def new_pinned(self):
        self.open_new()
        name = 'Compare oak and pine shelves in one sentence.'
        self.send(name)
        self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', name, 0), 30)
        self.wait_idle(self.a.within)
        time.sleep(3)
        title = self.heading()
        self.menu(title)
        self.ax('click', '--title', 'Pin', '--role', 'AXMenuItem', '--first')
        pinned = lambda: json.loads(guest(self.vm, 'cat ' + shlex.quote(self.data + '/navigation.json'))).get('pinned_threads')  # noqa: E731
        if not self.until(pinned):
            raise StepFailed('the chat was not pinned')
        self.shot('pinned.png')
        self.new_chats('pinned', title)

    def menu(self, title):
        self.ax('click', '--title', 'Actions for ' + title, '--contains', '--first')
        if not self.until(lambda: self.nodes('--title', 'Rename…', '--first')):
            raise StepFailed('the menu of "%s" did not open' % title)

    def technical(self, on):
        """Settings' Technical view, switched only when it is not ON already."""
        self.ax('click', '--id', 'set-btn', '--first')
        time.sleep(1.5)
        box = self.nodes('--id', 'set-techy', '--first')
        if not box:
            raise StepFailed('Settings shows no Technical view')
        if (str(box[0].get('value')) in ('1', 'true', 'True')) != on:
            self.ax('click', '--id', 'set-techy', '--first')
            time.sleep(1)
        self.shot('technical-%s.png' % ('on' if on else 'off'))
        self.key(ESCAPE_KEY)
        time.sleep(1)

    def new_technical(self):
        self.technical(True)
        try:
            self.new_chats('technical')
        finally:
            self.technical(False)

    # --- the other buttons -----------------------------------------------------------------------------
    def shown(self, *args):
        return bool(self.nodes(*args, '--first'))

    @staticmethod
    def row(title):
        """A chat's row in the sidebar; its name goes on with the state ("..., Working")."""
        return '--title', title, '--contains', '--role', 'AXButton'

    def open_chat(self, title):
        self.ax('click', *self.row(title), '--first')
        if not self.until(lambda: title == self.heading()):
            raise StepFailed('the chat "%s" did not open' % title)

    def long(self, about):
        """A message whose answer takes a while and makes no file."""
        self.topic = getattr(self, 'topic', 0) + 1
        return 'Write about 300 words on %s, part %d. Plain paragraphs, right here in the chat, no file.' % (about, self.topic)

    def chat(self, text):
        """A new chat with TEXT as its first message, answered; its title once it has settled."""
        self.open_new()
        self.told(text)
        end, title = time.monotonic() + 20, None
        while time.monotonic() < end:
            now = self.heading()
            if now == title and now != text:
                break
            title = now
            time.sleep(2)
        return title

    def told(self, text):
        sent = self.clock()
        self.send(text)
        turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, sent), 30)
        if not turn:
            raise StepFailed('"%s" was never received' % text)
        self.wait_idle(self.a.within)
        self.records.append({'text': text, **conversation.turn_record(self.ledger_rows(), turn)})
        return turn

    def three(self, label, home, find, test, undo, before=None, wrong=None, moments=(('prompt', 0.05), ('text', 0.0), ('completed', 0.05))):
        """One click on FIND at each of three moments of an answer in the chat HOME."""
        for on, delay in moments:
            self.open_chat(home)
            early = before is None
            if early and on == 'prompt':
                out = self.arm([self.point(*find)], on, delay)
                self.send(self.long('how lamps are made'))
            else:
                self.send(self.long('how lamps are made'))
                if before:
                    before()
                out = self.arm([self.point(*find)], on, delay)
            self.judged(out, label, (on, delay), test, wrong)
            undo()
            self.wait_idle(self.a.within)
            time.sleep(1)

    def escape(self):
        self.key(ESCAPE_KEY)
        time.sleep(1)

    def value(self, *args):
        found = self.nodes(*args, '--first')
        return str(found[0].get('value')) if found else None

    def sheet(self, dom_id):
        """Settings opened and the row DOM_ID pressed, without the mouse."""
        self.ax('click', '--id', 'set-btn', '--first')
        time.sleep(1)
        self.ax('click', '--id', dom_id, '--first')
        time.sleep(1.5)

    def others(self):
        self.seed()
        first = self.chat('Name one reason to use oak for a shelf, in one sentence.')
        other = self.chat('Name one reason to use pine for a shelf, in one sentence.')
        self.others_chats = first, other
        self.three('chat-in-list', first, self.row(other), lambda: other == self.heading(), lambda: None)
        self.three('chat-menu', first, ('--title', 'Actions for ' + first), lambda: self.shown('--title', 'Rename…'), self.escape)
        note = 'Please save a harmless two-line note about shelves as Shelf ideas.md in my company folder.'
        self.open_chat(first)
        self.told(note)
        close = ('--title', 'Close the output panel')
        with_file = ('--id', 'out-top')
        end = time.monotonic() + self.a.within
        while '1 file' not in str([words(n) for n in self.nodes(*with_file)]):
            if time.monotonic() > end:
                raise StepFailed('no file reached Output')
            time.sleep(3)
        self.wait_idle(self.a.within)
        shut = lambda: self.ax('click', *close, '--first')  # noqa: E731
        self.three('output', first, with_file, lambda: self.shown(*close), shut)
        panel = lambda: self.shown(*close) or self.ax('click', *with_file, '--first') and time.sleep(1.5)  # noqa: E731
        self.three('file-menu', first, ('--title', 'More actions for ', '--contains'), lambda: self.shown('--role', 'AXMenuItem'),
                   lambda: (self.escape(), shut()), panel, moments=(('text', 0.0), ('completed', 0.0), ('completed', 0.3)))
        self.three('settings', first, ('--id', 'set-btn'), lambda: self.shown('--id', 'set-techy'), self.escape)
        late = (('text', 0.0), ('completed', 0.0), ('completed', 0.3))
        self.three('add-account', first, ('--title', 'Add another Claude account', '--contains'), lambda: self.shown('--id', 'acc-continue'),
                   self.escape, lambda: self.sheet('set-accounts-open'), moments=late)
        self.three('add-account-cancel', first, ('--title', 'Cancel', '--role', 'AXButton'), lambda: not self.shown('--id', 'acc-continue'), self.escape,
                   lambda: (self.sheet('set-accounts-open'), self.ax('click', '--title', 'Add another Claude account', '--contains', '--first'), time.sleep(1)),
                   moments=late)
        self.three('call-in-richbrief', first, ('--title', CALL, '--contains', '--role', 'AXButton'), lambda: self.shown('--title', 'Your calls', '--role', 'AXButton'),
                   lambda: (self.ax('click', '--title', 'Your calls', '--role', 'AXButton', '--first'), self.ax('click', '--id', 'nr-chats', '--first'), time.sleep(1)),
                   lambda: (self.ax('click', '--id', 'nr-brief', '--first'), time.sleep(2)), moments=late)
        self.sheet('set-ctxmeter')
        self.escape()
        if not self.shown('--id', 'ctx-meter'):
            raise StepFailed('the context meter is not on')
        for on, delay in (('prompt', 0.05), ('text', 0.0), ('completed', 0.05)):
            self.open_chat(first)
            was = self.value('--id', 'kca-box')
            out = self.arm([self.point('--id', 'kca-box')], on, delay)
            self.send(self.long('how lamps are made'))
            self.judged(out, 'keep-chat-alive', (on, delay), lambda: self.value('--id', 'kca-box') not in (was, None))
            self.wait_idle(self.a.within)

    # --- held buttons ------------------------------------------------------------------------------------
    def characters(self):
        """How many characters the conversation holds on screen, scrolled away ones too."""
        return sum(len(str(n.get('value') or '')) for n in self.tree() if n.get('role') == 'AXStaticText' and n['x'] > 540)

    def held(self, label, points, state=None):
        """The button held for 8 seconds over POINTS while an answer arrives; the conversation's
        characters are counted again and again while it is down. STATE is what the drag must change."""
        self.send(self.long('the history of street lamps') + ' Make it 900 words this time.')
        was = state() if state else None
        out = self.arm(points(), 'text', 0.3, '--nth', 3, '--rest', 8)
        ahead, counts, end = self.clock() - time.time() * 1000, [], time.monotonic() + self.a.within
        while time.monotonic() < end and '"down_ms"' not in guest(self.vm, 'cat %s.json' % out):
            began = time.time() * 1000 + ahead
            counts.append({'from_ms': round(began), 'characters': self.characters(), 'to_ms': round(time.time() * 1000 + ahead)})
        row = {'label': 'held-' + label, **self.pressed(out)}
        down = [c for c in counts if c['from_ms'] >= row['down_ms'] and c['to_ms'] <= row['up_ms']]
        row.update(while_held=down, before=was, after=state() if state else None,
                   frames_kept=self.keep_frames(out, 'held-' + label))
        row['went_on'] = len(down) > 1 and down[-1]['characters'] > down[0]['characters']
        self.shot('held-%s.png' % label)
        self.wait_idle(self.a.within)
        reply = conversation.turn_record(self.ledger_rows(), row['turn'])
        time.sleep(2)
        tail = ' '.join(reply['reply'].split()[-6:])
        row['whole_answer_shown'] = any(tail in ' '.join(w.split()) for n in self.tree() for w in words(n))
        self.shot('held-%s-end.png' % label)
        self.presses.append(row)
        (self.out / 'presses.json').write_text(json.dumps(self.presses, indent=2) + '\n')
        print('held-%s: %d ms; characters on screen meanwhile: %s; before/after: %s/%s; whole answer shown at its end: %s' % (
            label, row['up_ms'] - row['down_ms'], [c['characters'] for c in down], was, row['after'], row['whole_answer_shown']), flush=True)
        if not row['went_on']:
            self.problems.append('held-%s: the answer was not seen to go on while the button was down' % label)
        if not row['whole_answer_shown'] or reply['state'] != 'completed':
            self.problems.append('held-%s: the end of the answer is not on screen (%s)' % (label, reply['state']))
        return row

    def hold(self):
        self.open_new()
        self.told(self.long('why shelves bend'))
        self.told(self.long('why shelves bend'))
        self.held('selection', lambda: [(650, 420), (1150, 470)])
        self.held('scrollbar', lambda: [(1533, 780), (1533, 640)])

        def divider():
            x, y = self.point('--title', 'Left navigation width')
            return [(x, y), (x + 60, y)]
        row = self.held('divider', divider, lambda: self.value('--title', 'Left navigation width'))
        if row['before'] == row['after']:
            self.problems.append('held-divider: the sidebar kept its width')

    # --- two companies ------------------------------------------------------------------------------------
    def seed(self):
        """The second company, its calls and the finding, once, with the app quit."""
        if getattr(self, 'finding_chat', None):
            return
        self.open_new()
        self.told('In one sentence, what is a delivery date?')
        rows = self.ledger_rows()
        thread = [r for r in rows if r.get('event') == 'PromptReceived'][-1]['thread_id']
        time.sleep(4)
        self.finding_chat = self.heading()
        entity = next(r.get('entity_id') for r in reversed(rows) if r.get('event') == 'ThreadCreated' and r.get('thread_id') == thread)
        quit_app(self.vm)
        push = lambda local, remote: adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', local, remote], 300)  # noqa: E731
        with tempfile.TemporaryDirectory() as tmp:
            small_year(tmp, int(self.clock() / 1000))
            facts = year.load_into(lambda cmd, timeout=60: guest(self.vm, cmd, timeout), push, tmp, self.home, self.data, '/Users/admin/live-press-year')
            draft = 'Our shelves arrive on March 3. Please keep the door free.\n'
            path = self.company + '/announcement.md'
            guest(self.vm, 'printf %s ' + shlex.quote(draft) + ' > ' + shlex.quote(path))
            book = Path(tmp) / 'book.json'
            book.write_text(json.dumps(finding_book(entity, thread, path, draft)))
            push(book, self.data + '/meeting-checks.json')
        if not facts['whole']:
            raise StepFailed('the second company did not arrive whole')
        print('second company: %s; app %s' % (facts['arrived'], relaunch(self.vm)['pid']), flush=True)
        self.enter()
        if self.a.model:
            app_model.started(self.vm, self.a.model)

    def finding_on_screen(self):
        return [w for n in self.tree() for w in words(n) if FINDING in w or FINDING_WORDS in w or 'RichBrief has a finding' in w]

    def companies(self):
        self.seed()
        self.ax('click', '--title', 'New chat in ' + SECOND[1], '--first')
        self.until(self.new_open)
        self.told('In one sentence, what is a lamp shade?')
        time.sleep(4)
        theirs = self.heading()
        self.records.append({'finding_chat': self.finding_chat, 'other_chat': theirs})
        for n in range(6):
            self.open_chat(self.finding_chat)
            if not self.until(lambda: self.shown('--title', 'Review finding', '--role', 'AXButton'), 8):  # read once already
                self.ax('click', '--title', 'Earlier meeting checks', '--contains', '--first')
                time.sleep(1)
            self.ax('click', '--title', 'Review finding', '--role', 'AXButton', '--first')
            if not self.until(self.finding_on_screen, 10):
                raise StepFailed('the finding does not open in its own chat')
            self.shot('finding-open-%d.png' % n)
            if n < 3:  # as an answer runs in the first company
                on, delay = MOMENTS[n]
                out = self.arm([self.point(*self.row(theirs))], on, delay)
                self.send(self.sum())
            else:
                on, delay = 'now', 0.0
                out = self.arm([self.point(*self.row(theirs))], on, delay)
            self.judged(out, 'other-company', (on, delay), lambda: theirs == self.heading(),
                              lambda: 'the first company\'s finding is on screen' if self.finding_on_screen() else None, keep=True)
            self.wait_idle(self.a.within)
            left = self.finding_on_screen()
            if left:
                self.problems.append('other-company %d: %s' % (n, left[:2]))

    # --- the Working mark ------------------------------------------------------------------------------------
    def marks(self):
        self.open_new()
        self.told(self.sum())
        time.sleep(5)
        title = self.heading()
        row = self.nodes(*self.row(title), '--first')[0]
        region = '%d,%d,%d,%d' % (row['x'], row['y'], row['w'], row['h'])
        for n in range(self.a.marks):
            self.number += 1
            out = self.arm([(5, 5)], 'completed', 0, '--no-press', '--region', region, '--after', 3)
            self.send(self.long('how shelves are made'))
            seen = self.pressed(out)
            prompt = next(r['at'] for r in self.ledger_rows() if r.get('event') == 'PromptReceived' and r.get('turn_id') == seen['turn'])
            folder = self.keep_frames(out, 'marks-%d' % n)
            changes = big_changes(self.out / folder)
            shown = next((t - prompt for t in changes if t > prompt - 1000), None)
            gone = next((t - seen['event_ms'] for t in changes if t > seen['event_ms'] - 200), None)
            self.records.append({'marks': folder, 'prompt_ms': prompt, 'completed_ms': seen['event_ms'], 'shown_after_ms': shown, 'gone_after_ms': gone})
            print('marks %d: "Working" shown %s ms after the message was received, gone %s ms after the answer ended (%d pictures)' % (
                n + 1, shown, gone, seen['frames']), flush=True)
            if None in (shown, gone):
                self.problems.append('marks %d: the mark was not seen to come and go' % (n + 1))
            time.sleep(2)

    # --- fresh starts -----------------------------------------------------------------------------------------
    def fresh(self):
        hid = '/Users/admin/hid-key.py'
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', HERE / 'hid-key.py', hid], 60)
        for n in range(self.a.starts):
            started = self.clock()
            relaunch(self.vm)
            self.enter()
            search = lambda: self.shown('--title', 'Search', '--role', 'AXComboBox')  # noqa: E731
            guest(self.vm, '/usr/bin/python3 -B %s 40 --cmd --char 6b' % hid)
            if not self.until(search, 15):
                self.shot('fresh-%d-no-search.png' % n)
                raise StepFailed('Command-K opened no search')
            guest(self.vm, '/usr/bin/python3 -B %s 53 --char 1b' % hid)
            if self.until(lambda: not search(), 15) is not True:
                raise StepFailed('Escape did not close the search')
            out = self.arm([self.point('--id', 'set-btn')], 'now')
            row = self.judged(out, 'settings-fresh-%d' % (n + 1), ('now', 0.0), lambda: self.shown('--id', 'set-techy'))
            row['ms_after_start'] = round(row['down_ms'] - started)
            print('  clicked %.1f s after the start' % (row['ms_after_start'] / 1000), flush=True)
            self.escape()

    # --- the end -------------------------------------------------------------------------------------
    def dark(self):
        adopt_walk.command([HERE / 'ax.sh', self.vm, 'tell application "System Events" to tell appearance preferences to set dark mode to true'], 60)
        time.sleep(3)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--company', default='Acme')
    p.add_argument('--model', choices=('opus', 'fable'), help='chosen for Rich and the team in Settings before the first message')
    p.add_argument('--clicks', type=int, default=10)
    p.add_argument('--starts', type=int, default=5)
    p.add_argument('--marks', type=int, default=5)
    p.add_argument('--dark', action='store_true')
    p.add_argument('--within', type=float, default=300, help='seconds for a reply (default 300)')
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('the steps are ' + ', '.join(STEPS))
    a.memory, a.press_grace = False, 20
    walk, ok = LivePressWalk(a), True
    try:
        walk.setup()
        if walk.present('Not now'):
            walk.press('Not now')
        adopt_walk.command([HERE / 'guest.sh', a.vm, '--push', HERE / 'turn-press.py', walk.tool], 60)
        if a.dark:
            walk.dark()
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        walk.began_ms = walk.clock()
        for step in steps:
            began, before = time.monotonic(), len(walk.problems)
            try:
                getattr(walk, step.replace('-', '_'))()
                if a.model:
                    app_model.started(a.vm, a.model, 0)
                outcome = 'PASS' if len(walk.problems) == before else 'FAIL'
            except ERRORS as exc:
                outcome = 'FAIL'
                walk.problems.append('%s stopped: %s' % (step, str(exc)[-900:]))
                try:
                    walk.shot('stopped-%s.png' % step)
                except (StepFailed, subprocess.TimeoutExpired):
                    pass
                walk.key(ESCAPE_KEY)
            print('%s: %s (%d s)' % (step, outcome, time.monotonic() - began), flush=True)
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
    finally:
        (a.out / 'records.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        walk.pull()
        if a.model:
            found, why = app_model.problem(a.out / 'native-projects', a.model)
            print('replies by model: ' + json.dumps(found) + (' - NOT RIGHT: ' + why if why else ''), flush=True)
            ok = not why
        answers = conversation.check_answers(walk, True, walk.began_ms or 0)
    clicks = [r for r in walk.presses if 'acted' in r]
    print('clicks: %d, lost: %d, with ledger rows arriving under the button: %d' % (
        len(clicks), sum(not r['acted'] for r in clicks), sum(bool(r['rows_during']) for r in clicks)), flush=True)
    for why in walk.problems:
        print('PROBLEM ' + why, flush=True)
    ok = ok and not walk.problems and answers != 'FAIL'
    print('exit %d' % (0 if ok else 1), flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
