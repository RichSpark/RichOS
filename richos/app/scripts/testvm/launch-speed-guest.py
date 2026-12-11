#!/usr/bin/env python3
"""launch-speed-guest.py: runs INSIDE the test guest for launch-speed-walk.py. Never on a host.

Launches apps through LaunchServices (`open -n -a`, the route a Dock click takes) and records, on
the guest's one clock, the instant each `open` was started, the process it started and every line
the app wrote (stamped as it arrived). Times are read afterwards from the app's own launch line
and the guest's system log, never from screen frames (Sage's review of the launch-speed audit,
piece 4, item 1); a frame is taken only to show WHAT was on screen, untimed.

It quits only processes it captured at spawn (new, parent 1, executable inside one of --owns),
by the app's own menu Quit first (so the next launch is a fresh one, which shows the splash), and
verifies each is gone. A broken launch stops the plan and writes its failure to probe.json.

  launch-speed-guest.py --plan PLAN.json --out DIR
  launch-speed-guest.py --wait-for-crash PROBE.json

PLAN.json is a list of launches, in order:
  {"label": "...", "app": "/Applications/RichOS.app", "owns": ["/Applications/RichOS.app", ...],
   "env": {"HOME": "..."}, "menu_quit": "Quit RichOS", "done": "launch timing:", "settle": 20,
   "purge": false, "frame_at": 1.0, "quit_at": null, "alert": false}
"""
import argparse
from contextlib import closing
import ctypes
import json
import os
from pathlib import Path
import plistlib
import select
import signal
import subprocess
import sys
import threading
import time


STARTUP_IDLE_SECONDS = 25
STARTUP_LOG_SECONDS = 50
# How long a refused Quit press is pressed again before the app is ended with TERM (the press
# during start-up, `quit_at`, has the same bound).
MENU_QUIT_SECONDS = 20
CRASH_REPORT_GRACE_SECONDS = 12
# A failed plan is already over when this runs. Nightly 132 took up to 111 s
# between a native crash and publication of its diagnostic report.
CRASH_REPORT_SECONDS = 125
# Darwin sys/event.h. Python exposes NOTE_EXIT but does not expose NOTE_EXITSTATUS.
NOTE_EXITSTATUS = 0x04000000
CRASH_SIGNALS = {signal.SIGABRT, signal.SIGBUS, signal.SIGFPE, signal.SIGILL,
                 signal.SIGQUIT, signal.SIGSEGV, signal.SIGSYS, signal.SIGTRAP}


def app_executables(bundles):
    paths = set()
    for bundle in bundles:
        root = Path(bundle)
        try:
            with (root / 'Contents/Info.plist').open('rb') as f:
                name = plistlib.load(f)['CFBundleExecutable']
        except (OSError, ValueError, KeyError):
            continue
        paths.add(str(root / 'Contents/MacOS' / name))
    return paths


def crash_report(since, pid, executables):
    """Look in the login user's report directory, even when the app has a fixture HOME."""
    for directory in (Path.home() / 'Library/Logs/DiagnosticReports', Path('/Library/Logs/DiagnosticReports')):
        try:
            for path in directory.glob('*.ips'):
                try:
                    if path.stat().st_mtime < since:
                        continue
                    with path.open() as f:
                        header = json.loads(f.readline())
                        if not isinstance(header, dict) or str(header.get('bug_type')) != '309':
                            continue
                        report = json.load(f)
                except (OSError, ValueError):
                    # ReportCrash may still be writing this file.
                    continue
                if not isinstance(report, dict):
                    continue
                if pid is not None:
                    # We already verified the process at capture. macOS redacts procPath for
                    # apps under the guest home (including the after-update route).
                    if report.get('pid') == pid:
                        return str(path)
                elif report.get('parentPid') == 1 and report.get('procPath') in executables:
                    return str(path)
        except OSError:
            continue
    return None


def wait_for_crash_report(since, pid, seconds):
    """Allow ReportCrash a bounded time to publish the report for this PID."""
    deadline = time.monotonic() + seconds
    while True:
        path = crash_report(since, pid, ())
        remaining = deadline - time.monotonic()
        if path or remaining <= 0:
            return path
        time.sleep(min(0.5, remaining))


def blocking_dialog(pid, recovery_only=False):
    """Read startup alerts without dismissing them. The reopen alert belongs to the app."""
    if pid is None:
        return None
    from ax import AX

    ax = AX()
    app = ax.application(pid)
    set_timeout = ax.AS.AXUIElementSetMessagingTimeout
    set_timeout.argtypes = [ax.vp, ctypes.c_float]
    set_timeout(app.ref, 0.2)
    try:
        for window in ax.get(app, 'AXWindows') or []:
            if ax.get(window, 'AXSubrole') == 'AXDialog':
                buttons = {ax.get(child, 'AXTitle') for child in ax.get(window, 'AXChildren') or []
                           if ax.get(child, 'AXRole') == 'AXButton'}
                if 'Reopen' in buttons and buttons.intersection({"Don't Reopen", 'Don’t Reopen'}):
                    return 'crash-recovery'
                if not recovery_only:
                    return 'modal-alert'
            if not recovery_only and (ax.get(window, 'AXModal') or ax.get(window, 'AXSheets')):
                return 'modal-alert'
    except TimeoutError:
        pass
    return None


def process_cpu(pid):
    """Darwin ps reports cumulative CPU time. Its text only changes when the process runs."""
    try:
        result = subprocess.run(['ps', '-p', str(pid), '-o', 'time='],
                                capture_output=True, text=True, timeout=1)
    except subprocess.TimeoutExpired:
        return None
    return result.stdout.strip() or None


class StartupProgress:
    def __init__(self, started):
        self.last = started
        self.cpu = None
        self.samples = 0

    def stalled(self, now, cpu):
        if cpu is not None and cpu != self.cpu:
            self.last = now
            self.cpu = cpu
            self.samples += 1
        return now - self.last >= STARTUP_IDLE_SECONDS


class CrashWatch:
    def __init__(self, step, queue):
        self.queue = queue
        self.executables = app_executables(step['owns'])
        self.started = None
        self.pid = None
        self.crash_signal = None
        self.recovery_only = step.get('alert', False)

    def attach(self, pid):
        self.pid = pid
        try:
            self.queue.control([select.kevent(pid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD,
                                              fflags=select.KQ_NOTE_EXIT | NOTE_EXITSTATUS)], 0, 0)
        except ProcessLookupError:
            # The app can die between ps and registration. Its report is still checked.
            pass

    def read_exit(self):
        for event in self.queue.control(None, 1, 0):
            status = event.data & 0xffff
            if event.fflags & NOTE_EXITSTATUS and os.WIFSIGNALED(status):
                number = os.WTERMSIG(status)
                if number in CRASH_SIGNALS:
                    self.crash_signal = signal.Signals(number).name

    def report(self):
        return crash_report(self.started, self.pid, self.executables) if self.started is not None else None

    def after_quit(self, how, report=None, dialog=None, expected_alert_exit=False):
        self.read_exit()
        dialog = dialog or blocking_dialog(self.pid, self.recovery_only)
        report = report or self.report()
        if expected_alert_exit and not dialog and self.crash_signal == 'SIGABRT':
            return 'aborted after the expected startup alert', None
        if self.crash_signal and not report and self.started is not None and self.pid is not None:
            report = wait_for_crash_report(self.started, self.pid, CRASH_REPORT_GRACE_SECONDS)
        if report or self.crash_signal:
            detail = 'native crash' + (' (%s)' % self.crash_signal if self.crash_signal else '')
            return 'crashed', {'kind': 'crash', 'reason': detail, 'crash_report': report,
                               'recovery_dialog': dialog == 'crash-recovery'}
        if dialog:
            reason = ('macOS crash-recovery dialog blocked the launch' if dialog == 'crash-recovery'
                      else 'a modal alert blocked the launch')
            return how, {'kind': dialog, 'reason': reason, 'crash_report': None}
        return how, None


def ps_rows():
    out = subprocess.run(['ps', '-axo', 'pid=,ppid=,comm='], capture_output=True, text=True).stdout
    rows = []
    for line in out.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            rows.append((int(parts[0]), int(parts[1]), parts[2]))
    return rows


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def menu_quit(pid, title):
    """The app's own Quit, through its menu in the accessibility tree (never a keystroke)."""
    script = ('tell application "System Events" to tell (first process whose unix id is %d) '
              'to click menu item "%s" of menu 1 of menu bar item 2 of menu bar 1' % (pid, title))
    return subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=30)


def wait_gone(pid, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if not alive(pid):
            return True
        time.sleep(0.05)
    return not alive(pid)


def quit_pid(pid, title, refused=None):
    """Quit `pid` from its own menu. A press System Events refuses is pressed again, for
    MENU_QUIT_SECONDS at most, and what refused it is added to `refused`. TERM is only for an app
    whose Quit never landed: it leaves no clean quit behind, so that home's next start is a crash
    restart with no splash to judge."""
    if not alive(pid):
        return 'already gone'
    if title:
        pressed_until = time.time() + MENU_QUIT_SECONDS
        while True:
            try:
                press = menu_quit(pid, title)
                clicked, why = press.returncode == 0, (press.stderr or '').strip()[:300]
            except subprocess.TimeoutExpired:
                clicked, why = False, 'osascript did not return within 30 s'
            if not clicked and refused is not None:
                refused.append(why)
            if clicked or not alive(pid) or time.time() >= pressed_until:
                break
            time.sleep(0.3)
        if wait_gone(pid, 15 if clicked else 0):
            return 'quit from its own menu' if clicked else 'gone after menu attempt'
    try:
        os.kill(pid, 15)
    except ProcessLookupError:
        return 'already gone'
    if wait_gone(pid, 8):
        return 'quit on TERM'
    try:
        os.kill(pid, 9)
    except OSError:
        pass
    return 'killed after TERM' if wait_gone(pid, 3) else 'STILL ALIVE'


def dismiss_alert():
    """Press the start-up alert's button. The alert is shown by UserNotificationCenter."""
    script = ('tell application "System Events" to tell process "UserNotificationCenter" '
              'to click button 1 of window 1')
    return subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=30)


def follow(path, stop, lines):
    pos = 0
    buf = b''
    while not stop.is_set():
        try:
            with open(path, 'rb') as f:
                f.seek(pos)
                chunk = f.read()
        except OSError:
            chunk = b''
        if chunk:
            now = time.time()
            pos += len(chunk)
            buf += chunk
            while b'\n' in buf:
                line, buf = buf.split(b'\n', 1)
                lines.append((now, line.decode('utf-8', 'replace')))
        time.sleep(0.002)


def frame(path, timeout=30):
    try:
        subprocess.run(['screencapture', '-x', '-t', 'jpg', path], capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        pass


def owned(row, before, owns):
    return row[0] not in before and row[1] == 1 and any(row[2].startswith(o.rstrip('/') + '/') for o in owns)


def launch(n, step, out, watch):
    run_dir = os.path.join(out, 'run%02d' % n)
    os.makedirs(run_dir, exist_ok=True)
    log = os.path.join(run_dir, 'app.log')
    if step.get('purge'):
        # The disk cache flushed, as after a restart: staging the bundle had just read every file.
        subprocess.run(['sudo', '-n', 'purge'], capture_output=True, timeout=300)
        time.sleep(2)
    before = {r[0] for r in ps_rows()}
    stop = threading.Event()
    lines = []
    follower = threading.Thread(target=follow, args=(log, stop, lines), daemon=True)
    follower.start()
    cmd = ['open', '-n', '-a', step['app']]
    for k, v in step.get('env', {}).items():
        cmd += ['--env', '%s=%s' % (k, v)]
    cmd += ['--stdout', log, '--stderr', log]
    t_open = watch.started = time.time()
    startup = StartupProgress(time.monotonic())
    log_deadline = startup.last + STARTUP_LOG_SECONDS
    try:
        opened = subprocess.run(cmd, capture_output=True, text=True, timeout=STARTUP_IDLE_SECONDS)
        open_error = (opened.stderr.strip() or 'open exited %s' % opened.returncode) if opened.returncode else None
    except subprocess.TimeoutExpired:
        open_error = 'LaunchServices did not return within %d s' % STARTUP_IDLE_SECONDS
    t_open_done = time.time()
    pid = t_pid = None
    events = []
    end = t_open + step.get('settle', 20)
    done_at = None
    # Untimed pictures: one at `frame_at`, or one at each of `frames_at` (seconds after `open`).
    shots = sorted(step.get('frames_at') or ([step['frame_at']] if step.get('frame_at') is not None else []))
    quit_at = step.get('quit_at')
    failure = report = None
    dialog = None
    expected_alert_exit = False
    next_startup_check = startup.last + 2
    next_report_check = startup.last
    while time.time() < end:
        now = time.time()
        if pid is None:
            for row in ps_rows():
                if owned(row, before, step['owns']):
                    pid, t_pid = row[0], now
                    watch.attach(pid)
                    break
        watch.read_exit()
        tick = time.monotonic()
        if tick >= next_report_check:
            report = watch.report()
            next_report_check = tick + 0.5
        if report or watch.crash_signal:
            break
        if not lines and tick >= log_deadline:
            failure = {'kind': 'no-log', 'reason': 'no app log line within %d s' % STARTUP_LOG_SECONDS,
                       'crash_report': None}
            break
        if done_at is None and tick >= next_startup_check:
            next_startup_check = tick + 1
            dialog = blocking_dialog(pid, watch.recovery_only)
            if dialog:
                break
            if not lines:
                cpu = process_cpu(pid) if pid is not None else None
                # A failed CPU sample from a live process cannot establish inactivity.
                if (cpu is not None or pid is None or not alive(pid)) and startup.stalled(tick, cpu):
                    reason = 'no app log line or CPU progress for %d s' % STARTUP_IDLE_SECONDS
                    if open_error:
                        reason += ' (%s)' % open_error[:300]
                    failure = {'kind': 'no-log', 'reason': reason, 'crash_report': None}
                    break
        if shots and now - t_open >= shots[0]:
            shot = shots.pop(0)
            frame(os.path.join(run_dir, ('frame-%.2fs.jpg' if step.get('frames_at') else 'frame-%.1fs.jpg') % shot),
                  timeout=5)
            events.append({'what': 'frame', 't': now, 'at': shot})
        if quit_at is not None and pid is not None and now - t_open >= quit_at:
            # The app's menu exists a moment after its process does: the Quit is pressed again
            # until a press lands, and the press that landed is the one recorded.
            r = menu_quit(pid, step['menu_quit'])
            pressed_until = time.time() + 20
            while r.returncode != 0 and alive(pid) and time.time() < pressed_until:
                time.sleep(0.3)
                r = menu_quit(pid, step['menu_quit'])
            events.append({'what': 'quit pressed during start-up', 't': time.time(), 'osascript': r.returncode,
                           'stderr': r.stderr.strip()[:300],
                           'start_up_finished_before': any('boot complete' in t for _, t in lines)})
            quit_at = None
            gone = wait_gone(pid, 30)
            events.append({'what': 'gone after the quit' if gone else 'STILL RUNNING 30 s after the quit',
                           't': time.time()})
            break
        if step.get('alert') and pid is not None and any('application startup:' in t for _, t in lines):
            time.sleep(1.5)
            frame(os.path.join(run_dir, 'frame-alert.jpg'))
            events.append({'what': 'alert frame', 't': time.time()})
            # A panic in start-up can raise the alert twice (the panic, then the abort that ends
            # the process from inside the window's callback); each is dismissed as it comes.
            gone = dismissed = False
            for _ in range(3):
                r = dismiss_alert()
                dismissed |= r.returncode == 0
                events.append({'what': 'alert dismissed', 't': time.time(), 'osascript': r.returncode,
                               'stderr': r.stderr.strip()[:300]})
                gone = wait_gone(pid, 10)
                if gone:
                    break
            expected_alert_exit = dismissed and gone
            events.append({'what': 'exited after the alert' if gone else 'STILL RUNNING after the alert',
                           't': time.time()})
            break
        if step.get('done') and done_at is None and any(step['done'] in t for _, t in lines):
            done_at = now
            end = min(end, now + 1.5)
        # A build older than the launch line never prints it: its boot's end, plus time for the
        # page to load and the system log to record it, ends the watch instead of the full settle.
        if step.get('done') and done_at is None and any('boot complete' in t for _, t in lines):
            end = min(end, now + 6.0)
        time.sleep(0.02)
    else:
        # CPU activity can keep the idle watchdog open for the rest of the launch
        # window. Without an app log at that boundary there is nothing to time.
        if not lines:
            failure = {'kind': 'no-log', 'reason': 'launch window ended without an app log line',
                       'crash_report': None}
    stop.set()
    follower.join()
    children = [r[0] for r in ps_rows() if pid is not None and r[1] == pid]
    title = '' if failure or report or dialog or watch.crash_signal else step.get('menu_quit', '')
    refused = []
    how = quit_pid(pid, title, refused) if pid is not None else 'no process found'
    time.sleep(0.5)
    # Children the app left behind are stopped together, not one 8-second wait after another.
    left = [c for c in children if alive(c)]
    for c in left:
        try:
            os.kill(c, 15)
        except OSError:
            pass
    deadline = time.time() + 8
    while time.time() < deadline and any(alive(c) for c in left):
        time.sleep(0.05)
    for c in left:
        if alive(c):
            try:
                os.kill(c, 9)
            except OSError:
                pass
    gone = pid is not None and not alive(pid) and not any(alive(c) for c in children)
    watch.read_exit()
    if not failure and not report and not dialog and not watch.crash_signal:
        # Use the existing pause to give the quit report time to arrive before the next open.
        time.sleep(step.get('pause', 2.0))
    how, crash = watch.after_quit(how, report, dialog, expected_alert_exit)
    failure = crash or failure
    # What the app said while it quit (the splash picked for the next start, its opening drawn, the
    # update put in place), read after it ended: unstamped.
    try:
        with open(log, 'rb') as f:
            said = f.read().decode('utf-8', 'replace').splitlines()
    except OSError:
        said = []
    result = {'n': n, 'label': step['label'], 'app': step['app'], 't_open': t_open, 't_open_done': t_open_done,
              'pid': pid, 't_pid_seen': t_pid, 'quit': how, 'all_gone': gone, 'events': events,
              'expect_splash': step.get('expect_splash'), 'startup_cpu_samples': startup.samples,
              'lines': [{'t': t, 'text': text} for t, text in lines],
              'quit_lines': said[len(lines):]}
    if refused:
        result['quit_presses_refused'] = refused
    if failure:
        result['failure'] = failure
    print('launch %d %s pid %s: %s, all gone %s, %d log lines' % (n, step['label'], pid, how, gone, len(lines)),
          flush=True)
    return result


def main():
    p = argparse.ArgumentParser()
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument('--plan')
    mode.add_argument('--wait-for-crash', type=Path)
    p.add_argument('--out')
    a = p.parse_args()
    if a.wait_for_crash:
        row = json.loads(a.wait_for_crash.read_text())['results'][-1]
        if row['failure']['kind'] == 'crash' and row['pid'] is not None and row['t_open'] is not None:
            path = wait_for_crash_report(row['t_open'], row['pid'],
                                         CRASH_REPORT_SECONDS - CRASH_REPORT_GRACE_SECONDS)
            if path:
                print(path)
        return 0
    if not a.out:
        p.error('--plan requires --out')
    os.makedirs(a.out, exist_ok=True)
    with open(a.plan) as f:
        plan = json.load(f)
    started = time.time()
    results = []
    for n, step in enumerate(plan, 1):
        if step.get('before'):
            # A set-up that failed is said, and nothing is launched on it: launched anyway, the
            # start was judged on settings it never had.
            done = subprocess.run(['/bin/sh', '-c', step['before']], capture_output=True, text=True, timeout=600)
            if done.returncode:
                reason = 'the set-up before this launch failed (exit %d): %s' % (
                    done.returncode, (done.stderr.strip().splitlines() or ['no output'])[-1][:300])
                results.append({'n': n, 'label': step['label'], 'app': step['app'], 'pid': None, 't_open': None,
                                'quit': 'not launched', 'all_gone': True, 'events': [], 'lines': [],
                                'failure': {'kind': 'set-up', 'reason': reason, 'crash_report': None}})
                break
        with closing(select.kqueue()) as queue:
            watch = CrashWatch(step, queue)
            try:
                row = launch(n, step, a.out, watch)
            except Exception as error:
                pid = watch.pid
                how = quit_pid(pid, '') if pid else 'no process found'
                how, crash = watch.after_quit(how)
                row = {'n': n, 'label': step['label'], 'app': step['app'], 'pid': pid, 't_open': watch.started,
                       'quit': how, 'all_gone': not (pid and alive(pid)), 'events': [], 'lines': [],
                       'failure': crash or {'kind': 'probe-error', 'reason': str(error), 'crash_report': None}}
        results.append(row)
        if row.get('failure'):
            break
        if step.get('after'):
            subprocess.run(['/bin/sh', '-c', step['after']], capture_output=True, timeout=600)
    with open(os.path.join(a.out, 'probe.json'), 'w') as f:
        json.dump({'started': started, 'ended': time.time(), 'results': results}, f)
    if results and results[-1].get('failure'):
        row = results[-1]
        print('probe failure ' + json.dumps({**row['failure'], 'label': row['label'], 'pid': row['pid'],
                                             'quit': row['quit'], 'all_gone': row['all_gone']}), flush=True)
        return 1
    return 0 if all(r['all_gone'] or r['pid'] is None for r in results) else 1


if __name__ == '__main__':
    sys.exit(main())
