"""Offline checks: whom macOS's microphone question names, and what a silent start proves."""
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import microphone_question as mic  # noqa: E402


def row(**node):
    return json.dumps({'role': 'AXStaticText', **node})


class Question(unittest.TestCase):
    def test_the_question_is_read_with_the_app_it_names(self):
        for name in ('RichOS', 'incoming'):
            said = mic.question(json.dumps({'meta': True}) + '\n' + row(value='“%s” would like to access the microphone.' % name))
            self.assertEqual(mic.names(said), name)

    def test_another_question_or_no_window_is_none(self):
        self.assertIsNone(mic.question(row(value='Allow “Python” to find devices on local networks?')))
        self.assertIsNone(mic.question('no window\n' + row(value=None)))

    def test_silence_counts_only_while_nobody_has_answered(self):
        w = Mock(vm='offline')
        for left, said, right in (('', None, True), ('0', None, False), ('', '“RichOS” would like', False)):
            with patch.object(mic, 'guest', return_value=left), patch.object(mic, 'asked', return_value=said):
                if right:
                    self.assertTrue(mic.quiet(w, 'x')['undecided'])
                else:
                    self.assertRaises(RuntimeError, mic.quiet, w, 'x')

    def test_a_look_that_was_not_answered_is_no_silence(self):
        ran = lambda code, out='', err='': Mock(returncode=code, stdout=out, stderr=err)
        for reads, right in (([ran(124)] * 9, False), ([ran(124), ran(1, '', 'ax: noprocess')], True), ([ran(1, 'ax: nowindow')], True), ([ran(0, '{}')], True)):
            clock = iter(range(0, 1000, 20))
            with patch.object(mic.subprocess, 'run', side_effect=reads), patch.object(mic.time, 'sleep'), \
                    patch.object(mic.time, 'monotonic', side_effect=lambda: next(clock)):
                if right:
                    self.assertIsNone(mic.asked('offline', 15))
                else:
                    self.assertRaisesRegex(RuntimeError, 'did not say', mic.asked, 'offline', 15)

    def test_an_answer_that_stays_on_record_is_not_forgotten(self):
        with patch.object(mic, 'guest', side_effect=['', '0']):
            self.assertRaises(RuntimeError, mic.forget, 'offline')


if __name__ == '__main__':
    unittest.main()
