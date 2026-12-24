#!/usr/bin/env python3
"""tcc-grant.py without writing anything: what it reads from a signed app, each refusal, and the refusal
to write outside a virtual machine (this test never runs where a privacy database is a person's)."""
import json
import contextlib
import importlib.util
import io
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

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

spec = importlib.util.spec_from_file_location('grant', TOOL)
grant = importlib.util.module_from_spec(spec)
spec.loader.exec_module(grant)


def calendar_case(vm, user_db, *services):
    commands = []

    def fake(argv, **kwargs):
        commands.append(argv)
        return subprocess.CompletedProcess(argv, 0, stdout=vm if argv[0].endswith('sysctl') else '', stderr='')

    with tempfile.TemporaryDirectory() as tmp:
        app = Path(tmp) / 'Example.app'
        (app / 'Contents').mkdir(parents=True)
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.richos.app'}))
        user = Path(tmp) / 'user.db'
        if user_db:
            user.touch()
        with patch.object(grant, 'USER_DB', str(user)), patch.object(grant, 'SYSTEM_DB', str(Path(tmp) / 'system.db')), \
                patch.object(grant, 'requirement_blob', return_value='abcd'), patch.object(grant.subprocess, 'run', fake), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            rc = grant.main([str(app)] + [word for s in services for word in ('--service', s)])
        return rc, [(Path(c[-2]).name, c[-1]) for c in commands if '/usr/bin/sqlite3' in c]


code, writes = calendar_case('1', True, 'Calendar', 'Accessibility')
check('full Calendar goes to the guest user with version 2, existing grants stay on version 1',
      code == 0 and len(writes) == 3 and writes[0][0] == 'user.db'
      and "'kTCCServiceCalendar','com.richos.app',0,2,3,2," in writes[0][1]
      and all("'kTCCServiceAccessibility','com.richos.app',0,2,3,1," in sql for _, sql in writes[1:]), (code, writes))
check('Calendar never writes on a host', calendar_case('0', True, 'Calendar') == (2, []))
check('missing user DB refuses all grants before any write', calendar_case('1', False, 'Accessibility', 'Calendar') == (1, []))

print('tcc-grant.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
