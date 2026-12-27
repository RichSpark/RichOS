#!/usr/bin/env python3
"""richfiles-list-scroll-walk.py: rows_verdict passes a pane filled with the folder's files in order and
fails the empty pane the CEO saw (2026-12-27), a hole between columns, a file missing from the order and
an end of the scroll bar that is not the folder's last file."""
import importlib.util
import sys
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('list_scroll', HERE / 'richfiles-list-scroll-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


# Eight files in columns of two, each column 288 wide with a 12 px gap; the pane shows 600 px.
ORDER = [f'f{n}' for n in range(8)]
PANE = {'x': 300, 'w': 600}


def rows(first_column, columns, x=306, skip=()):
    return [{'name': ORDER[c * 2 + r], 'x': x + (c - first_column) * 300, 'y': 100 + 24 * r, 'w': 288}
            for c in range(first_column, first_column + columns) for r in range(2) if ORDER[c * 2 + r] not in skip]


ok, facts = walk.rows_verdict(rows(0, 2), PANE, ORDER, False)
check('a filled pane at the start passes', ok, facts)
ok, facts = walk.rows_verdict(rows(2, 2), PANE, ORDER, True)
check('a filled pane at the end passes', ok, facts)
ok, facts = walk.rows_verdict(rows(1, 1), PANE, ORDER, False)
check('a pane empty to the right of its first column fails', not ok and facts['empty'] == [[594, 900]], facts)
ok, facts = walk.rows_verdict([], PANE, ORDER, False)
check('a pane with no rows fails', not ok, facts)
ok, facts = walk.rows_verdict(rows(0, 1) + rows(0, 3)[4:], PANE, ORDER, False)
check('a column missing in the middle fails', not ok, facts)
ok, facts = walk.rows_verdict(rows(1, 2, skip=('f3',)), PANE, ORDER, False)
check('one file missing from the order fails', not ok and not facts['in order'], facts)
ok, facts = walk.rows_verdict(rows(1, 2), PANE, ORDER, True)
check('the end of the bar without the last file fails', not ok, facts)

if failures:
    print(f'{len(failures)} failed')
    raise SystemExit(1)
print('richfiles-list-scroll: all passed')
