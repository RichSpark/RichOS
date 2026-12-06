#!/usr/bin/env python3
"""Check loaded process identities across a signed in-place update in a muted test VM.

Use run-walk.py with a fresh guest and no app or host login supplied. This walk
installs --bundle (a published zip), serves --update plus its --signature on
guest HTTPS and presses Download update in RichOS. --always-on sets Desktop
Always On before installing. Capture is enabled in session mode by default. --with-richdoctor requires a newer RichDoctor payload and includes
the idle menu-bar app installed beside RichOS in the same process assertions.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import shlex
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('update_walk', HERE / 'update-in-place-walk.py')
up = importlib.util.module_from_spec(spec)
spec.loader.exec_module(up)
DESKTOP = up.SYSTEM + '/Contents/Applications/RichDesktop.app'
CAPTURE = up.GLANCE + '/Contents/Library/LoginItems/RichGlance Capture.app'
REQUIRED = {'richos-tauri', 'RichDesktop', 'RichFiles', 'RichGlance',
            'RichGlanceCaptureHelper', 'RichFilesWindowGestures'}

# proc_pidpath also sees login items shown under their service name in ps.
# csops reads the executable's loaded CodeDirectory hash from the kernel.
# Reading only the bundle's current Info.plist would label an old PID as new.
CENSUS = """
import ctypes
import json
from pathlib import Path
import subprocess
import sys

lib = ctypes.CDLL(None, use_errno=True)
lib.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint]
lib.csops.argtypes = [ctypes.c_int, ctypes.c_uint, ctypes.c_void_p, ctypes.c_size_t]
tracked_pids = set(sys.argv[2:])
paths = ('/RichOS.app/', '/.richos-updater/', 'app.richos.', 'com.richos.app/', '/RichOS/engine/')
if sys.argv[1] == 'doctor':
    paths += ('/RichDoctor.app/',)
rows = []
for line in subprocess.check_output(['/bin/ps', '-axo', 'pid=,ppid=,uid=,comm='], text=True).splitlines():
    pid, parent, uid, command = line.split(None, 3)
    path = ctypes.create_string_buffer(4096)
    lib.proc_pidpath(int(pid), path, len(path))
    executable = path.value.decode(errors='replace') or command
    if pid not in tracked_pids and not any(s in executable or s in command for s in paths):
        continue
    digest = (ctypes.c_ubyte * 20)()
    status = lib.csops(int(pid), 5, digest, len(digest))
    rows.append(dict(pid=int(pid), parent=int(parent), uid=int(uid), path=executable,
                     name=Path(executable).name, cdhash=bytes(digest).hex() if status == 0 else None))
print(json.dumps(rows))
"""

ALERT = """tell application "System Events"
set output to ""
repeat with proc in (application processes whose name is "Finder" or name is "CoreServicesUIAgent")
    repeat with w in (windows of proc)
        try
            repeat with t in (entire contents of w)
                if role of t is "AXStaticText" then set output to output & (value of t as text) & linefeed
            end repeat
        end try
    end repeat
end repeat
return output
end tell"""


class ProcessWalk(up.Walk):
    def clear_sheets(self):
        if self.present('Connect account', 'AXButton') and self.present('Close', 'AXButton', contains=False):
            self.press('Close', contains=False)
        else:
            super().clear_sheets()

    def census(self, tracked_pids=()):
        mode = 'doctor' if self.a.with_richdoctor else 'suite'
        command = ['/usr/bin/python3', '-c', CENSUS, mode, *map(str, tracked_pids)]
        inventory = json.loads(self.g(shlex.join(command)))
        for process in inventory:
            process['versions'] = self.a.identities.get(process['cdhash'], [])
            if '/RichOS/engine/' in process['path']:
                process['engine_version'] = self.engine_version
        return inventory

    def save(self, name, result):
        (self.out / (name + '.json')).write_text(json.dumps(result, indent=2) + '\n')
        print(name, json.dumps(result), flush=True)

    def capture_status(self, *arguments):
        result = self.g(shlex.join([up.GLANCE + '/Contents/MacOS/RichGlance',
                                    '--capture-helper', *arguments]))
        return json.loads(result)

    def check_alert(self):
        alert = self.osascript(ALERT, timeout=10)
        if 'not open anymore' in alert or 'can’t be opened' in alert or "can't be opened" in alert:
            self.shot('finder-alert.png')
            raise up.StepFailed(alert)

    def run(self):
        a = self.a
        self.save('serve', self.serve())
        engine = self.home + '/Library/Application Support/RichOS/engine'
        self.g('mkdir -p ' + up.q(engine) + ' && ditto ' + up.q(self.payload + '/engine') + ' ' + up.q(engine), 180)
        self.engine_version = self.g('/bin/cat ' + up.q(engine + '/VERSION'))
        fake = self.work + '/claude'
        self.push(HERE / 'fake-claude-fill-first.pl', fake)
        self.g('chmod 755 ' + up.q(fake) + ' && printf %s ' + up.q('{"five":20,"weekly":40}')
               + ' > ' + up.q(self.work + '/usage-1.json') + ' && launchctl setenv RICHOS_CLAUDE_BIN ' + up.q(fake))
        if a.always_on:
            self.g('defaults write app.richos.richdesktop AlwaysOn -bool true')
        self.save('install', self.install())
        desktop_settings = json.loads(self.g(shlex.join([DESKTOP + '/Contents/MacOS/RichDesktop', '--settings'])))
        if desktop_settings['alwaysOn'] != a.always_on:
            raise up.StepFailed('RichDesktop did not read the requested setting')
        self.save('ready', self.ready())
        self.save('windows-before', self.suite_open())
        self.capture_status('configure', json.dumps({
            'enabled': True, 'shortcut': {'code': 'KeyC', 'control': True, 'shift': True,
                                         'option': False, 'command': False},
        }))
        capture = self.capture_status('background', 'true' if a.background_capture else 'false')
        if not capture['registered'] or not capture['running'] or capture['background'] != a.background_capture:
            raise up.StepFailed('Capture did not load in the requested mode')
        self.save('capture-before', capture)
        self.save('gestures-before', self.gestures())
        self.g('open -a ' + up.q(up.SYSTEM))

        required = REQUIRED | ({'RichDoctor'} if a.with_richdoctor else set())

        def before():
            rows = self.census()
            names = {row['name'] for row in rows if self.facts['version_before'] in row['versions']}
            if required <= names:
                return rows

        try:
            old = self.wait(before, 'all original suite executables to be loaded', 60)
        except up.StepFailed:
            self.save('inventory-at-preflight-failure', self.census())
            raise
        self.save('processes-before', old)
        predecessors = {row['pid'] for row in old}
        required |= {row['name'] for row in old if row['name'] == 'richos-companion'}
        self.save('download', self.download())
        started = time.monotonic()

        def after():
            self.check_alert()
            rows = self.census(predecessors)
            (self.out / 'processes-after.json').write_text(json.dumps(rows, indent=2) + '\n')
            stale = [row for row in rows if row['pid'] in predecessors
                     or (a.update_version not in row['versions'] and 'engine_version' not in row)]
            missing = required - {row['name'] for row in rows if row not in stale}
            print('elapsed', round(time.monotonic() - started, 1), 'stale', [r['pid'] for r in stale],
                  'missing', sorted(missing), flush=True)
            if not stale and not missing:
                return rows

        self.save('processes-after', self.wait(after, 'the new version of every running suite app and helper', 90))
        capture = self.capture_status('status')
        if not capture['registered'] or not capture['running'] or capture['background'] != a.background_capture:
            raise up.StepFailed('the replacement Capture did not own its shortcut in the requested mode')
        self.save('capture-after', capture)
        self.shot('settled-update.png')
        self.check_alert()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('vm')
    for option in ('bundle', 'update', 'signature', 'out', 'identities'):
        parser.add_argument('--' + option, type=Path, required=True)
    parser.add_argument('--update-version', required=True)
    parser.add_argument('--always-on', action='store_true')
    parser.add_argument('--background-capture', action='store_true')
    parser.add_argument('--with-richdoctor', action='store_true')
    parser.set_defaults(suite='restore', scenario='restart', within=180)
    args = parser.parse_args()
    args.identities = json.loads(args.identities.read_text())
    walk = ProcessWalk(args)
    try:
        walk.run()
    finally:
        walk.shot('end.png')
        command = ('/usr/bin/log show --last 12m --style compact --info --predicate '
                   + up.q('(process == "CoreServicesUIAgent" AND eventMessage CONTAINS "-600") '
                          'OR (eventMessage CONTAINS[c] "suite restart") '
                          'OR (eventMessage CONTAINS[c] "update reopen")'))
        (walk.out / 'launch-services.log').write_text(walk.g(command, 50) + '\n')
        for name in ('richdesktop-timing.jsonl', 'richdoctor-install.log'):
            walk.pull(walk.home + '/Library/Logs/RichOS/' + name, walk.out / name)
        walk.save('cleanup', walk.cleanup())


if __name__ == '__main__':
    main()
