#!/usr/bin/env python3
"""Prepare Apple Calendar for RichOS in a running testvm guest, before connecting it.

    python3 prepare-calendar.py VM
    python3 prepare-calendar.py VM --app /Applications/RichOS.app

Uses the recorded payload unless --app names a different RichOS bundle in the
guest. Only the guest launches the seed app. A successful check requires full
access and a writable local default. No calendar events are created or read.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import tempfile
import uuid

from relaunch import guest

HERE = Path(__file__).resolve().parent


def build(folder):
    """Give the seed its own signed identity, independent of the guest SSH process."""
    bundle = folder / 'CalendarSeed.app'
    binary = bundle / 'Contents/MacOS/CalendarSeed'
    binary.parent.mkdir(parents=True)
    (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': 'com.richos.testvm.calendar-seed', 'CFBundleExecutable': binary.name,
        'CFBundleName': binary.name, 'CFBundlePackageType': 'APPL', 'CFBundleVersion': '1',
        'LSBackgroundOnly': True, 'NSCalendarsFullAccessUsageDescription': 'Prepare a local calendar for a RichOS guest walk.',
    }))
    subprocess.run(['swiftc', '-target', 'arm64-apple-macos14.0', HERE / 'calendar-seed.swift',
                    '-o', binary], check=True, timeout=180)
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', bundle], check=True, timeout=30)
    return bundle


def prepare(vm, app=None):
    state = Path(os.environ.get('TESTVM_ROOT', Path.home() / '.richos-testvm')) / 'run' / vm
    payload = (state / 'payload').read_text().strip()
    if not vm or '/' in vm or not payload.startswith('/Users/') or not payload.endswith('/testvm/' + vm):
        raise ValueError('expected a recorded testvm payload')
    if guest(vm, '/usr/sbin/sysctl -n kern.hv_vmm_present') != '1':
        raise ValueError('refused outside a virtual machine')
    if not app:
        candidates = guest(vm, 'find ' + shlex.quote(payload) + ' -maxdepth 1 -type d -name "*.app"').splitlines()
        if len(candidates) != 1:
            raise ValueError('expected one payload app, or specify --app with its guest path')
        app = candidates[0]
    if guest(vm, shlex.join(['/usr/libexec/PlistBuddy', '-c', 'Print :CFBundleIdentifier',
                              app + '/Contents/Info.plist'])) != 'com.richos.app':
        raise ValueError('the selected guest app is not RichOS')

    work = payload + '/calendar-' + uuid.uuid4().hex
    guest(vm, shlex.join(['mkdir', '-m', '700', work]))
    with tempfile.TemporaryDirectory() as tmp:
        bundle = build(Path(tmp))
        for path in (HERE / 'tcc-grant.py', bundle):
            subprocess.run([HERE / 'guest.sh', vm, '--push', path, work + '/'], check=True, timeout=90)
    seed = work + '/' + bundle.name

    def grant(target, identifier):
        receipt = json.loads(guest(vm, shlex.join(['/usr/bin/python3', work + '/tcc-grant.py', target,
                                                   '--service', 'Calendar']), 60))
        if not receipt['written'] or receipt['services'] != ['Calendar'] or receipt['identifier'] != identifier:
            raise RuntimeError('missing Calendar grant receipt')

    grant(seed, 'com.richos.testvm.calendar-seed')
    result = work + '/result'
    guest(vm, shlex.join(['/usr/bin/open', '-n', '-g', '-W', seed, '--args', result]), 60)
    status = guest(vm, shlex.join(['cat', result]))
    if status not in ('ready', 'created'):
        raise RuntimeError('guest calendar is not ready: ' + status)
    grant(app, 'com.richos.app')
    return {'app': app, 'service': 'Calendar', 'local_default': status}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('vm')
    parser.add_argument('--app')
    args = parser.parse_args()
    try:
        print(json.dumps(prepare(args.vm, args.app)))
    except (OSError, KeyError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit('prepare-calendar: ' + str(exc))
