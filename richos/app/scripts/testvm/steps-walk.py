#!/usr/bin/env python3
"""steps-walk.py - drive the app booted in this run's guest through a JSON list of steps.

Run by run-walk.py, which holds one guest slot for this run only, boots the guest, runs this
and removes the clone (run-walk.py passes the owned VM name as the first argument):

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE_TAR --report REPORT -- \\
      steps-walk.py --steps steps.json --out DIR

A step is an object with "op" and its arguments. Every step is recorded in <out>/steps.json with
its exit status, its output and the clock, so a walk's evidence is one file and not a transcript.

  tree   [app]                         ax.sh VM tree, written to <out>/<name>.tree
  shot   name [ocr]                    shot.sh VM <out>/<name>.png (a black frame fails)
  ax     args[]                        ax.sh VM <args...>  (find / click / focus / type)
  guest  command                       guest.sh VM <command>, output recorded
  wait   seconds                       sleep (a plain pause; prefer "until")
  until  args[] contains seconds       repeat ax.sh VM <args...> until its output contains the text
  keys   text                          guest.sh osascript keystroke into the frontmost app
  push   src dest                      guest.sh VM --push src dest (src relative to the repository root, or absolute)
  pull   src dest                      guest.sh VM --pull src <out>/dest: a guest file kept whole (a `guest`
                                       step's output is cut at 2,000 characters), e.g. the app's log
  handfile mode path [to]              hand-file.sh VM paste|drag path [--to x,y]
  pointer points[] [right|hover] [find[]]
                                       pointer-drag.sh VM x,y x,y ... [--right|--hover]: the REAL mouse
                                       ("hover": moves only, no button, one point is enough: a tooltip
                                       shown on mouseover can be looked at; "find": ax.sh find args
                                       whose first match's CENTER is added as the last point, so
                                       "points": [] with "hover" rests on that control and "points": []
                                       alone clicks it). The same
                                       point twice is a click, the way a hand clicks; `ax click --at` is
                                       System Events' accessibility press at a point and does not focus
                                       a text box (candidate 50 rewalk, run K). "scroll": N turns the
                                       wheel N lines on one point, "ctrl" holding Control (RichGlance's
                                       zoom); "double": true double-clicks one point; "app": NAME sends
                                       it to that guest process (a second app the walk opened) and finds
                                       "find" in it (the RichGlance walk); "asis": true raises no app before
                                       the input, for a click on the Dock or a background window ("app"
                                       then only names whose tree "find" reads, e.g. "Dock"; the window-gesture walk);
                                       "from": true with "find" STARTS the drag on the found control's
                                       center and reads each point as a "dx,dy" offset from it (a
                                       column's resize handle, a window's title bar; the nightly 114 walk);
                                       "within": true with "find" reads every point as a "dx,dy" offset
                                       from the found control's center and starts at the first of them:
                                       a drag inside a canvas needs two distinct offsets (one is enough
                                       with "hover");
                                       "cmd": true holds Command on a left click or drag: a Command-click
                                       adds an item to a Finder selection (the Desktop Forward Delete walk);
                                       "opt": true holds Option the same way: an Option-click or Option-drag
                                       inside an app, such as TextEdit's column selection;
                                       "rightduring": true right-clicks at a left drag's last point with the
                                       left button still down, and "thenkey": KEYCODE ("thenafter": S) presses
                                       a key after the button comes up: a drag-select interrupted by a
                                       context menu, closed with Esc (53)
  openlink pattern [app] [seconds]     read the app window's tree until an https:// address containing
                                       PATTERN is drawn, then open it in the guest with APP (default
                                       Safari): the Mac's pairing address handed to the guest's phone
                                       page, as adopt-walk.py does. No such address in time (default
                                       30 s) is exit 1 with a sentence, never a pass
  mail   [compose]                     mail-account.sh VM [--compose SUBJECT]: the guest's Apple Mail given an
                                       account that can reach nothing and send nothing, so Mail opens its real
                                       main window (with "compose", also a draft with that subject); exit 1
                                       names the step of Mail's sheet that did not happen (added with the
                                       nightly 144 walk: RichDesktop's Control-Option-R on a real Mail window)
  relaunch [env[]]                  relaunch.py VM [--env KEY=VALUE ...]: the recorded app stopped by its captured PID and
                                       started again with its fixture environment (a choice that must
                                       survive a relaunch is checked after this step)

A step list is checked without a guest: `steps-walk.py --check FILE...` prints each problem (not a
list, an unknown op, a missing or mistyped argument) and exits 1. The committed walk records'
step lists are checked by steps-walk-data.test.sh.

"allow_fail": true records a failing step and carries on; otherwise the first failure stops the walk
(exit 1). The final exit is 0 only when every step that was not allowed to fail passed.
"""
import argparse
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[3]


def run(args, timeout=120):
    try:
        r = subprocess.run(args, text=True, capture_output=True, timeout=timeout)
        return r.returncode, (r.stdout + r.stderr).strip()
    except subprocess.TimeoutExpired as e:
        return 124, f'timeout after {timeout}s: {e}'


def keys_script(text):
    """The AppleScript that types TEXT. A backslash and a double quote are the two characters an
    AppleScript string literal gives meaning to; each is escaped so a message that carries one
    is typed as written and never ends the literal early."""
    literal = text.replace('\\', '\\\\').replace('"', '\\"')
    return f'tell application "System Events" to keystroke "{literal}"'


def step_run(vm, step, out):
    op = step['op']
    if op == 'tree':
        cmd = [str(HERE / 'ax.sh'), vm, 'tree'] + (['--app', step['app']] if step.get('app') else [])
        code, text = run(cmd)
        (out / f"{step['name']}.tree").write_text(text + '\n')
        return code, f"{len(text.splitlines())} lines"
    if op == 'shot':
        cmd = [str(HERE / 'shot.sh'), vm, str(out / f"{step['name']}.png")] + (['--ocr'] if step.get('ocr') else [])
        return run(cmd)
    if op == 'ax':
        return run([str(HERE / 'ax.sh'), vm] + step['args'])
    if op == 'guest':
        return run([str(HERE / 'guest.sh'), vm, step['command']])
    if op == 'keys':
        return run([str(HERE / 'guest.sh'), vm, 'osascript', '-e', keys_script(step['text'])])
    if op == 'push':
        # A plan names its source relative to the repository root so it is portable and carries no
        # home path; an absolute source is used as written. HERE is <root>/richos/app/scripts/testvm,
        # so the repository root is HERE.parents[3]; parents[4] was the folder holding
        # the checkout, and every relative push failed "no such file" (candidate 49 walk, run B).
        src = Path(step['src'])
        src = src if src.is_absolute() else REPO_ROOT / src
        return run([str(HERE / 'guest.sh'), vm, '--push', str(src), step['dest']])
    if op == 'pull':
        # dest is a name inside the walk's own folder: the evidence stays with steps.json.
        dest = out / step['dest']
        if dest.resolve().parent != out.resolve() and out.resolve() not in dest.resolve().parents:
            return 2, f"pull refused: {step['dest']!r} is outside the walk's folder"
        dest.parent.mkdir(parents=True, exist_ok=True)
        return run([str(HERE / 'guest.sh'), vm, '--pull', step['src'], str(dest)], timeout=300)
    if op == 'handfile':
        return run([str(HERE / 'hand-file.sh'), vm, step['mode'], step['path']] + (['--to', step['to']] if step.get('to') else []))
    if op == 'relaunch':
        # `env` (KEY=VALUE strings) is added to the fixture environment, as relaunch.py --env: a
        # launch's TESTVM_APP_ENV (the voice WAV standing in for the microphone) is not carried over.
        extra = [x for pair in step.get('env', []) for x in ('--env', pair)]
        return run([str(HERE / 'relaunch.py'), vm] + extra, timeout=90)
    if op == 'pointer':
        points = list(step['points'])
        if step.get('find'):
            # The control's center, read off the guest's tree at this moment: a control the app
            # moves (Talk to Rich between its slots, a row that grows) is found where it is now.
            code, text = run([str(HERE / 'ax.sh'), vm, 'find'] + step['find'] + ['--json', '--first']
                             + (['--app', step['app']] if step.get('app') else []))
            if code != 0:
                return code, f'pointer find: {text}'
            node = next((rec for rec in (json.loads(line) for line in text.splitlines() if line.strip().startswith('{'))
                         if all(isinstance(rec.get(k), (int, float)) for k in ('x', 'y', 'w', 'h'))), None)
            if node is None:
                return 1, f'pointer find: nothing with a position matched; ax said {text[:300]!r}'
            cx, cy = round(node['x'] + node['w'] / 2), round(node['y'] + node['h'] / 2)
            if step.get('within'):
                # A drag inside the found control (a canvas): every point is an offset from its center.
                points = [f'{cx + int(dx)},{cy + int(dy)}' for dx, dy in (pt.split(',') for pt in points)]
            elif step.get('from'):
                # A drag that STARTS on the found control (a column's resize handle, a window's
                # title bar): its center is the first point and each given point is an offset
                # "dx,dy" from it, so the drag follows the control wherever the app drew it.
                points = [f'{cx},{cy}'] + [f'{cx + int(dx)},{cy + int(dy)}'
                                           for dx, dy in (pt.split(',') for pt in points)]
            else:
                points.append(f'{cx},{cy}')
                if len(points) == 1 and not (step.get('hover') or step.get('double') or step.get('scroll')):
                    # A click on the found control alone uses its center twice.
                    points.append(points[0])
        return run([str(HERE / 'pointer-drag.sh'), vm] + points + (['--right'] if step.get('right') else [])
                   + (['--hover'] if step.get('hover') else [])
                   + (['--scroll', str(step['scroll'])] if step.get('scroll') else [])
                   + (['--ctrl'] if step.get('ctrl') else [])
                   + (['--double'] if step.get('double') else [])
                   + (['--cmd'] if step.get('cmd') else [])
                   + (['--opt'] if step.get('opt') else [])
                   # "rightduring": a right-click at the drag's last point while the left button is
                   # still down; "thenkey" (with "thenafter" seconds) a key from the same guest
                   # process after the button comes up, such as Esc closing the menu that opened.
                   + (['--right-during'] if step.get('rightduring') else [])
                   + (['--then-key', str(step['thenkey'])] if 'thenkey' in step else [])
                   + (['--then-after', str(step['thenafter'])] if 'thenafter' in step else [])
                   # "asis": the pointer lands with no app raised first (a Dock icon, a background
                   # window); "app" then only names whose tree "find" reads, such as the Dock's.
                   + (['--as-is'] if step.get('asis') else (['--app', step['app']] if step.get('app') else [])))
    if op == 'mail':
        # Mail's own account sheet, walked by the committed helper on this walk's guest: it prints
        # "mail account: ready" or names the step that did not happen and exits 1.
        return run([str(HERE / 'mail-account.sh'), vm] + (['--compose', step['compose']] if step.get('compose') else []),
                   timeout=300)
    if op == 'openlink':
        return open_link(vm, step)
    if op == 'wait':
        time.sleep(step['seconds'])
        return 0, ''
    if op == 'until':
        deadline = time.monotonic() + step.get('seconds', 30)
        text = ''
        while time.monotonic() < deadline:
            code, text = run([str(HERE / 'ax.sh'), vm] + step['args'])
            if code == 0 and step['contains'] in text:
                return 0, text[:400]
            # ax.sh's own refusal of the request (a bad role, a missing matcher) cannot become true by
            # waiting: fail the step now, so the walk ends and its guest and slot are released.
            if code and '[testvm] ERROR:' in text:
                return code, f'ax.sh refused the request, not retried: {text[:400]}'
            time.sleep(2)
        return 1, f"never saw {step['contains']!r}; last: {text[:400]}"
    return 2, f'unknown op {op!r}'


def open_link(vm, step):
    """The first https:// address in the app window's tree that contains step['pattern'], opened
    in the guest with step.get('app', 'Safari'). The tree is read again on each try, so an address
    drawn a moment later is still found; none drawn in time fails the step."""
    app = step.get('app', 'Safari')
    deadline = time.monotonic() + step.get('seconds', 30)
    while True:
        # The dialog alone: a whole-window read of a busy app missed its 20 s deadline (nightly 60, run E).
        code, text = run([str(HERE / 'ax.sh'), vm, 'tree', '--in', 'dialog', '--max', '200'])
        found = [u for u in re.findall(r'https://[^\s\'"<>]+', text) if step['pattern'] in u] if code == 0 else []
        if found:
            code, said = run([str(HERE / 'guest.sh'), vm, 'open', '-a', app, found[0]])
            return code, f'opened {found[0]} in {app}' + (f': {said}' if code else '')
        if time.monotonic() >= deadline:
            return 1, f"no https:// address containing {step['pattern']!r} was drawn; last: {text[:300]}"
        time.sleep(1)


# op -> {argument: type} every step of that op must carry; OPTIONAL ones are typed when present.
REQUIRED = {
    'tree': {'name': str}, 'shot': {'name': str}, 'ax': {'args': list}, 'guest': {'command': str},
    'keys': {'text': str}, 'push': {'src': str, 'dest': str}, 'pull': {'src': str, 'dest': str}, 'handfile': {'mode': str, 'path': str},
    'wait': {'seconds': (int, float)}, 'until': {'args': list, 'contains': str}, 'relaunch': {},
    'pointer': {'points': list}, 'openlink': {'pattern': str}, 'mail': {},
}
OPTIONAL = {'tree': {'app': str}, 'shot': {'ocr': bool}, 'handfile': {'to': str},
            'pointer': {'right': bool, 'hover': bool, 'find': list, 'scroll': int, 'ctrl': bool, 'double': bool, 'app': str,
                        'asis': bool, 'from': bool, 'within': bool, 'cmd': bool, 'opt': bool, 'rightduring': bool,
                        'thenkey': int, 'thenafter': (int, float)},
            'relaunch': {'env': list}, 'openlink': {'app': str, 'seconds': (int, float)}, 'mail': {'compose': str},
            'until': {'seconds': (int, float)}, '*': {'allow_fail': bool}}


def finite_point(point):
    if not isinstance(point, str):
        return False
    try:
        x, y = map(float, point.split(',', 1))
    except ValueError:
        return False
    return math.isfinite(x) and math.isfinite(y)


def problems(steps):
    """Every defect of a step list, as sentences; an empty list means each step is runnable."""
    if not isinstance(steps, list) or not steps:
        return ['a step list is a non-empty JSON list']
    found = []
    for i, step in enumerate(steps):
        if not isinstance(step, dict):
            found.append(f'step {i}: not an object')
            continue
        op = step.get('op')
        if op not in REQUIRED:
            found.append(f'step {i}: unknown op {op!r}')
            continue
        for key, kind in REQUIRED[op].items():
            if key not in step:
                found.append(f'step {i} ({op}): missing {key!r}')
        for key, kind in {**REQUIRED[op], **OPTIONAL.get(op, {}), **OPTIONAL['*']}.items():
            if key in step and (not isinstance(step[key], kind)
                                or (isinstance(step[key], bool) and kind != bool)):
                found.append(f'step {i} ({op}): {key!r} has the wrong type')
        found_point = 1 if isinstance(step.get('find'), list) and step['find'] else 0
        if op == 'pointer' and step.get('within') is True and (
                not found_point or step.get('from') or not isinstance(step.get('points'), list) or not step['points']
                or step.get('scroll') or step.get('double')
                or not all(isinstance(pt, str) and re.fullmatch(r'-?\d+,-?\d+', pt) for pt in step['points'])):
            found.append(f'step {i} (pointer): "within" reads "points" as "dx,dy" offsets of whole numbers from the '
                         f'"find" control\'s center, needs at least one, and takes no "from", "scroll" or "double"')
            continue
        if op == 'pointer' and step.get('within') is True and step.get('hover') is not True:
            try:
                distinct = {tuple(map(int, pt.split(','))) for pt in step['points']}
            except ValueError:
                distinct = set()
            if len(distinct) < 2:
                found.append(f'step {i} (pointer): "within" needs two distinct "dx,dy" offsets for a drag')
                continue
        if op == 'pointer' and step.get('from') is True and (
                not found_point or not isinstance(step.get('points'), list) or not step['points']
                or step.get('scroll') or step.get('double') or step.get('hover') is True
                or not all(isinstance(pt, str) and re.fullmatch(r'-?\d+,-?\d+', pt) for pt in step['points'])
                or all(re.fullmatch(r'-?0+,-?0+', pt) for pt in step['points'])):
            found.append(f'step {i} (pointer): "from" starts a drag on the "find" control and needs at least one '
                         f'"dx,dy" offset of whole numbers in "points", one of them not "0,0" (that is a click), '
                         f'with no "scroll", "double" or "hover"')
            continue
        if op == 'pointer' and isinstance(step.get('points'), list) and (
                not step.get('within') and not step.get('from') and not all(map(finite_point, step['points']))):
            found.append(f'step {i} (pointer): "points" must be "x,y" pairs of finite numbers')
            continue
        if op == 'pointer' and isinstance(step.get('scroll'), int) and not isinstance(step.get('scroll'), bool) and (
                not -50 <= step['scroll'] <= 50 or step['scroll'] == 0
                or (isinstance(step.get('points'), list) and len(step['points']) + found_point != 1)):
            found.append(f'step {i} (pointer): "scroll" is a whole number of lines from -50 to 50, not 0, '
                         f'turned with the pointer resting on exactly one point ("points" or "find")')
        elif op == 'pointer' and step.get('scroll') and (step.get('hover') is True or step.get('right') is True):
            found.append(f'step {i} (pointer): "scroll" takes neither "hover" nor "right"')
        elif op == 'pointer' and step.get('hover') is True and step.get('right') is True:
            found.append(f'step {i} (pointer): "hover" moves with no button, so it cannot also take "right"')
        elif op == 'pointer' and step.get('double') is True and (
                step.get('scroll') or step.get('hover') or step.get('right')
                or (isinstance(step.get('points'), list) and len(step['points']) + found_point != 1)):
            found.append(f'step {i} (pointer): "double" is a left double-click on exactly one point, '
                         f'with no "scroll", "hover" or "right"')
        elif op == 'pointer' and step.get('cmd') is True and (
                step.get('scroll') or step.get('hover') or step.get('right') or step.get('double')):
            found.append(f'step {i} (pointer): "cmd" holds Command on a left click or drag, '
                         f'so it takes no "scroll", "hover", "right" or "double"')
        elif op == 'pointer' and step.get('opt') is True and (
                step.get('scroll') or step.get('hover') or step.get('right') or step.get('double')):
            found.append(f'step {i} (pointer): "opt" holds Option on a left click or drag, '
                         f'so it takes no "scroll", "hover", "right" or "double"')
        elif op == 'pointer' and step.get('rightduring') is True and (
                step.get('scroll') or step.get('hover') or step.get('right') or step.get('double') or step.get('cmd')):
            found.append(f'step {i} (pointer): "rightduring" right-clicks inside a left drag, '
                         f'so it takes no "scroll", "hover", "right", "double" or "cmd"')
        elif op == 'pointer' and step.get('ctrl') is True and not step.get('scroll'):
            found.append(f'step {i} (pointer): "ctrl" holds Control on a wheel turn, so it needs "scroll"')
        elif op == 'pointer' and isinstance(step.get('points'), list) and not step.get('scroll') and not step.get('double') and (
                len(step['points']) + found_point < (1 if step.get('hover') is True or (found_point and not step['points']) else 2)):
            found.append(f'step {i} (pointer): \'points\' needs at least two "x,y" strings (the same one twice is a click; '
                         f'one is enough with "hover", and "find" supplies the last one)')
    return found


def plan_problems(path):
    """Every defect of the step list in the file PATH; an unreadable file is a defect too."""
    try:
        return problems(json.loads(Path(path).read_text()))
    except (OSError, ValueError) as e:
        return [f'unreadable: {e}']


def check_files(paths):
    bad = 0
    for path in paths:
        found = plan_problems(path)
        for line in found:
            print(f'{path}: {line}')
        bad += bool(found)
    return 1 if bad else 0


def main():
    if len(sys.argv) > 1 and sys.argv[1] == '--check':
        return check_files(sys.argv[2:]) if sys.argv[2:] else 2
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--steps', required=True, type=Path)
    p.add_argument('--out', required=True, type=Path)
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    # The same check `--check` runs, enforced before the first step: an empty or malformed plan is
    # refused here, not run to a successful nothing (or to a failure found after a guest was booted).
    found = plan_problems(a.steps)
    if found:
        for line in found:
            print(f'{a.steps}: {line}', file=sys.stderr)
        return 2
    steps = json.loads(a.steps.read_text())
    record, failed = [], False
    for i, step in enumerate(steps):
        started = time.strftime('%H:%M:%SZ', time.gmtime())
        code, text = step_run(a.vm, step, a.out)
        record.append({'i': i, 'step': step, 'at': started, 'exit': code, 'output': text[:2000]})
        print(f'{i:02d} {started} {step["op"]} exit={code} {text[:160]!r}', flush=True)
        (a.out / 'steps.json').write_text(json.dumps(record, indent=2) + '\n')
        if code and not step.get('allow_fail'):
            failed = True
            print(f'FAILED step {i} ({step["op"]}): exit {code}; the walk ends here', file=sys.stderr, flush=True)
            break
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
