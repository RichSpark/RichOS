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
  new-working    the same as new-plain, each click as its chat's row turns to "Working". A click counts only
                 when the pictures of the sidebar show the mark there before the button came up, and the
                 row without it at most half a second before the button went down; they are kept
  new-technical  the same in Technical view, where a working chat's row grows a line
  others         one click each, three times, on: another chat in the list, a chat's actions, Output, a
                 file's actions in it, Settings, Add another Claude account and its Cancel and a call under
                 "Your calls" in RichBrief
  keep-alive     the same on Keep chat alive, with the context meter on
  hold           while an answer arrives the button is held: over text (a selection), on the
                 conversation's scrollbar, from the strip under the conversation up into the text and on
                 the sidebar's divider. The answer must go on, on
                 screen, while the button is down
  strip          only the third of these, three times, the button resting 5 seconds in the text
  companies      a RichBrief finding is open in a chat of the first company: a chat of the second
                 shows nothing of it, and it is still the first one's when he comes back
  marks          how long after the message was received, and after the answer ended, the row in the
                 sidebar shows it (pictures of the sidebar, on the guest's clock): run it on the
                 build before as well
  escape         ten times Command-K, a short wait, Escape, about 1 to 2.5 s apart, every second
                 time while an answer is running: how many Escapes it takes until Search is gone
  search         ten real double clicks on a search result, each while Rich writes in another chat: the chat of the
                 message must open with that message on screen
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
STEPS = ['new-plain', 'new-pinned', 'new-technical', 'others', 'keep-alive', 'hold', 'companies', 'marks', 'escape', 'fresh', 'new-working', 'strip', 'search']
SECOND = ('harborview', 'Harborview Lamps')
FINDING = 'The decision and your draft use different dates.'
FINDING_WORDS = 'We agreed on March 14 for the shelf delivery.'
CALL = 'Lamp shades review'
ON_TIME_MS = 50  # a press later than this after its moment is made and judged, but not counted for that moment
# When the button goes down: (the ledger's row, seconds after it). The end of an answer changes the
# screen several times within about a second (the row, the title, the files), its start at once.
MOMENTS = [('completed', 0.0), ('prompt', 0.0), ('completed', 1.0), ('prompt', 0.1), ('completed', 0.3),
           ('prompt', 0.3), ('completed', 0.05), ('prompt', 0.6), ('completed', 0.7), ('prompt', 0.03)]
WORKING_MOMENTS = [('prompt', d) for d in (0.05, 0.1, 0.0, 0.15)]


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


def mark_at_click(folder, box, down, up):
    """Whether the "Working" mark stood in a chat's row as the button was pressed: the last picture without its
    gold sign, the first with it and what that says about a click from DOWN to UP. FOLDER holds pictures
    named by the instant they were begun, so one was taken by the time the next began. BOX is the
    row's right half within them. The row's own paper grain holds some such pixels: the mark is 40 more
    than the first picture has."""
    before = seen = by = grain = None
    names = sorted(Path(folder).glob('*.png'), key=lambda f: int(f.stem))
    for n, path in enumerate(names):
        picture = qaimg.load(str(path))
        gold = sum(p[0] - p[2] > 55 for p in (picture.at(x, y) for y in range(box[1], box[3]) for x in range(box[0], box[2])))
        grain = gold if grain is None else grain
        if gold >= grain + 40:
            seen, by = int(path.stem), int(names[n + 1].stem) if n + 1 < len(names) else None
            break
        before = int(path.stem)
    there = None not in (before, seen, by) and by <= up and before >= down - 500
    return {'without_ms': before, 'seen_ms': seen, 'seen_by_ms': by, 'there': there}


def wrote_on(closed_ms, up_ms):
    """Whether an answer that ended at CLOSED_MS (None: it has not) went on for a second after a click let go at UP_MS."""
    return closed_ms is None or closed_ms > up_ms + 1000


def mark_times(changes, prompt, completed):
    """How long after its message the mark came and how long after the answer's end it went: two different
    changes, the first nearer to the message than to the end."""
    shown = next((t for t in changes if prompt - 1000 < t < (prompt + completed) / 2), None)
    gone = next((t for t in changes if t > max(completed - 200, (prompt + completed) / 2) and t != shown), None)
    return shown and shown - prompt, gone and gone - completed


SELECTED = ((172, 205, 240), (52, 86, 128))  # the selection's color, light and dark, as the pictures hold it


def held_pictures(folder, down, up):
    """What the pictures of a held button say: how many pixels of the conversation wear the selection's color
    at most, how long after the press that color was last seen (the app can drop a selection while text
    arrives) and the length of the scrollbar's handle early and late in the hold. The handle gets
    shorter as the conversation grows, wherever the user has scrolled to."""
    names = sorted((f for f in Path(folder).glob('*.jpg') if down <= int(f.stem) <= up - 250), key=lambda f: int(f.stem))
    late = [f for f in names if int(f.stem) >= down + 500]
    if len(late) < 4:
        return {'selected_pixels': None, 'selected_until_ms': None, 'handle': None}

    def handle(picture):
        column = [sum(picture.at(1533, y)) // 3 for y in range(160, 762)]
        usual = sorted(column)[len(column) // 2]
        return sum(abs(v - usual) > 35 for v in column)

    def marked(picture):
        return 36 * sum(any(max(abs(a - b) for a, b in zip(picture.at(x, y), color)) < 22 for color in SELECTED)
                        for y in range(160, 730, 6) for x in range(630, 1390, 6))
    seen = {f: marked(qaimg.load(str(f))) for f in names}
    return {'selected_pixels': max(seen.values()), 'selected_until_ms': max((int(f.stem) - down for f in names if seen[f] > 10000), default=None),
            'handle': [handle(qaimg.load(str(late[0]))), handle(qaimg.load(str(late[-1])))]}


def same_panel(picture, control, box=(620, 240, 1290, 440)):
    """Whether PICTURE shows Search's panel as CONTROL does: the lower part of it, without the field's caret."""
    a, b = qaimg.load(str(picture)), qaimg.load(str(control))
    points = [(x, y) for y in range(box[1], box[3], 4) for x in range(box[0], box[2], 4)]
    return sum(max(abs(i - j) for i, j in zip(a.at(x, y), b.at(x, y))) < 24 for x, y in points) > 0.95 * len(points)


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
        self.began_ms, self.aim = None, 0

    # --- reading the screen -----------------------------------------------------------------------
    def nodes(self, *args):
        """What AX finds; [] when it is not there."""
        try:
            return [n for n in self.ax('find', *args) if placed(n)]
        except StepFailed as exc:
            if adopt_walk.axwait.not_yet(exc, 'find'):
                return []
            raise

    def tree(self, *args):
        for attempt in range(4):
            try:
                return [n for n in self.ax('tree', *args, timeout=60) if placed(n)]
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
                      if 104 < n['y'] < 156 and n['x'] > 540 and n.get('value') not in (None, '', '/', 'Keep chat alive'))
        return said[1][1] if len(said) > 1 else ''

    def key(self, code):
        adopt_walk.command([HERE / 'ax.sh', self.vm, '--key', code], 60)

    # --- one press --------------------------------------------------------------------------------
    def send(self, text):
        self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
        self.key(RETURN_KEY)
        return text

    def arm(self, points, on, delay=0.0, *extra, message=None, since=0):
        """turn-press.py started in the guest; it prints when it waits. The answer is read by pressed().
        MESSAGE is the one whose answer gives the moment, SINCE when it was sent at the earliest."""
        window = self.nodes('--role', 'AXWindow', '--first')[0]
        for x, y in points if '--no-press' not in extra else ():
            if not (window['x'] < x < window['x'] + window['w'] and window['y'] + 28 < y < window['y'] + window['h']):
                raise StepFailed('%d,%d is outside the window: what should be pressed is scrolled away' % (x, y))
        self.number += 1
        out = '/Users/admin/press-%03d' % self.number
        cmd = ['/usr/bin/python3', '-B', self.tool, self.ledger, *['%d,%d' % p for p in points], '--on', on, '--delay', str(delay),
               '--frames', out + '.frames', '--timeout', str(self.a.within), *map(str, extra)]
        if message:
            cmd += ['--message', message, '--since', str(round(since))]
        guest(self.vm, 'nohup %s > %s.json 2> %s.err < /dev/null &' % (shlex.join(cmd), out, out))
        for _ in range(20):
            if 'armed_ms' in guest(self.vm, 'cat %s.json %s.err 2>/dev/null || true' % (out, out)):
                return out
            time.sleep(0.2)
        raise StepFailed('turn-press.py did not start: ' + guest(self.vm, 'cat %s.err || true' % out))

    def pressed(self, out):
        end = time.monotonic() + self.a.within + 20
        while time.monotonic() < end:
            # The process is looked for first: one that ends in between has written its line by the time it is read.
            text = guest(self.vm, 'pgrep -f %s.frames >/dev/null && echo running; cat %s.json' % (out, out))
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
        done = subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', out + '.frames', str(target)], capture_output=True, text=True, timeout=300)
        if done.returncode or not any(target.iterdir()):
            raise StepFailed('the pictures of %s could not be copied, they stay in the guest: %s' % (name, (done.stderr or done.stdout)[-300:]))
        return 'frames/' + name

    def judged(self, out, label, moment, test, wrong=None, keep=False, counts=None):
        """The press read back and judged: TEST() is what must be on screen after one press; WRONG() is
        what two presses, or another one, would leave."""
        row = {'label': label, 'moment': moment, **self.pressed(out)}
        row['acted'] = bool(self.until(test))
        row['wrong'] = wrong() if wrong else None
        row['on_time'] = counts(row) if counts else row['late_ms'] <= ON_TIME_MS
        name = '%03d-%s' % (self.number, label.replace(' ', '-').lower())
        try:
            self.shot(name + '.png')
            row['shot'] = name + '.png'
        except (StepFailed, subprocess.TimeoutExpired) as exc:
            row['shot'] = 'failed: ' + str(exc)[-200:]
        if keep or not row['acted'] or row['wrong']:
            row['frames_kept'] = self.keep_frames(out, name)
        if (not row['acted'] or row['wrong']) and (row['on_time'] or not counts):
            self.problems.append('%s %s: %s' % (name, moment, row['wrong'] or 'THE CLICK DID NOTHING'))
        guest(self.vm, 'rm -rf %s.frames' % out)
        self.presses.append(row)
        (self.out / 'presses.json').write_text(json.dumps(self.presses, indent=2) + '\n')
        print('press %03d %-28s %-16s %s  %s, held %d ms, %d ledger rows under it' % (
            self.number, label, '%s+%.2f' % tuple(moment), 'once' if row['acted'] and not row['wrong'] else
            'LOST' if not row['acted'] else 'WRONG: ' + row['wrong'],
            'on time' if row['on_time'] else 'NOT COUNTED, %d ms late' % row['late_ms'], row['up_ms'] - row['down_ms'], len(row['rows_during'])), flush=True)
        return row

    # --- New chat -----------------------------------------------------------------------------------
    def plus(self):
        """Where to press "New chat". The row of a working chat pinned above can be a line taller, so the
        button stands lower while it works: with a pinned chat, the part of it that is the button either way."""
        x, y = self.point('--title', 'New chat in ' + self.a.company)
        return x, y + self.aim  # measured anew each time: a longer list gets a scrollbar and the button moves left

    def steady(self, pinned):
        """How far below the button's middle the middle of what it covers both while PINNED works and
        while it does not is."""
        box = lambda: self.nodes('--title', 'New chat in ' + self.a.company, '--first')[0]  # noqa: E731
        self.open_chat(pinned)
        rest = box()
        self.send(self.long('why shelves sag'))
        moved = self.until(lambda: (now := box())['y'] != rest['y'] and now, 5) or rest
        self.wait_idle(self.a.within)
        top, bottom = max(rest['y'], moved['y']), min(rest['y'] + rest['h'], moved['y'] + moved['h'])
        print('New chat stands at y %d and, while the pinned chat works, at %d' % (rest['y'], moved['y']), flush=True)
        if bottom - top < 6:
            raise StepFailed('the button does not cover one place in both states')
        return round((top + bottom) / 2) - center(rest)[1]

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

    def new_chats(self, kind, pinned=None, moments=MOMENTS):
        self.aim = self.steady(pinned) if pinned else 0
        self.open_new()
        counted, tries = 0, 0
        while counted < self.a.clicks:
            on, delay = moments[counted % len(moments)]
            tries += 1
            if tries > self.a.clicks + (20 if kind == 'working' else 8):
                raise StepFailed('%d of %d clicks on time in %d tries' % (counted, self.a.clicks, tries - 1))
            if pinned:
                self.open_chat(pinned)
            sent, text = self.clock(), self.sum()
            place, extra = None, ()
            if kind == 'working':
                place = self.nodes('--title', 'New chat', '--role', 'AXButton', '--first')[0]
                corner = round(place['x']) - 20, round(place['y']) - 50
                extra = '--region', '%d,%d,%d,%d' % (*corner, place['w'] + 30, 150)
            out = self.arm([self.plus()], on, delay, *extra, message=text, since=sent)
            self.send(text)
            row = self.judged(out, 'new-' + kind, (on, delay), self.new_open, self.new_wrong, keep=kind == 'working')
            if place:
                left, top = round(place['x']) - corner[0], round(place['y']) - corner[1]
                row['mark_box'] = left + round(place['w'] / 2), top + 3, left + round(place['w']), top + round(place['h']) - 3
                row['mark'] = mark_at_click(self.out / row['frames_kept'], row['mark_box'], row['down_ms'], row['up_ms'])
                row['on_time'] = row['mark']['there']  # the mark is the moment, however late after the message's row
                (self.out / 'presses.json').write_text(json.dumps(self.presses, indent=2) + '\n')
                print('  "Working" seen %s ms after the button went down%s' % (
                    row['mark']['seen_ms'] and row['mark']['seen_ms'] - row['down_ms'], '' if row['on_time'] else ': NOT COUNTED'), flush=True)
            counted += row['on_time']
            if not row['acted']:
                self.open_new()
            if not pinned:
                self.lands_alone(text, sent)
            self.wait_idle(self.a.within)
            if not conversation.turn_record(self.ledger_rows(), row['turn'])['reply'].strip():
                self.problems.append('%s: "%s" got no answer, so no answer was around this click' % (row['label'], text))
            if pinned:  # its own message, in the chat the click opened
                sent, text = self.clock(), self.send(self.sum())
                self.lands_alone(text, sent)
                self.wait_idle(self.a.within)
        self.aim = 0
        if not pinned:
            sent, text = self.clock(), self.send(self.sum())
            self.lands_alone(text, sent)
            self.wait_idle(self.a.within)

    def new_plain(self):
        self.new_chats('plain')

    def new_working(self):
        self.new_chats('working', moments=WORKING_MOMENTS)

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
            for _ in range(4):
                self.open_chat(home)
                sent, text = self.clock(), self.long('how lamps are made')
                if before is None and on == 'prompt':
                    out = self.arm([self.point(*find)], on, delay, message=text, since=sent)
                    self.send(text)
                else:
                    self.send(text)
                    if before:
                        before()
                    out = self.arm([self.point(*find)], on, delay, message=text, since=sent)
                try:
                    row = self.judged(out, label, (on, delay), test, wrong)
                except StepFailed as exc:
                    if 'already ended' not in str(exc):
                        raise
                    print('%s: the answer was over before the press; asked again' % label, flush=True)
                    row = {'on_time': False}
                if row.get('acted', True):
                    undo()
                else:
                    self.escape()  # nothing was opened, so there is nothing to put back
                self.wait_idle(self.a.within)
                time.sleep(1)
                if row['on_time']:
                    break
            else:
                raise StepFailed('%s: no press on time at %s+%.2f' % (label, on, delay))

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

    def keep_alive(self):
        box = ('--title', 'Keep chat alive', '--role', 'AXCheckBox')
        home = self.chat('Name one reason to use steel for a shelf, in one sentence.')
        self.sheet('set-ctxmeter')
        self.escape()
        if not self.shown('--title', 'Context window.', '--contains'):
            raise StepFailed('the context meter is not on')
        for on, delay in (('prompt', 0.05), ('text', 0.0), ('completed', 0.05)):
            self.open_chat(home)
            was = self.value(*box)
            sent, text = self.clock(), self.long('how lamps are made')
            out = self.arm([self.point(*box)], on, delay, message=text, since=sent)
            self.send(text)
            self.judged(out, 'keep-chat-alive', (on, delay), lambda: self.value(*box) not in (was, None))
            self.wait_idle(self.a.within)

    # --- held buttons ------------------------------------------------------------------------------------
    def extent(self):
        """The upper and lower edge of the conversation's words, scrolled away ones too."""
        log = self.nodes('--subrole', 'AXApplicationLog', '--first')[0]
        inside = [n for n in self.tree('--max', '6000') if n.get('role') == 'AXStaticText' and n['x'] > log['x'] + 40
                  and n['h'] > 0 and n['x'] + n['w'] < log['x'] + log['w']
                  and not (log['y'] + log['h'] <= n['y'] and len(str(n.get('value') or '')) < 40)]  # not the words under it
        return {'top': min(n['y'] for n in inside), 'bottom': max(n['y'] + n['h'] for n in inside), 'edge': log['y'] + log['h']}

    def held(self, label, points, took_effect, rest=7):
        """The button held for REST seconds over POINTS while an answer arrives: the conversation must grow
        meanwhile, and TOOK_EFFECT(row) must say that the drag did what such a drag does."""
        sent, text = self.clock(), self.long('the history of street lamps') + ' Make it 900 words this time.'
        self.send(text)
        was = self.value('--title', 'Left navigation width')
        out = self.arm(points(), 'text', 0.3, '--nth', 15, '--rest', rest, message=text, since=sent)
        ahead, seen, end = self.clock() - time.time() * 1000, [], time.monotonic() + self.a.within
        while time.monotonic() < end and '"down_ms"' not in guest(self.vm, 'cat %s.json' % out):
            began = time.time() * 1000 + ahead
            seen.append({'from_ms': round(began), **self.extent(), 'to_ms': round(time.time() * 1000 + ahead)})
        row = {'label': 'held-' + label, **self.pressed(out)}
        down = [c for c in seen if c['from_ms'] >= row['down_ms'] + 500 and c['to_ms'] <= row['up_ms']]
        row.update(while_held=down, sidebar_before=was, sidebar_after=self.value('--title', 'Left navigation width'))
        heights = [c['bottom'] - c['top'] for c in down]
        row['frames_kept'] = self.keep_frames(out, 'held-' + label)
        row['pictures'] = held_pictures(self.out / row['frames_kept'], row['down_ms'], row['up_ms'])
        # Accessibility does not always tell of words that arrive while the user is scrolled up; the handle does.
        handle = row['pictures']['handle']
        row['text_arrived'] = row['rows_during'].count('AssistantDelta')
        row['went_on'] = row['text_arrived'] > 0 and bool(len(heights) > 1 and heights[-1] > heights[0] or handle and handle[1] < handle[0] - 1)
        row['took_effect'] = bool(took_effect(row))
        self.shot('held-%s.png' % label)
        self.wait_idle(self.a.within)
        reply = conversation.turn_record(self.ledger_rows(), row['turn'])
        time.sleep(2)
        last = ' '.join(reply['reply'].strip().split('\n\n')[-1].split())[:50]
        row['whole_answer_shown'] = any(last in ' '.join(w.split()) for n in self.tree('--max', '6000') for w in words(n))
        self.shot('held-%s-end.png' % label)
        self.presses.append(row)
        (self.out / 'presses.json').write_text(json.dumps(self.presses, indent=2) + '\n')
        print('held-%s: %d ms; height of the conversation meanwhile: %s; the drag took effect: %s; whole answer shown at its end: %s; selection last seen after %s ms' % (
            label, row['up_ms'] - row['down_ms'], heights, row['took_effect'], row['whole_answer_shown'], row['pictures']['selected_until_ms']), flush=True)
        for ok, what in ((row['went_on'], 'the answer did not go on while the button was down'), (row['took_effect'], 'the drag did nothing'),
                         (row['whole_answer_shown'] and reply['state'] == 'completed', 'the end of the answer is not on screen')):
            if not ok:
                self.problems.append('held-%s: %s' % (label, what))
        return row

    def bottom(self):
        log = self.nodes('--subrole', 'AXApplicationLog', '--first')[0]
        return round(log['y'] + log['h'])

    def strip(self):
        self.open_new()
        self.told(self.long('why shelves bend'))
        self.told(self.long('why shelves bend'))
        for n in range(1, 4):
            self.held('strip-%d' % n, lambda: [(1420, self.bottom() + 14), (900, self.bottom() - 120)],
                      lambda row: (row['pictures']['selected_pixels'] or 0) > 10000, rest=5)

    def hold(self):
        self.open_new()
        self.told(self.long('why shelves bend'))
        self.told(self.long('why shelves bend'))
        marked = lambda row: (row['pictures']['selected_pixels'] or 0) > 10000  # noqa: E731
        self.held('selection', lambda: [(650, 420), (1150, 470)], marked)

        bottom = self.bottom
        # At the end of a conversation the scrollbar's handle reaches the lower edge.
        self.held('scrollbar', lambda: [(1533, bottom() - 14), (1533, bottom() - 160)],
                  lambda row: row['while_held'] and row['while_held'][0]['bottom'] > row['while_held'][0]['edge'] + 100)
        # The empty strip between the conversation and the message box, beside "Rich is working".
        self.held('selection-from-below', lambda: [(1420, bottom() + 14), (900, bottom() - 120)], marked)

        def divider():
            x, y = self.point('--title', 'Left navigation width')
            return [(x, y), (x + 60, y)]
        self.held('divider', divider, lambda row: row['sidebar_before'] != row['sidebar_after'])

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
                self.ax('click', '--at', '%d,%d' % self.point('--value', 'Earlier meeting checks', '--contains'))
                time.sleep(1)
            self.ax('click', '--title', 'Review finding', '--role', 'AXButton', '--first')
            if not self.until(self.finding_on_screen, 10):
                raise StepFailed('the finding does not open in its own chat')
            self.shot('finding-open-%d.png' % n)
            if n < 3:  # as an answer runs in the first company
                on, delay = MOMENTS[n]
                sent, text = self.clock(), self.sum()
                out = self.arm([self.point(*self.row(theirs))], on, delay, message=text, since=sent)
                self.send(text)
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
            sent, text = self.clock(), self.long('how shelves are made')
            out = self.arm([(5, 5)], 'completed', 0, '--no-press', '--region', region, '--after', 3, message=text, since=sent)
            self.send(text)
            seen = self.pressed(out)
            prompt = next(r['at'] for r in self.ledger_rows() if r.get('event') == 'PromptReceived' and r.get('turn_id') == seen['turn'])
            folder = self.keep_frames(out, 'marks-%d' % n)
            shown, gone = mark_times(big_changes(self.out / folder), prompt, seen['event_ms'])
            self.records.append({'marks': folder, 'prompt_ms': prompt, 'completed_ms': seen['event_ms'], 'shown_after_ms': shown, 'gone_after_ms': gone})
            print('marks %d: "Working" shown %s ms after the message was received, gone %s ms after the answer ended (%d pictures)' % (
                n + 1, shown, gone, seen['frames']), flush=True)
            if None in (shown, gone):
                self.problems.append('marks %d: the mark was not seen to come and go' % (n + 1))
            time.sleep(2)

    # --- Escape -----------------------------------------------------------------------------------------------
    def searching(self):
        return self.shown('--title', 'Search', '--role', 'AXComboBox')

    def escape_search(self, label, wait):
        """Command-K and, WAIT seconds later, Escape, from one guest process as a hand presses them.
        Escape is pressed again only after Search was seen to stay; how many it took."""
        key = '/usr/bin/python3 -B /Users/admin/hid-key.py '
        now = '/usr/bin/python3 -c "import time; print(round(time.time() * 1000))"'
        times = [int(t) for t in guest(self.vm, '%s; %s40 --cmd --char 6b >/dev/null; %s; sleep %s; screencapture -x /Users/admin/between.png; '
                                       '%s53 --char 1b >/dev/null; %s' % (now, key, now, wait, key, now)).split()]
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--pull', '/Users/admin/between.png', self.out / (label + '-between.png')], 60)
        if not same_panel(self.out / (label + '-between.png'), self.out / 'escape-search-open.png'):
            self.problems.append('%s: Search was not open when Escape was pressed, so this trial says nothing' % label)
        presses = 1
        while not self.until(lambda: not self.searching(), 4):
            self.shot('%s-still-open-%d.png' % (label, presses))
            self.problems.append('%s: Search is still open after Escape number %d' % (label, presses))
            if presses == 3:
                break
            guest(self.vm, key + '53 --char 1b')
            presses += 1
        return {'label': label, 'wait': wait, 'apart_ms': times[2] - times[1], 'escapes': presses, 'from_ms': times[0], 'to_ms': times[-1]}

    def escape_(self):
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', HERE / 'hid-key.py', '/Users/admin/hid-key.py'], 60)
        self.open_new()
        self.told(self.sum())
        # That Command-K opens Search at all, seen once: afterwards it is only open for a moment.
        guest(self.vm, '/usr/bin/python3 -B /Users/admin/hid-key.py 40 --cmd --char 6b')
        if not self.until(self.searching, 10):
            raise StepFailed('Command-K opened no search')
        self.shot('escape-search-open.png')
        self.escape()
        for n, wait in enumerate((0.1, 0.1, 0.3, 0.3, 0.5, 0.5, 0.8, 0.8, 1.5, 1.5), 1):
            busy = n % 2 == 0
            if busy:
                sent, text = self.clock(), self.long('how shelves are made')
                self.send(text)
                turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, sent), 30)
                self.until(lambda: any(r.get('turn_id') == turn and r.get('event') == 'AssistantDelta' for r in self.ledger_rows()), 30)
            row = self.escape_search('escape-%02d' % n, wait)
            if busy:
                self.wait_idle(self.a.within)
                ended = conversation.turn_record(self.ledger_rows(), turn)['closed_at_ms']
                row['while_working'] = ended > row['to_ms']
            self.records.append(row)
            print('%s: Escape %.1f s after Command-K, %s: %d needed' % (row['label'], row['apart_ms'] / 1000, 'while an answer ran' if row.get('while_working') else
                  'the answer had ended' if busy else 'idle', row['escapes']), flush=True)

    # --- a search result ----------------------------------------------------------------------------------------
    def in_view(self, words):
        log = self.nodes('--subrole', 'AXApplicationLog', '--first')
        return bool(log) and any(n['y'] < log[0]['y'] + log[0]['h'] and n['y'] + n['h'] > log[0]['y'] and n['x'] > log[0]['x']
                                 for n in self.nodes('--value', words, '--contains'))

    def search(self):
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', HERE / 'hid-key.py', '/Users/admin/hid-key.py'], 60)
        target = 'Please note that the marzipan order goes out on Tuesday. Answer in one short sentence.'
        far = self.chat(target)
        for _ in range(3):  # so that the message is scrolled away when its chat is opened
            self.told(self.long('how a bakery plans its week'))
        near = self.chat('Name one reason to use elm for a shelf, in one sentence.')
        self.records.append({'message': target, 'its_chat': far, 'other_chat': near})
        lost = counted = tries = 0
        while counted < self.a.clicks:
            tries += 1
            if tries > self.a.clicks + 8:
                raise StepFailed('%d of %d double clicks while Rich was writing in %d tries' % (counted, self.a.clicks, tries - 1))
            n = tries
            self.open_chat(far)
            if self.shown('--title', 'Jump to latest'):
                self.ax('click', '--title', 'Jump to latest', '--first')
                time.sleep(1.5)
            if self.in_view('marzipan order goes out'):
                raise StepFailed('the message is on screen before the search, so a jump to it cannot be seen')
            self.open_chat(near)
            sent, text = self.clock(), self.long('how lamps are made') + ' Make it 900 words this time.'
            self.send(text)
            turn = self.until(lambda: conversation.find_turn(self.ledger_rows(), 'say', text, sent), 30)
            self.until(lambda: any(r.get('turn_id') == turn and r.get('event') == 'AssistantDelta' for r in self.ledger_rows()), 60)
            guest(self.vm, '/usr/bin/python3 -B /Users/admin/hid-key.py 40 --cmd --char 6b')
            self.until(self.searching, 10)
            adopt_walk.command([HERE / 'guest.sh', self.vm, 'osascript', '-e', 'tell application "System Events" to keystroke "marzipan order"'], 60)
            hit = lambda: [m for m in self.nodes('--title', 'marzipan order goes out', '--contains') if m['x'] > 300 and m['w'] > 300]  # noqa: E731
            found = self.until(hit, 20)
            if not found:
                self.shot('search-%02d-no-result.png' % n)
                raise StepFailed('the search lists no such message')
            try:
                out = self.arm([center(found[0])], 'text', 0, '--double', '--after', 4, message=text, since=sent)
                row = self.judged(out, 'search-result', ('text', 0.0), lambda: self.heading() == far and self.in_view('marzipan order goes out'), keep=True,
                                  counts=lambda r: wrote_on(conversation.turn_record(self.ledger_rows(), turn)['closed_at_ms'], r['up_ms']))
            except StepFailed as exc:
                if 'already ended' not in str(exc):
                    raise
                print('search: his answer was over before the double click; asked again', flush=True)
                self.escape()
                continue
            print('  Rich wrote on in the other chat for a second or more after it: %s' % (row['on_time'] or 'NO, NOT COUNTED'), flush=True)
            counted += row['on_time']
            lost += row['on_time'] and not row['acted']
            if not row['acted']:
                self.escape()
            self.wait_idle(self.a.within)
        print('search: %d of %d double clicks jumped to the message' % (counted - lost, counted), flush=True)

    # --- fresh starts -----------------------------------------------------------------------------------------
    def fresh(self):
        hid = '/Users/admin/hid-key.py'
        adopt_walk.command([HERE / 'guest.sh', self.vm, '--push', HERE / 'hid-key.py', hid], 60)
        for n in range(self.a.starts):
            started = self.clock()
            relaunch(self.vm)
            watch = self.arm([(5, 5)], 'now', 0, '--no-press', '--after', 16)  # from before the home screen is left
            self.enter()
            entered = self.clock()
            guest(self.vm, '/usr/bin/python3 -B %s 40 --cmd --char 6b' % hid)
            if not self.until(self.searching, 15):
                self.shot('fresh-%d-no-search.png' % (n + 1))
                raise StepFailed('Command-K opened no search')
            for escapes in range(1, 4):
                guest(self.vm, '/usr/bin/python3 -B %s 53 --char 1b' % hid)
                pressed = self.clock()
                if escapes == 1:
                    first = pressed  # the same instant for every start: right after Search was seen
                if self.until(lambda: not self.searching(), 4):
                    break
                self.shot('fresh-%d-search-%d.png' % (n + 1, escapes))
                self.problems.append('fresh %d: Escape number %d, %.1f s after the conversation was there, did not close the search' % (
                    n + 1, escapes, (pressed - entered) / 1000))
            out = self.arm([self.point('--id', 'set-btn')], 'now')
            row = self.judged(out, 'settings-fresh-%d' % (n + 1), ('now', 0.0), lambda: self.shown('--id', 'set-techy'))
            row['ms_after_start'] = round(row['down_ms'] - started)
            print('  clicked %.1f s after the start, %.1f s after the first Escape' % (
                row['ms_after_start'] / 1000, (row['down_ms'] - first) / 1000), flush=True)
            self.escape()
            self.pressed(watch)
            self.records.append({'fresh': n + 1, 'started_ms': started, 'entered_ms': entered, 'first_escape_ms': first, 'escapes': escapes,
                                 'frames': self.keep_frames(watch, 'fresh-%d' % (n + 1))})
            print('fresh %d: first Escape %.1f s after the conversation was there: %d needed' % (n + 1, (first - entered) / 1000, escapes), flush=True)

    # --- the end -------------------------------------------------------------------------------------
    def dark(self):
        adopt_walk.command([HERE / 'ax.sh', self.vm, 'tell application "System Events" to tell appearance preferences to set dark mode to true'], 60)
        time.sleep(3)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--steps', default=','.join(STEPS[:10]))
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
                getattr(walk, {'escape': 'escape_'}.get(step, step.replace('-', '_')))()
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
                try:
                    walk.key(ESCAPE_KEY)
                except ERRORS:
                    pass  # another app is in front: the next step says so
            print('%s: %s (%d s)' % (step, outcome, time.monotonic() - began), flush=True)
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
    finally:
        (a.out / 'records.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        walk.pull()
        if a.model and set(steps) != {'fresh'}:  # `fresh` sends no message
            found, why = app_model.problem(a.out / 'native-projects', a.model)
            print('replies by model: ' + json.dumps(found) + (' - NOT RIGHT: ' + why if why else ''), flush=True)
            ok = not why
        answers = conversation.check_answers(walk, True, walk.began_ms or 0)
    clicks = [r for r in walk.presses if 'acted' in r]
    print('clicks: %d, on time: %d, lost: %d, with ledger rows arriving under the button: %d' % (
        len(clicks), sum(r['on_time'] for r in clicks), sum(not r['acted'] for r in clicks), sum(bool(r['rows_during']) for r in clicks)), flush=True)
    for why in walk.problems:
        print('PROBLEM ' + why, flush=True)
    ok = ok and not walk.problems and answers != 'FAIL'
    print('exit %d' % (0 if ok else 1), flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
