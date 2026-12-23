#!/usr/bin/env python3
"""nightly-update-walk.py - the previous nightly updates itself to the candidate from its own
"Download update", keeps its conversation and Rich still answers, with the real Claude.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this and
removes the clone. NO engine is handed in, so the previous build installs its own engine as a
user's does, and the candidate then replaces it by itself:

  run-walk.py --bundle PREVIOUS_ZIP --home EMPTY_DIR --engine '' --report REPORT.json -- \\
      nightly-update-walk.py --out DIR --update RichOS.app.tar.gz --signature RichOS.app.tar.gz.sig \\
          --update-version V --from-sha COMMIT --from-sha256 DIGEST --next-sha256 DIGEST [--ask TEXT ...]

The candidate is not published yet, so its own signed update archive is served to the app from
https://127.0.0.1 in the guest (update-in-place-walk.py's `serve`, its certificate trusted in that
guest only). Everything else is the committed walks' own steps, loaded and never copied: the first
setup is new-user-walk.py's, the download and the restart are update-relaunch-walk.py's.

  setup     the previous build's first setup, the company, the first conversation; its engine digest
  before    an ordinary question answered by the previous build
  serve     the candidate's archive and manifest on 127.0.0.1
  install   that app in the per-user Applications folder, opened there; its version is recorded
  ready     the update is offered
  download  "Download update" pressed; the app restarts by itself into --update-version
  kept      the earlier conversation is in the sidebar, opened, and its question and answer are there;
            the ledger still starts with exactly the rows it had
  engine    the candidate's engine is installed by the app itself (--next-sha256), no setup sheet
  asks      each --ask sent in that conversation, in order, and answered (ordinary questions first)

Exit 0 when every step passes. run-walk.py's stop.sh quits the app and removes the guest.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest, relaunch  # noqa: E402


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


engine_update = load('engine_update_walk', 'engine-update-walk.py')
update_relaunch = load('update_relaunch_walk', 'update-relaunch-walk.py')
in_place = load('update_in_place_walk', 'update-in-place-walk.py')
turn_record = load('conversation_walk', 'conversation-walk.py').turn_record
ERRORS = (engine_update.StepFailed, update_relaunch.StepFailed, in_place.StepFailed, RuntimeError, ValueError,
          subprocess.TimeoutExpired, subprocess.CalledProcessError)
StepFailed = engine_update.StepFailed
BEFORE = 'What is 12 times 12? Answer in one short sentence.'
STEPS = ['setup', 'before', 'serve', 'install', 'ready', 'download', 'kept', 'engine', 'asks']


def reply_to(rows, words):
    """The state and full text of the last turn that carried WORDS."""
    ids = [r.get('turn_id') for r in rows if r.get('event') == 'PromptReceived' and (r.get('text') or '').strip() == words.strip()]
    return turn_record(rows, ids[-1]) if ids else {'state': 'none', 'reply': '', 'closed_at_ms': None}


def kept_rows(before, after):
    """None when AFTER starts with every row of BEFORE unchanged, else the first index that differs."""
    for i, row in enumerate(before):
        if i >= len(after) or after[i] != row:
            return i
    return None


class NightlyUpdateWalk(engine_update.EngineUpdateWalk):
    def __init__(self, a):
        super().__init__(a)
        self.r = update_relaunch.Walk(argparse.Namespace(
            vm=a.vm, out=a.out, expect_sha=a.from_sha, endpoint='', expect_version=a.update_version,
            within=a.within, close_settings=False))
        self.up = in_place.Walk(argparse.Namespace(
            vm=a.vm, out=a.out, suite='restore', update=a.update, signature=a.signature, update_version=a.update_version))

    def current_log(self):
        return self.r.log()

    def ask(self, words, name):
        self.type_into(words, '--role', 'AXTextArea', '--title', 'Message to Rich')
        engine_update.new_user.command([HERE / 'ax.sh', self.vm, '--key', engine_update.new_user.RETURN_KEY])
        end = time.monotonic() + self.a.turn_within
        while time.monotonic() < end:
            got = reply_to(self.ledger_rows(), words)
            if got['state'] not in ('none', 'open'):
                break
            time.sleep(2)
        time.sleep(3)
        self.shot(name + '.png')
        if got['state'] != 'completed' or not got['reply'].strip():
            raise StepFailed('%r was not answered: %s' % (words, got['state']))
        return {'asked': words, 'reply': got['reply']}

    def before(self):
        row = self.ask(BEFORE, 'before-answer')
        self.rows_before = self.ledger_rows()
        return row

    def serve(self):
        return self.up.serve()

    def install(self):
        app = guest(self.vm, 'find ' + shlex.quote(self.payload) + ' -maxdepth 1 -name "*.app" -type d -print').splitlines()[0]
        guest(self.vm, 'mkdir -p ' + shlex.quote(self.home + '/Applications') + ' && ditto ' + shlex.quote(app) + ' '
              + shlex.quote(self.r.dest), 120)
        # A blank RICHOS_ENGINE_DIR is unset to the app: the installed engine is the user's own.
        started = relaunch(self.vm, self.r.dest, {'RICHOS_UPDATE_ENDPOINT': self.up.endpoint_base + '/latest.json',
                                                  'RICHOS_ENGINE_DIR': ''})
        self.r.facts.update({'log': started['log'], 'pid_before': started['pid']})
        row = self.r.identity()
        self.go_in()
        return row

    def go_in(self):
        """From the home screen into the app, any question that covers the window declined."""
        end = time.monotonic() + 120
        while time.monotonic() < end:
            if self.by_id('home-enter'):
                self.ax('click', '--id', 'home-enter', '--first')
            elif self.present('Not now'):
                self.press('Not now')
            elif self.present('Message to Rich', role='AXTextArea'):
                return
            time.sleep(2)
        self.shot('no-composer.png')
        raise StepFailed('no composer within 120 s of the start')

    def ready(self):
        return self.r.ready()

    def download(self):
        return self.r.download()

    def kept(self):
        self.go_in()
        differs = kept_rows(self.rows_before, self.ledger_rows())
        if differs is not None:
            raise StepFailed('the conversation ledger differs from row %d on' % differs)
        titles = {r.get('thread_id'): r.get('title') for r in self.ledger_rows() if r.get('title')}
        thread = next(r.get('thread_id') for r in self.rows_before if r.get('event') == 'PromptReceived')
        title = titles.get(thread)
        if title:
            self.ax('click', '--title', title, '--contains', '--first')
            time.sleep(3)
        self.shot('kept-conversation.png')
        if not self.shows_text(BEFORE):
            raise StepFailed('the earlier question is not on screen in "%s"' % title)
        return {'conversation': title, 'rows_kept': len(self.rows_before)}

    def engine_(self):
        end = time.monotonic() + self.a.within
        while time.monotonic() < end:
            log = self.current_log()
            if engine_update.FAILED in log:
                raise StepFailed('the app could not install its engine')
            if self.installed_digest() == self.a.next_sha256:
                break
            if self.shows_text(engine_update.SHEET_TITLE):
                self.shot('sheet-came-up.png')
                raise StepFailed('the setup sheet came up after the update')
            time.sleep(3)
        else:
            raise StepFailed("the candidate's engine was not installed within %g s" % self.a.within)
        time.sleep(15)
        return {'installed_sha256': self.installed_digest()}

    def asks(self):
        return [self.ask(words, 'after-%d' % n) for n, words in enumerate(self.a.ask, 1)]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--update', type=Path, required=True, help="the candidate's RichOS.app.tar.gz")
    p.add_argument('--signature', type=Path, required=True, help='its .sig')
    p.add_argument('--update-version', required=True)
    p.add_argument('--from-sha', required=True, help="the previous build's own commit (build-info.json build_commit)")
    p.add_argument('--from-sha256', required=True, help="the previous build's engine pin digest")
    p.add_argument('--next-sha256', required=True, help="the candidate's engine pin digest")
    p.add_argument('--ask', action='append', default=[], help='a message sent after the update; repeatable')
    p.add_argument('--within', type=float, default=900)
    p.add_argument('--turn-within', type=float, default=300)
    a = p.parse_args()
    for f in (a.update, a.signature):
        if not f.is_file():
            p.error('no such file: %s' % f)
    a.from_sha256, a.next_sha256, a.expect_sha = a.from_sha256.lower(), a.next_sha256.lower(), a.from_sha
    if a.from_sha256 == a.next_sha256:
        p.error('the two builds pin the same engine')
    a.ask = a.ask or ['What is 7 times 8? Answer in one short sentence.']
    walk = NightlyUpdateWalk(a)
    report = {'vm': a.vm, 'to': a.update_version, 'steps': []}
    ok = True
    for step in STEPS:
        began, row = time.monotonic(), {'step': step}
        try:
            row['evidence'] = getattr(walk, 'engine_' if step == 'engine' else step)()
            row['outcome'] = 'PASS'
        except ERRORS as exc:
            row.update(outcome='FAIL', detail=str(exc)[-1500:])
            ok = False
            try:
                walk.shot('failed-%s.png' % step)
            except ERRORS:
                pass
        row['seconds'] = round(time.monotonic() - began, 1)
        report['steps'].append(row)
        (a.out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print('%s: %s (%s s)%s' % (step, row['outcome'], row['seconds'], '' if ok else ' - ' + row['detail'][:400]), flush=True)
        if not ok:
            break
    for name, text in (('app.log', walk.current_log), ('ledger.jsonl', lambda: '\n'.join(json.dumps(r) for r in walk.ledger_rows()))):
        try:
            (a.out / name).write_text(text() + '\n')
        except ERRORS:
            pass
    subprocess.run([str(HERE / 'guest.sh'), a.vm, '--pull', walk.home + '/.claude/projects', str(a.out / 'native-projects')],
                   capture_output=True, timeout=300)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
