#!/usr/bin/env python3
"""conversation-walk.py's conversation file, turn matching and verdict, offline. The live walk is its own proof."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('conversation_walk', HERE / 'conversation-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)


def plan(value):
    with tempfile.TemporaryDirectory() as d:
        f = Path(d) / 'c.json'
        f.write_text(value if isinstance(value, str) else json.dumps(value))
        bad = walk.plan_problems(f)
        return bad, (None if bad else walk.steps_of(f))


def row(event, turn, at, **more):
    return dict(event=event, turn_id=turn, at=at, **more)


ROWS = [row('PromptReceived', 't1', 100, text='Alex', source='user'),
        row('AssistantDelta', 't1', 150, text='Nice to '), row('AssistantDelta', 't1', 160, text='meet you.'),
        row('TurnCompleted', 't1', 200)]


class Plan(unittest.TestCase):
    def test_strings_and_objects_are_steps_in_order(self):
        bad, steps = plan([{'press': 'Start the questions', 'expect_reply': True}, 'Alex', {'say': 'Hi'}])
        self.assertEqual(bad, [])
        self.assertEqual([(s['kind'], s['text'], s['expect_reply']) for s in steps],
                         [('press', 'Start the questions', True), ('say', 'Alex', True), ('say', 'Hi', True)])

    def test_a_press_expects_no_reply_unless_it_says_so(self):
        self.assertFalse(plan([{'press': 'Not now'}])[1][0]['expect_reply'])

    def test_refused_before_a_guest_is_booted(self):
        for bad in ([], {}, 'nope', [{}], [{'say': 'a', 'press': 'b'}], [{'say': ''}], [3],
                    [{'press': 'x', 'expect_reply': 'yes'}], [{'say': 'x', 'expect_reply': True}]):
            self.assertTrue(plan(bad)[0], bad)


class Turns(unittest.TestCase):
    def test_a_message_is_found_by_its_words_after_the_send(self):
        self.assertEqual(walk.find_turn(ROWS, 'say', 'Alex', 50), 't1')
        self.assertIsNone(walk.find_turn(ROWS, 'say', 'Alex', 100))  # the same words sent earlier
        self.assertIsNone(walk.find_turn(ROWS, 'say', 'Bob', 50))

    def test_waiting_for_rich_skips_an_app_notice_that_has_no_prompt(self):
        rows = ROWS + [row('ProactiveMessage', 'n1', 300, text='Your account has used 90% of this week.'),
                       row('PromptReceived', 't2', 400, text='{"from":"stu","text":"done"}'),
                       row('AssistantDelta', 't2', 450, text='Here is what we learned.'), row('TurnCompleted', 't2', 500)]
        self.assertEqual(walk.find_turn(rows, 'wait_for_rich', '900', 250), 't2')

    def test_an_app_notice_does_not_hold_the_next_step_but_an_open_reply_still_does(self):
        notice = ROWS + [row('ProactiveMessage', 'n1', 300, text='Your account has used 90% of this week.')]
        instance = object.__new__(walk.ConversationWalk)
        instance.ledger_rows = lambda: notice
        instance.wait_idle(0)  # returns: the only open turn is the notice
        instance.ledger_rows = lambda: notice + [row('PromptReceived', 't2', 400, text='next')]
        with self.assertRaises(walk.StepFailed):
            instance.wait_idle(0)

    def test_a_press_takes_the_first_turn_that_started_after_it(self):
        self.assertEqual(walk.find_turn(ROWS, 'press', 'Start the questions', 50), 't1')

    def test_the_record_carries_rich_s_whole_reply_and_the_closing_time(self):
        r = walk.turn_record(ROWS, 't1')
        self.assertEqual((r['state'], r['reply'], r['closed_at_ms']), ('completed', 'Nice to meet you.', 200))

    def test_an_unclosed_turn_is_open(self):
        self.assertEqual(walk.turn_record(ROWS[:3], 't1')['state'], 'open')

    def test_a_turn_carried_on_by_another_has_that_turns_answer(self):
        rows = ROWS[:2] + [row('TurnInterrupted', 't1', 170), row('TurnReplayed', 't1', 180, by_turn_id='t2')]
        self.assertEqual(walk.turn_record(rows, 't1')['state'], 'open')
        rows += [row('AssistantDelta', 't2', 190, text='Hello.'), row('TurnCompleted', 't2', 210)]
        self.assertEqual(walk.turn_record(rows, 't1'), {'state': 'completed', 'reply': 'Hello.', 'closed_at_ms': 210})


class AnswerLedger(unittest.TestCase):
    def test_walks_using_only_the_shared_pull_keep_the_ledger(self):
        with tempfile.TemporaryDirectory() as scratch, patch.object(walk.adopt_walk, 'guest', return_value='no'), \
                patch.object(walk.subprocess, 'run', return_value=Mock(returncode=0)) as run:
            scenario = Mock(vm='offline', out=Path(scratch), home='/home', data='/data', payload='/payload')
            walk.ConversationWalk.pull(scenario)
            self.assertIn(['/data/conversation-ledger.jsonl', str(scenario.out / 'ledger.jsonl')],
                          [call.args[0][-2:] for call in run.call_args_list if '--pull' in call.args[0]])

    def answer(self, tid, source='text', reply='Answer.', thread='chat', **fields):
        return [row('PromptReceived', tid, 101, thread_id=thread, source=source, **fields),
                row('AssistantDelta', tid, 102, text=reply), row('TurnCompleted', tid, 103)]

    def test_replay_chain_replaces_the_attempt_even_across_a_restart(self):
        rows = self.answer('one') + [row('TurnReplayed', 'one', 104, by_turn_id='two'),
                                     row('TurnReplayed', 'two', 105, by_turn_id='three'),
                                     row('AssistantDelta', 'three', 106, text='Answer.'),
                                     row('TurnCompleted', 'three', 107)]
        self.assertEqual(walk.answer_problems(rows), ([], []))
        failed, _ = walk.answer_problems(rows + self.answer('four', 'agent'))
        self.assertIn('three and four', failed[0])

    def test_separate_questions_notices_and_incomplete_turns_do_not_count_twice(self):
        first = self.answer('one', intake_id=1)
        for later in [self.answer('two', 'jam', intake_id=2), self.answer('two', 'agent', thread='other'),
                      self.answer('two', 'internal'), self.answer('two', pressed=True),
                      [row('ProactiveMessage', 'two', 104)], self.answer('two', 'agent', reply=' '),
                      self.answer('two', 'agent')[:-1] + [row('TurnInterrupted', 'two', 105)]]:
            self.assertEqual(walk.answer_problems(first + later), ([], []), later)
        self.assertTrue(walk.answer_problems(first + self.answer('two', reply='Different.', intake_id=1))[0])

    def test_failed_step_or_uncertain_followup_keeps_raw_ledger_without_printing_content(self):
        rows = self.answer('one') + self.answer('two', 'agent', reply='Private progress report.')
        data = b''.join(json.dumps(r).encode() + b'\n' for r in rows)
        for ok, raw, expected in ((True, data, 'REVIEW'), (False, data[:data.index(b'\n') + 1], 'PASS'),
                                  (True, data + b'{"partial"', 'FAIL')):
            with tempfile.TemporaryDirectory() as report, tempfile.TemporaryDirectory() as scratch, \
                    patch.dict(os.environ, RICHOS_WALK_REPORT=str(Path(report) / 'run.json')), \
                    patch.object(walk, 'final_ledger', return_value=raw), patch('builtins.print') as printed:
                self.assertEqual(walk.check_answers(Mock(out=Path(scratch)), ok), expected)
                saved = next(Path(report).glob('*.ledger.jsonl'))
                self.assertEqual(saved.read_bytes(), raw)
                self.assertEqual(saved.stat().st_mode & 0o777, 0o600)
                self.assertIn('PromptReceived', str(printed.call_args_list))
                self.assertNotIn('Private progress report.', str(printed.call_args_list))

    def test_missing_origin_or_unavailable_ledger_cannot_silently_pass(self):
        self.assertTrue(walk.answer_problems(self.answer('one')[1:])[1])
        with tempfile.TemporaryDirectory() as scratch, patch('builtins.print'), \
                patch.object(walk, 'final_ledger', side_effect=OSError('failed')):
            (Path(scratch) / 'ledger.jsonl').write_text(json.dumps(self.answer('stale')[0]))
            self.assertEqual(walk.check_answers(Mock(out=Path(scratch)), True), 'FAIL')

    def test_a_second_completed_answer_fails_and_survives_scratch_cleanup(self):
        with tempfile.TemporaryDirectory() as report, tempfile.TemporaryDirectory() as scratch:
            out = Path(scratch)
            plan_file = out / 'plan.json'
            plan_file.write_text('["Question"]')
            rows = [row('PromptReceived', 'first', 101, thread_id='chat', source='text', text='Question'),
                    row('AssistantDelta', 'first', 102, text='Answer.'),
                    row('TurnCompleted', 'first', 103),
                    row('PromptReceived', 'second', 110, thread_id='chat', source='agent', channel='work-status'),
                    row('AssistantDelta', 'second', 111, text='Answer.'),
                    row('TurnCompleted', 'second', 112)]
            ledger = ''.join(json.dumps(r) + '\n' for r in rows)
            scenario = Mock(steps=walk.steps_of(plan_file), records=[], out=out)
            scenario.clock.return_value = 100
            scenario.run_step.return_value = dict(turn='first', state='completed', reply='Answer.', kind='say')
            with patch.object(walk, 'ConversationWalk', return_value=scenario), \
                    patch.object(walk, 'final_ledger', return_value=ledger.encode()), \
                    patch.object(walk.sys, 'argv', ['walk', 'offline', '--conversation', str(plan_file), '--out', scratch]), \
                    patch.dict(os.environ, RICHOS_WALK_REPORT=str(Path(report) / 'test.json')), patch('builtins.print') as printed:
                self.assertEqual(walk.main(), 1)
            self.assertEqual(next(Path(report).glob('*.jsonl')).read_text(), ledger)
            for field in ('first', 'second', 'work-status', 'pressed', 'TurnCompleted'):
                self.assertIn(field, str(printed.call_args_list))


class Verdict(unittest.TestCase):
    say = {'kind': 'say', 'text': 'Alex', 'expect_reply': True}
    press = {'kind': 'press', 'text': 'Not now', 'expect_reply': False}

    def test_a_completed_reply_passes(self):
        self.assertIsNone(walk.verdict(self.say, dict(turn='t1', state='completed', reply='Hi', waited_s=5)))

    def test_a_message_with_no_turn_fails_but_a_press_with_none_passes(self):
        self.assertIn('no turn started', walk.verdict(self.say, dict(turn=None, waited_s=5)))
        self.assertIsNone(walk.verdict(self.press, dict(turn=None, waited_s=5)))

    def test_an_interrupted_or_empty_turn_fails(self):
        self.assertIn('interrupted', walk.verdict(self.say, dict(turn='t', state='interrupted', reply='x', waited_s=5)))
        self.assertIn('no text', walk.verdict(self.say, dict(turn='t', state='completed', reply=' ', waited_s=5)))


class Model(unittest.TestCase):
    """--model: chosen before the first message; a reply of Fable or a session on another model fails the walk."""
    LEAD = 'claude --agent rich-skills:rich --model '

    def run_walk(self, answered, processes=LEAD + 'opus', actor='rich', text='Answer.'):
        with tempfile.TemporaryDirectory() as scratch:
            out = Path(scratch)
            (out / 'plan.json').write_text('["Question"]')
            (out / 'native-projects').mkdir()
            (out / 'native-projects' / 's.jsonl').write_text(''.join(
                json.dumps({'agentSetting': 'rich-skills:' + actor, 'message': {
                    'model': m, 'id': m, 'role': 'assistant', 'content': [{'type': 'text', 'text': text}]}}) + '\n'
                for m in answered))
            order = []
            scenario = Mock(steps=walk.steps_of(out / 'plan.json'), records=[], out=out)
            scenario.clock.return_value = 100
            scenario.run_step.side_effect = lambda n, step: order.append('message') or dict(
                turn='t', state='completed', reply='Answer.', kind='say', waited_s=1)
            with patch.object(walk, 'ConversationWalk', return_value=scenario), \
                    patch.object(walk.app_model, 'choose', side_effect=lambda w, m, reopen: order.append((m, reopen)) or {}), \
                    patch.object(walk.app_model, 'guest', return_value=processes), \
                    patch.object(walk, 'check_answers', return_value='PASS'), patch('builtins.print'), \
                    patch.object(walk.sys, 'argv', ['walk', 'offline', '--conversation', str(out / 'plan.json'),
                                                    '--out', scratch, '--model', 'opus']):
                code = walk.main()
            self.assertEqual(order, [('opus', scenario.reopen), 'message'])
            return code

    def test_native_text_around_tools_and_spelling_changes(self):
        with tempfile.TemporaryDirectory() as scratch:
            contents = [{'type': 'text', 'text': 'On it!'}, {'type': 'tool_use', 'input': {'text': 'Hidden'}},
                        {'type': 'text', 'text': 'The colour is ready.'}]
            Path(scratch, 's.jsonl').write_text('\n'.join(json.dumps({
                'agentSetting': 'rich-skills:rich', 'message': {'role': 'assistant', 'model': 'claude-opus-5-6',
                                                              'content': [block]}}) for block in contents))
            for reply in ('On it!The colour is ready.', 'The color is ready.', 'On it!The color is ready.'):
                with self.subTest(reply=reply):
                    self.assertIsNone(walk.app_model.problem(scratch, 'opus', [{'reply': reply}])[1])
            for reply in ('Hidden', 'The size is ready.'):
                self.assertTrue(walk.app_model.problem(scratch, 'opus', [{'reply': reply}])[1])

    def test_the_model_is_chosen_first_and_only_its_replies_pass(self):
        self.assertEqual(self.run_walk(['claude-opus-5-6', 'claude-haiku-4-5']), 0)
        self.assertEqual(self.run_walk(['claude-opus-5-6', 'claude-fable-5']), 1)
        self.assertEqual(self.run_walk([]), 1)

    def test_a_session_started_on_another_model_fails_the_step(self):
        self.assertEqual(self.run_walk(['claude-opus-5-6'], self.LEAD + 'fable'), 1)

    def test_an_exited_process_needs_richs_actual_reply_in_the_native_transcript(self):
        self.assertEqual(self.run_walk(['claude-haiku-4-5'], ''), 1)
        self.assertEqual(self.run_walk(['claude-opus-5-6'], '', actor='stu'), 1)
        self.assertEqual(self.run_walk(['claude-opus-5-6'], '', text='A title'), 1)
        self.assertEqual(self.run_walk(['claude-opus-5-6'], ''), 0)


class Actors(unittest.TestCase):
    """The walk's actor step runs the committed reader over what it pulled and keeps its record."""
    def walk_out(self, d, helper_reads):
        out = Path(d)
        native = out / 'native-projects' / 'p'
        (native / 's1' / 'subagents').mkdir(parents=True)
        use = lambda cid, name, inp: {'timestamp': '2026-11-10T10:00:00Z', 'agentSetting': 'rich-skills:stu',
            'message': {'role': 'assistant', 'content': [{'type': 'tool_use', 'id': cid, 'name': name, 'input': inp}]}}
        res = lambda cid: {'timestamp': '2026-11-10T10:00:05Z', 'message': {'role': 'user', 'content': [
            {'type': 'tool_result', 'tool_use_id': cid, 'content': 'text'}]}}
        li = ('l1', 'mcp__richos_linkedin__read_profile', {'url': 'https://www.linkedin.com/in/ada/'})
        lead = [use('a1', 'Agent', {'subagent_type': 'richos-app-engine:reed'}), res('a1')]
        helper = [use(*li), res('l1')] if helper_reads else []
        if not helper_reads:
            lead += [use(*li), res('l1')]
        (native / 's1.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in lead))
        (native / 's1' / 'subagents' / 'agent-x.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in helper))
        (native / 's1' / 'subagents' / 'agent-x.meta.json').write_text(json.dumps({'agentType': 'richos-app-engine:reed', 'toolUseId': 'a1'}))
        return type('A', (), {'out': out, 'action': ['linkedin=mcp__richos_linkedin__read_profile'],
                              'expect': ['linkedin=specialist']})()

    def test_a_specialists_read_passes_and_is_kept_beside_the_walk(self):
        with tempfile.TemporaryDirectory() as d:
            a = self.walk_out(d, helper_reads=True)
            self.assertTrue(walk.actors(a))
            record = json.loads((a.out / 'actors.json').read_text())
            self.assertEqual(record['verdicts']['linkedin']['verdict'], 'PASS')
            self.assertEqual(record['records'][0]['actor'], 'reed')

    def test_stu_reading_it_himself_fails_the_walk(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertFalse(walk.actors(self.walk_out(d, helper_reads=False)))

    def test_each_new_accessibility_request_is_counted_and_denied_once(self):
        clicks = []
        fake = type('W', (), {'vm': 'g', 'clock': lambda s: 1794304800000.0, 'shot': lambda s, name: None,
                              'ax': lambda s, mode, *args, app=None: clicks.append((mode, args, app)) or
                              ([{'meta': True}, {'title': 'Deny'}] if mode == 'tree' else [])})()
        watcher = walk.AccessibilityRequests(fake, deny=True)
        for look in ('', '715', '715', '', '820', '820', '901', '901'):
            watcher.look(look.split())
        self.assertEqual([e['pids'] for e in watcher.seen], [['715'], ['820'], ['901']])  # 901 replaced 820 with no gap
        self.assertEqual([e['answered'] for e in watcher.seen], ['Deny', 'Deny', 'Deny'])
        self.assertEqual(watcher.seen[0]['words'], ['Deny'])
        self.assertEqual([c for c in clicks if c[0] == 'click'][0][2], 'universalAccessAuthWarn')

    def test_only_the_first_request_is_allowed_and_a_failed_step_stays_in_the_record(self):
        fake = type('W', (), {'vm': 'g', 'out': Path('/tmp'), 'clock': lambda s: 1794304800000.0, 'shot': lambda s, name: None,
                              'ax': lambda s, mode, *args, app=None: []})()
        asked = []
        watcher = walk.AccessibilityRequests(fake, deny=False, allow_after=0)
        watcher.allow_by_hand = lambda steps: (asked.append(steps), steps.append({'what': 'pressed Open System Settings'}))
        for look in ('715', '', '820'):
            watcher.look(look.split())
        self.assertEqual(len(asked), 1)
        self.assertEqual([e.get('steps') for e in watcher.seen], [[{'what': 'pressed Open System Settings'}], None])
        failing = walk.AccessibilityRequests(fake, deny=False, allow_after=0)

        def no_switch(steps):
            raise walk.StepFailed('no RichOS switch')
        failing.allow_by_hand = no_switch
        failing.look(['715'])
        self.assertEqual(failing.seen[0]['allow_failed'], 'no RichOS switch')
        given = walk.AccessibilityRequests(fake, deny=False, allow_after=0)
        given.allow_by_hand = lambda steps: setattr(given, 'allowed', True)
        given.look(['715'])
        never_asked = walk.AccessibilityRequests(fake, deny=False, allow_after=0)
        not_wanted = walk.AccessibilityRequests(fake, deny=False)
        with tempfile.TemporaryDirectory() as d:
            for requests, ends_well in ((failing, False), (given, True), (never_asked, False), (not_wanted, True)):
                requests.join = lambda timeout: None  # its thread was never started here
                self.assertEqual(requests.finish(Path(d)), ends_well)

    def test_a_stopped_job_whose_read_still_opens_a_browser_fails(self):
        for started, ends_well in ((False, True), (True, False)):
            did = []
            fake = type('W', (), {'vm': 'g', 'out': Path('/tmp'), 'clock': lambda s: 1794304800000.0, 'shot': lambda s, name: None,
                                  'ax': lambda s, mode, *args, app=None: [],
                                  'stop_job': lambda s: did.append('stopped') or {'title': 'Research'},
                                  'browser_starts': lambda s, seconds: started})()
            requests = walk.AccessibilityRequests(fake, deny=False, allow_after=0, stop_job=True)
            requests.allow_by_hand = lambda steps: (did.append('allowed'), setattr(requests, 'allowed', True))
            requests.look(['715'])
            self.assertEqual((did, requests.settled.is_set()), (['stopped', 'allowed'], True))
            requests.join = lambda timeout: None  # its thread was never started here
            with tempfile.TemporaryDirectory() as d:
                self.assertEqual(requests.finish(Path(d)), ends_well)

    def test_a_walk_whose_grant_failed_fails_although_rich_replied(self):
        for allowed, code in ((False, 1), (True, 0)):
            with tempfile.TemporaryDirectory() as scratch:
                out = Path(scratch)
                (out / 'plan.json').write_text('["Question"]')
                scenario = Mock(steps=walk.steps_of(out / 'plan.json'), records=[], out=out)
                scenario.prepare_site.return_value = 'http://127.0.0.1/in/x/'
                scenario.run_step.return_value = dict(turn='t', state='completed', reply='The read failed.', kind='say', waited_s=1)
                with patch.object(walk, 'ConversationWalk', return_value=scenario), \
                        patch.object(walk.AccessibilityRequests, 'start'), patch.object(walk.AccessibilityRequests, 'join'), \
                        patch.object(walk.AccessibilityRequests, 'allowed', allowed, create=True), \
                        patch.object(walk, 'check_answers', return_value='PASS'), patch('builtins.print'), \
                        patch.object(walk.sys, 'argv', ['walk', 'offline', '--conversation', str(out / 'plan.json'), '--out', scratch,
                                                        '--site', scratch, '--no-accessibility', '--allow-accessibility', '0']):
                    self.assertEqual(walk.main(), code)

    def test_the_request_is_up_only_when_accessibility_finds_its_deny_button(self):
        def present(found):
            def answer(s, title, app=None):
                if found is None:
                    raise walk.StepFailed('ax: no such process')
                return found and title == 'Deny' and app == 'universalAccessAuthWarn'
            return answer
        for found, up in ((True, True), (False, False), (None, False)):
            fake = type('W', (), {'present': present(found)})()
            self.assertEqual(walk.AccessibilityRequests(fake, deny=False).showing(), up, found)

    def test_a_read_before_the_walks_first_step_does_not_count(self):
        with tempfile.TemporaryDirectory() as d:
            a = self.walk_out(d, helper_reads=True)  # the read is at 10:00:00Z
            later = 1794304800000 + 60000  # 2026-11-10T10:01:00Z, guest ms
            self.assertEqual(walk.iso_utc(later), '2026-11-10T10:01:00.000Z')
            self.assertFalse(walk.actors(a, later))
            self.assertTrue(walk.actors(a, later - 120000))


class StepShot(unittest.TestCase):
    """--shot-each-step: a frame named for the step, and a frame that fails is named, never raised."""

    def test_a_frame_is_named_for_its_step(self):
        taken = []
        fake = type('W', (), {'shot': lambda s, name: taken.append(name)})()
        self.assertEqual(walk.ConversationWalk.step_shot(fake, 3), 'step-3.png')
        self.assertEqual(taken, ['step-3.png'])

    def test_a_failed_frame_is_reported_not_raised(self):
        def shot(s, name):
            raise walk.StepFailed('shot.sh: black frame')
        fake = type('W', (), {'shot': shot})()
        self.assertEqual(walk.ConversationWalk.step_shot(fake, 2), 'failed: shot.sh: black frame')


if __name__ == '__main__':
    unittest.main()
