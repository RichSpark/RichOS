#!/usr/bin/env python3
"""start-freeze-walk.py's verdicts, offline. The live walk is its own proof."""
import importlib.util
from pathlib import Path
import sys
import unittest

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('start_freeze_walk', HERE / 'start-freeze-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)


def rows(*verdicts):
    return [{'n': n, 'build': 'tested', 'verdict': v} for n, v in enumerate(verdicts, 1)]


class Verdicts(unittest.TestCase):
    def test_a_start_that_never_answers_is_frozen_whatever_its_opening_logged(self):
        # The second freeze of 2027-01-01 never logged the end of its opening.
        self.assertEqual([walk.verdict(True, True), walk.verdict(True, False), walk.verdict(False, False), walk.verdict(False, True)],
                         ['answers', 'frozen', 'frozen', 'not reached'])

    def test_one_frozen_start_among_many_fails_the_walk(self):
        self.assertEqual(walk.exit_code(rows('answers', 'not reached', 'frozen', 'answers')), 1)

    def test_a_walk_that_asked_nothing_is_no_pass(self):
        self.assertEqual([walk.exit_code([]), walk.exit_code(rows('answers', 'not reached')), walk.exit_code(rows('answers'))], [2, 2, 0])

    def test_each_build_is_counted_by_itself(self):
        both = rows('answers', 'frozen') + [{'n': 1, 'build': 'other', 'verdict': 'answers'}]
        self.assertEqual(walk.summary(both), {'tested': {'starts': 2, 'frozen': 1, 'not reached': 0},
                                              'other': {'starts': 1, 'frozen': 0, 'not reached': 0}})


if __name__ == '__main__':
    unittest.main()
