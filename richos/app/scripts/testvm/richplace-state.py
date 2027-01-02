#!/usr/bin/python3
"""richplace-state.py - in the guest: what RichPlace's projects hold now, from their own records. One JSON object.

  python3 richplace-state.py '<HOME>/Library/Application Support/com.richos.app'

  projects   each `place-*` folder, the oldest first: where it came from, Stan's checkpoint, every drawing, image and
             join begun in it with its outcome, and its files (name, size, time)
  cards      the files shown in the chats (rich-files/files.jsonl)
  jobs       the assignments with their state and RichOS's own line about them
  sessions   the Claude sessions that run now, by the teammate each one is
"""
import glob
import json
import os
import re
import subprocess
import sys


def read(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def project(folder):
    attempts = [read(p) for p in glob.glob(folder + '/.richplace/attempts/*.json')]
    files = []
    for root, names, found in os.walk(folder):
        names[:] = [n for n in names if not n.startswith('.') and n != 'node_modules']
        for name in found:
            if not name.startswith('.'):
                info = os.stat(os.path.join(root, name))
                files.append([os.path.relpath(os.path.join(root, name), folder), info.st_size, round(info.st_mtime * 1000)])
    return {'folder': folder, 'made_ms': round(os.stat(folder).st_birthtime * 1000), 'origin': (read(folder + '/.richplace/origin.json') or {}).get('source'),
            'checkpoint': read(folder + '/.richplace/checkpoint.json'),
            'attempts': sorted((a for a in attempts if a), key=lambda a: a['at_ms']), 'files': sorted(files)}


def main(data):
    state = data + '/engine-state'
    projects = sorted((project(p) for p in glob.glob(state + '/work-receipts/*/place-*') if os.path.isdir(p)), key=lambda p: p['made_ms'])
    try:
        with open(state + '/rich-files/files.jsonl') as f:
            cards = [{**c, 'thread_id': c.get('threadId')} for c in (json.loads(line) for line in f if line.strip())]
    except OSError:
        cards = []
    jobs = [j for j in (read(p) for p in glob.glob(state + '/assignments/*/*.json')) if isinstance(j, dict) and 'state' in j]
    said = subprocess.run(['ps', '-axww', '-o', 'pid=,etime=,command='], capture_output=True, text=True).stdout
    sessions = [' '.join((*line.split()[:2], m.group(1))) for line in said.splitlines() for m in [re.search(r'--agent (?:\S+:)?(\S+)', line)] if m and 'claude' in line]
    print(json.dumps({'projects': projects, 'cards': cards, 'sessions': sessions,
                      'jobs': [{k: j.get(k) for k in ('id', 'obligation_id', 'title', 'state', 'detail', 'updated_at_ms', 'user_stop_requested_at_ms')} for j in jobs]}))


if __name__ == '__main__':
    main(sys.argv[1])
