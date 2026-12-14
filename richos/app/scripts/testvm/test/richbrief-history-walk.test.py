#!/usr/bin/env python3
"""richbrief-year.py and richbrief-history-walk.py, offline. The live walk is their own proof.

What is checked here is what decides a verdict without a guest: the year's companies come from the
corpus alone, every recording without a state is marked finished the way the app reads it and one that
has a state keeps it, a file written after the load is found, the questions file carries no answer key,
the private steps refuse to run without their scenario, a turn's times come off the ledger's own rows,
a conversation the app opened is told from the walk's own, the wait's feedback is counted only from a
read that finished before the first reply text, and a folder that cannot be expanded makes the step
BLOCKED, never PASS. Every name here is made up for the test."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest

HERE = Path(__file__).resolve().parent.parent


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), HERE / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


year = load('richbrief-year')
walk = load('richbrief-history-walk')


def make_corpus(root, companies):
    """COMPANIES: {id: [(folder, notes text or None, state dict or None)]}."""
    for cid, folders in companies.items():
        base = Path(root) / 'companies' / cid
        (base / 'evidence' / 'meetings').mkdir(parents=True)
        (base / 'company.yaml').write_text(f'id: {cid}\nname: {cid.title()} Co\nrole: owner\nstatus: active\n')
        for name, notes, state in folders:
            d = base / 'evidence' / 'meetings' / name
            d.mkdir()
            (d / 'meeting.json').write_text('{}')
            if notes:
                (d / 'brief.md').write_text(notes)
            if state:
                (d / 'brief-state.json').write_text(json.dumps(state))
    return Path(root)


class Year(unittest.TestCase):
    def test_companies_and_counts_come_from_the_corpus(self):
        with tempfile.TemporaryDirectory() as tmp:
            corpus = make_corpus(tmp, {'bravo': [('2026-02-01T10-00-00Z--system--call', 'n', None)],
                                       'alpha': [('2026-01-01T10-00-00Z--system--call', 'n', None),
                                                 ('2026-01-02T10-00-00Z--system--call', None, None)]})
            facts = year.summary(corpus)
            self.assertEqual([(c['id'], c['name'], c['recordings']) for c in facts['companies']],
                             [('alpha', 'Alpha Co', 2), ('bravo', 'Bravo Co', 1)])
            self.assertEqual(facts['states'], {'present': 0, 'delivered': 2, 'failure_said': 1})

    def test_states_use_the_apps_field_names_and_a_present_one_is_kept(self):
        kept = {'attempts': 2, 'delivered': False, 'failureSaid': True}
        with tempfile.TemporaryDirectory() as tmp:
            corpus = make_corpus(tmp, {'alpha': [('2026-01-01T10-00-00Z--system--call', 'notes', None),
                                                 ('2026-01-02T10-00-00Z--system--call', None, None),
                                                 ('2026-01-03T10-00-00Z--system--call', 'notes', kept)]})
            buf = io.BytesIO()
            with tarfile.open(fileobj=buf, mode='w:gz') as tar:
                counts = year.add_finished_states(tar, corpus)
            self.assertEqual(counts, {'present': 1, 'delivered': 1, 'failure_said': 1})
            buf.seek(0)
            with tarfile.open(fileobj=buf, mode='r:gz') as tar:
                states = {m.name.split('/')[-2]: json.load(tar.extractfile(m)) for m in tar.getmembers()}
            self.assertEqual(states, {'2026-01-01T10-00-00Z--system--call': {'attempts': 1, 'delivered': True, 'failureSaid': False},
                                      '2026-01-02T10-00-00Z--system--call': {'attempts': 1, 'delivered': False, 'failureSaid': True}})
            self.assertEqual(json.loads((corpus / 'companies/alpha/evidence/meetings/2026-01-03T10-00-00Z--system--call/brief-state.json')
                                        .read_text()), kept)
            self.assertFalse((corpus / 'companies/alpha/evidence/meetings/2026-01-01T10-00-00Z--system--call/brief-state.json').exists())

    def test_pack_holds_the_corpus_and_the_added_states(self):
        with tempfile.TemporaryDirectory() as tmp:
            corpus = make_corpus(Path(tmp) / 'c', {'alpha': [('2026-01-01T10-00-00Z--system--call', 'notes', None)]})
            archive = Path(tmp) / 'year.tgz'
            year.pack(corpus, archive)
            with tarfile.open(archive) as tar:
                names = set(tar.getnames())
            self.assertIn('companies/alpha/company.yaml', names)
            self.assertIn('companies/alpha/evidence/meetings/2026-01-01T10-00-00Z--system--call/brief-state.json', names)

    def test_a_corpus_without_companies_or_recordings_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(year.NotAYear):
                year.summary(tmp)
            make_corpus(tmp, {'alpha': []})
            with self.assertRaises(year.NotAYear):
                year.summary(tmp)

    def test_an_id_that_is_not_its_folder_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            corpus = make_corpus(tmp, {'alpha': [('2026-01-01T10-00-00Z--system--call', 'n', None)]})
            (corpus / 'companies/alpha/company.yaml').write_text('id: bravo\nname: Bravo\n')
            with self.assertRaises(year.NotAYear):
                year.companies_of(corpus)

    def test_the_cli_says_why_and_exits_1(self):
        with tempfile.TemporaryDirectory() as tmp:
            sys.argv = ['richbrief-year.py', tmp]
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                self.assertEqual(year.main(), 1)
            self.assertIn('cannot be loaded', err.getvalue())

    def test_untouched_finds_the_notes_files_written_after_the_load(self):
        listing = './companies/alpha/evidence/meetings/x/brief.md\n./companies/alpha/evidence/meetings/x/brief-state.json\n./ceo/index.db\n'
        out = year.untouched(lambda cmd, timeout: listing, '/h', '/lab/m')
        self.assertEqual((out['count'], out['notes_count']), (3, 2))
        self.assertEqual(out['files'][2], 'ceo/index.db')
        self.assertEqual(year.untouched(lambda cmd, timeout: '', '/h', '/lab/m')['count'], 0)


class Inputs(unittest.TestCase):
    def write(self, rows):
        f = tempfile.NamedTemporaryFile('w', suffix='.json', delete=False)
        json.dump(rows, f)
        f.close()
        return f.name

    def test_ids_and_questions_only(self):
        self.assertEqual(walk.questions_of(self.write([{'id': 'Q1', 'question': 'What did we agree?'}])), [('Q1', 'What did we agree?')])

    def test_a_key_field_an_empty_list_or_a_repeated_id_is_refused(self):
        for rows in ([{'id': 'Q1', 'question': 'q', 'truth': 'the key'}], [], [{'id': 'Q1', 'question': 'a'}, {'id': 'Q1', 'question': 'b'}]):
            with self.assertRaises(ValueError):
                walk.questions_of(self.write(rows))

    def test_a_scenario_is_checked_only_for_the_steps_run(self):
        path = self.write({'threads': {'first': 'A statement.', 'second': 'A question?'}})
        self.assertEqual(walk.scenario_of(path, ['ask', 'threads']), {'threads': {'first': 'A statement.', 'second': 'A question?'}})
        with self.assertRaises(ValueError):
            walk.scenario_of(path, ['neighbor'])
        with self.assertRaises(ValueError):
            walk.scenario_of(self.write({'neighbor': {'request': 'r', 'words': []}}), ['neighbor'])

    def test_private_steps_are_refused_without_a_scenario_and_the_default_leaves_them_out(self):
        with tempfile.TemporaryDirectory() as tmp:
            corpus = make_corpus(Path(tmp) / 'c', {'alpha': [('2026-01-01T10-00-00Z--system--call', 'n', None)]})
            q = self.write([{'id': 'Q1', 'question': 'q'}])
            base = ['vm', '--out', tmp, '--expect-sha', 'abc', '--corpus', str(corpus), '--questions', q, '--company', 'alpha']
            a = walk.parse(base)
            self.assertEqual(a.step_list, [s for s in walk.STEPS if s not in walk.SCENARIO_STEPS])
            for argv in (base + ['--steps', 'neighbor'], base[:-2], base[:-2] + ['--company', 'nobody']):
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    walk.parse(argv)


class Ledger(unittest.TestCase):
    ROWS = [
        {'event': 'ThreadCreated', 'thread_id': 'onboard', 'title': 'Onboarding', 'at': 500, 'entity_id': 'x'},
        {'event': 'ThreadCreated', 'thread_id': 'a', 'at': 990},
        {'event': 'PromptReceived', 'turn_id': 't1', 'thread_id': 'a', 'entity_id': 'alpha', 'text': 'Q', 'at': 1000},
        {'event': 'AssistantDelta', 'turn_id': 't1', 'text': ' ', 'at': 2000},
        {'event': 'AssistantDelta', 'turn_id': 't1', 'text': 'No.', 'at': 9500},
        {'event': 'AssistantDelta', 'turn_id': 't1', 'text': ' The record...', 'at': 9600},
        {'event': 'TurnCompleted', 'turn_id': 't1', 'at': 17600},
        {'event': 'ThreadCreated', 'thread_id': 'call', 'title': 'A call', 'at': 18000, 'entity_id': 'alpha'},
        {'event': 'PromptReceived', 'turn_id': 't2', 'thread_id': 'b', 'entity_id': 'alpha', 'text': 'Q', 'at': 20000},
    ]

    def test_first_words_are_the_first_text_and_the_close_is_the_ledgers(self):
        t = walk.turn_of(self.ROWS, 'a', 'Q', 0)
        self.assertEqual((t['received_ms'], t['first_text_ms'], t['closed_ms'], t['state']), (1000, 9500, 17600, 'completed'))
        self.assertEqual((t['reply'], t['entity']), (' No. The record...', 'alpha'))

    def test_the_same_words_in_another_thread_are_another_turn_and_nothing_before_the_send(self):
        self.assertEqual(walk.turn_of(self.ROWS, 'b', 'Q', 0)['state'], 'open')
        self.assertIsNone(walk.turn_of(self.ROWS, 'a', 'Q', 1500))

    def test_a_conversation_the_app_opened_is_told_from_the_walks_own(self):
        self.assertEqual([t['thread'] for t in walk.opened_threads(self.ROWS, 900, ['Q'])], ['call'])
        self.assertEqual([t['thread'] for t in walk.opened_threads(self.ROWS, 900)], ['a', 'call'])
        self.assertEqual(walk.opened_threads(self.ROWS, 19000, ['Q']), [])


class Waiting(unittest.TestCase):
    def test_only_a_read_finished_before_the_first_words_counts(self):
        reads = [{'start_ms': 100, 'end_ms': 900, 'seen': []}, {'start_ms': 950, 'end_ms': 1100, 'seen': ['Rich is thinking']}]
        self.assertEqual(walk.feedback_during_wait(reads, 1000), {'verdict': 'not found in 1 reads', 'reads_before_first_words': 1, 'seen': []})
        self.assertEqual(walk.feedback_during_wait(reads, 2000)['verdict'], 'seen: Rich is thinking')

    def test_no_read_in_time_is_not_observed_never_nothing_shown(self):
        self.assertEqual(walk.feedback_during_wait([], 1000)['verdict'], 'not observed')
        self.assertEqual(walk.feedback_during_wait([{'start_ms': 100, 'end_ms': None, 'seen': None}], 1000)['verdict'], 'not observed')
        self.assertEqual(walk.feedback_during_wait([{'start_ms': 1200, 'end_ms': 1300, 'seen': []}], 1000)['verdict'], 'not observed')

    def test_words_in_any_case(self):
        self.assertEqual(walk.words_in('The ZEBRA crossing and a quokka.', ['quokka', 'zebra', 'yak']), ['quokka', 'zebra'])


class Picker(unittest.TestCase):
    class Refused(Exception):
        pass

    def test_home_is_expanded_before_its_children(self):
        opened = []
        rows, blocked = walk.folder_rows(opened.append, lambda n: {'value': 1}, lambda w: False, ('home', 'RichOS', 'corpus'), self.Refused)
        self.assertEqual((opened, blocked, sorted(rows)), (['home', 'RichOS', 'corpus'], None, ['RichOS', 'corpus', 'home']))

    def test_a_row_that_cannot_be_expanded_blocks_the_check(self):
        def expand(name):
            if name == 'RichOS':
                raise self.Refused('no Expand RichOS')
        rows, blocked = walk.folder_rows(expand, lambda n: {'value': 0}, lambda w: False, ('home', 'RichOS', 'corpus'), self.Refused)
        self.assertEqual(list(rows), ['home'])
        self.assertIn('could not expand RichOS', blocked)
        rows, blocked = walk.folder_rows(lambda n: None, lambda n: None, lambda w: False, ('home',), self.Refused)
        self.assertIn('no row', blocked)

    def test_a_blocked_step_is_reported_blocked_with_its_evidence_and_the_walk_goes_on(self):
        class Fake:
            failures = ()

            def search(self):
                raise walk.Blocked('the folder-picker check is blocked: could not expand RichOS', {'before': {'reply': 'kept'}})

            def pull(self):
                return {'pulled': 1}
        with tempfile.TemporaryDirectory() as tmp:
            report = {'steps': []}
            with contextlib.redirect_stdout(io.StringIO()):
                ok = walk.run(Fake(), ['search', 'pull'], Path(tmp), report)
            self.assertFalse(ok)
            self.assertEqual([(r['step'], r['outcome']) for r in report['steps']], [('search', 'BLOCKED'), ('pull', 'PASS')])
            self.assertEqual(report['steps'][0]['evidence'], {'before': {'reply': 'kept'}})


if __name__ == '__main__':
    unittest.main()
