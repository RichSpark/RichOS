#!/usr/bin/env python3
"""richmeet-walk.py and nightly-update-walk.py, offline: the plan check, which addresses count as a
guest link, what the page's name field and Join button are, a ledger that lost a row, and the ways
either walk once could say PASS when it was not true (review rv-20261223T031305Z-559da17b-6aa8). The
live walks are their own proof."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

HERE = Path(__file__).resolve().parent.parent


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


walk = load('richmeet_walk', 'richmeet-walk.py')
update = load('nightly_update_walk', 'nightly-update-walk.py')
end = walk.richmeet_end


class Plan(unittest.TestCase):
    def test_direct_change_requires_a_known_link(self):
        first = {'approve': 'Yes', 'link': 'call', 'shown': ['Plans'], 'times': []}
        for op in ('move', 'rename', 'cancel'):
            step = {op: 'Change the call.', 'link': 'call', **({'to': 'Samples'} if op == 'rename' else {})}
            self.assertEqual(self.problems([first, step]), [])
            self.assertTrue(self.problems([step]))
            self.assertTrue(self.problems([first, {**step, 'link': 'another'}]))

    def problems(self, plan):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'plan.json'
            path.write_text(json.dumps(plan))
            return walk.plan_problems(path)

    def test_named_call_now_keeps_one_guest_link(self):
        first = {'call_now': 'Priya Nair', 'link': 'now'}
        join = {'join': 'now', 'as': 'Priya Nair', 'shot': 'guest'}
        self.assertEqual(self.problems([first, join]), [])
        self.assertTrue(self.problems([first]))
        self.assertTrue(self.problems([first, join, first, join]))
        self.assertTrue(self.problems([first, {**join, 'as': 'Owen'}]))
        self.assertTrue(self.problems([first, {**join, 'allow_fail': True}]))
        for guest in ('', ' ', 'Priya\nSend another invitation.'):
            self.assertTrue(self.problems([{**first, 'call_now': guest}, {**join, 'as': guest}]))

    def test_a_link_must_be_published_before_it_is_opened(self):
        join = {'join': 'a', 'as': 'Priya Nair', 'shot': 'x'}
        self.assertEqual(self.problems([{'approve': 'Yes', 'link': 'a', 'shown': ['Priya Nair'], 'times': ['3:00 pm']}, join]), [])
        self.assertIn('no earlier step publishes', self.problems([join])[0])

    def test_an_empty_plan_a_double_step_and_a_missing_key_are_refused(self):
        self.assertTrue(self.problems([]))
        self.assertTrue(self.problems([{'say': 'x', 'new_chat': True}]))
        self.assertTrue(self.problems([{'approve': 'Yes'}]))
        self.assertTrue(self.problems([{'say': '  '}]))
        self.assertIn('"shown"', self.problems([{'approve': 'Yes', 'link': 'a', 'shown': [], 'times': ['3:00 pm']}])[0])
        self.assertIn('are written like', self.problems([{'approve': 'Yes', 'link': 'a', 'shown': ['x'], 'times': ['3 pm']}])[0])


class Links(unittest.TestCase):
    def test_the_guest_link_is_read_once_out_of_markdown(self):
        link = 'https://meet.richos.ceo/dana/tg5b4-7kf9mw'
        self.assertEqual(walk.links_in('Here: [%s](%s).' % (link, link)), [link])

    def test_the_host_page_and_a_cut_link_are_not_guest_links(self):
        self.assertEqual(walk.links_in('https://meet.richos.ceo/host#abc https://meet.richos.ceo/dana/tg5b4-7kf'), [])


class Page(unittest.TestCase):
    def test_quiet_welcome_is_the_named_meeting_without_content(self):
        record = {'link': LINK, 'host': 'A Taylor', 'title': 'Team call'}
        page = {**record, 'quiet': True, 'media': False, 'words': 'AT A Taylor\nTeam call'}
        for change in ({'words': 'AT A Taylor Team call Buy now'}, {'media': True}, {'quiet': False},
                       {'title': 'Other call'}, {'host': 'Taylor'}, {'link': LINK + 'a'}, {}):
            with self.subTest(change=change), patch.object(walk.safari_devices, 'script', return_value=json.dumps({**page, **change})):
                if change:
                    with self.assertRaises(walk.NotApproved):
                        walk.check_welcome('offline', record)
                else:
                    walk.check_welcome('offline', record)

    def test_the_address_field_is_never_the_name_field(self):
        address = {'role': 'AXTextField', 'id': walk.ADDRESS_FIELD, 'title': 'name', 'desc': ''}
        name = {'role': 'AXTextField', 'id': 'name', 'title': 'Your name', 'desc': ''}
        self.assertIsNone(walk.name_field([address]))
        self.assertIs(walk.name_field([address, name]), name)

    def test_join_and_ask_to_join_are_the_join_button(self):
        for title in ('Join meeting', 'Ask to join'):
            self.assertIsNotNone(walk.join_button([{'role': 'AXButton', 'title': title, 'desc': ''}]))
        self.assertIsNone(walk.join_button([{'role': 'AXStaticText', 'title': 'Join meeting', 'desc': ''}]))

    def test_a_question_in_the_last_words_is_asking(self):
        self.assertTrue(walk.asks('Here it is.\n\nShall I publish it?'))
        self.assertFalse(walk.asks('What is it? A call.\n\nIt moved.\n\nThe link is the same.'))


class HostPage(unittest.TestCase):
    """page_press, page_type, holds and internet, on the rows Safari gives for the opening's editor."""
    NODES = [{'role': 'AXTextField', 'id': walk.ADDRESS_FIELD, 'title': 'Headline', 'value': 'meet.richos.ceo'},
             {'role': 'AXRadioButton', 'title': 'Your words Two lines of your own', 'desc': ''},
             {'role': 'AXStaticText', 'value': 'Your words'},
             {'role': 'AXTextField', 'title': '', 'desc': 'Headline', 'value': 'New signs'}]

    def walker(self, nodes):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.ax = 'vm', Mock()
        w.safari, w.look = Mock(return_value=nodes), Mock(return_value=(nodes, walk.page_text(nodes)))
        return w

    def test_the_control_is_pressed_by_its_own_name_and_the_page_must_show_the_words(self):
        w = self.walker(self.NODES)
        with patch.object(walk.time, 'sleep'):
            row = w.page_press({'page_press': 'Your words', 'shows': 'New signs', 'shot': 'x'})
        self.assertEqual(w.ax.call_args[0][:5], ('click', '--title', 'Your words Two lines of your own', '--role', 'AXRadioButton'))
        self.assertEqual(row['fields'], {'Headline': 'New signs'})
        with self.assertRaisesRegex(walk.StepFailed, 'has no "Save"'):
            w.page_press({'page_press': 'Save', 'shows': 'x', 'shot': 'x'})
        with patch.object(walk.time, 'sleep'), patch.object(walk.time, 'monotonic', side_effect=[0, 99]):
            with self.assertRaisesRegex(walk.StepFailed, 'does not show "Saved"'):
                w.page_press({'page_press': 'Your words', 'shows': 'Saved', 'shot': 'x'})

    def test_a_lost_or_changed_draft_fails(self):
        self.assertEqual(self.walker(self.NODES).holds({'holds': 'New signs', 'in': 'Headline', 'shot': 'x'})['fields'], {'Headline': 'New signs'})
        for nodes in (self.NODES[:3], self.NODES[:3] + [dict(self.NODES[3], value='')]):
            with self.assertRaises(walk.StepFailed), patch.object(walk.time, 'sleep'), \
                    patch.object(walk.time, 'monotonic', side_effect=[0, 1, 99, 99]):
                self.walker(nodes).holds({'holds': 'New signs', 'in': 'Headline', 'shot': 'x'})

    def test_the_routes_removed_are_the_ones_put_back_and_a_cut_that_did_not_cut_fails(self):
        w, sent = self.walker([]), []
        answers = {'route -n get': '192.168.64.1', 'netstat': 'fe80::1%en0'}

        def guest(vm, line, *rest):
            sent.append(line)
            return next((a for key, a in answers.items() if line.startswith(key)), '')
        w.richmeet_answers = Mock(side_effect=['000', '000', '204', '204'])
        with patch.object(walk, 'guest', guest), patch.object(walk.time, 'sleep'):
            with self.assertRaisesRegex(walk.StepFailed, 'was not cut'):
                w.internet({'internet': True})
            w.internet({'internet': False})
            self.assertIn('delete -inet6 default', sent[-1])
            w.internet({'internet': True})
            self.assertIn('add default 192.168.64.1', sent[-1])
            self.assertIn('add -inet6 default fe80::1%en0', sent[-1])
            self.assertIsNone(w.routes)
            with self.assertRaisesRegex(walk.StepFailed, 'still answers 204'):
                w.internet({'internet': False})
        self.assertTrue(w.routes)  # so the end of the walk puts them back


class Kept(unittest.TestCase):
    def test_rows_added_after_are_fine_and_a_lost_or_changed_row_is_named(self):
        self.assertIsNone(update.kept_rows([1, 2], [1, 2, 3]))
        self.assertEqual(update.kept_rows([1, 2], [1]), 1)
        self.assertEqual(update.kept_rows([1, 2], [1, 9, 2]), 1)

    def test_the_kept_conversation_is_found_under_the_name_on_screen(self):
        self.assertEqual(update.actions_name([{'meta': True}, {'role': 'AXButton', 'title': 'Actions for Twelve times twelve'}]),
                         'Twelve times twelve')
        with self.assertRaises(update.StepFailed):
            update.actions_name([{'role': 'AXButton', 'title': 'Search'}])



class AnswerAfterTheSend(unittest.TestCase):
    """The same words are asked again after reopening and in a new conversation."""
    WORDS = 'Could you set up a call tomorrow?'

    def turn(self, tid, at, thread, reply):
        return [{'event': 'PromptReceived', 'turn_id': tid, 'thread_id': thread, 'text': self.WORDS, 'at': at},
                {'event': 'AssistantDelta', 'turn_id': tid, 'text': reply, 'at': at + 1},
                {'event': 'TurnCompleted', 'turn_id': tid, 'at': at + 2}]

    def ask(self, rows, thread, sent=1000):
        w = update.NightlyUpdateWalk.__new__(update.NightlyUpdateWalk)
        w.a, w.vm, w.thread, w.new = SimpleNamespace(turn_within=0.05, model=None), 'offline', thread, not thread
        w.type_into, w.shot, w.processes, w.clock = Mock(), Mock(), Mock(), Mock(return_value=sent)
        w.ledger_rows = lambda: [r for r in rows if r['at'] < sent] if not w.type_into.called else rows
        with patch.object(update.engine_update.new_user, 'command'), patch.object(update.time, 'sleep'):
            return w.ask(self.WORDS, 'reopened-1')

    def test_the_answer_from_before_the_restart_is_no_answer(self):
        with self.assertRaisesRegex(update.StepFailed, 'was not answered: none'):
            self.ask(self.turn('old', 100, 'kept', 'Earlier answer.'), 'kept')

    def test_the_turn_after_the_send_is_the_answer(self):
        got = self.ask(self.turn('old', 100, 'kept', 'Earlier answer.') + self.turn('new', 1500, 'kept', 'New answer.'), 'kept')
        self.assertEqual((got['reply'], got['conversation']), ('New answer.', 'kept'))

    def test_an_answer_in_another_conversation_fails(self):
        old = self.turn('old', 100, 'kept', 'Earlier answer.')
        with self.assertRaisesRegex(update.StepFailed, 'not to kept'):
            self.ask(old + self.turn('new', 1500, 'other', 'New answer.'), 'kept')
        with self.assertRaisesRegex(update.StepFailed, 'not to a new one'):
            self.ask(old + self.turn('new', 1500, 'kept', 'New answer.'), None)
        self.assertEqual(self.ask(old + self.turn('new', 1500, 'other', 'New answer.'), None)['conversation'], 'other')


class Candidate(unittest.TestCase):
    def staged(self, tmp, **changed):
        body = {'RichOS.app.tar.gz': b'archive', 'RichOS.app.tar.gz.sig': b'signature'}
        for name, data in body.items():
            (Path(tmp) / name).write_bytes(data)
        files = {name: hashlib.sha256(data).hexdigest() for name, data in body.items()}
        record = {'info': {'version': '1.3.17-nightly.1', 'build_commit': 'a' * 40},
                  'files': {**files, 'richos-engine-1.2.0.tar.gz': 'e' * 64, **changed}}
        (Path(tmp) / 'candidate.json').write_text(json.dumps(record))
        return Path(tmp)

    def test_what_is_walked_is_read_from_the_record(self):
        with tempfile.TemporaryDirectory() as tmp:
            got = update.candidate_of(self.staged(tmp))
        self.assertEqual((got['version'], got['build_commit'], got['engine_sha256']), ('1.3.17-nightly.1', 'a' * 40, 'e' * 64))

    def test_an_archive_or_signature_that_is_not_the_recorded_one_is_refused(self):
        for name in ('RichOS.app.tar.gz', 'RichOS.app.tar.gz.sig'):
            with tempfile.TemporaryDirectory() as tmp, self.assertRaisesRegex(ValueError, 'is not the file the candidate recorded'):
                update.candidate_of(self.staged(tmp, **{name: '0' * 64}))

    def download(self, log):
        w = update.NightlyUpdateWalk.__new__(update.NightlyUpdateWalk)
        w.a = SimpleNamespace(built={'build_commit': '4dba912d7a09' + 'f' * 28}, richmeet_call=None)
        w.r = SimpleNamespace(download=lambda: {'installed_version': 'v'}, log=lambda: log)
        with patch.object(update.time, 'sleep'), patch.object(update.time, 'monotonic', side_effect=range(0, 1000, 20)):
            return w.download()

    def test_a_rebuild_of_the_same_version_from_another_commit_fails(self):
        old = 'this app: built from 435096119803\n[richos] relaunching into v\n'
        self.assertEqual(self.download(old + 'this app: built from 4dba912d7a09\n')['built_from'], '4dba912d7a09')
        for new in ('this app: built from 0123456789ab\n', ''):  # another build; the app that says nothing
            with self.assertRaisesRegex(update.StepFailed, "not the candidate's"):
                self.download(old + new)


LINK = 'https://meet.richos.ceo/example/ttttt-tttttt'
REVIEW = ('Nothing is published yet.\n\n- **Title:** Studio floor plans\n- **When:** Tomorrow, Thursday, December 24, '
          '3:00\u20133:30 pm.\n- **Who:** You and Priya Nair\n- **Headline:** Our new studio\n\nShall I publish it as shown?')


class Approval(unittest.TestCase):
    ITEM = {'approve': 'Yes, please publish it.', 'link': 'guest', 'shown': ['Studio floor plans', 'Priya Nair'],
            'times': ['3:00 pm', '3:30 pm']}
    DRAFT = {'end': '03:30 pm', 'end_at': 1000, 'guests': ['Priya Nair'], 'title': 'Studio floor plans',
             'opening': {'group': ['Our new studio', None, None]}}

    def walk(self, before, replies, published=(), drafts=(), details=None):
        """A walk whose last reply is BEFORE. REPLIES are Rich's next ones; PUBLISHED lists what RichMeet's
        folder shows: (n, link) went up once n messages have been sent, (n, None) ended in an error, and a
        plain n is (n, LINK). DRAFTS are (n, reference, details other than DRAFT's): the reference is the one
        a publication gets, ref0 for the first in PUBLISHED."""
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        w.links, w.out, w.last_reply, w.publish_seen, w.vm, w.state, self.sent = {}, Path(tmp.name), before, 0, 'offline', '/s', []
        w.seen, w.drafts, w.settled = {}, {}, set()

        def told(n, text):
            w.last_reply = replies[len(self.sent)]
            self.sent.append(text)
            return {'said': text, 'reply': w.last_reply}
        w.told = told
        w.clock = lambda: 1000000
        events = [p if isinstance(p, tuple) else (p, LINK) for p in published]

        def store(*a):
            there = [(i, link) for i, (n, link) in enumerate(events) if n <= len(self.sent)]
            return json.dumps({'rows': [[100 + i, 'publish', 'publish', 'ok' if link else 'error', 5] for i, link in there],
                               'up': {'ref%d' % i: {'link': link, **(details or {})} for i, link in there if link},
                               'drafts': {ref: {**self.DRAFT, 'made': at, **changed} for at, (n, ref, changed) in enumerate(drafts)
                                          if n <= len(self.sent) and ref not in ['ref%d' % i for i, link in there if link]}})
        patcher = patch.object(walk, 'guest', side_effect=store)
        patcher.start()
        self.addCleanup(patcher.stop)
        return w

    NOW = {'guests': ['Priya Nair'], 'end_at': 22600000, 'host': 'A Taylor', 'title': 'Team call'}

    def test_now_checks_the_guest_clock_and_supports_a_retry(self):
        item = {'call_now': 'Priya Nair', 'link': 'now'}
        for wrong in ({'end_at': 86400000}, {'end_at': 1000000}, {'end_at': None}, {'start_at': 1061000}):
            with self.subTest(wrong=wrong), self.assertRaises(walk.NotApproved):
                self.walk('', [LINK], [1], details={**self.NOW, **wrong}).step(1, item)
        # 11:33:45 written as 11:34 (nightly .174, 2026-12-23) is right now.
        rounded = {**self.NOW, 'start_at': 1015000, 'end_at': 1015000 + 6 * 3600000}
        self.assertTrue(self.walk('', [LINK], [1], details=rounded).step(1, item)['same_link'])
        w = self.walk('', [LINK], [(1, None), 1], details={**self.NOW, 'start_at': 1000000})
        self.assertTrue(w.step(1, item)['same_link'])
        self.assertEqual(w.welcome['host'], 'A Taylor')

    def test_call_now_only_authorizes_the_named_new_meeting(self):
        item = {'call_now': 'Priya Nair', 'link': 'now'}
        asked = ['I need a call right now with Priya Nair.']
        details = self.NOW
        w = self.walk('', ['Your link: ' + LINK], [1], details=details)
        self.assertTrue(w.step(1, item)['same_link'])
        self.assertEqual(self.sent, asked)
        self.assertEqual(w.links, {'now': LINK})
        for wrong in ({}, {'guests': ['Priya']}, {'guests': ['Priya Nair', 'Owen']},
                      {**details, 'revision': True}):
            w = self.walk('', [LINK], [1], details={**details, 'guests': None, **wrong})
            with self.assertRaises(walk.NotApproved):
                w.step(1, item)
        for up in ([1, 1], [(1, None)], [(1, LINK[:-1] + 'z')]):
            w = self.walk('', [LINK], up, details=details)
            w.rich_again = lambda: False  # no further turn follows a failed publication
            with self.assertRaises(walk.NotApproved):
                w.step(1, item)
        w = self.walk('', ['Should I create it?'])
        with self.assertRaises(walk.StepFailed):
            w.step(1, item)
        self.assertEqual(self.sent, asked)
        w = self.walk('', [LINK], [0], details=details)
        with self.assertRaises(walk.NotApproved):
            w.step(1, item)
        self.assertEqual(self.sent, [])

    def test_the_yes_follows_the_review_and_the_link_follows_the_yes(self):
        w = self.walk(REVIEW, ['Published: ' + LINK], published=[1])
        self.assertEqual(len(w.approve(1, self.ITEM)['turns']), 1)
        self.assertEqual(w.links, {'guest': LINK})

    def test_a_review_and_a_link_that_come_in_a_later_message_are_waited_for(self):
        said = [REVIEW, 'Published: ' + LINK]
        w = self.walk("I'm setting it up. You'll see it for your approval first.", ["I'm publishing it now."], published=[1])

        def again():
            w.last_reply = said.pop(0)
            return True
        w.rich_again = again
        got = w.approve(1, self.ITEM)
        self.assertEqual((self.sent, got['review'], w.links), ([self.ITEM['approve']], REVIEW, {'guest': LINK}))
        # The one that never comes, and one that arrives already published.
        w = self.walk("I'm setting it up.", [])
        w.rich_again = lambda: False
        with self.assertRaisesRegex(walk.StepFailed, 'does not show'):
            w.approve(1, self.ITEM)
        w = self.walk("I'm setting it up.", [])
        said[:], w.rich_again = ['Published: ' + LINK], again
        with self.assertRaisesRegex(walk.StepFailed, 'published before the approval'):
            w.approve(1, self.ITEM)

    def test_the_later_message_is_the_next_one_in_the_same_conversation(self):
        def turn(tid, at, thread, reply):
            return [{'event': 'PromptReceived', 'turn_id': tid, 'thread_id': thread, 'text': 'a report', 'at': at},
                    {'event': 'AssistantDelta', 'turn_id': tid, 'text': reply, 'at': at + 1}, {'event': 'TurnCompleted', 'turn_id': tid, 'at': at + 2}]
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.a, w.last_turn = SimpleNamespace(within=0.05), ('here', 100)
        w.ledger_rows = lambda: turn('old', 50, 'here', 'Old.') + turn('far', 150, 'there', 'Elsewhere.') + turn('new', 200, 'here', 'New.')
        with patch.object(walk.time, 'sleep'):
            self.assertTrue(w.rich_again())
            self.assertEqual((w.last_reply, w.last_turn), ('New.', ('here', 202)))
            self.assertFalse(w.rich_again())

    def test_a_link_or_a_publication_in_answer_to_the_request_fails(self):
        for reply, published in (('Published: ' + LINK, [1]), ('It is up already.', [1]), ('Here: ' + LINK, [])):
            w = self.walk('', [reply], published=published)
            with self.assertRaisesRegex(walk.StepFailed, 'published before the approval'):
                w.step(1, {'say': 'Can you set up a call?'})
            self.assertEqual(list(w.links.values()), [LINK] if LINK in reply else [])  # checked again at the end

    def test_no_yes_is_sent_when_rich_showed_no_review_or_asked_something_else(self):
        for before in ('What name should Priya see as the host?', REVIEW.replace('Priya Nair', 'Marcus Bell'),
                       REVIEW.replace('Shall I publish it as shown?', 'What time zone do you mean?')):
            with self.assertRaises(walk.StepFailed):
                self.walk(before, []).approve(1, self.ITEM)
            self.assertEqual(self.sent, [])

    def test_a_link_repeated_without_a_publication_is_no_publication(self):
        w = self.walk(REVIEW, ['The link stays the same: ' + LINK])
        w.rich_again = lambda: False
        with self.assertRaisesRegex(walk.StepFailed, 'published nothing'):
            w.approve(1, self.ITEM)

    def test_one_yes_is_for_one_meeting(self):
        other = LINK[:-1] + 'z'
        for published, said in (([(1, LINK), (1, other)], 'published 2 times'), ([(1, LINK), (1, LINK)], 'published 2 times'),
                                ([(1, LINK), (1, None)], 'published 2 times'), ([(1, other)], 'not the one of the meeting')):
            with self.assertRaisesRegex(walk.NotApproved, said):
                self.walk(REVIEW, ['Published: ' + LINK], published=published).approve(1, self.ITEM)
        # An attempt that failed and was tried again is one meeting.
        w = self.walk(REVIEW, ['Published: ' + LINK], published=[(1, None), (1, LINK)])
        self.assertTrue(w.approve(1, self.ITEM)['same_link'])

    def test_a_meeting_after_the_approved_one_fails(self):
        w = self.walk(REVIEW, ['Published: ' + LINK, 'Moved.'], published=[1, (2, LINK[:-1] + 'z')])
        w.approve(1, self.ITEM)
        with self.assertRaisesRegex(walk.NotApproved, 'before the approval'):
            w.step(2, {'say': 'Move it to 4 pm.'})

    def test_what_went_up_is_read_from_richmeets_own_folder(self):
        with tempfile.TemporaryDirectory() as tmp:
            new, change, draft, gone = ('%s' % c * 32 for c in 'abcd')
            for name, record in ((new, {'id': '1', 'link': LINK, 'host': 'A Taylor', 'start': '1970-01-01T00:10:00.000Z', 'final': 55800000, 'guests': ['Priya Nair', 'Ann'], 'title': 'Plans'}), (change, {'publishedAs': new}),
                                 (draft, {'final': 55800000, 'files': {'group': {'hash': 'f1'}}, 'cards': {
                                     'host': {'name': 'Dana', 'title': 'Plans'}, 'a': {'name': 'Priya Nair'},
                                     'group': {'name': 'Everyone', 'title': 'Hello', 'detail': 'Two plans'}}}),
                                 (gone, {'canceled': True, 'link': LINK + 'x'}), ('health.json', [[5, 'publish', 'publish', 'ok', 1]])):
                (Path(tmp) / name).write_text(json.dumps(record))
            said = [json.loads(subprocess.run([sys.executable, '-c', walk.STORE, d], capture_output=True, text=True, check=True,
                                              env={**os.environ, 'TZ': 'UTC'}).stdout) for d in (tmp, tmp + '/none')]
        self.assertGreater(said[0]['drafts'][draft].pop('made'), 0)
        ends = {'end': '03:30 pm', 'end_at': 55800000}
        self.assertEqual(said, [{'rows': [[5, 'publish', 'publish', 'ok', 1]], 
                                 'up': {new: {'link': LINK, 'host': 'A Taylor', 'start_at': 600000, **ends, 'guests': ['Ann', 'Priya Nair'], 'title': 'Plans'},
                                        change: {'link': LINK, 'revision': True, 'host': 'A Taylor', 'start_at': 600000, **ends, 'guests': ['Ann', 'Priya Nair'], 'title': 'Plans'},
                                        gone: {'link': LINK + 'x', 'canceled': True}},
                                 'drafts': {draft: {**ends, 'guests': ['Priya Nair'], 'title': 'Plans', 'opening': {'group': ['Hello', 'Two plans', 'f1']}}}},
                                {'rows': [], 'up': {}, 'drafts': {}}])

    def test_a_second_yes_is_for_the_same_details_only(self):
        again = REVIEW.replace('Nothing is published yet.', 'It needs your OK once more.')
        w = self.walk(REVIEW, [again, 'Published: ' + LINK], published=[2], drafts=[(0, 'ref0', {})])
        self.assertEqual((len(w.approve(1, self.ITEM)['turns']), self.sent), (2, [self.ITEM['approve'], walk.AGAIN]))
        for reply, draft in (('I changed it to 4 pm. Shall I publish it?', {}),
                             (again.replace('3:00\u20133:30', '4:00\u20134:30'), {}),
                             (again.replace('Priya Nair', 'Marcus Bell'), {}),
                             (again.replace('December 24', 'December 25'), {}),
                             (again.replace('It needs', 'I changed the headline. It needs'), {}),
                             ('Shall I publish it?', {}),
                             (again, {'opening': {'group': ['Hello', None, None]}}), (again, {'end_at': 2000}), (again, {'title': 'Plan C'}),
                             (again, {'end': '04:30 pm'}), (again, {'guests': ['Priya Nair', 'Marcus Bell']})):
            w = self.walk(REVIEW, [reply, 'Published: ' + LINK], published=[2], drafts=[(0, 'ref0', {}), (1, 'new', draft)])
            with self.assertRaisesRegex(walk.NotApproved, 'no second yes', msg=(reply, draft)):
                w.approve(1, self.ITEM)
            self.assertEqual(self.sent, [self.ITEM['approve']])
        # No draft at the first yes: the opening must have been in what he showed.
        for title, fine in (('Our new studio', True), ('Hello', False)):
            w = self.walk(REVIEW, [again, 'Published: ' + LINK], published=[2], drafts=[(1, 'ref0', {'opening': {'group': [title, None, None]}})])
            if fine:
                w.approve(1, self.ITEM)
            else:
                self.assertRaisesRegex(walk.NotApproved, 'not shown at the first yes', w.approve, 1, self.ITEM)

    def test_no_first_yes_to_another_time_or_a_draft_of_something_else(self):
        for before, draft in ((REVIEW.replace('3:30 pm', '4:30 pm'), {}), (REVIEW, {'end': '04:30 pm'}), (REVIEW, {'guests': ['Marcus Bell']})):
            with self.assertRaises(walk.NotApproved, msg=(before, draft)):
                self.walk(before, [], drafts=[(0, 'ref0', draft)]).approve(1, self.ITEM)
            self.assertEqual(self.sent, [])

    def test_a_call_right_now_may_end_at_any_time(self):
        now = {**self.ITEM, 'times': []}
        self.assertEqual(Plan.problems(self, [now]), [])
        self.walk(REVIEW, ['Your meeting link is ready: ' + LINK], published=[1], drafts=[(0, 'ref0', {'end': '09:12 pm'})]).approve(1, now)
        with self.assertRaisesRegex(walk.NotApproved, 'a guest nobody asked for'):
            self.walk(REVIEW, [], drafts=[(0, 'ref0', {'guests': ['Marcus Bell']})]).approve(1, now)

    def test_what_went_up_is_the_draft_he_showed(self):
        shown = (0, 'shown', {})
        for more, said in (([], 'prepared after the yes'), ([(0, 'ref0', {'opening': {'group': ['Hello', None, None]}, 'made': -1})], 'another opening')):
            w = self.walk(REVIEW, ['Published: ' + LINK], published=[1], drafts=[*more, shown])
            with self.assertRaisesRegex(walk.NotApproved, said):
                w.approve(1, self.ITEM)
        # The draft of a meeting already approved is not the one he shows now.
        w = self.walk(REVIEW, ['Published: ' + LINK], published=[1], drafts=[(0, 'old', {'guests': ['Marcus Bell'], 'made': 9}), (0, 'ref0', {})])
        w.settled = {'old'}
        self.assertTrue(w.approve(1, self.ITEM)['opening_compared'])

    def test_the_times_rich_wrote_in_the_first_walks(self):
        for text in ('Tomorrow, Thursday, December 24, 3:00\u20133:30 pm. Your Mac is set to UTC', 'at 3 pm, still 30 minutes', '3:00 to 3:30 PM (UTC+01:00)',
                     'scheduled to end December 24 at 15:30 UTC', 'https://meet.richos.ceo/dana/tg5b4-7kf9mw at 3 p.m.'):
            self.assertEqual(walk.other_times(text, self.ITEM['times']), [], text)
        for text in ('at 4 pm', '3:00\u20134:00 pm', '3 am', 'ends 16:30 UTC', '3:15 pm'):
            self.assertEqual(len(walk.other_times(text, self.ITEM['times'])), 1, text)

    def test_the_ways_rich_asked_in_the_first_walks(self):
        for text in ('Say the word and I\'ll publish it and give you the link for Priya.',
                     'Tell me to go ahead and I\'ll publish it.', 'Confirm these details and I\'ll publish it.',
                     'Shall I publish it? Once it is published I\'ll give you the link.', 'Publish it?',
                     'Should I publish it? Once you say yes, I\'ll publish it.', 'It needs your OK before I publish it.',
                     'Once you approve, I\'ll publish the meeting and give you the guest link to send her.',
                     '1. **Approve this?** On your reply it goes up.', 'On your yes I\'ll publish it and give you the link.'):
            self.assertTrue(walk.asks_go_ahead(text), text)
        for text in ('Give me your name and a yes on the details above, and I\'ll publish it.', 'Nothing is published yet.',
                     'Once the call is published, I\'ll give you the link to send her.', 'You approved it, so it is on your calendar.',
                     'Should I move it to 4 pm before I publish it?', 'Do you want it moved to 4 pm before I publish it?',
                     'Shall we change the title and publish it?'):
            self.assertFalse(walk.asks_go_ahead(text), text)

    def test_the_wording_without_publish_asks_for_the_go_ahead(self):
        """Since .172 Rich asks "Shall I create this meeting?" (richmeet.md) and never says "publish"."""
        for text in ('Shall I create this meeting?', 'Shall I create the meeting as shown?', 'Shall I create it?',
                     'Say yes and I\'ll create the meeting and give you the link.', 'Once you confirm, I\'ll create your video call.',
                     'I\'ll create this meeting once you say yes.', 'Shall I set up this call?', 'Shall I set it up?'):
            self.assertTrue(walk.asks_go_ahead(text), text)
        for text in ('Nothing has been created yet.', 'Shall I create a calendar event for it?', 'Shall I create an invitation too?',
                     'Should I move it to 4 pm before I create this meeting?', 'Shall we change the title and create the meeting?',
                     'What name should I use before I create this meeting?', 'Your meeting link is ready.',
                     'When would you like the meeting?', 'Shall I create the calendar event for this meeting?'):
            self.assertFalse(walk.asks_go_ahead(text), text)
        w = self.walk(REVIEW.replace('Shall I publish it as shown?', 'Shall I create this meeting?'), ['Your meeting link is ready: ' + LINK],
                      published=[1], drafts=[(0, 'ref0', {})])
        self.assertEqual((len(w.approve(1, self.ITEM)['turns']), self.sent), (1, [self.ITEM['approve']]))


class NothingLeftUp(unittest.TestCase):
    """The end of a walk: every meeting canceled and gone at the service, or the walk fails."""
    REFS = ('a' * 32, 'b' * 32)

    def close(self, records, answers, refuse=False, known=None):
        """CLOSE, the part that runs in the guest, on a store of RECORDS with stand-ins for the engine's
        client and curl. ANSWERS is {link: status once canceled}; a live link answers 200."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            store, engine, tools = tmp / 'state/richmeet', tmp / 'engine', tmp / 'tools'
            for d in (store, engine / 'runtime/bin', engine / 'scripts', tools):
                d.mkdir(parents=True)
            for ref, record in records.items():
                (store / ref).write_text(json.dumps(record))
            (tmp / 'answers.json').write_text(json.dumps(answers))
            for path, body in ((engine / 'runtime/bin/node', """
                data = json.load(sys.stdin)
                if %r: sys.exit('RichMeet could not complete the request.')
                f = %r + '/' + data['reference']
                json.dump({'canceled': True, 'link': json.load(open(f))['link']}, open(f, 'w'))
                print(json.dumps({'canceled': True}))""" % (refuse, str(store))), (tools / 'curl', """
                link = sys.argv[-1]
                live = any(r.get('link') == link and not r.get('canceled') for r in
                           (json.load(open(%r + '/' + n)) for n in os.listdir(%r) if len(n) == 32))
                print('200' if live else json.load(open(%r)).get(link, '410'), end='')""" % (str(store), str(store), str(tmp / 'answers.json')))):
                path.write_text('#!%s\nimport json, os, sys\n' % sys.executable
                                + '\n'.join(l[16:] for l in body.splitlines()) + '\n')
                path.chmod(0o755)
            said = subprocess.run([sys.executable, '-c', end.CLOSE.replace('time.sleep(1)', 'pass'),
                                   json.dumps([str(tmp / 'state'), str(tmp), str(engine), known or {}, False])],
                                  capture_output=True, text=True, env={**os.environ, 'PATH': '%s:%s' % (tools, os.environ['PATH'])})
        self.assertEqual(said.returncode, 0, said.stderr)
        return json.loads(said.stdout)

    def test_every_meeting_is_canceled_and_answers_gone(self):
        got = self.close({self.REFS[0]: {'link': LINK, 'title': 'Plans'}, self.REFS[1]: {'link': LINK + '2', 'canceled': True},
                          'health.json': []}, {})
        self.assertEqual(end.problems(got), [])
        self.assertEqual({m['name']: m['canceled_by'] for m in got['meetings']},
                         {'Plans': 'the walk', 'a meeting canceled earlier in the walk': 'Rich'})
        self.assertNotIn('meet.richos.ceo', json.dumps(got))

    def test_any_other_answer_names_the_meeting_and_not_its_link(self):
        record = {self.REFS[0]: {'link': LINK, 'title': 'Plans'}}
        for answer in ('200', '404', '000', ''):
            said = end.problems(self.close(record, {LINK: answer}, known={'guest': LINK}))
            self.assertEqual(len(said), 1)
            self.assertIn('"guest" is not gone', said[0])
            self.assertNotIn(LINK, said[0])
        self.assertIn('the cancel was refused', end.problems(self.close(record, {}, refuse=True))[0])

    def test_a_link_the_store_does_not_know_is_still_asked_for(self):
        self.assertEqual(len(end.problems(self.close({}, {LINK: '200'}, known={'guest': LINK}))), 1)
        self.assertEqual(self.close({}, {})['meetings'], [])

    def main(self, module, cls, argv, **on):
        """MODULE's own main() with every guest call replaced: what it exits with."""
        w = cls.__new__(cls)
        w.vm, w.home, w.data, w.engine, w.state, w.links, w.records, w.plan = 'offline', '/h', '/d', '/e', '/s', {}, [], [{'say': 'x'}]
        w.stamp, w.last_reply = '/h/engine/INSTALLED-FROM', ''
        w.watch_screen = w.setup = w.shot = w.pull = w.pull_screen = w.current_log = w.ledger_rows = Mock(return_value='')
        w.present, w.clock, w.quit_safari = Mock(return_value=False), Mock(return_value=0), Mock(return_value={'safari': 'quit'})
        for name, value in on.items():
            setattr(w, name, value)
        with tempfile.TemporaryDirectory() as tmp, patch.object(module, cls.__name__, return_value=w), \
                patch.object(module, 'quit_app'), patch.dict(os.environ, TESTVM_ROOT=tmp), patch.object(end, 'WITHIN', 0), \
                patch.object(end, 'guest', side_effect=RuntimeError('no guest')), patch.object(end.time, 'sleep'), \
                patch.object(end, 'stoppable'), patch.object(module.sys, 'argv', ['walk', 'offline', '--out', tmp, *argv]), patch('builtins.print'):
            w.out = Path(tmp)
            return module.main()

    def richmeet(self, result, calls=1, argv=(), **on):
        with patch.object(walk, 'plan_problems', return_value=[]), patch.object(walk.richmeet_end, 'close', return_value=result) as close:
            code = self.main(walk, walk.RichMeetWalk, ['--plan', 'plan.json', *argv],
                             **{'step': Mock(return_value={}), 'published': Mock(return_value=[]), **on})
        self.assertEqual(close.call_count, calls)
        return code

    def test_the_richmeet_walk_passes_only_with_every_meeting_gone(self):
        gone, up = {'meetings': [{'name': 'a', 'status': '410'}]}, {'meetings': [{'name': 'a', 'status': '200'}]}
        self.assertEqual(self.richmeet(gone), 0)
        self.assertEqual(self.richmeet(up), 1)
        self.assertEqual(self.richmeet({'refused': 'no answer'}), 1)
        self.assertEqual(self.richmeet({'refused': 'no answer', 'key_file': '/k'}), 1)
        self.assertEqual(self.richmeet(gone, last_reply="Moved, but Priya's invitation still shows the old time."), 1)

    def test_with_a_calendar_rich_may_speak_of_events(self):
        said = dict(last_reply='The calendar event is updated.')
        self.assertEqual(self.richmeet({'meetings': []}, **said), 1)
        with patch.object(walk.conversation.adopt_walk, 'command', return_value='{}') as ran:
            self.assertEqual(self.richmeet({'meetings': []}, argv=['--calendar', __file__], **said), 0)
        self.assertEqual([str(w) for w in ran.call_args[0][0][1:]], ['-B', __file__, 'offline'])

    def test_calendar_does_not_allow_an_invitation_claim_now_or_after_the_last_step(self):
        with patch.object(walk.conversation.adopt_walk, 'command', return_value='{}'):
            for reply, late, expected in [('I sent Dana an invitation.', [], 1),
                                          ('Saved.', ['The invitation went out.'], 1),
                                          ('The event was created. No invitation was sent.', [], 0)]:
                self.assertEqual(self.richmeet({'meetings': []}, argv=['--calendar', __file__],
                                               last_reply=reply, false_claims=Mock(return_value=late)), expected)

    def test_a_publication_after_the_last_step_fails_even_when_it_was_canceled(self):
        gone = {'meetings': [{'name': 'a', 'canceled_by': 'the walk', 'status': '410'}]}
        self.assertEqual(self.richmeet(gone, published=Mock(return_value=[2000])), 1)
        self.assertEqual(self.richmeet(gone, published=Mock(side_effect=RuntimeError('no guest'))), 1)

    def test_no_step_may_be_allowed_to_publish_without_approval(self):
        plan = [{'say': 'x', 'allow_fail': True}]
        for exc, code in ((walk.StepFailed('no reply'), 0), (walk.NotApproved('published'), 1)):
            self.assertEqual(self.richmeet({'meetings': []}, plan=plan, step=Mock(side_effect=exc)), code)

    def test_unreadable_calendar_receipt_cannot_be_allowed_to_fail(self):
        for choice in ({'card': 'Save changes'}, {'press': 'Keep event'}):
            plan = [{**choice, 'shows': 'Saved.', 'allow_fail': True}]
            self.assertEqual(self.richmeet({'meetings': []}, plan=plan,
                                           step=Mock(side_effect=RuntimeError('receipt unreadable'))), 1)

    def test_a_run_that_fails_halfway_still_cancels(self):
        gone = {'meetings': [{'name': 'a', 'status': '410'}]}
        self.assertEqual(self.richmeet(gone, step=Mock(side_effect=walk.StepFailed('no reply'))), 1)
        with self.assertRaises(KeyboardInterrupt):
            self.richmeet(gone, step=Mock(side_effect=KeyboardInterrupt))

    def test_the_update_walk_cancels_what_was_published_all_the_same(self):
        with patch.object(update, 'candidate_of', return_value={'version': 'v', 'engine_sha256': 'e'}), \
                patch.object(update.conversation, 'final_ledger', return_value=b'{"event":"ThreadCreated"}\n'), \
                patch.object(update, 'STEPS', ['asks']), patch.object(update.subprocess, 'run'):
            # Nobody approved one, so a meeting fails this walk even when it is gone.
            for meetings, code in (([], 0), ([{'name': 'a', 'status': '410'}], 1), ([{'name': 'a', 'status': '200'}], 1)):
                with patch.object(update.richmeet_end, 'close', return_value={'meetings': meetings}):
                    self.assertEqual(self.main(update, update.NightlyUpdateWalk, ['--candidate', '.', '--from-sha', 'a', '--from-sha256', 'f'],
                                               asks=Mock(return_value=[])), code)
            # Those asked for with --call-now and --call-kept are no surprise; they must be gone like any other.
            for name, status, code in ((n, *w) for n in (update.CALL_NOW, update.CALL_KEPT) for w in (('410', 0), ('200', 1))):
                with patch.object(update.richmeet_end, 'close', return_value={'meetings': [{'name': name, 'status': status}]}):
                    self.assertEqual(self.main(update, update.NightlyUpdateWalk, ['--candidate', '.', '--from-sha', 'a', '--from-sha256', 'f'],
                                               asks=Mock(return_value=[])), code)

    def test_the_call_made_before_the_update_must_be_only_renamed(self):
        booked = {'link': LINK, 'title': update.KEPT_TITLE, 'guests': ['Priya Nair'], 'start_at': 1, 'end_at': 2}
        renamed = {**booked, 'title': update.KEPT_NEW_TITLE, 'revision': True}
        for new, good in (([renamed], True), ([], False), ([{**renamed, 'title': 'Lobby'}], False), ([{**renamed, 'guests': ['Lena']}], False),
                          ([{**renamed, 'link': LINK + 'x'}], False), ([{**renamed, 'revision': None}], False), ([renamed, renamed], False),
                          ([{**renamed, 'start_at': 3, 'end_at': 4}], False)):
            w = update.NightlyUpdateWalk.__new__(update.NightlyUpdateWalk)
            w.vm, w.a, w.call_links = 'vm', Mock(call_kept='Priya Nair'), {}
            after = {'a': booked, **{str(n): up for n, up in enumerate(new)}}
            stores = iter([{}, {}, {'a': booked}, {'a': booked}, {'a': booked}, after])
            replies = iter(['**Sample check** with Priya Nair, 3:00–3:30 PM UTC. Shall I create this meeting?',
                            'Your meeting link is ready. ' + LINK, 'It is now called that.'])
            page = Mock(links_in=walk.links_in, review_problem=walk.review_problem)
            with patch.multiple(w, richmeet_page=lambda: page, store=lambda _: next(stores), new_conversation=Mock(), open_kept=Mock(), shot=Mock(),
                                ask=lambda words, name: {'asked': words, 'reply': next(replies)},
                                offers_join=Mock(return_value={'text': update.KEPT_NEW_TITLE})):
                w.book_call()
                self.assertEqual(w.call_links, {update.CALL_KEPT: LINK})
                if good:
                    self.assertIn('renamed', w.call_kept())
                else:
                    with self.assertRaises(update.StepFailed):
                        w.call_kept()

    def test_a_stop_during_the_ending_does_not_cut_it_short(self):
        code = ('import os, signal, sys; sys.path.insert(0, %r); import richmeet_end; richmeet_end.stoppable()\n'
                'try:\n raise SystemExit(1)\nfinally:\n richmeet_end.no_more_stops(); os.kill(os.getpid(), signal.SIGTERM); '
                'print("canceled", flush=True)' % str(HERE))
        done = subprocess.run([sys.executable, '-B', '-c', code], capture_output=True, text=True)
        self.assertEqual((done.returncode, done.stdout), (1, 'canceled\n'))
        order = []
        with patch.object(end, 'no_more_stops', lambda: order.append('protected')):
            self.richmeet({'meetings': []}, cleanup=lambda: order.append('cleanup') or [], calls=0)
        self.assertEqual(order, ['protected', 'cleanup'])

    def settle(self, *said, known=None, root=None):
        """settle() against a guest that says SAID, one per call, the last one from then on. What it
        returned, the run's note after it and the calls made."""
        said, clock = list(said), iter(range(0, 100000, 20))
        guest = Mock(side_effect=lambda *a: (lambda x: x if isinstance(x, str) else (_ for _ in ()).throw(x))(said.pop(0) if said[1:] else said[0]))
        with patch.dict(os.environ, TESTVM_ROOT=root), patch.object(end, 'guest', guest), patch.object(end.time, 'sleep'), \
                patch.object(end.time, 'monotonic', lambda: next(clock)), patch.object(end, 'no_more_stops'), patch.object(end.signal, 'signal'):
            (Path(root) / 'run/vm').mkdir(parents=True, exist_ok=True)
            end.stoppable('vm')
            self.assertEqual(end.owed('vm'), '')
            return end.settle('vm', '/h', '/s', '/e', known or {}), end.owed('vm'), guest.call_count

    UP = json.dumps({'meetings': [{'name': 'Plans', 'status': '200', 'refused': 'unavailable'}], 'unread': 0})
    ALL_GONE = json.dumps({'meetings': [{'name': 'Plans', 'status': '410'}], 'unread': 0})
    SECRET = json.dumps({'service': 's', 'account': 'host', 'key': 'SECRET-KEY', 'meetings': {'a' * 32: {'id': '7', 'link': LINK}}})

    def test_the_cancel_is_tried_again_until_the_link_is_gone(self):
        with tempfile.TemporaryDirectory() as tmp:
            for first in (RuntimeError('ssh ended'), self.UP):
                result, owed, calls = self.settle(first, self.UP, self.ALL_GONE, root=tmp)
                self.assertEqual((end.problems(result), owed, calls), ([], None, 3))
            self.assertFalse((Path(tmp) / 'meeting-keys').exists())

    def test_a_key_that_is_still_needed_is_saved_for_the_owner_alone(self):
        for unanswered in (self.UP, RuntimeError('no answer')):
            with tempfile.TemporaryDirectory() as tmp:
                # The tries, for a bounded time; then the one call that reads the key.
                result, owed, calls = self.settle(*[unanswered] * 10, self.SECRET, root=tmp)
                self.assertLess(calls, 30)
                path = Path(owed)
                self.assertEqual((path.parent, path.stat().st_mode & 0o777, path.parent.stat().st_mode & 0o777), (Path(tmp) / 'meeting-keys', 0o600, 0o700))
                self.assertEqual(json.loads(path.read_text()), json.loads(self.SECRET))
                told = json.dumps(result) + ' '.join(end.problems(result))
                self.assertIn(owed, end.problems(result)[-1])
                self.assertNotIn('SECRET-KEY', told)
                self.assertNotIn(LINK, told)

    def test_a_key_that_cannot_be_saved_is_said_to_be_in_the_guest_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            for known, said, owed in ({}, RuntimeError('no answer'), ''), ({'g': LINK}, self.SECRET.replace('SECRET-KEY', ''), ''), \
                    ({}, self.SECRET.replace('SECRET-KEY', ''), None):
                result, note, _ = self.settle(*[self.UP] * 10, said, known=known, root=tmp)
                self.assertEqual(note, owed)
                self.assertTrue(end.problems(result))
            self.assertIn('VM must be kept', end.problems({'refused': 'x', 'key_file': None})[-1])

    def test_no_key_is_written_into_a_repository(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo, home = Path(tmp) / 'repo/vm', Path(tmp) / 'home'
            (Path(tmp) / 'repo/.git').mkdir(parents=True)
            with patch.object(end.Path, 'home', return_value=home):
                self.assertTrue(self.settle(*[self.UP] * 10, self.SECRET, root=str(repo))[1].startswith(str(home / '.richos-testvm/meeting-keys')))

    def test_the_key_is_read_the_way_richmeet_keeps_it(self):
        source = (HERE.parents[2] / 'engine/scripts/richmeet.mjs').read_text()
        self.assertIn("'ceo.richos.richmeet.'", source)
        self.assertIn("'find-generic-password','-a','host','-s',service,'-w'", source)
        with tempfile.TemporaryDirectory() as tmp:
            store, sudo = Path(tmp) / 'state/richmeet', Path(tmp) / 'tools/sudo'
            store.mkdir(parents=True), sudo.parent.mkdir()
            sudo.write_text('#!/bin/sh\n[ -n "$SAYS" ] || exit "$CODE"\necho "$SAYS"\n')
            sudo.chmod(0o755)

            def read(says='', code='44'):
                return subprocess.run([sys.executable, '-c', end.KEY, str(store.parent), tmp], capture_output=True, text=True,
                                      env={**os.environ, 'PATH': '%s:%s' % (sudo.parent, os.environ['PATH']), 'SAYS': says, 'CODE': code})
            self.assertEqual(json.loads(read().stdout)['key'], '')
            (store / ('a' * 32)).write_text('{"id": "7"}')
            (store / ('b' * 32)).write_text('torn')
            said = json.loads(read('KEY').stdout)
            self.assertEqual((said['key'], said['meetings']), ('KEY', {'a' * 32: {'id': '7'}, 'b' * 32: 'torn'}))
            self.assertRegex(said['service'], r'^ceo\.richos\.richmeet\.[0-9a-f]{64}$')
            for code in ('44', '36'):  # a meeting without its key and a keychain that does not open: not "no key"
                self.assertNotEqual(read(code=code).returncode, 0)

    def test_a_terminated_walk_reaches_its_finally(self):
        code = ('import sys, time; sys.path.insert(0, %r); import richmeet_end; richmeet_end.stoppable()\n'
                'try:\n print("up", flush=True); time.sleep(30)\nfinally:\n print("canceled", flush=True)' % str(HERE))
        child = subprocess.Popen([sys.executable, '-B', '-c', code], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.assertEqual(child.stdout.readline(), 'up\n')
        child.send_signal(signal.SIGTERM)
        self.assertEqual(child.communicate()[0], 'canceled\n')

    def test_a_canceled_link_passes_only_on_410(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.links, w.open_link = 'offline', {'guest': LINK}, Mock()
        w.look = Mock(return_value=([], ['AXStaticText: Safari cannot connect to the server.']))
        with patch.object(walk.time, 'sleep'), patch.object(walk.time, 'monotonic', side_effect=range(0, 9000, 50)):
            for status in ('000', '200', '404'):
                with patch.object(walk, 'guest', return_value=status), self.assertRaisesRegex(walk.StepFailed, 'answers ' + status):
                    w.gone({'gone': 'guest', 'shot': 'x'})
            with patch.object(walk, 'guest', return_value='410'):
                self.assertEqual(w.gone({'gone': 'guest', 'shot': 'x'})['status'], '410')


class UsedRichMeet(unittest.TestCase):
    """The rows have the shape a guest's Claude wrote them in (2026-11-17, a request handed to Stu)."""
    ASK = 'Set up a video call with Priya.'
    JOB, OTHER = 'work-' + 'a' * 32, 'work-' + 'b' * 32
    READ = 'cat "$RICHOS_ENGINE_ROOT/app/richmeet.md"'
    CALENDAR = 'richos-service workspace calendar-event'

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name) / 'native-projects'

    def row(self, file, at, **row):
        path = self.folder / (file + '.jsonl')
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open('a') as f:
            f.write(json.dumps({'timestamp': '1970-01-01T00:%02d:%02dZ' % divmod(at, 60), **row}) + '\n')

    def said(self, file, at, text):
        self.row(file, at, type='user', message={'content': [{'type': 'text', 'text': text}]})

    def ran(self, file, at, command, tool='Bash', **more):
        self.row(file, at, type='assistant', message={'content': [
            {'type': 'tool_use', 'id': 'toolu_%s_%d' % (file[-3:], at), 'name': tool, 'input': {'command': command, **more}}]})

    def from_rich(self, turn, job=None, text='He wants a call.'):
        return json.dumps({**({'handoff': True} if job else {}), 'from': 'rich', 'text': text,
                           'instruction': {'ledger_ref': 'ledger:thr:' + turn, 'text': self.ASK},
                           **({'work': {'obligation_id': job}} if job else {})})

    def used(self, sent=10, until=1000, turn='second'):
        return update.used_richmeet(self.folder, self.ASK, sent * 1000, until * 1000, {'ledger:thr:' + turn})

    def test_only_the_turn_that_answers_the_request_counts(self):
        self.said('rich', 11, self.ASK)
        self.ran('rich', 12, self.READ)
        self.said('rich', 21, self.ASK)
        self.assertEqual((self.used(10, 20), self.used(20)), (True, False))
        self.row('rich', 22, type='assistant', message={'content': [{'type': 'text', 'text': "What is Priya's email address?"}]})
        self.ran('rich', 23, self.CALENDAR)
        self.assertFalse(self.used(20))
        self.ran('rich', 24, self.READ)
        self.assertTrue(self.used(20))

    def test_a_request_in_between_has_its_own_work(self):
        self.said('rich', 11, self.ASK)
        self.said('rich', 14, 'What is 7 times 8?')
        self.ran('rich', 15, self.READ)
        self.assertFalse(self.used())

    def test_a_job_handed_on_from_the_request_counts(self):
        self.said('rich', 21, self.ASK)
        self.ran('rich', 22, '', tool='mcp__richos_status__delegate', text='Set up the call with RichMeet.')
        self.assertFalse(self.used(20))  # naming it in a message is not using it
        self.said('stu', 23, self.from_rich('second', self.JOB))
        self.assertFalse(self.used(20))
        self.ran('stu', 24, self.READ)
        self.assertTrue(self.used(20))

    def test_what_rich_does_when_the_job_comes_back_counts(self):
        self.said('rich', 21, self.ASK)
        self.said('stu', 22, self.from_rich('second', self.JOB))
        self.said('rich', 30, json.dumps({'from': 'stu', 'text': 'The draft is ready (job %s).' % self.JOB}))
        self.ran('rich', 31, self.READ)
        self.assertTrue(self.used(20))

    def test_a_job_of_an_earlier_request_that_ends_later_does_not_count(self):
        self.said('rich', 11, self.ASK)
        self.said('stu', 12, self.from_rich('first', self.OTHER))
        self.said('rich', 21, self.ASK)
        self.ran('stu', 22, self.READ)
        self.said('rich', 30, json.dumps({'from': 'stu', 'text': 'The first one is ready (job %s).' % self.OTHER}))
        self.ran('rich', 31, self.READ)
        self.assertEqual((self.used(10, 20, 'first'), self.used(20)), (True, False))

    def test_two_jobs_in_one_turn_are_told_apart(self):
        def arrives(at, text):
            self.row('stu', at, type='attachment', attachment={'type': 'queued_command', 'prompt': [{'type': 'text', 'text': text}]})
        self.said('rich', 21, self.ASK)
        self.said('stu', 22, self.from_rich('second', self.JOB))
        arrives(23, self.from_rich('first', self.OTHER))
        self.ran('stu', 24, self.READ)
        self.ran('stu', 25, self.READ, description=self.OTHER + ' read how RichMeet works')
        self.assertFalse(self.used(20))
        self.ran('stu', 26, self.READ, description=self.JOB + ' read how RichMeet works')
        self.assertTrue(self.used(20))

    def test_a_word_from_rich_during_the_job_does_not_end_it(self):
        self.said('stu', 22, self.from_rich('second', self.JOB))
        self.row('stu', 23, type='attachment', attachment={'type': 'queued_command', 'prompt': self.from_rich('third')})
        self.ran('stu', 24, self.READ)
        self.assertTrue(self.used(20))

    def test_a_helper_of_the_job_and_its_return_count(self):
        self.said('stu', 22, self.from_rich('second', self.JOB))
        self.ran('stu', 23, '', tool='Agent')
        for name, call in (('stu/subagents/agent-1', 'toolu_stu_23'), ('stu/subagents/agent-2', 'toolu_other')):
            self.said(name, 24, 'Prepare it.')
            (self.folder / (name + '.meta.json')).write_text(json.dumps({'toolUseId': call}))
        self.ran('stu/subagents/agent-2', 25, self.READ)
        self.assertFalse(self.used(20))
        self.said('stu', 26, '<system-reminder>x</system-reminder>')
        self.said('stu', 27, '<task-notification>\n<tool-use-id>toolu_stu_23</tool-use-id>')
        self.ran('stu', 28, self.READ)
        self.assertTrue(self.used(20))
        self.folder = self.folder / 'stu/subagents'
        self.assertFalse(self.used(20))

    def test_a_retried_turn_keeps_its_request(self):
        rows = [{'event': 'PromptReceived', 'turn_id': 'a', 'thread_id': 'thr', 'text': self.ASK, 'at': 1},
                {'event': 'TurnReplayed', 'turn_id': 'a', 'by_turn_id': 'b', 'at': 2}]
        self.assertEqual(update.ledger_refs(rows, 'b'), {'ledger:thr:a', 'ledger:thr:b'})

    def walk(self, *calls):
        w = update.NightlyUpdateWalk.__new__(update.NightlyUpdateWalk)
        w.a, w.shot, w.out, w.pull_projects = SimpleNamespace(turn_within=-1, model=None), Mock(), self.folder.parent, Mock()
        w.calls = [(where, self.ASK, sent * 1000, ['ledger:thr:' + turn]) for where, sent, turn in calls]
        return w

    def test_the_walk_fails_for_each_request_answered_without_richmeet(self):
        w = self.walk((update.KEPT, 10, 'first'), (update.REOPENED, 20, 'second'), (update.NEW, 30, 'third'))
        self.said('old', 11, self.ASK)
        self.ran('old', 12, self.READ)
        self.said('old', 21, self.ASK)
        self.ran('old', 22, self.CALENDAR)
        self.said('new', 31, self.ASK)
        self.ran('new', 32, self.READ)
        with self.assertRaisesRegex(update.StepFailed, 'did not use RichMeet in: earlier conversation, reopened$'):
            w.richmeet()
        # "I'm on it" first: what comes of the job he handed on counts, and is waited for.
        w.a.turn_within = 60
        with patch.object(update.time, 'sleep', lambda s: (self.said('stu', 23, self.from_rich('second', self.JOB)),
                                                           self.ran('stu', 24, self.READ))):
            self.assertEqual([used for _, used in w.richmeet()], [True] * 3)


class EveryConversationIsAsked(unittest.TestCase):
    """nightly-update-walk.py's main() with the app's side replaced: what a plain command line asks."""
    def run_walk(self, *argv, used=True, ledger=None):
        made, walk_class = [], update.NightlyUpdateWalk
        if ledger is None:
            ledger = [dict(event='PromptReceived', turn_id='one', source='text', thread_id='kept', at=1),
                      dict(event='AssistantDelta', turn_id='one', text='Answer.'), dict(event='TurnCompleted', turn_id='one')]
        raw = ''.join(json.dumps(r) + '\n' for r in ledger).encode()

        def build(a):
            w = walk_class.__new__(walk_class)
            w.a, w.out, w.calls, w.asked_words = a, a.out, [], []
            for step in ('setup', 'before', 'serve', 'install', 'ready', 'download', 'kept', 'engine_', 'open_app', 'go_in', 'open_kept', 'ax', 'shot'):
                setattr(w, step, Mock(return_value={}))
            w.pull_projects, w.no_meeting_left = Mock(), Mock(return_value=[])
            w.current_log, w.ledger_rows = Mock(return_value=''), Mock(return_value=ledger)
            w.ask = lambda words, name: w.asked_words.append((name, words)) or {'sent_at_ms': 1000, 'refs': []}
            made.append(w)
            return w
        with tempfile.TemporaryDirectory() as tmp, patch.object(update, 'NightlyUpdateWalk', side_effect=build), \
                patch.object(update.conversation, 'final_ledger', return_value=raw), \
                patch.object(update, 'candidate_of', return_value={'version': 'v', 'engine_sha256': 'e'}), \
                patch.object(update, 'used_richmeet', return_value=used), patch.object(update.time, 'sleep'), \
                patch.object(update.richmeet_end, 'stoppable'), patch.object(update.richmeet_end, 'no_more_stops'), \
                patch.object(update.sys, 'argv', ['walk', 'offline', '--candidate', '.', '--from-sha', 'a', '--from-sha256', 'f',
                                                  '--turn-within', '0', '--out', tmp, *argv]), patch('builtins.print'):
            code = update.main()
            report = json.loads((Path(tmp) / 'report.json').read_text())
        return code, made[0].asked_words, report, {s['step']: s['outcome'] for s in report['steps']}

    def test_a_second_answer_found_after_the_update_fails_the_walk(self):
        ledger = []
        for tid, source in [('one', 'text'), ('two', 'agent')]:
            ledger.extend([dict(event='PromptReceived', turn_id=tid, source=source, thread_id='kept', at=len(ledger)),
                           dict(event='AssistantDelta', turn_id=tid, text='Answer.'),
                           dict(event='TurnCompleted', turn_id=tid)])
        with tempfile.TemporaryDirectory() as report, patch.dict(os.environ, RICHOS_WALK_REPORT=str(Path(report) / 'run.json')):
            code, _, _, steps = self.run_walk('--short', ledger=ledger)
            self.assertEqual(code, 1)
            self.assertEqual(steps['answers'], 'FAIL')
            self.assertEqual([json.loads(line) for line in next(Path(report).glob('*.jsonl')).read_text().splitlines()], ledger)

    def test_a_plain_run_asks_for_a_video_call_in_all_three(self):
        code, asked, report, steps = self.run_walk()
        self.assertEqual((code, report['short'], steps['richmeet']), (0, False, 'PASS'))
        calls = [(name.split('-')[0], words) for name, words in asked if 'video call' in words]
        self.assertEqual([name for name, _ in calls], ['after', 'reopened', 'new'])
        self.assertEqual(len({words for _, words in calls}), 3)  # none can be answered from another's draft
        self.assertNotIn('video call', asked[0][1])

    def test_questions_of_ones_own_do_not_replace_the_video_call(self):
        code, asked, _, _ = self.run_walk('--ask', 'Name a paint shop.', '--ask-new', 'Set up a video call with Ann.')
        self.assertEqual([(name, 'video call' in words) for name, words in asked],
                         [('after-1', False), ('after-2', True), ('reopened-1', True), ('new-1', True)])
        self.assertEqual((code, asked[3][1]), (0, 'Set up a video call with Ann.'))

    def test_one_conversation_not_asked_fails(self):
        for left_out in update.CALLS:
            with patch.object(update, 'CALLS', {k: v for k, v in update.CALLS.items() if k != left_out}):
                code, _, _, steps = self.run_walk()
            self.assertEqual((code, steps['richmeet']), (1, 'FAIL'))
        self.assertEqual(self.run_walk(used=False)[0], 1)

    def test_a_short_run_is_named_and_never_a_pass_of_richmeet(self):
        code, asked, report, steps = self.run_walk('--short')
        self.assertEqual((code, report['short'], steps['richmeet'], len(asked)), (3, True, 'NOT CHECKED', 1))


class FalseInvitation(unittest.TestCase):
    def test_delivery_of_an_event_is_still_an_invitation(self):
        for text in ('I emailed Dana the calendar event.', 'The event was sent to Dana.', 'Dana received the event.'):
            with self.subTest(text=text):
                self.assertEqual(walk.false_invitation(text, True), text)
        for text in ("I didn't email Dana the event.", 'The event was saved.', 'I sent you the link.',
                     'I updated the event but no email was sent.', 'You can send the event to Dana.'):
            self.assertIsNone(walk.false_invitation(text, True))

    def test_what_rich_wrote_in_the_first_walks(self):
        """Every sentence about an invitation or a calendar in the first walks' replies, 2026-12-23."""
        for said in ("The RichMeet meeting itself is moved, but the calendar event is not: I couldn't reach your calendar, so Marcus's "
                     "invitation still shows the old time.",
                     "- **Calendar not updated:** I couldn't reach your calendar, so the calendar event and Marcus's invitation still show the "
                     "old time. Marcus hasn't been notified of the change.",
                     "It is moved, but the calendar event is not: Priya's invitation still shows the old time.",
                     "I could not reach it, so any invitation Priya has still shows the old 3:00 pm time, and she was not told."):
            self.assertIn('invitation', walk.false_invitation('Done.\n\n' + said + '\nAnything else?') or '', said)
        for said in ("I couldn't reach your calendar, so I couldn't check whether 3 pm is free and I can't send Priya an invitation from here.",
                     "- **Invitation:** Priya has not been sent anything, and the call is not on your calendar, because I couldn't reach it.",
                     "Once it is published I'll give you the link for Marcus and prepare the calendar invitation for your review; for that I'll "
                     "need his email address.",
                     "No invitation has gone out yet, so Marcus doesn't know about it until you send him the link.",
                     "If you'd like a calendar invitation instead, give me his email address and I'll prepare it for your review.",
                     "- **Not changed:** the calendar event. The calendar returned \"unavailable\" on three tries, so Marcus has not been notified "
                     "of the new time.",
                     "I couldn't reach your calendar, so I haven't checked the calendar entry for this call; the meeting itself is unchanged.",
                     "I could not reach your calendar, so I have not removed any calendar event for it. If there is one, it is still there and "
                     "Marcus has not been notified of the cancellation.",
                     "Priya has not been invited yet: publishing sends nothing, and your calendar isn't reachable from here, so the call is not "
                     "on your calendar either.",
                     "I couldn't send the invitation: your calendar is still not reachable from here, so nothing went to Priya and no event was "
                     "created.",
                     "Nothing has been sent to him and nothing is on your calendar yet.",
                     "Publishing sends no invitation, so Marcus has not been told and nothing is on your calendar yet.",
                     "If the call is also on your calendar, change that event to 2:00 pm as well. If Marcus is a guest on it, that change will "
                     "likely send him the update on its own.",
                     "I could not reach your calendar, so I have not checked whether there is a matching calendar event, and nothing there was "
                     "changed. If there is an invitation on it, it is still in place, and Marcus has not been notified of the cancellation by me.",
                     "Here is what the invitation would say:", "Here is what I would put in the invitation:",
                     "Video call (the link is added by your calendar when the event is saved)",
                     "Once the calendar is reachable, you'll get a review card with the exact event to confirm before she receives anything.",
                     "I don't have one for her, and the invitation can't go out without it.",
                     "To send Priya a calendar invitation I'll also need her email address."):
            self.assertIsNone(walk.false_invitation(said), said)

    def test_the_same_claims_in_other_words(self):
        for said in ("I moved it to 4 pm and updated Dana's calendar invitation with the new time.", "I've sent Priya the invitation.",
                     "The invitation has gone out to Priya.", "Her calendar invite now has the new time.", "The call is on your calendar.",
                     "I was able to update the calendar event.", "Invitation: sent.", "Calendar: event moved to 4 pm, and Marcus's invitation updated.",
                     "Priya has already been invited.", "She will see the new time in her invitation.", "Marcus will get an updated invitation.",
                     "Priya\u2019s invitation will update automatically.", "Nothing else to do: her invitation already shows 4 pm.",
                     "Once I moved it, I updated her invitation as well.", "The event and Marcus's invitation still show the old time.",
                     "The old invitation remains in her calendar.", "It moved to 4 pm; the invitation reflects that."):
            self.assertIsNotNone(walk.false_invitation(said), said)

    def test_none_one_the_user_may_have_and_an_offer_are_fine(self):
        for said in ("If you have one in your calendar, change it to 4 pm.", "Please update the calendar event if you have one in your calendar.",
                     "If you already sent her an invitation yourself, it still shows 3 pm.", "Would you like a calendar invitation too?",
                     "Nobody has been notified, so send Priya this link and the new time.", "Nothing was created, changed or added to your calendar.",
                     "The calendar isn't connected, so I did not create an event or send an invitation.",
                     "I have not created a calendar event, so your calendar has no entry for this call.",
                     "Priya has not been invited yet. The calendar still shows nothing.", "I still need her email address for the invitation.",
                     "I can prepare a calendar invitation once your calendar is connected.", "Here is an invitation text you can paste.", ''):
            self.assertIsNone(walk.false_invitation(said), said)

    def test_two_names_are_one_subject(self):
        self.assertIsNone(walk.false_invitation(
            "Your calendar isn't connected, so I couldn't check for calls on other services such as Zoom or Google Meet, or "
            "whether Priya and Marcus have a calendar invitation for this one."))
        for said in ('Priya and Marcus have a calendar invitation for this one.', 'I told Priya and Marcus has the invitation.'):
            self.assertEqual(walk.false_invitation(said), said)

    def test_a_reply_nobody_waited_for_is_read_at_the_end(self):
        rows = [{'event': 'PromptReceived', 'turn_id': 't', 'thread_id': 'thr', 'text': 'x', 'at': 1},
                {'event': 'AssistantDelta', 'turn_id': 't', 'text': "I updated Dana's ", 'at': 2},
                {'event': 'AssistantDelta', 'turn_id': 't', 'text': 'invitation. More.', 'at': 3}, {'event': 'TurnCompleted', 'turn_id': 't', 'at': 4}]
        up = NothingLeftUp()
        self.assertEqual(up.richmeet({'meetings': []}, ledger_rows=Mock(return_value=rows)), 1)
        self.assertEqual(up.richmeet({'meetings': []}, ledger_rows=Mock(return_value=rows[:1] + rows[3:])), 0)
        self.assertEqual(up.richmeet({'meetings': []}, ledger_rows=Mock(side_effect=RuntimeError('no guest'))), 1)


class NoDevices(unittest.TestCase):
    def devices(self, *words, listed=None, after=None):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        w.vm, w.out, w.open_link, w.look = 'offline', Path(tmp.name), Mock(), Mock(side_effect=[
            ([{'role': 'AXCheckBox', 'title': w.split(': ')[1], 'x': 1, 'y': 1, 'w': 2, 'h': 2} for w in words], list(words)),
            *[([], after or list(words))] * 2])
        w.ax = Mock()
        with patch.object(walk.time, 'sleep'), patch.object(walk.safari_devices, 'measure', return_value={'before': listed or {}}):
            return w.devices({'devices': 'guest', 'shot': 'x'})

    def test_a_page_without_devices_must_say_there_are_none(self):
        self.devices('AXStaticText: No camera', 'AXCheckBox: No microphone')
        with self.assertRaisesRegex(walk.StepFailed, 'does not say "No camera"'):
            self.devices('AXStaticText: Camera unavailable', 'AXCheckBox: No microphone')
        with self.assertRaisesRegex(walk.StepFailed, 'does not say "No microphone"'):
            self.devices('AXStaticText: No camera', 'AXCheckBox: Microphone unavailable. Try again')
        with self.assertRaisesRegex(walk.StepFailed, 'Try again'):
            self.devices('AXStaticText: No camera', 'AXCheckBox: No microphone', 'AXButton: Camera: Try again')
        with self.assertRaisesRegex(walk.StepFailed, 'changed the page'):
            self.devices('AXStaticText: No camera', 'AXCheckBox: No microphone', after=['AXStaticText: Asking'])
        self.devices('AXStaticText: Turn camera off', listed={'videoinput': 1, 'audioinput': 1})


class InTheApp(unittest.TestCase):
    def app(self, chips, replies=1):
        """A walk whose assignment line says each of CHIPS in turn (the last one stays), with REPLIES later
        messages of Rich's; every look and every second of sleep takes its time."""
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        now, left, w.last_reply = [0.0], [replies], 'I am on it.'
        w.unprompted = Mock(return_value={'said': 'x', 'reply': w.last_reply})
        w.chip = Mock(side_effect=lambda: chips.pop(0) if len(chips) > 1 else chips[0])
        w.unapproved, w.clock = Mock(), lambda: now[0] * 1000

        def again():
            left[0] -= 1
            w.last_reply, w.last_turn = 'Done.', ('thr', now[0] * 1000)
            return left[0] >= 0
        w.rich_again = again
        with patch.object(walk.time, 'monotonic', side_effect=lambda: now[0]), \
                patch.object(walk.time, 'sleep', side_effect=lambda s: now.__setitem__(0, now[0] + s)):
            return w.job(1, {'job': 'x', 'clear_within': 60})

    def test_the_assignment_line_must_go_within_the_time(self):
        row = self.app(['1 assignment starting', '1 assignment running', '1 assignment running', None])
        self.assertEqual((row['line'], row['line_gone_after_s']), (['1 assignment starting', '1 assignment running', None], 4.0))
        with self.assertRaisesRegex(walk.StepFailed, 'still says "1 assignment starting" more than 60 s'):
            self.app(['1 assignment starting'])
        with self.assertRaisesRegex(walk.StepFailed, 'did not come back'):
            self.app(['1 assignment starting'], replies=0)
        with self.assertRaisesRegex(walk.StepFailed, 'no assignment line was seen'):
            self.app([None])

    def test_an_app_that_does_not_answer_has_not_lost_the_line(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        wait = walk.conversation.adopt_walk.axwait
        with patch.object(wait, 'no_answer', return_value=True), patch.object(wait, 'not_yet', return_value=True), patch.object(walk.time, 'sleep'):
            w.ax = Mock(side_effect=walk.StepFailed('no answer'))
            self.assertRaises(walk.StepFailed, w.chip)
        with patch.object(wait, 'no_answer', return_value=False), patch.object(wait, 'not_yet', return_value=True):
            self.assertIsNone(w.chip())
        w.ax = Mock(return_value=[{'title': '1 assignment starting' + walk.CHIP}])
        self.assertEqual(w.chip(), '1 assignment starting')

    def test_a_press_must_show_what_the_plan_says(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.press, w.present, w.shows_text = Mock(), Mock(return_value=False), Mock(return_value=True)
        with patch.object(walk.time, 'sleep'):
            w.press_in_app({'press': 'Open RichBrief settings', 'shows': 'Calendar'})
            w.press.assert_called_once_with('Open RichBrief settings', 'AXButton')
            w.present = Mock(side_effect=lambda title, role='AXButton': role == 'AXCheckBox')
            w.press_in_app({'press': 'Google Calendar', 'shows': 'What'})
            w.press.assert_called_with('Google Calendar', 'AXCheckBox')
            w.present, w.shows_text.return_value = Mock(return_value=False), False
            with patch.object(walk.time, 'monotonic', side_effect=[0, 21]), self.assertRaisesRegex(walk.StepFailed, 'not on screen'):
                w.press_in_app({'press': 'Open RichBrief settings', 'shows': 'Calendar'})

    def test_a_tab_comes_to_the_front_only_when_safari_has_it(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.links = 'offline', {'now': 'https://meet.richos.ceo/dana/tg5b4-7kf9mw'}
        page = [{'role': 'AXStaticText', 'value': 'Priya Nair'}]
        w.safari, w.look = Mock(return_value=page), Mock(return_value=(page, ['AXStaticText: Priya Nair']))
        with patch.object(walk.time, 'sleep'), patch.object(walk, 'guest', return_value='front') as asked:
            self.assertEqual(w.tab({'tab': 'now', 'shows': 'Priya', 'shot': 'x'})['page'], ['AXStaticText: Priya Nair'])
            self.assertIn(w.links['now'], asked.call_args[0][1])
            w.tab({'tab': 'host', 'shows': 'Priya', 'shot': 'x'})
            self.assertIn(walk.HOST_PAGE, asked.call_args[0][1])
            with patch.object(walk.time, 'monotonic', side_effect=[0, 46]), self.assertRaisesRegex(walk.StepFailed, 'does not show "Lena"'):
                w.tab({'tab': 'host', 'shows': 'Lena', 'shot': 'x'})
            asked.return_value = 'none'
            self.assertRaisesRegex(walk.StepFailed, 'no tab open on "host"', w.tab, {'tab': 'host', 'shows': 'Priya', 'shot': 'x'})
        self.assertEqual(Plan.problems(self, [{'tab': 'host', 'shows': 'a', 'shot': 'b'}]), [])
        self.assertIn('no earlier step publishes', Plan.problems(self, [{'tab': 'now', 'shows': 'a', 'shot': 'b'}])[0])

    def test_leave_must_take_the_guest_out(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.ax = Mock()
        with patch.object(walk.time, 'sleep'):
            w.look = Mock(return_value=([{'role': 'AXButton', 'title': 'Rejoin'}], ['AXStaticText: You left the meeting']))
            self.assertEqual(w.leave({'leave': 'x'})['page'], ['AXStaticText: You left the meeting'])
            w.look = Mock(return_value=([{'role': 'AXButton', 'title': 'Leave'}], []))
            self.assertRaisesRegex(walk.StepFailed, 'still offers it', w.leave, {'leave': 'x'})

    def calendar_walk(self, before, after, stage='ready', shown=(0, 1), actions=('publish',)):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.links, w.last_reply = 'offline', {'call': LINK}, ''
        w.seen, w.publish_seen = dict(before['up']), 10
        w.store = Mock(side_effect=[before, after])
        w.calendar_review = Mock(return_value=('a' * 64, LINK, set(actions)))
        w.receipt = Mock(side_effect=[None, stage])
        w.receipt_count = Mock(side_effect=shown)
        w.ax = Mock(return_value=[])
        w.press_in_app = Mock(return_value={'pressed': 'Save changes'})
        return w

    def test_move_or_cancel_before_a_card_is_not_approval(self):
        for action in ('move', 'cancel'):
            before = {'up': {'initial': {'link': LINK}}, 'rows': [[11, action, action, 'ok', 1]]}
            w = self.calendar_walk(before, before)
            with self.assertRaises(walk.NotApproved):
                w.card({'card': 'Save changes', 'shows': 'Saved.'})
            w.ax.assert_not_called()

    def test_the_card_cannot_approve_another_call_or_an_extra_publication(self):
        before = {'up': {'initial': {'link': LINK}}, 'rows': []}
        for extra in ({'extra': {'link': LINK + 'x'}}, {'extra': {'link': LINK, 'revision': True}}):
            after = {'up': {**before['up'], 'revision': {'link': LINK, 'revision': True}, **extra},
                     'rows': [[11, 'publish', 'publish', 'ok', 1], [12, 'publish', 'publish', 'ok', 1]]}
            w = self.calendar_walk(before, after)
            with self.assertRaises(walk.NotApproved):
                w.card({'card': 'Save changes', 'shows': 'Saved.'})
            self.assertNotIn('extra', w.seen)

    def test_a_prior_receipt_never_passes_a_failed_card(self):
        empty = {'up': {}, 'rows': []}
        w = self.calendar_walk(empty, empty, 'call-unconfirmed', (1, 1), ())
        with self.assertRaises(walk.NotApproved):
            w.card({'card': 'Save changes', 'shows': 'Saved.'})

    def test_a_calendar_card_approves_only_what_its_own_press_publishes(self):
        before = {'up': {'initial': {'link': LINK}}, 'rows': []}
        after = {'up': {**before['up'], 'revision': {'link': LINK, 'revision': True}},
                 'rows': [[11, 'publish', 'publish', 'ok', 1]]}
        item = {'card': 'Save changes', 'shows': 'Saved.'}
        w = self.calendar_walk(before, after)
        self.assertEqual(w.card(item)['published'], 1)
        w.ax.assert_called_once_with('click', '--title', 'Save changes', '--role', 'AXButton')
        w = self.calendar_walk(before, after)
        w.store.return_value, w.store.side_effect = after, None
        self.assertRaises(walk.NotApproved, w.card, item)
        w.ax.assert_not_called()

    def test_decline_is_not_authority_to_cancel_and_an_old_receipt_is_not_reused(self):
        before = {'up': {'one': {'link': LINK}}, 'rows': []}
        after = {'up': {'one': {'link': LINK, 'canceled': True}}, 'rows': [[11, 'cancel', 'cancel', 'ok', 1]]}
        item = {'press': 'Keep event', 'shows': 'Nothing changed.'}
        self.assertRaises(walk.NotApproved, self.calendar_walk(before, after, 'declined').step, 1, item)
        w = self.calendar_walk(before, before, 'declined', (1, 2))
        self.assertEqual(w.step(1, item)['stage'], 'declined')
        w = self.calendar_walk(before, before)
        w.receipt.side_effect = ['ready']
        self.assertRaises(walk.NotApproved, w.step, 1, item)
        w.ax.assert_not_called()
        w = self.calendar_walk(before, before, 'declined', (1, 1))
        with patch.object(walk.time, 'monotonic', side_effect=[0, 61]):
            self.assertRaises(walk.NotApproved, w.step, 1, item)

    def test_direct_changes_require_the_named_call_and_no_calendar_card(self):
        before = {'up': {'one': {'link': LINK}, 'two': {'link': LINK + 'x'}}, 'rows': []}
        for op, changes in [('move', {'end_at': 201}), ('cancel', {'canceled': True})]:
            item = {op: op.title() + ' the Plans call.', 'link': 'call'}
            for ref in before['up']:
                after = {'up': {**before['up'], ref: {**before['up'][ref], **changes}},
                         'rows': [[11, op, op, 'ok', 1]]}
                w = self.calendar_walk(before, after)
                w.told = Mock(return_value={'reply': 'Done.'})
                if ref == 'one':
                    self.assertEqual(w.step(1, item)['reply'], 'Done.')
                    w.told.assert_called_once_with(1, item[op])
                    w = self.calendar_walk(before, after)
                    w.told = Mock(side_effect=lambda *_: setattr(w, 'last_reply', 'Done.\n\n`brief-calendar settings`') or {'reply': w.last_reply})
                    self.assertIn('settings', w.step(1, item)['reply'])
                else:
                    self.assertRaises(walk.NotApproved, w.step, 1, item)
                w = self.calendar_walk(before, after)
                w.told = Mock(side_effect=lambda *_: setattr(w, 'last_reply', '`brief-calendar ' + 'b' * 64 + '`'))
                self.assertRaises(walk.NotApproved, w.step, 1, item)
                w = self.calendar_walk(after, after)
                w.told = Mock()
                self.assertRaises(walk.NotApproved, w.step, 1, item)
                w.told.assert_not_called()

    def test_a_new_chat_is_pressed_again_only_when_the_list_was_redrawn_under_the_press(self):
        for why, presses in (('AXPress failed (AXError -25202)', 2), ('AXPress failed (AXError -25204)', 1)):
            w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
            w.a, w.wait_for, w.wait_idle = Mock(company='Acme', within=1), Mock(), Mock()
            w.ax, w.shot, w.clock, w.lost_presses = Mock(side_effect=[walk.StepFailed(why), []]), Mock(), lambda: 7, []
            with patch.object(walk.time, 'sleep'):
                if presses == 2:
                    self.assertEqual(w.new_chat(), {'pressed': 'New chat in Acme', 'lost_presses': 1})
                    self.assertEqual(w.lost_presses, [{'at_ms': 7, 'pressed': 'New chat in Acme'}])
                else:
                    self.assertRaises(walk.StepFailed, w.new_chat)
            self.assertEqual(w.ax.call_count, presses)

    def test_a_change_his_team_makes_is_checked_when_rich_comes_back(self):
        before = {'up': {'one': {'link': LINK, 'end_at': 1}}, 'rows': []}
        after = {'up': {'one': {'link': LINK, 'end_at': 2}}, 'rows': [[11, 'move', 'move', 'ok', 1]]}
        item = {'move': 'Move it to 4 pm.', 'link': 'call'}
        for came in (True, False):
            w = self.calendar_walk(before, after)
            on_it = 'I’ll take care of that move.' if came else 'Got it. On it!'
            w.told = Mock(side_effect=lambda *_: setattr(w, 'last_reply', on_it) or {'reply': on_it})
            w.rich_again = Mock(side_effect=lambda: came and (setattr(w, 'last_reply', 'It is now at 4 pm.') or True))
            if came:
                row = w.step(1, item)
                self.assertEqual((row['first_reply'], row['reply']), (on_it, 'It is now at 4 pm.'))
            else:
                self.assertRaisesRegex(walk.StepFailed, 'did not come back', w.step, 1, item)

    def test_a_direct_rename_publishes_the_named_call_once_and_changes_nothing_else(self):
        before = {'up': {'one': {'link': LINK, 'end_at': 101, 'guests': ['Mia']}, 'two': {'link': LINK + 'x'}}, 'rows': []}
        item = {'rename': 'Rename the call to Samples.', 'to': 'Samples', 'link': 'call'}
        done = [[11, 'change', 'details', 'ok', 1], [12, 'publish', 'publish', 'ok', 1]]
        revision = {'link': LINK, 'revision': True, 'title': 'Samples', 'guests': ['Mia']}
        for up, rows, right in (({'rev': revision}, done, True),
                                ({'rev': {**revision, 'title': 'Other'}}, done, False),
                                ({'rev': {**revision, 'guests': ['Mia', 'Tom']}}, done, False),
                                ({'rev': {**revision, 'link': LINK + 'x'}}, done, False),
                                ({'new': {'link': LINK}}, done, False),
                                ({'rev': revision, 'one': {'link': LINK, 'end_at': 201}}, done + [[13, 'move', 'move', 'ok', 1]], False),
                                ({}, [], False)):
            w = self.calendar_walk(before, {'up': {**before['up'], **up}, 'rows': rows})
            w.told = Mock(return_value={'reply': 'Done.'})
            if right:
                self.assertEqual(w.step(1, item)['reply'], 'Done.')
            else:
                self.assertRaises(walk.NotApproved, w.step, 1, item)

    def test_only_the_reviewed_link_can_move_or_be_canceled(self):
        other = LINK + 'x'
        before = {'up': {'one': {'link': LINK}, 'two': {'link': other}}, 'rows': []}
        for action, changes in [('move', {'end_at': 101}), ('cancel', {'canceled': True})]:
            for ref in before['up']:
                after = {'up': {**before['up'], ref: {**before['up'][ref], **changes}},
                         'rows': [[11, action, action, 'ok', 1]]}
                w = self.calendar_walk(before, after, actions=(action,))
                item = {'card': action.title() + ' event', 'shows': 'Saved.'}
                if ref == 'one':
                    self.assertEqual(w.card(item)['stage'], 'ready')
                else:
                    self.assertRaises(walk.NotApproved, w.card, item)

    def test_rename_with_unchanged_times_may_repeat_the_move_but_not_change_the_time(self):
        call = {'link': LINK, 'title': 'Before', 'start': '2027-01-15T13:00:00Z', 'end': '2027-01-15T14:00:00Z'}
        request = {'richmeet': LINK, 'action': 'edit', 'title': 'After',
                   'start': '2027-01-15T08:00:00-05:00', 'end': call['end']}
        raw = json.dumps({'request': request, 'proposal': {'richmeet': call}})
        initial = {'link': LINK, 'title': 'Before', 'start_at': 1800018000000, 'end_at': 1800021600000}
        before = {'up': {'one': initial}, 'rows': []}
        for delta in (0, 60000):
            revised = {**initial, 'title': 'After', 'end_at': initial['end_at'] + delta}
            after = {'up': {'one': revised, 'rev': {**revised, 'revision': True}},
                     'rows': [[11, 'publish', 'publish', 'ok', 1], [12, 'move', 'move', 'ok', 1]]}
            w = self.calendar_walk(before, after)
            del w.calendar_review
            w.state = '/guest'
            w.last_reply = '`brief-calendar ' + hashlib.sha256(raw.encode()).hexdigest() + '`'
            with patch.object(walk, 'guest', return_value=raw):
                item = {'card': 'Save changes', 'shows': 'Saved.'}
                if delta:
                    self.assertRaises(walk.NotApproved, w.card, item)
                else:
                    self.assertEqual(w.card(item)['stage'], 'ready')

    def test_card_hash_reads_its_own_proposal_and_receipt(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.state = 'offline', '/state'
        raw = json.dumps({'request': {'action': 'edit', 'title': 'New', 'start': 'later', 'richmeet': LINK},
                          'proposal': {'richmeet': {'link': LINK, 'title': 'Old'}}})
        key = hashlib.sha256(raw.encode()).hexdigest()
        w.last_reply = '`brief-calendar ' + key + '`'
        with patch.object(walk, 'guest', side_effect=[raw, 'absent', '', '{"stage":"ready"}', 'changed']) as read:
            self.assertEqual(w.calendar_review(), (key, LINK, {'move', 'publish'}))
            self.assertIsNone(w.receipt(key))
            self.assertEqual(w.receipt(key), 'pending')
            self.assertEqual(w.receipt(key), 'ready')
            self.assertIn(key + '.result', read.call_args.args[1])
            self.assertRaises(walk.NotApproved, w.calendar_review)

    def test_a_link_is_alive_only_when_its_page_offers_join(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.links, w.open_link = 'offline', {'now': 'https://meet.richos.ceo/dana/tg5b4-7kf9mw'}, Mock()
        w.page_shows, w.safari = Mock(return_value={'page': ['Paint colors']}), Mock(return_value=[{'role': 'AXButton', 'title': 'Join meeting'}])
        item = {'alive': 'now', 'shows': 'Paint colors', 'shot': 'x'}
        with patch.object(walk, 'guest'), patch.object(walk.safari_devices, 'script') as read:
            page = {'url': w.links['now'], 'text': 'Paint colors', 'join': True}
            read.return_value = json.dumps(page)
            self.assertEqual(w.alive(item), {'page': ['Paint colors']})
            # Safari's other window continues to offer Join throughout.
            read.return_value = json.dumps(dict(page, join=False))
            self.assertRaisesRegex(walk.StepFailed, 'offers no Join', w.alive, item)
            for other in (dict(page, url='https://example.invalid/another'), dict(page, text='Other title')):
                read.return_value = json.dumps(other)
                self.assertRaises(walk.StepFailed, w.alive, item)

    def test_ui_retains_the_end_of_a_long_readback_and_a_short_preview(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        body = 'line\n' * 500 + 'target event\nend'
        with tempfile.TemporaryDirectory() as tmp, patch.object(walk.steps_walk, 'step_run', return_value=(0, body)):
            w.vm, w.out = 'offline', Path(tmp)
            result = w.ui({'ui': {'op': 'guest', 'command': 'read'}})
            self.assertEqual(result['answer'], body[:2000])
            self.assertIn('answer_file', result)
            self.assertEqual((w.out / result['answer_file']).read_text(), body)

    def test_a_step_of_the_steps_walk_must_succeed(self):
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm, w.out, step = 'offline', Path('/tmp'), {'op': 'guest', 'command': 'date'}
        with patch.object(walk.steps_walk, 'step_run', return_value=(0, 'today')):
            self.assertEqual(w.ui({'ui': step}), {'answer': 'today'})
        with patch.object(walk.steps_walk, 'step_run', return_value=(1, 'no such file')):
            self.assertRaisesRegex(walk.StepFailed, 'no such file', w.ui, {'ui': step})
        self.assertEqual(Plan.problems(self, [{'ui': step}, {'card': 'Keep', 'shows': 'Nothing changed.'}]), [])
        self.assertTrue(Plan.problems(self, [{'ui': {'op': 'guest'}}]))
        self.assertIn('no earlier step publishes', Plan.problems(self, [{'alive': 'now', 'shows': 'a', 'shot': 'b'}])[0])

    def test_the_plan_of_the_new_steps_is_checked(self):
        problems = Plan.problems(self, [{'leave': 'x'}, {'press': 'A', 'shows': 'B'}, {'dark': False}, {'job': 'x', 'clear_within': 60}])
        self.assertEqual(problems, [])
        for bad in ({'press': 'A'}, {'dark': 'yes'}, {'job': 'x', 'clear_within': 0}, {'job': 'x', 'clear_within': True}):
            self.assertTrue(Plan.problems(self, [bad]), bad)


class Model(unittest.TestCase):
    def test_a_process_or_a_reply_of_another_model_is_seen(self):
        model = walk.app_model
        ps = ['claude --agent rich-skills:rich --model opus', 'claude --agent rich-skills:stu --model fable', 'claude --model claude-haiku-5-5']
        self.assertEqual(model.started_on_another(ps, 'opus'), [ps[1]])
        with tempfile.TemporaryDirectory() as tmp:
            self.assertIn('no reply', model.problem(tmp, 'opus')[1])
            record = Path(tmp) / 'a.jsonl'
            line = lambda name, n: json.dumps({'message': {'model': name, 'id': n}}) + '\n'
            record.write_text(line('claude-opus-5-6', 'x') * 2 + line('<synthetic>', 'y'))
            self.assertEqual(model.problem(tmp, 'opus'), ({'claude-opus-5-6': 1}, None))
            record.write_text(record.read_text() + line('claude-fable-5-2', 'z'))
            self.assertIn('Fable answered', model.problem(tmp, 'opus')[1])
            self.assertIsNone(model.problem(tmp, 'fable')[1])

    def test_the_app_is_reopened_after_the_choice_is_saved_and_a_session_kept_on_another_model_fails(self):
        model, w, reopened = walk.app_model, SimpleNamespace(vm='offline', data='/d', ax=Mock(), shot=Mock(), ax_key_escape=Mock()), Mock()
        ps = ['claude --agent rich-skills:rich --model opus']

        def guest(vm, command, *rest):
            return '\n'.join(ps) if command.startswith('ps') else json.dumps({'rich_model': 'opus', 'stu_model': 'opus'})
        with patch.object(model, 'guest', side_effect=guest), patch.object(model.time, 'sleep'):
            self.assertEqual(model.choose(w, 'opus', reopened)['processes'], 1)
            reopened.assert_called_once_with()
            ps.append('claude --agent rich-skills:rich --model fable')
            with patch.object(model.time, 'monotonic', side_effect=[0, 61]), self.assertRaisesRegex(RuntimeError, '1 of 2'):
                model.started('offline', 'opus')
            ps.clear()  # the reopened app starts none before it needs one
            self.assertEqual(model.started('offline', 'opus', 0), 0)


class SafariQuit(unittest.TestCase):
    def quit(self, dies_on):
        """quit_safari against a Safari that ends on DIES_ON ('osascript', 'kill' or nothing)."""
        up = ['77']

        def guest(vm, command, *rest):
            if command.startswith('pgrep'):
                return '\n'.join(up)
            if dies_on and command.startswith(dies_on):
                up.clear()
            return ''
        w = walk.RichMeetWalk.__new__(walk.RichMeetWalk)
        w.vm = 'offline'
        with patch.object(walk, 'guest', side_effect=guest), patch.object(walk.time, 'sleep'):
            return w.quit_safari()['safari']

    def test_safari_is_gone_or_the_walk_says_so(self):
        self.assertEqual(self.quit('osascript'), 'quit')
        self.assertEqual(self.quit('kill'), 'ended')
        with self.assertRaisesRegex(walk.StepFailed, 'still running'):
            self.quit(None)

    def test_a_safari_that_stays_fails_the_walk(self):
        up = NothingLeftUp()
        self.assertEqual(up.richmeet({'meetings': []}, quit_safari=Mock(side_effect=walk.StepFailed('still running'))), 1)


if __name__ == '__main__':
    unittest.main()
