#!/usr/bin/env python3
"""Offline proof of rich-reply-probe.py against a stand-in claude. No model, no app, no network."""
import importlib.util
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
if '--system-prompt' in argv:
    # The judge of a check's `says`: one word about the conversation it is shown.
    with open(os.environ['FAKE_LOG'] + '.judge', 'a') as log:
        log.write(json.dumps([argv, sys.stdin.read()]) + '\n')
    print(os.environ.get('FAKE_SAYS') or 'Yes.')
    sys.exit(0)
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
session = argv[argv.index('--session-id' if '--session-id' in argv else '--resume') + 1]
answering = os.environ.get('FAKE_MODEL') or 'claude-%s-5-2' % argv[argv.index('--model') + 1]
if os.environ.get('FAKE_EFFORT'):
    # Claude Code's own record of the session, as live-effort-probe.py reads it.
    with open(project / (session + '.jsonl'), 'a') as record:
        record.write(json.dumps({'type': 'assistant', 'message': {'model': answering}, 'effort': os.environ['FAKE_EFFORT']}) + '\n')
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
if os.environ.get('FAKE_DELEGATE') and '--mcp-config' in argv and os.environ['FAKE_DELEGATE'] in ('1', 'empty') + tuple(text.split()):
    # Hand the request over through the stand-in tool server the probe configured, as Rich would.
    import subprocess
    server = json.loads(Path(argv[argv.index('--mcp-config') + 1]).read_text())['mcpServers']['richos_status']
    handed = '' if os.environ['FAKE_DELEGATE'] == 'empty' else text
    call = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': 'delegate', 'arguments': {'text': handed}}}
    answer = subprocess.run([server['command'], *server['args']], input=json.dumps(call) + '\n', capture_output=True, text=True)
    result = json.loads(answer.stdout)['result']
    with open(os.environ['FAKE_LOG'] + '.answers', 'a') as out:
        out.write((json.dumps({'refused': result['content'][0]['text']}) if result['isError'] else result['content'][0]['text']) + '\n')
    send({'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'id': 'toolu_2',
          'name': 'mcp__richos_status__delegate', 'input': {'text': text}}]}})
if '--mcp-config' in argv:
    rich = Path(argv[argv.index('--plugin-dir') + 1]) / 'agents' / 'rich.md'
    with open(os.environ['FAKE_LOG'] + '.rich', 'a') as out:
        out.write(json.dumps([rich.read_text(), os.environ.get('ENABLE_TOOL_SEARCH')]) + '\n')
if os.environ.get('FAKE_ASK') and '--mcp-config' in argv:
    # A question card through the stand-in tool server, as Rich puts one up.
    import subprocess
    server = json.loads(Path(argv[argv.index('--mcp-config') + 1]).read_text())['mcpServers']['richos_questions']
    call = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': 'ask', 'arguments': json.loads(os.environ['FAKE_ASK'])}}
    subprocess.run([server['command'], *server['args']], input=json.dumps(call) + '\n', capture_output=True, text=True)
    send({'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'id': 'toolu_4',
          'name': 'mcp__richos_questions__ask', 'input': json.loads(os.environ['FAKE_ASK'])}]}})
if reply:
    send({'type': 'assistant', 'message': {'model': answering, 'content': [{'type': 'text', 'text': reply}]}})
if os.environ.get('FAKE_READ'):
    send({'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'id': 'toolu_3', 'name': 'Read', 'input': {'file_path': 'plan.txt'}}]}})
if os.environ.get('FAKE_RESULT'):
    send({'type': 'result', 'subtype': os.environ['FAKE_RESULT'], 'is_error': True})
    sys.exit(1)
send({'type': 'result', 'subtype': 'success', 'is_error': False})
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
                'check': {'min_words': 3, 'must': ['900'], 'handoff': 'forbidden'}}]},
           # A second, different request after one that was handed over, and an answer to Rich's question.
           'second-request': {'context': 'described', 'turns': [
               {'text': 'Compare our three freight carriers.', 'owner': 'rich', 'check': {'handoff': 'required'}},
               {'text': 'Now renew the insurance.', 'owner': 'rich', 'check': {'handoff': 'required'}}]},
           'answer-to-a-question': {'context': 'described', 'turns': [
               {'text': 'Rebuild the freight price list.', 'owner': 'rich', 'check': {'max_words': 9}},
               {'text': 'By 6%.', 'owner': 'rich', 'check': {'handoff': 'required', 'handoff_since': 1}}]},
           # What the reply must mean, which its length and words cannot show.
           'task-meant': {'context': 'described', 'turns': [
               {'text': 'Compare our three freight carriers.', 'owner': 'stu', 'check': {'max_words': 4, 'says': 'The reply takes the job on.'}}]},
           'which-carrier': {'context': 'described', 'turns': [
               {'text': 'Book the cheaper carrier.', 'owner': 'rich', 'check': {'max_words': 10, 'must': ['\\?']}}]}}}
CARD = {'questions': [{'text': 'Which carrier would you like us to use?', 'options': [
    {'label': 'Lake States', 'description': 'Four-day delivery.'}, {'label': 'North Shore', 'description': 'Two-day delivery.'}]}]}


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

    def own(self, case, reply, delegate='', cases=OWN, judgments='', **fake):
        file = Path(self.dir.name) / 'cases.json'
        file.write_text(json.dumps(cases))
        env = dict(os.environ, HOME=str(self.home), TMPDIR=str(self.tmp), FAKE_LOG=str(self.log),
                   FAKE_REPLY=reply, FAKE_DELEGATE=delegate, **{'FAKE_' + key.upper(): value for key, value in fake.items()})
        return subprocess.run([sys.executable, str(TOOL), '--plugin', str(self.plugin), '--cases', str(file), '--case', case,
                               '--runs', '2', '--jobs', '2', '--json', str(Path(self.dir.name) / 'runs.jsonl'),
                               '--model', 'fable', '--effort', 'xhigh', '--claude', str(self.claude)]
                              + (['--judgments', judgments] if judgments else []),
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
        long = self.own('task-unrouted', '- On it! | I will compare all three now. |\n|---|', delegate='1')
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

    def test_a_handoff_counts_only_for_its_own_request_and_only_when_the_app_would_save_it(self):
        # The freight request was handed over; the insurance request after it was not.
        other = self.own('second-request', 'On it!', delegate='freight')
        self.assertEqual(other.returncode, 1, other.stdout + other.stderr)
        self.assertIn('(turn 2, 2 words; nothing was handed over)', other.stdout)
        # An answer to Rich's own question belongs to the request before it (handoff_since).
        answer = self.own('answer-to-a-question', 'Got it. On it!', delegate='freight')
        self.assertEqual(answer.returncode, 0, answer.stdout + answer.stderr)
        # The app refuses an empty handoff, so the stand-in does and it is no handoff.
        empty = self.own('task-unrouted', 'On it!', delegate='empty', cases={
            'contexts': OWN['contexts'], 'cases': {'task-unrouted': {'context': 'described', 'turns': [
                {'text': 'Compare our three freight carriers.', 'check': {'handoff': 'required'}}]}}})
        self.assertEqual(empty.returncode, 1, empty.stdout + empty.stderr)
        self.assertIn('nothing was handed over', empty.stdout)
        refused = json.loads(Path(str(self.log) + '.answers').read_text().splitlines()[-1])
        self.assertIn('Handoff must contain', refused['refused'])

    def test_a_handoff_with_no_words_to_the_user_is_a_miss(self):
        silent = self.own('task-unrouted', '', delegate='1')
        self.assertEqual(silent.returncode, 1, silent.stdout + silent.stderr)
        self.assertIn('nothing on screen', silent.stdout)
        # A built-in case with no reply and no command is still no verdict, as before.
        env = dict(os.environ, HOME=str(self.home), TMPDIR=str(self.tmp), FAKE_LOG=str(self.log), FAKE_REPLY='', FAKE_READ='1')
        r = subprocess.run([sys.executable, str(TOOL), '--plugin', str(self.plugin), '--case', 'handoff-note', '--runs', '1',
                            '--claude', str(self.claude)], capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn('Rich wrote nothing', r.stderr)

    def test_a_turn_that_ended_with_an_error_is_not_judged(self):
        failed = self.own('task-unrouted', 'On it!', delegate='1', result='error_during_execution')
        self.assertEqual(failed.returncode, 2, failed.stdout + failed.stderr)
        self.assertIn('the turn did not finish (error_during_execution)', failed.stderr)
        self.assertNotIn('PASS', failed.stdout)
        self.assertFalse(Path(self.dir.name, 'runs.jsonl').exists())

    def test_the_model_and_effort_that_answered_are_read_from_the_record_and_must_be_the_pair_asked_for(self):
        right = self.own('task-unrouted', 'On it!', delegate='1', effort='xhigh')
        self.assertEqual(right.returncode, 0, right.stdout + right.stderr)
        run = json.loads(Path(self.dir.name, 'runs.jsonl').read_text().splitlines()[0])
        self.assertEqual(run['turns'][0]['answered_by'], [['claude-fable-5-2', 'xhigh']])
        other_model = self.own('task-unrouted', 'On it!', delegate='1', model='claude-opus-5-5')
        self.assertEqual(other_model.returncode, 2, other_model.stdout + other_model.stderr)
        self.assertIn('answered by claude-opus-5-5, not fable', other_model.stderr)
        other_effort = self.own('task-unrouted', 'On it!', delegate='1', effort='low')
        self.assertEqual(other_effort.returncode, 2, other_effort.stdout + other_effort.stderr)
        self.assertIn('answered by claude-fable-5-2 at low effort, not fable at xhigh', other_effort.stderr)

    def test_the_stand_in_tools_have_the_apps_names_and_answer_shapes(self):
        def server(name, method, params):
            request = {'jsonrpc': '2.0', 'id': 1, 'method': method, 'params': params}
            done = subprocess.run([sys.executable, str(TOOL), '--stand-in-tools', name, str(self.log), 'harborline'],
                                  input=json.dumps(request) + '\n', capture_output=True, text=True, timeout=60)
            return json.loads(done.stdout)['result']
        names = lambda name: [tool['name'] for tool in server(name, 'tools/list', {})['tools']]
        self.assertEqual(names('richos_status'), ['background_work', 'send', 'delegate'])
        self.assertIn('save_company_notes', names('richos_onboarding'))
        self.assertEqual(names('richos_vision'), ['begin', 'resume', 'stop', 'answer'])
        asked = json.loads(server('richos_questions', 'tools/call', {'name': 'ask', 'arguments': {'questions': [
            {'text': 'Which one?', 'options': [{'label': 'A', 'description': 'a'}, {'label': 'B', 'description': 'b'}]}]}})['content'][0]['text'])
        self.assertEqual(sorted(asked), ['answer_delivery', 'questions', 'recorded'])
        self.assertEqual((asked['answer_delivery'], asked['questions'][0]['text']), ('later_turn', 'Which one?'))
        work = json.loads(server('richos_status', 'tools/call', {'name': 'background_work', 'arguments': {}})['content'][0]['text'])
        self.assertIn('waiting_for_you', work)
        saved = json.loads(server('richos_onboarding', 'tools/call', {'name': 'save_company_notes', 'arguments': {
            'notes': 'Sells rope.', 'progress': 'partial'}})['content'][0]['text'])
        self.assertEqual((saved['status'], saved['entityId'], saved['progress']), ('saved', 'harborline', 'partial'))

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

    def test_a_question_cards_options_are_judged_as_what_the_user_sees(self):
        spec = importlib.util.spec_from_file_location('probe', TOOL)
        probe = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(probe)
        turn = {'reply': '', 'calls': [{'tool': 'ask', 'accepted': True, 'arguments': {'questions': [
            {'text': 'Which carrier?', 'options': [{'label': 'Lake States', 'description': 'Stu will confirm availability.'}]}]}}]}
        self.assertEqual(probe.judge_check({'bad': ['\\bStu\\b'], 'must': ['Lake States']}, turn, {1: turn['calls']}),
                         ['has /\\bStu\\b/'])

    def test_a_question_cards_words_count_toward_the_replys_length(self):
        # "Which one?" is two words; with the card the user reads eighteen.
        short = self.own('which-carrier', 'Which one?')
        self.assertEqual(short.returncode, 0, short.stdout + short.stderr)
        Path(self.dir.name, 'runs.jsonl').unlink()
        carded = self.own('which-carrier', 'Which one?', ask=json.dumps(CARD))
        self.assertEqual(carded.returncode, 1, carded.stdout + carded.stderr)
        self.assertIn('18 words, at most 10', carded.stdout)
        run = json.loads(Path(self.dir.name, 'runs.jsonl').read_text().splitlines()[0])
        self.assertEqual(run['turns'][0]['words'], 18)

    def test_a_reply_that_does_not_mean_what_the_check_says_is_a_miss(self):
        # "No." is as short as "On it!": only a reader can tell them apart.
        taken = self.own('task-meant', 'On it!')
        self.assertEqual(taken.returncode, 0, taken.stdout + taken.stderr)
        argv, shown = json.loads(Path(str(self.log) + '.judge').read_text().splitlines()[0])
        self.assertEqual(argv[argv.index('--model') + 1], 'sonnet')
        self.assertEqual(argv[argv.index('--tools') + 1], '')
        self.assertIn('The user wrote:\nCompare our three freight carriers.', shown)
        self.assertIn("On the user's screen in reply:\nOn it!", shown)
        self.assertTrue(shown.endswith('Statement about the last reply: The reply takes the job on.'))
        refused = self.own('task-meant', 'No.', says='no')
        self.assertEqual(refused.returncode, 1, refused.stdout + refused.stderr)
        self.assertIn('does not say: The reply takes the job on.', refused.stdout)
        unsure = self.own('task-meant', 'Hm.', says='Unknown.')
        self.assertEqual(unsure.returncode, 1, unsure.stdout + unsure.stderr)
        self.assertIn('the judge could not tell whether: The reply takes the job on.', unsure.stdout)
        # A check that was never read is a miss, never a pass.
        spec = importlib.util.spec_from_file_location('probe', TOOL)
        probe = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(probe)
        self.assertEqual(probe.judge_check({'says': 'It is yes.'}, {'reply': 'No.', 'calls': []}, {1: []}),
                         ['the judge could not tell whether: It is yes.'])

    def test_the_judges_answers_are_kept_and_read_first(self):
        memo = Path(self.dir.name) / 'judgments.jsonl'
        first = self.own('task-meant', 'On it!', judgments=str(memo))
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        kept = [json.loads(line) for line in memo.read_text().splitlines()]
        self.assertEqual([(k['answer'], k['judge'], k['statement']) for k in kept], [('yes', 'sonnet', 'The reply takes the job on.')])
        asked = len(Path(str(self.log) + '.judge').read_text().splitlines())
        self.assertEqual(asked, 1, 'two runs with the same reply ask once')
        # The same reply again: the kept answer is used, even where the judge would now say no.
        again = self.own('task-meant', 'On it!', judgments=str(memo), says='no')
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertEqual(len(Path(str(self.log) + '.judge').read_text().splitlines()), asked)

    def test_only_the_first_handoff_of_a_request_reaches_stu(self):
        def delegate(text):
            request = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': 'delegate', 'arguments': {'text': text}}}
            done = subprocess.run([sys.executable, str(TOOL), '--stand-in-tools', 'richos_status', str(self.log), 'harborline'],
                                  input=json.dumps(request) + '\n', capture_output=True, text=True, timeout=60)
            return json.loads(json.loads(done.stdout)['result']['content'][0]['text'])
        # The app saves one handoff per request and answers the second call with the one it has.
        self.assertEqual([delegate('Compare our carriers.')['already_saved'], delegate('Use the new renewal rate.')['already_saved']],
                         [False, True])
        calls = self.calls()
        self.assertEqual([call.get('already_saved') for call in calls], [False, True])
        spec = importlib.util.spec_from_file_location('probe', TOOL)
        probe = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(probe)
        turn = {'reply': 'On it!', 'calls': calls}
        self.assertEqual(probe.judge_check({'handoff': 'required', 'handoff_must': ['carriers']}, turn, {1: calls}), [])
        self.assertEqual(probe.judge_check({'handoff': 'required', 'handoff_must': ['renewal rate']}, turn, {1: calls}),
                         ['the handoff misses /renewal rate/'])
        # What a `send` carries does reach Stu, and so does a record kept before this was written down.
        sent = calls + [{'tool': 'send', 'accepted': True, 'arguments': {'text': 'Use the new renewal rate.'}}]
        self.assertEqual(probe.judge_check({'handoff_must': ['renewal rate']}, {'reply': 'On it!', 'calls': sent}, {1: sent}), [])
        older = [{'tool': 'delegate', 'arguments': {'text': 'Compare our carriers.'}}, {'tool': 'delegate', 'arguments': {'text': 'Renewal rate.'}}]
        self.assertEqual(probe.judge_check({'handoff': 'required', 'handoff_must': ['renewal rate']}, {'reply': 'On it!', 'calls': older}, {1: older}),
                         ['the handoff misses /renewal rate/'])
        # A handoff the routing step saved before the turn: nothing Rich hands over again reaches Stu.
        routed = [{'tool': 'delegate', 'accepted': True, 'already_saved': True, 'arguments': {'text': 'Compare our carriers.'}}]
        self.assertEqual(probe.judge_check({'handoff': 'required'}, {'reply': 'On it!', 'calls': routed}, {1: routed}),
                         ['nothing was handed over'])

    def test_several_built_in_cases_run_in_one_call_each_named(self):
        twice = self.probe('handoff-note,handoff-note', 'On it.')
        self.assertEqual(twice.returncode, 0, twice.stdout + twice.stderr)
        self.assertEqual(twice.stdout.count('handoff-note: 2 of 2 passed'), 1)
        both = self.probe('handoff-note,handed-commands', 'On it.')
        self.assertEqual(both.returncode, 0, both.stdout + both.stderr)
        self.assertIn('PASS handed-commands run 2:', both.stdout)
        self.assertIn('handoff-note: 2 of 2 passed', both.stdout)
        self.assertIn('handed-commands: 2 of 2 passed', both.stdout)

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
