#!/usr/bin/env python3
"""tcc-grant.py without writing anything: what it reads from a signed app, each refusal, and the refusal
to write outside a virtual machine (this test never runs where a privacy database is a person's)."""
import json
import subprocess
import sys
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / 'tcc-grant.py'
APP = '/System/Applications/Calculator.app'
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def tool(*args):
    r = subprocess.run([sys.executable, str(TOOL), *args], capture_output=True, text=True)
    return r.returncode, (json.loads(r.stdout) if r.stdout.strip().startswith('{') else {}), r.stderr


code, out, _ = tool(APP, '--service', 'ScreenCapture', '--service', 'Accessibility', '--dry-run')
check('a signed app is read: its identifier and the services, nothing written',
      code == 0 and out == {'app': APP, 'identifier': 'com.apple.calculator', 'services': ['ScreenCapture', 'Accessibility'],
                            'written': False}, (code, out))
for bad, why in (([APP, '--service', 'Camera', '--dry-run'], 'unknown service'),
                 (['/nonexistent/Nothing.app', '--service', 'Accessibility', '--dry-run'], 'not an app bundle')):
    code, out, err = tool(*bad)
    check('refused with a sentence: %s' % ' '.join(bad[1:]), code == 2 and why in err and not out, (code, err))
vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
if vm != '1':
    code, out, err = tool(APP, '--service', 'Accessibility')
    check('outside a virtual machine it writes nothing and says so: exit 2', code == 2 and 'not a virtual machine' in err
          and not out, (code, err))

print('tcc-grant.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
