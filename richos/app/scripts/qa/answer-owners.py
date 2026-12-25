#!/usr/bin/env python3
"""answer-owners.py - who took each message, who answered it and how often, from a walk's own records.

  answer-owners.py OUT_DIR [--json] [--sums] [--model opus]

OUT_DIR is a walk's --out: it holds ledger.jsonl (the app's conversation-ledger.jsonl) and
native-projects/ (Claude Code's own records). For every conversation, in order:

  - each message the user sent, and what the routing step decided about it before Rich's turn: the
    `execution_routing` record the app put into that very turn (owner, classifier, handoff_saved)
  - each answer the user saw: seconds after the last message he sent, whether it answers his message ("own
    turn") or follows a report (its sender, as "stu"), the model that wrote it and the tools Rich
    called in that turn

Sums ("What is 14 plus 14?") are judged, because their answer is known: how many of the answers in
the conversation carry the number. `--sums` prints only those counts and the ones that are not
answered exactly once; exit 1 when there is one. Anything else is for a reader to judge: an
acknowledgment, a progress report and a second answer look alike to a program.

A message without a routing record is said to have "none on record", never guessed. Exit 2 when the
records are missing, unreadable or hold no message. Added with the nightly 179 walk.
"""
import argparse
import json
from pathlib import Path
import re
import sys

ROUTING = re.compile(r'\{[^{}]*"execution_routing"[^{}]*\}')
SUM = re.compile(r'\bWhat is (\d+) plus (\d+)\?', re.I)
PAUSE_MS = 1500
CLOSED = {'TurnCompleted', 'TurnInterrupted', 'TurnStopped', 'TurnFailed'}


def lines(path):
    for raw in Path(path).read_text(errors='replace').splitlines():
        try:
            row = json.loads(raw)
        except ValueError:
            continue
        if isinstance(row, dict):
            yield row


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for v in value.values():
            yield from strings(v)
    elif isinstance(value, list):
        for v in value:
            yield from strings(v)


def native(folder):
    """{turn: routing record} and {session: [(ms, model, [tool names])]} from Claude's own records."""
    from datetime import datetime
    routing, sessions = {}, {}
    for path in Path(folder).rglob('*.jsonl'):
        if path.parent.name == 'subagents':
            continue
        for row in lines(path):
            for text in strings(row.get('attachment') or (row.get('message') if row.get('type') == 'user' else None)):
                for found in ROUTING.findall(text):
                    try:
                        record = json.loads(found)
                    except ValueError:
                        continue
                    routing.setdefault(str(record.get('instruction_ledger_ref')).rsplit(':', 1)[-1], record)
            message = row.get('message')
            if row.get('type') == 'assistant' and isinstance(message, dict) and message.get('model') != '<synthetic>':
                at = datetime.fromisoformat(row['timestamp'].replace('Z', '+00:00')).timestamp() * 1000
                content = message.get('content')
                tools = [b['name'] for b in content if isinstance(b, dict) and b.get('type') == 'tool_use'] if isinstance(content, list) else []
                sessions.setdefault(path.stem, []).append((at, message.get('model'), tools))
    return routing, sessions


def conversations(rows, routing, sessions):
    """[{thread, title, items}]: items are the messages and answers of one conversation in order."""
    turns, titles, order, replaced = {}, {}, [], {}
    for r in rows:
        tid, event = r.get('turn_id'), r.get('event')
        if event == 'ThreadCreated':
            titles[r['thread_id']] = r.get('title')
        elif event == 'PromptReceived':
            order.append(tid)
            turns[tid] = {'prompt': r, 'text': [], 'first': None, 'last': None, 'end': None, 'state': 'open', 'session': None}
        elif event == 'TurnReplayed':
            replaced[r.get('by_turn_id')] = tid
        tid = tid if tid in turns else replaced.get(tid)
        while tid in replaced and tid not in turns:
            tid = replaced[tid]
        t = turns.get(tid)
        if not t:
            continue
        if event == 'TurnStarted':
            t['session'] = r.get('session_id')
        elif event == 'AssistantDelta':
            if t['last'] and r['at'] - t['last'] > PAUSE_MS:
                t['text'].append('\n\n')  # he went on after a pause, as after a command: a paragraph of its own on screen
            t['text'].append(str(r.get('text') or ''))
            t['first'], t['last'] = t['first'] or r['at'], r['at']
        elif event in CLOSED:
            t['state'], t['end'] = event[4:].lower(), r.get('at')
    out, by_thread, asked, last_session = [], {}, {}, {}
    for tid in order:
        t = turns[tid]
        p, thread = t['prompt'], t['prompt'].get('thread_id')
        if thread not in by_thread:
            by_thread[thread] = {'thread': thread, 'title': titles.get(thread), 'items': []}
            out.append(by_thread[thread])
        items, typed = by_thread[thread]['items'], p.get('source') in ('text', 'jam', 'user')
        if typed:
            asked[thread] = p['at']
            route = routing.get(tid)
            items.append({'message': p.get('text'), 'at_ms': p['at'], 'turn': tid,
                          'routing': {k: route.get(k) for k in ('owner', 'classifier', 'handoff_saved')} if route else None})
        # A message added while he works on the one before is answered in that one's session.
        t['session'] = t['session'] or last_session.get(thread)
        last_session[thread] = t['session']
        window = [m for m in sessions.get(t['session'], ()) if p['at'] <= m[0] <= (t['end'] or p['at'])]
        text = ''.join(t['text']).strip()
        if not text and t['state'] == 'completed':
            continue  # a turn that ended without a word: the user saw nothing
        items.append({'answer': text, 'state': t['state'], 'turn': tid, 'session': t['session'], 'at_ms': t['first'] or t['end'],
                      'from': 'own turn' if typed else p.get('channel') or p.get('source'), 'report': None if typed else p.get('text'),
                      'seconds': round(((t['first'] or t['end'] or p['at']) - asked.get(thread, p['at'])) / 1000, 1),
                      'models': sorted({m for _, m, _ in window if m}), 'tools': [n for _, _, names in window for n in names]})
    return out


def numbers(text, right):
    """How many short paragraphs of TEXT carry the number RIGHT."""
    return sum(len(part) < 120 and re.search(r'(?<![\d.,])%s(?![\d]|[.,]\d)' % right, part) is not None for part in text.split('\n\n'))


def sums(found):
    """[(question, right number, how often the user read its answer, owner)] for each sum asked. An
    answer belongs to the question whose turn it came in; one that was added while Rich worked and has
    no words of its own takes the next own turn's. An answer to a report belongs to the sum when the report
    names it ("26 plus 26", "26 + 26") or the answer is nothing but the number; of two equal
    questions the later one before the report. So a freight price of 52 dollars is no answer to a sum."""
    out = []
    for c in found:
        asked, items = [], c['items']
        for n, item in enumerate(items):
            if 'message' in item:
                hit = SUM.search(item['message'] or '')
                if not hit:
                    continue
                own = next((i for i in items[n + 1:] if 'answer' in i and i['from'] == 'own turn' and i['answer']), None)
                right = str(int(hit[1]) + int(hit[2]))
                asked.append({'message': item['message'], 'pair': hit.groups(), 'right': right, 'times': numbers(own['answer'], right) if own else 0,
                              'owner': (item['routing'] or {}).get('owner') or 'none on record'})
            elif item['from'] != 'own turn':
                for q in reversed(asked):
                    named = re.search(r'(?<!\d)%s\s*(?:plus|\+)\s*%s(?!\d)' % q['pair'], item['report'] or '')
                    if numbers(item['answer'], q['right']) and (named or item['answer'].strip(' .*') == q['right']):
                        q['times'] += numbers(item['answer'], q['right'])
                        break
        out += [(q['message'], q['right'], q['times'], q['owner']) for q in asked]
    return out


def other_models(found, model):
    """The answers the user read that MODEL did not write, or that no record names a model for."""
    return ['"%s" (%s)' % (i['answer'][:60], ', '.join(i['models']) or 'no model on record') for c in found for i in c['items']
            if i.get('answer') and (not i['models'] or any(model not in m.split('-') for m in i['models']))]


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('out', type=Path)
    p.add_argument('--json', action='store_true')
    p.add_argument('--sums', action='store_true')
    p.add_argument('--model', help='exit 1 unless this model (opus, fable) wrote every answer the user read')
    a = p.parse_args(argv)
    ledger, folder = a.out / 'ledger.jsonl', a.out / 'native-projects'
    if not ledger.is_file() or not folder.is_dir():
        print('answer-owners: %s holds no ledger.jsonl with native-projects/' % a.out, file=sys.stderr)
        return 2
    found = conversations(list(lines(ledger)), *native(folder))
    if not any('message' in i for c in found for i in c['items']):
        print('answer-owners: no message is on record', file=sys.stderr)
        return 2
    if a.model:
        wrong = other_models(found, a.model)
        print('answers by another model than %s: %d' % (a.model, len(wrong)))
        for w in wrong:
            print('NOT %s: %s' % (a.model.upper(), w))
        return 1 if wrong else 0
    counted = sums(found)
    if a.json:
        print(json.dumps(found, indent=1))
    elif not a.sums:
        for c in found:
            print('== %s' % (c['title'] or c['thread']))
            for i in c['items']:
                if 'message' in i:
                    r = i['routing']
                    print('> %s\n  routing: %s' % (i['message'], 'owner %s, classifier %s, handoff saved %s' % (
                        r['owner'], r['classifier'], r['handoff_saved']) if r else 'none on record'))
                else:
                    print('< [%s s, %s, %s, %s%s] %s' % (i['seconds'], i['from'], i['state'], '+'.join(i['models']) or 'no model on record',
                                                         '; ' + ', '.join(i['tools']) if i['tools'] else '', i['answer']))
    if counted and not a.json:
        wrong = [c for c in counted if c[2] != 1]
        print('sums: %d, answered exactly once: %d, sent to Stu before Rich\'s turn: %d, no routing on record: %d' % (
            len(counted), len(counted) - len(wrong), sum(c[3] == 'stu' for c in counted), sum(c[3].startswith('none') for c in counted)))
        for c in wrong:
            print('NOT ONCE: "%s" answered with %s %d times, routing owner %s' % c)
        return 1 if wrong and a.sums else 0
    if a.sums and not counted:
        print('answer-owners: no sum was asked', file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
