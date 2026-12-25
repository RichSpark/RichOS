#!/usr/bin/env python3
"""answer-owners.py on a small made-up record: a sum answered twice after a handoff before Rich's turn
is found, one answered once is not, a report's own words are no answer, a retried answer belongs to
its message, and missing records are refused."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
TOOL = Path(__file__).with_name('answer-owners.py')
spec = importlib.util.spec_from_file_location('answer_owners', TOOL)
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


BASE = 1798168711000


def turn(tid, thread, at, text, reply, source='text', session=None, **more):
    at += BASE
    return [{'event': 'PromptReceived', 'turn_id': tid, 'thread_id': thread, 'text': text, 'source': source, 'at': at, **more},
            {'event': 'TurnStarted', 'turn_id': tid, 'session_id': session or 's-' + thread, 'at': at + 10},
            *([{'event': 'AssistantDelta', 'turn_id': tid, 'text': reply, 'at': at + 2000}] if reply else []),
            {'event': 'TurnCompleted', 'turn_id': tid, 'at': at + 3000}]


def run(rows, routes, *args):
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp)
        (out / 'ledger.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in rows))
        (out / 'native-projects').mkdir()
        native = [{'type': 'attachment', 'attachment': {'content': ['before ' + json.dumps(
            {'event': 'execution_routing', 'owner': o, 'classifier': o, 'handoff_saved': o == 'stu', 'instruction_ledger_ref': 'ledger:t:' + tid}) + ' after']}}
            for tid, o in routes.items()]
        native.append({'type': 'assistant', 'timestamp': '2026-12-25T03:18:33.000Z',
                       'message': {'model': 'claude-opus-5-6', 'content': [{'type': 'tool_use', 'name': 'link-reply'}]}})
        (out / 'native-projects' / 's-one.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in native))
        r = subprocess.run([sys.executable, '-B', str(TOOL), tmp, *args], capture_output=True, text=True)
        return r.returncode, r.stdout, r.stderr


ASK = 'What is 26 plus 26? Just the number.'
twice = turn('a', 'one', 0, ASK, '52') + turn('b', 'one', 8000, '{"from":"stu","text":"The answer is 52."}', '52', 'agent', channel='stu')
once = turn('c', 'two', 20000, 'What is 5 plus 5?', '10.')
code, said, err = run(twice + once, {'a': 'stu', 'c': 'rich'}, '--sums')
check('the sum answered twice is found with its owner, the other one passes', code == 1 and 'sums: 2, answered exactly once: 1' in said
      and 'answered with 52 2 times, routing owner stu' in said and said.count('NOT ONCE') == 1, (code, said, err))
code, said, err = run(once, {}, '--sums')
check('one answer passes; a message without a routing record is counted as such', code == 0 and 'no routing on record: 1' in said, (code, said, err))
code, said, err = run(turn('c', 'two', 0, 'What is 5 plus 5?', 'I\'ll check.') + turn('d', 'two', 9000, '{"text":"10"}', '', 'agent', channel='stu'), {'c': 'stu'}, '--sums')
check('a number only in a report the user never saw is no answer', code == 1 and 'answered with 10 0 times' in said, (code, said, err))
code, said, err = run(twice, {'a': 'stu'}, '--json')
items = json.loads(said)[0]['items']
check('model, tools, seconds and the report belong to the turn they came in', code == 0 and items[1]['models'] == ['claude-opus-5-6']
      and items[1]['tools'] == ['link-reply'] and items[1]['seconds'] == 2.0 and items[2]['from'] == 'stu' and items[2]['seconds'] == 10.0
      and items[2]['tools'] == [] and '52' in items[2]['report'], items)
retried = turn('a', 'one', 0, ASK, '')[:2] + [{'event': 'TurnReplayed', 'turn_id': 'a', 'by_turn_id': 'z', 'at': BASE + 2500},
                                              {'event': 'AssistantDelta', 'turn_id': 'z', 'text': '52', 'at': BASE + 4000},
                                              {'event': 'TurnCompleted', 'turn_id': 'z', 'at': BASE + 5000}]
code, said, err = run(retried, {'a': 'rich'}, '--sums')
check('an answer carried on by a retry is its message\'s answer', code == 0, (code, said, err))
added = turn('a', 'one', 0, 'Compare the carriers.', '', session='s-one') + [
    {'event': 'PromptReceived', 'turn_id': 'q', 'thread_id': 'one', 'text': ASK, 'source': 'text', 'at': BASE + 500},
    {'event': 'TurnStarted', 'turn_id': 'q', 'session_id': '', 'at': BASE + 510}, {'event': 'AssistantDelta', 'turn_id': 'q', 'text': '52', 'at': BASE + 1000},
    {'event': 'AssistantDelta', 'turn_id': 'q', 'text': 'I would use the second carrier: 52 pallets fit.' + ' It is cheaper.' * 9, 'at': BASE + 9000},
    {'event': 'TurnCompleted', 'turn_id': 'q', 'at': BASE + 9100}]
code, said, err = run(added, {'a': 'rich', 'q': 'rich'}, '--sums')
check('a sum answered in the middle of a longer answer counts once', code == 0, (code, said, err))
code, said, err = run(added, {}, '--json')
check('a message added while he works is answered in that session', json.loads(said)[0]['items'][-1]['session'] == 's-one', said)
own = lambda text: {'answer': text, 'from': 'own turn'}  # noqa: E731
report = lambda text, answer: {'answer': answer, 'from': 'stu', 'report': text}  # noqa: E731
ask = {'message': ASK, 'routing': None}
times = lambda *items: [q[2] for q in tool.sums([{'items': list(items)}])]  # noqa: E731
check('152 and 52.5 are not 52', times(ask, own('152')) == [0] and times(ask, own('52.5')) == [0] and times(ask, own('That is 52.')) == [1])
check('a price of 52 dollars in another job\'s result is no second answer', times(ask, own('52'), report('Freight is ready.', 'Take Northgate at $52.')) == [1])
check('the same sum asked twice is answered once each', times(ask, own('52'), ask, own('52')) == [1, 1])
check('a result that names the sum, or is only the number, is its second answer', times(ask, own('52'), report('26 + 26 is 52', 'It is 52.')) == [2]
      and times(ask, own('52'), report('done', '**52**')) == [2])
check('of two equal sums the later one gets the late answer', times(ask, own('52'), ask, own('52'), report('26 plus 26', '52')) == [1, 2])
found = [{'items': [ask, {**own('52'), 'models': ['claude-opus-5-6']}, {**own('Hello'), 'models': ['claude-sonnet-5-5']}, {**own('Bye'), 'models': []}]}]
check('each answer is held to the model asked for, and one without a record is named', len(tool.other_models(found, 'opus')) == 2, tool.other_models(found, 'opus'))
with tempfile.TemporaryDirectory() as tmp:
    r = subprocess.run([sys.executable, '-B', str(TOOL), tmp], capture_output=True, text=True)
    check('missing records are refused', r.returncode == 2 and 'holds no ledger' in r.stderr, r)
check_no_sum = run(turn('a', 'one', 0, 'Hello', 'Hi'), {}, '--sums')
check('no sum asked is no pass', check_no_sum[0] == 2, check_no_sum)
print('FAILED: %d' % len(failures) if failures else 'OK')
sys.exit(1 if failures else 0)
