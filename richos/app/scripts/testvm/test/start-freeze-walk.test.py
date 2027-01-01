#!/usr/bin/env python3
"""start-freeze-walk.py's verdicts, offline. The live walk is its own proof."""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('start_freeze_walk', HERE / 'start-freeze-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)


def rows(*verdicts, download=True):
    return [{'n': n, 'build': 'tested', 'verdict': v, 'download': download} for n, v in enumerate(verdicts, 1)]


# A frozen start's sample, cut to the lines that decide.
FROZEN = """Process:         richos-tauri [4242]
Call graph:
    646 Thread_9755   DispatchQueue_1: com.apple.main-thread  (serial)
    +       646 _Block_release  (in libsystem_blocks.dylib) + 236
    +         646 -[AVSampleBufferDisplayLayer dealloc]  (in AVFCore) + 56
    646 Thread_9789   DispatchQueue_422: com.apple.coremedia.videomediaconverter.occupancychanged  (serial)
"""
BUSY = FROZEN.replace('        646 -[AVS', '        3 -[AVS')
ELSEWHERE = FROZEN.replace('    646 Thread_9755   DispatchQueue_1: com.apple.main-thread  (serial)\n',
                           '    646 Thread_9755: main\n    +   646 mach_msg2_trap\n    646 Thread_9760\n')
OPENING = '[richos] speech model small.en: downloading %s%%\n[richos] native splash: %s at 3387 ms\n'


class Verdicts(unittest.TestCase):
    def test_only_a_sample_of_this_app_with_its_main_thread_in_the_release_proves_a_freeze(self):
        self.assertEqual([walk.stuck(FROZEN, 4242), walk.stuck(FROZEN, 4243), walk.stuck(BUSY, 4242), walk.stuck(ELSEWHERE, 4242), walk.stuck('', 4242)],
                         [True, False, False, False, False])

    def test_an_unanswered_question_alone_is_no_freeze(self):
        self.assertEqual([walk.verdict(True, True, False), walk.verdict(False, True, False), walk.verdict(True, False, False), walk.verdict(False, False, True)],
                         ['answers', 'not reached', 'unproven', 'frozen'])

    def test_a_download_counts_only_while_the_opening_played(self):
        self.assertEqual([walk.download(OPENING % (80, 'reached authored endpoint')), walk.download(OPENING % (10, 'renderer missed the authored endpoint')),
                          walk.download(OPENING % (100, 'reached authored endpoint')),
                          walk.download('[richos] native splash: reached authored endpoint\n[richos] speech model small.en: downloading 0%'), walk.download('')],
                         [True, True, False, False, False])

    def test_a_row_says_how_the_film_ended(self):
        self.assertEqual([walk.ending(OPENING % (0, 'reached authored endpoint')), walk.ending(OPENING % (0, 'renderer missed the authored endpoint')),
                          walk.ending(OPENING % (0, 'timed out waiting for the renderer')), walk.ending('')],
                         ['normal', 'fallback', 'fallback', None])

    def test_a_film_the_page_took_over_from_has_left_the_screen_too(self):
        self.assertEqual([walk.finished('[richos] native splash: fade complete'), walk.finished(OPENING % (0, 'renderer missed the authored endpoint')),
                          walk.finished(OPENING % (0, 'reached authored endpoint'))], [True, True, False])

    def test_a_forced_start_counts_only_with_a_stopped_decoder(self):
        self.assertEqual([walk.verdict(True, True, False, 0), walk.verdict(True, True, False, 1), walk.verdict(False, False, True, 1)],
                         ['not forced', 'answers', 'frozen'])
        self.assertEqual(walk.exit_code(rows('answers', 'not forced')), 2)

    def test_the_decoder_is_ended_also_when_quit_fails(self):
        ended = []
        names = {'quit_app': lambda vm: '/p', 'guest': lambda *a, **k: '', 'uncounted': lambda *a: None, 'one_start': lambda *a: rows('answers')[0],
                 'end_decoder': ended.append, 'leave': None}
        before = {name: getattr(walk, name) for name in names}
        def refuses(*_):
            raise RuntimeError('RichOS still runs')
        names['leave'] = refuses
        argv = sys.argv
        with tempfile.TemporaryDirectory() as out:
            try:
                for name, stand_in in names.items():
                    setattr(walk, name, stand_in)
                sys.argv = ['walk', 'vm', '--out', out, '--starts', '1', '--stop-decoder', 'warm-up']
                self.assertRaises(RuntimeError, walk.main)
            finally:
                sys.argv = argv
                for name, real in before.items():
                    setattr(walk, name, real)
        self.assertEqual(ended, ['vm'])

    def test_one_frozen_start_among_many_fails_the_walk(self):
        self.assertEqual(walk.exit_code(rows('answers', 'unproven', 'frozen', 'answers')), 1)

    def test_a_walk_that_proved_nothing_is_no_pass(self):
        self.assertEqual([walk.exit_code([]), walk.exit_code(rows('answers', 'not reached')), walk.exit_code(rows('answers', 'unproven')),
                          walk.exit_code(rows('answers', download=False), True), walk.exit_code(rows('answers', download=False)), walk.exit_code(rows('answers'), True)],
                         [2, 2, 2, 2, 0, 0])

    def test_each_build_is_counted_by_itself(self):
        both = rows('answers', 'frozen') + [{'n': 1, 'build': 'other', 'verdict': 'unproven', 'download': False}]
        self.assertEqual(walk.summary(both), {'tested': {'starts': 2, 'downloading': 2, 'frozen': 1, 'unproven': 0, 'not reached': 0, 'not forced': 0},
                                              'other': {'starts': 1, 'downloading': 0, 'frozen': 0, 'unproven': 1, 'not reached': 0, 'not forced': 0}})


if __name__ == '__main__':
    unittest.main()
