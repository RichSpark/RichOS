#!/usr/bin/env python3
"""second-display.m without adding a display: it compiles, answers --help, refuses each bad argument
with a sentence and refuses to touch the display arrangement outside a virtual machine (this test
never runs where a display could be added to a person's Mac)."""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / 'second-display.m'
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


if shutil.which('clang') is None:
    print('second-display.test.py: clang is not installed, so the helper cannot be compiled here')
    sys.exit(1)
with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / 'second-display'
    built = subprocess.run(['clang', '-fobjc-arc', '-framework', 'AppKit', '-framework', 'CoreGraphics',
                            str(SOURCE), '-o', str(binary)], capture_output=True, text=True)
    check('it compiles with the command its header gives', built.returncode == 0, built.stderr[-600:])
    if built.returncode == 0:
        def tool(*args):
            # load-bound: the deadline only catches a hang; every case exits at argument parsing or the VM check.
            r = subprocess.run([str(binary), *args], capture_output=True, text=True, timeout=60)
            return r.returncode, r.stdout, r.stderr

        code, out, _ = tool('--help')
        check('--help prints the usage and exits 0', code == 0 and 'usage: second-display' in out, (code, out))
        for bad, why in ((['--count', '3'], '1 or 2'), (['--size', '10x10'], 'WxH'), (['--size', 'wide'], 'WxH'),
                         (['--sideways'], 'unknown')):
            code, out, err = tool(*bad)
            check('refused with a sentence and nothing printed: %s' % ' '.join(bad),
                  code == 2 and why in err and not out, (code, out, err))
        vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
        if vm != '1':
            code, out, err = tool('--count', '2', '--left')
            check('outside a virtual machine it adds no display and says so: exit 2',
                  code == 2 and 'outside a virtual machine' in err and not out, (code, out, err))

print('second-display.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
