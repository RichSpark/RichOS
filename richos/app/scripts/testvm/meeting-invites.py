#!/usr/bin/env python3
"""Synthetic calendar revisions for an owned, empty run-walk.py guest.

Run this beside a signed guest walk, with its VM name. Seed two same-title
occurrences, a copy, a canceled event and an event already underway. In the
company chat ask Rich to check before the West Supply review. Only future
active occurrences should be selectable. Verify the time and people, choose
the first one and confirm. Use move, cancel or change-person before it is due.
Inspect the selection with status. Repeat from a fresh guest for each case.

The empty client descriptor makes the stored calendar discoverable. There is
no provider grant. Even an unchanged event must fail closed when due. This
fixture cannot prove a successful provider recheck or delivery of a finding.
"""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shlex

from relaunch import guest


def event(account, key, uid, start, fetched, revision, *, canceled=False, person='dana@example.test'):
    stamp = datetime.fromtimestamp(start / 1000, timezone.utc).isoformat()
    return {
        'vendor': 'google', 'source': 'calendar', 'kind': 'event',
        'sourceItemId': f'google:calendar:{account}:{key}',
        'identityKey': f'google:calendar:{account}:{uid}|{stamp}',
        'provenance': {'fetchedAt': fetched, 'vendorEtag': str(revision)},
        'actors': {'author': {'email': 'organizer@example.test'}, 'attendees': [{'email': person}]},
        'temporal': {'occurredAt': start, 'validUntil': start + 1800000},
        'content': {'title': 'West Supply review', 'structured': {
            'start': {'dateTime': stamp}, 'cancelled': canceled,
        }},
    }


def run(vm, action, seconds=900):
    root = Path(os.environ.get('TESTVM_ROOT', Path.home() / '.richos-testvm'))
    payload = (root / 'run' / vm / 'payload').read_text().strip()
    if not payload.startswith('/Users/') or '/testvm/' not in payload:
        raise ValueError('Expected the recorded test guest payload')
    home = payload + '/home'
    zone = home + '/RichOS/corpus/ceo/evidence/unfiled/workspace'
    q = shlex.quote
    if action == 'status':
        return json.loads(guest(vm, 'cat ' + q(home + '/Library/Application Support/com.richos.app/meeting-checks.json')))
    now = int(guest(vm, 'date +%s')) * 1000
    client = zone + '/_oauth_client.json'

    def put(path, text):
        # Never replace an existing configuration or a stored revision.
        guest(vm, 'set -eC; mkdir -p ' + q(str(Path(path).parent)) + '; printf %s ' + q(text) + ' > ' + q(path))

    def path(key, revision):
        return f'{zone}/google/calendar/fixture-{key}/{revision}/item.json'

    if action == 'seed':
        put(client, '{}')
        start = now + seconds * 1000
        items = [
            event('one', 'first', 'west', start, now, 1),
            event('two', 'copy', 'west', start, now, 1),
            event('one', 'later', 'west', start + 86400000, now, 1),
            event('one', 'canceled', 'canceled', start, now, 1, canceled=True),
            event('one', 'started', 'started', now - 60000, now, 1),
        ]
    else:
        original = json.loads(guest(vm, 'cat ' + q(path('first', 1))))
        start = original['temporal']['occurredAt']
        items = [event('one', 'first', 'west', start + (3600000 if action == 'move' else 0),
                       max(now, original['provenance']['fetchedAt'] + 1), 2, canceled=action == 'cancel',
                       person='another@example.test' if action == 'change-person' else 'dana@example.test')]
    for item in items:
        put(path(item['sourceItemId'].split(':')[-1], item['provenance']['vendorEtag']), json.dumps(item))
    return items


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('vm')
    parser.add_argument('action', choices=['seed', 'move', 'cancel', 'change-person', 'status'])
    parser.add_argument('--seconds', type=int, default=900, help='time from seed to the first occurrence')
    args = parser.parse_args()
    print(json.dumps(run(args.vm, args.action, args.seconds), indent=2))
