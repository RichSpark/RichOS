#!/usr/bin/env python3
"""richplace-walk.py - one small RichPlace project on the signed app, interrupted the ways a person interrupts it.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and removes the clone (it
passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT.json -- \\
      richplace-walk.py --out DIR --chats DIR/chats.json [--keep BIG_DIR]

It spends the user's real plan: the team is real and so is its work. The plan shows one invented room, and the answers ask
for a film of a few seconds and three pictures. One project carries every task, in this order:

  ask       the plan dropped into a new chat, "Use RichPlace to furnish this space and give me a film and a set of pictures."
  partly    two of the questions answered
  warning   the five-hour limit near its end (usage-warning-claude.py), "Continue through the usage warning."
  rest      the questions that are still open, answered
  pause     with two pictures drawn and a second job running in another chat: "Pause my RichPlace project."
  shown     "Show me the pictures you have so far." while it is paused
  reopened  Quit and a new start: it stays paused
  resumed   "Continue my paused RichPlace project."
  quit      Quit in the middle of the work, a new start, "Continue my RichPlace project."
  crash     RichOS killed while the film is drawn, a new start, the same words
  delivery  the cards and the collection, compared with the project's own files; asked for once more

What the project holds is read from its own records every half minute (richplace-state.py) into OUT/project.jsonl, beside
what the chat shows (OUT/<task>.json with a picture per change). A wait ends early when OUT/next appears. --keep gets the
project folders at the end.
"""
import json
import re
import shlex
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import workday as day  # noqa: E402
from relaunch import guest  # noqa: E402

q = shlex.quote
CLAUDE, WARNING, STATE = '/Users/admin/usage-warning-claude.py', '/Users/admin/usage-warning.json', '/Users/admin/richplace-state.py'  # machine-path-exempt: isolated test VM paths
ASK = 'Use RichPlace to furnish this space and give me a film and a set of pictures.'
PARTLY = 'It is a quiet reading room for my wife and me, mostly in the evening. The green armchair by the window has to stay.'
REST = ('You choose everything else. Please keep this really small: a film of about four seconds and three pictures, and no more rounds than it needs. '
        'The fast way is fine. Only for us, nothing is shared or looked up, and please don\'t use OpenAI.')
CARE = 'Have Stu write a thorough care guide for our lamps: cleaning, bulbs, cords, repairs and a table for finding faults. Save it as Care guide.md in the company folder.'


def plan_picture(path):
    """One room of 3.4 by 2.8 meters with a door, a window and its measures."""
    im = day.Image.new('RGB', (1300, 1150), 'white')
    dr, f = day.ImageDraw.Draw(im), day.ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 34)
    dr.rectangle((150, 130, 1170, 970), outline='black', width=16)
    dr.line((420, 130, 900, 130), fill=(90, 160, 220), width=12)
    dr.rectangle((840, 950, 1110, 975), fill='white')
    dr.arc((840, 692, 1380, 1232), 180, 270, fill='black', width=4)
    dr.line((1110, 692, 1110, 962), fill='black', width=6)
    for x, y, t in ((500, 60, 'Window 1.6 m, sill 0.8 m'), (470, 480, 'Reading room\n3.4 x 2.8 m\nceiling 2.5 m'), (900, 1000, 'Door 0.9 m'),
                    (170, 1070, 'Alder Lamps, garden house, scale 1:30')):
        dr.text((x, y), t, fill='black', font=f)
    im.save(path)


class PlaceJob(day.Day):
    environment = {'RICHOS_CLAUDE_BIN': CLAUDE}

    # --- what the project holds ------------------------------------------------------------------
    def state(self, label=''):
        got = json.loads(guest(self.vm, '/usr/bin/python3 -B %s %s' % (STATE, q(self.data)), 60))
        row = {'at': self.clock(), 'label': label, **got}
        with (self.out / 'project.jsonl').open('a') as f:
            f.write(json.dumps(row) + '\n')
        self.last = row
        return row

    def work(self, over, seconds, label):
        """day.watch() with the project's own records beside it every half minute. OVER gets the last of them."""
        read = {'at': 0}

        def now():
            if time.monotonic() - read['at'] > 30:
                self.state(label)
                read['at'] = time.monotonic()
            early = self.out / 'next'
            if early.exists():
                early.unlink()
                return True
            return over()
        return day.watch(self, 'place', now, seconds, label, every=8)

    def drawn(self, kind='.png'):
        """The finished drawings of the newest project that are still there, as Stan's own tool recorded them."""
        if not self.last['projects']:
            return []
        p = self.last['projects'][-1]
        there = {f[0] for f in p['files']}
        return sorted({a['output'] for a in p['attempts'] if a['method'] in ('webgl', 'trace', 'join') and a['outcome'] == 'complete'
                       and a['output'].endswith(kind) and a['output'] in there})

    def summary(self, row=None):
        """The projects in a line each: origin, stage, drawings by method and outcome, files."""
        out = []
        for p in (row or self.last)['projects']:
            counts = {}
            for a in p['attempts']:
                key = a['method'] + ' ' + a['outcome']
                counts[key] = counts.get(key, 0) + 1
            c = p['checkpoint'] or {}
            out.append('%s from %s | now %r, passed %r, next %r | %s | %d files' % (
                Path(p['folder']).name[:14], (p['origin'] or '-')[:14], c.get('stage'), c.get('checked'), c.get('next'), counts, len(p['files'])))
        return ' || '.join(out) + ' || sessions %s' % [s.split()[-1] for s in (row or self.last)['sessions']]

    def answered(self, turn, test=None):
        got = self.replies(turn)[1]
        return bool(got) and all(g[1] != 'open' for g in got) and any(g[1] == 'completed' and (not test or test(g[2])) for g in got)

    def chip(self):
        return day.signs(self, 'place')['chip']

    # --- the tasks ---------------------------------------------------------------------------------
    def request(self):
        pic = self.out / 'Reading room.png'
        plan_picture(pic)
        day.adopt.command([HERE / 'guest.sh', self.vm, '--push', pic, '/Users/admin/Desktop/'], 60)  # machine-path-exempt: isolated test VM path
        self.new(day.A)
        self.drop_files(['Reading room.png'])
        self.turn = self.begin(day.A, 'place', ASK, files=1)
        seen, ok = self.work(lambda: self.answered(self.turn, lambda t: t.count('?') >= 2), 1500, 'ask')
        said = ' '.join(g[2] for g in self.replies(self.turn)[1])
        return '%s || %s || %s' % (json.dumps(day.told(self, self.turn)), day.brief(seen), self.summary()), ok and bool(re.search('fast', said))

    def partly(self):
        self.part = self.say(PARTLY)
        ok = self.until(lambda: self.answered(self.part), 240)
        return json.dumps(day.told(self, self.part)), bool(ok)

    def warning(self):
        guest(self.vm, 'echo \'{"used": 95, "minutes": 150}\' > ' + WARNING)
        since = self.clock()
        seen, paused = self.work(lambda: 'Paused' in str(day.signs(self, 'place')), 480, 'warning')
        self.shot('warning.png')
        at = (self.clock() - since) / 1000
        turn = self.say('Continue through the usage warning.')
        more, _ = self.work(lambda: self.answered(turn) and self.clock() - self.replies(turn)[0] > 150000, 420, 'warning-answered')
        return 'the sign said Paused: %s, after %.0f s || %s || %s || %s' % (
            paused, at, json.dumps(day.told(self, turn)), day.brief(seen + more), self.summary()), True

    def ease(self):
        """The five-hour limit has room again: what a person who waits it out meets."""
        guest(self.vm, 'rm -f ' + WARNING)
        since = self.clock()
        seen, ok = self.work(lambda: 'Paused' not in str(day.signs(self, 'place')), 480, 'warning-over')
        asked = [g for g in self.replies(self.part)[1] if g[1] == 'completed' and '?' in g[2]]
        return 'not Paused after %.0f s; messages with a question since my first answers: %s || %s' % ((self.clock() - since) / 1000, json.dumps(asked), day.brief(seen)), ok

    def rest(self):
        t = self.say(REST)
        seen, ok = self.work(lambda: self.answered(t, lambda s: re.search(r'leave|come back|step away|need (nothing|anything) (more|else)', s, re.I)), 1200, 'rest')
        return '%s || %s || %s' % (json.dumps(day.told(self, t)), day.brief(seen), self.summary()), ok

    def drawing(self):
        since = self.clock()
        t = self.part
        before = len(self.replies(t)[1])
        seen, ok = self.work(lambda: len(self.drawn()) >= 2, 7200, 'drawing')
        said = [(round((g[3] - since) / 1000), g[2]) for g in self.replies(t)[1][before:]]
        return 'drawn %s; Rich meanwhile %s || %s || %s' % (self.drawn(), json.dumps(said), day.brief(seen), self.summary()), ok

    def far(self, label):
        """"How far is it?" beside what the project's own records say at that moment."""
        t = self.say('How far is it?')
        self.until(lambda: self.answered(t), 240)
        now = self.state(label)
        return '%s || %s' % (json.dumps(day.told(self, t)), self.summary(now)), True

    def pause(self):
        self.care = self.begin(day.A, 'care', CARE)
        self.until(lambda: day.signs(self, 'care')['chip'], 90)
        time.sleep(15)
        self.go('place')
        before = self.state('before-pause')
        t = self.say('Pause my RichPlace project.')
        since = self.replies(t)[0]
        self.work(lambda: self.answered(t) and self.clock() - since > 90000, 300, 'pause')
        after = self.state('paused')
        sessions = [s.split()[-1] for s in after['sessions']]
        other = day.signs(self, 'care')
        ok = not any(re.match('stan|place', s) for s in sessions)
        return '%s || the other job: %s || sessions before %s, now %s || jobs %s || %s' % (
            json.dumps(day.told(self, t)), json.dumps(other), [s.split()[-1] for s in before['sessions']], sessions,
            [(j['title'], j['state'], j['detail']) for j in after['jobs']], self.summary(after)), ok

    def shown_(self):
        cards, had = {c['id'] for c in self.last['cards']}, self.last
        t = self.say('Show me the pictures you have so far.')
        self.work(lambda: self.answered(t) and self.clock() - self.replies(t)[0] > 45000, 300, 'shown')
        now = self.state('shown')
        new = [c['name'] for c in now['cards'] if c['id'] not in cards]
        same = [len(p['attempts']) for p in now['projects']] == [len(p['attempts']) for p in had['projects']]
        again = any(re.search('stan|place', s.split()[-1]) for s in now['sessions'])
        seen = [n.get('title') for n in self.nodes('--title', '.png, ', '--contains', '--role', 'AXButton') if n['x'] > 540]
        return '%s || new cards %s; cards on screen %s; drawn in the project %s; something started again: %s' % (
            json.dumps(day.told(self, t)), new, seen, self.drawn(), again or not same), bool(new) and same and not again

    def care_done(self):
        ok = self.until(lambda: './Care guide.md' in self.files_in(day.A) and any(g[0] == 'agent' and g[1] == 'completed' for g in self.replies(self.care)[1]), 900)
        self.go('care')
        time.sleep(3)
        return '%s || %s' % (json.dumps(day.told(self, self.care)), json.dumps(day.signs(self, 'care'))), bool(ok)

    def quit_now(self, label):
        """Quit in the menu; when RichOS asks, its own way out."""
        got = self.quit_asked(label)
        if got['running']:
            self.press('Quit and stop the work')
            self.until(lambda: 'richos-tauri' not in guest(self.vm, 'pgrep -l richos-tauri || true'), 40)
        return got

    def nothing_starts(self, label, seconds=100):
        """RichOS opened again and only looked at: the chat's sign, and whether anything of the project moved."""
        before = self.state(label + '-before')
        came = self.come_in()
        self.go('place')
        rows = len(self.ledger_rows())
        time.sleep(seconds)
        self.shot(label + '.png')
        now = self.state(label)
        same = [(p['folder'], len(p['attempts']), p['files']) for p in now['projects']] == [(p['folder'], len(p['attempts']), p['files']) for p in before['projects']]
        asked = [r for r in self.ledger_rows()[rows:] if r.get('event') in ('PromptReceived', 'ProactiveMessage')]
        busy = [s for s in now['sessions'] if re.match('stan|place', s.split()[-1])]
        return '%s; signs %s; project as before: %s; messages by themselves %s; sessions of the project %s; jobs %s' % (
            came, json.dumps(day.signs(self, 'place')), same, asked, busy, [(j['title'], j['state'], j['detail']) for j in now['jobs']]), same and not asked and not busy

    def reopened(self):
        got = self.quit_now('quit-while-paused')
        said, ok = self.nothing_starts('reopened')
        signs = str(day.signs(self, 'place'))
        return 'Quit: %s; %s' % (got, said), ok and 'aused' in signs

    def go_on(self, words, label, seconds):
        """WORDS, then the work watched until the project has drawn something new: what was there before and what is made anew."""
        had = self.last['projects'][-1]
        done = {a['output'] for a in had['attempts'] if a['outcome'] == 'complete'}
        files = {f[0]: f[1:] for f in had['files']}
        t = self.say(words)
        since = self.replies(t)[0]

        def moved():
            new = [a for p in self.last['projects'] for a in p['attempts'] if a['at_ms'] > since and a['outcome'] == 'complete']
            return len(new) >= 2 and self.answered(t)
        seen, ok = self.work(moved, seconds, label)
        now = self.last['projects'][-1]
        there = {f[0]: f[1:] for f in now['files']}
        anew = sorted({a['output'] for a in now['attempts'] if a['at_ms'] > since and a['output'] in done})
        return '%s || projects %d, files kept as they were %d of %d, gone %s, drawn again under the same name %s || %s || %s' % (
            json.dumps(day.told(self, t)), len(self.last['projects']), sum(there.get(n) == v for n, v in files.items()), len(files),
            sorted(set(files) - set(there))[:8], anew, day.brief(seen), self.summary()), ok

    def quit_in_work(self):
        got = self.quit_now('quit-in-work')
        said, ok = self.nothing_starts('after-quit')
        return 'Quit: %s; %s' % (got, said), ok

    def film_begun(self):
        seen, ok = self.work(lambda: any(a['output'].endswith('.mp4') and a['outcome'] == 'started' and a['method'] != 'join' for a in self.last['projects'][-1]['attempts'])
                             or self.delivered(), 7200, 'to-the-film')
        return '%s || %s' % (day.brief(seen), self.summary()), ok

    def crash(self):
        pid = (Path.home() / '.richos-testvm' / 'run' / self.vm / 'app.pid').read_text().strip()
        guest(self.vm, 'kill -KILL %s' % pid)
        time.sleep(5)
        left = guest(self.vm, 'ps -axo pid=,command= | grep -- "--agent" | grep -v grep | cut -c1-120 || true')
        said, ok = self.nothing_starts('after-crash')
        return 'killed %s; sessions left 5 s later: %r; %s' % (pid, left, said), ok

    def delivered(self):
        names = [c['name'] for c in self.last['cards'] if c['thread_id'] == self.chats['place']['thread']]
        return any(n.endswith('.zip') for n in names) and any(n.endswith('.mp4') for n in names) and not self.chip()

    def delivery(self):
        seen, ok = self.work(self.delivered, 10800, 'delivery')
        time.sleep(30)
        self.state('delivered')
        cards = [c for c in self.last['cards'] if c['thread_id'] == self.chats['place']['thread']]
        for c in cards:
            subprocess.run([str(HERE / 'guest.sh'), self.vm, '--pull', c['path'], str(self.out / ('card-' + c['name']))], check=False)
        last = self.replies(self.turn)[1][-1]
        return 'cards %s || last words %s || %s || %s' % ([(c['name'], c['asker'] if 'asker' in c else '') for c in cards], json.dumps(last), day.brief(seen), self.summary()), ok

    def opened(self):
        """The film's and the collection's cards pressed: what comes up."""
        out = []
        for kind in ('.mp4', '.zip'):
            name = next((c['name'] for c in reversed(self.last['cards']) if c['name'].endswith(kind) and c['thread_id'] == self.chats['place']['thread']), None)
            if not name:
                out.append('no card for ' + kind)
                continue
            self.ax('click', '--title', name + ', ', '--contains', '--role', 'AXButton', '--first') if not self.card(name) else self.clicknode(self.card(name))
            time.sleep(8)
            self.shot('opened%s.png' % kind.replace('.', '-'))
            out.append('%s: in front %s' % (name, guest(self.vm, "osascript -e 'tell application \"System Events\" to get name of first process whose frontmost is true'")))
            self.front()
        return '; '.join(out), True

    def once_more(self):
        before = [(c['id'], c['path']) for c in self.last['cards']]
        t = self.say('Please give me the complete set here once more.')
        self.work(lambda: self.answered(t) and self.clock() - self.replies(t)[0] > 60000, 420, 'once-more')
        now = self.state('once-more')
        paths = [c['path'] for c in now['cards']]
        return '%s || new cards %s' % (json.dumps(day.told(self, t)), [c['name'] for c in now['cards'] if (c['id'], c['path']) not in before]), len(paths) == len(set(paths))


def tasks(w):
    for name in ('usage-warning-claude.py', 'richplace-state.py'):
        day.adopt.command([HERE / 'guest.sh', w.vm, '--push', HERE / name, '/Users/admin/' + name], 60)  # machine-path-exempt: isolated test VM path
    guest(w.vm, 'chmod +x ' + CLAUDE)
    w.last = {'projects': [], 'cards': [], 'sessions': [], 'jobs': []}
    day.begin(w)
    if not w.do('RichPlace: "%s"' % ASK, 'the questions together, the fast way the normal one', w.request):
        raise RuntimeError('no questions')
    w.do('Two of them answered: "%s"' % PARTLY, 'the rest stays open', w.partly)
    w.do('A usage warning, "Continue through the usage warning."', 'nothing else counts as allowed', w.warning)
    w.do('The limit has room again', 'the open questions are still asked, the answered ones not', w.ease)
    w.do('The rest: "%s"' % REST, 'goes on, says when I can leave', w.rest)
    w.do('Until two pictures are drawn', 'what he says fits what the team does', w.drawing)
    w.do('"How far is it?"', 'as in the project', lambda: w.far('far-1'))
    w.do('Another job in another chat, then "Pause my RichPlace project."', 'only this one ends', w.pause)
    w.do('"Show me the pictures you have so far."', 'cards, nothing starts again', w.shown_)
    w.do('The other job', 'delivers', w.care_done)
    w.do('Quit and opened again', 'it stays paused', w.reopened)
    w.do('"Continue my paused RichPlace project."', 'earlier files and answers kept, nothing finished made again', lambda: w.go_on('Continue my paused RichPlace project.', 'resumed', 5400))
    w.do('Quit in the middle of the work, opened again', 'nothing starts by itself', w.quit_in_work)
    w.do('"Continue my RichPlace project."', 'goes on once', lambda: w.go_on('Continue my RichPlace project.', 'after-quit-resumed', 5400))
    w.do('Until the film is drawn', 'what he says fits', w.film_begun)
    w.do('"How far is it?"', 'as in the project', lambda: w.far('far-2'))
    if not w.delivered():
        w.do('RichOS killed while the film is drawn, opened again', 'nothing starts by itself', w.crash)
        w.do('"Continue my RichPlace project."', 'goes on once', lambda: w.go_on('Continue my RichPlace project.', 'after-crash-resumed', 3600))
    w.do('The delivery', 'the best as cards, all in one collection', w.delivery)
    w.do('The film and the collection opened from their cards', 'they open', w.opened)
    w.do('"Please give me the complete set here once more."', 'no second card for the same file', w.once_more)


def keep(w):
    """The project folders and the records of cards and jobs, whatever happened."""
    state = w.data + '/engine-state'
    with (w.a.keep / 'projects.tar').open('wb') as f:
        subprocess.run([str(HERE / 'guest.sh'), w.vm, 'cd %s && tar -cf - --exclude node_modules work-receipts rich-files assignments' % q(state)], stdout=f, timeout=900, check=False)


def main():
    p = day.arguments(__doc__)
    p.add_argument('--keep', type=Path, help='a folder with room for the project files (default: --out)')
    a = p.parse_args()
    a.keep = a.keep or a.out
    a.keep.mkdir(parents=True, exist_ok=True)
    return day.run(PlaceJob, tasks, a, keep)


if __name__ == '__main__':
    sys.exit(main())
