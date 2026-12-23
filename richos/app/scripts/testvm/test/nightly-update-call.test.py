"""Offline controls for the update walk. No guest, app, network or audio device."""
import http.server
import importlib.util
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('nightly', HERE / 'nightly-update-walk.py')
nightly = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nightly)


class Archive(unittest.TestCase):
    def test_only_the_archive_waits_for_release_and_timeout_fails_closed(self):
        ns = {'http': http}
        exec(nightly.in_place.HOLD_ARCHIVE, ns)
        handler = object.__new__(ns['DuringCall'])
        handler.send_error = Mock()
        clock = ns['time'] = Mock()
        with TemporaryDirectory() as work, patch.object(http.server.SimpleHTTPRequestHandler, 'do_GET') as serve:
            old = os.getcwd()
            os.chdir(work)
            try:
                handler.path = '/latest.json'
                handler.do_GET()
                self.assertFalse(Path('download-requested').exists())
                serve.assert_called_once()
                serve.reset_mock()
                handler.path = '/update.tar.gz'
                clock.monotonic.side_effect = [0, 150]
                handler.do_GET()
                handler.send_error.assert_called_once_with(503)
                serve.assert_not_called()

                def release(_):
                    self.assertTrue(Path('download-requested').exists())
                    serve.assert_not_called()
                    Path('release-download').touch()

                Path('download-requested').unlink()
                clock.monotonic.side_effect = [0, 1]
                clock.sleep.side_effect = release
                handler.do_GET()
                serve.assert_called_once()
            finally:
                os.chdir(old)


class Update(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        w = self.w = object.__new__(nightly.NightlyUpdateWalk)
        self.candidate = dict(version='next', archive_sha256='ab' * 32)
        w.a = SimpleNamespace(vm='guest', out=Path(temp.name), richmeet_call=Path('media.js'), call_timing="download",
                              built=dict(self.candidate, build_commit='abcde123'))
        w.r = Mock(home='/guest', dest='/guest/Applications/RichOS.app',
                   facts=dict(pid_before=71, version_before='old'))
        w.up = Mock(work='/fixture')
        self.events = []
        self.pid_path = w.r.dest + '/Contents/MacOS/richos-tauri'
        self.installed = 'old'
        self.receipt = None
        self.reason = 'RichOS next is ready. A call is in progress.'
        w.up.receipt.side_effect = lambda name: self.receipt
        w.r.ax.side_effect = lambda *a, **kw: [dict(title=self.reason)]
        w.r.log.return_value = ''
        w.up.wait.side_effect = self.wait
        w.up.g.side_effect = self.guest
        w.r.begin_download.side_effect = lambda: self.events.append('press') or 42
        w.r.finish_download.side_effect = self.finish

    def wait(self, read, what, seconds):
        result = read()
        if not result:
            raise nightly.StepFailed(what)
        return result

    def guest(self, cmd):
        if cmd.startswith('test -f '):
            self.events.append('request')
            return 'yes'
        if cmd.startswith('touch '):
            self.events.append('release')
            if self.w.a.call_timing != 'legacy-download':
                self.receipt = self.candidate.copy()
        if cmd.startswith('osascript '):
            self.assertIn('(first process whose unix id is 71)', cmd)
        if cmd.startswith('ps -p 71 '):
            return self.pid_path
        if cmd.startswith('/usr/libexec/PlistBuddy'):
            return self.installed

    def finish(self, pressed):
        self.assertEqual(pressed, 42)
        self.events.append('restart')
        self.w.r.log.return_value = 'relaunching into next\nthis app: built from abcde12'
        return {'new_pid': 90}

    def exercise(self, args, on_phase, **kw):
        args.out.mkdir()
        if getattr(args, 'prepared_path', None):
            self.events.append('armed')
            on_phase('armed', {})
        else:
            self.events.append('before')
            on_phase('before', {})
        for phase in ('live', 'muted', 'resumed', 'ended'):
            self.events.append(phase)
            if phase == 'muted':
                self.change()
            on_phase(phase, {phase: ['com.apple.WebKit.GPU']})
        return {'browser': args.browser}

    def run_call(self, change=lambda: None):
        self.change = change
        with patch.object(nightly, 'load', return_value=SimpleNamespace(exercise=self.exercise)), \
                patch.object(nightly.time, 'sleep'):
            return self.w.download()

    def test_control_skips_call_and_still_checks_build(self):
        self.w.a.richmeet_call = None
        self.w.r.download.side_effect = lambda: self.finish(42)
        with patch.object(nightly.time, 'sleep'):
            self.assertEqual(self.w.download()['built_from'], 'abcde12')
        self.w.r.begin_download.assert_not_called()
        self.w.up.g.assert_not_called()

    def test_call_spans_preparation_and_mute_before_restart(self):
        result = self.run_call()
        self.assertEqual(self.events, ['before', 'press', 'request', 'live', 'release',
                                       'muted', 'resumed', 'ended', 'restart'])
        self.assertEqual(self.w.up.journal, '/guest/Applications/.richos-updater')
        self.assertEqual([h['pid'] for h in result['holds']], [71, 71, 71])
        self.assertEqual(result['built_from'], 'abcde12')

    def test_notice_excludes_waiting_row(self):
        pattern = nightly.update_relaunch.NOTICE
        self.assertNotRegex('RichOS will restart into this update as soon as that work is done.', pattern)
        self.assertRegex('Restarting into RichOS 1.2', pattern)
        self.assertRegex('Nothing is running, so RichOS will restart into it in a moment.', pattern)

    def test_call_after_preparation_uses_one_press(self):
        self.w.a.call_timing = 'prepared'
        self.reason = 'RichOS next is ready. A RichMeet call is in progress.'
        result = self.run_call()
        self.assertEqual(self.events, ['armed', 'press', 'request', 'release', 'live',
                                       'muted', 'resumed', 'ended', 'restart'])
        self.assertFalse(result['requires_second_press'])

    def test_legacy_download_requires_second_press_after_hangup(self):
        self.w.a.call_timing = 'legacy-download'
        self.reason = 'RichOS next is ready to install. A call is in progress.'
        self.w.r.download.side_effect = lambda: self.finish(self.w.r.begin_download())
        result = self.run_call()
        self.assertTrue(result['requires_second_press'])
        self.assertEqual(self.events[-3:], ['ended', 'press', 'restart'])
        self.assertFalse(result['holds'][0]['prepared'])

    def test_a_discarded_download_must_fail_the_normal_walk(self):
        self.reason = 'RichOS next is ready to install. A call is in progress.'
        with self.assertRaisesRegex(nightly.StepFailed, 'waiting for the call'):
            self.run_call()

    def test_prior_receipt_cannot_pass(self):
        self.receipt = self.candidate
        with self.assertRaisesRegex(nightly.StepFailed, 'already prepared'):
            self.run_call()

    def test_missing_receipt_cannot_pass(self):
        with self.assertRaisesRegex(nightly.StepFailed, 'disappeared'):
            self.run_call(lambda: setattr(self, 'receipt', None))

    def test_other_archive_same_version_cannot_pass(self):
        with self.assertRaisesRegex(nightly.StepFailed, 'differs'):
            self.run_call(lambda: self.receipt.update(archive_sha256='cd' * 32))

    def test_unrelated_work_cannot_pass(self):
        with self.assertRaisesRegex(nightly.StepFailed, 'waiting for the call'):
            self.run_call(lambda: setattr(self, 'reason', 'RichOS next is ready. Work in progress.'))

    def test_exit_on_mute_cannot_pass(self):
        with self.assertRaisesRegex(nightly.StepFailed, 'stay running'):
            self.run_call(lambda: setattr(self, 'pid_path', ''))

    def test_swap_on_mute_cannot_pass(self):
        with self.assertRaisesRegex(nightly.StepFailed, 'installed app changed'):
            self.run_call(lambda: setattr(self, 'installed', 'next'))


if __name__ == '__main__':
    unittest.main()
