#!/usr/bin/env python3
"""Exercise stacked notifications, failure and the raw AppleScript input boundary."""
import importlib.machinery
import importlib.util
from pathlib import Path
import sys
import unittest

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))
import walk_banners as banners

loader = importlib.machinery.SourceFileLoader('walk_osascript', str(TOOLS / 'guest-tools/osascript'))
spec = importlib.util.spec_from_loader(loader.name, loader)
osa = importlib.util.module_from_spec(spec)
loader.exec_module(osa)


class NotificationCenter:
    def __init__(self, cards, drawer=False):
        self.menu_x = 1466 if drawer else 1842
        self.cards = dict(cards)
        self.actions_sent = []

    def get(self, node, field):
        if node == 'app':
            return ['window'] if self.cards else []
        if node == 'window':
            return {'AXPosition': [0, 0], 'AXSize': [1680, 1050], 'AXChildren': ['permission sheet', 'scroll']}.get(field)
        if node == 'scroll':
            return {'AXRole': 'AXScrollArea', 'AXChildren': [*self.cards, 'menu']}.get(field)
        if node == 'menu':
            return {'AXRole': 'AXMenuButton', 'AXPosition': [self.menu_x, 335]}.get(field)
        if node in self.cards:
            return {'AXSubrole': banners.ALERT, 'AXIdentifier': node}.get(field)

    def actions(self, node):
        return self.cards[node]

    def perform(self, node, action):
        self.actions_sent.append((node, action))
        del self.cards[node]


class BannerInput(unittest.TestCase):
    def test_fresh_tree_after_each_close_and_no_banner_press(self):
        custom_close = 'Name:Close\nTarget:0x0\nSelector:(null)'
        ax = NotificationCenter([('one', ['AXPress', custom_close]), ('two', ['AXClose']),
                                 ('three', ['AXPress', 'AXDismiss'])])
        self.assertEqual(banners.dismiss(ax, 'app'), 3)
        self.assertEqual(ax.actions_sent, [('one', custom_close), ('two', 'AXClose'), ('three', 'AXDismiss')])
        self.assertEqual(banners.dismiss(ax, 'app'), 0)

    def test_open_notification_center_keeps_its_history(self):
        ax = NotificationCenter([('one', ['AXClose'])], drawer=True)
        self.assertEqual(banners.dismiss(ax, 'app'), 0)
        self.assertEqual(ax.actions_sent, [])

    def test_refusal_never_presses_a_banner_body(self):
        ax = NotificationCenter([('one', ['AXPress', 'Name:Show Details'])])
        with self.assertRaisesRegex(RuntimeError, 'no AX close action'):
            banners.dismiss(ax, 'app')
        self.assertEqual(ax.actions_sent, [])

    def test_apple_script_checks_before_each_action_in_a_sequence(self):
        script = ('tell application "System Events"\n'
                  'tell process "RichOS" to click button 1 of window 1\n'
                  'keystroke "text with \\"click here\\"" -- test text only\n'
                  'delay 0.2\n'
                  'key code 36\nend tell')
        guarded = osa.guarded(script)
        self.assertEqual(guarded.count('my dismissWalkBanners()'), 3)
        for action in ('tell process "RichOS"', 'keystroke "', 'key code 36'):
            self.assertIn('my dismissWalkBanners()\n' + action, guarded)

    def test_apple_script_checks_only_the_input_branch_of_an_inline_if(self):
        script = ('tell application "System Events"\n'
                  'if exists button "A then B" of window 1 then click button "C else D" of window 1 '
                  'else return "missing" -- else ignored\nend tell')
        guarded = osa.guarded(script)
        self.assertIn('then\nmy dismissWalkBanners()\nclick button "C else D" of window 1\n'
                      'else\nreturn "missing" -- else ignored\nend if\nend tell', guarded)
        self.assertEqual(guarded.count('my dismissWalkBanners()'), 1)

    def test_apple_script_checks_key_down_before_holding_the_modifier(self):
        script = 'tell application "System Events"\nkey down command\nkey up command\nend tell'
        guarded = osa.guarded(script)
        self.assertIn('my dismissWalkBanners()\nkey down command\nkey up command', guarded)
        self.assertEqual(guarded.count('my dismissWalkBanners()'), 1)

    def test_read_only_apple_script_leaves_banners_on_screen(self):
        script = ('-- click button 1\n'
                  'tell application "System Events" to get name of menu item "click"')
        self.assertEqual(osa.guarded(script), script)


if __name__ == '__main__':
    unittest.main()
