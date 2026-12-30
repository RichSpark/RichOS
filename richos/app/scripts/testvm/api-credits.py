"""Install one API-only connection before run.sh launches a signed disposable guest.

The default test supplier 'probe' is deliberately invalid. A paid walk needs
an explicitly chosen, consented supplier executable. No host credential store
is read here. Never pass a key on the command line or in a fixture.
"""
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import uuid


def provision(vm, home, app, source):
    if not re.fullmatch(r'walk-[0-9a-f]{12}', vm) or not re.fullmatch(
            rf'/Users/[\w-]+/testvm/{vm}/home', home) or app != home[:-4] + 'RichOS.app':
        raise SystemExit('Expected a fresh run-walk guest')
    data = home + '/Library/Application Support/com.richos.app'
    kc = home + '/Library/Keychains/login.keychain-db'
    now = int(time.time() * 1000)
    # Use the same single-account refusal the app records on a plan limit.
    accounts = {'accounts': [{'id': '1', 'label': 'Account 1'}], 'inUse': '1',
                'limitedUntil': {'1': now + 86400000}}
    guest = [Path(__file__).with_name('guest.sh'), vm]
    subprocess.run([*guest, f"""set -eu
        codesign --verify --deep --strict '{app}'
        test -f '{kc}'
        test ! -e '{home}/.claude/.credentials.json'
        test ! -e '{data}'
        umask 077
        mkdir -p '{data}'
        printf %s {shlex.quote(json.dumps(accounts))} > '{data}/claude-accounts.json'"""],
        check=True, timeout=45)
    if source == 'probe':
        key = b'sk-ant-' + b'invalid-walk-probe-' + uuid.uuid4().hex.encode()
    elif source == 'pipe':
        import select
        import stat
        import os
        if not stat.S_ISFIFO(os.fstat(sys.stdin.fileno()).st_mode):
            raise SystemExit('Expected pipe input')
        print('Ready for the API connection over stdin: ' + vm, flush=True)
        if not select.select([sys.stdin], [], [], 600)[0]:
            raise SystemExit('API connection timed out')
        key = sys.stdin.buffer.read(513)
    elif Path(source).is_absolute():
        print('Requesting the guest API connection now. Check for a macOS consent prompt.', flush=True)
        key = subprocess.run([source], check=True, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=600).stdout.rstrip(b'\r\n')
    else:
        raise SystemExit('Unknown API supplier')
    if not re.fullmatch(rb'sk-ant-[a-zA-Z0-9_-]{17,505}', key):
        raise SystemExit('No usable API credential supplied')
    # The signed debug app stores its own Keychain item in the GUI session.
    # Keep even the supplier's failure path and the importer's output private.
    subprocess.run([*guest, f"""sudo launchctl asuser "$(id -u)" sudo -u "$(id -un)" \
        env HOME='{home}' '{app}/Contents/MacOS/richos-tauri' --testvm-new-credits"""],
        input=key, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        timeout=30, check=True)


if __name__ == '__main__':
    provision(*sys.argv[1:])
