#!/usr/bin/env python3
"""attached-files-walk.py, place-and-text-walk.py, nightly-update-walk.py's files and the new starts of first-message-walk.py without a guest: what is
read off a screen or a picture, and each refusal of an argument."""
import importlib.util
from pathlib import Path
import subprocess
import sys
from unittest.mock import Mock, patch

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
from PIL import Image  # noqa: E402
import tempfile  # noqa: E402

files, places, drags = load('attached-files-walk'), load('place-and-text-walk'), load('chat-drop-walk')
# Exercise the actual new-chat precondition without posting keys or touching a VM.
walk = Mock(vm='guest')
walk.until.side_effect = lambda test: test()
walk.box.side_effect = ['previous words', '']
with patch.object(places, 'guest') as key:
    places.PlaceWalk.new_in(walk, 'Acme')
    command = key.call_args.args[1]
    check('Select All uses the shortcut before Delete', '0 --cmd >/dev/null && ' in command and '51 --char 08' in command)
for remaining in ('previous words', None):
    walk.box.side_effect = ['previous words', remaining]
    with patch.object(places, 'guest'):
        try:
            places.PlaceWalk.new_in(walk, 'Acme')
        except places.StepFailed as exc:
            refused = 'empty message box' in str(exc)
        else:
            refused = False
        check('a fresh send stops when the box reads %r' % remaining, refused)
check('a path and the block of files are found, a name and a size are not', files.leaks(['Brief.txt, 1 KB', 'see /Users/admin/Desktop/a.txt', '- x (text/plain, 12 bytes)']) ==
      ['- x (text/plain, 12 bytes)', 'see /Users/admin/Desktop/a.txt'])
stayed = [('a', 0), ('b', 900), ('c', 890)]
check('a picture that stayed is right, one that went or never came is named', files.picture_problem(stayed, True) is None
      and 'the first is c' in files.picture_problem([('a', 0), ('b', 900), ('c', 100), ('d', 880)], True) and 'never' in files.picture_problem([('a', 0), ('b', 12)], True))
check('a picture that scrolled out of view decides nothing', 'NOT TESTED' in files.picture_problem([('a', 900), ('b', 90)], False))
check('a drag counts only when it carries what it should', drags.carries('text', ['public.utf8-plain-text']) and drags.carries('home', ['public.file-url'])
      and not drags.carries('text', []) and not drags.carries('link', ['public.utf8-plain-text']) and not drags.carries('home', ['public.url']))
with tempfile.TemporaryDirectory() as tmp:
    im = Image.new('RGB', (1000, 600), (240, 240, 240))
    im.save(tmp + '/no.png')
    im.paste((20, 140, 60), (600, 200, 900, 400))
    im.save(tmp + '/yes.png')
    check('only a picture in the conversation counts', files.picture_seen(tmp + '/yes.png', (20, 140, 60)) == 50 * 33 and files.picture_seen(tmp + '/no.png', (20, 140, 60)) == 0)
before = [['first words', 200], ['second words', 260]]
check('the same place is told from one further on and from another part', places.moved(before, [['first words', 205]], 12) is None
      and places.moved(before, [['second words', 300]], 12) == '40 pixels away' and 'none' in places.moved(before, [['other', 200]], 12))
for file, args, word in (('attached-files-walk', ('--steps', 'nothing'), 'the steps are'), ('place-and-text-walk', ('--steps', 'nothing'), 'the steps are'),
                         ('first-message-walk', ('--starts', 'ask-later'), 'a start is one of')):
    r = subprocess.run([sys.executable, '-B', str(ROOT / (file + '.py')), 'vm', '--out', '/nowhere', *args], capture_output=True, text=True)
    check(file + ' refuses what it does not know before a guest is touched', r.returncode == 2 and word in r.stderr, r)
updates, first = load('nightly-update-walk'), load('first-message-walk')
check('command checks do not require an arithmetic answer', not first.expects_sums(['quit', 'busy'], 0))
check('an unanswered company question sends no sum', not first.expects_sums(['ask-look', 'ask-close'], 0))
check('mixed and slow runs still require each arithmetic answer',
      first.expects_sums(['busy', 'new'], 0) and first.expects_sums(['quit'], 10) and first.expects_sums(['ask-keys'], 0))
block = '\n\nAttached on this Mac (1 file, saved by RichOS):\n- /x/attachments/t/d/Brief.txt (text/plain, 25 bytes)'
check('a message sent with a file arrived only when it names that file', first.arrived('Sum?' + block, 'Sum?', 'Brief.txt') and not first.arrived('Sum?', 'Sum?', 'Brief.txt')
      and not first.arrived('Sum?' + block, 'Sum?', 'Plan.md') and not first.arrived('?' + block, 'Sum?', 'Brief.txt'))
check('a message sent without a file arrived only exactly as typed', first.arrived('Sum?', 'Sum?') and not first.arrived('Sum?' + block, 'Sum?') and not first.arrived('um?', 'Sum?'))
made = [{'event': 'ThreadCreated', 'thread_id': 'a', 'title': 'Onboarding'}, {'event': 'ThreadCreated', 'thread_id': 'b', 'title': 'Run the'}]
check('a kept chat is found by its id, whatever stands first in the sidebar', updates.title_of({'auto_titles': {'a': 'Sums', 'b': 'Date'}}, made, 'a') == 'Sums'
      and updates.title_of({}, made, 'a') == 'Onboarding' and updates.title_of({'auto_titles': {'a': 'Sums'}, 'renamed_threads': {'a': 'Mine'}}, made, 'a') == 'Mine')
check('an update counts as held back by a command only when RichOS says so', updates.held_by_a_command(["RichOS 1 is ready to install. A command Rich started is still running. I'll wait."])
      and updates.held_by_a_command(['RichOS 1 is ready to install. 5 commands Rich started are still running.']) and not updates.held_by_a_command([])
      and not updates.held_by_a_command(['RichOS 1 is ready to install. A RichMeet call is in progress.']))
print('attached-files-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
