#!/usr/bin/env python3
"""hid-move.py - run IN THE GUEST: move the pointer the way a hardware mouse reports a move.

  hid-move.py X0,Y0 X1,Y1 [X2,Y2 ...] [--hz N] [--speed PX_PER_S] [--dry-run]

Posts mouse-moved events (no button) at the HID event tap (kCGHIDEventTap), where a real mouse's
reports enter the system, along the straight lines between the points: one report every 1/--hz
seconds (default 125, a plain USB mouse; 1000 is a gaming mouse) at --speed points per second
(default 400, an unhurried hand). Each report carries its own movement in the event's delta fields
(kCGMouseEventDeltaX and DeltaY, rounded with the remainder carried, so the deltas add up to the
distance exactly), as a mouse's do. Coordinates are the guest's screen points.

Why this exists: `pointer-drag.sh --hover` posts its moves from JavaScript for Automation at about
25 a second with the delta fields left at zero. A page that sums MouseEvent.movementX (the setup
sheet's teaching pointer stops after about 30 px of movement, nightly 128) reads those deltas, and
WebKit hands a page at most one mousemove per rendering update. A move whose reports come faster
than the display draws, as a real mouse's do, can only be judged with reports that come that fast
and carry deltas. Measured in the guest's Safari on the same 110-point move (nightly 128 walk): the
page's movementX added up to 0 from pointer-drag.sh (16 moves, every one zero), to 56 from this tool
at 125 reports a second and to 7 at 1000, because WebKit keeps only the last report of each frame.
Added with the nightly 128 walk.

Prints one JSON line: the reports posted, the rate asked for and the rate measured on the guest's
clock (time.time() at the first and the last report), the deltas' sums and the start and end
times. Exit 0 once posted; 2 when it cannot post (not a virtual machine, no CoreGraphics, no
permission to post events, a bad argument), with a sentence. It refuses to post anywhere but a
virtual machine.
"""
import argparse
import ctypes
import ctypes.util
import json
import math
import subprocess
import sys
import time

HID_TAP = 0
MOUSE_MOVED = 5
DELTA_X, DELTA_Y = 4, 5   # kCGMouseEventDeltaX, kCGMouseEventDeltaY


def point(text):
    try:
        x, y = (float(v) for v in text.split(','))
    except ValueError:
        raise argparse.ArgumentTypeError('a point is X,Y in screen points, such as 400,520: %r' % text)
    if not (math.isfinite(x) and math.isfinite(y)) or x < 0 or y < 0:
        raise argparse.ArgumentTypeError('a point is two non-negative numbers: %r' % text)
    return x, y


def plan(points, hz, speed):
    """Every report as (x, y, dx, dy): positions along the path, integer deltas whose sums are the
    path's net movement exactly (rounding remainders carried from one report to the next)."""
    step = speed / hz
    reports, carry_x, carry_y = [], 0.0, 0.0
    for (ax, ay), (bx, by) in zip(points, points[1:]):
        n = max(1, math.ceil(math.hypot(bx - ax, by - ay) / step))
        px, py = ax, ay
        for k in range(1, n + 1):
            x, y = ax + (bx - ax) * k / n, ay + (by - ay) * k / n
            carry_x += x - px
            carry_y += y - py
            dx, dy = round(carry_x), round(carry_y)
            carry_x -= dx
            carry_y -= dy
            reports.append((x, y, dx, dy))
            px, py = x, y
    return reports


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('points', nargs='+', type=point)
    p.add_argument('--hz', type=int, default=125)
    p.add_argument('--speed', type=float, default=400.0)
    p.add_argument('--dry-run', action='store_true', help='check the arguments and print what would be posted')
    try:
        a = p.parse_args(argv)
    except SystemExit as stop:
        return 2 if stop.code else 0
    if len(a.points) < 2:
        print('hid-move: a move needs at least two points (from, to)', file=sys.stderr)
        return 2
    if not 1 <= a.hz <= 1000:
        print('hid-move: --hz is a report rate of 1..1000 a second', file=sys.stderr)
        return 2
    if not 10 <= a.speed <= 20000:
        print('hid-move: --speed is 10..20000 points a second', file=sys.stderr)
        return 2
    reports = plan(a.points, a.hz, a.speed)
    said = {'posted': not a.dry_run, 'tap': 'hid', 'reports': len(reports), 'hz': a.hz, 'speed': a.speed,
            'sum_dx': sum(r[2] for r in reports), 'sum_dy': sum(r[3] for r in reports),
            'from': list(a.points[0]), 'to': list(a.points[-1])}
    if a.dry_run:
        print(json.dumps(said))
        return 0
    # Only ever inside the test guest: a pointer moved here on the operator's Mac would move his
    # (CEO ruling 65). kern.hv_vmm_present is 1 in a virtual machine.
    vm = subprocess.run(['sysctl', '-n', 'kern.hv_vmm_present'], capture_output=True, text=True).stdout.strip()
    if vm != '1':
        print('hid-move: refusing to move the pointer outside a virtual machine (kern.hv_vmm_present=%s)' % (vm or 'unknown'),
              file=sys.stderr)
        return 2
    path = ctypes.util.find_library('ApplicationServices')
    if not path:
        print('hid-move: CoreGraphics is not available here (run it in the macOS guest)', file=sys.stderr)
        return 2
    cg = ctypes.CDLL(path)
    vp = ctypes.c_void_p

    class CGPoint(ctypes.Structure):
        _fields_ = [('x', ctypes.c_double), ('y', ctypes.c_double)]

    cg.CGEventCreateMouseEvent.restype = vp
    cg.CGEventCreateMouseEvent.argtypes = [vp, ctypes.c_uint32, CGPoint, ctypes.c_uint32]
    cg.CGEventSetIntegerValueField.argtypes = [vp, ctypes.c_uint32, ctypes.c_int64]
    cg.CGEventSetFlags.argtypes = [vp, ctypes.c_uint64]
    cg.CGEventPost.argtypes = [ctypes.c_uint32, vp]
    # CGEventPost returns nothing: without the permission to post events the move is dropped silently.
    cg.CGPreflightPostEventAccess.restype = ctypes.c_bool
    if not cg.CGPreflightPostEventAccess():
        print('hid-move: this process may not post events (CGPreflightPostEventAccess is false); nothing was posted',
              file=sys.stderr)
        return 2
    cf = ctypes.CDLL(ctypes.util.find_library('CoreFoundation'))
    cf.CFRelease.argtypes = [vp]
    period = 1.0 / a.hz
    # The pointer is put on the first point first (one report with no delta, as a hand lifting and
    # setting the mouse down would not, so it is outside the timed run).
    ev = cg.CGEventCreateMouseEvent(None, MOUSE_MOVED, CGPoint(*a.points[0]), 0)
    if not ev:
        print('hid-move: CoreGraphics made no mouse event', file=sys.stderr)
        return 2
    cg.CGEventSetFlags(ev, 0)
    cg.CGEventPost(HID_TAP, ev)
    cf.CFRelease(ev)
    time.sleep(0.25)
    start = time.time()
    due = time.perf_counter()
    for x, y, dx, dy in reports:
        ev = cg.CGEventCreateMouseEvent(None, MOUSE_MOVED, CGPoint(x, y), 0)
        cg.CGEventSetFlags(ev, 0)
        cg.CGEventSetIntegerValueField(ev, DELTA_X, dx)
        cg.CGEventSetIntegerValueField(ev, DELTA_Y, dy)
        cg.CGEventPost(HID_TAP, ev)
        cf.CFRelease(ev)
        due += period
        wait = due - time.perf_counter()
        if wait > 0:
            time.sleep(wait)
    end = time.time()
    said.update({'start': round(start, 3), 'end': round(end, 3),
                 'measured_hz': round(len(reports) / (end - start), 1) if end > start else None})
    print(json.dumps(said))
    return 0


if __name__ == '__main__':
    sys.exit(main())
