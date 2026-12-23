"""What a walk that can create RichMeet meetings must have done before its guest is deleted.

The meetings are on the real service and the key that can cancel them exists only in the guest, so a
meeting that is still up when the guest goes stays up. close() cancels every meeting this guest's
RichOS published, with the engine's own client, and asks the service for each link; problems() says
what is wrong with the answer, naming a meeting and never its link. Only the service's own "gone"
(HTTP 410) counts: a page that will not load, or that offers no Join, says nothing about the link.

settle() is what a walk calls: close() again and again for a bounded time. When a meeting may still be
up after that, its key and records go into a file only the owner can read, outside every repository
(<TESTVM_ROOT>/meeting-keys/); its path is reported, never what it holds. From the walk's start
until it is certain that nothing is up, the run's state folder holds a note (NOTE): empty while the
key is in the guest only, the file's path once it is saved. run-walk.py reads it before it removes the
guest: with a path the run's cleanup is not complete, with an empty note the VM is kept as well.

stoppable() makes an interruption (run-walk.py ends its command with SIGTERM) reach the caller's
`finally`, where close() belongs; without it Python ends at once and the meetings stay up.
"""
import json
import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import time

from relaunch import guest

GONE = '410'
LINK = re.compile(r'https://meet\.richos\.ceo/[^/\s?#)\]>"\'*`]+/[a-z0-9]{5}-[a-z0-9]{6}\b')

# Run IN THE GUEST in one go, so an interrupted walk needs one connection and not one per meeting.
# argv: the engine-state folder, the home, the engine, {name: link} the walk was given, and whether the
# client is started in the login session, as keychain.sh does: an ssh session is a security session of
# its own, where this home's keychain is locked and the client cannot read the host key (the first walk
# of 2026-12-23 left a meeting up exactly that way).
CLOSE = r'''
import getpass, json, os, re, subprocess, sys, time
state, home, engine, known, login = json.loads(sys.argv[1])
before = ['sudo', '-n', 'launchctl', 'asuser', str(os.getuid()), 'sudo', '-n', '-u', getpass.getuser()] if login else []
store = state + '/richmeet'
names = {link: name for name, link in known.items()}
def client(action, data):
    said = subprocess.run(before + ['env', 'HOME=' + home, 'RICHOS_APP_STATE=' + state, engine + '/runtime/bin/node',
                                    engine + '/scripts/richmeet.mjs', action], input=json.dumps(data), cwd='/',
                          capture_output=True, text=True, timeout=60)
    try:
        return json.loads(said.stdout.splitlines()[-1])
    except (ValueError, IndexError):
        return {'refused': (said.stderr or said.stdout).strip()[-300:] or 'exit %d' % said.returncode}
def status(link):
    return subprocess.run(['curl', '-s', '-o', '/dev/null', '--max-time', '20', '-w', '%{http_code}', link],
                          capture_output=True, text=True).stdout.strip()
def publishing():
    # RichOS is quit by now; a client one of its agents had already started may still be at work.
    return any('/node ' in line and 'richmeet.mjs' in line and 'python3 -c' not in line for line in
               subprocess.run(['ps', '-axww', '-o', 'command='], capture_output=True, text=True).stdout.splitlines())
end = time.time() + 8
while publishing() and time.time() < end:
    time.sleep(0.5)
rows = {link: {'name': name} for link, name in names.items()}
for _ in range(3):
    waiting, unread = False, 0
    for ref in sorted(os.listdir(store)) if os.path.isdir(store) else []:
        if not re.fullmatch(r'[\w-]{32}', ref):
            continue
        try:
            item = json.load(open(os.path.join(store, ref)))
        except (OSError, ValueError):
            unread += 1
            continue
        link = item.get('link')
        if not link:
            continue
        row = rows.setdefault(link, {'name': item.get('title') or 'a meeting canceled earlier in the walk'})
        if item.get('canceled'):
            row.setdefault('canceled_by', 'Rich')
        elif row.get('canceled_by') != 'the walk':
            said = client('cancel', {'reference': ref, 'approved': True})
            if said.get('canceled'):
                row['canceled_by'] = 'the walk'
                row.pop('refused', None)
            else:
                row['refused'] = said.get('refused') or json.dumps(said)
                waiting = True
    if not waiting:
        break
    time.sleep(1)
for link, row in rows.items():
    for _ in range(3):
        row['status'] = status(link)
        if row['status'] == '410':
            break
        time.sleep(1)
print(json.dumps({'meetings': list(rows.values()), 'unread': unread}))
'''


# Run IN THE GUEST: the host key and what it can cancel. The keychain is read as the client reads it
# (richmeet.mjs, hostKey) and in the login session, as above. No key and no meeting is an answer too.
KEY = r'''
import getpass, hashlib, json, os, re, subprocess, sys
state, home = sys.argv[1:]
service = 'ceo.richos.richmeet.' + hashlib.sha256(os.path.realpath(state).encode()).hexdigest()
said = subprocess.run(['sudo', '-n', 'launchctl', 'asuser', str(os.getuid()), 'sudo', '-n', '-u', getpass.getuser(), 'env', 'HOME=' + home,
                       '/usr/bin/security', 'find-generic-password', '-a', 'host', '-s', service, '-w'],
                      cwd='/', capture_output=True, text=True, timeout=20)
store, meetings = state + '/richmeet', {}
for ref in os.listdir(store) if os.path.isdir(store) else []:
    if re.fullmatch(r'[\w-]{32}', ref):
        text = open(os.path.join(store, ref)).read()
        try:
            meetings[ref] = json.loads(text)
        except ValueError:
            meetings[ref] = text
if said.returncode not in (0, 44) or (said.returncode and meetings):
    sys.exit('the key could not be read')
print(json.dumps({'service': service, 'account': 'host', 'key': said.stdout.strip(), 'meetings': meetings}))
'''
NOTE = 'richmeet-key'
WITHIN = 200  # seconds settle() goes on for; run-walk.py gives a stopped walk 600


def root():
    return Path(os.environ.get('TESTVM_ROOT', str(Path.home() / '.richos-testvm')))


def owed(vm):
    """None: no meeting of this run can still be up. '': one may be and its key is in the guest only.
    Else the file its key was saved in."""
    note = root() / 'run' / vm / NOTE
    return note.read_text().strip() if note.exists() else None


def save_key(vm, home, state, known):
    """The file the key and its meetings were saved in, False when there is no key to lose, None when it
    could not be saved. Nothing the guest said is repeated: it may hold the key."""
    folder = next((d / 'meeting-keys' for d in (root(), Path.home() / '.richos-testvm')
                   if not any((p / '.git').exists() for p in [d.resolve(), *d.resolve().parents])), None)
    for _ in range(3):
        try:
            said = json.loads(guest(vm, 'python3 -c %s %s %s' % tuple(map(shlex.quote, (KEY, state, home))), 30).splitlines()[-1])
            if not said['key']:
                return None if known else False
            folder.mkdir(parents=True, exist_ok=True, mode=0o700)
            folder.chmod(0o700)
            path = folder / ('%s-%d.json' % (vm, time.time_ns()))
            with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as f:
                json.dump(said, f)
                f.flush()
                os.fsync(f.fileno())
            return path
        except (RuntimeError, ValueError, KeyError, IndexError, OSError, AttributeError, subprocess.TimeoutExpired):
            time.sleep(1)
    return None


def settle(vm, home, state, engine, known):
    """close(), again while a meeting may still be up, for at most WITHIN seconds and the call
    it is in. What it answered last; with 'key_file' when that is not "all gone"."""
    end = time.monotonic() + WITHIN
    while True:
        result = close(vm, home, state, engine, known)
        if not problems(result) or time.monotonic() >= end:
            break
        time.sleep(5)
    note = root() / 'run' / vm / NOTE
    saved = False
    if problems(result):
        saved = save_key(vm, home, state, known)
        result['key_file'] = str(saved) if saved else saved
    if saved is False:
        note.unlink(missing_ok=True)
    elif saved:
        note.write_text(str(saved) + '\n')
    return result


def close(vm, home, state, engine, known):
    """Cancel and check every meeting; {'meetings': [{name, canceled_by, refused, status}], 'unread': n},
    or {'refused': why} when the guest gave no answer. KNOWN is {name: link} as the walk was given them."""
    given = json.dumps([state, home, engine, known, True])
    try:
        said = guest(vm, 'python3 -c ' + shlex.quote(CLOSE) + ' ' + shlex.quote(given), 140)
        return json.loads(said.splitlines()[-1])
    except (RuntimeError, ValueError, IndexError, subprocess.TimeoutExpired) as exc:
        return {'refused': LINK.sub('<link>', str(exc))[-300:]}


def problems(result):
    """Why it is not certain that no meeting is still up, one sentence each; [] when it is."""
    kept = result.get('key_file', False)
    key = [] if kept is False else ['the key that cancels it %s' % (
        'is kept in ' + kept if kept else 'could not be saved, so the VM must be kept')]
    if 'refused' in result:
        return ['the meetings could not be canceled or checked: ' + result['refused']] + key
    said = ['"%s" is not gone: its link answers %s%s' % (
        m['name'], m.get('status') or 'nothing', ', the cancel was refused (%s)' % m['refused'] if m.get('refused') else '')
        for m in result['meetings'] if m.get('status') != GONE]
    if result.get('unread'):
        said.append('%d of the meeting records could not be read' % result['unread'])
    return said + key


def no_more_stops():
    """First line of the ending: from here a stop cannot cut it short."""
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, signal.SIG_IGN)


def stoppable(vm=None):
    """SIGTERM and SIGHUP raise KeyboardInterrupt, once: a second one cannot cut the ending short. The first
    line of a walk in VM: from here its guest may hold the only key to a meeting."""
    if vm:
        (root() / 'run' / vm / NOTE).write_text('')
    def interrupted(signum, frame):
        no_more_stops()
        raise KeyboardInterrupt('interrupted by signal %d' % signum)
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, interrupted)
