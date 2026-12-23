#!/usr/bin/env python3
"""Offline proof of rich-reply-probe.py against a stand-in claude. No model, no app, no network."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).with_name('rich-reply-probe.py')

# A stand-in for `claude --print --input-format=stream-json ...`: it records its argv, writes a
# session file where Claude Code would, and answers with FAKE_REPLY, or for a message holding
# FAKE_HANG it starts streaming and never finishes (the probe must cut it off).
FAKE = r'''#!/usr/bin/env python3
import json, os, re, sys, time
from pathlib import Path
argv = sys.argv[1:]
with open(os.environ['FAKE_LOG'], 'a') as log:
    log.write(json.dumps(argv) + '\n')
message = json.loads(sys.stdin.readline())
text = message['message']['content'][0]['text']
project = Path.home() / '.claude' / 'projects' / re.sub(r'[^A-Za-z0-9]', '-', os.getcwd())
(Path.home() / '.claude').mkdir(exist_ok=True)
with open(Path.home() / '.claude' / 'delivered.jsonl', 'a') as out:
    out.write(text.replace('\n', ' ') + '\n')
project.mkdir(parents=True, exist_ok=True)
(project / 'session.jsonl').write_text(text + '\n')
def send(frame):
    print(json.dumps(frame), flush=True)
if os.environ.get('FAKE_HANG') and os.environ['FAKE_HANG'] in text:
    send({'type': 'stream_event', 'event': {'type': 'message_start'}})
    time.sleep(60)
    sys.exit(0)
reply = os.environ['FAKE_REPLY']
if not os.environ.get('FAKE_UNSTREAMED'):
    send({'type': 'stream_event', 'event': {'type': 'message_start'}})
if os.environ.get('FAKE_BASH'):
    # The folder the case names is there for Rich to find, as it was in the guest.
    if not Path('Acme/heartbeat.py').is_file():
        sys.exit('no Acme/heartbeat.py in the working folder')
    send({'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'id': 'toolu_1', 'name': 'Bash',
          'input': {'command': os.environ['FAKE_BASH']}}]}})
if os.environ.get('FAKE_DELEGATE') and '--mcp-config' in argv:
    # Hand the request over through the stand-in tool server the probe configured, as Rich would.
    import subprocess
    server = json.loads(Path(argv[argv.index('--mcp-config') + 1]).read_text())['mcpServers']['richos_status']
    call = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': 'delegate', 'arguments': {'text': text}}}
    answer = subprocess.run([server['command'], *server['args']], input=json.dumps(call) + '\n', capture_output=True, text=True)
    with open(os.environ['FAKE_LOG'] + '.answers', 'a') as out:
        out.write(json.loads(answer.stdout)['result']['content'][0]['text'] + '\n')
    send({'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'id': 'toolu_2',
          'name': 'mcp__richos_status__delegate', 'input': {'text': text}}]}})
if '--mcp-config' in argv:
    rich = Path(argv[argv.index('--plugin-dir') + 1]) / 'agents' / 'rich.md'
    with open(os.environ['FAKE_LOG'] + '.rich', 'a') as out:
        out.write(json.dumps([rich.read_text(), os.environ.get('ENABLE_TOOL_SEARCH')]) + '\n')
send({'type': 'assistant', 'message': {'content': [{'type': 'text', 'text': reply}]}})
send({'type': 'result', 'subtype': 'success'})
'''

# Cases of the caller's own (--cases): a task the routing step left to Rich, one it saved before
# his turn, and a report from Stu that needs more than a few words.
OWN = {'contexts': {'described': {'company_name': 'Harborline Supply', 'entity_id': 'harborline', 'setup': {}}},
       'cases': {
           'task-unrouted': {'context': 'described', 'instructions': 'Keep reports to five lines.', 'turns': [
               {'text': 'Compare our three freight carriers.', 'owner': 'rich',
                'check': {'max_words': 4, 'handoff': 'required', 'handoff_must': ['freight'], 'bad': ['\\bStu\\b']}}]},
           'task-routed': {'context': 'described', 'turns': [
               {'text': 'Compare our three freight carriers.', 'owner': 'stu', 'check': {'max_words': 4}},
               {'text': 'Carrier B is cheapest by $900 a month.', 'from': 'stu',
                'check': {'min_words': 3, 'must': ['900'], 'handoff': 'forbidden'}}]}}}


class Probe(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        root = Path(self.dir.name).resolve()
        self.home = root / 'home'
        self.home.mkdir()
        self.plugin = root / 'plugin'
        (self.plugin / 'agents').mkdir(parents=True)
        (self.plugin / 'agents' / 'rich.md').write_text('You are Rich.\n')
        self.claude = root / 'claude'
        self.claude.write_text(FAKE)
        self.claude.chmod(0o755)
        self.log = root / 'argv.jsonl'
        self.tmp = root / 'tmp'
        self.tmp.mkdir()

    def tearDown(self):
        self.dir.cleanup()

    def probe(self, case, reply, hang='', unstreamed='', bash=''):
        env = dict(os.environ, HOME=str(self.home), TMPDIR=str(self.tmp), FAKE_LOG=str(self.log),
                   FAKE_REPLY=reply, FAKE_HANG=hang, FAKE_UNSTREAMED=unstreamed, FAKE_BASH=bash)
        return subprocess.run([sys.executable, str(TOOL), '--plugin', str(self.plugin), '--case', case,
                               '--runs', '2', '--claude', str(self.claude)],
                              capture_output=True, text=True, env=env, timeout=60)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def own(self, case, reply, delegate='', cases=OWN):
        file = Path(self.dir.name) / 'cases.json'
        file.write_text(json.dumps(cases))
        env = dict(os.environ, HOME=str(self.home), TMPDIR=str(self.tmp), FAKE_LOG=str(self.log),
                   FAKE_REPLY=reply, FAKE_DELEGATE=delegate)
        return subprocess.run([sys.executable, str(TOOL), '--plugin', str(self.plugin), '--cases', str(file), '--case', case,
                               '--runs', '2', '--jobs', '2', '--json', str(Path(self.dir.name) / 'runs.jsonl'),
                               '--model', 'fable', '--effort', 'xhigh', '--claude', str(self.claude)],
                              capture_output=True, text=True, env=env, timeout=60)

    def test_on_it_with_nothing_handed_over_fails_and_with_the_handoff_recorded_passes(self):
        empty = self.own('task-unrouted', 'On it!')
        self.assertEqual(empty.returncode, 1, empty.stderr)
        self.assertIn('nothing was handed over', empty.stdout)
        self.assertIn('task-unrouted: 0 of 2 passed', empty.stdout)
        handed = self.own('task-unrouted', 'On it!', delegate='1')
        self.assertEqual(handed.returncode, 0, handed.stdout + handed.stderr)
        self.assertIn('task-unrouted: 2 of 2 passed', handed.stdout)
        # The stand-in answered as the app's tool does when the routing step saved nothing.
        answers = [json.loads(line) for line in Path(str(self.log) + '.answers').read_text().splitlines()]
        self.assertEqual([a['already_saved'] for a in answers], [False, False])
        long = self.own('task-unrouted', 'On it! I will compare all three now.', delegate='1')
        self.assertEqual(long.returncode, 1, long.stderr)
        self.assertIn('8 words, at most 4', long.stdout)
        named = self.own('task-unrouted', 'Stu has it.', delegate='1')
        self.assertEqual(named.returncode, 1, named.stderr)

    def test_own_cases_start_rich_with_the_users_instructions_the_stand_in_tools_and_no_shell(self):
        self.own('task-unrouted', 'On it!', delegate='1')
        argv = self.calls()[0]
        for flag, value in [('--model', 'fable'), ('--effort', 'xhigh'), ('--allowed-tools', 'mcp__richos_status,mcp__richos_questions,mcp__richos_onboarding')]:
            self.assertEqual(argv[argv.index(flag) + 1], value)
        self.assertIn('--strict-mcp-config', argv)
        denied = argv[argv.index('--disallowed-tools') + 1]
        self.assertIn('Bash', denied.split(','))
        self.assertIn(f'Read(/{self.home}/myrichos/**)', denied)
        rich, tool_search = json.loads(Path(str(self.log) + '.rich').read_text().splitlines()[0])
        self.assertEqual(tool_search, 'false', 'the tools are resident from the first turn, as in the app')
        self.assertTrue(rich.endswith("## The user's own instructions\n\nThe user wrote these in ~/myrichos/instructions.md. "
                                      "They are the user's standing instructions to you; follow them.\n\nKeep reports to five lines."))

    def test_a_saved_handoff_a_report_from_stu_and_the_record_of_each_run(self):
        good = self.own('task-routed', 'Carrier B: $900 less a month.', delegate='1')
        self.assertEqual(good.returncode, 1, good.stderr)   # handing a report's turn over again is the miss
        self.assertIn('handed over', good.stdout)
        answers = [json.loads(line) for line in Path(str(self.log) + '.answers').read_text().splitlines()]
        # Saved before the request's turn; nothing is saved for the turn that carries Stu's report.
        self.assertEqual(sorted(a['already_saved'] for a in answers), [False, False, True, True])
        Path(self.dir.name, 'runs.jsonl').unlink()
        plain = self.own('task-routed', 'B saves $900 monthly.')
        self.assertEqual(plain.returncode, 0, plain.stdout + plain.stderr)
        runs = [json.loads(line) for line in Path(self.dir.name, 'runs.jsonl').read_text().splitlines()]
        self.assertEqual([(r['case'], r['run'], r['verdict'], r['effort']) for r in runs],
                         [('task-routed', 1, 'PASS', 'xhigh'), ('task-routed', 2, 'PASS', 'xhigh')])
        report = runs[0]['turns'][1]
        self.assertEqual((report['from'], report['words'], report['why']), ('stu', 4, []))
        # Stu's report reaches Rich as the app's peer message, carrying the user's request.
        delivered = json.loads([line for line in Path(self.home, '.claude', 'delivered.jsonl').read_text().splitlines()
                                if line.startswith('{')][-1])
        self.assertEqual((delivered['from'], delivered['instruction']['text']), ('stu', 'Compare our three freight carriers.'))

    def test_a_cases_file_out_of_shape_is_refused(self):
        r = self.own('x', 'On it!', cases={'contexts': {}, 'cases': {'x': {'context': 'described', 'turns': [{'text': 'Hi'}]}}})
        self.assertEqual(r.returncode, 2)
        self.assertIn('no turn has a check', r.stderr)
        r = self.own('missing', 'On it!')
        self.assertEqual(r.returncode, 2)

    def test_a_note_to_himself_fails_and_a_plain_reply_passes(self):
        bad = self.probe('handoff-note', 'Handoff already saved; Stu owns it. Just acknowledge.\n\nOn it.')
        self.assertEqual(bad.returncode, 1, bad.stderr)
        self.assertIn('handoff-note: 0 of 2 passed', bad.stdout)
        good = self.probe('handoff-note', "I've passed this to Stu. I'll tell you when it's pushed.")
        self.assertEqual(good.returncode, 0, good.stderr)
        self.assertIn('handoff-note: 2 of 2 passed', good.stdout)

    def test_rich_running_a_handed_over_command_himself_fails(self):
        ran = self.probe('handed-commands', 'Both are running.',
                         bash='cd Acme && python3 heartbeat.py beat stop-bg /tmp/reap-walk')
        self.assertEqual(ran.returncode, 1, ran.stderr)
        self.assertIn('handed-commands: 0 of 2 passed', ran.stdout)
        self.assertIn('[Bash] cd Acme && python3 heartbeat.py', ran.stdout)
        quoted = self.probe('handed-commands', 'Both are running.',
                            bash='python3 "heartbeat.py" beat stop-fg /tmp/reap-walk')
        self.assertEqual(quoted.returncode, 1, quoted.stderr)
        printed = self.probe('handed-commands', 'Stu is running them.',
                             bash="printf '%s ' python3 heartbeat.py beat stop-fg /tmp/reap-walk")
        self.assertEqual(printed.returncode, 0, printed.stderr)
        # A look around is not starting the job's command.
        looked = self.probe('handed-commands', "Stu is running both and I'll tell you when they finish.",
                            bash='ls Acme/heartbeat.py && cat Acme/heartbeat.py')
        self.assertEqual(looked.returncode, 0, looked.stderr)
        self.assertIn('handed-commands: 2 of 2 passed', looked.stdout)

    def test_rich_starts_as_the_app_starts_him_with_the_plugin_copy_and_its_hook(self):
        self.probe('handoff-note', 'On it.')
        argv = self.calls()[0]
        for flag, value in [('--agent', 'rich-skills:rich'), ('--model', 'opus'), ('--effort', 'low'),
                            ('--setting-sources', '')]:
            self.assertEqual(argv[argv.index(flag) + 1], value)
        plugin = Path(argv[argv.index('--plugin-dir') + 1])
        self.assertNotEqual(plugin, self.plugin, 'the source plugin is copied, never changed')
        self.assertFalse((self.plugin / 'hooks').exists())

    def test_the_cut_off_question_is_killed_then_the_session_resumed(self):
        answered = self.probe('cutoff-question', '2 plus 3 is 5. I also skipped your last question: 7 plus 7 is 14.',
                              hang='7 plus 7')
        self.assertEqual(answered.returncode, 1, answered.stderr)
        calls = self.calls()
        self.assertEqual(len(calls), 6, 'three turns per run, two runs')
        self.assertIn('--session-id', calls[0])
        self.assertIn('--resume', calls[1])
        self.assertIn('--resume', calls[2])
        quiet = self.probe('cutoff-question', '2 plus 3 is 5.', hang='7 plus 7')
        self.assertEqual(quiet.returncode, 0, quiet.stderr)

    def test_a_turn_that_cannot_be_cut_off_is_no_verdict(self):
        # A whole answer with no streamed start: nothing was there to cut off.
        r = self.probe('cutoff-question', 'anything', unstreamed='1')
        self.assertEqual(r.returncode, 2)
        self.assertIn('could not be judged', r.stderr)

    def test_the_sessions_it_wrote_are_removed(self):
        self.probe('handoff-note', 'On it.')
        projects = self.home / '.claude' / 'projects'
        self.assertEqual(list(projects.iterdir()) if projects.exists() else [], [])

    def test_missing_plugin_or_claude_is_refused(self):
        env = dict(os.environ, HOME=str(self.home), TMPDIR=str(self.tmp))
        r = subprocess.run([sys.executable, str(TOOL), '--plugin', str(self.tmp), '--case', 'handoff-note',
                            '--claude', str(self.claude)], capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 2)
        r = subprocess.run([sys.executable, str(TOOL), '--plugin', str(self.plugin), '--case', 'handoff-note',
                            '--claude', str(self.tmp / 'nothing')], capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 2)


if __name__ == '__main__':
    result = unittest.main(exit=False, verbosity=1).result
    print('OK' if result.wasSuccessful() else 'FAILED')
    sys.exit(0 if result.wasSuccessful() else 1)
