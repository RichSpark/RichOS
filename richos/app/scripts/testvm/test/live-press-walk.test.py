#!/usr/bin/env python3
"""turn-press.py, live-press-walk.py and glance-pointer-walk.py without a guest: the moment waited for in
a growing ledger, each refusal and nothing posted outside a virtual machine; what tells one new chat from
none or two and a message in a chat of its own from one in an old chat; the fictional company in the shape
the app reads; and the guide lines found in a drawn picture, on the pointer and beside it."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def load(file):
    spec = importlib.util.spec_from_file_location(file.replace('-', '_'), ROOT / (file + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


live, glance, press = load('live-press-walk'), load('glance-pointer-walk'), load('turn-press')


def tool(*args):
    r = subprocess.run([sys.executable, '-B', str(ROOT / 'turn-press.py'), *map(str, args)], capture_output=True, text=True)
    return r.returncode, [json.loads(s) for s in r.stdout.splitlines()], r.stderr


with tempfile.TemporaryDirectory() as tmp:
    ledger = Path(tmp) / 'ledger.jsonl'
    ASK = 'What is 2 plus 2?'

    def write(*rows, new=False):
        with ledger.open('w' if new else 'a') as f:
            f.write(''.join(json.dumps(r) + '\n' for r in rows))

    def row(event, turn, **more):
        return {'event': event, 'at': round(time.time() * 1000), 'turn_id': turn, **more}
    write(row('PromptReceived', 'old', text=ASK), row('TurnCompleted', 'old'), new=True)
    since = round(time.time() * 1000) + 100

    def grow():
        time.sleep(0.6)
        write(row('PromptReceived', 'background', text='{"from":"stu"}'), row('PromptReceived', 'new', text=ASK, thread_id='t'),
              row('AssistantDelta', 'background'), row('AssistantDelta', 'new', text='4'), row('TurnCompleted', 'background'))
        with ledger.open('a') as f:
            half = json.dumps(row('TurnCompleted', 'new'))
            f.write(half[:12])
            f.flush()
            time.sleep(0.2)
            f.write(half[12:] + '\n')

    def during(*args):
        writer = threading.Thread(target=grow)
        writer.start()
        got = tool(ledger, '10,10', '--no-press', '--timeout', '15', '--message', ASK, '--since', since, *args)
        writer.join()
        return got
    code, said, err = during('--on', 'completed', '--delay', '0.3')
    check('the end of the answer to this message is waited for: not an earlier answer to the same words, not another one that ends '
          'meanwhile, and a row written in two halves is read once', code == 0 and said[-1]['turn'] == 'new' and said[-1]['pressed'] is False, (code, said, err))
    check('the press is due --delay after the row was written, and says how late it was', code == 0
          and 299 <= said[-1]['down_ms'] - said[-1]['event_ms'] and said[-1]['late_ms'] == said[-1]['down_ms'] - said[-1]['event_ms'] - 300, said)
    code, said, err = tool(ledger, '10,10', '--on', 'completed', '--no-press', '--message', ASK, '--since', since)
    check('an answer that had ended before the wait began is a moment missed: exit 1, nothing pressed', code == 1 and 'already ended' in err
          and 'nothing was pressed' in err and len(said) == 1, (code, said, err))
    write(row('PromptReceived', 'one', text='busy'), new=True)
    since = 0

    def interleaved():
        time.sleep(0.5)
        write(row('AssistantDelta', 'other'), row('AssistantDelta', 'one'), row('AssistantDelta', 'other'))
        time.sleep(0.3)
        write(row('AssistantDelta', 'one', last=True))
    writer = threading.Thread(target=interleaved)
    writer.start()
    code, said, err = tool(ledger, '10,10', '--on', 'text', '--nth', '2', '--no-press', '--timeout', '15', '--message', 'busy')
    writer.join()
    check('the second piece of text is the second of this answer, whatever else is written in between', code == 0 and said[-1]['turn'] == 'one'
          and said[-1]['late_ms'] < 200, (code, said, err))
    code, said, err = tool(ledger, '10,10', '--on', 'prompt', '--no-press', '--timeout', '0.3', '--message', 'never sent')
    check('a moment that does not come: exit 1, and nothing says a press was made', code == 1 and 'nothing was pressed' in err
          and len(said) == 1, (code, said, err))
    report = threading.Thread(target=lambda: (time.sleep(0.5), write(row('PromptReceived', 'mine', source='text', thread_id='t', text='hello'),
                              row('PromptReceived', 'elsewhere', source='agent', thread_id='u'), row('PromptReceived', 'result', source='agent', thread_id='t'))))
    report.start()
    code, said, err = tool(ledger, '10,10', '--on', 'report', '--thread', 't', '--no-press', '--timeout', '15')
    report.join()
    check("the team's next result for one conversation is waited for, not the user's message and not another chat's", code == 0 and said[-1]['turn'] == 'result', (code, said, err))
    for bad in (('10,10', '--on', 'now', '--thread', 't'), ('10,10', '20,20', '--on', 'now', '--double'), ('10,10', '--on', 'report', '--message', 'x'), ('10', '--on', 'now'), ('10,10', '--on', 'later'), ('10,10', '--on', 'now', '--hold', '99'), ('10,10', '--on', 'completed')):
        code, said, err = tool(ledger, *bad)
        check('refused: ' + ' '.join(bad), code == 2 and not said, (code, said))
    vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
    if vm != '1':
        for extra in ((), ('--no-press', '--frames', tmp + '/frames')):
            code, said, err = tool(ledger, '10,10', '--on', 'now', *extra)
            check('outside a virtual machine nothing is pressed or pictured %s' % (extra,), code == 2 and not said
                  and 'outside a virtual machine' in err and not Path(tmp, 'frames').exists(), (code, said, err))
    check('a double click counts only while the answer goes on for a second after it', live.wrote_on(None, 100) and live.wrote_on(1200, 100) and not live.wrote_on(1100, 100))
    path = press.path_between((0, 0), (30, 40))
    check('a drag moves in small steps and ends on its last point', path[-1] == (30, 40) and len(path) > 5, path)

    button = lambda title: {'role': 'AXButton', 'title': title, 'desc': ''}  # noqa: E731
    check('one new chat in the sidebar is one, and neither "New chat in Acme" nor a static text counts',
          live.drafts([button('New chat'), button('New chat in Acme'), {'role': 'AXStaticText', 'value': 'New chat'}]) == 1)
    rows = [{'event': 'PromptReceived', 'turn_id': 'a', 'thread_id': 'one', 'text': 'x', 'at': 1},
            {'event': 'PromptReceived', 'turn_id': 'b', 'thread_id': 'one', 'text': 'y', 'at': 2},
            {'event': 'PromptReceived', 'turn_id': 'c', 'thread_id': 'two', 'text': 'z', 'at': 3}]
    check('a message that went into the chat before it is told from one in a chat of its own',
          live.first_of_its_thread(rows, 'c') == (True, 'two') and live.first_of_its_thread(rows, 'b') == (False, 'one')
          and live.first_of_its_thread(rows, 'gone') == (False, None))
    year = Path(tmp) / 'year'
    live.small_year(year, int(time.time()))
    facts = live.year.summary(year)
    check('the fictional second company loads: three calls with notes', facts['companies'][0]['recordings'] == 3
          and facts['states']['delivered'] == 3, facts)
    check('the mark comes and goes by two different changes', live.mark_times([1020], 1000, 1100) == (20, None)
          and live.mark_times([990, 6120, 6500], 1000, 6000) == (-10, 120), (live.mark_times([1020], 1000, 1100)))
    draft = 'Our shelves arrive on March 3.\n'
    row, = live.finding_book('acme', 'thread', '/x/announcement.md', draft)['rows'].values()
    at = row['finding']['offsets'][0]
    check('the finding points at the old date in the draft', draft[at:at + len(row['finding']['old'])] == 'March 3' and row['thread'] == 'thread')



class Stub(glance.GlancePointerWalk):
    def __init__(self, readings):
        self.readings, self.rows, self.problems, self.out, self.arrow = readings, [], [], Path(tempfile.gettempdir()), '1'

    def g(self, command, timeout=60):
        return '{"measured_hz": 125, "start": 10.0, "end": 11.0}\n' + json.dumps(
            [[9000, 'blank']] + [[11000 + at if n else 10900, kind] for n, (at, kind) in enumerate(self.readings)] + [[12600, 'end']])

    def picture(self, name):
        return Path('none.png')


class Copy(live.LivePressWalk):
    def __init__(self, out):
        self.out, self.vm = out, 'no-such-vm'


for readings, passes in (([[0, 'arrow']], True), ([[0, 'arrow'], [40, 'crosshair'], [400, 'arrow']], False)):
    with tempfile.TemporaryDirectory() as tmp:
        stub = Stub(readings)
        stub.out = Path(tmp)
        stub.arrive('password', 'window', 'left', (1, 1), (2, 2), 600, (0, 0, 9, 9))
        check('a pointer that is another one for a moment fails the arrival, although it is right again at the end: %s' % readings,
              stub.rows[0]['ok'] is passes and stub.rows[0]['other_ms'] == (0 if passes else 360), stub.rows)
said = glance.readings([[9000, 'blank'], [10700, 'arrow'], [10900, 'crosshair'], [12600, 'end']], 10000, 11000, 0.5)
check('an arrow between the edge and the stop is told from one after it', said == ([[0, 'crosshair']], [[0, 'blank'], [200, 'arrow'], [400, 'crosshair']]), said)
try:
    said = glance.readings([[10500, 'crosshair'], [12600, 'end']], 10000, 11000, 0.5)
except glance.StepFailed as exc:
    said = str(exc)
check('a reading that began after the move is refused', 'whole move' in str(said), said)
with tempfile.TemporaryDirectory() as tmp:
    for name, tint in (('control', 40), ('same', 46), ('other', 200)):
        live.qaimg.save(glance.qaimg.Img(1680, 1050, bytearray(bytes((tint,) * 3) * (1680 * 1050))), tmp + '/%s.png' % name)
    check('Search open between the two keys is told from another screen', live.same_panel(tmp + '/same.png', tmp + '/control.png')
          and not live.same_panel(tmp + '/other.png', tmp + '/control.png'))
with tempfile.TemporaryDirectory() as tmp:
    try:
        said = Copy(Path(tmp)).keep_frames('/nowhere', 'x')
    except live.StepFailed as exc:
        said = str(exc)
    check('pictures that could not be copied are said to be missing, never named as evidence', 'could not be copied' in said, said)

with tempfile.TemporaryDirectory() as tmp:
    def screen(name, handle, selected):
        px = bytearray(b'\x18\x1c\x28' * (1680 * 800))
        for y in range(700 - handle, 700):
            px[(y * 1680 + 1533) * 3:(y * 1680 + 1533) * 3 + 3] = b'\x90\x90\x90'
        for y in range(400, 400 + selected):
            px[(y * 1680 + 640) * 3:(y * 1680 + 1380) * 3] = bytes((52, 86, 128)) * 740
        live.qaimg.save(glance.qaimg.Img(1680, 800, px), tmp + '/%d.jpg' % name)
    for name, handle in ((1600, 90), (3000, 80), (5000, 70), (7000, 60), (7950, 20)):
        screen(name, handle, 60)
    said = live.held_pictures(tmp, 1000, 8000)
    check('a held button: the handle shrinks as the answer goes on, the selection is seen and a picture from after the release is left out',
          said['handle'] == [90, 60] and said['selected_pixels'] > 10000 and said['selected_until_ms'] == 6000, said)
    check('too few pictures say nothing', live.held_pictures(tmp, 6000, 8000) == {'selected_pixels': None, 'selected_until_ms': None, 'handle': None})

with tempfile.TemporaryDirectory() as tmp:
    for name, marked in ((900, False), (1000, False), (1080, True), (1160, True)):
        px = bytearray(bytes((226, 217, 196)) * (300 * 60))
        for x in range(200, 260):  # the paper's grain, there all along
            px[(40 * 300 + x) * 3:(40 * 300 + x) * 3 + 3] = bytes((222, 205, 160))
        for y in range(25, 35) if marked else ():
            px[(y * 300 + 170) * 3:(y * 300 + 180) * 3] = bytes((122, 90, 20)) * 10
        live.qaimg.save(glance.qaimg.Img(300, 60, px), tmp + '/%d.png' % name)
    click = lambda down, up: live.mark_at_click(tmp, (150, 20, 290, 45), down, up)['there']  # noqa: E731
    check('a click counts when "Working" was there before the button came up, not when it came later or long before', click(1050, 1170)
          and not click(1010, 1130) and not click(1600, 1720))
W, H, BOX = 700, 500, (200, 150, 300, 160)


def drawn(x, y):
    px = bytearray(b'\xe8\xe4\xd8' * (W * H))
    for k in range(W):
        if k % 10 < 7 and not BOX[0] <= k < BOX[0] + BOX[2]:
            px[(y * W + k) * 3:(y * W + k) * 3 + 3] = bytes((214, 162, 40))
    for k in range(H):
        if k % 10 < 7 and not BOX[1] <= k < BOX[1] + BOX[3]:
            px[(k * W + x) * 3:(k * W + x) * 3 + 3] = bytes((214, 162, 40))
    return glance.qaimg.Img(W, H, px)


picture = drawn(260, 200)
line = glance.line_at(picture, 260, 'x', [BOX])
check('a guide line through the pointer is found on it', line and line['at'] == 260 and line['next'] == 0, line)
check('one five pixels beside the pointer is found where it is', glance.line_at(picture, 195, 'y', [BOX])['at'] == 200)
check('no line is no line', glance.line_at(picture, 600, 'x', [BOX]) is None)
places = {name: (start, stop) for name, start, stop in glance.arrivals((100, 200, 300, 200), (180, 300, 150, 20))}
inside = lambda p: 100 < p[0] < 400 and 200 < p[1] < 400  # noqa: E731
check('every arrival starts outside the dialog and stops just inside it, one in the field', len(places) == 5
      and all(not inside(a) and inside(b) for a, b in places.values()) and places['field'][1] == (255, 310), places)

print('live-press-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
