#!/usr/bin/env python3
"""Offline proof of routing-probe.py against a stand-in claude. No model, no app, no network."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).with_name('routing-probe.py')

# A stand-in for the classifier's `claude -p --input-format stream-json ...`: it records its argv
# and every message it is sent, and answers each as Haiku with FAKE_LABEL as the result (an error
# result when FAKE_ERROR is set).
FAKE = r'''#!/usr/bin/env python3
import json, os, sys
with open(os.environ['FAKE_LOG'], 'a') as log:
    log.write(json.dumps({'argv': sys.argv[1:]}) + '\n')
for line in sys.stdin:
    with open(os.environ['FAKE_LOG'], 'a') as log:
        log.write(json.dumps({'sent': json.loads(line)['message']['content']}) + '\n')
    warmup = json.loads(json.loads(line)['message']['content']).get('warmup')
    label = os.environ.get('FAKE_WARMUP', 'uncertain') if warmup else os.environ['FAKE_LABEL']
    print(json.dumps({'type': 'system', 'subtype': 'init', 'tools': []}), flush=True)
    print(json.dumps({'type': 'assistant', 'message': {'model': 'claude-haiku-5-5',
                      'content': [{'type': 'text', 'text': label}]}}), flush=True)
    print(json.dumps({'type': 'result', 'is_error': os.environ.get('FAKE_ERROR') == ('warmup' if warmup else '1'), 'result': label}),
          flush=True)
'''


class Probe(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        root = Path(self.dir.name).resolve()
        self.engine = root / 'engine'
        (self.engine / 'app' / 'agents').mkdir(parents=True)
        (self.engine / 'app' / 'routing.md').write_text('You classify.\n')
        (self.engine / 'app' / 'agents' / 'rich.md').write_text('You are Rich.\n')
        (self.engine / 'app' / 'agents' / 'stu.md').write_text('You are Stu.\n')
        (self.engine / 'app' / 'meeting-history.md').write_text('Meetings are here.\n')
        self.claude = root / 'claude'
        self.claude.write_text(FAKE)
        self.claude.chmod(0o755)
        self.log = root / 'log.jsonl'

    def tearDown(self):
        self.dir.cleanup()

    def probe(self, case, label, engine=None, claude=None, error='', warmup='uncertain'):
        env = dict(os.environ, FAKE_LOG=str(self.log), FAKE_LABEL=label, FAKE_ERROR=error, FAKE_WARMUP=warmup)
        return subprocess.run([sys.executable, str(TOOL), '--engine', str(engine or self.engine), '--case', case,
                               '--runs', '2', '--claude', str(claude or self.claude)],
                              capture_output=True, text=True, env=env, timeout=60)

    def rows(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def test_a_handoff_of_a_request_rich_was_asked_to_do_fails_and_rich_keeping_it_passes(self):
        bad = self.probe('write-it-yourself', 'new_stu_handoff')
        self.assertEqual(bad.returncode, 1, bad.stderr)
        self.assertIn('write-it-yourself: 0 of 2 passed', bad.stdout)
        good = self.probe('write-it-yourself', 'rich_handles_message')
        self.assertEqual(good.returncode, 0, good.stderr)
        self.assertIn('write-it-yourself: 2 of 2 passed', good.stdout)

    def test_delegated_work_fails_only_when_rich_keeps_it(self):
        self.assertEqual(self.probe('delegated-work', 'new_stu_handoff').returncode, 0)
        self.assertEqual(self.probe('delegated-work', 'rich_handles_message').returncode, 1)

    def test_an_answer_that_is_not_exactly_a_label_leaves_the_request_with_rich_as_the_app_does(self):
        r = self.probe('write-it-yourself-first', 'new_stu_handoff\n\nBecause it is long.')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('not a label, so Rich keeps it', r.stdout)

    def test_an_error_result_routes_nothing_as_the_app_does(self):
        # Review rv-20261019T113837Z-a6ddf48f-5d69: Live::exchange refuses an error result, so the
        # request stays with Rich; a delegated job that the classifier failed on is a FAIL.
        r = self.probe('delegated-work', 'new_stu_handoff', error='1')
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn('the classifier failed, so Rich keeps it', r.stdout)

    def test_invalid_warmup_refuses_to_send_or_score_the_case(self):
        for options in ({'warmup': '28'}, {'error': 'warmup'}):
            with self.subTest(options=options):
                r = self.probe('write-it-yourself', 'rich_handles_message', **options)
                self.assertEqual(r.returncode, 2, r.stdout)
                self.assertIn('warmup', r.stderr)
                self.assertNotIn('PASS', r.stdout)
                sent = [row['sent'] for row in self.rows() if 'sent' in row]
                self.assertTrue(sent)
                self.assertEqual(set(sent), {'{"warmup":true}'})

    def test_the_classifier_starts_and_is_fed_as_the_app_does(self):
        self.probe('write-it-yourself', 'rich_handles_message')
        rows = self.rows()
        argv = rows[0]['argv']
        for flag, value in [('--model', 'claude-haiku-5-5'), ('--effort', 'low'), ('--tools', ''),
                            ('--setting-sources', ''), ('--system-prompt', 'You classify.\n')]:
            self.assertEqual(argv[argv.index(flag) + 1], value)
        self.assertNotIn('--append-system-prompt', argv)
        self.assertIn('--no-session-persistence', argv)
        sent = [row['sent'] for row in rows if 'sent' in row]
        # One run: the warm-up, the two earlier requests of run P, then the judged one.
        self.assertEqual(sent[0], '{"warmup":true}')
        judged = json.loads(sent[3])
        self.assertEqual(list(judged), ['user_request', 'recent_conversation', 'current_recording', 'roles'])
        self.assertIs(judged['current_recording'], False)
        self.assertEqual(judged['roles'], {'rich': 'You are Rich.\n', 'stu': 'You are Stu.\n'})
        self.assertIn('Write it yourself, right here in the chat.', judged['user_request'])
        self.assertIn('user: What is 17 times 19?', judged['recent_conversation'])

    def test_a_file_of_cases_is_played_judged_both_ways_and_counted_by_group(self):
        cases, out = self.log.with_name('cases.json'), self.log.with_name('out.jsonl')
        cases.write_text(json.dumps({'sum': {'request': 'What is 14 plus 14?', 'to': 'rich', 'group': 'quick'},
                                     'job': {'request': 'Do it.', 'context': 'user: Hi', 'to': 'stu', 'group': 'work'}}))

        def play(label, *more):
            env = dict(os.environ, FAKE_LOG=str(self.log), FAKE_LABEL=label)
            return subprocess.run([sys.executable, str(TOOL), '--engine', str(self.engine), '--cases', str(cases), '--runs', '3',
                                   '--jobs', '2', '--json', str(out), '--claude', str(self.claude), *more],
                                  capture_output=True, text=True, env=env, timeout=60)
        r = play('new_stu_handoff')
        self.assertEqual(r.returncode, 1, r.stderr)
        for line in ('sum: 0 of 3 passed', 'job: 3 of 3 passed', 'group quick: 0 of 3 passed', 'group work: 3 of 3 passed'):
            self.assertIn(line, r.stdout)
        rows = [json.loads(line) for line in out.read_text().splitlines()]
        self.assertEqual(len(rows), 6)
        self.assertEqual(rows[0]['label'], 'new_stu_handoff')
        self.assertEqual(play('rich_handles_message', '--case', 'sum').returncode, 0)
        cases.write_text(json.dumps({'sum': {'request': 'What is 14 plus 14?', 'to': 'the team'}}))
        self.assertEqual(play('new_stu_handoff').returncode, 2)

    def test_missing_engine_or_claude_is_refused(self):
        self.assertEqual(self.probe('write-it-yourself', 'x', engine=self.log.parent / 'none').returncode, 2)
        self.assertEqual(self.probe('write-it-yourself', 'x', claude=self.log.parent / 'none').returncode, 2)


if __name__ == '__main__':
    result = unittest.main(exit=False, verbosity=1).result
    print('OK' if result.wasSuccessful() else 'FAILED')
    sys.exit(0 if result.wasSuccessful() else 1)
