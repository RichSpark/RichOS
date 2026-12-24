"""The model a walk's RichOS runs on, chosen as a user chooses it (--model of conversation-walk.py,
richmeet-walk.py and nightly-update-walk.py; the CEO, 2026-12-23: that nightly's walks were not to spend Fable).

choose() opens Settings, presses the model in Rich's row and in the team's, closes Settings with
Escape, which saves, and waits until config.json holds both. The app has sessions ready ahead of the
first message, started on whatever was chosen then, and they stay (2026-12-23), so RichOS is then
quit and opened again by REOPEN. Then it may start no session before one is needed. started() returns
once no Rich or Stu process is left that was started on another model; the walks call it after every
step too, so one that comes up on another model ends them. Call choose() before the first message. others() reads the sessions' own records after the
walk: every reply of another model, by name and number. A helper of the app's own (a conversation's
title) or a worker the team started on another model is in there too, and the caller says which ones
it refuses.
"""
import json
from pathlib import Path
import re
import shlex
import time

from relaunch import guest


def started_on_another(commands, model):
    """The Rich and Stu processes in COMMANDS (ps lines) whose --model is not MODEL."""
    return [c for c in commands if re.search(r'--agent rich-skills:(rich|stu)\b', c)
            and not re.search(r'--model %s\b' % re.escape(model), c)]


def choose(walk, model, reopen, seconds=60):
    title = model.capitalize()
    walk.ax('click', '--id', 'set-btn', '--first')
    time.sleep(3)
    for row in ('0', '1'):  # the conversation's row, then the team's
        walk.ax('click', '--title', title, '--role', 'AXRadioButton', '--nth', row)
        time.sleep(1)
    walk.shot('model-chosen.png')
    walk.ax_key_escape()
    end = time.monotonic() + seconds
    while True:
        text = guest(walk.vm, 'cat %s 2>/dev/null || true' % shlex.quote(walk.data + '/config.json'), 60)
        held = json.loads(text) if text.strip() else {}
        if held.get('rich_model') == held.get('stu_model') == model:
            break
        if time.monotonic() > end:
            raise RuntimeError('Settings holds %s for Rich and %s for the team, not %s' % (held.get('rich_model'), held.get('stu_model'), model))
        time.sleep(2)
    reopen()
    return {'rich_model': model, 'stu_model': model, 'processes': started(walk.vm, model)}


def started(vm, model, seconds=60):
    """How many Rich and Stu processes there are, all of them started on MODEL."""
    end = time.monotonic() + seconds
    while True:
        commands = [c for c in guest(vm, 'ps -axww -o command=', 60).splitlines() if re.search(r'--agent rich-skills:(rich|stu)\b', c)]
        left = started_on_another(commands, model)
        if not left:
            return len(commands)
        if time.monotonic() >= end:
            raise RuntimeError('%d of %d Rich and Stu processes were started on another model than %s' % (len(left), len(commands), model))
        time.sleep(2)


def replies(folder):
    """{model: how many different replies} in every session record under FOLDER."""
    seen = {}
    for path in Path(folder).rglob('*.jsonl'):
        for line in path.read_text(errors='replace').splitlines():
            try:
                message = json.loads(line).get('message')
            except (ValueError, AttributeError):
                continue
            if isinstance(message, dict) and message.get('model') and message['model'] != '<synthetic>':
                seen.setdefault(message['model'], set()).add(message.get('id') or line)
    return {model: len(ids) for model, ids in sorted(seen.items())}


def problem(folder, model):
    """(what was read, why it is not right or None): some reply, and none from Fable unless chosen."""
    found = replies(folder)
    if not found:
        return found, 'no reply is on record, so nothing says which model answered'
    if model != 'fable' and any('fable' in name for name in found):
        return found, 'Fable answered although %s was chosen: %s' % (model, json.dumps(found))
    return found, None
