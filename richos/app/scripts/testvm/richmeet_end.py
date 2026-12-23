"""What a walk that can create RichMeet meetings must have done before its guest is deleted.

The meetings are on the real service and the key that can cancel them exists only in the guest, so a
meeting that is still up when the guest goes stays up. close() cancels every meeting this guest's
RichOS published, with the engine's own client, and asks the service for each link; problems() says
what is wrong with the answer, naming a meeting and never its link. Only the service's own "gone"
(HTTP 410) counts: a page that will not load, or that offers no Join, says nothing about the link.

stoppable() makes an interruption (run-walk.py ends its command with SIGTERM) reach the caller's
`finally`, where close() belongs; without it Python ends at once and the meetings stay up.
"""
import json
import re
import shlex
import signal
import subprocess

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


def close(vm, home, state, engine, known):
    """Cancel and check every meeting; {'meetings': [{name, canceled_by, refused, status}], 'unread': n},
    or {'refused': why} when the guest gave no answer. KNOWN is {name: link} as the walk was given them."""
    given = json.dumps([state, home, engine, known, True])
    for _ in range(2):  # a stop from run-walk.py also ends the ssh this one was running in
        try:
            said = guest(vm, 'python3 -c ' + shlex.quote(CLOSE) + ' ' + shlex.quote(given), 140)
            return json.loads(said.splitlines()[-1])
        except (RuntimeError, ValueError, IndexError, subprocess.TimeoutExpired) as exc:
            refused = {'refused': LINK.sub('<link>', str(exc))[-300:]}
    return refused


def problems(result):
    """Why it is not certain that no meeting is still up, one sentence each; [] when it is."""
    if 'refused' in result:
        return ['the meetings could not be canceled or checked: ' + result['refused']]
    said = ['"%s" is not gone: its link answers %s%s' % (
        m['name'], m.get('status') or 'nothing', ', the cancel was refused (%s)' % m['refused'] if m.get('refused') else '')
        for m in result['meetings'] if m.get('status') != GONE]
    if result.get('unread'):
        said.append('%d of the meeting records could not be read' % result['unread'])
    return said


def no_more_stops():
    """First line of the ending: from here a stop cannot cut it short."""
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, signal.SIG_IGN)


def stoppable():
    """SIGTERM and SIGHUP raise KeyboardInterrupt, once: a second one cannot cut the ending short."""
    def interrupted(signum, frame):
        no_more_stops()
        raise KeyboardInterrupt('interrupted by signal %d' % signum)
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, interrupted)
