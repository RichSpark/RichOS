#!/usr/bin/env python3
"""one-answer-walk.py without a guest: each refusal of a plan, when a conversation is over, and that
live-press-walk.py's click as a row turns to "Working" and its strip step stay out of a default run."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('one_answer_walk', ROOT / 'one-answer-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def checked(value):
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / 'plan.json'
        path.write_text(value if isinstance(value, str) else json.dumps(value))
        r = subprocess.run([sys.executable, '-B', str(ROOT / 'one-answer-walk.py'), '--check', str(path)], capture_output=True, text=True)
        return r.returncode, r.stdout


good = {'name': 'freight-1', 'say': ['Compare.', 'What is 2 plus 2?'], 'work': True}
check('a good plan', checked([good]) == (0, 'ok\n'), checked([good]))
for name, bad, word in (('no JSON', '{', 'cannot be read'), ('empty', [], 'non-empty'), ('a stray key', [{**good, 'wait': 1}], 'exactly'),
                        ('one name twice', [good, good], 'name'), ('no message', [{**good, 'say': []}], 'say'),
                        ('the same words twice', [{**good, 'say': ['x', ' x']}], 'told apart'), ('work not said', [{**good, 'work': 'yes'}], 'work')):
    code, said = checked(bad)
    check('refused: ' + name, code == 1 and word in said, (code, said))
check('a quick answer is watched for the whole time', not walk.settled(39, 0, False, 40) and walk.settled(40, 0, False, 40))
check('work without a report is given longer than work with one', walk.settled(40, 1, True, 40) and not walk.settled(60, 0, True, 40)
      and walk.settled(90, 0, True, 40))
check('the words looked for on screen are plain ones from the end', walk.last_words('It is **done**.\n\n| a | b |\n\nPlease confirm the price before you book, OK?')
      == 'Please confirm the price before you book' and walk.last_words('52') is None and walk.last_words('See `a-long-file-name.md`.') is None)
end = walk.CHIP
check('after a report what the team has finished does not keep the walk waiting, what still runs does', not walk.running('1 done, 3 team jobs' + end, 1)
      and walk.running('1 team job, 1 assignment starting' + end, 1) and walk.running('1 working' + end, 1) and walk.running('1 waiting for you' + end, 1))
check('before a report "1 team job" is work under review', walk.running('1 team job' + end, 0) and not walk.running('', 0))
r = subprocess.run([sys.executable, '-B', str(ROOT / 'one-answer-walk.py'), 'vm', '--out', '/nowhere'], capture_output=True, text=True)
check('nothing to ask is refused before a guest is touched', r.returncode == 2 and '--sums or --plan' in r.stderr, r)
r = subprocess.run([sys.executable, '-B', str(ROOT / 'live-press-walk.py'), 'vm', '--out', '/nowhere', '--steps', 'nothing'], capture_output=True, text=True)
check('live-press-walk names its new steps', 'new-working' in r.stderr and 'strip' in r.stderr, r.stderr)
print('one-answer-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
