"""macOS's microphone question about RichOS in a guest: does it come, whom does it name, and make it
forget the answer. Used by richmeet-walk.py ("virtual_sound", "microphone") and nightly-update-walk.py
(--microphone).

The question comes once for an app nobody has answered it for. A sound output that is also an input
brought it up at the start (nightly .175), and after an update it could name "incoming", the updater's
folder. virtual_devices() makes the guest's sound output such a device. asked() waits for the question
and answers its own words, None when it does not come. refuse() presses its "Don't Allow". forget()
resets RichOS's answer, so the next question can come. ask_on_purpose() turns RichScribe on in Settings,
as a user does.
"""
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import time

from relaunch import guest

HERE = Path(__file__).resolve().parent
OWNER = 'UserNotificationCenter'
ROW = ("sqlite3 -cmd '.timeout 10000' \"$HOME/Library/Application Support/com.apple.TCC/TCC.db\" "
       "\"SELECT auth_value FROM access WHERE service='kTCCServiceMicrophone' AND client='com.richos.app'\"")


def virtual_devices(vm):
    spec = importlib.util.spec_from_file_location('richmeet_mute', HERE / 'richmeet-mute-walk.py')
    mute = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mute)
    state = Path(os.environ.get('TESTVM_ROOT', str(Path.home() / '.richos-testvm'))) / 'run' / vm
    mute.virtual_devices(vm, (state / 'payload').read_text().strip())


def question(text):
    """The question's own words in the accessibility rows TEXT, None when it is not among them."""
    for line in text.splitlines():
        try:
            node = json.loads(line)
        except ValueError:
            continue
        for key in ('value', 'title', 'desc') if isinstance(node, dict) else ():
            said = node.get(key)
            if isinstance(said, str) and re.search(r'would like to access the microphone', said, re.I):
                return ' '.join(said.split())
    return None


def names(said):
    """Whom the question names: “RichOS” would like ... -> RichOS."""
    found = re.match(r'\W*(.+?)\W* would like', said)
    return found.group(1) if found else said


def asked(vm, seconds):
    """The question's words, None when it did not come. Silence needs a last look that was answered: the
    rows, or that the process that shows such questions is not there or has no window."""
    end = time.monotonic() + seconds
    while True:
        r = subprocess.run([str(HERE / 'ax.sh'), vm, 'tree', '--app', OWNER, '--depth', '25', '--json'],
                           capture_output=True, text=True, timeout=60)
        said = question(r.stdout)
        looked = not r.returncode or any(word in r.stdout + r.stderr for word in ('noprocess', 'nowindow'))
        if said or (looked and time.monotonic() > end):
            return said
        if time.monotonic() > end + 30:
            raise RuntimeError('the guest did not say whether macOS asks something: ' + (r.stderr or r.stdout)[-300:])
        time.sleep(1)


def refuse(vm):
    subprocess.run([str(HERE / 'ax.sh'), vm, 'click', '--app', OWNER, '--title', 'Don’t Allow', '--role', 'AXButton', '--first'],
                   check=True, capture_output=True, text=True, timeout=60)
    time.sleep(1)


def forget(vm):
    """tccutil's own reset; what is left on record must be nothing."""
    guest(vm, 'tccutil reset Microphone com.richos.app', 30)
    left = guest(vm, ROW, 30)
    if left:
        raise RuntimeError('macOS still holds an answer for RichOS: ' + left)


def undecided(vm):
    return not guest(vm, ROW, 30)


def ask_on_purpose(walk):
    """Settings, RichScribe, its switch. WALK is any walk with adopt-walk.py's ax()."""
    for target, after in (('set-btn', 'set-dictation-open'), ('set-dictation-open', 'dict-switch'), ('dict-switch', None)):
        walk.ax('click', '--id', target, '--first')
        end = time.monotonic() + 30
        while after:
            try:
                if walk.ax('find', '--id', after, '--first'):
                    break
            except Exception:  # not drawn yet; the bound below decides
                pass
            if time.monotonic() > end:
                raise RuntimeError('RichOS did not show %s after %s' % (after, target))
            time.sleep(1)
        time.sleep(1)


def quiet(walk, label, seconds=15):
    """RichOS has just started and nobody has answered for it: macOS must ask nothing."""
    if not undecided(walk.vm):
        raise RuntimeError('macOS already holds an answer for RichOS, so silence proves nothing')
    said = asked(walk.vm, seconds)
    walk.shot(label + '.png')
    if said:
        raise RuntimeError('macOS asked by itself: ' + said)
    return {'asked': None, 'watched_s': seconds, 'undecided': True}


def on_purpose(walk, label):
    """RichScribe turned on: macOS's question, refused and forgotten. Whom it names."""
    ask_on_purpose(walk)
    said = asked(walk.vm, 30)
    walk.shot(label + '.png')
    if not said:
        raise RuntimeError('RichScribe was turned on and macOS asked nothing')
    refuse(walk.vm)
    put_away(walk)
    forget(walk.vm)
    return {'asked': said, 'names': names(said)}


def put_away(walk):
    """RichScribe off again and Settings closed, so that the next start asks nothing by itself."""
    walk.ax('click', '--id', 'dict-switch', '--first')
    for _ in range(2):
        time.sleep(1)
        subprocess.run([str(HERE / 'ax.sh'), walk.vm, '--key', '53'], capture_output=True, timeout=60)
