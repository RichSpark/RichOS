#!/usr/bin/env python3
"""safari-devices.py - what Safari in a test guest answers when a page asks for the camera and microphone.

  safari-devices.py VM --out FILE.json [--url URL]

Run it inside a run (run-walk.py --no-app ... -- safari-devices.py --out FILE --url URL), or load it
as richmeet-walk.py's "devices" step does, on a meeting's guest page. A guest has no camera and no
microphone, which is the case it was written for (2026-12-23): a page can only tell "there is none"
from "the guest said no" or "another app has it" by the error's `name`.

In the page Safari has in front it runs, in this order, and records:
  enumerateDevices()                                  the kinds and how many of each
  getUserMedia for video alone, audio alone and both  the error's name and message, or the tracks got;
                                                      "no answer in 15 s" when nothing came back
  enumerateDevices() again
with the page's origin path left out (a meeting's link is private) and Safari's and macOS's versions.

It is a measurement in the guest only: the ssh session is given leave to send Safari Apple events, and
Safari's own "Allow JavaScript from Apple Events" is switched on, both by the settings files, before
Safari starts. Exit 0 with a complete record, 1 when the page gave none.
"""
import argparse
import json
from pathlib import Path
import shlex
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest  # noqa: E402

PAGE = r'''
(() => { window.__devices = null; const media = navigator.mediaDevices;
const kinds = async () => { const n = {}; for (const d of await media.enumerateDevices()) n[d.kind] = (n[d.kind] || 0) + 1; return n };
const ask = async (want) => { try {
  const got = await Promise.race([media.getUserMedia(want), new Promise((_, no) => setTimeout(() => no({name: null, message: 'no answer in 15 s'}), 15000))]);
  const tracks = got.getTracks().map((t) => t.kind); got.getTracks().forEach((t) => t.stop()); return {tracks} }
  catch (e) { return {name: e.name, message: e.message, constraint: e.constraint} } };
(async () => { const r = {origin: location.origin, secure: isSecureContext, before: await kinds()};
  r.video = await ask({video: true}); r.audio = await ask({audio: true}); r.both = await ask({video: true, audio: true});
  r.after = await kinds(); r.agent = navigator.userAgent; window.__devices = JSON.stringify(r) })()
  .catch((e) => { window.__devices = JSON.stringify({failed: String(e)}) }); return 'started' })()
'''


def script(vm, javascript, timeout=60):
    """JAVASCRIPT run by Safari in the page of its front window; its answer as text."""
    source = 'tell application "Safari" to do JavaScript %s in current tab of front window' % json.dumps(' '.join(javascript.split()))
    return guest(vm, 'osascript -e ' + shlex.quote(source), timeout)


def allow(vm):
    """Before Safari starts: Apple events from the ssh session to Safari, and JavaScript through them."""
    row = ("INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, "
           "indirect_object_identifier_type, indirect_object_identifier, flags, last_modified) VALUES "
           + ', '.join("('kTCCServiceAppleEvents', '%s', %d, 2, 2, 1, 0, 'com.apple.Safari', 0, strftime('%%s','now'))" % who
                       for who in (('/usr/libexec/sshd-keygen-wrapper', 1), ('com.apple.sshd-session', 0))) + ';')
    guest(vm, "sqlite3 -cmd '.timeout 10000' \"$HOME/Library/Application Support/com.apple.TCC/TCC.db\" " + shlex.quote(row)
          + '; sudo -n killall tccd 2>/dev/null; sleep 1; '
          'for domain in com.apple.Safari com.apple.Safari.SandboxBroker '
          '"$HOME/Library/Containers/com.apple.Safari/Data/Library/Preferences/com.apple.Safari"; do '  # foreign-app-data-exempt: executed only inside the disposable test VM guest (over ssh, guest()), never on a host
          'for key in AllowJavaScriptFromAppleEvents IncludeDevelopMenu ShowDevelopMenu; do '
          'defaults write "$domain" $key -bool true || true; done; done; true')


def measure(vm, seconds=75):
    """The record for the page in Safari's front window."""
    script(vm, PAGE)
    end = time.monotonic() + seconds
    said = ''
    while time.monotonic() < end:
        said = script(vm, "window.__devices || ''")
        if said:
            break
        time.sleep(2)
    record = json.loads(said) if said else {'failed': 'the page gave no answer within %d s' % seconds}
    record['safari'] = guest(vm, 'defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString')
    record['macos'] = guest(vm, 'echo "$(sw_vers -productVersion) ($(sw_vers -buildVersion))"')
    return record


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--url', required=True, help='an https page opened in Safari first')
    a = p.parse_args()
    allow(a.vm)
    guest(a.vm, 'open -a Safari ' + shlex.quote(a.url))
    time.sleep(10)
    record = measure(a.vm)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.write_text(json.dumps(record, indent=2) + '\n')
    print(json.dumps(record, indent=2))
    return 1 if 'failed' in record else 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, ValueError) as exc:
        print('safari-devices: ' + str(exc)[-800:], file=sys.stderr)
        sys.exit(1)
