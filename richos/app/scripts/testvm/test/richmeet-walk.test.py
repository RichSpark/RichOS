#!/usr/bin/env python3
"""richmeet-walk.py and nightly-update-walk.py, offline: the plan check, which addresses count as a
guest link, what the page's name field and Join button are, and a ledger that lost a row. The live
walks are their own proof."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent.parent


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


walk = load('richmeet_walk', 'richmeet-walk.py')
update = load('nightly_update_walk', 'nightly-update-walk.py')


class Plan(unittest.TestCase):
    def problems(self, plan):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'plan.json'
            path.write_text(json.dumps(plan))
            return walk.plan_problems(path)

    def test_a_link_must_be_published_before_it_is_opened(self):
        join = {'join': 'a', 'as': 'Priya Nair', 'shot': 'x'}
        self.assertEqual(self.problems([{'approve': 'Yes', 'link': 'a'}, join]), [])
        self.assertIn('no earlier step publishes', self.problems([join])[0])

    def test_an_empty_plan_a_double_step_and_a_missing_key_are_refused(self):
        self.assertTrue(self.problems([]))
        self.assertTrue(self.problems([{'say': 'x', 'new_chat': True}]))
        self.assertTrue(self.problems([{'approve': 'Yes'}]))
        self.assertTrue(self.problems([{'say': '  '}]))


class Links(unittest.TestCase):
    def test_the_guest_link_is_read_once_out_of_markdown(self):
        link = 'https://meet.richos.ceo/dana/tg5b4-7kf9mw'
        self.assertEqual(walk.links_in('Here: [%s](%s).' % (link, link)), [link])

    def test_the_host_page_and_a_cut_link_are_not_guest_links(self):
        self.assertEqual(walk.links_in('https://meet.richos.ceo/host#abc https://meet.richos.ceo/dana/tg5b4-7kf'), [])


class Page(unittest.TestCase):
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


if __name__ == '__main__':
    unittest.main()
