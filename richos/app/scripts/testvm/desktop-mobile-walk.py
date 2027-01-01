#!/usr/bin/env python3
"""desktop-mobile-walk.py — the desktop app and RichConnect, end to end, through RichConnect for RichOS.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT -- \\
      desktop-mobile-walk.py --out DIR --expect-sha SHA [--iphone STEPS_DIR] [--steps a,b,c]

THE QUESTION (CEO, 2026-12-12): do the parts between the desktop app and the mobile app still work
as they are supposed to? Asked of a published build in the guest, never on the host's screen (CEO
§65), over the managed route every user gets without a VPN (RichConnect for RichOS, `phone/connect`),
so no tailnet join is needed. Two phones, one after the other (the Mac keeps one paired phone):

  * the headless phone: the production client (`richos/mobile/core/client.js`) driven by
    `qa/phone-client.mjs` on the host, over the public Connect address with the system trust store;
  * with --iphone, the physical test iPhone: the Release test copy (dev.richos.connect.perf), driven
    through its real controls by `rios device run` (`qa/phone-ios.py`), never the CEO's own app.

STEPS (each records PASS or FAIL with its evidence in --out/report.json; a step whose
prerequisite failed is SKIPPED, never run against a wrong state):
  identity        the running app says it was built from --expect-sha
  first-run       memory setup declined, the company "Acme" with a folder, the first conversation
  connect         Settings -> Use Rich from your phone -> RichConnect for RichOS -> Set up; the Mac
                  says it is connected and draws a pairing address on the Connect domain
  pair            the headless phone opens that address; its six words are compared with the six
                  the Mac draws; both sides press They match; the card reads Connected
  phone-to-mac    a message written on the phone reaches Rich on the Mac (the ledger's turn, the Mac's
                  screen) and his complete reply reaches the phone
  mac-to-phone    a message typed on the Mac, and Rich's reply, reach the phone's conversation
  mac-forget      Forget this phone on the Mac; the phone's next message is refused
  iphone-pair     (--iphone) a fresh code; the iPhone enters it, its six words are compared with the
                  Mac's while it holds, both sides press They match
  iphone-send     (--iphone) a message from the iPhone, Rich's reply shown on the iPhone and the Mac
  iphone-receive  (--iphone) a message typed on the Mac and Rich's reply shown on the iPhone
  iphone-forget   (--iphone) Forget on the iPhone (local by design: it asks the person to revoke on
                  the Mac too); the iPhone is back on its pairing screen; the Mac then forgets it
  connect-off     Turn off RichConnect for RichOS on the Mac (its remote address is removed)

Exit 0 when every step that ran passed. The app is quit by run-walk.py's stop.sh (CEO §54).
"""
import argparse
import glob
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
QA = HERE.parent / 'qa'
MOBILE = HERE.parents[2] / 'mobile'
sys.path.insert(0, str(HERE))
from relaunch import guest  # noqa: E402
import axwait  # noqa: E402


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


adopt = load('adopt_walk', HERE / 'adopt-walk.py')
StepFailed = adopt.StepFailed
command = adopt.command
turn_states = load('wait_turn', QA / 'wait-turn.py').turn_states

STEPS = ['identity', 'first-run', 'connect', 'pair', 'phone-to-mac', 'mac-to-phone', 'mac-forget',
         'iphone-pair', 'iphone-send', 'iphone-receive', 'iphone-forget', 'connect-off']
NEEDS = {'connect': ['first-run'], 'pair': ['connect'], 'phone-to-mac': ['pair'], 'mac-to-phone': ['pair'],
         'mac-forget': ['pair'], 'iphone-pair': ['connect'], 'iphone-send': ['iphone-pair'],
         'iphone-receive': ['iphone-pair'], 'iphone-forget': ['iphone-pair'], 'connect-off': ['connect']}
CLOSED = ('TurnCompleted', 'TurnInterrupted', 'TurnStopped', 'TurnFailed')
# Each message asks for a word written backwards, so the reply can be told from the message by text
# alone, on a screen that shows both.
ASK = 'Spell the word {w} backwards in capital letters and reply with only that.'
WORDS = {'headless-phone': 'meadow', 'headless-mac': 'lantern', 'iphone': 'orchard', 'iphone-mac': 'harbor'}
CONNECT_LINK = re.compile(r'https://c-[0-9a-f]{32}-g\d+\.richos\.ceo/#pair=[A-Za-z0-9_-]+')
TAILNET_LINK = re.compile(r'https://[a-z0-9.-]+\.ts\.net(?::\d+)?/?#pair=[A-Za-z0-9_-]+')
APPLE_TEAM_STORE = '/Volumes/E1TB/caches/richos-native-ios/physical-store'


def backwards(word):
    return word[::-1].upper()


class Walk(adopt.Walk):
    def __init__(self, a):
        super().__init__(a)
        self.phone_file = self.out / 'headless-phone.json'  # the headless phone's own test key, 0600
        self.iphone_dir = Path(a.iphone) if a.iphone else None
        self.ledger = self.data + '/conversation-ledger.jsonl'
        self.link_re = TAILNET_LINK if a.route == 'tailnet' else CONNECT_LINK
        self.route_title = 'Use Tailscale' if a.route == 'tailnet' else 'RichConnect for RichOS'
        self.setup_title = 'Set my phone up' if a.route == 'tailnet' else 'Set up RichConnect for RichOS'
        self.tailscale_was = None  # the iPhone's own Tailscale switch before this run, put back after

    # --- the Mac's side ---------------------------------------------------------------------------
    def dialog_text(self, max_nodes='250'):
        try:
            rows = [r for r in self.ax('tree', '--in', 'dialog', '--max', max_nodes) if not r.get('meta')]
        except StepFailed as exc:
            if not axwait.ask_again(exc, 'tree'):
                raise
            return ''
        return '\n'.join(str(r.get(k, '')) for r in rows for k in ('title', 'desc', 'value'))

    def window_text(self):
        try:
            rows = [r for r in self.ax('tree', '--max', '1500') if not r.get('meta')]
        except StepFailed as exc:
            if not axwait.ask_again(exc, 'tree'):
                raise
            return ''
        return '\n'.join(str(r.get(k, '')) for r in rows for k in ('title', 'desc', 'value'))

    def open_sheet(self):
        """The phone sheet, opened fresh (a settled card does not poll)."""
        for _ in range(2):
            try:
                self.press('Close', contains=False)
            except StepFailed:
                break
        self.press('Settings', role='AXPopUpButton')
        self.press('Use Rich from your phone')
        time.sleep(2)

    def wait_dialog(self, wants, seconds=60, name=None):
        end = time.monotonic() + seconds
        text = ''
        while time.monotonic() < end:
            text = self.dialog_text()
            if all(w in text for w in wants):
                break
            time.sleep(2)
        if name:
            (self.out / (name + '.txt')).write_text(text + '\n')
            self.shot(name + '.png')
        missing = [w for w in wants if w not in text]
        if missing:
            raise StepFailed('the phone sheet never said %s; it said:\n%s' % (json.dumps(missing), text[-1500:]))
        return text

    def pairing_link(self, seconds=90):
        end = time.monotonic() + seconds
        text = ''
        while time.monotonic() < end:
            text = self.dialog_text()
            m = self.link_re.search(text)
            if m:
                return m.group(0), text
            time.sleep(2)
        raise StepFailed('no pairing address (%s) within %d s; the sheet said:\n%s' % (self.a.route, seconds, text[-1500:]))

    def mac_words(self, phone_words, seconds=60):
        """The Mac's sheet once it draws the six words for the phone that reached it, or its last
        reading at the deadline. Waited for by the phone's own words: the sheet's standing note
        already says "press They do not match", so that text proves nothing is drawn (the
        2026-12-12 Connect run compared the note, 2.5 s in, and answered They do not match)."""
        end = time.monotonic() + seconds
        text = ''
        while time.monotonic() < end:
            text = self.dialog_text()
            if self.same_six(phone_words, text):
                break
            time.sleep(1)
        return text

    @staticmethod
    def same_six(words, text):
        """All six words, in order, in the text the Mac draws. A word can come twice, so each is looked for after the one before."""
        at = 0
        for w in words:
            at = text.find(w, at) + len(w) if text.find(w, at) >= 0 else -1
            if at < 0:
                return False
        return len(words) == 6

    def press_mac(self, title):
        end = time.monotonic() + 40
        while True:
            try:
                self.ax('click', '--title', title, '--role', 'AXButton', '--in', 'dialog', '--first')
                return
            except StepFailed:
                if time.monotonic() >= end:
                    raise StepFailed('the Mac never offered "%s"' % title)
                time.sleep(1)

    def ledger_rows(self):
        text = guest(self.vm, 'cat ' + shlex.quote(self.ledger) + ' 2>/dev/null || true', 60)
        return [json.loads(r) for r in text.splitlines() if r.startswith('{')]

    def turn_for(self, text, after_ms, seconds):
        """The turn that carried TEXT and started after AFTER_MS, waited for until it closed:
        (turn id, state, reply, its channel rows)."""
        end = time.monotonic() + seconds
        tid = None
        while time.monotonic() < end:
            rows = self.ledger_rows()
            for t_id, t in turn_states(rows).items():
                if t['start'] > after_ms and text.strip() in t['prompt']:
                    tid = t_id
            if tid:
                reply, state = [], 'open'
                for r in rows:
                    if r.get('turn_id') != tid:
                        continue
                    if r.get('event') == 'AssistantDelta':
                        reply.append(str(r.get('text') or ''))
                    elif r.get('event') in CLOSED:
                        state = r['event'][len('Turn'):].lower()
                if state != 'open':
                    events = sorted({r.get('event') for r in rows if r.get('turn_id') == tid})
                    return tid, state, ''.join(reply), events
            time.sleep(2)
        raise StepFailed('no finished turn carrying %r within %d s (turn %s)' % (text, seconds, tid))

    def type_on_mac(self, text):
        self.type_into(text, '--role', 'AXTextArea', '--title', 'Message to Rich')
        command([HERE / 'ax.sh', self.vm, '--key', '36'], 60)

    def close_sheet(self):
        for _ in range(2):
            try:
                self.press('Close', contains=False)
            except StepFailed:
                break

    # --- the headless phone -----------------------------------------------------------------------
    def phone(self, *args, timeout=300):
        r = subprocess.run(['node', str(QA / 'phone-client.mjs'), *map(str, args)], capture_output=True,
                           text=True, timeout=timeout)
        lines = [json.loads(s) for s in r.stdout.splitlines() if s.startswith('{')]
        return r.returncode, (lines[-1] if lines else {}), r.stderr.strip()[-600:]

    # --- steps --------------------------------------------------------------------------------
    def connect(self):
        self.press('Settings', role='AXPopUpButton')
        self.press('Use Rich from your phone')
        time.sleep(2)
        self.wait_dialog([], 30, name='01-route-chooser')
        if self.present(self.route_title, role='AXCheckBox'):
            self.ax('click', '--title', self.route_title, '--role', 'AXCheckBox', '--in', 'dialog', '--first')
        self.wait_for(self.setup_title)
        self.press(self.setup_title)
        link, text = self.pairing_link(120)
        (self.out / '02-connect-code.txt').write_text(text + '\n')
        self.shot('02-connect-code.png')
        self.facts['link_host'] = link.split('/#')[0]
        self.save()
        connected = 'This Mac is connected.' in text if self.a.route == 'connect' else None
        return {'route': self.a.route, 'address': link.split('#')[0], 'mac_says_connected': connected,
                'photo': str(self.out / '02-connect-code.png')}

    def pair(self):
        link, _ = self.pairing_link(30)
        decision = self.out / 'headless-decision.txt'
        if decision.exists():
            decision.unlink()
        if self.phone_file.exists():
            self.phone_file.unlink()
        proc = subprocess.Popen(['node', str(QA / 'phone-client.mjs'), 'pair', '--state', str(self.phone_file),
                                 '--link', link, '--decision', str(decision), '--timeout', '120'],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        first = proc.stdout.readline()
        try:
            compare = json.loads(first)
        except ValueError:
            proc.kill()
            out, err = proc.communicate()
            raise StepFailed('the headless phone could not pair: %s %s %s' % (first, out, err))
        words = compare.get('words') or []
        if isinstance(words, str):
            words = words.split()
        mac = self.mac_words(words)
        (self.out / '03-pair-words-mac.txt').write_text(mac + '\n')
        self.shot('03-pair-words-mac.png')
        same = self.same_six(words, mac)
        decision.write_text('match' if same else 'mismatch')
        if same:
            self.press_mac('They match')
        out, err = proc.communicate(timeout=120)
        confirmed = [json.loads(s) for s in out.splitlines() if s.startswith('{')]
        confirmed = confirmed[-1] if confirmed else {}
        (self.out / '03-pair-phone.json').write_text(json.dumps({'compare': {k: v for k, v in compare.items() if k != 'requests'},
                                                                  'confirmed': {k: v for k, v in confirmed.items() if k != 'requests'}},
                                                                 indent=2) + '\n')
        if not same:
            raise StepFailed('the phone showed %s and the Mac drew other words:\n%s' % (words, mac[-800:]))
        if not confirmed.get('online'):
            raise StepFailed('the phone confirmed but never came online: %s %s' % (json.dumps(confirmed)[:600], err))
        self.open_sheet()
        card = self.wait_dialog(['Connected'], 30, name='04-card-paired')
        return {'phone_words': words, 'mac_drew_same_six_in_order': same, 'phone_online_ms': confirmed.get('online_ms'),
                'phone_threads': confirmed.get('threads'), 'card_connected': 'Connected' in card,
                'photo': str(self.out / '04-card-paired.png')}

    def phone_to_mac(self):
        self.close_sheet()
        word = WORDS['headless-phone']
        text = ASK.format(w=word)
        sent = self.clock()
        code, res, err = self.phone('send', '--state', self.phone_file, '--text', text, '--timeout', '240')
        (self.out / '05-phone-send.json').write_text(json.dumps({k: v for k, v in res.items() if k != 'requests'}, indent=2) + '\n')
        if code or not res.get('acknowledged'):
            raise StepFailed('the Mac never acknowledged the phone\'s message (exit %d): %s %s' % (code, json.dumps(res)[:600], err))
        tid, state, reply, events = self.turn_for(text, sent - 5000, 240)
        win = self.window_text()
        self.shot('05-mac-after-phone-message.png')
        on_mac = text in win
        reply_on_mac = backwards(word) in win
        result = {'acknowledged_ms': res.get('ack_ms'), 'first_reply_ms': res.get('first_reply_ms'),
                  'complete_reply_ms': res.get('complete_reply_ms'), 'phone_reply': res.get('reply'),
                  'mac_turn': tid, 'mac_turn_state': state, 'mac_reply': reply.strip()[:80],
                  'mac_turn_events': events, 'message_on_mac_screen': on_mac, 'reply_on_mac_screen': reply_on_mac,
                  'photo': str(self.out / '05-mac-after-phone-message.png')}
        if state != 'completed' or backwards(word) not in reply.upper():
            raise StepFailed('Rich did not answer the phone\'s message as asked: %s' % json.dumps(result))
        if res.get('complete_reply_ms') is None:
            raise StepFailed('the phone never received Rich\'s complete reply: %s' % json.dumps(result))
        if not (on_mac and reply_on_mac):
            raise StepFailed('the Mac\'s conversation does not show the phone\'s message and the reply: %s' % json.dumps(result))
        return result

    def mac_to_phone(self):
        word = WORDS['headless-mac']
        text = ASK.format(w=word)
        sent = self.clock()
        self.type_on_mac(text)
        tid, state, reply, _ = self.turn_for(text, sent - 5000, 240)
        self.shot('06-mac-typed.png')
        time.sleep(3)
        code, res, err = self.phone('state', '--state', self.phone_file, '--timeout', '60')
        res = {k: v for k, v in res.items() if k != 'requests'}
        (self.out / '06-phone-state.json').write_text(json.dumps(res, indent=2) + '\n')
        last = res.get('last') or []
        mine = [m for m in last if m.get('role') == 'ceo' and m.get('chars') == len(text)]
        after = last[last.index(mine[-1]) + 1:] if mine else []
        rich = [m for m in after if m.get('role') == 'rich' and m.get('complete')]
        result = {'mac_turn': tid, 'mac_turn_state': state, 'mac_reply': reply.strip()[:80],
                  'phone_last_messages': last, 'mac_message_on_phone': bool(mine), 'reply_on_phone': bool(rich),
                  'reply_chars_mac': len(reply), 'reply_chars_phone': rich[-1]['chars'] if rich else None}
        if code or not (mine and rich):
            raise StepFailed('the phone does not show the Mac\'s message and Rich\'s reply: %s %s' % (json.dumps(result), err))
        return result

    def mac_forget(self):
        self.open_sheet()
        self.press('Forget this phone', contains=False)
        time.sleep(3)
        text = self.wait_dialog([], 30, name='07-card-after-forget')
        still = 'Forget this phone' in text
        code, res, err = self.phone('send', '--state', self.phone_file, '--text', 'This must be refused.',
                                    '--timeout', '40', '--no-reply')
        res = {k: v for k, v in res.items() if k != 'requests'}
        (self.out / '07-phone-after-forget.json').write_text(json.dumps(res, indent=2) + '\n')
        result = {'card_still_offers_forget': still, 'phone_send_exit': code, 'phone_acknowledged': res.get('acknowledged'),
                  'phone_reason': res.get('connectionReason') or res.get('reason'), 'phone_error': res.get('error')}
        if still or res.get('acknowledged'):
            raise StepFailed('the forgotten phone was still let in: %s' % json.dumps(result))
        return result

    # --- the physical iPhone ----------------------------------------------------------------------
    def rios(self, name, steps, allowance=None):
        """One `rios device run` of STEPS, started in the background; returns the process and its out dir."""
        steps_file = self.iphone_dir / (name + '.json')
        steps_file.write_text(json.dumps(steps, indent=1) + '\n')
        out = self.iphone_dir / name
        argv = [str(MOBILE / 'native-ios/bin/rios'), 'device', 'run', str(steps_file), '--out', str(out)]
        if allowance:
            argv += ['--allowance', str(allowance)]
        log = open(self.iphone_dir / (name + '.stdout'), 'w')
        env = dict(os.environ)
        env.setdefault('RICHOS_IOS_DEVICE', self.a.iphone_device)
        env.setdefault('RICHOS_APPLE_TEAM', self.a.apple_team)
        return subprocess.Popen(argv, stdout=log, stderr=subprocess.STDOUT, env=env), out

    def rios_done(self, proc, out, name, seconds):
        try:
            code = proc.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            raise StepFailed('the iPhone run %s did not finish within %d s' % (name, seconds))
        rows = []
        f = out / 'steps.jsonl'
        if f.exists():
            rows = [json.loads(s) for s in f.read_text().splitlines() if s.startswith('{')]
        listed = json.loads((self.iphone_dir / (name + '.json')).read_text())
        optional = {i for i, step in enumerate(listed) if step.get('optional')}
        failed = [{k: r.get(k) for k in ('i', 'do', 'error')} for r in rows if not r.get('ok') and r.get('i') not in optional]
        if len(rows) < len(listed) and not failed:
            failed = [{'i': len(rows), 'error': 'the run ended after %d of %d steps' % (len(rows), len(listed))}]
        return code, rows, failed

    def newest_test_log(self, since, seconds):
        end = time.monotonic() + seconds
        pattern = str(Path(os.environ.get('RICHOS_NATIVE_IOS_CACHE_ROOT', '/Volumes/E1TB/caches/richos-native-ios'))) + '/*/physical/*-test.log'
        while time.monotonic() < end:
            logs = [p for p in glob.glob(pattern) if os.path.getmtime(p) >= since]
            for p in sorted(logs, key=os.path.getmtime, reverse=True):
                if 'compare the words now' in Path(p).read_text(errors='replace'):
                    return p
            time.sleep(2)
        return None

    def iphone_pair(self):
        if not self.iphone_dir:
            raise StepFailed('no --iphone directory: the physical iPhone is not part of this run')
        self.iphone_dir.mkdir(parents=True, exist_ok=True)
        if self.a.route == 'tailnet':
            self.iphone_tailscale(True)  # before the code: a code lasts five minutes
        self.open_sheet()
        # A fresh code: the sheet after a forget offers Set up again on the Connect route.
        if self.present(self.setup_title):
            self.press(self.setup_title)
        elif self.present('Set my phone up again'):  # after a "They do not match"
            self.press('Set my phone up again')
        elif self.present('Show me another code'):
            self.press('Show me another code')
        link, text = self.pairing_link(120)
        (self.out / '08-iphone-code.txt').write_text(text + '\n')
        steps = list(self.a.iphone_prefix) + [
            {'do': 'tap', 'id': 'pair.link', 'timeout': 15},
            {'do': 'type', 'id': 'pairlink.field', 'text': link},
            {'do': 'tap', 'id': 'pairlink.submit'},
            {'do': 'wait', 'id': 'pair.match', 'timeout': 30}]
        steps += [{'do': 'wait', 'label': 'Word %d: ' % n, 'timeout': 5} for n in range(1, 7)]
        steps += [{'do': 'shot', 'name': 'i1-words'},
                  {'do': 'mark', 'label': 'compare the words now: pair-words.py check'},
                  {'do': 'sleep', 'seconds': 45},
                  {'do': 'tap', 'id': 'pair.match'},
                  {'do': 'tap', 'id': 'consent.continue', 'timeout': 4, 'optional': True},
                  {'do': 'wait', 'id': 'composer.field', 'timeout': 30},
                  {'do': 'sleep', 'seconds': 3},
                  {'do': 'shot', 'name': 'i2-paired'},
                  {'do': 'tree', 'name': 'i2-paired'}]
        started = time.time() - 5
        proc, out = self.rios('i-pair', steps, allowance=600)
        log = self.newest_test_log(started, 900)
        if not log:
            proc.wait(timeout=600)
            raise StepFailed('the iPhone never reached its words (see %s)' % (self.iphone_dir / 'i-pair.stdout'))
        r = subprocess.run(['python3', str(QA / 'pair-words.py'), 'phone', log], capture_output=True, text=True, timeout=60)
        try:
            phone_words = json.loads(r.stdout).get('words') or []
        except ValueError:
            phone_words = []
        if isinstance(phone_words, str):
            phone_words = phone_words.split()
        mac = self.mac_words(phone_words)
        (self.out / '08-iphone-words-mac.txt').write_text(mac + '\n')
        self.shot('08-iphone-words-mac.png')
        same = self.same_six(phone_words, mac)
        self.press_mac('They match' if same else 'They do not match')
        code, rows, failed = self.rios_done(proc, out, 'i-pair', 600)
        self.open_sheet()
        card = self.wait_dialog(['Connected'], 40, name='09-card-iphone-paired') if same else ''
        result = {'iphone_words': phone_words, 'mac_drew_same_six_in_order': same, 'iphone_run_exit': code,
                  'iphone_failed_steps': failed[:3], 'card_connected': 'Connected' in card,
                  'iphone_shots': str(out)}
        if not same or code or failed or 'Connected' not in card:
            raise StepFailed('the iPhone did not pair: %s' % json.dumps(result)[:1500])
        return result

    def iphone_tailscale(self, on):
        """The iPhone's own Tailscale switch: on for the tailnet route (read first, so it is put back
        as it was). A list that touches Tailscale keeps no picture (phone-ios.py): the screen is the
        person's account."""
        steps = [{'do': 'activate', 'in': 'tailscale'},
                 {'do': 'wait', 'kind': 'switch', 'in': 'tailscale', 'timeout': 10},
                 {'do': 'value', 'kind': 'switch', 'in': 'tailscale'}]
        name = 'i-ts-read-%s' % ('on' if on else 'off')
        proc, out = self.rios(name, steps, allowance=120)
        code, rows, failed = self.rios_done(proc, out, name, 600)
        value = next((str(r.get('detail', {}).get('value')) for r in rows if r.get('do') == 'value'), None)
        if on:
            self.tailscale_was = value
        want = '1' if on else (self.tailscale_was or '0')
        if failed or value is None:
            raise StepFailed('could not read the iPhone\'s Tailscale switch: %s' % json.dumps(failed)[:400])
        if value != want:
            steps = [{'do': 'activate', 'in': 'tailscale'},
                     {'do': 'tap', 'kind': 'switch', 'in': 'tailscale', 'timeout': 10},
                     {'do': 'sleep', 'seconds': 4},
                     {'do': 'value', 'kind': 'switch', 'in': 'tailscale'}]
            name = 'i-ts-set-%s' % ('on' if on else 'off')
            proc, out = self.rios(name, steps, allowance=180)
            code, rows, failed = self.rios_done(proc, out, name, 600)
            value = next((str(r.get('detail', {}).get('value')) for r in rows if r.get('do') == 'value'), None)
            if failed or value != want:
                raise StepFailed('the iPhone\'s Tailscale switch did not reach %s: %s %s' % (want, value, json.dumps(failed)[:400]))
        self.facts['iphone_tailscale'] = {'before': self.tailscale_was, 'now': value}
        self.save()
        return value

    def iphone_send(self):
        self.close_sheet()
        word = WORDS['iphone']
        text = ASK.format(w=word)
        sent = self.clock()
        steps = [{'do': 'launch'},
                 {'do': 'wait', 'id': 'composer.field', 'timeout': 30},
                 {'do': 'type', 'id': 'composer.field', 'text': text},
                 {'do': 'tap', 'id': 'composer.send'},
                 {'do': 'wait', 'label': backwards(word), 'timeout': 240},
                 {'do': 'sleep', 'seconds': 2},
                 {'do': 'shot', 'name': 'i3-reply'},
                 {'do': 'tree', 'name': 'i3-reply'}]
        proc, out = self.rios('i-send', steps, allowance=600)
        code, rows, failed = self.rios_done(proc, out, 'i-send', 900)
        tid, state, reply, events = self.turn_for(text, sent - 5000, 240)
        win = self.window_text()
        self.shot('10-mac-after-iphone-message.png')
        result = {'iphone_run_exit': code, 'iphone_failed_steps': failed[:3], 'mac_turn': tid, 'mac_turn_state': state,
                  'mac_reply': reply.strip()[:80], 'message_on_mac_screen': text in win,
                  'reply_on_mac_screen': backwards(word) in win, 'iphone_shots': str(out)}
        if code or failed or state != 'completed' or not (text in win and backwards(word) in win):
            raise StepFailed('the iPhone\'s message and Rich\'s reply did not go both ways: %s' % json.dumps(result)[:1500])
        return result

    def iphone_receive(self):
        word = WORDS['iphone-mac']
        text = ASK.format(w=word)
        sent = self.clock()
        self.type_on_mac(text)
        tid, state, reply, _ = self.turn_for(text, sent - 5000, 240)
        self.shot('11-mac-typed-for-iphone.png')
        steps = [{'do': 'launch'},
                 {'do': 'wait', 'id': 'composer.field', 'timeout': 30},
                 {'do': 'wait', 'label': '%s backwards' % word, 'timeout': 60},
                 {'do': 'wait', 'label': backwards(word), 'timeout': 60},
                 {'do': 'sleep', 'seconds': 2},
                 {'do': 'shot', 'name': 'i4-mac-message'},
                 {'do': 'tree', 'name': 'i4-mac-message'}]
        proc, out = self.rios('i-receive', steps, allowance=400)
        code, rows, failed = self.rios_done(proc, out, 'i-receive', 900)
        result = {'mac_turn': tid, 'mac_turn_state': state, 'mac_reply': reply.strip()[:80],
                  'iphone_run_exit': code, 'iphone_failed_steps': failed[:3], 'iphone_shots': str(out)}
        if code or failed or state != 'completed':
            raise StepFailed('the Mac\'s message and reply did not reach the iPhone: %s' % json.dumps(result)[:1500])
        return result

    def iphone_forget(self):
        steps = [{'do': 'launch'},
                 {'do': 'wait', 'id': 'composer.field', 'timeout': 30},
                 {'do': 'tap', 'id': 'header.settings'},
                 {'do': 'wait', 'id': 'settings.sheet', 'timeout': 5},
                 {'do': 'swipe', 'id': 'settings.sheet', 'direction': 'up', 'optional': True},
                 {'do': 'sleep', 'seconds': 1},
                 {'do': 'tap', 'id': 'settings.forget'},
                 {'do': 'wait', 'id': 'forget.confirm', 'timeout': 5},
                 {'do': 'tap', 'id': 'forget.confirm'},
                 {'do': 'wait', 'id': 'pair.link', 'timeout': 15},
                 {'do': 'sleep', 'seconds': 1},
                 {'do': 'shot', 'name': 'i5-unpaired'},
                 {'do': 'terminate'}]
        proc, out = self.rios('i-forget', steps, allowance=300)
        code, rows, failed = self.rios_done(proc, out, 'i-forget', 900)
        time.sleep(5)
        # The iPhone's Forget is "Forget pairing on this phone" (Settings/Overlays.swift): it forgets
        # locally and does not tell the Mac (core/client.js forget-pair: "Revoke it on your Mac
        # too."). So the Mac's card still listing the phone is the design, recorded, not judged;
        # the walk then forgets it on the Mac, the half the phone asks the person to do.
        self.open_sheet()
        text = self.dialog_text()
        (self.out / '12-card-after-iphone-forget.txt').write_text(text + '\n')
        self.shot('12-card-after-iphone-forget.png')
        mac_listed = 'Forget this phone' in text
        if mac_listed:
            self.press('Forget this phone', contains=False)
            time.sleep(3)
        result = {'iphone_run_exit': code, 'iphone_failed_steps': failed[:3],
                  'mac_still_lists_phone_after_phone_forget': mac_listed,
                  'mac_forgot_it_too': mac_listed and 'Forget this phone' not in self.dialog_text(),
                  'iphone_shots': str(out)}
        if self.a.route == 'tailnet' and self.tailscale_was is not None:
            result['iphone_tailscale_put_back_to'] = self.iphone_tailscale(False)
        if code or failed:
            raise StepFailed('the iPhone did not forget its pairing: %s' % json.dumps(result)[:1500])
        return result

    def connect_off(self):
        self.open_sheet()
        if self.present('Forget this phone'):
            self.press('Forget this phone', contains=False)
            time.sleep(3)
        self.wait_for('Turn off RichConnect for RichOS', seconds=30)
        self.press('Turn off RichConnect for RichOS')
        end = time.monotonic() + 60
        text = ''
        while time.monotonic() < end:
            text = self.dialog_text()
            if not CONNECT_LINK.search(text) and 'Turn off RichConnect for RichOS' not in text:
                break
            time.sleep(2)
        (self.out / '13-connect-off.txt').write_text(text + '\n')
        self.shot('13-connect-off.png')
        host = self.facts.get('link_host')
        reach = None
        if host:
            r = subprocess.run(['curl', '-sS', '-m', '15', '-o', '/dev/null', '-w', '%{http_code}', host + '/api/challenge'],
                               capture_output=True, text=True)
            reach = (r.stdout or r.stderr).strip()[-120:]
        result = {'sheet_after': text[-400:], 'old_address_answers': reach}
        if CONNECT_LINK.search(text):
            raise StepFailed('the Mac still draws a pairing address after turning RichConnect for RichOS off: %s' % json.dumps(result))
        return result


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True, help='the commit the bundle under test was built from')
    p.add_argument('--iphone', help='a directory for the physical iPhone\'s step lists and runs; without it the '
                                    'iphone-* steps are skipped')
    p.add_argument('--iphone-device', default=os.environ.get('RICHOS_IOS_DEVICE', ''),
                   help='the iPhone\'s hardware UDID (RICHOS_IOS_DEVICE)')
    p.add_argument('--apple-team', default=os.environ.get('RICHOS_APPLE_TEAM', ''),
                   help='the signing team of the test copy (RICHOS_APPLE_TEAM)')
    p.add_argument('--iphone-prefix', default='[{"do": "launch"}, {"do": "sleep", "seconds": 3}]',
                   help='JSON steps run before the pairing steps (the iPhone must end them on the unpaired intro)')
    p.add_argument('--route', choices=['connect', 'tailnet'], default='connect',
                   help='connect: RichConnect for RichOS, the managed route (default); tailnet: Use Tailscale '
                        '(run-walk.py --tailnet; the iPhone\'s own Tailscale switch is turned on and put back)')
    p.add_argument('--steps', default=','.join(STEPS))
    a = p.parse_args()
    a.iphone_prefix = json.loads(a.iphone_prefix)
    steps = a.steps.split(',')
    unknown = [s for s in steps if s not in STEPS]
    if unknown:
        p.error('unknown step(s): ' + ', '.join(unknown))
    if not a.iphone:
        steps = [s for s in steps if not s.startswith('iphone-')]
    if a.route == 'tailnet':
        steps = [s for s in steps if s != 'connect-off']  # Connect's own off switch
    elif not (a.iphone_device and a.apple_team):
        p.error('--iphone needs --iphone-device and --apple-team (or RICHOS_IOS_DEVICE and RICHOS_APPLE_TEAM)')
    walk = Walk(a)
    report = {'vm': a.vm, 'expect_sha': a.expect_sha, 'steps': []}
    outcome = {}
    for step in steps:
        began = time.monotonic()
        row = {'step': step}
        blocked = [n for n in NEEDS.get(step, []) if outcome.get(n) not in (None, 'PASS')]
        if blocked:
            row['outcome'] = 'SKIPPED'
            row['detail'] = 'needs %s, which did not pass' % ', '.join(blocked)
        else:
            try:
                row['evidence'] = getattr(walk, step.replace('-', '_'))()
                row['outcome'] = 'PASS'
            except (StepFailed, RuntimeError, subprocess.TimeoutExpired, OSError, ValueError) as exc:
                row['outcome'] = 'FAIL'
                row['detail'] = str(exc)
        outcome[step] = row['outcome']
        row['seconds'] = round(time.monotonic() - began, 1)
        report['steps'].append(row)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(f"{step}: {row['outcome']}" + (f" ({row.get('detail')})" if row['outcome'] != 'PASS' else ''), flush=True)
        if step == 'identity' and row['outcome'] != 'PASS':
            break
    # However the walk ended: the iPhone's Tailscale switch goes back to how it was found.
    now = walk.facts.get('iphone_tailscale', {}).get('now')
    if walk.tailscale_was is not None and now != walk.tailscale_was:
        try:
            report['iphone_tailscale_put_back_to'] = walk.iphone_tailscale(False)
        except (StepFailed, OSError, subprocess.TimeoutExpired) as exc:
            report['iphone_tailscale_put_back_failed'] = str(exc)
            print('the iPhone\'s Tailscale switch was NOT put back: %s' % exc, flush=True)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    return 0 if all(v in ('PASS', 'SKIPPED') for v in outcome.values()) and 'FAIL' not in outcome.values() else 1


if __name__ == '__main__':
    sys.exit(main())
