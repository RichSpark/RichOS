#!/usr/bin/env python3
"""turn-press.py - run IN THE GUEST: one real mouse press at an exact moment of Rich's answer.

  turn-press.py LEDGER --on prompt|text|completed|now X,Y [X,Y ...] [--delay S] [--hold S]
                [--rest S] [--from X,Y] [--timeout S] [--nth N]
                [--frames DIR [--region X,Y,W,H] [--after S]] [--no-press]

A click is only in danger while the screen updates under it, which takes some milliseconds. A
command sent from the host needs about a second to reach the guest, so it hits that moment by
luck. This waits inside the guest: it follows the app's own `conversation-ledger.jsonl` from the
rows it holds now, and the press starts --delay seconds after the next

  prompt      a message is received: its chat's row turns to "Working"
  text        the --nth piece of an answer arrives (default 1): the answer is running
  completed   an answer ends: the row turns back
  now         nothing is waited for

One point is a click, held --hold seconds (default 0.12). Several points are a drag, with --rest
seconds at each (default 0.3) and the button down all the way: a text selection, a scrollbar, a
divider. The pointer comes from --from (default 70 points to the right of the first point) and
reaches the first point just as the press begins, as a hand does; it goes away again afterwards,
so that no hover hides what the press did.

--frames keeps pictures of the screen (JPEG), from about a second before the moment until --after
seconds (default 2) past the release, or of --region (PNG), then from the start on, each named by the guest's clock in milliseconds. --no-press
waits and takes the pictures the same way but leaves the pointer alone.

The press is made ONCE and never repeated. One JSON line says when the row was written (`event_ms`,
the ledger's clock, which is the guest's), when the button went down and up and how many rows
arrived in between (`rows_during`). Exit 0 once pressed, 1 when the moment did not come within
--timeout seconds (default 120; nothing was pressed), 2 for a bad argument or outside a virtual
machine. Added with the nightly 178 walk.
"""
import argparse
import ctypes
import ctypes.util
import json
import math
import os
import subprocess
import sys
import threading
import time

EVENTS = {'prompt': 'PromptReceived', 'text': 'AssistantDelta', 'completed': 'TurnCompleted'}
MOVED, DOWN, UP, DRAGGED = 5, 1, 2, 6
APPROACH_S = 0.12


def numbers(count):
    def read(text):
        try:
            values = [float(v) for v in text.split(',')]
        except ValueError:
            values = []
        if len(values) != count or not all(math.isfinite(v) and v >= 0 for v in values):
            raise argparse.ArgumentTypeError('expected %d non-negative numbers, such as %s: %r'
                                             % (count, ','.join(['400'] * count), text))
        return tuple(values)
    return read


class Follow:
    """The rows appended to the ledger since this was made, each once. A half-written last line is
    kept until its end arrives."""
    def __init__(self, path):
        self.path = path
        self.at = os.path.getsize(path)
        self.rest = b''

    def rows(self):
        with open(self.path, 'rb') as ledger:
            ledger.seek(self.at)
            data = ledger.read()
        self.at += len(data)
        *lines, self.rest = (self.rest + data).split(b'\n')
        found = []
        for line in lines:
            try:
                found.append(json.loads(line))
            except ValueError:
                pass
        return found


def wait_for(follow, event, nth, timeout):
    """The NTH row of EVENT that arrives from now on, or None."""
    end, seen = time.monotonic() + timeout, 0
    while time.monotonic() < end:
        for row in follow.rows():
            seen += row.get('event') == event
            if seen == nth:
                return row
        time.sleep(0.004)
    return None


def path_between(a, b, step=6.0):
    n = max(1, math.ceil(math.hypot(b[0] - a[0], b[1] - a[1]) / step))
    return [(a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n) for k in range(1, n + 1)]


class Mouse:
    def __init__(self):
        self.cg = ctypes.CDLL(ctypes.util.find_library('ApplicationServices'))
        self.cf = ctypes.CDLL(ctypes.util.find_library('CoreFoundation'))
        vp = ctypes.c_void_p

        class Point(ctypes.Structure):
            _fields_ = [('x', ctypes.c_double), ('y', ctypes.c_double)]
        self.Point = Point
        self.cg.CGEventCreateMouseEvent.restype = vp
        self.cg.CGEventCreateMouseEvent.argtypes = [vp, ctypes.c_uint32, Point, ctypes.c_uint32]
        self.cg.CGEventSetFlags.argtypes = [vp, ctypes.c_uint64]
        self.cg.CGEventSetIntegerValueField.argtypes = [vp, ctypes.c_uint32, ctypes.c_int64]
        self.cg.CGEventPost.argtypes = [ctypes.c_uint32, vp]
        self.cg.CGPreflightPostEventAccess.restype = ctypes.c_bool
        self.cf.CFRelease.argtypes = [vp]

    def send(self, kind, point):
        event = self.cg.CGEventCreateMouseEvent(None, kind, self.Point(*point), 0)
        self.cg.CGEventSetFlags(event, 0)
        if kind != MOVED:
            self.cg.CGEventSetIntegerValueField(event, 1, 1)
        self.cg.CGEventPost(0, event)
        self.cf.CFRelease(event)

    def move(self, kind, a, b, seconds):
        points = path_between(a, b)
        for p in points:
            self.send(kind, p)
            time.sleep(seconds / len(points))


class Frames(threading.Thread):
    """Pictures one after the other. Until keep() only the last few stay: the wait can be minutes."""
    BEFORE = 12

    def __init__(self, folder, region):
        super().__init__(daemon=True)
        self.folder, self.done, self.all, self.names = folder, threading.Event(), threading.Event(), []
        self.args = ['-R%g,%g,%g,%g' % region] if region else ['-t', 'jpg']
        self.kind = 'png' if region else 'jpg'
        os.makedirs(folder, exist_ok=True)

    def run(self):
        while not self.done.is_set():
            name = '%s/%d.%s' % (self.folder, time.time() * 1000, self.kind)
            subprocess.run(['screencapture', '-x', '-C', *self.args, name], capture_output=True)
            self.names.append(name)
            while len(self.names) > self.BEFORE and not self.all.is_set():
                os.remove(self.names.pop(0))

    def keep(self):
        self.all.set()


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('ledger')
    p.add_argument('points', nargs='+', type=numbers(2))
    p.add_argument('--on', required=True, choices=[*EVENTS, 'now'])
    p.add_argument('--delay', type=float, default=0.0)
    p.add_argument('--hold', type=float, default=0.12)
    p.add_argument('--rest', type=float, default=0.3)
    p.add_argument('--from', dest='start', type=numbers(2))
    p.add_argument('--timeout', type=float, default=120.0)
    p.add_argument('--nth', type=int, default=1)
    p.add_argument('--frames')
    p.add_argument('--region', type=numbers(4))
    p.add_argument('--after', type=float, default=2.0)
    p.add_argument('--no-press', action='store_true', help='wait and take the pictures, post nothing')
    a = p.parse_args(argv)
    if not (0 <= a.delay <= 60 and 0.02 <= a.hold <= 10 and 0 <= a.rest <= 10 and 0 <= a.after <= 60 and a.nth >= 1):
        p.error('--delay 0..60, --hold 0.02..10, --rest 0..10 and --after 0..60 seconds; --nth 1 or more')
    if not os.path.isfile(a.ledger):
        p.error('no ledger at ' + a.ledger)
    mouse = None
    if a.frames or not a.no_press:
        vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
        if vm != '1':
            print('turn-press: refusing to press or picture the screen outside a virtual machine', file=sys.stderr)
            return 2
    if not a.no_press:
        mouse = Mouse()
        if not mouse.cg.CGPreflightPostEventAccess():
            print('turn-press: this process may not post events; nothing was pressed', file=sys.stderr)
            return 2
    first, last = a.points[0], a.points[-1]
    start = a.start or (first[0] + 70, first[1])
    if mouse:
        mouse.send(MOVED, start)
    frames = Frames(a.frames, a.region) if a.frames else None
    if frames:
        if a.region:  # small ones: the whole wait is wanted, as from the message to the end of its answer
            frames.keep()
        frames.start()
    follow = Follow(a.ledger)
    print(json.dumps({'armed_ms': round(time.time() * 1000), 'on': a.on}), flush=True)
    row = {} if a.on == 'now' else wait_for(follow, EVENTS[a.on], a.nth, a.timeout)
    if row is None:
        if frames:
            frames.done.set()
            frames.join(5)
        print('turn-press: no %s row within %g s; nothing was pressed' % (EVENTS[a.on], a.timeout), file=sys.stderr)
        return 1
    if frames:
        frames.keep()
    due = time.time() + a.delay
    if row.get('at'):
        due = max(time.time(), row['at'] / 1000 + a.delay)
    time.sleep(max(0, due - time.time() - APPROACH_S))
    if mouse:
        mouse.move(MOVED, start, first, min(APPROACH_S, max(0.01, due - time.time())))
    time.sleep(max(0, due - time.time()))
    follow.rows()
    down = time.time()
    if mouse:
        mouse.send(DOWN, first)
        if len(a.points) == 1:
            time.sleep(a.hold)
        for one, two in zip(a.points, a.points[1:]):
            mouse.move(DRAGGED, one, two, 0.4)
            time.sleep(a.rest)
        mouse.send(UP, last)
    up = time.time()
    during = [r.get('event') for r in follow.rows()]
    if mouse:
        time.sleep(0.15)
        mouse.move(MOVED, last, start, 0.1)
    if frames:
        time.sleep(a.after)
        frames.done.set()
        frames.join(5)
    print(json.dumps({'pressed': bool(mouse), 'on': a.on, 'event_ms': row.get('at'), 'thread': row.get('thread_id'),
                      'turn': row.get('turn_id'), 'down_ms': round(down * 1000), 'up_ms': round(up * 1000),
                      'points': a.points, 'rows_during': during, 'frames': len(frames.names) if frames else 0}), flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
