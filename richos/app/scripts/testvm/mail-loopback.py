#!/usr/bin/python3
"""mail-loopback.py - run IN THE GUEST: an empty mailbox on 127.0.0.1 so Apple Mail has an account.

  mail-loopback.py --dir DIR                 make a one-day self-signed certificate for 127.0.0.1 in
                                             DIR, trust it in the guest's System keychain, then serve
                                             IMAP on 143/993 and SMTP on 25/465/587 until killed
  mail-loopback.py --dir DIR --test-ports IMAPS,SMTPS
                                             the same server on two unprivileged ports, with the
                                             certificate made but NOT trusted: the suite's mode,
                                             allowed outside a virtual machine

The mailbox is always empty and SMTP accepts a sign-in but answers every MAIL, RCPT and DATA with
554, so nothing can ever be sent from the guest. Any user name and password are accepted. Each
command is logged as "PORT VERB" on stdout (no arguments, so no address or password is printed).

Why this exists: Apple Mail opens no compose window until it has an account, and a walk that puts
text into a Mail draft (RichScribe's dictation into Mail) needs one that can reach nothing and send
nothing. A RichScribe follow-up wrote this server inline in its report folder; the next walk needed
it a second time and added it here.
testvm/mail-account.sh pushes it, starts it and walks Mail's own account sheet to it.

It refuses to trust a certificate or bind the privileged ports anywhere but a virtual machine
(kern.hv_vmm_present), because a host's System keychain is a person's. Exit 2 with a sentence for a
host, a bad argument or a DIR it cannot write; exit 1 when the certificate cannot be made or
trusted or a port cannot be bound.
"""
import argparse
import os
import socketserver
import ssl
import subprocess
import sys
import threading

IMAP_PORTS = (143, 993)
SMTP_PORTS = (25, 465, 587)
TLS_FROM_START = (993, 465)


def refuse(code, sentence):
    sys.stderr.write('mail-loopback: ' + sentence + '\n')
    sys.exit(code)


def in_vm():
    r = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True)
    return r.stdout.strip() == '1'


def make_cert(folder):
    cert, key = os.path.join(folder, 'mail-loopback.crt'), os.path.join(folder, 'mail-loopback.key')
    r = subprocess.run(['/usr/bin/openssl', 'req', '-x509', '-nodes', '-newkey', 'rsa:2048', '-days', '1',
                        '-subj', '/CN=127.0.0.1', '-addext', 'subjectAltName=IP:127.0.0.1',
                        '-keyout', key, '-out', cert], capture_output=True, text=True)
    if r.returncode:
        refuse(1, 'openssl could not make the certificate: ' + (r.stderr.strip() or 'no output')[-300:])
    return cert, key


def trust(cert):
    r = subprocess.run(['sudo', '-n', 'security', 'add-trusted-cert', '-d', '-r', 'trustRoot', '-k',
                        '/Library/Keychains/System.keychain', cert], capture_output=True, text=True)
    if r.returncode:
        refuse(1, 'the certificate could not be trusted in the System keychain: ' + (r.stderr.strip() or 'no output')[-300:])


def handler_for(tls, imap_ports, tls_ports):
    class Handler(socketserver.StreamRequestHandler):
        def handle(self):
            try:
                self.converse()
            except (OSError, ssl.SSLError):
                pass  # Mail leaves idle connections open; the 20 s timeout ends them, quietly

        def converse(self):
            self.connection.settimeout(20)
            port = self.server.server_address[1]
            imap = port in imap_ports

            def send(text):
                self.wfile.write((text + '\r\n').encode())
                self.wfile.flush()

            def handshake():
                self.connection = tls.wrap_socket(self.connection, server_side=True)
                self.rfile = self.connection.makefile('rb')
                self.wfile = self.connection.makefile('wb')

            if port in tls_ports:
                handshake()
            send('* OK [CAPABILITY IMAP4rev1 AUTH=PLAIN] local empty mailbox' if imap else '220 localhost')
            for _ in range(200):
                parts = self.rfile.readline(4096).decode(errors='replace').strip().split()
                if not parts:
                    break
                if imap:
                    if len(parts) < 2:
                        send('* BAD')
                        continue
                    tag, verb = parts[0], parts[1].upper()
                    print(port, verb, flush=True)
                    if verb == 'APPEND':
                        # Nothing is stored, so a saved draft is refused, never acknowledged.
                        send(tag + ' NO [CANNOT] this mailbox stores nothing')
                        continue
                    if verb == 'CAPABILITY':
                        send('* CAPABILITY IMAP4rev1 AUTH=PLAIN STARTTLS')
                    if verb == 'AUTHENTICATE' and len(parts) == 3:
                        send('+')
                        self.rfile.readline(4096)
                    if verb in ('LIST', 'LSUB'):
                        send('* LIST (\\HasNoChildren) "/" "INBOX"')
                    if verb in ('SELECT', 'EXAMINE'):
                        for line in ('* FLAGS (\\Seen \\Answered \\Deleted \\Draft \\Flagged)', '* 0 EXISTS', '* 0 RECENT',
                                     '* OK [UIDVALIDITY 1]', '* OK [UIDNEXT 1]'):
                            send(line)
                    if verb == 'STATUS':
                        send('* STATUS "INBOX" (MESSAGES 0 UNSEEN 0 UIDNEXT 1 UIDVALIDITY 1)')
                    if verb == 'LOGOUT':
                        send('* BYE')
                    send(tag + ' OK Completed')
                    if verb == 'STARTTLS':
                        handshake()
                    if verb == 'LOGOUT':
                        break
                else:
                    verb = parts[0].upper()
                    print(port, verb, flush=True)
                    if verb in ('EHLO', 'HELO'):
                        for line in ('250-localhost', '250-STARTTLS', '250 AUTH PLAIN LOGIN'):
                            send(line)
                    elif verb == 'STARTTLS':
                        send('220 Ready')
                        handshake()
                    elif verb == 'AUTH':
                        if len(parts) == 2:
                            send('334 ')
                            self.rfile.readline(4096)
                            if parts[1].upper() == 'LOGIN':
                                send('334 UGFzc3dvcmQ6')
                                self.rfile.readline(4096)
                        send('235 Authentication accepted')
                    elif verb in ('MAIL', 'RCPT', 'DATA'):
                        send('554 Delivery disabled')
                    elif verb == 'QUIT':
                        send('221 Bye')
                        break
                    else:
                        send('250 OK')
    return Handler


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--dir', required=True, help='where the certificate, its key and nothing else are written')
    p.add_argument('--test-ports', help='IMAPS,SMTPS: two unprivileged ports, certificate not trusted (the suite)')
    a = p.parse_args()
    if not os.path.isdir(a.dir) or not os.access(a.dir, os.W_OK):
        refuse(2, '--dir %s is not a folder this user can write' % a.dir)
    if a.test_ports:
        try:
            imaps, smtps = (int(x) for x in a.test_ports.split(','))
        except ValueError:
            refuse(2, '--test-ports takes two port numbers, IMAPS,SMTPS')
        if min(imaps, smtps) < 1024 or max(imaps, smtps) > 65535:
            refuse(2, '--test-ports must be unprivileged ports (1024-65535)')
        imap_ports, tls_ports, ports = (imaps,), (imaps, smtps), (imaps, smtps)
    else:
        if not in_vm():
            refuse(2, 'not a virtual machine: this trusts a certificate in the System keychain and serves mail '
                      'ports, which is done only in a test guest')
        imap_ports, tls_ports, ports = IMAP_PORTS, TLS_FROM_START, IMAP_PORTS + SMTP_PORTS
    cert, key = make_cert(a.dir)
    if not a.test_ports:
        trust(cert)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    handler = handler_for(tls, imap_ports, tls_ports)
    for port in ports:
        try:
            server = Server(('127.0.0.1', port), handler)
        except OSError as error:
            refuse(1, 'port %d could not be bound: %s' % (port, error))
        threading.Thread(target=server.serve_forever, daemon=True).start()
    print('mail-loopback: serving on 127.0.0.1 ports ' + ','.join(str(x) for x in ports), flush=True)
    threading.Event().wait()


if __name__ == '__main__':
    main()
