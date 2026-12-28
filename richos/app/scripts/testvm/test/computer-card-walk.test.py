"""computer-card-walk.py without a guest: what counts as a job done right, and that every time is counted from Return."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import unittest

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))
spec = importlib.util.spec_from_file_location('card_walk', HERE / 'computer-card-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)

NOTE = '''Python 3.15.3, Dec. 8, 2026, macOS 10.15, 76.6 MB, https://www.python.org/downloads/release/python-3153/
Python 3.14.11, Dec. 8, 2026, macOS 10.15, 71.7 MB, https://www.python.org/downloads/release/python-31411/'''


class CardWalk(unittest.TestCase):
    def test_a_job_is_right_only_when_the_document_says_so(self):
        self.assertIsNone(walk.note_problem(NOTE))
        for gone in ('71.7 MB', 'python-31411', '3.14.11'):
            self.assertIsNotNone(walk.note_problem(NOTE.replace(gone, '')), gone)
        self.assertIsNone(walk.line_problem(walk.KEPT + '\nChecked by Dana on Friday\n'))
        for bad in (walk.KEPT, 'Checked by Dana on Friday', walk.KEPT.replace('7', '8') + '\nChecked by Dana on Friday'):
            self.assertIsNotNone(walk.line_problem(bad), bad)

    def test_the_stages_are_counted_from_return(self):
        ledger = [{'event': 'PromptReceived', 'text': 'Job', 'at': 900, 'turn_id': 'old'},
                  {'event': 'PromptReceived', 'text': 'Job', 'at': 1050, 'turn_id': 'a'},
                  {'event': 'TurnReplayed', 'turn_id': 'a', 'by_turn_id': 'b'},
                  {'event': 'AssistantDelta', 'turn_id': 'b', 'text': 'On it!', 'at': 3000},
                  {'event': 'TurnCompleted', 'turn_id': 'b', 'at': 4000}]
        records = [[800, 'user', [], 'Job', 's'], [1100, 'user', [], 'Job', 's'], [1900, 'api-request', [], '', 's'],
                   [3900, 'assistant', ['mcp__richos_vision__begin'], '', 's']]
        log = [(1700, '[richos] classifier 2 decision 500 ms'), (9000, '[richvision] "begin" 4500 ms')]
        row = walk.times(1000, 4700, ledger, records, log, 'Job', True)
        self.assertEqual([row[k] for k in ('received', 'rich', 'asked', 'begin', 'native', 'card')], [50, 100, 900, 2900, 3500, 3700])
        self.assertEqual(row['classifier'], ['700 2 decision 500 ms'])
        row = walk.times(1000, None, ledger, records, log, 'Job', False)
        self.assertEqual((row['first_word'], row['answered']), (2000, 3000))

    def test_return_is_never_pressed_on_this_mac(self):
        source = (HERE / 'send-clock.swift').read_text()
        self.assertLess(source.index('kern.hv_vmm_present'), source.index('CGEvent(keyboardEventSource'))

    def test_an_unknown_step_is_refused(self):
        done = subprocess.run([sys.executable, HERE / 'computer-card-walk.py', 'vm', '--out', '/nonexistent', '--expect-sha', 'x', '--steps', 'later'],
                              capture_output=True, text=True)
        self.assertEqual(done.returncode, 2)
        self.assertIn('a step is one of', done.stderr)


if __name__ == '__main__':
    unittest.main()
