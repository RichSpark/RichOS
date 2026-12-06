#!/usr/bin/env python3
"""Check loaded process identities across a signed in-place update in a muted test VM.

Use run-walk.py with a fresh guest and no app or host login supplied. This walk
installs --bundle (a published zip), serves --update plus its --signature on
guest HTTPS and presses Download update in RichOS. --always-on sets Desktop
Always On before installing. Capture is enabled in session mode by default. --with-richdoctor requires a newer RichDoctor payload and includes
the idle menu-bar app installed beside RichOS in the same process assertions.
--quit-stage-tool uses the guest-stage fixture to reproduce a prepared update
put in place by an ordinary quit, then checks companions with RichOS closed.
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
paths = ('/RichOS.app/', '/.richos-updater/', 'app.richos.', 'com.richos.app/', '/RichOS/engine/', '/RichOS/engine.previous.')
if sys.argv[1] == 'doctor':
    paths += ('/RichDoctor.app/',)
dictation = {int(line.split(None, 1)[0])
             for line in subprocess.check_output(['/bin/ps', '-axo', 'pid=,args='], text=True).splitlines()
             if ' --richos-' + 'dictation ' in line}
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
                     name='RichScribe' if int(pid) in dictation and Path(executable).name == 'richos-tauri'
                     else Path(executable).name, cdhash=bytes(digest).hex() if status == 0 else None))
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
            try:
                self.press('Close', contains=False)
            except up.StepFailed:
                return
        else:
            super().clear_sheets()

    def census(self, tracked_pids=()):
        mode = 'doctor' if self.a.with_richdoctor else 'suite'
        command = ['/usr/bin/python3', '-c', CENSUS, mode, *map(str, tracked_pids)]
        inventory = json.loads(self.g(shlex.join(command)))
        for process in inventory:
            process['versions'] = self.a.identities.get(process['cdhash'], [])
            if '/RichOS/engine/' in process['path'] or '/RichOS/engine.previous.' in process['path']:
                process['engine_version'] = next((version for version in process['versions']
                                                  if version.startswith('engine ')), None)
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

    def download(self):
        def cue_ready():
            if any(self.present(button, 'AXButton') for button in ('Connect account', 'Add this company', 'Not now')):
                try:
                    self.clear_sheets()
                except up.StepFailed:
                    pass
                return False
            return self.present('is available', up.CUE_ROLE)

        self.wait(cue_ready, 'the update cue after startup sheets close', 60)
        return super().download()

    def publish_on_quit(self):
        tool = self.work + '/guest-stage'
        self.push(self.a.quit_stage_tool, tool)
        self.g('chmod 755 ' + up.q(tool))
        result = self.g(shlex.join([tool, self.home, self.a.update_version,
                                    self.work + '/serve/update.tar.gz', '--prepare-only']), 180)
        if result != 'prepared ' + self.a.update_version:
            raise up.StepFailed('The fixture did not prepare the candidate: ' + result)
        self.quit_app(self.owned['app'])
        self.wait(lambda: self.version() == self.a.update_version, 'publication on ordinary quit', 120)
        return {'version': self.version(), 'application_pids': self.app_pids()}

    def run(self):
        a = self.a
        if self.g('test -e ' + up.q(up.SYSTEM) + ' && echo yes || true') or self.g(
                'test -e ' + up.q(self.user_app) + ' && echo yes || true'):
            raise up.StepFailed('the process walk requires a disposable guest with no installed RichOS')
        self.save('serve', self.serve())
        engine = self.home + '/Library/Application Support/RichOS/engine'
        self.g('mkdir -p ' + up.q(engine) + ' && ditto ' + up.q(self.payload + '/engine') + ' ' + up.q(engine), 180)
        self.expected_engine = 'engine ' + (a.engine_version or self.g('/bin/cat ' + up.q(engine + '/VERSION')))
        fake = self.work + '/claude'
        self.push(HERE / 'fake-claude-fill-first.pl', fake)
        provider = self.home + '/.local/bin'
        self.g('chmod 755 ' + up.q(fake) + ' && printf %s ' + up.q('{"five":20,"weekly":40}')
               + ' > ' + up.q(self.work + '/usage-1.json')
               + ' && mkdir -p ' + up.q(provider) + ' && ln -sfn ' + up.q(fake) + ' ' + up.q(provider + '/claude'))
        if a.always_on:
            self.g('defaults write app.richos.richdesktop AlwaysOn -bool true')
        if a.with_richscribe:
            data = self.home + '/Library/Application Support/com.richos.app'
            self.g('umask 077 && mkdir -p ' + up.q(data) + ' && printf %s ' + up.q('{"on":true}')
                   + ' > ' + up.q(data + '/dictation.json'))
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

        required = set(REQUIRED)
        if a.with_richdoctor:
            required.add('RichDoctor')
        if a.with_richscribe:
            required.add('RichScribe')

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
        if a.quit_stage_tool:
            # These are session processes and ordinary quit intentionally
            # ends them. Their predecessor PIDs are still checked below.
            required -= {'richos-tauri', 'richos-companion', 'RichScribe'}
            if not a.always_on:
                required.remove('RichDesktop')
            self.save('ordinary-quit', self.publish_on_quit())
        else:
            self.save('download', self.download())
        started = time.monotonic()

        def after():
            self.check_alert()
            rows = self.census(predecessors)
            (self.out / 'processes-after.json').write_text(json.dumps(rows, indent=2) + '\n')
            stale = [row for row in rows if row['pid'] in predecessors
                     or (self.expected_engine not in row['versions'] or '/RichOS/engine.previous.' in row['path']
                         if 'engine_version' in row else a.update_version not in row['versions'])]
            missing = required - {row['name'] for row in rows if row not in stale}
            print('elapsed', round(time.monotonic() - started, 1), 'stale', [r['pid'] for r in stale],
                  'missing', sorted(missing), flush=True)
            if not stale and not missing:
                if a.quit_stage_tool:
                    unexpected = {'richos-tauri'} if a.always_on else {'richos-tauri', 'RichDesktop'}
                    if any(row['name'] in unexpected for row in rows):
                        return None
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
    parser.add_argument('--engine-version', help='the candidate engine version when the engine pin changes')
    parser.add_argument('--quit-stage-tool', type=Path, help='publish a staged update when RichOS quits normally')
    parser.add_argument('--always-on', action='store_true')
    parser.add_argument('--background-capture', action='store_true')
    parser.add_argument('--with-richdoctor', action='store_true')
    parser.add_argument('--with-richscribe', action='store_true')
    parser.set_defaults(suite='restore', scenario='restart', within=180)
    args = parser.parse_args()
    if args.quit_stage_tool and not args.background_capture:
        parser.error('--quit-stage-tool requires --background-capture so Capture stays enabled while RichOS is closed')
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
