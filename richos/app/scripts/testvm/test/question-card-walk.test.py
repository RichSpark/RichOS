#!/usr/bin/env python3
"""question-card-walk.py and first-message-walk.py without a guest: what the looks at a card say, how an answer
is timed (one carried on by another turn included) and each refusal of an argument."""
import importlib.util
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
failures = []


def load(file):
    spec = importlib.util.spec_from_file_location(file.replace('-', '_'), ROOT / (file + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


cards, first = load('question-card-walk'), load('first-message-walk')
looks = [{'words': 'Blue', 'pieces': 3}, {'words': 'Blue', 'pieces': 9}, {'words': 'Blue', 'pieces': 14}]
check('words that stayed while text arrived held', cards.held_problems(looks, 'words', 8) is None)
check('the same words say nothing when too little arrived', cards.held_problems(looks[:2], 'words', 8) == 'too few' and cards.held_problems([], 'words', 8) == 'too few')
check('words that went away are named', 'was None after 11' in (cards.held_problems(looks[:2] + [{'words': None, 'pieces': 14}], 'words', 8) or ''))
check('an empty box with the focus elsewhere does not pass as held, however steady', 'should be Blue' in (cards.held_problems([{**k, 'words': ''} for k in looks], 'words', 8, 'Blue') or '')
      and cards.held_problems([{**k, 'words': None} for k in looks], 'words', 8) is not None)
check('only the very answer that was meant counts as given', cards.given(['Q? \nYou answered: Blue with a rim (typed on mac)'], 'Blue with a rim') and not cards.given(['You answered: Blue with a rim (typed)'], 'Blue')
      and not cards.given([], 'Blue'))
check('a card that waits for a confirmation is wrong, one that says the answer is right', cards.card_problem(['Blue', 'Your answer is saved here and has not been confirmed.'], 'Blue')
      and cards.card_problem(['You answered: Blue', 'Rich has your answer'], 'Blue') is None and cards.card_problem(['Blue'], 'Blue'))
late = [{'event': 'AssistantDelta', 'turn_id': 'a', 'at': 5, 'text': '3'}, {'event': 'AssistantDelta', 'turn_id': 'a', 'at': 7, 'text': '2'}]
check('a sum counts from its whole number, before the result only', first.answered_at(late, 'a', '32') == 7 and first.answered_at(late, 'a', '3') == 5 and first.work_problem(9, 7) is None
      and 'after the team' in first.work_problem(6, 7) and 'no result' in first.work_problem(None, 7) and 'rightly' in first.work_problem(9, None))
rows = [{'event': 'PromptReceived', 'turn_id': 'a', 'at': 1200}, {'event': 'AssistantDelta', 'turn_id': 'x', 'at': 1300, 'text': 'no'},
        {'event': 'TurnReplayed', 'turn_id': 'a', 'by_turn_id': 'b'}, {'event': 'AssistantDelta', 'turn_id': 'b', 'at': 2900, 'text': ' '},
        {'event': 'AssistantDelta', 'turn_id': 'b', 'at': 3000, 'text': '28'}]
check('an answer is timed from Return to its first word, in the turn that carried it on', first.told(rows, 'a', 1000) == {'received_s': 0.2, 'first_word_s': 2.0},
      first.told(rows, 'a', 1000))
check('a message without an answer has no time', first.told(rows[:2], 'a', 1000)['first_word_s'] is None)
for file, args, word in (('question-card-walk', ('--steps', 'nothing'), 'the steps are'), ('first-message-walk', ('--starts', 'open,later'), 'a start is one of')):
    r = subprocess.run([sys.executable, '-B', str(ROOT / (file + '.py')), 'vm', '--out', '/nowhere', *args], capture_output=True, text=True)
    check(file + ' refuses what it does not know before a guest is touched', r.returncode == 2 and word in r.stderr, r)
print('question-card-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
