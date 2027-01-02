#!/usr/bin/env python3
"""workday.py - a person's working day in the test VM: chats in two companies, files, leaving and coming back.

What richplace-walk.py and a QA's own list of tasks are written with. It is no walk itself. Day is place-and-text-walk.py's
walk with the steps of a day (new, begin, say, go, answer, drop_files, come_in, do), signs() and watch() read what a chat
shows while it works and run() is the frame of a session: the tasks, then the records pulled and RichOS quit.

  import workday
  def tasks(w): workday.begin(w); w.do('a sum', '42', lambda: w.ask_new(workday.A, 'sum', 'What is 6 times 7?', '42'))
  sys.exit(workday.run(workday.Day, tasks, a))     # a: workday.arguments() parsed
"""
import argparse, datetime, importlib.util, json, re, shlex, subprocess, sys, tempfile, time, traceback
from pathlib import Path
T = Path(__file__).resolve().parent
sys.path.insert(0, str(T))
sys.dont_write_bytecode = True
from PIL import Image, ImageDraw, ImageFont
import relaunch as rl
from relaunch import guest, quit_app


def load(name, file):
    s = importlib.util.spec_from_file_location(name, T / file)
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m


place = load('place_walk', 'place-and-text-walk.py')
att = load('attached_walk', 'attached-files-walk.py')
first, conv, live, adopt = place.first, place.conversation, place.live, place.adopt_walk
q = shlex.quote
A, B = 'Alder Lamps', 'Cedar Travel'


class Day(place.PlaceWalk):
    card = att.AttachedFilesWalk.card
    document = att.AttachedFilesWalk.document
    close_app = att.AttachedFilesWalk.close_app
    front = att.AttachedFilesWalk.front
    selected = att.AttachedFilesWalk.selected
    clicknode = att.AttachedFilesWalk.click

    environment = {}  # what every start of RichOS gets besides relaunch.py's own

    def __init__(self, a):
        super().__init__(a)
        self.n = a.first_task
        self.dest = self.home + '/Applications/RichOS.app'
        self.applog = self.payload + '/app.log'
        self.chats = json.loads(a.chats.read_text()) if a.chats.exists() else {}
        self.sent = []
        self.setapp()
        for m in (conv, first, live):
            m.relaunch = self.launch

    def nodes(self, *args):
        found = super().nodes(*args)
        if args == ('--role', 'AXWindow', '--first'):  # RichBrief's hidden panel is a window too, and stood first after a call (T55)
            found = [n for n in super().nodes('--role', 'AXWindow') if n.get('title') == 'RichOS'] or found
        return found

    def heading(self):
        """The chat's name from the header's own element: a card scrolled behind the header is no heading (T10)."""
        texts = [(n['x'], n['y'] + n['h'] / 2, str(n['value']), n['w']) for n in self.nodes('--role', 'AXStaticText')
                 if n['x'] > 540 and 104 < n['y'] + n['h'] / 2 < 156 and n.get('value') not in (None, '')]
        company = next((t for t in sorted(texts) if t[2] in (A, B)), None)
        if not company:
            return ''
        slash = next((t for t in sorted(texts) if t[2] == '/' and abs(t[1] - company[1]) <= 6), company)
        line = [t for t in sorted(texts) if abs(t[1] - company[1]) <= 4 and t[0] > slash[0] and t[2] not in ('/', 'Keep chat alive', A, B)]
        return line[0][2] if line else ''

    # --- the app -------------------------------------------------------------------------------
    def setapp(self):
        there = guest(self.vm, 'test -d %s && echo yes || true' % q(self.dest)) == 'yes'
        self.app = self.dest if there else None

    def launch(self, vm, app=None, environment=None):
        r = rl.relaunch(vm, app or self.app, {**self.environment, **(environment or {})})
        self.applog = r['log']
        print('opened RichOS pid %s %s' % (r['pid'], r['app']), flush=True)
        return r

    def reopen(self):
        """conversation-walk.py's reopen; a question at Quit and a start that stands still are written down, then gone past."""
        odd = []
        try:
            return super().reopen()
        except Exception as exc:
            if 'still running' in str(exc):
                asked = [str(n['value']) for n in self.nodes('--value', 'You have ', '--contains')]
                odd.append('Quit asked %s' % asked)
                (self.out / ('quit-asked-%d.txt' % int(time.time()))).write_text(guest(self.vm, 'cd %s && find . -path "*provider-leases*" -type f -print -exec cat {} \\;; echo; '
                                                                                     'ps -axo pid,ppid,pgid,etime,command | cut -c1-260' % q(self.data), 60))
                self.press('Quit and stop the work')
                time.sleep(8)
            elif 'no composer' in str(exc):
                odd.append('the start stood still')
            else:
                raise
        for _ in range(3):
            self.launch(self.vm)
            try:
                self.enter()
                break
            except Exception:
                odd.append('a start stood still')
        self.shot('reopened.png')
        print('ODD ' + json.dumps(odd), flush=True)
        (self.out / ('odd-%d.json' % int(time.time()))).write_text(json.dumps(odd))
        return {'odd': odd}

    # --- the log -------------------------------------------------------------------------------
    def do(self, what, expect, fn):
        self.n += 1
        name = 'T%02d' % self.n
        at = datetime.datetime.now(datetime.timezone.utc)
        began = time.monotonic()
        try:
            got = fn()
            happened, ok = got if isinstance(got, tuple) else (got, True)
        except Exception as exc:
            traceback.print_exc()
            happened, ok = 'STOPPED: ' + str(exc)[-700:], None
        try:
            self.shot(name + '.png')
        except Exception as exc:
            print('no picture', str(exc)[-150:])
        row = {'n': name, 'at': at.strftime('%H:%M:%S'), 'seconds': round(time.monotonic() - began, 1),
               'did': what, 'expected': expect, 'happened': happened, 'ok': ok}
        self.short = getattr(self, 'short', 0) + (not ok)
        with (self.out / 'log.jsonl').open('a') as f:
            f.write(json.dumps(row) + '\n')
        print('%s %s %s | %s -> %s' % (name, row['at'], 'ok' if ok else 'STOPPED' if ok is None else 'WRONG',
                                       what, str(happened)[:500]), flush=True)
        return ok

    # --- chats ---------------------------------------------------------------------------------
    def nav(self):
        return json.loads(guest(self.vm, 'cat %s 2>/dev/null || echo "{}"' % q(self.data + '/navigation.json')))

    def title(self, name):
        t, nav = self.chats[name]['thread'], self.nav()
        made = next((r.get('title') for r in self.ledger_rows() if r.get('event') == 'ThreadCreated' and r.get('thread_id') == t), None)
        return (nav.get('renamed_threads') or {}).get(t) or (nav.get('auto_titles') or {}).get(t) or made

    def go(self, name):
        """The chat NAME opened by a real click on its row; by accessibility when the row is scrolled out of view."""
        title = self.title(name)
        try:
            self.pressed(self.arm([self.point(*self.row(title), seconds=8)], 'now'))
            if self.until(lambda: self.heading() == title, 6):
                return title
            why = 'a click on the row left %r on screen' % self.heading()
        except Exception as exc:
            why = str(exc)[-160:]
        print('  go %s: %s; opened another way' % (name, why), flush=True)
        if 'left' in why:
            self.shot('T%02d-click-missed.png' % self.n)
        self.ax('click', *self.row(title), '--first')
        if not self.until(lambda: self.heading() == title, 8):
            raise RuntimeError('chat %r does not open, %r is there' % (title, self.heading()))
        return title

    def write(self, text):
        """TEXT typed into the message box with the keyboard."""
        before = self.box() or ''
        self.type_keys(text)
        self.until(lambda: len(self.box() or '') >= len(before + text), 40)  # the last keys can land after the first look (T79)
        box = self.box()
        if box != before + text:
            print('  typed %r, the box holds %r' % (text[:80], (box or '')[:160]), flush=True)
        return box

    def enter_key(self):
        guest(self.vm, first.HID + '36 --char 0d >/dev/null')

    def got_turn(self, text, since, files=0):
        def find():
            for r in self.ledger_rows():
                if r.get('event') == 'PromptReceived' and r['at'] >= since - 2000 and r.get('source') != 'agent':
                    t = str(r.get('text') or '')
                    if t == text or (len(text) > 60 and t[:60] == text[:60]) or (files and t.startswith(text) and 'on this Mac' in t):
                        return r['turn_id']
        turn = self.until(find, 45)
        if not turn:
            self.shot('T%02d-not-received.png' % self.n)
            raise RuntimeError('%r was not received; since then: %s; the box holds %r' % (text[:80], self.since(since), self.box()))
        return turn

    def say(self, text, files=0, typed=False):
        """What is in the box plus TEXT sent with Return; its turn. TYPED: the text is already there."""
        since = self.clock()
        whole = text if typed else (self.write(text) or text)
        self.enter_key()
        turn = self.got_turn(whole, since, files)
        rows = self.ledger_rows()
        row = next(r for r in rows if r.get('event') == 'PromptReceived' and r['turn_id'] == turn)
        self.sent.append({'task': 'T%02d' % self.n, 'text': row['text'], 'thread': conv.thread_of(rows, turn), 'turn': turn, 'at': row['at']})
        (self.out / 'sent.json').write_text(json.dumps(self.sent, indent=1))
        return turn

    def new(self, company):
        self.pressed(self.arm([self.point('--title', 'New chat in ' + company)], 'now'))
        if not self.until(self.new_open, 8):
            raise RuntimeError('New chat in %s opened %r' % (company, self.heading()))
        left = self.box()
        if left:
            print('  the new chat box already holds %r' % left, flush=True)
            guest(self.vm, '{0}0 --cmd >/dev/null; {0}51 --char 08 >/dev/null'.format(first.HID))

    def begin(self, company, name, text, files=0):
        """A new chat in COMPANY begun with TEXT. With FILES the new chat is open already and holds them."""
        if not files:
            self.new(company)
        turn = self.say(text, files)
        rows = self.ledger_rows()
        thread = conv.thread_of(rows, turn)
        made = next(r for r in rows if r.get('event') == 'ThreadCreated' and r.get('thread_id') == thread)
        self.chats[name] = {'thread': thread, 'company': company}
        self.a.chats.write_text(json.dumps(self.chats, indent=1))
        alone, _ = live.first_of_its_thread(rows, turn)
        want = self.companies().get(company)
        if not alone or made.get('entity_id') != want:
            raise RuntimeError('the first message of a new chat in %s went to %s, first of its chat: %s' % (company, made.get('entity_id'), alone))
        return turn

    def companies(self):
        e = json.loads(guest(self.vm, 'cat ' + q(self.data + '/entities.json')))
        return {x.get('display_name', x.get('name', x['id'])): x['id'] for x in e.get('entities', [])}

    # --- answers -------------------------------------------------------------------------------
    def replies(self, turn):
        """Everything Rich said in the chat of TURN from it on, in order."""
        rows = self.ledger_rows()
        thread = conv.thread_of(rows, turn)
        at = next(r['at'] for r in rows if r.get('event') == 'PromptReceived' and r['turn_id'] == turn)
        out = []
        for r in rows:
            if r.get('event') == 'PromptReceived' and r.get('thread_id') == thread and r['at'] >= at and r.get('source') != 'internal':
                rec = conv.turn_record(rows, r['turn_id'])
                out.append((r.get('source'), rec['state'], rec['reply'].strip(), r['at'], rec['closed_at_ms']))
        return at, out

    def answer(self, turn, want=None, within=300, report=False):
        """Wait until the answer to TURN is there: it holds WANT, or (REPORT) a report of the team was answered."""
        end = time.monotonic() + within
        want = [want] if isinstance(want, str) else want or []
        while True:
            at, got = self.replies(turn)
            text = '\n---\n'.join(g[2] for g in got if g[2])
            done = got and all(g[1] != 'open' for g in got) and text
            right = all(re.search(x, text, re.I) for x in want)
            came = any(g[0] == 'agent' and g[2] for g in got)
            if done and (came and right if report else right):
                break
            if time.monotonic() > end or (done and not report and not came and self.quiet(60)):
                break
            self.name_question()
            self.team_question()
            time.sleep(3)
        ends = [g[4] for g in got if g[4]]
        said = '%.0f s, %d answers: %s' % ((max(ends) - at) / 1000 if ends else -1, sum(bool(g[2]) for g in got), text[:900])
        ok = bool(done and right and (came or not report))
        return (said if ok else 'NOT RIGHT (want %s, report %s, states %s) ' % (want, came, [g[1] for g in got]) + said), ok

    def quiet(self, seconds):
        """Nothing was written to the ledger for SECONDS and no job is said to run."""
        rows = [r['at'] for r in self.ledger_rows()]
        return self.clock() - max(rows) > seconds * 1000 and not self.nodes('--title', first.one.CHIP, '--contains')

    def ask(self, name, text, want=None, within=300, **more):
        self.go(name)
        return self.answer(self.say(text, **more), want, within)

    def ask_new(self, company, name, text, want=None, within=300):
        return self.answer(self.begin(company, name, text), want, within)

    def rich_card(self, name):
        """Rich's own card of the file NAME, the lowest one: its button says "Open NAME in Preview, ..."."""
        found = [n for n in self.nodes('--title', 'Open ' + name, '--contains', '--role', 'AXButton') if n['x'] > 540]
        return max(found, key=lambda n: n['y'], default=None)

    # --- files ---------------------------------------------------------------------------------
    def drop_files(self, files):
        self.icons(files)
        x, y = live.center(self.nodes('--id', 'input', '--first')[0])
        had = self.tray()
        self.drag(files, (x, y))
        if not self.until(lambda: sorted(self.tray()) == sorted(had + files), 15):
            raise RuntimeError('the box holds %s after dropping %s' % (self.tray(), files))
        return self.tray()

    def files_in(self, company):
        return guest(self.vm, 'cd %s && find . -type f -not -path "./.git/*" -not -path "./.claude/*" | sort' % q(self.home + '/' + company), 60).splitlines()

    # --- what RichOS shows ---------------------------------------------------------------------
    def shown_state(self, label):
        """What the sidebar and the line above the box say is running, beside the ledger."""
        rows = self.ledger_rows()
        notices = conv.notice_turns(rows)
        open_turns = {t: conv.thread_of(rows, t) for t, s in conv.turn_states(rows).items() if s['open'] and t not in notices}
        side = [s for n in self.tree() if n['x'] < 540 and n.get('role') == 'AXButton' for s in [str(n.get('title') or n.get('desc') or '')] if s]
        chip = [str(n.get('title') or n.get('desc')) for n in self.nodes('--title', first.one.CHIP, '--contains')]
        with (self.out / 'state.jsonl').open('a') as f:
            f.write(json.dumps({'label': label, 'at': self.clock(), 'open_turns': open_turns, 'sidebar': side, 'chip': chip}) + '\n')
        working = [s for s in side if re.search(r', (Working|Waiting)', s)]
        return 'sidebar says working: %s; line above the box: %s; open answers in the ledger: %d' % (working, chip, len(open_turns)), True

    # --- leaving and coming --------------------------------------------------------------------
    def come_in(self):
        """RichOS opened, the home screen left with Return; whatever it asks is written down."""
        self.at_home()
        time.sleep(1)
        self.leave_home()
        if not self.until(lambda: self.present('Message to Rich', role='AXTextArea'), 25):
            self.shot('T%02d-no-composer.png' % self.n)
            self.enter()
        time.sleep(2)
        return 'chat on screen: %r; asks for the company: %s; box %r' % (self.heading(), self.question_up(), self.box())


def pic(path, words, color=(26, 60, 90)):
    im = Image.new('RGB', (1400, 900), color)
    d, f = ImageDraw.Draw(im), ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 90)
    for i, words_ in enumerate(words):
        d.text((110, 160 + 150 * i), words_, fill='white', font=f)
    im.save(path)


INVOICE = ['Kelso Shades', 'Invoice 2291', '', '30 linen shades, 24.50 dollars each      735.00', '18 paper shades, 11.25 dollars each      202.50',
           'Freight      46.00', '', 'Total      983.50 dollars', 'Due January 14']


def desk(w):
    """The files a person has on his Desktop."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / 'Price list.csv').write_text('Model,Cost in dollars,Price in dollars,In stock\nHarbor,42,98,31\nPier,55,149,12\nDune,28,79,64\nCove,61,139,9\nReed,19,45,120\n')
        (tmp / 'Customer letter.txt').write_text('Dear Alder Lamps,\n\nThe Pier lamp I bought on December 12 arrived with a cracked base. I need it for a dinner on January 3.\n'
                                                 'Can you send a new base in time, or should I return the lamp?\n\nKind regards,\nMarta Lindqvist, order 40871\n')
        (tmp / 'March bookings.csv').write_text('Tour,Guide,Seats,Booked\nOld harbor walk,Nora,16,14\nLighthouse trip,Ben,12,12\nIsland weekend,Nora,8,3\nForest day,Lucia,20,11\n')
        pic(tmp / 'Shop window.png', ['WINTER SALE', 'until January 9', '20 percent off Dune'])
        im = Image.new('RGB', (1240, 1754), 'white')
        d, f = ImageDraw.Draw(im), ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 40)
        for i, line in enumerate(INVOICE):
            d.text((120, 160 + 90 * i), line, fill='black', font=f)
        im.save(tmp / 'Kelso invoice.pdf')
        guest(w.vm, 'touch ~/Desktop/Reset.txt')
        for p in sorted(tmp.iterdir()):
            adopt.command([T / 'guest.sh', w.vm, '--push', p, '/Users/admin/Desktop/'], 60)


def folder(w, company, files, git):
    d = w.home + '/' + company
    for name, text in files.items():
        guest(w.vm, 'mkdir -p %s && printf %%s %s > %s' % (q(str(Path(d + '/' + name).parent)), q(text), q(d + '/' + name)))
    if git:
        guest(w.vm, 'cd %s && git init -q && git add -A && git -c user.name=QA -c user.email=qa@example.invalid commit -q -m init' % q(d))


ALDER = {'Suppliers/Northfield Glass.txt': 'Northfield Glass\nGlass shades, 31 dollars each. Minimum order 40. Delivery in 6 weeks. Two late deliveries last year.\n',
         'Suppliers/Kelso Shades.txt': 'Kelso Shades\nLinen shades, 24.50 dollars each. Minimum order 20. Delivery in 2 weeks. Never late.\n',
         'Suppliers/Marlow Metal.txt': 'Marlow Metal\nMetal shades, 19 dollars each. Minimum order 100. Delivery in 4 weeks. One late delivery last year.\n',
         'Team.md': '# Team\n\n- Dana Whitfield, owner\n- Priya Nair, workshop\n- Marcus Bell, sales\n- Lena Ortiz, shipping\n',
         'Notes/December.md': '# December\n\n- The spring market opens on April 9. We have a stand of 4 by 3 meters.\n'
                              '- Marcus wants to raise the price of the Reed lamp to 49 dollars.\n- The kiln is serviced on January 20.\n'}
CEDAR = {'Tours.md': '# Tours\n\n- Old harbor walk, 2 hours, 25 dollars\n- Lighthouse trip, half a day, 70 dollars\n- Island weekend, 2 days, 340 dollars\n- Forest day, 1 day, 95 dollars\n',
         'Guides.md': '# Guides\n\n- Nora, speaks English and Spanish\n- Ben, speaks English\n- Lucia, speaks English and Italian\n'}


def signs(w, name):
    title = w.title(name) or ''
    row = ''
    if title:
        row = ' / '.join(str(x.get('title'))[len(title):] for x in w.nodes(*w.row(title)))
    right = [str(n.get('value') or n.get('title') or '') for n in w.tree() if n['x'] > 540]
    return {'row': row, 'band': [x for x in right if re.search(r'team is working|Paused\.|picking this|^ · ', x)][:3],
            'rich': [x[:60] for x in right if re.match(r'(Working for|Worked for|Rich is )', x)][-2:],
            'chip': [str(x.get('title') or x.get('desc'))[:120] for x in w.nodes('--title', first.one.CHIP, '--contains')]}


def watch(w, name, over, seconds, label, every=3):
    """The chat NAME stays open; every change of what it shows is kept, until OVER() or SECONDS."""
    last, seen, end = None, [], time.monotonic() + seconds
    while True:
        s = signs(w, name)
        plain = json.dumps(s)
        plain = re.sub(r'\d+ ?(h|m|s|min|sec)\w*', '#', plain)
        if plain != last:
            seen.append({'at': w.clock(), **s})
            (w.out / (label + '.json')).write_text(json.dumps(seen, indent=1))
            w.shot('%s-%02d.png' % (label, len(seen)))
            last = plain
        if over():
            return seen, True
        if time.monotonic() > end:
            return seen, False
        w.name_question()
        w.team_question()
        time.sleep(every)


def brief(seen):
    t0 = seen[0]['at']
    return ' | '.join('%ds %s' % ((s['at'] - t0) / 1000, json.dumps({k: v for k, v in s.items() if k != 'at' and v})) for s in seen)


def told(w, turn):
    return [(g[0], g[1], round((g[3] - w.replies(turn)[0]) / 1000), g[2]) for g in w.replies(turn)[1]]


def begin(w):
    """First setup, the company's files, the Desktop and Opus for Rich and the team."""
    folder(w, A, ALDER, True)
    desk(w)
    if not w.do('First setup, company ' + A, 'RichOS opens a first chat', lambda: json.dumps(w.setup())[:300]):
        raise RuntimeError('no setup')
    w.do('Opus chosen for Rich and the team', 'kept', lambda: json.dumps(place.app_model.choose(w, 'opus', w.reopen))[:300])


def arguments(doc=None):
    p = argparse.ArgumentParser(description=doc, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--first-task', type=int, default=0)
    p.add_argument('--chats', type=Path, required=True, help='where the chats of this session are written down')
    return p


def run(kind, tasks, a, keep=None):
    """One session: TASKS(walk), then KEEP(walk), the records pulled and RichOS quit, whatever happened."""
    a.company, a.model, a.memory, a.press_grace, a.name_answer, a.watch, a.within = A, 'opus', False, 20, 'click', 40, 600
    a.slack, a.release, a.dark = 12, False, False
    a.out.mkdir(parents=True, exist_ok=True)
    w = kind(a)
    for tool in ('turn-press.py', 'hid-key.py'):
        adopt.command([T / 'guest.sh', a.vm, '--push', T / tool, '/Users/admin/' + tool], 60)
    rc = 0
    try:
        tasks(w)
    except BaseException:
        traceback.print_exc()
        rc = 1
        try:
            w.shot('stopped.png')
        except Exception:
            pass
    finally:
        if keep:
            keep(w)
        for src, dst in ((w.home + '/.claude/projects', 'native-projects'), (w.data + '/conversation-ledger.jsonl', 'ledger.jsonl'),
                         (w.data + '/intake.jsonl', 'intake.jsonl'), (w.data + '/navigation.json', 'navigation.json'),
                         (w.data + '/config.json', 'config.json'), (w.data + '/entities.json', 'entities.json'), (w.home + '/myrichos', 'myrichos')):
            r = subprocess.run([str(T / 'guest.sh'), a.vm, '--pull', src, str(a.out / dst)], capture_output=True, text=True, timeout=300)
            if r.returncode:
                print('no copy of', dst, r.stderr[-150:])
        with (a.out / 'applogs.tar').open('wb') as f:
            subprocess.run([str(T / 'guest.sh'), a.vm, 'cd %s && tar -cf - *.log' % q(w.payload)], stdout=f, timeout=120)
        try:
            quit_app(a.vm)
            print('RichOS quit', flush=True)
        except Exception as exc:
            print('quit:', str(exc)[-200:])
    rc = rc or int(getattr(w, 'short', 0) > 0)
    print('session exit', rc, 'last task', w.n, flush=True)
    return rc
