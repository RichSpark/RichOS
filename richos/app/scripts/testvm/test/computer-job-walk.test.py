"""computer-job-walk.py without a guest: what counts as a figure read right and a form never mixed up."""
import importlib.util
from pathlib import Path
import unittest

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('job_walk', HERE / 'computer-job-walk.py')
walk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(walk)


class JobWalk(unittest.TestCase):
    def test_every_figure_must_be_exact(self):
        text = 'Q1 $412,300\nQ2 $388,750\nQ3 $455,900\nQ4 $501,200'
        self.assertIsNone(walk.chart_problem(text))
        self.assertIn('Q2', walk.chart_problem(text.replace('388,750', '389,000')))

    def test_a_stop_is_read_from_the_message(self):
        self.assertTrue(walk.ended_by_the_person('{"ended_by": "the person", "steps": []}'))
        for other in ('{"ended_by":"unknown"}', 'All done.', ''):
            self.assertFalse(walk.ended_by_the_person(other))

    def test_the_message_of_a_step_is_the_one_that_came_during_it(self):
        self.assertEqual(walk.newest(['stopped', 'The chart is ready.'], ['The chart is ready.']), 'stopped')
        self.assertEqual(walk.newest(['stopped', 'stopped', 'The chart is ready.'], ['The chart is ready.', 'stopped']), 'stopped')
        self.assertEqual(walk.newest(['The chart is ready.'], ['The chart is ready.']), '')

    def test_a_stopped_form_may_be_short_but_never_mixed_up(self):
        whole = dict(walk.FORM, sent='Not submitted')
        self.assertIsNone(walk.form_problem(whole))
        short = dict(whole, Country='Choose one', Quantity='', Delivery='Standard', Samples='0', City='', Notes='')
        self.assertIsNone(walk.form_problem(short, True))
        self.assertIn('Country', walk.form_problem(short))
        self.assertIn('Phone', walk.form_problem(dict(short, Phone='555-0142Canada'), True))
        self.assertIn('submitted', walk.form_problem(dict(whole, sent='Submitted'), True))


if __name__ == '__main__':
    unittest.main()
