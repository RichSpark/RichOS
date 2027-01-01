#!/usr/bin/env python3
"""phone-okay-walk.py - the phone's chats, companies and the okay for a job on the Mac, on the real app.

Run by run-walk.py, which holds one guest for this run only and removes it:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT -- \\
      phone-okay-walk.py --out DIR --expect-sha SHA [--steps pair,today,chats,no-chat,new-chat,once,time,always,stop]

The Mac's side of design rounds 172 (version B) and 174 (docs/architecture/phone-chats-and-jobs.md), asked
of the real app with a headless phone paired over RichConnect for RichOS (qa/phone-client.mjs). Nothing is
pressed on the Mac after the pairing but macOS's own question about reading the screen.

  pair      a second company is written beside the first run's, then the phone is paired
  today     today's app (the production client, mobile/core/client.js) reads the chat and sends a message
            that Rich answers: an app that is already out keeps working with this Mac
  chats     the hello names chats, jobs and file-previews and carries both companies and every chat;
            asked for, the newest chats' messages come behind it
  no-chat   a message that names no chat is refused and reaches no chat
  new-chat  a chat started in the SECOND company: made once for one message id, in that company, the Mac
            still showing the chat it showed, Rich's answer in the new chat. An unknown company is refused
  once      a job asked from the phone: the phone is told of the okay, its chat says Needs you in the list
            and the okay is given with Allow once; the Mac's card closes and the job runs to its end
  time      the next job asks again: Allow all for the next 1 minute, chosen on the phone
  always    after that minute the next job asks again: Always allow
  stop      the next job has no card. The connection is cut and opened again while it runs: the hello
            has the job. A Stop kept for another job stops nothing; Stop for this one ends it and the Mac says so

Every answer of the Mac is kept in --out (rows.json). Exit 0 when nothing was wrong. The Mac's public
address is removed again at the end and run-walk.py quits the app and deletes the guest.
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
_spec = importlib.util.spec_from_file_location('computer_job_walk', HERE / 'computer-job-walk.py')
jobs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(jobs)
guest, StepFailed, mobile = jobs.guest, jobs.StepFailed, jobs.mobile

STEPS = ['pair', 'today', 'chats', 'no-chat', 'new-chat', 'once', 'time', 'always', 'stop']
SECOND = ('lumen-oak', 'Lumen & Oak')
RUNNING = ('starting', 'working', 'waiting', 'question', 'second_okay', 'paused')
JOB = 'On my Mac, open the Wikipedia page of %s in a new Incognito window in Chrome and save me one picture of it.'
LONG = jobs.PHONE_LONG


class PhoneOkayWalk(jobs.JobWalk):
    def __init__(self, a):
        super().__init__(a)
        self.pairing, self.sent = None, 0

    def app_data(self):
        return self.home + '/Library/Application Support/com.richos.app'

    def second_company(self):
        """A second company beside the first run's, written while the app is quit (call-filing-walk.py)."""
        import relaunch
        path = self.app_data() + '/entities.json'
        entities = json.loads(guest(self.vm, 'cat ' + shlex.quote(path)))
        self.first = entities['entities'][0]['id']
        relaunch.quit_app(self.vm)
        root = '/Users/admin/' + SECOND[0] + '-fixture'
        entities['entities'].append({'id': SECOND[0], 'display_name': SECOND[1], 'status': 'active', 'roots': [root]})
        guest(self.vm, 'mkdir -p %s && printf %%s %s > %s' % (shlex.quote(root), shlex.quote(json.dumps(entities, indent=1)), shlex.quote(path)))
        self.start()
        print(self.after_relaunch(), flush=True)  # past the home screen, as a person enters
        self.wait_for('Message to Rich', role='AXTextArea')

    # --- the phone ----------------------------------------------------------------------------
    def client(self, *args, timeout=300):
        r = subprocess.run(['node', str(mobile.QA / 'phone-client.mjs'), args[0], '--state', str(self.pairing.phone_file), *map(str, args[1:])],
                           capture_output=True, text=True, timeout=timeout)
        return r.returncode, [json.loads(s) for s in r.stdout.splitlines() if s.startswith('{')], r.stderr.strip()[-400:]

    def post(self, body):
        self.sent += 1
        body = {'client_id': 'okay-walk-%d-%d' % (int(time.time()), self.sent), **body}
        code, lines, err = self.client('post', '--body', json.dumps(body))
        if not lines:
            raise StepFailed('the phone could not ask the Mac: ' + err)
        return lines[-1], body

    def watch(self, query, until=None, seconds=30):
        """Every frame of a new connection until UNTIL or SECONDS: (frames, whether UNTIL was seen)."""
        args = ['watch', '--query', query, '--timeout', str(seconds)] + (['--until', until] if until else [])
        code, lines, err = self.client(*args, timeout=seconds + 60)
        frames = [l for l in lines if 'event' in l]
        if not frames:
            raise StepFailed('the stream gave the phone nothing: %s %s' % (lines[-1:] or '', err))
        return frames, code == 0

    def hello(self, query=None):
        frames, _ = self.watch(query or 'thread_id=' + self.chat, 'hello', 30)
        return frames[0]['data']

    def job_states(self, frames):
        return [f['data']['job']['state'] for f in frames if f['event'] == 'job'] or [
            (f['data'].get('job') or {}).get('state') for f in frames if f['event'] == 'hello']

    def say(self, text, thread=None):
        answer, _ = self.post({'thread_id': thread or self.chat, 'kind': 'text', 'text': text, 'sent_at': time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime())})
        if answer.get('status') != 200:
            raise StepFailed('the Mac did not take the phone\'s message: ' + json.dumps(answer)[:400])
        return answer['body']

    def until_job(self, state, seconds):
        frames, seen = self.watch('thread_id=' + self.chat, 'job:job.state=' + state, seconds)
        last = next((f['data']['job'] for f in reversed(frames) if f['event'] == 'job'), None) or frames[0]['data'].get('job')
        return self.job_states(frames), seen, last

    # --- steps --------------------------------------------------------------------------------
    def pair(self, row):
        self.second_company()
        self.front()
        self.pairing = mobile.Walk(self.a)
        row['connect'], row['pair'] = self.pairing.connect(), self.pairing.pair()
        self.pairing.close_sheet()
        return []

    def today(self, row):
        code, lines, err = self.client('state', '--timeout', '60')
        state = lines[-1] if lines else {}
        row['reads'] = {k: state.get(k) for k in ('online', 'threads', 'selectedThreadId', 'messages', 'canText')}
        self.chat = state.get('selectedThreadId')
        code, lines, err = self.client('send', '--text', 'Answer with the single word ready.', '--timeout', '240', timeout=300)
        sent = lines[-1] if lines else {}
        row['sends'] = {k: sent.get(k) for k in ('acknowledged', 'ack_ms', 'complete_reply_ms', 'reply')}
        return [w for w in (not state.get('online') and 'today\'s app did not come online',
                            not self.chat and 'today\'s app has no chat',
                            not sent.get('acknowledged') and 'today\'s app could not send: %s' % err,
                            sent.get('complete_reply_ms') is None and 'today\'s app got no complete reply') if w]

    def chats(self, row):
        frames, _ = self.watch('thread_id=%s&recent=20' % self.chat, None, 12)
        hello = frames[0]['data']
        row['capabilities'], row['companies'] = hello.get('capabilities'), hello.get('companies')
        row['chats'] = hello.get('chats')
        row['job'] = hello.get('job', 'absent')
        row['recent'] = [{'thread_id': f['data']['thread_id'], 'messages': len(f['data']['messages'])} for f in frames if f['event'] == 'recent']
        names = [c.get('name') for c in hello.get('companies') or []]
        mine = [c for c in hello.get('chats') or [] if c['id'] == self.chat]
        return [w for w in ([c for c in ('chats', 'jobs', 'file-previews') if c not in (hello.get('capabilities') or [])] and 'the hello does not name chats, jobs and file-previews',
                            (len(names) != 2 or SECOND[1] not in names) and 'the hello does not carry both companies: %s' % names,
                            not (mine and mine[0].get('company_id') == self.first and mine[0].get('last_words')) and 'the chat is not in the list with its company and last words',
                            row['job'] is not None and 'a job is named and none ran') if w]

    def no_chat(self, row):
        text = 'This names no chat and must reach none.'
        answer, _ = self.post({'kind': 'text', 'text': text})
        row['answer'] = answer
        time.sleep(8)
        reached = [r for r in self.ledger() if r.get('event') == 'PromptReceived' and r.get('text') == text]
        return [w for w in (answer.get('status') != 422 and 'a message without a chat was not refused with 422',
                            reached and 'a message without a chat reached a chat') if w]

    def new_chat(self, row):
        text = 'Answer with the single word lumen.'
        first, body = self.post({'kind': 'new_chat', 'company_id': SECOND[0], 'text': text})
        code, lines, _ = self.client('post', '--body', json.dumps(body))
        again = lines[-1] if lines else {}
        row['first'], row['again'] = first, again
        made = (first.get('body') or {}).get('thread_id')
        unknown, _ = self.post({'kind': 'new_chat', 'company_id': 'no-such-company', 'text': 'nowhere'})
        row['unknown_company'] = unknown
        wrong = [w for w in (first.get('status') != 200 and 'the Mac did not start the chat',
                             (again.get('body') or {}).get('thread_id') != made and 'the same message made a second chat',
                             (again.get('body') or {}).get('duplicate') is not True and 'the second copy was not answered as a duplicate',
                             unknown.get('status') != 422 and 'an unknown company was not refused') if w]
        if not made:
            return wrong
        count = lambda m: m if isinstance(m, int) else len(m or [])  # the watch prints a hello's rows as their number
        answered = self.wait_until(lambda: count(self.hello('thread_id=' + made).get('messages')) >= 2, 180)
        hello = self.hello('thread_id=' + made)
        entry = [c for c in hello.get('chats') or [] if c['id'] == made]
        row['entry'], row['answered_after_s'] = entry, answered
        shown = self.pairing.window_text()
        row['mac_still_shows_its_chat'] = text not in shown and (SECOND[1] + ' /') not in shown and (SECOND[1] + '\n/') not in shown
        self.shot('new-chat-mac.png')
        times = len([r for r in self.ledger() if r.get('event') == 'PromptReceived' and r.get('text') == text])
        row['times_received'] = times
        return wrong + [w for w in (not (entry and entry[0].get('company_id') == SECOND[0]) and 'the new chat is not in the second company',
                                    answered is None and 'Rich did not answer in the new chat',
                                    times != 1 and 'the first message was received %d times' % times,
                                    not row['mac_still_shows_its_chat'] and 'the Mac opened the chat the phone started') if w]

    def okay(self, row, city, answer, card=True):
        """One job asked from the phone and allowed there with ANSWER."""
        before = self.receipts()
        self.say(JOB % city)
        states, seen, job = self.until_job('waiting', 240)
        row['before_the_okay'] = states
        if not seen:
            return ['the phone was never told of an okay: %s' % states]
        okay = job['okay']
        row['card'] = {k: okay.get(k) for k in ('kind', 'title', 'rows', 'foot', 'choices')}
        row['mac_card_stands'] = self.present('Allow once')
        self.shot('okay-%s-card.png' % answer['answer'])
        self.screen_consent()
        listed = [c.get('state') for c in self.hello().get('chats') or [] if c['id'] == self.chat]
        row['chat_says_in_the_list'] = listed
        if answer['answer'] == 'time':  # a time without the length the phone showed gives nothing
            bare, _ = self.post({'thread_id': self.chat, 'kind': 'okay', 'okay_id': okay['id'], 'answer': 'time'})
            row['a_time_without_its_length'] = bare.get('status')
        taken, _ = self.post({'thread_id': self.chat, 'kind': 'okay', 'okay_id': okay['id'], **answer})
        row['answer'] = taken
        again, _ = self.post({'thread_id': self.chat, 'kind': 'okay', 'okay_id': okay['id'], **answer})
        row['the_same_press_again'] = {'status': again.get('status'), 'answered': (again.get('body') or {}).get('answered')}
        time.sleep(2)
        row['mac_card_gone'] = not self.present('Allow once')
        self.shot('okay-%s-after.png' % answer['answer'])
        states, done, job = self.until_job('done', int(self.a.job_within))
        row['after_the_okay'], row['result_came'] = states, self.receipts() > before
        answered = (taken.get('body') or {}).get('answered') or {}
        foot = okay.get('foot') or ''
        return [w for w in (not row['mac_card_stands'] and 'the Mac showed no card',
                            (not foot.endswith(' You can stop me from here.') or 'Esc' in foot or 'pointer' in foot) and 'the phone\'s card says what only works at the Mac: %s' % foot,
                            listed != ['needs_you'] and 'the chat of the open okay does not say Needs you: %s' % listed,
                            row.get('a_time_without_its_length', 422) != 422 and 'a time without its length was taken',
                            taken.get('status') != 200 and 'the Mac did not take the phone\'s answer',
                            (answered.get('answer'), answered.get('by')) != (answer['answer'], 'phone') and 'the answer is not recorded as the phone\'s',
                            again.get('status') != 409 and 'the same press again was not refused',
                            not row['mac_card_gone'] and 'the Mac\'s card still stands',
                            not done and 'the job did not come to its end: %s' % states) if w]

    def allowed(self):
        """What RichOS has written down as allowed (config.json, `richvision`), as one line of JSON."""
        read = ('import glob, json, sys\nfor path in glob.glob(sys.argv[1] + "/**/config.json", recursive=True):\n'
                '    kept = json.load(open(path)).get("richvision")\n    if kept is not None:\n        print(json.dumps(kept, sort_keys=True))')
        return guest(self.vm, '/usr/bin/python3 -c %s %s 2>/dev/null | tail -1 || true' % (
            shlex.quote(read), shlex.quote(self.home + '/Library/Application Support'))).strip()

    def once(self, row):
        wrong = self.okay(row, 'the Eiffel Tower', {'answer': 'once'})
        row['allowed_afterwards'] = self.allowed()
        return wrong

    def time(self, row):
        wrong = self.okay(row, 'Lisbon', {'answer': 'time', 'length': 1, 'unit': 'minutes'})
        row['allowed_afterwards'] = self.allowed()
        self.given = time.monotonic()
        return wrong + ([] if '"until"' in row['allowed_afterwards'] else ['no time was written down'])

    def always(self, row):
        time.sleep(max(0, 75 - (time.monotonic() - getattr(self, 'given', 0))))  # the minute is over
        wrong = self.okay(row, 'Porto', {'answer': 'always'})
        row['allowed_afterwards'] = self.allowed()
        return wrong + ([] if '"always": true' in row['allowed_afterwards'] else ['always was not written down'])

    def stop(self, row):
        self.say(LONG)
        states, seen, job = self.until_job('working', 240)
        row['before_the_stop'] = states
        wrong = [w for w in ('waiting' in states and 'a card stood though always is allowed',
                             not seen and 'the job never came to work: %s' % states) if w]
        # The connection cut and opened again: the hello has the job.
        back = self.hello().get('job') or {}
        row['after_the_connection_came_back'] = back.get('state')
        self.shot('stop-before.png')
        other, _ = self.post({'thread_id': self.chat, 'kind': 'job_stop', 'job_id': 'a-job-that-is-over'})
        row['stop_for_another_job'] = other.get('status')
        time.sleep(2)
        row['still_running_after_it'] = (self.hello().get('job') or {}).get('state')
        stopped, _ = self.post({'thread_id': self.chat, 'kind': 'job_stop', 'job_id': back.get('id')})
        row['stop'] = stopped
        time.sleep(3)
        row['hello_after'] = (self.hello().get('job') or {}).get('state')
        row['mac_stop_button_gone'] = not self.present('Stop')
        self.shot('stop-after.png')
        again, _ = self.post({'thread_id': self.chat, 'kind': 'job_stop', 'job_id': back.get('id')})
        row['stop_again'] = {'status': again.get('status')}
        return wrong + [w for w in (back.get('state') not in RUNNING and 'the reconnected phone was not given the running job',
                                    (other.get('status') != 409 or row['still_running_after_it'] not in RUNNING) and 'a Stop kept for another job stopped this one',
                                    not (stopped.get('status') == 200 and stopped['body'].get('stopped') is True) and 'the Mac did not say stopped',
                                    row['hello_after'] != 'stopped' and 'the job does not say stopped',
                                    not row['mac_stop_button_gone'] and 'Rich still has the pointer') if w]

    def run(self, step):
        row = {'step': step}
        row['wrong'] = getattr(self, step.replace('-', '_'))(row)
        return self.keep(row)

    def off(self):
        if self.pairing is None:
            return
        try:
            self.front()
            print('connect-off ' + json.dumps(self.pairing.connect_off(), ensure_ascii=False), flush=True)
        except (StepFailed, mobile.StepFailed, RuntimeError, subprocess.TimeoutExpired) as exc:
            print('WRONG RichConnect was not turned off: %s' % exc, flush=True)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--expect-sha', required=True, help='the commit the bundle under test was built from')
    p.add_argument('--steps', default=','.join(STEPS))
    p.add_argument('--job-within', type=float, default=600)
    p.set_defaults(route='connect', iphone=None, writing=1.0, fresh_login=False, relaunch_within=130.0)
    a = p.parse_args()
    steps = a.steps.split(',')
    if [s for s in steps if s not in STEPS]:
        p.error('a step is one of ' + ', '.join(STEPS))
    sys.path.insert(0, str(HERE))
    walk, bad = PhoneOkayWalk(a), []
    try:
        walk.ready()
        for step in steps:
            try:
                row = walk.run(step)
            except (StepFailed, mobile.StepFailed, RuntimeError, subprocess.TimeoutExpired, KeyError) as exc:
                bad.append('%s: %s' % (step, exc))
                walk.shot(step + '-failed.png')
                if step in ('pair', 'today'):  # nothing after these can be asked without them
                    break
                continue
            print(json.dumps(row, ensure_ascii=False), flush=True)
            bad += ['%s: %s' % (step, w) for w in row['wrong']]
    except (StepFailed, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        bad.append(str(exc))
    finally:
        walk.off()
        try:
            (a.out / 'app.log').write_text(''.join('%d %s\n' % row for row in walk.log()))
        except Exception as exc:  # noqa: BLE001 - the evidence above is the one to report
            print('evidence not kept: %s' % exc, flush=True)
    for line in bad:
        print('WRONG ' + line, flush=True)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
