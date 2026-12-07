#!/usr/bin/env python3
"""steps-walk.py: a list of steps runs in order, each is recorded, the first failure stops the walk
unless that step says allow_fail, and an invalid plan (empty, unknown op, bad argument) is refused
before the first step, by execution and by run-walk.py before any guest is booted (R37). A typed
message that carries a quote or backslash reaches AppleScript escaped (V04).
Only the steps that need no guest are used."""
import contextlib
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

TOOL = Path(__file__).resolve().parents[1] / 'steps-walk.py'
RUN_WALK = TOOL.parent / 'run-walk.py'
failures = []


def check(name, cond, detail=''):
    print(('  ok    ' if cond else '  FAIL  ') + name + ('' if cond else '\n        ' + str(detail)))
    if not cond:
        failures.append(name)


def walk(tmp, name, steps):
    plan, out = Path(tmp) / (name + '.json'), Path(tmp) / name
    plan.write_text(json.dumps(steps))
    r = subprocess.run([sys.executable, str(TOOL), 'no-such-vm', '--steps', str(plan), '--out', str(out)],
                       capture_output=True, text=True)
    record = json.loads((out / 'steps.json').read_text()) if (out / 'steps.json').exists() else []
    return r.returncode, record, r.stdout + r.stderr


with tempfile.TemporaryDirectory(prefix='steps-walk-test-') as tmp:
    rc, rec, said = walk(tmp, 'ok', [{'op': 'wait', 'seconds': 0}, {'op': 'wait', 'seconds': 0}])
    check('two passing steps exit 0 and both are recorded', rc == 0 and len(rec) == 2, (rc, rec, said))

    # A step that fails at run time without a guest: an `until` whose time is already up.
    failing = {'op': 'until', 'args': [], 'contains': 'x', 'seconds': 0}
    rc, rec, said = walk(tmp, 'stop', [failing, {'op': 'wait', 'seconds': 0}])
    check('a failing step fails the walk and stops it before the next step',
          rc == 1 and len(rec) == 1 and rec[0]['exit'] == 1, (rc, rec, said))

    rc, rec, said = walk(tmp, 'allow', [dict(failing, allow_fail=True), {'op': 'wait', 'seconds': 0}])
    check('allow_fail records the failure and carries on; the walk still exits 0',
          rc == 0 and len(rec) == 2 and rec[0]['exit'] == 1 and rec[1]['exit'] == 0, (rc, rec, said))

    # R37: execution enforces the validator --check runs.
    for name, plan in [('empty', []), ('unknown', [{'op': 'nonsense'}, {'op': 'wait', 'seconds': 0}]),
                       ('badtype', [{'op': 'wait', 'seconds': 0}, {'op': 'wait', 'seconds': '6'}]),
                       ('notlist', {'op': 'wait', 'seconds': 0})]:
        rc, rec, said = walk(tmp, 'refuse-' + name, plan)
        check('R37 an invalid plan (%s) is refused (exit 2) before any step runs, nothing recorded' % name,
              rc == 2 and rec == [], (rc, rec, said))

    # R37: run-walk.py refuses the same plan before a slot or a boot (argparse error, exit 2).
    plan = Path(tmp) / 'run-walk-empty.json'
    plan.write_text('[]')
    r = subprocess.run([sys.executable, str(RUN_WALK), '--no-app', '--home', tmp, '--engine', tmp,
                        '--report', str(Path(tmp) / 'report.json'), '--', str(TOOL), '--steps', str(plan), '--out', tmp],
                       capture_output=True, text=True)
    check('R37 run-walk.py refuses an empty step list before any guest is booted',
          r.returncode == 2 and 'refused before any guest is booted' in r.stderr and not (Path(tmp) / 'report.json').exists(),
          (r.returncode, r.stderr))

    # Exercise the wrapper's preflight with no possibility of reserving a real slot.
    spec = importlib.util.spec_from_file_location('run_walk_under_test', RUN_WALK)
    wrapper = importlib.util.module_from_spec(spec)
    with patch.object(sys, 'path', [str(TOOL.parent), *sys.path]):
        spec.loader.exec_module(wrapper)
    for options, diagnostic in [
        ({'scroll': 2, 'hover': True}, 'scroll'),
        ({'scroll': -2, 'right': True}, 'scroll'),
        ({'hover': True, 'right': True}, 'hover'),
    ]:
        plan.write_text(json.dumps([{'op': 'pointer', 'points': ['1,2'], **options}]))
        args = [str(RUN_WALK), '--no-app', '--home', tmp, '--engine', tmp,
                '--report', str(Path(tmp) / 'report.json'), '--', str(TOOL), '--steps', str(plan), '--out', tmp]
        with patch.object(sys, 'argv', args), patch.object(wrapper.signal, 'signal'), \
                patch.object(wrapper, 'guest_slot', side_effect=SystemExit(99)) as slot, \
                contextlib.redirect_stderr(io.StringIO()) as err:
            try:
                wrapper.main()
            except SystemExit as exc:
                check(f'pointer options {options} are refused before requesting a slot',
                      exc.code == 2 and not slot.called and diagnostic in err.getvalue()
                      and 'refused before any guest is booted' in err.getvalue(), (exc.code, err.getvalue()))
            else:
                check(f'pointer options {options} are refused before requesting a slot', False)

    # V04: a quote or backslash in a typed message is escaped for the AppleScript literal.
    spec = importlib.util.spec_from_file_location('steps_walk_under_test', TOOL)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    for text, literal in [('Say "hello"', 'Say \\"hello\\"'), ('a\\b', 'a\\\\b'), ('plain', 'plain')]:
        got = mod.keys_script(text)
        check('V04 keys_script(%r) types the text as written' % text,
              got == 'tell application "System Events" to keystroke "%s"' % literal, got)
    seen = []
    mod.run = lambda args, timeout=120: (seen.append(args) or (0, ''))
    mod.step_run('no-such-vm', {'op': 'keys', 'text': 'Say "hi"'}, Path(tmp))
    check('V04 the keys step hands guest.sh the escaped script', seen and seen[0][-1].endswith('keystroke "Say \\"hi\\""'), seen)

    # A push names its source relative to the repository root (the folder holding `richos/`), so a
    # committed step list carries no home path. Candidate 49's walk: it resolved one folder too high,
    # and every relative push failed "no such file on this Mac".
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'push', 'src': 'richos/app/scripts/qa/frame.py', 'dest': '/tmp/frame.py'}, Path(tmp))
    pushed = Path(seen[0][-2]) if seen else None
    check('a relative push source resolves inside this repository and names a file that exists',
          pushed is not None and pushed.exists() and pushed == TOOL.parents[4] / 'richos/app/scripts/qa/frame.py', seen)
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'push', 'src': '/abs/where.txt', 'dest': '/tmp/x'}, Path(tmp))
    check('an absolute push source is used as written', seen and seen[0][-2] == '/abs/where.txt', seen)

    # A pull keeps a guest file whole inside the walk's folder (a guest step's output is cut at 2,000
    # characters, so the app's log could not be read from one), and refuses a destination outside it.
    seen.clear()
    code, _ = mod.step_run('no-such-vm', {'op': 'pull', 'src': '/Users/admin/hunt/app.log', 'dest': 'logs/app.log'}, Path(tmp))
    check('a pull hands guest.sh --pull the guest file and a path inside the walk folder',
          code == 0 and seen and seen[0][2:] == ['--pull', '/Users/admin/hunt/app.log', str(Path(tmp) / 'logs/app.log')], seen)
    seen.clear()
    code, text = mod.step_run('no-such-vm', {'op': 'pull', 'src': '/x', 'dest': '../escaped.log'}, Path(tmp))
    check('a pull outside the walk folder is refused and never run', code == 2 and 'outside' in text and not seen, (code, text, seen))
    check('pull is a valid step with src and dest', mod.problems([{'op': 'pull', 'src': '/a', 'dest': 'b'}]) == [],
          mod.problems([{'op': 'pull', 'src': '/a', 'dest': 'b'}]))
    check('a pull without dest is refused', mod.problems([{'op': 'pull', 'src': '/a'}]) != [], mod.problems([{'op': 'pull', 'src': '/a'}]))

    # S8: a relaunch is a step, so "the choice survives a relaunch" is a walk's data, not a new script.
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'relaunch'}, Path(tmp))
    check('relaunch runs relaunch.py on the walk\'s own VM',
          len(seen) == 1 and seen[0][0].endswith('/relaunch.py') and seen[0][1:] == ['no-such-vm'], seen)
    check('relaunch is a valid step with no arguments', mod.problems([{'op': 'relaunch'}]) == [], mod.problems([{'op': 'relaunch'}]))
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'relaunch', 'env': ['RICHOS_VOICE_INPUT_WAV=/Users/admin/voice.wav']}, Path(tmp))
    check('a relaunch with env hands relaunch.py each pair as --env',
          len(seen) == 1 and seen[0][1:] == ['no-such-vm', '--env', 'RICHOS_VOICE_INPUT_WAV=/Users/admin/voice.wav'], seen)
    check('a relaunch whose env is not a list is refused', mod.problems([{'op': 'relaunch', 'env': 'X=1'}]) != [],
          mod.problems([{'op': 'relaunch', 'env': 'X=1'}]))
    mod.run = lambda args, timeout=120: (2, 'recorded app PID no longer belongs to this payload')
    code, text = mod.step_run('no-such-vm', {'op': 'relaunch'}, Path(tmp))
    check('a relaunch that fails fails its step, with relaunch.py\'s sentence', code == 2 and 'no longer belongs' in text, (code, text))

    # A real mouse click is a step: `ax click --at` is an accessibility press at a point, which does
    # not focus a text box (candidate 50 rewalk, run K). The same point twice is a click.
    seen.clear()
    mod.run = lambda args, timeout=120: (seen.append(args) or (0, ''))
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['850,902', '850,902']}, Path(tmp))
    check('pointer runs pointer-drag.sh on the walk\'s own VM with the points as given',
          len(seen) == 1 and seen[0][0].endswith('/pointer-drag.sh') and seen[0][1:] == ['no-such-vm', '850,902', '850,902'], seen)
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['1,2', '1,2'], 'right': True}, Path(tmp))
    check('pointer with right adds --right', seen and seen[0][-1] == '--right', seen)
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['407,359'], 'hover': True}, Path(tmp))
    check('pointer with hover adds --hover, and one point is enough', seen and seen[0][-1] == '--hover' and seen[0][2] == '407,359', seen)
    check('a one-point hover step is valid', mod.problems([{'op': 'pointer', 'points': ['1,2'], 'hover': True}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['1,2'], 'hover': True}]))
    check('a one-point pointer step without hover is still refused', mod.problems([{'op': 'pointer', 'points': ['1,2']}]) != [],
          mod.problems([{'op': 'pointer', 'points': ['1,2']}]))
    check('a two-point pointer step is valid', mod.problems([{'op': 'pointer', 'points': ['1,2', '1,2']}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['1,2', '1,2']}]))
    for bad in ([], ['1,2'], ['12', '1,2'], [1, 2], '1,2'):
        got = mod.problems([{'op': 'pointer', 'points': bad}])
        check('a pointer step with points %r is refused with a sentence' % (bad,), bool(got), got)

    # A hover on a control the app moves (round 51's plus and Talk to Rich): "find" reads its
    # center off the guest's tree when the step runs and rests the pointer there.
    seen.clear()
    def fake_find(args, timeout=120):
        seen.append(args)
        if args[0].endswith('/ax.sh'):
            return 0, '{"meta": true, "matches": 1}\n{"role": "AXButton", "title": "Add files and folders", "x": 470, "y": 980, "w": 36, "h": 36}'
        return 0, '{"hovered": true}'
    mod.run = fake_find
    code, _ = mod.step_run('no-such-vm', {'op': 'pointer', 'points': [], 'hover': True,
                                          'find': ['--title', 'Add files and folders', '--role', 'AXButton']}, Path(tmp))
    check('pointer with find asks ax.sh for the first match as JSON, then hovers on its center',
          code == 0 and len(seen) == 2 and seen[0][1:] == ['no-such-vm', 'find', '--title', 'Add files and folders', '--role', 'AXButton', '--json', '--first']
          and seen[1][0].endswith('/pointer-drag.sh') and seen[1][1:] == ['no-such-vm', '488,998', '--hover'], seen)
    mod.run = lambda args, timeout=120: (0, '{"meta": true, "matches": 0}')
    # A drag that starts ON the found control (a column's resize handle): its center first, then
    # each point as an offset from it.
    seen.clear()
    mod.run = fake_find
    code, _ = mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['120,0', '-10,5'], 'from': True,
                                          'find': ['--title', 'Width of A column']}, Path(tmp))
    check('pointer with from starts the drag on the found center and offsets every point from it',
          code == 0 and len(seen) == 2 and seen[1][1:] == ['no-such-vm', '488,998', '608,998', '478,1003'], seen)
    for bad in ({'points': ['120,0'], 'from': True},
                {'points': [], 'from': True, 'find': ['--title', 'X']},
                {'points': ['12.5,0'], 'from': True, 'find': ['--title', 'X']},
                {'points': ['10,0'], 'from': True, 'hover': True, 'find': ['--title', 'X']},
                {'points': ['0,0'], 'from': True, 'find': ['--title', 'X']}):
        got = mod.problems([{'op': 'pointer', **bad}])
        check('a from step %r is refused with a sentence' % (bad,), bool(got) and '"from"' in got[0], got)
    check('a from step with find and whole-number offsets is valid',
          mod.problems([{'op': 'pointer', 'points': ['120,0'], 'from': True, 'find': ['--title', 'X']}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['120,0'], 'from': True, 'find': ['--title', 'X']}]))
    mod.run = lambda args, timeout=120: (0, '{"meta": true, "matches": 0}')
    code, text = mod.step_run('no-such-vm', {'op': 'pointer', 'points': [], 'hover': True, 'find': ['--title', 'Gone']}, Path(tmp))
    check('pointer with find fails its step when nothing matched, and no pointer moves', code == 1 and 'nothing with a position' in text, (code, text))
    check('a hover with find and no points is valid', mod.problems([{'op': 'pointer', 'points': [], 'hover': True, 'find': ['--title', 'X']}]) == [],
          mod.problems([{'op': 'pointer', 'points': [], 'hover': True, 'find': ['--title', 'X']}]))
    check('a find that is not a list is refused', mod.problems([{'op': 'pointer', 'points': ['1,2'], 'hover': True, 'find': '--title X'}]) != [],
          mod.problems([{'op': 'pointer', 'points': ['1,2'], 'hover': True, 'find': '--title X'}]))
    mod.run = lambda args, timeout=120: (seen.append(args) or (0, ''))

    # A wheel turn in a second app the walk opened (Control-scroll zooms RichGlance,
    # its own process): --scroll, --ctrl and --app reach pointer-drag.sh, and find looks in that app.
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['840,520'], 'scroll': 5, 'ctrl': True, 'app': 'RichGlance'}, Path(tmp))
    check('pointer with scroll, ctrl and app passes --scroll 5 --ctrl --app RichGlance on one point',
          seen and seen[0][1:] == ['no-such-vm', '840,520', '--scroll', '5', '--ctrl', '--app', 'RichGlance'], seen)
    seen.clear()
    mod.run = fake_find
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': [], 'hover': True, 'app': 'RichGlance',
                                'find': ['--title', 'Show RichCleaner Info']}, Path(tmp))
    check('pointer with app and find asks ax.sh to look in that app', seen and seen[0][-2:] == ['--app', 'RichGlance'], seen)
    # asis (a Dock icon): find reads the Dock's tree, and pointer-drag.sh gets
    # --as-is and never --app, so no app is raised before the click.
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': [], 'asis': True, 'app': 'Dock',
                                'find': ['--title', 'TextEdit']}, Path(tmp))
    check('pointer with asis looks in the named tree and sends --as-is without --app',
          len(seen) == 2 and seen[0][-2:] == ['--app', 'Dock'] and seen[1][-1] == '--as-is'
          and '--app' not in seen[1], seen)
    check('"points": [] with find alone clicks the found center: the same point twice',
          len(seen) == 2 and seen[1][1:4] == ['no-such-vm', '488,998', '488,998'], seen)
    check('a click step with find and no points is valid',
          mod.problems([{'op': 'pointer', 'points': [], 'find': ['--title', 'TextEdit']}]) == [],
          mod.problems([{'op': 'pointer', 'points': [], 'find': ['--title', 'TextEdit']}]))
    check('a click step with neither points nor find is refused',
          mod.problems([{'op': 'pointer', 'points': []}]) != [], mod.problems([{'op': 'pointer', 'points': []}]))
    check('an asis that is not a boolean is refused', mod.problems([{'op': 'pointer', 'points': ['1,2', '1,2'], 'asis': 'yes'}]) != [],
          mod.problems([{'op': 'pointer', 'points': ['1,2', '1,2'], 'asis': 'yes'}]))
    mod.run = lambda args, timeout=120: (seen.append(args) or (0, ''))
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['645,316'], 'double': True}, Path(tmp))
    check('pointer with double passes --double on one point', seen and seen[0][1:] == ['no-such-vm', '645,316', '--double'], seen)
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['900,300', '900,300'], 'cmd': True}, Path(tmp))
    check('pointer with cmd passes --cmd on a click', seen and seen[0][1:] == ['no-such-vm', '900,300', '900,300', '--cmd'], seen)
    check('a Command-click step is valid', mod.problems([{'op': 'pointer', 'points': ['1,2', '1,2'], 'cmd': True}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['1,2', '1,2'], 'cmd': True}]))
    for bad in ({'points': ['1,2'], 'cmd': True, 'double': True}, {'points': ['1,2', '1,2'], 'cmd': True, 'right': True},
                {'points': ['1,2'], 'cmd': True, 'hover': True}, {'points': ['1,2', '1,2'], 'cmd': 'yes'}):
        got = mod.problems([dict({'op': 'pointer'}, **bad)])
        check('a pointer step %r is refused with a sentence' % (bad,), bool(got), got)
    seen.clear()
    mod.step_run('no-such-vm', {'op': 'pointer', 'points': ['300,400', '520,560'], 'opt': True}, Path(tmp))
    check('pointer with opt passes --opt on a drag', seen and seen[0][1:] == ['no-such-vm', '300,400', '520,560', '--opt'], seen)
    check('an Option-drag step is valid', mod.problems([{'op': 'pointer', 'points': ['1,2', '3,4'], 'opt': True}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['1,2', '3,4'], 'opt': True}]))
    for bad in ({'points': ['1,2'], 'opt': True, 'double': True}, {'points': ['1,2', '1,2'], 'opt': True, 'right': True},
                {'points': ['1,2'], 'opt': True, 'hover': True}, {'points': ['1,2', '1,2'], 'opt': 'yes'}):
        got = mod.problems([dict({'op': 'pointer'}, **bad)])
        check('a pointer step %r is refused with a sentence' % (bad,), bool(got), got)
    check('a one-point double step is valid', mod.problems([{'op': 'pointer', 'points': ['1,2'], 'double': True}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['1,2'], 'double': True}]))
    for bad in ({'points': ['1,2', '1,2'], 'double': True}, {'points': ['1,2'], 'double': True, 'right': True}):
        got = mod.problems([dict({'op': 'pointer'}, **bad)])
        check('a pointer step %r is refused with a sentence' % (bad,), bool(got), got)
    check('a one-point scroll step is valid', mod.problems([{'op': 'pointer', 'points': ['1,2'], 'scroll': -3}]) == [],
          mod.problems([{'op': 'pointer', 'points': ['1,2'], 'scroll': -3}]))
    for options in [
        {'points': [], 'find': ['--title', 'X'], 'scroll': -50, 'ctrl': True, 'hover': False, 'right': False},
        {'points': ['1,2', '2,3'], 'hover': True},
        {'points': ['1,2', '2,3'], 'right': True},
        {'points': [], 'find': ['--title', 'X'], 'right': True},
    ]:
        got = mod.problems([{'op': 'pointer', **options}])
        check(f'valid pointer options {options} pass preflight', not got, got)
    for bad in ({'points': ['1,2', '1,2'], 'scroll': 3}, {'points': ['1,2'], 'scroll': 0, 'ctrl': True},
                {'points': ['1,2'], 'scroll': 51}, {'points': ['1,2'], 'ctrl': True}, {'points': ['1,2'], 'scroll': '3'}):
        got = mod.problems([dict({'op': 'pointer'}, **bad)])
        check('a pointer step %r is refused with a sentence' % (bad,), bool(got), got)

    canvas = {'op': 'pointer', 'within': True, 'find': ['--title', 'Canvas']}
    bad_pointers = [
        ({'op': 'pointer', 'points': ['left,2'], 'scroll': 3}, 'finite'),
        ({'op': 'pointer', 'points': ['1,NaN'], 'double': True}, 'finite'),
        ({'op': 'pointer', 'points': ['1,2,3', '1,2']}, 'finite'),
        ({**canvas, 'points': ['7,4']}, 'distinct'),
        ({**canvas, 'points': ['0,0', '-0,00']}, 'distinct'),
    ]
    for i, (step, diagnostic) in enumerate(bad_pointers):
        plan = Path(tmp) / f'bad-pointer-{i}.json'
        plan.write_text(json.dumps([step]))
        target = Path(tmp) / f'bad-pointer-{i}'
        argv = [str(TOOL), 'no-such-vm', '--steps', str(plan), '--out', str(target)]
        out = io.StringIO()
        with (patch.object(mod, 'run', return_value=(1, 'fixture blocked the helper')) as run,
              patch.object(sys, 'argv', argv), contextlib.redirect_stdout(out), contextlib.redirect_stderr(out)):
            code = mod.main()
        check(f'preflight refuses {step} before calling a helper',
              code == 2 and diagnostic in out.getvalue() and not run.called and not (target / "steps.json").exists(),
              (code, out.getvalue(), run.mock_calls))

    valid = [
        {'op': 'pointer', 'points': ['-1.5,2e1'], 'scroll': -3},
        {'op': 'pointer', 'points': [], 'find': ['--title', 'X'], 'double': True},
        {**canvas, 'points': ['7,4'], 'hover': True},
        {**canvas, 'points': ['0,0', '7,4']},
    ]
    check('valid scroll, double-click, canvas hover and canvas drag pass preflight',
          not mod.problems(valid), mod.problems(valid))
    seen.clear()
    mod.run = fake_find
    code, _ = mod.step_run('no-such-vm', valid[-1], Path(tmp))
    check('the canvas drag dispatches two distinct translated points',
          code == 0 and seen[1][1:] == ['no-such-vm', '488,998', '495,1002'], seen)

    # openlink: the pairing address the Mac draws is opened on the guest's phone page, and an
    # address that never appears fails the step rather than opening nothing and passing.
    seen.clear()
    tree = "AXStaticText 'Open https://walk-guest.example.ts.net:8443/#pair=K7QF2M9X on your phone'"
    mod.run = lambda args, timeout=120: (seen.append(args) or (0, tree if args[2] == 'tree' else ''))
    code, text = mod.step_run('no-such-vm', {'op': 'openlink', 'pattern': '#pair='}, Path(tmp))
    check('openlink opens the drawn pairing address in Safari on the walk\'s own VM',
          code == 0 and seen[-1][1:] == ['no-such-vm', 'open', '-a', 'Safari',
                                         'https://walk-guest.example.ts.net:8443/#pair=K7QF2M9X'], (code, text, seen))
    seen.clear()
    mod.run = lambda args, timeout=120: (seen.append(args) or (0, "AXStaticText 'https://example.invalid/help'"))
    code, text = mod.step_run('no-such-vm', {'op': 'openlink', 'pattern': '#pair=', 'seconds': 0}, Path(tmp))
    check('openlink with no matching address fails with a sentence and opens nothing',
          code == 1 and 'no https:// address' in text and not any('open' in a for a in seen), (code, text, seen))
    check('openlink needs a pattern', mod.problems([{'op': 'openlink'}]) != [], mod.problems([{'op': 'openlink'}]))
    check('openlink with pattern, app and seconds is valid',
          mod.problems([{'op': 'openlink', 'pattern': '#pair=', 'app': 'Safari', 'seconds': 20}]) == [],
          mod.problems([{'op': 'openlink', 'pattern': '#pair=', 'app': 'Safari', 'seconds': 20}]))

    # mail: Mail's account sheet walked by mail-account.sh on the walk's own VM; its failure kept.
    seen.clear()
    mod.run = lambda args, timeout=120: (seen.append((args, timeout)) or (0, 'mail account: ready\ncompose: open'))
    code, text = mod.step_run('no-such-vm', {'op': 'mail', 'compose': 'Walk draft'}, Path(tmp))
    check('mail runs mail-account.sh on the walk\'s own VM with the draft subject',
          code == 0 and seen[-1][0][0].endswith('/mail-account.sh')
          and seen[-1][0][1:] == ['no-such-vm', '--compose', 'Walk draft'] and seen[-1][1] >= 240 and 'ready' in text,
          (code, text, seen))
    seen.clear()
    mod.run = lambda args, timeout=120: (seen.append((args, timeout)) or (1, 'mail-account: Other Mail Account never appeared'))
    code, text = mod.step_run('no-such-vm', {'op': 'mail'}, Path(tmp))
    check('mail with no draft passes no --compose, and a failed sheet fails the step with its sentence',
          code == 1 and seen[-1][0][1:] == ['no-such-vm'] and 'never appeared' in text, (code, text, seen))
    check('mail takes nothing or a text compose subject, and refuses any other compose',
          mod.problems([{'op': 'mail'}, {'op': 'mail', 'compose': 'x'}]) == []
          and mod.problems([{'op': 'mail', 'compose': 3}]) != [],
          (mod.problems([{'op': 'mail'}]), mod.problems([{'op': 'mail', 'compose': 3}])))

print('steps-walk.test.py: %d failed' % len(failures))
sys.exit(1 if failures else 0)
