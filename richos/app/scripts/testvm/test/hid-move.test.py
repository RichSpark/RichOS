#!/usr/bin/env python3
"""hid-move.py without posting anything: the reports it would post (their count at a rate and a
speed, deltas that add up to the distance exactly), each refusal, and the refusal to post outside a
virtual machine (this test never runs where a pointer could move under a person's hand)."""
import json
import subprocess
import sys
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / 'hid-move.py'
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def tool(*args):
    r = subprocess.run([sys.executable, str(TOOL), *args], capture_output=True, text=True)
    return r.returncode, (json.loads(r.stdout) if r.stdout.strip().startswith('{') else {}), r.stderr


code, out, _ = tool('400,520', '510,520', '--hz', '1000', '--speed', '400', '--dry-run')
check('110 points at 400 points a second, 1000 reports a second: 275 reports, deltas adding up to 110, 0',
      code == 0 and out['reports'] == 275 and out['sum_dx'] == 110 and out['sum_dy'] == 0 and out['tap'] == 'hid'
      and out['posted'] is False, (code, out))
code, out, _ = tool('400,520', '510,520', '--dry-run')
check('the default is a plain mouse: 125 reports a second, so the same move is 35 reports', code == 0 and out['hz'] == 125
      and out['reports'] == 35 and out['sum_dx'] == 110, out)
code, out, _ = tool('100,100', '137,163', '90,150', '--hz', '333', '--speed', '777', '--dry-run')
check('a bent path with fractional steps: the deltas still add up to the net movement (-10, 50)',
      code == 0 and out['sum_dx'] == -10 and out['sum_dy'] == 50, out)
for bad, why in ((['400,520', '--dry-run'], 'at least two points'), (['400,520', '510,520', '--hz', '0', '--dry-run'], '1..1000'),
                 (['400,520', '510,520', '--speed', '5', '--dry-run'], '10..20000'), (['400', '510,520', '--dry-run'], 'X,Y')):
    code, out, err = tool(*bad)
    check('refused with a sentence: %s' % ' '.join(bad), code == 2 and why in err and not out, (code, err))
vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
if vm != '1':
    code, out, err = tool('400,520', '510,520')
    check('outside a virtual machine it posts nothing and says so: exit 2', code == 2 and 'outside a virtual machine' in err
          and not out, (code, err))

print('hid-move.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
