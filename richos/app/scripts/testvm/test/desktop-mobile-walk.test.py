#!/usr/bin/env python3
"""desktop-mobile-walk.py's comparison of the six pairing words, offline."""
import importlib.util
from pathlib import Path
import sys
import unittest

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('desktop_mobile_walk', HERE / 'desktop-mobile-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)
WORDS = 'koala picnic garden pasta picnic beetle'.split()


class SameSix(unittest.TestCase):
    def test_a_word_that_comes_twice_is_no_mismatch(self):
        self.assertTrue(walk.Walk.same_six(WORDS, 'They match\nkoala picnic garden pasta picnic beetle'))

    def test_another_order_or_a_missing_word_is_one(self):
        for mac in ('koala picnic garden pasta beetle picnic', 'koala picnic garden pasta beetle', ''):
            self.assertFalse(walk.Walk.same_six(WORDS, mac))
        self.assertFalse(walk.Walk.same_six(WORDS[:5], ' '.join(WORDS)))


if __name__ == '__main__':
    unittest.main()
