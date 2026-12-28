#!/usr/bin/env python3
"""computer-card-walk.py - how soon after Send does "Let Rich use your Mac for this job?" stand?

Run by run-walk.py, which holds one guest for this run only and removes it, once with the candidate and
once with the build before:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT -- \\
      computer-card-walk.py --out DIR --expect-sha SHA [--steps open,ask,used,new,ask-new,paste]

  open     the first message after a start, in the chat RichOS opened: the note job
  ask      an ordinary question in the chat a job ran in
  used     a second job in that chat: the last-line job
  new      the note job in a new chat, with the app in use
  ask-new  an ordinary question in a new chat
  paste    RichOS opened again, its home screen left, the note job pasted into the box and sent at once

The note job reads the public python.org releases page in Safari and writes a note in TextEdit. The
last-line job adds one line to the open TextEdit document. Both end on this guest: nothing is sent to
anyone. The card is allowed once, the macOS screen permission question behind it too, and the job must end
right: what stands in TextEdit is read and the receipt must reach the conversation. One card per job.

Every time is on the guest's own clock, from Return pressed as a keyboard presses it (send-clock.swift):
  received  the app's ledger has the message
  rich      the message is in Rich's Claude session
  asked     it is sorted and Rich's model is asked
  begin     Rich has called for the Mac
  native    the app starts on the card
  card      the card is on screen
and for a question the first word of the answer. `rows.json` holds them all, `app.log` the app's own log with
a time on every line (RICHOS_HOP_TRACE=1 names what held a message). Exit 0 only when every job ended right
with one card and every question was answered. Whether a time is good enough is the reader's to say
(--limit SECONDS makes a later card a failure). Added with the fix for the late card, 2026-12-28.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest, relaunch  # noqa: E402

_spec = importlib.util.spec_from_file_location('stu_reminder_walk', HERE / 'stu-reminder-walk.py')
stu = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(stu)
StepFailed = stu.StepFailed

STEPS = ['open', 'ask', 'used', 'new', 'ask-new', 'paste']
PAGE = 'https://www.python.org/downloads/macos/'
NOTE = ("From the Python Mac releases page open in Safari, draft IT a short note in the open TextEdit document comparing the two "
        "most recent stable Python branches with each one's latest version, release date, minimum macOS, installer size and "
        "release page URL, without downloading anything.")
LINE = 'Add a last line saying "Checked by Dana on Friday" to the delivery plan that is open in TextEdit. Leave the rest as it is.'
KEPT = 'Delivery plan\nPallets leave on Tuesday.\nThe dock opens at 7 am.'
# Every line the app writes, with the guest's time on it.
STAMP = ('import sys,time\n'
         'f=open(sys.argv[1],errors="replace");o=open(sys.argv[2],"a",buffering=1);part=""\n'
         'while True:\n'
         '    s=f.readline()\n'
         '    if not s: time.sleep(.01);continue\n'
         '    part+=s\n'
         '    if part.endswith("\\n"): o.write("%d %s"%(time.time()*1000,part));part=""\n')
# The Claude Code records under the walk's home since a moment: [ms, type, tools, text of a user row].
RECORDS = r'''
import datetime,json,pathlib,sys
since=float(sys.argv[2]);out=[]
for p in pathlib.Path(sys.argv[1]).rglob('*.jsonl'):
    for line in open(p,errors='replace'):
        try: r=json.loads(line)
        except Exception: continue
        if not r.get('timestamp'): continue
        at=datetime.datetime.fromisoformat(r['timestamp'].replace('Z','+00:00')).timestamp()*1000
        if at<since: continue
        m=r.get('message') if isinstance(r.get('message'),dict) else {}
        b=m.get('content');b=b if isinstance(b,list) else [{'type':'text','text':str(b or r.get('content') or '')}]
        out.append([at,r.get('type'),[x.get('name') for x in b if isinstance(x,dict) and x.get('type')=='tool_use'],
            ''.join(str(x.get('text') or '') for x in b if isinstance(x,dict))[:6000] if r.get('type') in ('user','queue-operation') else '',p.stem])
print(json.dumps(sorted(out)))
'''


def note_problem(text):
    """What the note job got wrong in TEXT, or None."""
    pages = set(re.findall(r'python\.org/downloads/release/python-3\d+', text))
    for want, there in (('two release pages', len(pages) == 2), ('two versions', len(set(re.findall(r'\b3\.\d+\.\d+\b', text))) >= 2),
                        ('the minimum macOS', '10.' in text or re.search(r'macOS\D{0,20}1\d', text)),
                        ('the installer sizes', len(re.findall(r'\d+(?:\.\d+)?\s*MB', text)) >= 2),
                        ('the release dates', len(re.findall(r'20\d\d', text)) >= 1)):
        if not there:
            return 'the note lacks ' + want
    return None


def line_problem(text):
    """What the last-line job got wrong in TEXT, or None."""
    lines = [l.strip() for l in text.strip().splitlines() if l.strip()]
    want = KEPT.splitlines() + ['Checked by Dana on Friday']
    if [l.rstrip('.') if i == len(lines) - 1 else l for i, l in enumerate(lines)] != want:
        return 'the document is not the old one with the new last line: %r' % text
    return None


def times(sent, panel, ledger, records, log, text, job):
    """Milliseconds from SENT for each stage of the message TEXT; None for a stage that was not seen."""
    row, turn = {'received': None, 'rich': None, 'asked': None}, None
    for r in ledger:
        if r.get('event') == 'PromptReceived' and r.get('text') == text and r['at'] >= sent:
            row['received'], turn = r['at'] - sent, r['turn_id']
            break
    mine = [r for r in records if r[0] >= sent]
    rich = next((r for r in mine if r[1] == 'user' and text in r[3]), None)
    if rich:
        row['rich'] = round(rich[0] - sent)
        asked = next((r for r in mine if r[1] == 'api-request' and r[0] >= rich[0]), None)
        row['asked'] = asked and round(asked[0] - sent)
    if job:
        begin = next((r for r in mine if any('richos_vision__begin' in t for t in r[2])), None)
        row['begin'] = begin and round(begin[0] - sent)
        ended = next(((at, int(m.group(1))) for at, line in log if at >= sent for m in [re.search(r'\[richvision\] "begin" (\d+) ms', line)] if m), None)
        row['native'] = ended and round(ended[0] - ended[1] - sent)
        row['card'] = panel and panel - sent
    else:
        turns, first, end = {turn}, None, None
        for r in ledger:
            if r.get('event') == 'TurnReplayed' and r.get('turn_id') in turns:
                turns.add(r.get('by_turn_id'))
            elif r.get('event') == 'AssistantDelta' and r.get('turn_id') in turns and str(r.get('text') or '').strip():
                first = first or r['at']
            elif r.get('event') == 'TurnCompleted' and r.get('turn_id') in turns:
                end = r['at']
        row['first_word'], row['answered'] = first and first - sent, end and end - sent
    row['classifier'] = ['%d %s' % (at - sent, line.split('classifier ', 1)[1]) for at, line in log if 0 <= at - sent < 30000 and '[richos] classifier ' in line]
    return row


class CardWalk(stu.StuReminderWalk):
    def __init__(self, a):
        super().__init__(a)
        self.tools = self.payload + '/card'
        self.rows, self.count = [], 0

    def push(self, source, name):
        stu.command_walk.command([HERE / 'guest.sh', self.vm, '--push', source, self.tools + '/' + name], 120)

    def osa(self, text):
        return guest(self.vm, 'osascript -e ' + shlex.quote('tell application "System Events" to ' + text), 40)

    def ready(self):
        self.identity()
        guest(self.vm, 'test "$(sysctl -n kern.hv_vmm_present)" = 1 && mkdir -p ' + shlex.quote(self.tools))
        self.push(self.clock_tool(), 'send-clock')
        self.push(HERE / 'tcc-grant.py', 'tcc-grant.py')
        app = guest(self.vm, 'find %s -maxdepth 1 -name "*.app" -print' % shlex.quote(self.payload)).splitlines()[0]
        # The grants a person gives RichVision in System Settings before its first job.
        print(guest(self.vm, 'cd %s && chmod +x send-clock && /usr/bin/python3 tcc-grant.py %s --service ScreenCapture --service Accessibility '
                    '--service PostEvent --service ListenEvent' % (shlex.quote(self.tools), shlex.quote(app)), 60), flush=True)
        print(self.first_run(), flush=True)
        if not self.a.fresh_login:
            # A Mac whose Claude login has been used knows which account it is; the guest's copied login does not until
            # Claude Code has asked once, and RichOS prepares nothing ahead for an account it cannot name.
            guest(self.vm, 'cd %s && HOME=%s CLAUDE_CONFIG_DIR=%s /Users/admin/.local/bin/claude -p --model haiku --no-session-persistence "Say ok." </dev/null' % (
                shlex.quote(self.tools), shlex.quote(self.home), shlex.quote(self.home + '/.claude')), 120)
        self.start()
        print(self.after_relaunch(), flush=True)
        self.wait_for('Message to Rich', role='AXTextArea')

    def start(self):
        up = relaunch(self.vm, environment={'RICHOS_HOP_TRACE': '1'})
        self.pid = up['pid']
        guest(self.vm, 'cd %s && nohup /usr/bin/python3 -c %s %s app.log >/dev/null 2>&1 </dev/null &' % (
            shlex.quote(self.tools), shlex.quote(STAMP), shlex.quote(up['log'])))

    def at_home(self):
        """RichOS opened again and standing on its home screen, the pages of the job already open."""
        self.start()
        time.sleep(12)
        self.shot('paste-home.png')

    def leave_home(self):
        stu.command_walk.command([HERE / 'ax.sh', self.vm, '--key', '36'])
        for _ in range(20):  # the box takes the text as soon as it is there
            try:
                return self.type_into(NOTE, '--role', 'AXTextArea', '--title', 'Message to Rich')
            except StepFailed:
                time.sleep(.2)
        raise StepFailed('NOT TESTED: the message box did not appear')

    def clock_tool(self):
        tool = self.out / 'send-clock'
        subprocess.run(['xcrun', 'swiftc', '-O', '-target', 'arm64-apple-macos14.0', str(HERE / 'send-clock.swift'), '-o', str(tool)], check=True, timeout=600)
        return tool

    def front(self):
        self.osa('set frontmost of process "RichOS" to true')
        time.sleep(1)

    def document(self, text):
        """TextEdit with one document that holds TEXT; Safari with the releases page, once."""
        self.count += 1
        name = 'Note%d.txt' % self.count
        if self.count > 1:
            self.osa('tell process "TextEdit" to click menu item "Quit TextEdit" of menu 1 of menu bar item "TextEdit" of menu bar 1')
            time.sleep(2)
        guest(self.vm, 'cd %s && printf %%s %s > %s && open -a TextEdit %s' % (shlex.quote(self.tools), shlex.quote(text), name, name), 60)
        if self.count == 1:
            guest(self.vm, 'open -a Safari ' + PAGE, 60)
            end = time.monotonic() + 60
            while 'ython' not in guest(self.vm, """osascript -e 'tell application "System Events" to tell process "Safari" to get name of window 1' 2>/dev/null || true"""):
                if time.monotonic() > end:
                    raise StepFailed('NOT TESTED: the releases page did not open')
                time.sleep(1)
            self.osa('tell process "Safari" to set position of window 1 to {35, 46}')
            self.osa('tell process "Safari" to set size of window 1 to {1250, 900}')
        time.sleep(2)
        self.front()

    def written(self):
        return self.osa('tell process "TextEdit" to get value of text area 1 of scroll area 1 of window 1')

    def ledger(self):
        return [json.loads(l) for l in guest(self.vm, 'cat ' + shlex.quote(self.data + '/conversation-ledger.jsonl'), 60).splitlines() if l.startswith('{')]

    def log(self):
        rows = guest(self.vm, 'cat ' + shlex.quote(self.tools + '/app.log'), 60).splitlines()
        return [(int(l.split(' ', 1)[0]), l.split(' ', 1)[1]) for l in rows if re.match(r'\d+ ', l)]

    def receipts(self):
        return int(guest(self.vm, "cd %s && { find . -path '*/messages/*/*/rich.jsonl' -type f -exec cat {} + | grep -c '\"from\":\"richvision\"' || true; }" % shlex.quote(self.home), 60) or 0)

    def screen_consent(self):
        """macOS's own question about reading the screen, allowed once it is there."""
        self.shot('system-consent.png')
        seen = subprocess.run([str(HERE.parent / 'qa/ocr-find.sh'), 'requesting to bypass|system private window|directly access your',
                               str(self.out / 'system-consent.png'), '--show', '--quiet'], timeout=60, capture_output=True, text=True).stdout
        if 'requesting to bypass' not in seen and 'private window' not in seen:
            return False
        # The guest's display is 1680 x 1050 (run-walk.py), and macOS centers this alert with Allow at one place.
        stu.command_walk.command([HERE / 'pointer-drag.sh', self.vm, '840,433', '840,433', '--as-is'], 60)
        time.sleep(1)
        return True

    def send_text(self, text, card, paste=False):
        if paste:
            self.leave_home()
        else:
            self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
            time.sleep(self.a.writing)
        done = subprocess.run([str(HERE / 'guest.sh'), self.vm, shlex.quote(self.tools + '/send-clock') + ' %d 500 %d' % (self.pid, 90 if card else 0)],
                              capture_output=True, text=True, timeout=150)
        said = [json.loads(l) for l in done.stdout.splitlines() if l.startswith('{')]
        if not said:
            raise StepFailed('Return was not pressed: ' + done.stderr[-300:])
        return said[0]['sent_ms'], next((s['panel_ms'] for s in said if 'panel_ms' in s), None)

    def measured(self, step, sent, panel, text, job):
        records = json.loads(guest(self.vm, '/usr/bin/python3 -c %s %s %d' % (shlex.quote(RECORDS), shlex.quote(self.home + '/.claude/projects'), sent), 60) or '[]')
        row = {'step': step, 'chat': self.chat(text), **times(sent, panel, self.ledger(), records, self.log(), text, job)}
        self.rows.append(row)
        (self.out / 'rows.json').write_text(json.dumps(self.rows, indent=1) + '\n')
        (self.out / ('%s-%d-records.json' % (step, len(self.rows)))).write_text(json.dumps(records) + '\n')
        return row

    def chat(self, text):
        """Which conversation took TEXT, counted from 1: a step for a new chat must not have gone into the old one."""
        threads, at = [], None
        for r in self.ledger():
            if r.get('event') == 'PromptReceived' and r.get('source') == 'text':
                if r['thread_id'] not in threads:
                    threads.append(r['thread_id'])
                if r.get('text') == text:
                    at = threads.index(r['thread_id']) + 1
        return at

    def new_chat(self):
        self.ax('click', '--title', 'New chat in Acme', '--first')
        time.sleep(1)

    def job(self, step, note):
        paste = step == 'paste'
        if paste:
            self.at_home()
        self.document('' if note else KEPT)
        text = NOTE if note else LINE
        before, began = self.receipts(), time.monotonic()
        sent, panel = self.send_text(text, True, paste)
        if panel is None:
            self.shot(step + '-no-card.png')
            self.measured(step, sent, panel, text, True)
            raise StepFailed('no card within 90 s')
        self.shot(step + '-card.png')
        self.screen_consent()
        self.press('Allow once', contains=False)
        problem = note_problem if note else line_problem
        wrong, second = 'not read', False
        while time.monotonic() - began < 300:
            time.sleep(2)
            if self.present('Allow once'):
                second = True
                break
            if self.receipts() > before:
                break
        written = self.written()
        (self.out / (step + '-document.txt')).write_text(written)
        wrong = 'a second card' if second else problem(written)
        if not wrong and self.receipts() == before:
            wrong = 'no receipt within 300 s'
        time.sleep(12)  # Rich tells the person; the next step starts from a chat at rest
        self.shot(step + '-end.png')
        row = self.measured(step, sent, panel, text, True)
        row['job_wrong'] = wrong
        (self.out / 'rows.json').write_text(json.dumps(self.rows, indent=1) + '\n')
        return row

    def ask(self, step):
        self.front()
        text = 'What is %d plus %d? Just the number.' % (40 + self.count, 17 + len(self.rows))
        sent, _ = self.send_text(text, False)
        row = {}
        for _ in range(30):
            time.sleep(2)
            if any(r.get('event') == 'TurnCompleted' and r['at'] > sent for r in self.ledger()):
                break
        time.sleep(1)
        row = self.measured(step, sent, None, text, False)
        return row


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True, help='the commit the bundle under test was built from')
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--limit', type=float, help='seconds from Send within which every card must stand')
    p.add_argument('--writing', type=float, default=6,
                   help='seconds the message stands in the box before Send: a person needs at least that to write it')
    p.add_argument('--fresh-login', action='store_true', help='a Claude login that has never been used on this Mac')
    p.add_argument('--relaunch-within', type=float, default=130)
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('a step is one of ' + ', '.join(STEPS))
    walk, bad, chats = CardWalk(a), [], []
    try:
        walk.ready()
        for step in steps:
            if step in ('new', 'ask-new'):
                walk.front()
                walk.new_chat()
            row = walk.ask(step) if step.startswith('ask') else walk.job(step, step != 'used')
            print(json.dumps(row), flush=True)
            chats.append(row['chat'])
            if step in ('new', 'ask-new', 'paste') and row['chat'] in chats[:-1]:
                bad.append(step + ': the message went into an old chat')
            if step.startswith('ask') and row.get('first_word') is None:
                bad.append(step + ': not answered')
            if row.get('job_wrong'):
                bad.append('%s: %s' % (step, row['job_wrong']))
            if a.limit and not step.startswith('ask') and row['card'] > a.limit * 1000:
                bad.append('%s: the card stood after %.2f s' % (step, row['card'] / 1000))
    except (StepFailed, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        bad.append(str(exc))
        try:
            walk.shot('failed.png')
        except Exception:  # noqa: BLE001 - the failure above is the one to report
            pass
    finally:
        try:
            (a.out / 'app.log').write_text(''.join('%d %s\n' % row for row in walk.log()))
            (a.out / 'ledger.jsonl').write_text('\n'.join(json.dumps(r) for r in walk.ledger()) + '\n')
        except Exception as exc:  # noqa: BLE001
            print('evidence not kept: %s' % exc, flush=True)
    for line in bad:
        print('WRONG ' + line, flush=True)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
