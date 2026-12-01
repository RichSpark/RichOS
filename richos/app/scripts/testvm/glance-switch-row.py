#!/usr/bin/env python3
"""The switch on the same row as a label, from ax.sh find --json lines on stdin.

  { ax.sh VM find --app 'System Settings' --role AXStaticText --value RichGlance --json
    ax.sh VM find --app 'System Settings' --role AXCheckBox --value 0 --json; } | glance-switch-row.py

Prints the center X,Y of the first AXCheckBox whose vertical middle is within 10 points of a label's
(every other node read is a label), ready for pointer-drag.sh. That is how System Settings' privacy
lists lay out an app's name and its switch. Exit 1 with a sentence when no label or no switch on its
row was read. Added with the nightly 129 walk (glance-browser-scroll-walk.sh grantlater), the second
walk to need it after richdesktop-walk.py's grant().
"""
import json
import sys


def main():
    if len(sys.argv) > 1:
        print(__doc__.strip())
        return 0 if sys.argv[1] in ('-h', '--help') else 2
    labels, switches = [], []
    for line in sys.stdin:
        line = line.strip()
        if not line.startswith('{'):
            continue
        node = json.loads(line)
        if node.get('meta') or not all(isinstance(node.get(k), (int, float)) for k in ('x', 'y', 'w', 'h')):
            continue
        if not node['w'] or not node['h']:
            continue
        (switches if node.get('role') == 'AXCheckBox' else labels).append(node)
    if not labels:
        print('no label was read, so there is no row to find a switch on', file=sys.stderr)
        return 1
    for label in labels:
        middle = label['y'] + label['h'] / 2
        for switch in switches:
            if abs(switch['y'] + switch['h'] / 2 - middle) < 10:
                print('%d,%d' % (round(switch['x'] + switch['w'] / 2), round(switch['y'] + switch['h'] / 2)))
                return 0
    print('no switch on the row of %r (%d switches read)' % (labels[0].get('value') or labels[0].get('title'), len(switches)),
          file=sys.stderr)
    return 1


if __name__ == '__main__':
    sys.exit(main())
