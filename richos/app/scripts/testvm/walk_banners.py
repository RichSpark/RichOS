"""Dismiss macOS banners just before a test guest sends input."""
import ctypes
import subprocess
import sys
import time

from ax import AX, GuestHost

ALERT = 'AXNotificationCenterAlert'
CLOSE_ACTIONS = {'Name:Close', 'Name:Clear', 'Name:Clear All'}


def drawer_open(ax, window, children):
    # The notification drawer exposes its Clear Notifications menu inside the
    # window. In banner mode the same menu is positioned beyond the display.
    origin = ax.get(window, 'AXPosition')
    size = ax.get(window, 'AXSize')
    if not origin or not size:
        return False
    for child in children:
        if ax.get(child, 'AXRole') == 'AXMenuButton':
            point = ax.get(child, 'AXPosition')
            if point and all(low <= value < low + length for value, low, length in zip(point, origin, size)):
                return True
    return False


def alerts(ax, app, deadline):
    found = []
    for window in ax.get(app, 'AXWindows') or []:
        pending = [window]
        while pending:
            if time.monotonic() >= deadline:
                raise TimeoutError('Notification Center did not finish answering')
            element = pending.pop()
            if ax.get(element, 'AXSubrole') == ALERT:
                found.append(element)
                continue
            children = ax.get(element, 'AXChildren') or []
            if children and ax.get(element, 'AXRole') == 'AXScrollArea' and drawer_open(ax, window, children):
                continue  # history may have the same AX alert subrole
            pending.extend(reversed(children))
    return found


def close_alert(ax, element):
    actions = ax.actions(element)
    for action in actions:
        if action in ('AXClose', 'AXDismiss') or action.split('\n', 1)[0] in CLOSE_ACTIONS:
            ax.perform(element, action)
            return
    for child in ax.get(element, 'AXChildren') or []:
        if ax.get(child, 'AXSubrole') == 'AXCloseButton':
            ax.perform(child, 'AXPress')
            return
    raise RuntimeError('a Notification Center banner has no AX close action')


def dismiss(ax, app, seconds=5):
    deadline = time.monotonic() + seconds
    closed = set()
    settle_until = 0
    while time.monotonic() < deadline:
        visible = alerts(ax, app, deadline)
        if not visible:
            if time.monotonic() >= settle_until:
                return len(closed)
        for alert in visible:
            ident = ax.get(alert, 'AXIdentifier')
            if not ident:
                raise RuntimeError('a Notification Center banner has no AX identifier')
            if ident not in closed:
                close_alert(ax, alert)
                closed.add(ident)
                # macOS removes an alert from AX while its disappearing view can
                # still intercept the original point. Allow that transition and
                # keep scanning in case another banner appears during it.
                settle_until = time.monotonic() + 0.4
                break  # closing one reflows the stack, so reacquire the elements
        else:
            time.sleep(0.05)
    raise TimeoutError(f'Notification Center banners still present after {len(closed)} close action(s)')


def main():
    try:
        vmm = subprocess.run(['/usr/sbin/sysctl', '-n', 'kern.hv_vmm_present'],
                             capture_output=True, text=True, check=True, timeout=1)
        if vmm.stdout.strip() != '1':
            raise RuntimeError('refusing to dismiss notifications outside the test guest')
        pid = GuestHost().target_pid('NotificationCenter', 0)
        if pid is None:
            print(0)
            return 0
        ax = AX()
        trusted = ax.AS.AXIsProcessTrusted
        trusted.restype, trusted.argtypes = ctypes.c_bool, []
        if not trusted():
            raise RuntimeError('guest process has no Accessibility grant')
        app = ax.application(pid)
        timeout = ax.AS.AXUIElementSetMessagingTimeout
        timeout.restype, timeout.argtypes = ctypes.c_int, [ax.vp, ctypes.c_float]
        if timeout(app.ref, 0.5) != 0:
            raise RuntimeError('could not bound Notification Center accessibility calls')
        print(dismiss(ax, app))
        return 0
    except (RuntimeError, OSError, TimeoutError, subprocess.SubprocessError) as exc:
        print(f'walk banners: {exc}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
