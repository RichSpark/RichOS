#!/usr/bin/python3
"""tcc-grant.py - run IN THE GUEST: give one app the privacy grants a person gives it in System Settings.

  tcc-grant.py APP --service ScreenCapture [--service Accessibility ...] [--dry-run]

APP is an app bundle in the guest. Each --service is a TCC service without its kTCCService prefix
(ScreenCapture, Accessibility, PostEvent, ListenEvent, Microphone, Calendar). Calendar means full
event access on macOS 14 and later and goes only to the guest user's database. The bundle identifier and
its code signature's designated requirement are read from the bundle (codesign, csreq), and one row
per service is written to the guest's system TCC database and, when it exists, the user's, the way
System Settings records a switch turned on; tccd is then restarted so the grant is read. Prints one
JSON line naming the app, the identifier and the services written.

Why this exists: a walk that needs RichGlance to read the screen or RichDesktop to arrange windows
needs the grant before its first capture, and System Settings' own switches are not a stable thing
to click (the row's switch has no name of its own). Walks wrote this grant inline, each its
own copy (glance-browser-scroll-walk.sh, glance-scroll-walk.sh, window-gestures-update-walk.py, ...);
the nightly 131 walk needed it for RichGlance and added it here instead of a thirteenth copy. A walk
that judges the prompt and the switch themselves still walks them in System Settings.

It refuses to write anywhere but a virtual machine (kern.hv_vmm_present), because a host's privacy
database is a person's. --dry-run reads the app and prints what would be written, writing nothing.
Exit 2 with a sentence for a missing app, an unsigned app, an unknown service or a host; exit 1 when
a write was refused (sudo or the database), when tccd could not be restarted after the write, or when
the microphone or calendar is asked for and the user's database does not exist.
"""
import argparse
import json
import os
import plistlib
import subprocess
import sys
import tempfile

SERVICES = ('ScreenCapture', 'Accessibility', 'PostEvent', 'ListenEvent', 'Microphone', 'Calendar')
SYSTEM_DB = '/Library/Application Support/com.apple.TCC/TCC.db'
USER_DB = os.path.expanduser('~/Library/Application Support/com.apple.TCC/TCC.db')
# Services macOS reads from the user's own database (voice-walk.py writes the microphone there).
USER_SERVICES = ('Microphone', 'Calendar')


def say(text):
    print('tcc-grant: ' + text, file=sys.stderr)


def requirement_blob(app):
    """The designated requirement of APP's signature, compiled as csreq writes it, in hexadecimal."""
    r = subprocess.run(['/usr/bin/codesign', '-d', '-r-', app], capture_output=True, text=True)
    text = r.stdout + r.stderr
    line = next((l for l in text.splitlines() if 'designated =>' in l), None)
    if r.returncode or line is None:
        return None
    requirement = line.split('designated =>', 1)[1].strip()
    with tempfile.TemporaryDirectory() as scratch:
        out = os.path.join(scratch, 'requirement')
        if subprocess.run(['/usr/bin/csreq', '-r', '=' + requirement, '-b', out], capture_output=True).returncode:
            return None
        with open(out, 'rb') as f:
            return f.read().hex()


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('app')
    p.add_argument('--service', action='append', required=True, metavar='NAME')
    p.add_argument('--dry-run', action='store_true', help='read the app and print what would be written')
    a = p.parse_args(argv)
    unknown = [s for s in a.service if s not in SERVICES]
    if unknown:
        say('unknown service %s; one of %s' % (', '.join(unknown), ', '.join(SERVICES)))
        return 2
    info = os.path.join(a.app, 'Contents', 'Info.plist')
    if not os.path.isfile(info):
        say('%s is not an app bundle (no Contents/Info.plist)' % a.app)
        return 2
    with open(info, 'rb') as f:
        ident = plistlib.load(f).get('CFBundleIdentifier')
    blob = requirement_blob(a.app)
    if not ident or blob is None:
        say('%s has no bundle identifier or no readable signature requirement, so no grant can name it' % a.app)
        return 2
    said = {'app': a.app, 'identifier': ident, 'services': a.service, 'written': not a.dry_run}
    if a.dry_run:
        print(json.dumps(said))
        return 0
    vm = subprocess.run(['/usr/sbin/sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
    if vm != '1':
        say('this is not a virtual machine (kern.hv_vmm_present is %r): a host privacy database is a person\'s, nothing was written' % vm)
        return 2
    required = [s for s in a.service if s in USER_SERVICES]
    if required and not os.path.isfile(USER_DB):
        say('%s requires the user database and %s does not exist, so no grant was written' % (', '.join(required), USER_DB))
        return 1
    databases = [SYSTEM_DB] + ([USER_DB] if os.path.isfile(USER_DB) else [])
    for service in a.service:
        # macOS 14 introduced write-only and full access for the same
        # Calendar service. Do not submit a pre-migration version 1 grant.
        version = 2 if service == 'Calendar' else 1
        sql = ("INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,csreq,"
               "indirect_object_identifier_type,indirect_object_identifier,flags,last_modified) VALUES "
               "('kTCCService%s','%s',0,2,3,%d,X'%s',0,'UNUSED',0,strftime('%%s','now'));" %
               (service, ident.replace("'", "''"), version, blob))
        for db in ([USER_DB] if service == 'Calendar' else databases):
            r = subprocess.run(['sudo', '-n', '/usr/bin/sqlite3', '-cmd', '.timeout 5000', db, sql], capture_output=True, text=True)
            if r.returncode:
                say('writing %s to %s was refused: %s' % (service, db, (r.stderr or r.stdout).strip()[:300]))
                return 1
    r = subprocess.run(['sudo', '-n', '/usr/bin/killall', 'tccd'], capture_output=True, text=True)
    if r.returncode:
        say('the rows were written but tccd could not be restarted, so it may still hold its previous decision: %s'
            % ((r.stderr or r.stdout).strip()[:300] or 'killall exit %d' % r.returncode))
        return 1
    print(json.dumps(said))
    return 0


if __name__ == '__main__':
    sys.exit(main())
