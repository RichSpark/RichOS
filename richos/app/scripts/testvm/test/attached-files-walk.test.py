#!/usr/bin/env python3
"""attached-files-walk.py, place-and-text-walk.py and the new starts of first-message-walk.py without a guest: what is
read off a screen or a picture, and each refusal of an argument."""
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
from PIL import Image  # noqa: E402
import tempfile  # noqa: E402

files, places = load('attached-files-walk'), load('place-and-text-walk')
check('a path and the block of files are found, a name and a size are not', files.leaks(['Brief.txt, 1 KB', 'see /Users/admin/Desktop/a.txt', '- x (text/plain, 12 bytes)']) ==
      ['- x (text/plain, 12 bytes)', 'see /Users/admin/Desktop/a.txt'])
check('a picture that went is named, one that grew into view or stayed is not', files.gone_in_between([('a', 0), ('b', 900), ('c', 100), ('d', 880)]) == [('c', 100, 900)]
      and not files.gone_in_between([('a', 0), ('b', 400), ('c', 900), ('d', 860)]))
with tempfile.TemporaryDirectory() as tmp:
    im = Image.new('RGB', (1000, 600), (240, 240, 240))
    im.save(tmp + '/no.png')
    im.paste((20, 140, 60), (600, 200, 900, 400))
    im.save(tmp + '/yes.png')
    check('only a picture in the conversation counts', files.picture_seen(tmp + '/yes.png', (20, 140, 60)) == 75 * 50 and files.picture_seen(tmp + '/no.png', (20, 140, 60)) == 0)
before = [['first words', 200], ['second words', 260]]
check('the same place is told from one further on and from another part', places.moved(before, [['first words', 205]], 12) is None
      and places.moved(before, [['second words', 300]], 12) == '40 pixels away' and 'none' in places.moved(before, [['other', 200]], 12))
for file, args, word in (('attached-files-walk', ('--steps', 'nothing'), 'the steps are'), ('place-and-text-walk', ('--steps', 'nothing'), 'the steps are'),
                         ('first-message-walk', ('--starts', 'ask-later'), 'a start is one of')):
    r = subprocess.run([sys.executable, '-B', str(ROOT / (file + '.py')), 'vm', '--out', '/nowhere', *args], capture_output=True, text=True)
    check(file + ' refuses what it does not know before a guest is touched', r.returncode == 2 and word in r.stderr, r)
print('attached-files-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
