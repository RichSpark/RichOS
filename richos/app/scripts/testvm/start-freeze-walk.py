#!/usr/bin/env python3
"""start-freeze-walk.py: does RichOS still answer after its opening animation, start after start?

Run by run-walk.py, which holds one guest slot for this run only, boots the guest and removes the clone:

  run-walk.py --bundle ZIP --home EMPTY_DIR --engine ENGINE --report REPORT -- \\
      start-freeze-walk.py --out DIR [--starts 40] [--other OLDER_ZIP] [--busy 4] [--stop-decoder 0.5,1.5]

WHY. A start can stand still on the home screen until RichOS is ended by force: the main thread releases the
opening's AVSampleBufferDisplayLayer and waits for a lock the video decoder never gives back. It is rare,
so one start that works says nothing: this walk counts.

WHAT IT DOES. Opens the bundle under test --starts times (with --other in turn with a second build, each
with a home of its own, so both meet the same moments). After the app's own line "native splash: fade
complete", or 30 s without it, it asks the app for its windows through Accessibility (ax.sh). When the
app gives no answer for 20 s on end, `sample` looks at that PID: the start is FROZEN only when its main
thread stood in the release of the opening's AVSampleBufferDisplayLayer for the whole second. Any other
silence (a dialog of macOS, a busy guest, an app that is gone) is UNPROVEN and never counted as frozen.
Each row also says whether a speech model was downloading while the opening played (`download`). Every start that answers is ended with Quit in RichOS's own menu: ended
by a signal, RichOS takes the next start for one after a crash and shows no opening. After a frozen start
one uncounted start comes first for that reason. Of a frozen start the screen, the app's log and a `sample` of it are kept. --busy N keeps N guest processes computing, each ended by its own PID. --models-anew removes the speech
models before every start, so each one downloads them as the starts of a new user's first minutes do.

THE FREEZE ON DEMAND. --stop-decoder warm-up,0.5,1.5 stops macOS's decoder process (the VTDecoderXPCService that came
with this start) as soon as it appears, before the window shows, or so many seconds after the film's first
picture, one of them per start in turn, and ends it after the start has been left. A start whose decoder was not
stopped is "not forced" and proves nothing. That is a decoder that never answers again. Nightly 194 froze that way in 3 of 3
starts with the same stack as the freezes nobody forced (2027-01-01). Each row says how the film ended (`end`):
"normal", or "fallback" when the renderer missed the endpoint; a freeze was seen after each.

<out>/starts.jsonl has one row per start, written before the next start is tried. Exit 0 when every start
answered (with --models-anew: with the download running), 1 when one froze, 2 when a start proved nothing.
"""
import argparse
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from relaunch import guest, quit_app, relaunch  # noqa: E402

FADED = '[richos] native splash: fade complete'
q = shlex.quote


def answers(vm):
    """Whether the app gives its windows; a busy guest may miss one look, so the caller asks again."""
    r = subprocess.run([str(HERE / 'ax.sh'), vm, 'find', '--role', 'AXWindow', '--first'], capture_output=True, text=True, timeout=90)
    return r.returncode == 0


def stuck(sample, pid):
    """Whether SAMPLE is of PID and its main thread stood in the release of the video layer all the time."""
    if not re.search(r'^Process:.*\[%d\]' % pid, sample, re.M):
        return False
    main = re.search(r'^    (\d+) Thread_[^\n]*(?:main-thread|: main\b)[^\n]*\n(.*?)(?=^    \d+ Thread_|\Z)', sample, re.M | re.S)
    return bool(main and re.search(r'\b%s -\[AVSampleBufferDisplayLayer dealloc\]' % main.group(1), main.group(2)))


def download(log):
    """Whether a speech model was downloading when the opening came to its end, by the order of the app's own lines."""
    end = re.search(r'native splash: (?:reached|renderer missed) ', log)
    said = re.findall(r'speech model \S+: download(?:ing|ed) (\d+)%', log[:end.start()]) if end else []
    return bool(said) and said[-1] != '100'


def ending(log):
    """How the opening film came to its end, by the app's own lines."""
    if 'native splash: reached authored endpoint' in log:
        return 'normal'
    return 'fallback' if re.search(r'native splash: (renderer missed|renderer failed|timed out waiting for the renderer)', log) else None


# Waits for the next start's first picture, then stops the decoder processes that came with it; for a
# delay of "warm-up" it stops the first one that appears. `stopped` ends the wait before it counts.
STOPPER = r'''echo $$ >{watcher}; logs=" $(ls {payload}/relaunch-*.log 2>/dev/null | tr '\n' ' ')"; old=" $(pgrep -x VTDecoderXPCService | tr '\n' ' ')"
stop() {
  for pid in $(pgrep -x VTDecoderXPCService); do
    case "$old" in *" $pid "*) ;; *) sudo -n kill -STOP $pid && echo $pid && found=yes;; esac
  done
}
while [ "{delay}" = warm-up ]; do stop; [ -z "$found" ] || exit; sleep 0.005; done
for i in $(seq 3000); do
  for log in {payload}/relaunch-*.log; do
    case "$logs" in *" $log "*) continue;; esac
    grep -q 'native splash: frame zero scheduled' "$log" 2>/dev/null || continue
    sleep {delay}
    stop
    exit
  done
  sleep 0.02
done'''
STOPPED = '/tmp/start-freeze-stopped'
WATCHER = '/tmp/start-freeze-watcher'


def stop_decoder(vm, payload, delay):
    script = STOPPER.replace('{payload}', payload).replace('{delay}', str(delay)).replace('{watcher}', WATCHER)
    guest(vm, 'rm -f %s; (nohup bash -c %s >%s 2>/dev/null </dev/null &); sleep 0.5' % (STOPPED, q(script), STOPPED))


def stopped(vm):
    """How many decoders this start's watcher stopped. It is ended first, so it can stop none of the next start's."""
    return len(guest(vm, 'kill $(cat {w}) 2>/dev/null; rm -f {w}; cat {s} 2>/dev/null || true'.format(w=WATCHER, s=STOPPED)).split())


def end_decoder(vm):
    stopped(vm)
    guest(vm, 'for pid in $(cat %s 2>/dev/null); do sudo -n kill -9 $pid; done; rm -f %s' % (STOPPED, STOPPED))


def finished(log):
    """Whether the film has left the screen: its fade is over, or the page took over after a film that failed
    (that cover goes at once, without a fade and so without the fade's line)."""
    return FADED in log or ending(log) == 'fallback'


def verdict(finished, answered, proven, decoders_stopped=None):
    """DECODERS_STOPPED is None in an ordinary start. A forced start without a stopped decoder forced nothing."""
    if decoders_stopped == 0:
        return 'not forced'
    return ('answers' if finished else 'not reached') if answered else 'frozen' if proven else 'unproven'


def summary(rows):
    """Per build: starts, frozen, not reached."""
    out = {}
    for row in rows:
        s = out.setdefault(row['build'], {'starts': 0, 'downloading': 0, 'frozen': 0, 'unproven': 0, 'not reached': 0, 'not forced': 0})
        s['starts'] += 1
        s['downloading'] += row['download']
        if row['verdict'] != 'answers':
            s[row['verdict']] += 1
    return out


def exit_code(rows, models_anew=False):
    if any(row['verdict'] == 'frozen' for row in rows):
        return 1
    return 0 if rows and all(row['verdict'] == 'answers' and (row['download'] or not models_anew) for row in rows) else 2


def quit_by_menu(vm, pid):
    """Quit RichOS as a person does; a start after this one shows the opening again."""
    subprocess.run([str(HERE / 'ax.sh'), vm, 'click', '--title', 'Quit RichOS', '--role', 'AXMenuItem', '--in', 'menubar', '--first'],
                   capture_output=True, text=True, timeout=90)
    for _ in range(60):
        if guest(vm, 'kill -0 %d 2>/dev/null && echo alive || true' % pid) != 'alive':
            return
        time.sleep(.5)
    raise RuntimeError('RichOS (pid %d) still runs 30 s after Quit' % pid)


def uncounted(vm, app, environment):
    """One start and a clean quit, so that the next start is an ordinary one."""
    started = relaunch(vm, app, environment)
    end = time.monotonic() + 90
    while not answers(vm):
        if time.monotonic() > end:
            raise RuntimeError('the uncounted start does not answer either')
    time.sleep(3)
    quit_by_menu(vm, started['pid'])


def one_start(vm, n, build, app, environment, out, models_anew=False, delay=None):
    if models_anew:
        home = (environment or {}).get('HOME') or quit_app(vm) + '/home'
        guest(vm, 'rm -rf %s' % q(home + '/.config/richos/models'))
    if delay is not None:
        stop_decoder(vm, quit_app(vm), delay)
    started = relaunch(vm, app, environment)
    log = q(started['log'])
    for _ in range(60):
        if FADED in guest(vm, 'cat %s 2>/dev/null || true' % log):
            break
        time.sleep(.5)
    answered, began = False, time.monotonic()
    while not answered and time.monotonic() - began < 20:
        answered = answers(vm)
    name, pid, sample = '%03d-%s' % (n, build), started['pid'], ''
    if not answered:
        there = '/tmp/start-freeze-%d.txt' % pid
        sample = guest(vm, 'rm -f {0}; sample {1} 1 -file {0} >/dev/null 2>&1; cat {0} 2>/dev/null || true'.format(there, pid), 120)
    text = guest(vm, 'cat %s 2>/dev/null || true' % log)
    decoders = None if delay is None else stopped(vm)
    row = {'n': n, 'build': build, 'pid': pid, 'verdict': verdict(finished(text), answered, stuck(sample, pid), decoders), 'download': download(text),
           'end': ending(text), 'asked_for_s': round(time.monotonic() - began, 1)}
    if delay is not None:
        row.update(stopped_at_s=delay, decoders_stopped=decoders, answered=answered)
    (out / (name + '.log')).write_text(text)
    if not answered:
        (out / (name + '.sample.txt')).write_text(sample)
        shot = subprocess.run([str(HERE / 'shot.sh'), vm, str(out / (name + '.png'))], capture_output=True, timeout=120)
        row['picture'] = shot.returncode == 0
    with (out / 'starts.jsonl').open('a') as f:
        f.write(json.dumps(row) + '\n')
    print(json.dumps(row), flush=True)
    return row


def leave(vm, app, environment, row):
    """End the start of ROW so that the next one is an ordinary start."""
    if row.get('answered', row['verdict'] in ('answers', 'not reached')):
        quit_by_menu(vm, row['pid'])
    else:
        uncounted(vm, app, environment)  # relaunch ends the silent one by its PID


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('vm')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--starts', type=int, default=40, help='starts of each build')
    p.add_argument('--other', type=Path, help='a second build, opened in turn with the one under test')
    p.add_argument('--models-anew', action='store_true', help='the speech models are downloaded again in every start')
    p.add_argument('--stop-decoder', metavar='S[,S...]', type=lambda v: [x if x == 'warm-up' else float(x) for x in v.split(',')],
                   help="stop macOS's decoder process S seconds after the film's first picture, or as it appears (warm-up); one S per start in turn")
    p.add_argument('--busy', type=int, default=0, metavar='N', help='N guest processes that only compute')
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    payload = quit_app(a.vm)
    builds = [('tested', None, {})]
    if a.other:
        folder = payload + '/other'
        subprocess.run([str(HERE / 'guest.sh'), a.vm, '--push', str(a.other), payload + '/other.zip'], check=True, timeout=600)
        guest(a.vm, 'mkdir -p {d} {h} && ditto -x -k {z} {d}'.format(d=q(folder), h=q(payload + '/home-other'), z=q(payload + '/other.zip')), 300)
        app = guest(a.vm, 'find %s -maxdepth 1 -name "*.app" -type d' % q(folder)).splitlines()[0]
        builds.append(('other', app, {'HOME': payload + '/home-other', 'CLAUDE_CONFIG_DIR': payload + '/home-other/.claude'}))
    for _build, app, environment in builds:
        uncounted(a.vm, app, environment)
    busy = [int(guest(a.vm, '(nohup python3 -c "while True: pass" >/dev/null 2>&1 </dev/null & echo $!)')) for _ in range(a.busy)]
    rows = []
    try:
        for n in range(1, a.starts + 1):
            for build, app, environment in builds:
                delay = a.stop_decoder[(n - 1) % len(a.stop_decoder)] if a.stop_decoder else None
                try:
                    row = one_start(a.vm, n, build, app, environment, a.out, a.models_anew, delay)
                    rows.append(row)
                    leave(a.vm, app, environment, row)
                finally:
                    if delay is not None:
                        end_decoder(a.vm)
    finally:
        for pid in busy:
            guest(a.vm, 'kill %d 2>/dev/null || true' % pid)
        quit_app(a.vm)
        print(json.dumps({'busy': a.busy, **summary(rows)}), flush=True)
    return exit_code(rows, a.models_anew)


if __name__ == '__main__':
    sys.exit(main())
