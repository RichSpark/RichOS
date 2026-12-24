#!/usr/bin/env python3
"""Calendar preparation without a guest, TCC or a real event store."""
import importlib.util
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
spec = importlib.util.spec_from_file_location('calendar_setup', HERE / 'prepare-calendar.py')
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)


class Calendar(unittest.TestCase):
    def scenario(self, vm='1', identifier='com.richos.app', result='ready', app=None):
        payload = '/Users/admin/testvm/walk'
        self.commands = []

        def guest(name, command, timeout=30):
            self.assertEqual(name, 'walk')
            args = shlex.split(command)
            self.commands.append(args)
            return {'/usr/sbin/sysctl': vm, 'find': payload + '/RichOS.app',
                    '/usr/libexec/PlistBuddy': identifier, 'mkdir': '', '/usr/bin/open': '',
                    '/usr/bin/python3': json.dumps({'services': ['Calendar'], 'written': True,
                                                   'identifier': 'com.richos.testvm.calendar-seed'
                                                   if 'CalendarSeed.app' in command else 'com.richos.app'}),
                    'cat': result}[args[0]]

        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, TESTVM_ROOT=tmp), \
                patch.object(setup, 'guest', guest), patch.object(setup, 'build', return_value=Path('CalendarSeed.app')), \
                patch.object(setup.subprocess, 'run') as push:
            state = Path(tmp) / 'run/walk'
            state.mkdir(parents=True)
            (state / 'payload').write_text(payload)
            response = setup.prepare('walk', app)
            self.assertEqual(len(push.call_args_list), 2)
            for call in push.call_args_list:
                self.assertEqual(call.args[0][:3], [HERE / 'guest.sh', 'walk', '--push'])
            return response

    def test_guest_only_and_richos_only(self):
        with self.assertRaisesRegex(ValueError, 'virtual machine'):
            self.scenario(vm='0')
        self.assertEqual(len(self.commands), 1)
        with self.assertRaisesRegex(ValueError, 'not RichOS'):
            self.scenario(identifier='other.app')
        self.assertFalse(any(c[0] == '/usr/bin/python3' for c in self.commands))

    def test_grants_only_calendar_to_the_seed_and_the_requested_guest_bundle(self):
        for path in (None, '/Applications/Rich OS.app'):
            result = self.scenario(result='created', app=path)
            self.assertEqual(result['app'], path or '/Users/admin/testvm/walk/RichOS.app')
            self.assertEqual(result['local_default'], 'created')
            grants = [args for args in self.commands if args[0] == '/usr/bin/python3']
            self.assertEqual(len(grants), 2)
            self.assertTrue(grants[0][2].endswith('/CalendarSeed.app'))
            self.assertEqual(grants[1][2], result['app'])
            self.assertTrue(all(g[3:] == ['--service', 'Calendar'] for g in grants))

    def test_a_grant_alone_does_not_mean_writable(self):
        for status in ('no-full-access', 'select-new-local-default', 'default-not-local-or-writable', ''):
            with self.assertRaisesRegex(RuntimeError, 'not ready'):
                self.scenario(result=status)
            self.assertEqual(sum(c[0] == '/usr/bin/python3' for c in self.commands), 1)

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS build')
    def test_compile_guest_bundle_and_run_only_the_eventkit_free_fixture(self):
        with tempfile.TemporaryDirectory() as tmp:
            bundle = setup.build(Path(tmp))
            subprocess.run(['/usr/bin/codesign', '--verify', '--strict', bundle], check=True)
            receipt = subprocess.check_output([sys.executable, '-B', HERE / 'tcc-grant.py', bundle,
                                               '--service', 'Calendar', '--dry-run'])
            self.assertEqual(json.loads(receipt)['identifier'], 'com.richos.testvm.calendar-seed')
            fixture = Path(tmp) / 'fixture'
            subprocess.run(['swiftc', '-D', 'CALENDAR_FIXTURE', HERE / 'calendar-seed.swift', '-o', fixture], check=True)
            self.assertEqual(len(subprocess.check_output([fixture]).splitlines()), 7)


if __name__ == '__main__':
    unittest.main()
