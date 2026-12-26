"""Offline checks for delivery and overlap evidence in the signed VM walks."""
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))
import walk_receipts as proof  # noqa: E402


class Receipts(unittest.TestCase):
    def test_only_one_first_prompt_to_a_fresh_chat_counts(self):
        made = dict(event='ThreadCreated', thread_id='chat', entity_id='A', at=12)
        sent = dict(event='PromptReceived', thread_id='chat', turn_id='one', at=13)
        got = [('A', 'chat', 'one')]
        self.assertTrue(proof.first_prompt([made, sent], got, 'A', 11))
        for rows, receipts in (([made], []), ([made, sent], got * 2), ([made, sent], [('B', 'chat', 'one')]),
                               ([dict(made, at=9), sent], got), ([made, dict(sent, turn_id='old'), sent], got)):
            self.assertFalse(proof.first_prompt(rows, receipts, 'A', 11))

    def test_sum_has_to_arrive_during_work(self):
        rows = [dict(event='TurnStarted', turn_id='q', at=5), dict(event='TurnCompleted', turn_id='q', at=12)]
        for at in [4, 8, 12, 15]:
            sent = dict(event='PromptReceived', turn_id='sum', at=at)
            self.assertEqual(proof.overlapping(rows + [sent], 'q', 'sum'), at == 8)

    def test_clipped_rows_and_numbers_outside_the_conversation_do_not_count(self):
        for bottom in (880, 1030):
            area = dict(x=100, y=250, w=300, h=bottom - 250)
            for y in (868, 938):
                self.assertEqual(proof.inside(dict(x=101, y=y, w=250, h=24), area), y + 24 <= bottom)
            self.assertFalse(proof.inside(dict(x=550, y=350, w=20, h=20), area))

    def test_date_requires_the_matching_tool_result_in_this_session_and_turn(self):
        rows = [dict(event='PromptReceived', turn_id='t', text='Run date', at=1000),
                dict(event='TurnStarted', turn_id='t', session_id='here', at=1200),
                dict(event='TurnCompleted', turn_id='t', at=5000)]
        def event(role, second, **part):
            return dict(type=role, timestamp='1970-01-01T00:00:0%dZ' % second, message={'content': [part]})
        user = event('user', 2, type='text', text='Run date')
        bash = event('assistant', 3, type='tool_use', name='Bash', id='call', input={'command': 'date'})
        result = dict(type='tool_result', tool_use_id='call', content='Fri', is_error=False)
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / 'project' / 'here.jsonl'
            path.parent.mkdir()
            for messages, ok in (([user, bash, event('user', 4, **result)], True),
                                 ([user, event('assistant', 4, type='text', text='I did not run date')], False),
                                 ([user, bash, event('user', 4, **dict(result, is_error=True))], False),
                                 ([user, bash, event('user', 4, **dict(result, tool_use_id='other'))], False),
                                 ([user, bash, event('user', 6, **result)], False)):
                path.write_text(''.join(json.dumps(m) + '\n' for m in messages))
                self.assertEqual(bool(proof.date_receipt(rows, 't', root)), ok)

            for cmd in ('date +%Y', 'date "+%Y"', "/bin/date -u '+%Y'", 'date +%Y-%m-%d'):
                call = event('assistant', 3, type='tool_use', name='Bash', id='c', input={'command': cmd})
                for output, ok in [('2026', True), ('exit code 1', False), ('error 2026', False), ('', False)]:
                    receipt = event('user', 4, type='tool_result', tool_use_id='c', content=output)
                    path.write_text(''.join(json.dumps(m) + '\n' for m in [user, call, receipt]))
                    self.assertEqual(bool(proof.date_receipt(rows, 't', root)), ok)
        for cmd in ('echo date', 'date; true', 'date +%Y && true', 'date -s 1234', 'date "', 'date +%Y|cat'):
            self.assertFalse(proof.date_command(cmd))

    def test_switch_checks_the_selected_beta_thread_and_the_actual_overlap(self):
        spec = importlib.util.spec_from_file_location('place', HERE / 'place-and-text-walk.py')
        place = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(place)
        walk = Mock(beta='beta', beta_target='chosen', records=[], problems=[])
        walk.beta_chat.return_value = walk.heading.return_value = 'Brass'
        walk.box.return_value = ''
        walk.asked = 7
        walk.clock.return_value = 1
        walk.leave_at_once.return_value = ('out', 1, 1)
        walk.nodes.return_value = [dict(x=20, y=30, w=200, h=200)]
        rows = [dict(event='ThreadCreated', entity_id='acme', at=2, thread_id='new'),
                dict(event='PromptReceived', at=3, turn_id='a', thread_id='new'),
                dict(event='TurnStarted', at=4, turn_id='a'),
                dict(event='TurnCompleted', at=9, turn_id='a'),
                dict(event='PromptReceived', at=6, turn_id='b', thread_id='chosen')]
        walk.ledger_rows.return_value = rows
        def run(chat):
            walk.problems.clear()
            walk.got.side_effect = [[('acme', 'new', 'a')], [('beta', chat, 'b')]] * 3
            with unittest.mock.patch.object(place.time, 'sleep'), unittest.mock.patch.object(
                    place.conversation, 'turn_record', return_value=dict(state='completed', reply='14')):
                place.PlaceWalk.reply(walk)
        run('chosen')
        self.assertEqual(walk.problems, [])
        with self.assertRaises(place.StepFailed):
            run('different')
        rows[-1]['at'] = 10
        run('chosen')
        self.assertEqual(len(walk.problems), 3)

    def test_restart_checks_words_and_place_even_when_a_file_disappears(self):
        spec = importlib.util.spec_from_file_location('place', HERE / 'place-and-text-walk.py')
        place = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(place)
        walk = Mock(records=[], problems=[])
        walk.message.return_value = dict(chat='A', place=[('hello', 1)], box='draft', files=['Brief.txt'])
        walk.heading.return_value, walk.box.return_value = 'A', 'draft'
        walk.place.return_value, walk.tray.return_value = [('hello', 1)], []
        walk.until.return_value = False
        walk.judged_view.side_effect = lambda *args: place.PlaceWalk.judged_view(walk, *args)
        walk.a.slack = 12
        walk.a.release = False
        place.PlaceWalk.beta_(walk)
        self.assertEqual(walk.problems, [])
        walk.box.return_value = ''
        place.PlaceWalk.beta_(walk)
        self.assertEqual(len(walk.problems), 1)

        # The release walk still requires the requested chat. The draft is a diagnostic.
        walk.a.release = True
        walk.problems.clear()
        place.PlaceWalk.beta_(walk)
        self.assertEqual(walk.problems, [])
        walk.heading.return_value = 'B'
        place.PlaceWalk.beta_(walk)
        self.assertEqual(len(walk.problems), 1)

    def test_all_six_fast_starts_must_deliver(self):
        spec = importlib.util.spec_from_file_location('first', HERE / 'first-message-walk.py')
        first = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(first)
        walk = Mock(beta='beta', records=[], problems=[], fast_choices=0)
        walk.at_home.return_value = 100
        walk.sum.return_value = 'Question'
        walk.box.return_value = ''
        for n in range(6):
            walk.question_up.side_effect = [True, False]
            walk.since.side_effect = [[], [('Question', 'beta')] if n < 5 else []]
            with unittest.mock.patch.object(first.time, 'sleep'):
                first.FirstMessageWalk.asked_now(walk, str(n))
        self.assertEqual([call.args[0] for call in walk.choose_beta.call_args_list], ['click', 'tab', 'arrow'] * 2)
        self.assertEqual(len(walk.problems), 1)
        self.assertIn('5:', walk.problems[0])


if __name__ == '__main__':
    unittest.main()
