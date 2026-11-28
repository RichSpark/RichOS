#!/usr/bin/env python3
"""The existing review handler on isolated framed connections, no real reviewer."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import shlex
import unittest
from unittest import mock

import codex_channels as c
import review_watch as rw


class Reviews(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="codex-review-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.environment = mock.patch.dict(os.environ, {
            "CODEX_COORDINATION_ROOT": str(self.root / "coord"),
            "REVIEW_WATCH_STATE_DIR": str(self.root / "review"),
            "SECOND_REVIEW_STATE_DIR": str(self.root / "second-review"),
            "CLAUDE_CONFIG_DIR": str(self.root / "claude"),
            "RICHOS_CLAUDE_HOME": str(self.root / "claude"),
            "RICHOS_ENTITY_ROOT": "",
        })
        self.environment.start()
        self.addCleanup(self.environment.stop)
        self.repo = self.root / "work"
        self.repo.mkdir()
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        (self.repo / "file").write_text("base")
        self.git("add", "file")
        self.git("-c", "core.hooksPath=/dev/null", "commit", "-m", "base")
        self.base = self.git("rev-parse", "HEAD")
        self.git("checkout", "-b", "codex/fixture")
        (self.repo / "file").write_text("implementation")
        self.git("add", "file")
        self.git("-c", "core.hooksPath=/dev/null", "commit", "-m", "change")
        self.tip = self.git("rev-parse", "HEAD")
        self.state = self.root / "app" / "engine-state"
        c.mkdir(self.state)
        self.scope = dict(version=1, state_root=str(self.state), entity_id="company-a", thread_id="chat-a")
        (self.state.parent / "entities.json").write_text(json.dumps(dict(version=2, entities=[
            dict(id="company-a", roots=[str(self.repo)], connected_repositories=[str(self.repo)]),
            dict(id="company-b", roots=[], connected_repositories=[])])))
        self.path = Path(c.connect("Exact user words", "fixture transcript line 1", scope=self.scope)["locator"])
        c.send(self.path, "ready", "## READY TO LAND: codex/fixture\nRepository: work\nCommit: " + self.tip + "\nClaims: implemented requested change")
        self.world = rw.AppWorld(str(Path(__file__).resolve().parents[2]), str(self.state), claude="/fixture/claude", accounts="/fixture/accounts")
        # The chats the app's one rule has let a turn through in (richos-core turn_gate.rs).
        self.open_chats(("company-a", "chat-a"), ("company-b", "chat-b"))
        # Real git and shared parser; no integration subprocess or global registry.
        self.world.integration_tip = lambda chain, repo: (self.base, "")

    def open_chats(self, *chats):
        (self.state / "turn-gate.json").write_text(json.dumps(dict(version=1, since_ms=0, open=[
            dict(entity_id=entity, thread_id=thread) for entity, thread in chats])))

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args], stderr=subprocess.DEVNULL, text=True).strip()

    def test_app_discovers_ready_once_with_exact_context_scope_and_existing_dedup(self):
        state = {}
        items, problems = self.world.codex_items(100, state)
        self.assertFalse(problems)
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual((item.repo, item.tip, item.base), (os.path.realpath(self.repo),self.tip, self.base))
        self.assertEqual(item.channel, dict(locator=str(self.path), message_id="ready"))
        self.assertIn("Exact user words", Path(item.words[0]).read_text())
        self.assertNotIn("Claims:", Path(item.words[0]).read_text())
        self.assertIn("Claims:", Path(item.claims[0]).read_text())
        args = item.args("handover")
        self.assertEqual(args[args.index("--author") + 1], "codex")
        self.assertIn("/fixture/claude", args)
        self.assertEqual(len(list(rw.due(items, rw.Book([], {}, []), 100, {}, 3600))), 1)
        running = {item.key: dict(trigger="handover", started_at=100)}
        self.assertEqual(list(rw.due(items, rw.Book([], running, []), 101, {}, 3600)), [])
        # Lose the review consumer's advisory positions. Persistent handover keys
        # and the existing Book remain the scheduling fence.
        state["channels"] = {}
        self.world.codex_items(101, state)
        self.assertEqual(len(state["channel_pending"]), 1)
        row = dict(id="review-1", repo=item.repo, work=item.work, tip=item.tip, trigger="handover", verdict="passed", reviewer="claude", reviewer_model="fixture")
        rw.publish_channel_results([row], state["channel_pending"])
        rw.publish_channel_results([row], state["channel_pending"])
        result = [r for r in c.read(self.path)["records"] if r.get("kind") == "review_result"]
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["reply_to"], "ready")
        incoming = [r for r in c.read(self.path, "to-rich")["records"] if r.get("kind") == "review_result"]
        self.assertEqual(incoming, result)
        self.assertEqual(list(rw.due(items, rw.Book([row], {}, []), 102, {}, 3600)), [])

    def test_app_reads_and_reviews_nothing_in_a_chat_the_app_has_not_opened(self):
        """Opening the app starts no review (the CEO, 2026-11-26: "there should have been
        absolutely zero usage after me just opening the app"). A READY in a chat the app's one rule
        has let no turn through in is not read, queued or answered; once the chat opens, the next
        look reviews it, once."""
        self.open_chats()
        state = {}
        self.assertEqual(self.world.codex_items(100, state), ([], []))
        self.assertEqual(state["channel_pending"], [])
        self.assertEqual(state["channels"], {}, "a shut chat's handover moved the review position")
        self.assertEqual(len(c.read(self.path)["records"]), 1, "a shut chat's handover got a review notice")
        (self.state / "turn-gate.json").write_text("{not json")
        self.assertEqual(self.world.codex_items(101, state), ([], []), "an unreadable record opened a chat")
        self.open_chats(("company-a", "chat-a"))
        items, problems = self.world.codex_items(102, state)
        self.assertFalse(problems)
        self.assertEqual([item.channel for item in items], [dict(locator=str(self.path), message_id="ready")])
        self.assertEqual(items[0].chat, hashlib.sha256(json.dumps(["company-a", "chat-a"], separators=(",", ":")).encode()).hexdigest())

    def test_app_discards_a_pending_review_reply_once_the_terminal_owns_the_pair(self):
        path = Path(c.connect("Automatic task", "Fixture")["locator"])
        p = path / "connection.json"
        c.save(p, dict(c.load(p), binding={"entity_id": "company-a", "thread_id": "chat-a"}))
        c.send(path, "automatic-ready", f"READY TO LAND: codex/automatic-fixture\nRepository: work\nCommit: {self.tip}")
        state = {}
        items, problems = self.world.codex_items(100, state)
        self.assertFalse(problems)
        item = next(item for item in items if item.channel["locator"] == str(path))
        self.assertTrue(self.world.may_start(item))

        c.takeover(path, {"entity_id": c.TERMINAL, "thread_id": "terminal-owner"})
        self.assertFalse(self.world.may_start(item))
        items, _ = self.world.codex_items(101, state)
        self.assertNotIn(str(path), [item.channel["locator"] for item in items])
        row = dict(id="old-app-review", repo=item.repo, work=item.work, tip=item.tip,
                   trigger="handover", verdict="passed", reviewer="claude", reviewer_model="fixture")
        rw.publish_channel_results([row], state["channel_pending"], self.world)
        self.assertEqual(c.read(path)["records"], [])
        self.assertFalse(any(r.get("kind") == "review_result" for r in c.read(path, "to-rich")["records"]))
        terminal = object.__new__(rw.World)
        terminal.config = ""
        with mock.patch.dict(rw.MONITOR, {"session": "terminal-owner"}):
            self.assertTrue(rw.channel_reply(path, "automatic-ready", "terminal-review", "Terminal verdict", terminal))
        self.assertEqual(c.read(path)["records"][0]["text"], "Terminal verdict")

    def test_no_review_process_starts_in_a_shut_chat_whatever_found_it(self):
        """Watcher.start is the one place a review process starts (spawn has no other caller). A
        handover from a shut chat, a worker workspace of a shut chat that ended or ran long, and a
        review stopped by the last quit and due again: none starts, and nothing is locked or
        recorded for it. In an open chat the same item starts."""
        watcher = rw.Watcher(str(Path(__file__).resolve().parents[2]), "", self.world)
        items, _ = self.world.codex_items(100, {})
        codex = items[0]
        worker = rw.Item("work-1", "worker", str(self.repo), self.tip, self.base, "ended", source="app")
        # The app's partition name for the chat (mega-lander app.py folder), computed here, not by the
        # module under test.
        partition = hashlib.sha256(json.dumps(["company-a", "chat-a"], separators=(",", ":")).encode()).hexdigest()
        worker.env = {"RICHOS_WORKSPACES_DIR": str(self.state / "workspaces" / partition)}
        stopped = dict(trigger="handover", ended_at=1, outcome="stopped")
        book = rw.Book([], {}, [dict(stopped, repo=worker.repo, tip=worker.tip, work=worker.work)], app=True)
        due = [it for it, _, _ in rw.due([codex, worker], book, 10 ** 6, {}, 3600)]
        self.assertEqual({id(it) for it in due}, {id(codex), id(worker)}, "the fixture's items are not due")
        self.open_chats()
        with mock.patch.object(watcher, "spawn", side_effect=AssertionError("a review process started in a shut chat")), \
                mock.patch.object(watcher, "take_lock", side_effect=AssertionError("a shut chat's review was locked")):
            for item in due:
                self.assertIsNone(watcher.start(item, "handover", 10 ** 6, 1))
        self.open_chats(("company-a", "chat-a"))
        started = []
        with mock.patch.object(watcher, "take_lock", side_effect=lambda item, *rest: started.append(item) and None):
            for item in due:
                watcher.start(item, "handover", 10 ** 6, 1)
        self.assertEqual({id(it) for it in started}, {id(codex), id(worker)}, "an open chat's review did not start")
        # A handover an earlier version queued names no chat: its connection's place does, so it
        # waits while its chat is shut and is reviewed once the chat opens.
        codex.chat = ""
        self.open_chats()
        with mock.patch.object(watcher, "take_lock", side_effect=AssertionError("an old handover of a shut chat was locked")):
            self.assertIsNone(watcher.start(codex, "handover", 10 ** 6, 1))
        self.open_chats(("company-a", "chat-a"))
        started.clear()
        with mock.patch.object(watcher, "take_lock", side_effect=lambda item, *rest: started.append(item) and None):
            watcher.start(codex, "handover", 10 ** 6, 1)
        self.assertEqual(started, [codex], "a handover queued by an earlier version never reaches review once its chat opens")
        # The same for an automatic connection: its place is _automatic/codex, and its chat is the
        # one it was bound to (review rv-20261126T151735Z-c45967b1-2484, finding 3).
        automatic = Path(c.connect("Review the delivered work", "fixture")["locator"])
        self.assertEqual(automatic.parts[-3:-1], (c.AUTOMATIC, "codex"))
        c.save(automatic / "connection.json", dict(c.load(automatic / "connection.json"), binding=dict(entity_id="company-a", thread_id="chat-a")))
        codex.channel = dict(locator=str(automatic), message_id="ready")
        self.open_chats()
        with mock.patch.object(watcher, "take_lock", side_effect=AssertionError("an old automatic handover of a shut chat was locked")):
            self.assertIsNone(watcher.start(codex, "handover", 10 ** 6, 1))
        self.open_chats(("company-a", "chat-a"))
        started.clear()
        with mock.patch.object(watcher, "take_lock", side_effect=lambda item, *rest: started.append(item) and None):
            watcher.start(codex, "handover", 10 ** 6, 1)
        self.assertEqual(started, [codex], "an old automatic handover never reaches review once its bound chat opens")
        # The terminal's watcher has no such record and starts as before.
        self.assertTrue(rw.World.may_start(object.__new__(rw.World), worker))

    def test_a_ready_from_before_is_reviewed_only_once_the_bridge_has_handed_it_to_stu(self):
        """A held handover never starts a paid review before the user acts (review
        rv-20261127T025408Z-0159fa0b-818a, finding 4: "Eligible for second review: ['old',
        'fresh']"). The READY was written while the app was closed. Codex writes a fresh one while
        it is open; the bridge sets the old one aside and hands Stu the fresh one, which opens the
        chat (richos-core codex_bridge.rs). The fresh READY is reviewed; the old one only once the
        bridge has handed it to Stu, after the user acted in that chat."""
        source = self.path / "to-rich.jsonl"
        bridge = self.state / "codex-watch"
        # The app opens: the bridge's record of each journal's length (codex_bridge.rs JOURNALS_AT_LAUNCH).
        c.mkdir(bridge)
        (self.state / rw.JOURNALS_AT_LAUNCH).write_text(json.dumps(dict(version=1, journals={os.path.realpath(source): source.stat().st_size})))
        c.send(self.path, "fresh", "## READY TO LAND: codex/fixture\nRepository: work\nCommit: " + self.tip + "\nClaims: one more change")
        items, problems = self.world.codex_items(100, {})
        self.assertFalse(problems)
        old, fresh = sorted(items, key=lambda item: item.channel["message_id"] != "ready")
        self.assertEqual((old.channel["message_id"], fresh.channel["message_id"]), ("ready", "fresh"))
        eligible = lambda: [item.channel["message_id"] for item in (old, fresh) if self.world.may_start(item)]
        self.assertEqual(eligible(), ["fresh"], "a READY the bridge has not taken was eligible for review")
        # The bridge set the old one aside and handed Stu the fresh one: its place is past both.
        records = list(c.records(source))
        c.mkdir(bridge / "held")
        (bridge / "held" / (self.path.name + ".jsonl")).write_text(json.dumps(dict(
            type="channel", locator=str(self.path), through=records[0][1], record=records[0][2])) + "\n")
        c.mkdir(bridge / "accepted")
        c.save(bridge / "accepted" / (self.path.name + ".json"), dict(through=records[-1][1], source_identity=c.identity(source)))
        self.assertEqual(eligible(), ["fresh"], "a READY the bridge set aside was eligible for review")
        # The user acts in that chat: the bridge hands Stu what it set aside.
        (bridge / "held" / (self.path.name + ".jsonl")).unlink()
        self.assertEqual(eligible(), ["ready", "fresh"], "a READY handed to Stu after the user acted was never reviewed")
        # An unreadable record holds what it cannot place; an app that writes none holds nothing here.
        (self.state / rw.JOURNALS_AT_LAUNCH).write_text("{not json")
        self.assertEqual(eligible(), [])
        (self.state / rw.JOURNALS_AT_LAUNCH).unlink()
        self.assertEqual(eligible(), ["ready", "fresh"])

    def test_unheaded_ready_uses_the_existing_scoped_handler(self):
        path = Path(c.connect("Original plain-message task", "fixture source", scope=self.scope)["locator"])
        text = "READY TO LAND: codex/fixture\nRepository: work\nCommit: " + self.tip + "\nClaims: same work"
        c.send(path, "plain-ready", text)
        state = {}
        items, problems = self.world.channel_items(100, state, [c.connection(path)])
        self.assertFalse(problems)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].channel, dict(locator=str(path), message_id="plain-ready"))
        self.assertEqual((items[0].repo, items[0].tip), (os.path.realpath(self.repo), self.tip))
        self.assertIn("Original plain-message task", Path(items[0].words[0]).read_text())
        self.assertIn(text, Path(items[0].claims[0]).read_text())
        self.assertEqual(c.read(path, "to-rich")["records"][0]["text"], text, "normalization never rewrites the source")

    def test_unheaded_status_or_acknowledgment_does_not_start_a_review(self):
        path = Path(c.connect("Original task", "fixture source", scope=self.scope)["locator"])
        c.send(path, "not-ready", "Not ready yet: codex/fixture is still running author proof")
        c.send(path, "ack-ready", "Acknowledged; I will post READY TO LAND for codex/fixture once the walk passes")
        c.send(path, "soon-ready", "Ready to land soon: codex/fixture still waits for its walk")
        c.send(path, "caps-soon-ready", "READY TO LAND soon: codex/fixture still waits for its walk")
        state = {}
        items, problems = self.world.channel_items(100, state, [c.connection(path)])
        self.assertFalse(problems)
        self.assertEqual(items, [], "ordinary status must not create unsolicited review work")
        self.assertEqual(state["channel_pending"], [])
        self.assertEqual(len(c.read(path)["records"]), 1, "no review result or held notice was generated")

    def test_base_first_handover_reviews_the_branch_tip(self):
        path = Path(c.connect("Review the workspace change", "fixture source", terminal_session="fixture")["locator"])
        c.send(path, "base-first", (
            "READY TO LAND: codex/fixture\n"
            f"Current main base: `{self.base}`.\n"
            f"Delivered work at `{self.tip}`.\n"
            "Repository: work only.\nProof passed."
        ))
        world = self.terminal_world()
        state = {}
        items, problems = world.channel_items(100, state, [c.connection(path)])
        self.assertFalse(problems)
        self.assertEqual([row["tip"] for row in state["channel_pending"]], [self.tip])
        self.assertEqual([(item.tip, item.base) for item in items], [(self.tip, self.base)])
        [(item, trigger, _)] = rw.due(items, rw.Book([], {}, []), 100, {}, 3600)
        args = item.args(trigger)
        self.assertEqual(args[args.index("--tip") + 1], self.tip)
        self.git("update-ref", "refs/heads/codex/fixture", self.base)
        state["channels"].clear()
        replayed, problems = world.channel_items(101, state, [c.connection(path)])
        self.assertFalse(problems)
        self.assertEqual([item.tip for item in replayed], [self.tip])
        self.assertEqual(len(state["channel_pending"]), 1)

    def test_labelled_tip_stays_pinned_even_if_branch_moves(self):
        self.git("update-ref", "refs/heads/codex/fixture", self.base)
        for label, sha in (("Commit", self.tip), ("Tip", self.tip[:12]), ("Head", self.tip)):
            with self.subTest(label=label):
                path = Path(c.connect("Review the delivered change", "fixture source", scope=self.scope)["locator"])
                c.send(path, "labelled", (
                    "READY TO LAND: codex/fixture\n"
                    f"Base: {self.base}\n"
                    f"{label}: `{sha}`\n"
                    "Repository: work"
                ))
                items, problems = self.world.channel_items(100, {}, [c.connection(path)])
                self.assertFalse(problems)
                self.assertEqual([item.tip for item in items], [self.tip])

    def test_unreviewable_range_is_reported_once_to_rich(self):
        for tip, base, reason in (
            (self.base, self.base, "already reachable"),
            (self.tip, None, "could not determine its merge base"),
        ):
            with self.subTest(reason=reason):
                path = Path(c.connect("Review the change", "fixture source", terminal_session="fixture")["locator"])
                c.send(path, "undue", f"READY TO LAND: codex/fixture\nCommit: {tip}\nRepository: work")
                state = {}
                world = self.terminal_world()
                world.merge_base_for = lambda repo, tip: base
                connection = [c.connection(path)]
                self.assertEqual(world.channel_items(100, state, connection), ([], []))
                state["channels"].clear()
                self.assertEqual(world.channel_items(101, state, connection), ([], []))
                self.assertEqual(state["channel_pending"][0]["tip"], tip)
                for direction in ("to-rich", "to-codex"):
                    [notice] = [row for row in c.read(path, direction)["records"] if row.get("kind") == "review_result"]
                    self.assertEqual(notice["reply_to"], "undue")
                    self.assertIn("codex/fixture", notice["text"])
                    self.assertIn(tip, notice["text"])
                    self.assertIn(reason, notice["text"])

    def test_landing_an_already_reviewed_commit_sends_no_range_notice(self):
        state = {}
        connections = [c.connection(self.path)]
        [item], _ = self.world.channel_items(100, state, connections)
        self.world.integration_tip = lambda chain, repo: (self.tip, "")
        reviewed = {(item.repo, item.tip, item.work)}
        self.assertEqual(self.world.channel_items(101, state, connections, reviewed), ([], []))
        self.assertFalse(any(row.get("kind") == "review_result" for row in c.read(self.path, "to-rich")["records"]))

    def test_legacy_unreviewable_range_is_reported_as_a_problem(self):
        world = self.terminal_world()
        ready, words = self.root / "ready.md", self.root / "words.md"
        ready.touch()
        words.write_text("## Instructions for codex/fixture\nReview the change.\n")
        state = {}
        with mock.patch.dict(os.environ, REVIEW_WATCH_TO_RICH=str(ready), REVIEW_WATCH_TO_CODEX=str(words)):
            world.codex_items(100, state)
            ready.write_text(f"## READY TO LAND: codex/fixture\nCommit: {self.base}\nRepository: work\n")
            world.codex_items(101, state)
            items, problems = world.codex_items(102, state)
        self.assertEqual(items, [])
        [problem] = problems
        self.assertIn(self.base, problem)
        self.assertIn("already reachable", problem)

    def terminal_world(self):
        world = rw.World.__new__(rw.World)
        world.config = ""
        world.repos = ["work"]
        world._merge_bases = {}
        world.repo_named = lambda name: str(self.repo) if name == "work" else ""
        world.integration_tip = lambda chain, repo: (self.base, "")
        return world

    def test_world_uses_same_handler_but_managed_terminal_does_not_compete(self):
        world = self.terminal_world()
        state = {}
        items, problems = world.channel_items(100, state, [c.connection(self.path)])
        self.assertEqual(len(items), 1)
        self.assertFalse(problems)
        old = c.root() / "rich-codex"
        c.mkdir(old)
        (old / "to-rich.md").write_text("preserved legacy")
        c.designate(self.scope, [old])
        with mock.patch.dict(os.environ, {"REVIEW_WATCH_TO_RICH": str(old / "to-rich.md")}):
            self.assertEqual(world.codex_items(100, {}), ([], []))

    def test_real_watcher_starts_one_worker_and_preserves_result_correspondence(self):
        fifo = self.root / "review-finish"
        os.mkfifo(fifo)
        calls = self.root / "review-calls"
        calls.mkdir()
        fifo_fd = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
        fake_python = self.root / "review-worker.py"
        fake_python.write_text("import json,os,sys\nfrom pathlib import Path\n"
            "p=Path(sys.argv[1])/str(os.getpid())\n"
            "with p.with_suffix('.incoming').open('w') as f:\n f.write(json.dumps(sys.argv[3:]));f.flush();os.fsync(f.fileno())\n"
            "os.replace(p.with_suffix('.incoming'),p.with_suffix('.json'))\n"
            "with open(sys.argv[2],'rb') as f:f.read(1)\n")
        fake = self.root / "second-review.sh"
        fake.write_text("#!/bin/bash\nexec " + shlex.join([os.sys.executable, "-B", str(fake_python), str(calls), str(fifo)]) + ' "$@"\n')
        self.world.registry_items = lambda now, seen: ([], [])
        watcher = rw.Watcher(self.world.engine_root, "", self.world)
        state = {}
        now = time.time()
        with mock.patch.dict(os.environ, {"REVIEW_WATCH_SECOND_REVIEW": str(fake)}):
            try:
                watcher.look(now, state)
                # Hang guard only; the written invocation and owned live lock
                # establish the verdict, never a worker's measured start speed.
                deadline = time.monotonic() + 30
                while not list(calls.glob("*.json")) and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(list(calls.glob("*.json")), "review worker did not publish its invocation")
                locks = list((self.root / "review/locks").glob("*.lock"))
                self.assertEqual(len(locks), 1)
                lock = json.loads(locks[0].read_text())
                self.assertEqual(lock["channel"], dict(locator=str(self.path), message_id="ready"))
                saved = rw.stall_watch._read_json(rw._p("shared.json"))
                saved["codex"]["channels"] = {}
                rw.stall_watch._write_json(rw._p("shared.json"), saved)
                watcher.look(now + 1, state)
                self.assertEqual(len(list(calls.glob("*.json"))), 1, "replay started another review")
                argv = json.loads(next(calls.glob("*.json")).read_text())
                self.assertEqual(argv[argv.index("--author") + 1], "codex")
                self.assertIn("Exact user words", Path(argv[argv.index("--words-file") + 1]).read_text())
                row = dict(id="fixture-verdict", repo=lock["repo"], work=lock["work"], tip=lock["tip"],
                           at=rw._dt.datetime.fromtimestamp(now, rw._dt.timezone.utc).isoformat(),
                           trigger="handover", verdict="passed", reviewer="claude", reviewer_model="fixture")
                rw.append_jsonl(rw.review_ledger(), row)
                # Release the fixture worker through its owned FIFO, then let
                # the real watcher settle it into the existing attempts ledger.
                os.write(fifo_fd, b"x")
                watcher.children[lock["pid"]].wait(timeout=30)
                watcher.look(now + 2, state)
                attempts = rw.read_jsonl(rw._p("attempts.jsonl"))
                self.assertEqual(attempts[-1]["outcome"], "verdict")
                self.assertEqual(attempts[-1]["channel"], lock["channel"])
                result = [r for r in c.read(self.path)["records"] if r.get("kind") == "review_result"]
                self.assertEqual(len(result), 1)
                self.assertEqual(result[0]["reply_to"], "ready")
                watcher.look(now + 3, state)
                self.assertEqual(len(list(calls.glob("*.json"))), 1)
                self.assertEqual(sum(r.get("kind") == "review_result" for r in c.read(self.path)["records"]), 1)
            finally:
                os.close(fifo_fd)
                watcher.stop_own(time.time())

    def test_existing_loss_budget_and_convergence_notices_return_on_origin(self):
        state = {}
        item = self.world.codex_items(100, state)[0][0]
        owner = dict(repo=item.repo, work=item.work, tip=item.tip, channel=item.channel,
                     outcome="lost", started_at=100, ended_at=101, name="codex", why="fixture failure")
        rw.publish_channel_results([], [owner])
        self.assertFalse(any(r.get("kind") == "review_result" for r in c.read(self.path)["records"]), "one loss must not create a new notification policy")
        rw.publish_channel_results([], [owner, dict(owner, started_at=102, ended_at=103)])
        rw.publish_channel_results([], [owner, dict(owner, started_at=102, ended_at=103)])
        self.assertEqual(sum("NO VERDICT TWICE" in r["text"] for r in c.read(self.path)["records"]), 1)
        rows = []
        for index, tip in enumerate([self.base, self.tip]):
            record = self.root / ("review-" + str(index))
            record.mkdir()
            (record / "verdict.json").write_text(json.dumps(dict(
                answer=dict(earlier_findings=[dict(id="finding-1", status="still-open", blocks=True)]),
                earlier_findings_in=[dict(id="finding-1", title="Unresolved issue")])) )
            rows.append(dict(id="review-" + str(index), repo=item.repo, work=item.work, tip=tip,
                             verdict="changes-requested", trigger="handover", record=str(record)))
        rw.publish_channel_results(rows, state["channel_pending"])
        result = c.read(self.path)["records"]
        self.assertEqual(sum("NOT CONVERGING" in r["text"] for r in result), 1)
        self.assertTrue(all(r.get("reply_to") == "ready" for r in result if r.get("kind") == "review_result"))

    def test_wrong_company_repository_and_split_result_write_remain_with_origin(self):
        other = Path(c.connect("Other task", "other transcript", scope=dict(self.scope, entity_id="company-b", thread_id="chat-b"))["locator"])
        c.send(other, "wrong", "## READY TO LAND: codex/fixture\nRepository: work\nCommit: " + self.tip)
        items, _ = self.world.codex_items(100, {})
        self.assertEqual(len(items), 1)
        self.assertTrue(any("no uniquely connected repository" in r["text"] for r in c.read(other)["records"]))
        original = c.append
        def fail_incoming(path, record):
            if path.name == "to-rich.jsonl":
                raise OSError("fixture failed after outgoing sync")
            return original(path, record)
        with mock.patch.object(c, "append", side_effect=fail_incoming):
            with self.assertRaises(OSError):
                rw.channel_reply(self.path, "ready", "split", "Exact verdict")
        rw.channel_reply(self.path, "ready", "split", "Exact verdict")
        self.assertEqual(sum(r["text"] == "Exact verdict" for r in c.read(self.path)["records"]), 1)
        self.assertEqual(sum(r["text"] == "Exact verdict" for r in c.read(self.path, "to-rich")["records"]), 1)
        self.assertFalse(any(r["text"] == "Exact verdict" for r in c.read(other)["records"]))


if __name__ == "__main__":
    unittest.main()
