"""Acceptance checks shared by the signed-guest walks. No UI or VM calls here."""
import datetime
import json
import re
import shlex
from pathlib import Path


def first_prompt(rows, receipts, company, since):
    """A single receipt must open a new chat in the named company."""
    if len(receipts) != 1:
        return False
    home, chat, turn = receipts[0]
    if home != company or not chat or not turn:
        return False
    creation = [r for r in rows if r.get('event') == 'ThreadCreated' and r.get('thread_id') == chat]
    prompts = [r for r in rows if r.get('event') == 'PromptReceived' and r.get('thread_id') == chat]
    return bool(len(creation) == 1 and prompts and creation[0].get('entity_id') == company
                and since <= creation[0].get('at', -1) <= prompts[0]['at']
                and prompts[0]['turn_id'] == turn and prompts[0].get('entity_id', company) == company)


def inside(box, area):
    return all(area[k] <= box[k] and box[k] + box[size] <= area[k] + area[size]
               and box[size] > 0 for k, size in [('x', 'w'), ('y', 'h')])


def overlapping(rows, question, followup):
    """The follow-up must arrive after work starts and before the first answer ends."""
    def times(kind, turn):
        return [r['at'] for r in rows if r.get('event') == kind and r.get('turn_id') == turn]
    starts = times('TurnStarted', question)
    ends = times('TurnCompleted', question)
    sends = times('PromptReceived', followup)
    return bool(starts and len(ends) == len(sends) == 1 and min(starts) < sends[0] < ends[0])


def date_command(command):
    """Only a standalone date query. Never run a recorded command."""
    try:
        words = shlex.split(command)
    except ValueError:
        return False
    if not words or words[0] not in ('date', '/bin/date'):
        return False
    args = words[1:]
    if args[:1] == ['-u']:
        args = args[1:]
    return not args or (len(args) == 1 and args[0] in ('+%Y', '+%F', '+%Y-%m-%d'))


def date_receipt(rows, turn, projects):
    """Require a foreground Bash date call and its successful result within this turn."""
    events = [r for r in rows if r.get('turn_id') == turn]
    prompts = [r for r in events if r['event'] == 'PromptReceived']
    ends = [r['at'] for r in events if r['event'] == 'TurnCompleted']
    sessions = {r['session_id'] for r in events if r['event'] == 'TurnStarted' and r.get('session_id')}
    if len(prompts) != 1 or len(ends) != 1 or len(sessions) != 1:
        return None
    session = sessions.pop()
    files = [p for p in Path(projects).glob('*/*.jsonl') if p.stem == session]
    if len(files) != 1:
        return None
    calls, ours = set(), False
    for line in files[0].read_text().splitlines():
        row = json.loads(line)
        role = row.get('type')
        if role not in ('user', 'assistant') or not row.get('timestamp') or row.get('isSidechain'):
            continue
        at = int(datetime.datetime.fromisoformat(row['timestamp'].replace('Z', '+00:00')).timestamp() * 1000)
        if not prompts[0]['at'] <= at <= ends[0]:
            continue
        parts = row.get('message', {}).get('content', [])
        if isinstance(parts, str):
            parts = [{'type': 'text', 'text': parts}]
        for part in parts:
            kind = part.get('type')
            if role == 'user' and kind == 'text':
                calls.clear()
                ours = part.get('text') == prompts[0]['text']
            if not ours:
                continue
            if role == 'assistant' and kind == 'tool_use' and part.get('name') == 'Bash':
                args = part.get('input', {})
                if date_command(args.get('command') or '') and not args.get('run_in_background') and part.get('id'):
                    calls.add(part['id'])
            if role == 'user' and kind == 'tool_result' and part.get('tool_use_id') in calls:
                output = str(part.get('content') or '').strip()
                # Some native records omit is_error on success. The walk asks for the year.
                success = part.get('is_error') is False or (
                    'is_error' not in part and re.search(r'\b[12]\d{3}\b', output)
                    and not re.search(r'error|failed|denied|exit code', output, re.I))
                if success and output:
                    return {'turn': turn, 'session': session, 'tool': part['tool_use_id'], 'result_ms': at}
                calls.remove(part['tool_use_id'])
    return None
