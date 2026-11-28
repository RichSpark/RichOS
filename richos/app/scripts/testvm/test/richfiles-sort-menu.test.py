#!/usr/bin/env python3
"""richfiles-round107-walk.py --sort-menu: sort_menu_verdict passes the menu the CEO asked for (the
six fields with Date created under Date modified, then exactly the lower section for the active field
and view) and fails one with Date created missing, out of order, Group by Type missing while it
belongs, an unexpected extra item, or the lower section reordered. hover-delay.swift
refuses bad arguments and a pointer that never arrives (compiled and run on this Mac when swiftc is
present; it posts no input)."""
import importlib.util
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('round107', HERE / 'richfiles-round107-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)
verdict = walk.sort_menu_verdict
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


FIELDS = ['Name', 'Extension', 'Type', 'Size', 'Date modified', 'Date created']
LOWER = ['Ascending', 'Folders First', 'Group by Type', 'Show Hidden Files', 'Remember View for This Folder']
ok, facts = verdict(FIELDS + LOWER)
check('the six fields then the unchanged lower section pass', ok, facts)
ok, facts = verdict(FIELDS + LOWER + ['Larger Thumbnails', 'Smaller Thumbnails'], view='icons')
check('Icons view adds its thumbnail sizes after the lower section and still passes', ok, facts)
ok, facts = verdict(FIELDS + [t for t in LOWER if t != 'Group by Type'], active='Type')
check('sorting by Type drops Group by Type and passes', ok, facts)
ok, facts = verdict(FIELDS + [t for t in LOWER if t != 'Group by Type'])
check('Group by Type missing while Name is active fails', not ok, facts)
ok, facts = verdict(FIELDS + LOWER + ['Something new'])
check('an unexpected extra lower item fails', not ok, facts)
ok, facts = verdict(FIELDS[:5] + LOWER)
check('a menu without Date created fails', not ok, facts)
ok, facts = verdict(['Name', 'Extension', 'Type', 'Size', 'Date created', 'Date modified'] + LOWER)
check('Date created above Date modified fails', not ok, facts)
ok, facts = verdict(FIELDS + ['Folders First', 'Ascending'] + LOWER[2:])
check('a reordered lower section fails', not ok, facts)
ok, facts = verdict([])
check('no menu at all fails', not ok, facts)

swiftc = shutil.which('swiftc')
if swiftc:
    with tempfile.TemporaryDirectory() as temp:
        binary = Path(temp) / 'hover-delay'
        built = subprocess.run([swiftc, '-O', str(HERE / 'hover-delay.swift'), '-o', str(binary)],
                               capture_output=True, text=True, timeout=600)
        check('hover-delay.swift compiles', built.returncode == 0, built.stderr[-400:])
        if built.returncode == 0:
            # load-bound: the 10 s only catches a hang; a refusal of missing arguments is immediate whatever the load
            bad = subprocess.run([str(binary), '1'], capture_output=True, text=True, timeout=10)
            check('hover-delay refuses missing arguments with exit 2 and a sentence',
                  bad.returncode == 2 and 'usage' in bad.stderr, bad)
            # load-bound: no pointer reaches -5000,-5000, so "never reached" holds at any load; 10 s only catches a hang
            never = subprocess.run([str(binary), '1', '-5000,-5000', '0.2'], capture_output=True, text=True, timeout=10)
            check('hover-delay exits 1 with a sentence when the pointer never arrives',
                  never.returncode == 1 and 'never reached' in never.stderr, never)
else:
    print('  skip  hover-delay.swift: swiftc is not on this Mac')

print('richfiles-sort-menu.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
