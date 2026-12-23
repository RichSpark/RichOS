#!/usr/bin/env python3
"""prompt-cache.py - what every answer read from the prompt cache and what it wrote again.

  prompt-cache.py ROOT [--says TEXT] [--least PERCENT] [--json]

ROOT is a Claude Code `projects` folder, one project folder inside it, or one session's .jsonl (a
walk keeps the guest's `~/.claude/projects` as `native-projects`). Helpers' files (`subagents/`) are
left out: this is about a person's own conversation. One line per model request, oldest first in each
conversation, from Claude's own record:

  HH:MM:SS  +gap  read  written  new  read%  instructions  the words that began the turn

  +gap          seconds since that conversation's previous request (a cache entry expires; the time
                Claude asked for is printed beside it, 5m or 1h)
  read          cache_read_input_tokens
  written       cache_creation_input_tokens
  new           input_tokens, neither read nor written
  read%         read / (read + written + new)
  instructions  the first 8 characters of the digest of the system prompt that request really sent,
                its length in characters, and with --says whether it contains TEXT (any case)

THE VERDICT. The first request of a conversation has nothing to read, and one whose instructions
differ from the request before it (an update) must write them once: both are marked and not judged.
Every other request must read at least --least percent (default 50) of its prompt from the cache.
A long first tool result can lower one request; an answer that writes everything again reads 0.

Exit 0 when every judged request did, 1 when one did not (it is named), 2 when ROOT is missing, holds
no request, or none could be judged. The system prompt is never printed. Added with the walk of
nightly 171, whose app resumes a conversation with `--system-prompt-snapshot off`.
"""
import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import sys

SIDES = ('cache_read_input_tokens', 'cache_creation_input_tokens', 'input_tokens')


def text_of(content):
    """The words of a message's content, system reminders left out."""
    parts = [content] if isinstance(content, str) else [
        p.get('text', '') for p in content or [] if isinstance(p, dict) and p.get('type') == 'text']
    return ' '.join(' '.join(p for p in parts if not p.lstrip().startswith('<system-reminder>')).split())


def system_text(row):
    """The system prompt an `api-request-shape` or `prompt_snapshot` row holds, or None."""
    if row.get('type') == 'api-request-shape':
        parts = (row.get('shape') or {}).get('system')
    elif (row.get('attachment') or {}).get('type') == 'prompt_snapshot':
        parts = row['attachment'].get('systemPrompt')
    else:
        return None
    if isinstance(parts, str):
        return parts
    return '\n'.join(p if isinstance(p, str) else p.get('text', '') for p in parts or [])


def requests_in(file, says=None):
    """Every model request of one conversation file, in the order they were sent."""
    rows, words, snapshot, shapes, refs, times = {}, '', None, {}, {}, {}
    for line in file.read_text().splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue  # Claude is still writing it
        system = system_text(row)
        if system is not None:
            snapshot = system
            if row.get('shapeHash'):
                shapes[row['shapeHash']] = system
        if row.get('type') == 'api-request':
            refs[row.get('id')] = row.get('shapeHash')
            times[row.get('id')] = row.get('timestamp')
        if row.get('type') == 'user' and not row.get('isMeta'):
            words = text_of((row.get('message') or {}).get('content')) or words
        message = row.get('message') or {}
        usage = message.get('usage')
        if row.get('type') != 'assistant' or not usage or message.get('model') == '<synthetic>':
            continue
        shape = refs.get(row.get('requestRef'))
        sent = shapes.get(shape) if shape else snapshot  # a shape the record lacks stays unknown
        known = rows.get(message.get('id'))
        if known:  # a streamed message repeats itself; its last row has the final figures
            known.update({side: int(usage.get(side) or 0) for side in SIDES})
            continue
        rows[message.get('id')] = {
            'conversation': file.stem[:8], 'at': times.get(row.get('requestRef')) or row['timestamp'], 'words': words, 'kept_for': row.get('promptCacheRequested'),
            **{side: int(usage.get(side) or 0) for side in SIDES},
            'instructions': hashlib.sha256(sent.encode()).hexdigest()[:8] if sent else None,
            'characters': len(sent) if sent else None, 'says': says.lower() in sent.lower() if says and sent else None}
    return list(rows.values())


def judge(rows, least):
    """Marks each request of one conversation: `read_percent`, `gap` and `judged` as None (nothing to
    judge, with `why`) or whether it read enough."""
    before = None
    for row in rows:
        whole = sum(row[side] for side in SIDES)
        row['read_percent'] = round(100 * row[SIDES[0]] / whole, 1) if whole else 0.0
        at = datetime.fromisoformat(row['at'].replace('Z', '+00:00')).timestamp()
        row['gap'] = None if before is None else round(at - before['stamp'], 1)
        if before is None:
            row['judged'], row['why'] = None, 'the first request'
        elif row['instructions'] != before['instructions']:
            row['judged'], row['why'] = None, 'new instructions'
        else:
            row['judged'], row['why'] = row['read_percent'] >= least, None
        before = {'stamp': at, 'instructions': row['instructions']}
    return rows


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('root', type=Path)
    p.add_argument('--says', help='also say whether the instructions sent contain this text')
    p.add_argument('--least', type=float, default=50, help='percent of its prompt a judged request must read from the cache')
    p.add_argument('--json', action='store_true')
    a = p.parse_args()
    files = [a.root] if a.root.is_file() else sorted(
        f for f in a.root.rglob('*.jsonl') if 'subagents' not in f.parts) if a.root.is_dir() else []
    talks = [rows for rows in (judge(requests_in(f, a.says), a.least) for f in files) if rows]
    if not talks:
        print('prompt-cache: %s holds no model request of a conversation' % a.root, file=sys.stderr)
        return 2
    talks.sort(key=lambda rows: rows[0]['at'])
    rows = [row for talk in talks for row in talk]
    if a.json:
        print(json.dumps(rows, indent=1))
    else:
        for talk in talks:
            print('conversation %s' % talk[0]['conversation'])
            for r in talk:
                sent = '%s %s%s' % (r['instructions'], r['characters'], '' if r['says'] is None else
                                    ' says it' if r['says'] else ' DOES NOT SAY IT') if r['instructions'] else 'instructions not recorded'
                print('  %s  %-7s (%s)  read %-7d written %-7d new %-6d %5.1f%%  %s  %s%s' % (
                    r['at'][11:19], '' if r['gap'] is None else '+%g' % r['gap'], r['kept_for'] or '?', *[r[s] for s in SIDES],
                    r['read_percent'], sent, r['words'][:60], '' if r['why'] is None else '  [%s]' % r['why']))
    judged = [r for r in rows if r['judged'] is not None]
    if not judged:
        print('prompt-cache: no request could be judged', file=sys.stderr)
        return 2
    short = [r for r in judged if not r['judged']]
    print('%d of %d judged requests read at least %g%% of their prompt from the cache%s' % (
        len(judged) - len(short), len(judged), a.least,
        '; not: ' + ', '.join('%s %s (%g%%)' % (r['conversation'], r['at'][11:19], r['read_percent']) for r in short) if short else ''),
        file=sys.stderr if a.json else sys.stdout)
    return 1 if short else 0


if __name__ == '__main__':
    sys.exit(main())
