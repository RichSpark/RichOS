"""Offline checks for the signed guest's microphone measurements."""
import importlib.util
from pathlib import Path
import unittest

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('mute_walk', HERE / 'richmeet-mute-walk.py')
mute = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mute)


class Observations(unittest.TestCase):
    def test_mute_must_keep_the_original_browser_active(self):
        sample = dict(before=[], live=['browser'], muted=['browser'], resumed=['browser'], ended=[])
        mute.checked_inputs(sample)
        for key, bad in [('muted', []), ('muted', ['other']), ('live', []), ('resumed', []),
                         ('before', ['browser']), ('ended', ['browser'])]:
            with self.subTest(key=key, value=bad), self.assertRaises(RuntimeError):
                mute.checked_inputs({**sample, key: bad})

    def test_app_version_and_code_directory_hash_are_both_required(self):
        version = '1.3.17-nightly.20261223.173'
        digest = 'a' * 40
        def execute(command):
            return 'CDHash=' + digest + '\nTeamIdentifier=Test' if command.startswith('codesign') else version
        self.assertEqual(mute.bundle_identity(execute, 'Two Words.app'), {'version': version, 'cdhash': digest})
        with self.assertRaises(RuntimeError):
            mute.bundle_identity(lambda _: version, 'Two Words.app')


if __name__ == '__main__':
    unittest.main()
