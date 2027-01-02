#!/usr/bin/python3
"""usage-warning-claude.py - in the guest: the real `claude`, with a five-hour limit near its end while a file says so.

Pushed into the guest and named as RICHOS_CLAUDE_BIN by richplace-walk.py. Every call goes on to the real Claude Code
unchanged. Only RichOS's usage reader (quota/probe.rs: a control-only child without tools, settings or a session) is
passed through line by line, and while WARNING exists its get_usage answer gets the five-hour window written there:

  echo '{"used": 95, "minutes": 150}' > /Users/admin/usage-warning.json     # machine-path-exempt: isolated test VM path

95 percent used, fresh again in 150 minutes. Without the file the answer is Claude Code's own.
"""
import json
import os
import subprocess
import sys
import time

REAL = '/Users/admin/.local/bin/claude'  # machine-path-exempt: isolated test VM path
WARNING = '/Users/admin/usage-warning.json'  # machine-path-exempt: isolated test VM path


def reader(args):
    """Is this RichOS's usage reader, the one child that has neither tools nor a session of its own?"""
    return '--no-session-persistence' in args and '--tools' in args and args[args.index('--tools') + 1] == '' \
        and '--input-format=stream-json' in args and not any(a.startswith('--model') for a in args)


def warned(line, warning, now):
    """LINE of the reader's answer with the five-hour window of WARNING in it; any other line as it is."""
    try:
        row = json.loads(line)
        limits = row['response']['response']['rate_limits']
    except (ValueError, KeyError, TypeError):
        return line
    if not warning or not isinstance(limits, dict):
        return line
    at = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(now + 60 * warning['minutes']))
    limits['five_hour'] = {'utilization': warning['used'], 'resets_at': at}
    return (json.dumps(row) + '\n').encode()


def read_warning():
    """The warning on disk, None without one."""
    try:
        with open(WARNING) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def main(args):
    if not reader(args):
        os.execv(REAL, [REAL, *args])
    child = subprocess.Popen([REAL, *args], stdout=subprocess.PIPE)
    for line in child.stdout:
        began = os.path.getmtime(WARNING) if os.path.exists(WARNING) else 0
        sys.stdout.buffer.write(warned(line, read_warning(), began))
        sys.stdout.buffer.flush()
    return child.wait()


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
