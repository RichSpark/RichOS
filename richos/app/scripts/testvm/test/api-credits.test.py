"""Guest-only credit setup. No account, provider or guest access."""
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('api', Path(__file__).resolve().parents[1] / 'api-credits.py')
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
vm = 'walk-123456789abc'
root = '/Users/admin/testvm/' + vm + '/'  # machine-path-exempt: isolated test VM account/path; never a customer default


class Provision(unittest.TestCase):
    @patch.object(subprocess, 'run')
    def test_probe_uses_no_supplier(self, run):
        api.provision(vm, root + 'home', root + 'RichOS.app', 'probe')
        setup, install = run.call_args_list
        self.assertIn('limitedUntil', setup.args[0][-1])
        self.assertIn('codesign --verify', setup.args[0][-1])
        self.assertIn(b'invalid-walk-probe', install.kwargs['input'])
        self.assertIn('richos-tauri\' --testvm-new-credits', install.args[0][-1])

    @patch.object(subprocess, 'run')
    def test_only_stdin_carries_value(self, run):
        fake = b'sk-ant-' + b'x' * 33
        run.return_value.stdout = fake + b'\n'
        api.provision(vm, root + 'home', root + 'RichOS.app', '/approved/test-supplier')
        setup, supplier, install = run.call_args_list
        self.assertEqual(supplier.kwargs['stdout'], subprocess.PIPE)
        self.assertEqual(supplier.kwargs['timeout'], 600)
        self.assertEqual(fake, install.kwargs['input'])
        for stream in ('stdout', 'stderr'):
            self.assertEqual(install.kwargs[stream], subprocess.DEVNULL)
        for call in run.call_args_list:
            self.assertNotIn(fake.decode(), str(call.args))
            self.assertNotIn(fake.hex(), str(call.args))

    @patch.object(subprocess, 'run')
    def test_single_use_pipe(self, run):
        import os
        import sys
        from contextlib import redirect_stdout
        from io import StringIO
        fake = b'sk-ant-' + b'x' * 33
        read, write = os.pipe()
        with os.fdopen(write, 'wb') as dest:
            dest.write(fake)
        with os.fdopen(read) as source, patch.object(sys, 'stdin', source), redirect_stdout(StringIO()) as output:
            api.provision(vm, root + 'home', root + 'RichOS.app', 'pipe')
        self.assertEqual(output.getvalue().strip(), 'Ready for the API connection over stdin: ' + vm)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args.kwargs['input'], fake)
        self.assertNotIn(fake.decode(), str(run.call_args.args))

    @patch.object(subprocess, 'run')
    def test_refuse_wrong_destination_or_invalid_input(self, run):
        with self.assertRaises(SystemExit):
            api.provision('base', root + 'home', root + 'RichOS.app', 'probe')
        run.assert_not_called()
        run.return_value.stdout = b'bad\ninput'
        with self.assertRaises(SystemExit):
            api.provision(vm, root + 'home', root + 'RichOS.app', '/approved/test-supplier')
        self.assertEqual(run.call_count, 2)


if __name__ == '__main__':
    unittest.main()
