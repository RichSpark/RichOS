#!/usr/bin/env python3
"""mail-loopback.py and mail-account.sh without a guest: the empty mailbox answers IMAP over TLS, SMTP
refuses every message with 554, and each refusal (a host, a bad folder, bad test ports, a missing VM
name) exits 2 with a sentence. Nothing here trusts a certificate or binds a privileged port."""
import os
import socket
import ssl
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
SERVER = HERE / 'mail-loopback.py'
ACCOUNT = HERE / 'mail-account.sh'
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def run(*args):
    r = subprocess.run([str(a) for a in args], capture_output=True, text=True, timeout=30)
    return r.returncode, r.stdout, r.stderr


def free_port():
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    port = s.getsockname()[1]
    s.close()
    return port


code, out, _ = run(sys.executable, SERVER, '--help')
check('mail-loopback --help exits 0 and says what it serves', code == 0 and 'empty mailbox' in out, (code, out[:200]))
code, out, _ = run(ACCOUNT, '--help')
check('mail-account --help exits 0 and says what it walks', code == 0 and 'Other Mail' in out, (code, out[:200]))

with tempfile.TemporaryDirectory() as folder:
    code, _, err = run(sys.executable, SERVER, '--dir', os.path.join(folder, 'missing'))
    check('a folder that does not exist is refused: exit 2', code == 2 and 'not a folder' in err, (code, err))
    for bad in ('80,465', '10143', 'a,b'):
        code, _, err = run(sys.executable, SERVER, '--dir', folder, '--test-ports', bad)
        check('test ports %s refused: exit 2 with a sentence' % bad, code == 2 and '--test-ports' in err, (code, err))
    vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
    if vm != '1':
        code, _, err = run(sys.executable, SERVER, '--dir', folder)
        check('outside a virtual machine it trusts nothing and binds nothing: exit 2', code == 2 and 'not a virtual machine' in err
              and not os.listdir(folder), (code, err, os.listdir(folder)))

    imaps, smtps = free_port(), free_port()
    proc = subprocess.Popen([sys.executable, '-B', str(SERVER), '--dir', folder, '--test-ports', '%d,%d' % (imaps, smtps)],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        ready = proc.stdout.readline()
        check('the test-port server says where it serves', 'serving on 127.0.0.1 ports %d,%d' % (imaps, smtps) in ready, ready)
        tls = ssl.create_default_context()
        tls.check_hostname, tls.verify_mode = False, ssl.CERT_NONE
        with tls.wrap_socket(socket.create_connection(('127.0.0.1', imaps), timeout=120)) as s:  # load-bound: a hang guard; the verdict is the reply
            f = s.makefile('rwb')
            greeting = f.readline().decode()
            f.write(b'a1 SELECT INBOX\r\n')
            f.flush()
            lines = [f.readline().decode() for _ in range(6)]
            f.write(b'a2 APPEND INBOX {10}\r\n')
            f.flush()
            append = f.readline().decode()
        check('IMAP over TLS: the empty mailbox greets and holds 0 messages',
              'local empty mailbox' in greeting and '* 0 EXISTS\r\n' in lines and lines[-1].startswith('a1 OK'), (greeting, lines))
        check('IMAP APPEND is refused before any draft body: nothing is pretended stored', append.startswith('a2 NO'), append)
        with tls.wrap_socket(socket.create_connection(('127.0.0.1', smtps), timeout=120)) as s:  # load-bound: a hang guard; the verdict is the reply
            f = s.makefile('rwb')
            f.readline()
            f.write(b'EHLO qa\r\n')
            f.flush()
            ehlo = [f.readline().decode() for _ in range(3)]
            f.write(b'MAIL FROM:<qa@example.invalid>\r\n')
            f.flush()
            mail = f.readline().decode()
        check('SMTP over TLS answers EHLO and refuses MAIL with 554: nothing can be sent',
              ehlo[0].startswith('250') and mail.startswith('554'), (ehlo, mail))
    finally:
        proc.terminate()
        proc.wait(timeout=120)  # load-bound: a hang guard after SIGTERM; nothing is judged by the time
    log = proc.stdout.read()
    check('the log names port and verb only, never an address', '%d MAIL' % smtps in log and 'example.invalid' not in log, log)

code, _, err = run(ACCOUNT)
check('mail-account with no VM name: exit 2 with a sentence', code == 2 and 'VM name' in err, (code, err))
code, _, err = run(ACCOUNT, 'walk-none', '--subject', 'x')
check('mail-account with an unknown argument: exit 2 with a sentence', code == 2 and 'unknown argument' in err, (code, err))
code, _, err = run(ACCOUNT, 'walk-none', '--compose')
check('mail-account --compose with no subject: exit 2', code == 2 and 'needs a subject' in err, (code, err))

print('mail-loopback.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
