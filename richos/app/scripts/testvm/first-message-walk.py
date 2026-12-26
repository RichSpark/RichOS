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
  quit   Rich is asked to run one short command; a minute after he has answered, RichOS is quit from its menu: it may not
         ask about a command that has ended, and must be gone
  busy   a command of two minutes: RichOS is quit while Rich waits for it, then while another one runs in the background after his
         answer. It must ask both times, and "Keep working" must leave the command running. A minute after the second has
         ended, quitting may ask nothing
  file   a sum with a file dragged from the Desktop into the message box first
With two companies (a second one, Beta, is added before the first of these) nothing says where a first message belongs,
so RichOS must ask "Which company is this work in?" and typing must neither answer it nor lose a word:
  ask-now    a message typed and sent at once, 0.6 s after the home screen is left: require a choice and one exact delivery in Beta. Repeat six times to cover click, Tab and arrow twice
  ask-look   the question is waited for and then a few words are typed: it must stay, and the words must be in the box
  ask-plain  the question is answered with the arrow down, which selects the first company, once more and Return before anything is typed; the message then typed must
             go to Beta. Started again, a real click on Beta must do the same, and Escape must close the question
  ask-click  a message sent before the start is over: the home screen is left with Return, blindly, a little earlier or
             later at each try (at most 12) until the question comes with the message waiting. More is typed, then a real
             click on Beta answers it
  ask-keys   the same, answered with two presses of the down arrow and Return
  ask-close  the same, closed with Escape: nothing is sent, the words are back in the box and RichOS says so
A message must be received exactly once, and in the company that was chosen.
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
import os
from pathlib import Path
import re
import shlex
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app_model  # noqa: E402
import walk_receipts  # noqa: E402
from relaunch import guest, quit_app, relaunch  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


one = load('one_answer_walk', 'one-answer-walk.py')
drop = load('chat_drop_walk', 'chat-drop-walk.py')
first_send = load('first_send_walk', 'first-send-walk.py')
live, conversation, adopt_walk, StepFailed, ERRORS = one.live, one.conversation, one.adopt_walk, one.StepFailed, (*one.ERRORS, drop.rail.StepFailed)
ASKS = ['ask-now', 'ask-look', 'ask-plain', 'ask-click', 'ask-keys', 'ask-close']
KINDS = ['open', 'new', 'work', 'file', 'quit', 'busy', *ASKS]
PING = 'ping -c 120 127.0.0.1'
QUESTION = 'Which company is this work in?'
HID = '/usr/bin/python3 -B /Users/admin/hid-key.py '
NOW = '/usr/bin/python3 -c "import time; print(round(time.time() * 1000))"'
WORK = ('Compare three made-up office cleaning companies for me, with prices, strengths and weaknesses, and save the comparison as '
        'Cleaning companies.md in my company folder.')


def arrived(got, text, file=None):
    """Whether GOT, what Rich received, is TEXT as it was typed and, when a FILE was given with it, names that file in the
    app's own block after the words. Without one nothing may follow."""
    if not file:
        return got == text
    words, _, block = str(got).partition('\n\nAttached on this Mac (1 file')
    return words == text and '/%s (' % file in block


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


class FirstMessageWalk(one.OneAnswerWalk, drop.Walk):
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

    def received(self, text, since, file=None):
        turn = self.until(lambda: next((r['turn_id'] for r in self.ledger_rows() if r.get('event') == 'PromptReceived' and r['at'] > since and
                                        arrived(r.get('text'), text, file)), None), 45)
        if not turn:
            raise StepFailed('"%s"%s was never received as typed; received: %s' % (text, ' with ' + file if file else '', self.since(since)))
        return turn

    def stood_still(self, name):
        """What the app was doing when a start did not get on: a sample of it and its own log of this start."""
        print('%s: what the app was doing: %s' % (name, self.photograph_app()), flush=True)
        photo = self.out / 'unanswered-photo.txt'
        if photo.exists():
            photo.rename(self.out / (name + '-sample.txt'))
        (self.out / (name + '-app.log')).write_text(guest(
            self.vm, 'cat "$(ls -t %s/relaunch-*.log | head -1)" 2>/dev/null || true' % shlex.quote(self.payload), 60) + '\n')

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
        if kind == 'quit':
            return self.quit_after_a_command(name)
        if kind == 'busy':
            return self.quit_during_a_command(name)
        if kind in ASKS:
            return {'ask-now': self.asked_now, 'ask-look': self.asked_look, 'ask-plain': self.asked_plain}[kind](name) if kind in ('ask-now', 'ask-look', 'ask-plain') else self.asked_where(name, kind)
        opened = self.at_home()
        messages = [WORK, self.sum()] if kind == 'work' else [self.sum()]
        self.leave_home()
        if kind == 'file':
            self.dragged(name)
        elif kind != 'open':
            self.new_chat_by_hand()
        sent = [self.keys(messages[0])]
        self.shot(name + '-sent.png')
        for text in messages[1:]:
            self.received(messages[0], opened)
            sent.append(self.keys(text))
        self.after(name, kind, opened, messages, sent)

    def dragged(self, name):
        if not hasattr(self, 'points'):
            self.icons(['Brief.txt'])
        self.mouse(self.points['Brief.txt'], live.center(self.nodes('--id', 'input', '--first')[0]), flags=['--as-is'])
        self.shot(name + '-dropped.png')
        if not self.until(self.tray, 10):
            raise StepFailed('the dropped file is not in the message box')

    def box(self):
        return next((n.get('value') or '' for n in self.nodes('--id', 'input')), None)

    def second_company(self):
        folder = self.home + '/Beta'
        guest(self.vm, 'mkdir -p {c} && cd {c} && printf "Beta notes\\n" > README.md && git init -q && git add README.md && '
                       'git -c user.name=QA -c user.email=qa@example.invalid commit -q -m init'.format(c=shlex.quote(folder)))
        self.ax('click', '--id', 'rail-new-thread', '--first')
        time.sleep(1)
        role = next((r for r in ('AXMenuItem', 'AXButton', 'AXStaticText') if self.present('New company', r)), None)
        if not role:
            raise StepFailed('the "+ New chat or company" menu offers no "New company"')
        self.press('New company', role=role)
        self.wait_for('Add this company')
        self.type_into('Beta', '--role', 'AXTextField', '--title', "What's the company called?")
        self.type_into(folder, '--role', 'AXTextField', '--title', 'Its folder on this Mac')
        self.press('Add this company')
        read = lambda: json.loads(guest(self.vm, 'cat ' + shlex.quote(self.data + '/entities.json')))  # noqa: E731
        beta = lambda: next((e['id'] for e in read().get('entities', []) if e.get('display_name', e.get('name', e['id'])).lower() == 'beta'), None)  # noqa: E731
        self.beta = self.until(beta, 60)
        if not self.beta:
            raise StepFailed('Beta was not registered')
        time.sleep(3)
        self.shot('two-companies.png')

    def question_up(self):
        # Its heading: the closed question is still in the tree, as an empty strip that carries the same name.
        return bool(self.nodes('--value', QUESTION, '--contains'))

    def since(self, at):
        """Every message received since AT, with the company it went to."""
        rows = self.ledger_rows()
        homes = {r.get('thread_id'): r.get('entity_id') for r in rows if r.get('event') == 'ThreadCreated'}
        return [(r.get('text'), homes.get(r.get('thread_id'))) for r in rows if r.get('event') == 'PromptReceived' and r['at'] >= at]

    def quit_after_a_command(self, name):
        text, sent = 'Run the command "date" in your shell and tell me the year it says. One short sentence.', self.clock()
        self.open_new()
        self.send(text)
        turn = self.received(text, sent)
        self.wait_idle(self.a.within)
        time.sleep(60)
        row = {'start': name, 'date_turn': turn, 'reply': conversation.turn_record(self.ledger_rows(), turn)['reply'], 'still_there': self.helpers(), **self.quit_asked(name)}
        self.records.append(row)
        print('%s: %s' % (name, json.dumps(row)), flush=True)
        if row['asked'] or row['running']:
            self.problems.append('%s: RichOS asked on quitting, or did not quit: %s' % (name, row))

    def helpers(self):
        return guest(self.vm, 'ps -axww -o etime=,command= | grep "[f]smonitor--daemon run" | sed -E "s/ -c .*(fsmonitor--daemon run)/ ... \\1/" || true').splitlines()

    def quit_asked(self, name):
        """Quit RichOS pressed in its menu: what it asks, and whether it still runs 10 seconds later."""
        pid = (Path(os.environ.get('TESTVM_ROOT', str(Path.home() / '.richos-testvm'))) / 'run' / self.vm / 'app.pid').read_text().strip()
        alive = lambda: guest(self.vm, 'kill -0 %s 2>/dev/null && echo yes || true' % pid) == 'yes'  # noqa: E731
        self.ax('click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first')
        time.sleep(4)
        said = [str(n['value']) for n in self.nodes('--value', 'Quit while work is running?') + self.nodes('--value', 'You have ', '--contains')] if alive() else []
        self.shot(name + '.png')
        self.until(lambda: said or not alive(), 10)
        return {'asked': said, 'running': alive()}

    def pinging(self):
        return guest(self.vm, 'pgrep -x ping || true').split()

    def quit_during_a_command(self, name):
        self.at_home()
        self.leave_home()
        time.sleep(3)
        for how, text in (('waits', 'Run the command "%s | tail -1" in your shell yourself, wait for it and tell me what it says. One short sentence.' % PING),
                          ('background', 'Run the command "%s > /dev/null" in the background of your shell yourself, do not wait for it, and tell me in one short sentence that it has started.' % PING)):
            self.open_new()
            sent = self.clock()
            self.send(text)
            turn = self.received(text, sent)
            if not self.until(self.pinging, 90):
                raise StepFailed('%s: NOT TESTED: the command did not start' % how)
            if how == 'background':
                self.wait_idle(100)
                time.sleep(3)
            before = self.pinging()
            row = {'start': name, 'how': how, 'command_ran': bool(before), **self.quit_asked('%s-%s' % (name, how))}
            if row['asked']:
                self.press('Keep working')
                time.sleep(2)
            row['command_runs_on'] = self.pinging() == before
            self.records.append(row)
            print('%s: %s' % (name, json.dumps(row)), flush=True)
            if not row['command_ran']:
                raise StepFailed('%s: NOT TESTED: the command was over before RichOS was quit' % how)
            if not row['asked'] or not row['running'] or not row['command_runs_on']:
                self.problems.append('%s: quitting during a command: %s' % (name, row))
                return
            self.until(lambda: not self.pinging(), 150)
            self.wait_idle(self.a.within)
            print('%s: %s: Rich said %r' % (name, how, conversation.turn_record(self.ledger_rows(), turn)['reply']), flush=True)
        time.sleep(60)
        self.wait_idle(self.a.within)
        row = {'start': name, 'how': 'ended', 'still_there': self.helpers(), **self.quit_asked(name + '-ended')}
        self.records.append(row)
        print('%s: %s' % (name, json.dumps(row)), flush=True)
        if row['asked'] or row['running']:
            self.problems.append('%s: the command has ended and RichOS asks on quitting, or did not quit: %s' % (name, row))

    def asked_now(self, name):
        opened, text = self.at_home(), self.sum()
        self.leave_home()
        self.keys(text)
        time.sleep(3)
        self.shot(name + '.png')
        row = {'start': name, 'sent': text, 'question_open': self.question_up(), 'received': self.since(opened), 'box': self.box()}
        method = ('click', 'tab', 'arrow')[getattr(self, 'fast_choices', 0) % 3]
        self.fast_choices = getattr(self, 'fast_choices', 0) + 1
        row['method'] = method
        self.records.append(row)
        if row['received'] or not row['question_open']:
            raise StepFailed('%s: expected an unanswered company question: %s' % (name, row))
        self.choose_beta(method)
        turn = self.received(text, opened)
        self.settle(name, turn, False)
        row['after_choice'] = self.since(opened)
        print('%s: %s' % (name, json.dumps(row)), flush=True)
        if row['after_choice'] != [(text, self.beta)] or self.question_up() or self.box() != '':
            self.problems.append('%s: expected one delivery to Beta and an empty composer: %s' % (name, row))

    def choose_beta(self, method):
        if method == 'click':
            self.pressed(self.arm([self.option_beta()], 'now'))
            return
        key = {'tab': '48 --char 09', 'arrow': '125'}[method]
        for code in (key, key, '36 --char 0d'):
            guest(self.vm, HID + code + ' >/dev/null')
            time.sleep(0.4)

    def asked_look(self, name):
        self.at_home()
        guest(self.vm, HID + '36 --char 0d >/dev/null')
        if not self.until(self.question_up, 30):
            raise StepFailed('RichOS did not ask which company the work is in')
        self.shot(name + '-asked.png')
        words = 'Order more hinges for the gate'
        self.keys(words, enter=False)
        time.sleep(1.5)
        self.shot(name + '-typed.png')
        row = {'start': name, 'typed': words, 'question_open': self.question_up(), 'box': self.box(), 'header': self.heading()}
        self.records.append(row)
        print('%s: %s' % (name, json.dumps(row)), flush=True)
        if not row['question_open'] or row['box'] != words:
            self.problems.append('%s: typing answered the question or lost words: %s' % (name, row))

    def asked_plain(self, name):
        for how in ('keys', 'click', 'escape'):
            opened = self.at_home()
            guest(self.vm, HID + '36 --char 0d >/dev/null')
            if not self.until(self.question_up, 30):
                raise StepFailed('RichOS did not ask which company the work is in')
            if how == 'click':
                self.pressed(self.arm([self.option_beta()], 'now'))
            else:
                for n, key in enumerate(('125', '125', '36 --char 0d') if how == 'keys' else ('53 --char 1b',), 1):
                    guest(self.vm, HID + key + ' >/dev/null')
                    time.sleep(0.4)
                    if key == '125':  # which company wears the selection now
                        self.shot('%s-down-%d.png' % (name, n))
            time.sleep(1.5)
            self.shot('%s-%s.png' % (name, how))
            text = self.sum()
            self.keys(text)
            time.sleep(8 if how == 'escape' else 2)
            self.shot('%s-%s-sent.png' % (name, how))
            row = {'start': name, 'how': how, 'sent': text, 'question_open': self.question_up(), 'received': self.since(opened), 'box': self.box()}
            self.records.append(row)
            print('%s: %s' % (name, json.dumps(row)), flush=True)
            if how != 'escape' and row['received'] != [(text, self.beta)] or how == 'escape' and not row['received'] and row['box'] != text and not row['question_open']:
                self.problems.append('%s, %s: %s' % (name, how, row))
            self.wait_idle(self.a.within)

    def asked_where(self, name, kind):
        for n in range(12):
            text, delay = self.sum(), 0.7 + 0.08 * n
            quit_app(self.vm)
            opened = self.clock()
            relaunch(self.vm)
            said = guest(self.vm, 'sleep %.2f; %s36 --char 0d >/dev/null; sleep 0.15; osascript -e %s; %s; %s36 --char 0d >/dev/null' % (
                delay, HID, shlex.quote(first_send.keystrokes(text)), NOW, HID), 120)
            sent = int(said.split()[-1])
            self.shot('%s-try-%d.png' % (name, n + 1))
            time.sleep(2)
            asked, came = self.question_up(), self.since(opened)
            waits = bool([m for m in self.nodes('--value', text) if m.get('role') != 'AXTextArea' and m['x'] > 540])
            print('%s: try %d, home left %.2f s after the app was up: question %s, the message waits %s, received %s, box %r' % (name, n + 1, delay, asked, waits, came, self.box()), flush=True)
            self.records.append({'start': name, 'try': n + 1, 'delay_s': delay, 'question': asked, 'waits': waits, 'received': came})
            if came:
                self.problems.append('%s: try %d: sent without a question, as %s' % (name, n + 1, came))
            elif asked and waits:
                break
        else:
            raise StepFailed('NOT TESTED: in 12 tries the question never came with the message waiting')
        asked = self.question_up
        got = lambda: [r for r in self.ledger_rows() if r.get('event') == 'PromptReceived' and r.get('text') == text and r['at'] >= opened]  # noqa: E731
        more = 'And one more thing'
        self.keys(more, enter=False)
        time.sleep(1)
        self.shot(name + '-typed-on.png')
        row = {'start': name, 'message': text, 'return_after_opening_s': round((sent - opened) / 1000, 1), 'open_after_typing': asked(), 'box_after_typing': self.box(),
               'received_while_asked': len(got())}
        if not row['open_after_typing'] or row['box_after_typing'] != more or row['received_while_asked']:
            self.problems.append('%s: typing on changed the question or lost words: %s' % (name, row))
        if kind == 'ask-close':
            guest(self.vm, HID + '53 --char 1b >/dev/null')
            time.sleep(2)
            self.shot(name + '-closed.png')
            row.update(open_at_end=asked(), box=self.box(), says=bool(self.nodes('--value', 'Nothing was sent', '--contains')))
            time.sleep(self.a.watch)
            row['received'] = len(got())
            if row['open_at_end'] or row['received'] or text not in (row['box'] or '') or more not in (row['box'] or '') or not row['says']:
                self.problems.append('%s: closing the question went wrong: %s' % (name, row))
        else:
            self.choose_beta('click' if kind == 'ask-click' else 'arrow')
            turn = self.received(text, opened)
            self.shot(name + '-answered.png')
            self.settle(name, turn, False)
            rows, prompts = self.ledger_rows(), got()
            thread = prompts[0].get('thread_id')
            row.update(received=len(prompts), company=next((r.get('entity_id') for r in rows if r.get('event') == 'ThreadCreated' and r.get('thread_id') == thread), None),
                       box=self.box(), reply=conversation.turn_record(rows, turn)['reply'], **told(rows, turn, sent))
            if row['received'] != 1 or row['company'] != self.beta or more not in (row['box'] or '') or not row['reply'].strip():
                self.problems.append('%s: %s' % (name, row))
        self.records.append(row)
        print('%s: %s' % (name, json.dumps(row)), flush=True)
        (self.out / 'starts.json').write_text(json.dumps(self.records, indent=2) + '\n')

    def option_beta(self):
        """Beta's row in the question, not its rows in the sidebar."""
        rows = [n for role in ('AXButton', 'AXStaticText', 'AXCheckBox', 'AXRadioButton', 'AXMenuItem') for n in self.nodes('--title', 'Beta', '--contains', '--role', role) if n['x'] > 540]
        if not rows:
            raise StepFailed('the question offers no Beta')
        return live.center(max(rows, key=lambda n: n['w']))

    def after(self, name, kind, opened, messages, sent, **more):
        turns = [self.received(text, opened, 'Brief.txt' if kind == 'file' else None) for text in messages]
        self.settle(name, turns[0], kind == 'work')
        rows, routes = self.ledger_rows(), self.routed(turns)
        if kind == 'work':
            thread = conversation.thread_of(rows, turns[0])
            result = next((r['at'] for r in rows if r.get('event') == 'PromptReceived' and r.get('source') == 'agent' and r.get('thread_id') == thread), None)
            why = work_problem(result, answered_at(rows, turns[1], str(2 * self.asked)))
            print('%s: the team\'s result reached Rich at %s' % (name, result), flush=True)
            if why:
                self.problems.append('%s: %s' % (name, why))
        for text in messages:
            times = sum(r.get('event') == 'PromptReceived' and str(r.get('text') or '').startswith(text) for r in rows)
            more['received'] = times
            if times != 1:
                self.problems.append('%s: "%s" was received %d times' % (name, text[:60], times))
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


def expects_sums(starts, slow):
    # Command checks send no sum. Looking at a question or closing it sends none either.
    return bool(slow) or any(kind not in ('quit', 'busy', 'ask-look', 'ask-close') for kind in starts)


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
        if 'file' in starts:
            guest(a.vm, 'cd ~/Desktop && touch Reset.txt && echo "Delivery date: March 14." > Brief.txt')
        if a.model:
            print('model: %s' % json.dumps(app_model.choose(walk, a.model, walk.reopen)), flush=True)
        for n, kind in enumerate(starts, 1):
            try:
                if kind in ASKS and not hasattr(walk, 'beta'):
                    walk.second_company()
                walk.start(n, kind)
            except ERRORS as exc:
                walk.problems.append('start %d (%s) stopped: %s' % (n, kind, str(exc)[-900:]))
                walk.shot('stopped-%d.png' % n)
                walk.stood_still('stopped-%d' % n)
        if a.slow:
            try:
                walk.slow(a.slow)
            except ERRORS as exc:
                walk.problems.append('slow stopped: ' + str(exc)[-900:])
                walk.shot('stopped-slow.png')
    except ERRORS as exc:
        walk.problems.append('setup: ' + str(exc)[-900:])
        walk.stood_still('setup')  # a home screen did not get on, 2026-12-26
    finally:
        walk.pull()
        for row in walk.records:
            if isinstance(row, dict) and 'date_turn' in row:
                try:
                    rows = [json.loads(line) for line in (a.out / 'ledger.jsonl').read_text().splitlines()]
                    row['date_receipt'] = walk_receipts.date_receipt(rows, row['date_turn'], a.out / 'native-projects')
                except (OSError, ValueError, KeyError) as exc:
                    walk.problems.append('Cannot verify the date command for %s: %s' % (row['start'], exc))
                    continue
                if not row['date_receipt']:
                    walk.problems.append('No successful date command recorded for ' + row['start'])
        (a.out / 'starts.json').write_text(json.dumps(walk.records, indent=2) + '\n')
        ok = one.read_answers(a.out, a.model, expects_sums(starts, a.slow))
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
