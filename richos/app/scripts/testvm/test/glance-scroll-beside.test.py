#!/usr/bin/env python3
"""Check browser-walk comparison order and reference pairing with synthetic images."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image

TOOL = Path(__file__).resolve().parents[1] / 'glance-scroll-beside.py'


def picture(path, color):
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.new('RGB', (12, 90), color).save(path)


class TestComparisons(unittest.TestCase):
    def test_sequence_order_and_before_pairing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence, rounds, out, before = (root / name for name in ('evidence', 'rounds', 'out', 'before'))
            picture(rounds / 'round-120/captures/light-01-selected.jpg', (96, 96, 96))

            current_99 = (255, 0, 0)
            current_100 = (0, 255, 0)
            previous_100 = (0, 0, 255)
            previous_99 = (0, 255, 255)
            picture(evidence / '100-safari-article-down-end-selection.png', current_100)
            picture(evidence / '99-chrome-article-down-end-selection.png', current_99)
            picture(before / '101-chrome-article-down-end-selection.png', (255, 255, 0))
            picture(before / '100-safari-article-down-end-selection.png', previous_100)
            picture(before / '99-chrome-article-down-end-selection.png', previous_99)

            run = subprocess.run([sys.executable, str(TOOL), str(evidence), str(rounds), str(out),
                                  '--before', str(before)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stderr)
            sheets = [Path(line) for line in run.stdout.splitlines()]
            self.assertEqual(sheets, [out / f'light-01-selected-{name}-article-down-end-selection.png'
                                      for name in ('99-chrome', '100-safari')])
            for sheet, current, previous in zip(sheets, (current_99, current_100), (previous_99, previous_100)):
                with self.subTest(sheet=sheet.name), Image.open(sheet) as image:
                    self.assertEqual(image.size, (408, 944))
                    self.assertEqual([image.getpixel((x, 100)) for x in (10, 154, 298)],
                                     [(96, 96, 96), current, previous])


if __name__ == '__main__':
    unittest.main()
