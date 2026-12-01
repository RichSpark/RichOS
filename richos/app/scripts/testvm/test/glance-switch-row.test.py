#!/usr/bin/env python3
"""glance-switch-row.py on ax.sh find --json lines: the switch on the label's row, a switch on another
row ignored, and the refusals (no label, no switch on its row) with a sentence and exit 1."""
import json
import subprocess
import sys
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / 'glance-switch-row.py'
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def tool(*nodes):
    lines = '\n'.join(['{"meta": true, "app": "System Settings"}'] + [json.dumps(n) for n in nodes]) + '\n'
    r = subprocess.run([sys.executable, str(TOOL)], input=lines, capture_output=True, text=True)
    return r.returncode, r.stdout.strip(), r.stderr.strip()


label = {'role': 'AXStaticText', 'value': 'RichGlance', 'x': 300, 'y': 200, 'w': 80, 'h': 16}
other = {'role': 'AXCheckBox', 'value': '0', 'x': 600, 'y': 160, 'w': 26, 'h': 20}
mine = {'role': 'AXCheckBox', 'value': '0', 'x': 600, 'y': 198, 'w': 26, 'h': 20}
code, out, _ = tool(label, other, mine)
check('the switch whose middle is on the label\'s row, not the one a row above', code == 0 and out == '613,208', (code, out))
code, out, err = tool(other, mine)
check('no label read: exit 1 with a sentence', code == 1 and not out and 'no label' in err, (code, out, err))
code, out, err = tool(label, other)
check('no switch on the label\'s row: exit 1 naming the label', code == 1 and not out and 'RichGlance' in err, (code, out, err))
code, out, err = tool(label, dict(mine, w=0))
check('a switch with no size is not read', code == 1 and not out, (code, out, err))
help_run = subprocess.run([sys.executable, str(TOOL), '--help'], capture_output=True, text=True)
check('--help prints its usage', help_run.returncode == 0 and 'switch on the same row' in help_run.stdout, help_run.stdout)
sys.exit(1 if failures else 0)
