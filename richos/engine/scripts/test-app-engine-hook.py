#!/usr/bin/env python3
"""Synthetic tests of the exact desktop wrapper and canonical Stop analyzer."""
import contextlib
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ENGINE = Path(__file__).resolve().parents[1]


class DesktopHooks(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(prefix="desktop hooks ")
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name).resolve()
        self.coordination = self.root / "coordination"
        (self.coordination / ".claude/agents").mkdir(parents=True)
        (self.coordination / "orchestration.config").write_text("")
        (self.coordination / ".claude/agents/worker.md").write_text("---\nname: worker\nmodel: sonnet\n---\n")
        self.scope = self.root / "scope.json"
        self.scope.write_text(json.dumps({"version": 1, "actions_allowed": True}))
        self.env = {**os.environ, "RICHOS_APP_STATE": str(self.root / "state"),
            "RICHOS_APP_SCOPE": str(self.scope), "RICHOS_ENTITY_ROOT": str(self.coordination),
            "RICHOS_ENGINE_ROOT": str(ENGINE), "RICHOS_SA_ENTITY_ROOT": str(self.coordination),
            "RICHOS_SA_TEAMS_DIR": str(self.root / "teams"),
            "RICHOS_WORKSPACES_DIR": str(self.root / "workspaces"),
            "STALL_WATCH_STATE_DIR": str(self.root / "stall-watch"),
            "CLAUDE_PROJECT_DIR": str(self.coordination), "PYTHONDONTWRITEBYTECODE": "1",
            # The turn end runs every registered Stop check, and some read machine-wide stores
            # (the escalation ledger, the land leases): the engine's own sandbox convention keeps
            # them in the fixture (machine_settings.claude_home).
            "CLAUDE_CONFIG_DIR": str(self.root / "claude-home"), "HOME": str(self.root / "home")}
        (self.root / "home").mkdir()
        subprocess.run(["git", "init", "-q", str(self.coordination)], check=True, capture_output=True)

    def hook(self, event, **fields):
        payload = {"hook_event_name": event, "session_id": "fictional-session", "prompt_id": "fictional-turn",
            "cwd": str(self.coordination), **fields}
        return subprocess.run([sys.executable, str(ENGINE / "scripts/app-engine-hook.py")],
            input=json.dumps(payload), text=True, capture_output=True, env=self.env, timeout=25)

    def native_transcript(self, prompt):
        """Claude Code's own transcript of this turn, the one the guards read."""
        transcript = self.root / "transcript.jsonl"
        transcript.write_text(json.dumps({"type": "user", "isSidechain": False, "promptId": "fictional-turn",
                                          "message": {"role": "user", "content": prompt}}) + "\n")
        return str(transcript)

    def test_stop_refuses_a_claim_of_dispatch_without_dispatch(self):
        transcript = self.native_transcript("Please delegate this work.")
        self.assertEqual(self.hook("UserPromptSubmit", prompt="Please delegate this work.",
                                   transcript_path=transcript).returncode, 0)
        result = self.hook("Stop", transcript_path=transcript,
            last_assistant_message="I'm dispatching Worker now.", stop_hook_active=False)
        self.assertEqual(result.returncode, 2, result.stderr + result.stdout)
        self.assertIn("dispatch", result.stderr.lower())

    def _wait_on_file(self):
        import time
        holds = self.root / "workspaces" / "holds"
        holds.mkdir(parents=True)
        (holds / "stream-b.json").write_text(json.dumps({"name": "stream-b", "what": "Stream B of his order",
            "why": "on hold, deliberately", "end": "", "at": time.time() - 31 * 60, "session_id": "a-stu-session"}))

    def test_richs_turn_opens_with_due_work_once_while_no_watcher_runs(self):
        """Orchestration reliability R5/R6: with no healthy watcher for this conversation,
        Rich's turn opens with the due work (a hold Stu's lease made included), once per
        change; never the old wall at every turn."""
        self._wait_on_file()
        result = self.hook("UserPromptSubmit", prompt="How is it going?")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        context = json.loads(result.stdout)["hookSpecificOutput"]["additionalContext"]
        self.assertIn("STALL WATCH NOT ACTIVE", context)
        self.assertIn("stream-b", context)
        self.assertNotIn("HELD BY RICH", context)
        again = self.hook("UserPromptSubmit", prompt="And now?")
        self.assertEqual((again.returncode, again.stdout.strip()), (0, ""))

    def test_due_work_retries_after_a_failed_prompt_output_flush(self):
        hook = self._hook_in_process("app_engine_hook_due_retry")
        ws = hook.load("workspaces_due_fixture", ENGINE / "mega-lander/workspaces.py")
        hook.load("work_fixture", ENGINE / "mega-lander/app.py").W = ws
        session = "fictional-session"
        payload = {"hook_event_name": "UserPromptSubmit", "session_id": session,
                   "cwd": str(self.coordination), "prompt": "What is due?"}
        milestone = self.root / "state" / "home-stage-notice.json"
        milestone.parent.mkdir()
        milestone.write_text(json.dumps({"stage": 4, "name": "The River", "count": 1312}))

        class FailedFlush(io.StringIO):
            def flush(self):
                raise BrokenPipeError("fixture desktop output failed")

        with patch.object(ws, "now", return_value=1800000000), \
                patch.object(ws, "_monitor_health", return_value=(False, "stall-watch: inactive")):
            ws.hold("expired-timer", "Expired timer", "at:2020-01-01T00:00:00Z", "Due now", session)
            with self.assertRaises(BrokenPipeError):
                hook.main(io.StringIO(json.dumps(payload)), FailedFlush())
            after_failure = ws.load_session(session) or {}

            out = io.StringIO()
            hook.main(io.StringIO(json.dumps(payload)), out)
            context = json.loads(out.getvalue())["hookSpecificOutput"]["additionalContext"]
            self.assertIn("expired-timer", context)
            self.assertIn("HOME PICTURE STAGE REACHED", context)
            self.assertNotIn("fallback_notice", after_failure)
            self.assertEqual(ws.load_session(session)["fallback_kind"], "due")

            quiet = io.StringIO()
            hook.main(io.StringIO(json.dumps(payload)), quiet)
            self.assertEqual(quiet.getvalue(), "")

    def test_richs_next_turn_opens_with_a_home_picture_stage_reached_once_and_stus_never(self):
        """CEO 2026-11-14: a hook notifies Rich when a milestone is reached. The app writes the
        notice file; Rich's next turn opens with the fact, once; Stu's turn leaves it for Rich."""
        notice = self.root / "state" / "home-stage-notice.json"
        notice.parent.mkdir(parents=True, exist_ok=True)
        notice.write_text(json.dumps({"stage": 4, "name": "The River", "count": 1312}))
        (self.root / "state/evidence/fictional-session").mkdir(parents=True)
        binding = self.root / "state/evidence/fictional-session/binding.json"
        binding.write_text('{"role": "stu"}')
        stu = self.hook("UserPromptSubmit", prompt="Carry on.")
        self.assertEqual((stu.returncode, stu.stdout.strip()), (0, ""), stu.stderr)
        self.assertTrue(notice.exists(), "Stu's turn took Rich's notice")
        binding.write_text('{"role": "rich"}')
        result = self.hook("UserPromptSubmit", prompt="Good morning.")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        answer = json.loads(result.stdout)["hookSpecificOutput"]
        self.assertEqual(answer["hookEventName"], "UserPromptSubmit")
        self.assertEqual(answer["additionalContext"], "HOME PICTURE STAGE REACHED: the user's loro picture on the "
                         "home screen reached stage 4 of 6, \"The River\", at 1,312 memories.")
        self.assertFalse(notice.exists(), "the notice was not taken")
        again = self.hook("UserPromptSubmit", prompt="And now?")
        self.assertEqual((again.returncode, again.stdout.strip()), (0, ""))
        # a file that is not a notice says nothing and is not an error
        notice.write_text('{"stage": 9, "name": "", "count": -1}')
        bad = self.hook("UserPromptSubmit", prompt="Hello?")
        self.assertEqual((bad.returncode, bad.stdout.strip()), (0, ""), bad.stderr)

    def test_home_milestone_retries_after_outer_flush_failure_and_preserves_a_new_stage(self):
        hook = self._hook_in_process("app_engine_hook_milestone_retry")
        root = self.root / "state"
        root.mkdir()
        source = root / "home-stage-notice.json"
        source.write_text(json.dumps({"stage": 4, "name": "The River", "count": 1312}))
        payload = {"hook_event_name": "UserPromptSubmit", "session_id": "fictional-session",
                   "cwd": str(self.coordination), "prompt": "Good morning."}
        case = self

        class FailedFlush(io.StringIO):
            def flush(self):
                with (root / ".home-stage-notice.lock").open("a") as other:
                    with case.assertRaises(BlockingIOError):
                        fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
                new = source.with_suffix(".tmp")
                new.write_text(json.dumps({"stage": 5, "name": "The Forest", "count": 2000}))
                new.replace(source)
                raise BrokenPipeError("fixture output failure")

        with self.assertRaises(BrokenPipeError):
            hook.main(io.StringIO(json.dumps(payload)), FailedFlush())
        self.assertTrue(source.exists(), "the producer's next stage was lost")
        for stage in ("stage 4 of 6", "stage 5 of 6"):
            out = io.StringIO()
            hook.main(io.StringIO(json.dumps(payload)), out)
            self.assertIn(stage, json.loads(out.getvalue())["hookSpecificOutput"]["additionalContext"])
        out = io.StringIO()
        hook.main(io.StringIO(json.dumps(payload)), out)
        self.assertEqual(out.getvalue(), "")
        self.assertFalse(source.exists())

    def test_the_apps_keep_alive_message_takes_no_notice_meant_for_richs_next_turn(self):
        """Keep chat alive (CEO 2026-11-16): the app's own keep-alive message is not a turn of
        Rich's. Due work and a home picture stage waiting for his next turn are said once, so
        neither is said into it; his next real turn still opens with both."""
        self._wait_on_file()
        notice = self.root / "state" / "home-stage-notice.json"
        notice.parent.mkdir(parents=True, exist_ok=True)
        notice.write_text(json.dumps({"stage": 4, "name": "The River", "count": 1312}))
        kept = self.hook("UserPromptSubmit", prompt="<richos-keep-alive>The RichOS app sent this by itself to keep "
                         "this chat ready.</richos-keep-alive>")
        self.assertEqual((kept.returncode, kept.stdout.strip()), (0, ""), kept.stderr)
        self.assertTrue(notice.exists(), "the keep-alive took the notice of Rich's next turn")
        result = self.hook("UserPromptSubmit", prompt="Good morning.")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        context = json.loads(result.stdout)["hookSpecificOutput"]["additionalContext"]
        self.assertIn("STALL WATCH NOT ACTIVE", context)
        self.assertIn("HOME PICTURE STAGE REACHED", context)
        self.assertFalse(notice.exists(), "the notice was not taken by the real turn")

    def test_a_reply_holding_work_reaches_the_lead_at_the_apps_turn_end_and_records_nothing(self):
        """Orchestration reliability R1 on the app host: the deferral check is report only,
        and reaches Rich as Stop additionalContext, in one JSON answer."""
        # The app's Stop reads Claude Code's own transcript of the turn, as the terminal's does.
        transcript = self.native_transcript("How is it going?")
        self.assertEqual(self.hook("UserPromptSubmit", prompt="How is it going?",
                                   transcript_path=transcript).returncode, 0)
        result = self.hook("Stop", last_assistant_message="Spelling work is on hold, deliberately.",
                           transcript_path=transcript, stop_hook_active=False)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(sorted((self.root / "workspaces" / "holds").glob("held-*.json")), [])
        answer = json.loads(result.stdout)["hookSpecificOutput"]
        self.assertEqual(answer["hookEventName"], "Stop")
        self.assertIn("DEFERRAL CHECK (unverified", answer["additionalContext"])
        self.assertIn("Spelling work is on hold, deliberately.", answer["additionalContext"])

    def test_stus_turn_carries_no_hold_lines(self):
        self._wait_on_file()
        (self.root / "state/evidence/fictional-session").mkdir(parents=True)
        (self.root / "state/evidence/fictional-session/binding.json").write_text('{"role": "stu"}')
        result = self.hook("UserPromptSubmit", prompt="Carry on.")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertNotIn("stream-b", result.stdout)

    def test_stu_cannot_read_linkedin_himself_and_rich_still_can(self):
        reader = "mcp__richos_linkedin__read_profile"
        read = {"tool_name": reader, "tool_use_id": "read-1", "tool_input": {"url": "https://www.linkedin.com/in/ada-walker/"}}
        self.assertEqual(self.hook("PreToolUse", **read).returncode, 0, "an unbound session is not refused")
        (self.root / "state/evidence/fictional-session").mkdir(parents=True, exist_ok=True)
        binding = self.root / "state/evidence/fictional-session/binding.json"
        binding.write_text('{"role": "rich"}')
        rich = self.hook("PreToolUse", **read)
        self.assertEqual(rich.returncode, 0, rich.stderr + rich.stdout)
        binding.write_text('{"role": "stu"}')
        stu = self.hook("PreToolUse", **read)
        self.assertEqual(stu.returncode, 2, stu.stderr + stu.stdout)
        self.assertIn("teammate's tool", stu.stderr)
        self.assertIn("Nothing was opened", stu.stderr)
        self.assertIn("LinkedIn reader", stu.stderr)
        self.assertIn(reader, stu.stderr)
        # The reader for any website is a teammate's tool in the same way, every tool of it.
        for name in ["open_page", "press", "close_page"]:
            tool = "mcp__richos_browser__" + name
            binding.write_text('{"role": "rich"}')
            self.assertEqual(self.hook("PreToolUse", tool_name=tool, tool_use_id="page-" + name, tool_input={}).returncode, 0)
            binding.write_text('{"role": "stu"}')
            stu = self.hook("PreToolUse", tool_name=tool, tool_use_id="page-" + name, tool_input={})
            self.assertEqual(stu.returncode, 2, stu.stderr + stu.stdout)
            self.assertIn("browser reader is a teammate's tool", stu.stderr)
            self.assertIn(tool, stu.stderr)
            self.assertIn("Nothing was opened", stu.stderr)
        # Stu's other tools are not touched by it.
        self.assertEqual(self.hook("PreToolUse", tool_name="Read", tool_use_id="read-2",
                                   tool_input={"file_path": str(self.scope)}).returncode, 0)

    def test_native_response_formatting_records_evidence_without_opening_a_work_grant(self):
        self.scope.write_text('{"version":1,"actions_allowed":false}')
        for event in ("PreToolUse", "PostToolUse"):
            result = self.hook(event, tool_name="StructuredOutput", tool_use_id="format-reply", tool_input={"reply":"Ready."})
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(json.loads(self.scope.read_text())["actions_allowed"])
        self.assertTrue((self.root / "state/evidence/fictional-session/callbacks.jsonl").exists())
        denied = self.hook("PreToolUse", tool_name="StructuredOutput", agent_id="a-worker", tool_input={"reply":"Not the main session"})
        self.assertEqual(denied.returncode, 2)
        for tool in ("Bash", "Read", "Agent"):
            self.assertEqual(self.hook("PreToolUse", tool_name=tool, tool_input={}).returncode, 2)

    def test_closed_grant_refuses_new_tools_before_recording_an_attempt(self):
        self.scope.write_text('{"version":1,"actions_allowed":false}')
        result = self.hook("PreToolUse", tool_name="Bash", tool_use_id="tool-1", tool_input={"command":"true"})
        self.assertEqual(result.returncode, 2)
        self.assertFalse((self.root / "state/evidence/fictional-session/callbacks.jsonl").exists())
        self.assertEqual(self.hook("Stop", last_assistant_message="I'm dispatching Worker now.").returncode, 0)

    def test_reading_context_requires_an_open_grant(self):
        read = self.hook("PreToolUse", tool_name="Read", tool_use_id="open-read",
                         tool_input={"file_path": str(self.scope)})
        self.assertEqual(read.returncode, 0, read.stderr + read.stdout)
        self.scope.write_text(json.dumps({"version": 1, "actions_allowed": False}))
        for tool in ("Read", "Write", "Bash", "Agent", "mcp__richos_assignments__record"):
            denied = self.hook("PreToolUse", tool_name=tool, tool_use_id="closed-action", tool_input={})
            self.assertEqual(denied.returncode, 2, tool + denied.stderr)
            self.assertIn("This app turn is stopped", denied.stderr)

    def test_a_dispatched_worker_still_acts_after_the_turn_that_dispatched_it_ended(self):
        """The turn's grant is the LEASE's; a background worker's is its receipt's.

        Measured 2026-09-18 (`work_lease_roundtrip`, that run's own `callbacks.jsonl` row
        21, the worker's last words): with the turn closed, the worker's every tool call —
        including `SubagentHandback` — was refused with the sentence below, so it changed
        nothing and its worktree was then disposed of as landed. It is dispatched
        `run_in_background: true` and does ALL of its work after that turn has ended.

        Admitted here is not waved through: the call goes on to `guard-sealed-worktree.sh`
        and to `app.py`'s `worker_context`, which refuses any agent id that does not join
        exactly one live receipt of this session. There is no receipt in this fixture, so
        the attempt is still refused — by the WORKER's gate, naming the worker's own
        reason, and with the attempt recorded, which the turn gate refuses before
        recording anything."""
        self.scope.write_text(json.dumps({"version": 1, "actions_allowed": False,
                                          "background_work_allowed": True}))
        result = self.hook("PreToolUse", tool_name="Bash", tool_use_id="tool-2",
                           agent_id="a1b2c3d4e5f6a7b8c", tool_input={"command": "true"})
        self.assertNotIn("This app turn is stopped", result.stderr)
        self.assertTrue((self.root / "state/evidence/fictional-session/callbacks.jsonl").exists(),
                        "the worker's attempt was not even recorded")
        # Its own gate, not the turn's, and it is the one that answers.
        self.assertEqual(result.returncode, 2)

        # FAIL CLOSED both ways: no standing grant, or no worker identity, and the turn
        # gate is exactly as closed as it was before.
        self.scope.write_text('{"version":1,"actions_allowed":false}')
        without_grant = self.hook("PreToolUse", tool_name="Bash", tool_use_id="tool-3",
                                  agent_id="a1b2c3d4e5f6a7b8c", tool_input={"command": "true"})
        self.assertEqual(without_grant.returncode, 2)
        self.assertIn("This app turn is stopped", without_grant.stderr)
        self.scope.write_text(json.dumps({"version": 1, "actions_allowed": False,
                                          "background_work_allowed": True}))
        lease_itself = self.hook("PreToolUse", tool_name="Bash", tool_use_id="tool-4",
                                 tool_input={"command": "true"})
        self.assertEqual(lease_itself.returncode, 2)
        self.assertIn("This app turn is stopped", lease_itself.stderr)

    def test_missing_or_corrupt_grant_fails_closed(self):
        for content in ('{', '{"version":99,"actions_allowed":true}'):
            self.scope.write_text(content)
            self.assertEqual(self.hook("PreToolUse", tool_name="Read", tool_use_id="tool-1").returncode, 2)
        self.scope.unlink()
        self.assertEqual(self.hook("PreToolUse", tool_name="Read", tool_use_id="tool-1").returncode, 2)

    def test_provider_callbacks_are_kept_whole_and_no_second_transcript_is_written(self):
        """Fails on main 47e314bb6, whose hook wrote guard-transcript.jsonl beside callbacks.jsonl
        (richos-hq docs/research/2026-10-31-app-terminal-differences.md finding 10)."""
        transcript = self.native_transcript("Fictional request")
        self.assertEqual(self.hook("UserPromptSubmit", prompt="Fictional request", transcript_path=transcript).returncode, 0)
        self.assertEqual(self.hook("PreToolUse", tool_name="Read", tool_use_id="tool-7", transcript_path=transcript,
                                   tool_input={"file_path":"fixture"}).returncode, 0)
        folder = self.root / "state/evidence/fictional-session"
        self.assertFalse((folder / "guard-transcript.jsonl").exists(), "a second copy of the transcript was written")
        rows = [json.loads(line)["callback"] for line in (folder / "callbacks.jsonl").read_text().splitlines()]
        self.assertEqual([(row["hook_event_name"], row["transcript_path"]) for row in rows],
                         [("UserPromptSubmit", transcript), ("PreToolUse", transcript)])
        self.assertEqual(rows[1]["tool_use_id"], "tool-7")
        self.assertEqual((folder / "callbacks.jsonl").stat().st_mode & 0o777, 0o600)

    def test_malformed_dispatch_is_refused_by_canonical_guard(self):
        result = self.hook("PreToolUse", tool_name="Agent", tool_use_id="tool-8",
            tool_input={"subagent_type":"worker", "prompt":"Edit an arbitrary file"})
        self.assertEqual(result.returncode, 2)

    def test_stu_native_tools_do_not_inherit_a_jobs_stopped_authority(self):
        import hashlib
        partition = hashlib.sha256(b'["company","thread"]').hexdigest()
        assignments = self.root / "state/assignments" / partition
        assignments.mkdir(parents=True)
        stopped = {"ledger_ref":"ledger:thread:stopped", "sha256":"a" * 64}
        (assignments / "job.json").write_text(json.dumps({"schema":1, "id":"job",
            "entity_id":"company", "thread_id":"thread", "obligation_id":"work-job",
            "instruction_ledger_ref":stopped["ledger_ref"], "instruction_sha256":stopped["sha256"],
            "state":"interrupted", "user_stop_requested_at_ms":1234}))
        grant = {"version":1, "actions_allowed":True, "background_work_allowed":True,
            "binding":{"entity_id":"company", "thread_id":"thread", "session_id":"fictional-session", "turn_id":"peer:1"}}
        # Old saved metadata must not become a per-action grant either.
        for instruction in [None, stopped, {"ledger_ref":"ledger:thread:other", "sha256":"b" * 64}]:
            self.scope.write_text(json.dumps({**grant, "user_instruction":instruction}))
            for tool, args in [("Bash", {"command":"true", "run_in_background":False, "timeout":30000, "description":"Unchanged command"}),
                               ("Write", {"file_path":str(self.coordination / "result.txt"), "content":"A continues"}),
                               ("Read", {"file_path":str(self.scope)}),
                               ("TaskOutput", {"task_id":"command-for-other-job", "block":False, "timeout":1000}),
                               ("mcp__richos_status__send", {"text":"Stopped B; continuing A"}),
                               ("mcp__richos_questions__withdraw", {"question_id":"own-question", "reason":"Stopped"})]:
                result = self.hook("PreToolUse", tool_name=tool, tool_use_id="direct-" + tool, tool_input=args)
                self.assertEqual(result.returncode, 0, tool + result.stderr)
                output = json.loads(result.stdout).get("hookSpecificOutput", {}) if result.stdout.strip() else {}
                self.assertNotIn("updatedInput", output, "native arguments must stay unchanged")
        self.assertFalse((self.coordination / "result.txt").exists(), "the fixture only runs the production hook")
        self.scope.write_text(json.dumps({**grant, "background_work_allowed":False}))
        rich = self.hook("PreToolUse", tool_name="Bash", tool_use_id="rich-command", tool_input={"command":"true", "run_in_background":False})
        self.assertEqual(rich.returncode, 0, rich.stderr)
        rich_output = json.loads(rich.stdout).get("hookSpecificOutput", {}) if rich.stdout.strip() else {}
        self.assertNotIn("updatedInput", rich_output, "Rich's commands run as he issued them")

    def test_stus_own_ordinary_bash_runs_in_the_foreground_as_in_the_terminal(self):
        """§129 forced Stu's own Bash into the background so a job's Stop could end it by its task.
        On Claude Code 2.1.314 a foreground command is a native task with its own id: the job's
        Stop ends it alone with stop_task (work_host.rs
        a_jobs_stop_of_stus_foreground_command_leaves_another_jobs_worker_running). So his command now
        runs as he issued it and waits for its own end, as in the terminal. On 1005c35e8 the hook
        answered this call with updatedInput carrying run_in_background: true."""
        self.scope.write_text(json.dumps({"version":1, "actions_allowed":True, "background_work_allowed":True,
            "binding":{"entity_id":"company", "thread_id":"thread", "session_id":"fictional-session", "turn_id":"peer:1"}}))
        args = {"command":"python3 heartbeat.py beat b 300", "description":"work-b: heartbeat"}
        result = self.hook("PreToolUse", tool_name="Bash", tool_use_id="stu-foreground", tool_input=args)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = json.loads(result.stdout).get("hookSpecificOutput", {}) if result.stdout.strip() else {}
        self.assertNotIn("run_in_background", output.get("updatedInput") or {},
                         "Stu's own foreground command must not be moved to the background")


    def test_an_agent_dispatch_answers_with_one_envelope_so_its_updated_input_reaches_the_teammate(self):
        """Claude Code acts on a hook's stdout only when it is ONE JSON object (measured on 2.1.306:
        an Agent hook that printed a context object before its answer left the prompt unchanged).
        The canonical guards forward their own output, so a dispatch printed several, and the
        repository's own instruction file never reached the worker (folder-instructions walk of
        2026-10-21). The hook now answers an Agent call with one merged envelope."""
        import importlib.util, io
        spec = importlib.util.spec_from_file_location("app_engine_hook_one", ENGINE / "scripts/app-engine-hook.py")
        hook = importlib.util.module_from_spec(spec); spec.loader.exec_module(hook)
        delivered = {"subagent_type": "richos-app-engine:norm", "prompt": "the full prompt", "name": "norm-sonnet-1"}
        def handle(payload):
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": "a guard's note"}}))
            print("a guard's plain line")
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "updatedInput": delivered}}))
        hook.handle = handle
        out = io.StringIO()
        hook.main(io.StringIO(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Agent"})), out)
        lines = [line for line in out.getvalue().splitlines() if line.strip()]
        self.assertEqual(len(lines), 1, out.getvalue())
        answer = json.loads(lines[0])["hookSpecificOutput"]
        self.assertEqual(answer["updatedInput"], delivered)
        self.assertEqual(answer["additionalContext"], "a guard's note")
        self.assertNotIn("permissionDecision", answer, "merging decides nothing a guard did not")
        # A refusal among them is never softened by a later answer.
        def refusing(payload):
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                     "permissionDecisionReason": "refused"}}))
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "allow",
                                                     "updatedInput": delivered}}))
        hook.handle = refusing
        out = io.StringIO()
        hook.main(io.StringIO(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Agent"})), out)
        self.assertEqual(json.loads(out.getvalue())["hookSpecificOutput"]["permissionDecision"], "deny")

    def test_each_dispatch_guard_gets_at_least_the_budget_the_engine_registers_for_it(self):
        """A dispatch failed with "guard-worktree-isolation.sh timed out after 20 seconds" (follow-up
        "app work tools refused dispatches for unexplained reasons", 2026-10-28). That guard waits
        up to 30 s for the registry lock and runs Pierce inside register-spawn, and the engine's own
        registration (hooks/hooks.json, the terminal's) gives it 330 s; the app gave every guard 20."""
        import importlib.util, types
        spec = importlib.util.spec_from_file_location("app_engine_hook_budgets", ENGINE / "scripts/app-engine-hook.py")
        hook = importlib.util.module_from_spec(spec); spec.loader.exec_module(hook)
        given = {}
        def run(command, payload, timeout=20):
            given[Path(command[-1]).name] = timeout
        real_load = hook.load
        work = types.SimpleNamespace(
            browser_reader=lambda tool: None,  # app.py's function the hook reads
            validate_shell_target=lambda payload: None, worker_context=lambda active, payload: None,
            dispatch_intent=lambda *args, **kwargs: None,
            W=types.SimpleNamespace(barrier=lambda payload: ("LEAD", ""), _recovery_adapter=lambda: (
                types.SimpleNamespace(cancellation_notice=lambda host, session: None), None)))
        def load(name, path):
            if path.name == "app-evidence.py":
                return types.SimpleNamespace(capture=lambda payload, *args, **kwargs: payload)
            if path.name == "app.py":
                return work
            return real_load(name, path)
        hook.run, hook.load = run, load
        saved = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(saved)))
        os.environ.update(self.env)
        with contextlib.redirect_stdout(io.StringIO()):
            hook.handle({"hook_event_name": "PreToolUse", "tool_name": "Agent", "session_id": "fictional-session",
                         "tool_use_id": "fictional-call", "cwd": str(self.coordination),
                         "tool_input": {"name": "worker-sonnet-1", "subagent_type": "worker", "prompt": "fictional"}})
        registered = {}
        for group in json.loads((ENGINE / "hooks/hooks.json").read_text())["hooks"]["PreToolUse"]:
            if group.get("matcher") == "Agent":
                for entry in group["hooks"]:
                    registered[entry["command"].split("/")[-1]] = entry["timeout"]
        self.assertIn("guard-worktree-isolation.sh", given, given)
        self.assertGreaterEqual(given["guard-worktree-isolation.sh"], registered["guard-worktree-isolation.sh"])
        # guard-pierce.sh's bounded inspection has its own line above the loop (315 s, inside the
        # app's outer PreToolUse budget); every guard the loop runs takes the registered budget.
        for guard, timeout in given.items():
            if guard in registered and guard != "guard-pierce.sh":
                self.assertGreaterEqual(timeout, registered[guard], guard)

    def test_the_hook_compiles_its_modules_once_per_installation_and_never_into_the_engine(self):
        """Some twenty modules were compiled again for every message and every tool: 0.43 s a call became
        0.11 s (2026-12-28). A delivered file carries a fixed time, so a cache must not outlive its engine."""
        folder = self.root / "state" / "hook-bytecode"
        old = folder / "1" / "earlier-engine.pyc"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"stale")
        before = {path: path.stat().st_mtime_ns for path in (ENGINE / "mega-lander").rglob("*.pyc")}
        read = {"tool_name": "Read", "tool_input": {"file_path": str(self.coordination / "x")}}
        self.assertEqual(self.hook("PreToolUse", tool_use_id="first", **read).returncode, 0)
        self.assertFalse(old.exists(), "an earlier installation's modules are gone")
        kept = {path: path.stat().st_mtime_ns for path in folder.rglob("workspaces*.pyc")}
        self.assertEqual(len(kept), 1, kept)
        self.assertEqual(self.hook("PreToolUse", tool_use_id="second", **read).returncode, 0)
        self.assertEqual({path: path.stat().st_mtime_ns for path in folder.rglob("workspaces*.pyc")}, kept)
        self.assertEqual({path: path.stat().st_mtime_ns for path in (ENGINE / "mega-lander").rglob("*.pyc")}, before)

    def test_a_leads_own_call_starts_the_lock_out_guard_only_when_it_has_something_to_say(self):
        """The guard is a shell and three Pythons, half a second in front of every tool Rich uses himself,
        the card for a job on the Mac among them (2026-12-28). A lead's verdict is read in this process;
        a worker's call and every verdict that is not a plain yes still go to the guard itself."""
        hook = self._hook_in_process("app_engine_hook_lead_guard")
        started = []
        hook.run = lambda command, payload, timeout=20: started.append(Path(command[-1]).name)
        registry = hook.load("workspaces_lead_guard", ENGINE / "mega-lander/workspaces.py")
        work = hook.load("work", ENGINE / "mega-lander/app.py")
        call = {"hook_event_name": "PreToolUse", "tool_name": "mcp__richos_vision__begin", "session_id": "fictional-session",
                "tool_use_id": "card", "cwd": str(self.coordination), "tool_input": {"apps": ["TextEdit"]}}
        work.W.barrier = registry.barrier
        hook.handle(dict(call))
        self.assertEqual(started, [], "the registry says yes to this lead")
        for word in ("FORBIDDEN", "RECOVERY"):
            work.W.barrier = lambda payload: (word, "why")
            hook.handle(dict(call))
        self.assertEqual(started, ["guard-sealed-worktree.sh"] * 2)
        work.W.barrier = lambda payload: ("LEAD", "")
        hook.handle(dict(call, agent_id="a-worker"))
        self.assertEqual(started, ["guard-sealed-worktree.sh"] * 3, "a worker's call always asks the guard")

    # --- §154: the app runs the terminal's own dispatch guards and turn-end checks ----------------
    # (Hank's audit, richos-hq docs/research/2026-10-31-app-terminal-differences.md, findings 7, 8)

    def _hook_in_process(self, name):
        """The production hook, loaded here, with the app's evidence capture and dispatch adapter
        stubbed so only the engine guards and checks it starts are real."""
        import importlib.util, types
        spec = importlib.util.spec_from_file_location(name, ENGINE / "scripts/app-engine-hook.py")
        hook = importlib.util.module_from_spec(spec); spec.loader.exec_module(hook)
        work = types.SimpleNamespace(
            browser_reader=lambda tool: None,  # app.py's function the hook reads
            validate_shell_target=lambda payload: None, worker_context=lambda active, payload: None,
            dispatch_intent=lambda *args, **kwargs: None,
            W=types.SimpleNamespace(fallback_notice=lambda *args, **kwargs: "", barrier=lambda payload: ("LEAD", ""), _recovery_adapter=lambda: (
                types.SimpleNamespace(cancellation_notice=lambda host, session: None), None)))
        real_load = hook.load
        def load(module, path):
            if path.name == "app-evidence.py":
                return types.SimpleNamespace(capture=lambda payload, *args, **kwargs: payload)
            if path.name == "app.py":
                return work
            return real_load(module, path)
        hook.load = load
        saved = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(saved)))
        os.environ.update(self.env)
        return hook

    def test_desktop_review_retries_after_the_agent_envelope_flush_and_routes_each_job(self):
        hook = self._hook_in_process("app_engine_hook_review_retry")
        hook.run = lambda *args, **kwargs: None
        root = self.root / "state"
        paths = hook.load("app_review_fixture", ENGINE / "scripts/lib/app_review.py").app_paths(root)
        ws = hook.load("workspaces_review_fixture", ENGINE / "mega-lander/workspaces.py")
        work = "app:fixture-company:fixture-assignment"
        verdicts = []
        for name, tip in (("river", "a" * 40), ("forest", "b" * 40)):
            ws.save_agent({"key": "job-" + name, "agent_id": "worker-" + name,
                           "registered_at": "2026-01-01T00:00:00Z",
                           "workspaces": [{"repo": str(self.coordination), "branch": "cc/" + name}],
                           "recovery_assignment": {"kind": "implementation", "outcome": work,
                                                   "authority": {"mode": "enforce", "host": {"outcome": work}}}})
            verdicts.append({"id": "rv-" + name, "work": work, "repo": str(self.coordination),
                             "tip": tip, "branch": "cc/" + name, "record": str(root / "reviews" / name),
                             "trigger": "quiet", "verdict": "passed", "reviewer": name,
                             "findings": 0, "p1": 0, "finished_at": "2026-01-02T00:00:00Z"})
        Path(paths["reviews"]).mkdir(parents=True)
        Path(paths["ledger"]).write_text("".join(json.dumps(row) + "\n" for row in verdicts))
        directory = Path(paths["delivered"])
        case = self

        class FailedFlush(io.StringIO):
            def flush(self):
                with (directory / ".delivery.lock").open("a") as other:
                    with case.assertRaises(BlockingIOError):
                        fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
                case.assertEqual(list(directory.glob("*-rv-*")), [])
                raise BrokenPipeError("fixture output failure")

        payload = {"hook_event_name": "PreToolUse", "session_id": "fictional-session",
                   "cwd": str(self.coordination), "agent_id": "worker-river", "tool_name": "Agent",
                   "tool_input": {"name": "worker-sonnet-1", "subagent_type": "worker", "prompt": "fictional"}}
        with self.assertRaises(BrokenPipeError):
            hook.main(io.StringIO(json.dumps(payload)), FailedFlush())
        self.assertEqual(list(directory.glob("*-rv-*")), [])

        out = io.StringIO()
        hook.main(io.StringIO(json.dumps(payload)), out)
        answer = json.loads(out.getvalue())
        self.assertNotIn("reviewDelivery", answer)
        context = answer["hookSpecificOutput"]
        self.assertEqual(context["updatedInput"], payload["tool_input"])
        self.assertEqual(context["additionalContext"].count("SECOND REVIEW OF YOUR WORK"), 1)
        self.assertIn("@aaaaaaaaaaaa", context["additionalContext"])
        self.assertNotIn("@bbbbbbbbbbbb", context["additionalContext"])
        self.assertEqual(len(list(directory.glob("*-rv-river"))), 1)
        self.assertEqual(list(directory.glob("*-rv-forest")), [])

        payload.update(tool_name="Bash", tool_input={"command": "true"})
        out = io.StringIO()
        hook.main(io.StringIO(json.dumps(payload)), out)
        self.assertEqual(out.getvalue(), "")
        payload["agent_id"] = "worker-forest"
        out = io.StringIO()
        hook.main(io.StringIO(json.dumps(payload)), out)
        context = json.loads(out.getvalue())["hookSpecificOutput"]["additionalContext"]
        self.assertIn("@bbbbbbbbbbbb", context)
        self.assertNotIn("@aaaaaaaaaaaa", context)
        self.assertEqual(len(list(directory.glob("*-rv-forest"))), 1)

    def test_a_dispatch_the_terminal_refuses_is_refused_in_the_app_with_the_same_message(self):
        """A brief that rebuilds a surface the adoption ledger answered, with no `reference:` line, is
        refused by guard-reference-ledger.sh in the terminal (§66). On 47e314bb6 the app never ran
        that guard (spawn-guard-audience.declaration had it operator-session), so the same dispatch
        went through. Every other guard is passed through here so the one under test is reached."""
        tool_input = {"subagent_type": "worker", "name": "worker-sonnet-1", "description": "Fix the link",
                      "prompt": "## Scope\nFix `richos/web/web-app/lib/link.js` outbox reconnect.\n"}
        payload = {"hook_event_name": "PreToolUse", "tool_name": "Agent", "session_id": "fictional-session",
                   "tool_use_id": "fictional-call", "cwd": str(self.coordination), "tool_input": tool_input}
        terminal = subprocess.run(["/bin/bash", str(ENGINE / "scripts/hooks/guard-reference-ledger.sh")],
                                  input=json.dumps(payload), text=True, capture_output=True, env=self.env, timeout=30)
        self.assertEqual(terminal.returncode, 2, terminal.stderr + terminal.stdout)
        self.assertIn("ALREADY ANSWERED", terminal.stderr)

        hook = self._hook_in_process("app_engine_hook_reference")
        ran, real_run = [], hook.run
        def run(command, payload, timeout=20):
            ran.append(Path(command[-1]).name)
            if Path(command[-1]).name == "guard-reference-ledger.sh":
                return real_run(command, payload, timeout)
        hook.run = run
        err = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            with self.assertRaises(RuntimeError):
                hook.handle(dict(payload))
        self.assertIn(terminal.stderr.strip(), err.getvalue(), "the app's refusal is not the terminal's message")
        # With every guard passing, the terminal's other dispatch guards are run too, and femcboost's
        # own proof-scope guard, which the CEO ruled off in the app (§146 #3), is not.
        ran.clear()
        hook.run = lambda command, payload, timeout=20: ran.append(Path(command[-1]).name)
        with contextlib.redirect_stdout(io.StringIO()):
            hook.handle(dict(payload))
        for guard in ("guard-owned-state.sh", "guard-brief-scope.sh",
                      "guard-no-home-network-phone.sh", "guard-reference-ledger.sh", "guard-public-record-repo.sh"):
            self.assertIn(guard, ran)
        self.assertNotIn("guard-brief-verification-scope.sh", ran)
        # The staging guard reads the governed repository's main and deployment record, and the app's
        # governed folder is the private coordination folder, not the user's product repository: run
        # there it asked the wrong Git database (the second review of 2d5f7ded561a), so it stays out.
        self.assertNotIn("guard-stale-staging.sh", ran)

    def test_stus_turn_end_runs_every_check_the_terminal_registers_except_the_terminal_only_ones(self):
        """The terminal ends a lead's turn with every Stop command in hooks/hooks.json; on 47e314bb6
        the app ran the deferral notice and ass-kicker.py, and nothing else."""
        hook = self._hook_in_process("app_engine_hook_turn_end")
        ran = []
        import types
        def fake(argv, **kwargs):
            ran.append(Path(argv[1]).name)
            return types.SimpleNamespace(returncode=0, stdout="", stderr="")
        hook.subprocess = types.SimpleNamespace(run=fake, TimeoutExpired=subprocess.TimeoutExpired)
        (self.root / "state/evidence/fictional-session").mkdir(parents=True)
        (self.root / "state/evidence/fictional-session/binding.json").write_text('{"role": "stu"}')
        with contextlib.redirect_stdout(io.StringIO()):
            hook.handle({"hook_event_name": "Stop", "session_id": "fictional-session", "cwd": str(self.coordination),
                         "last_assistant_message": "Done.", "stop_hook_active": False})
        registered = [entry["command"].split("/")[-1].split()[0]
                      for group in json.loads((ENGINE / "hooks/hooks.json").read_text())["hooks"]["Stop"]
                      for entry in group["hooks"]]
        for name in hook.TERMINAL_ONLY_TURN_END:
            self.assertIn(name, registered, "a terminal-only check that is no longer registered")
        self.assertEqual(sorted(ran), sorted(n for n in registered if n not in hook.TERMINAL_ONLY_TURN_END))

    def test_a_registered_command_keeps_an_engine_path_with_a_space_in_one_word(self):
        """The app installs its engine under ~/Library/Application Support/RichOS/engine. On
        b9e7662d75af the path was substituted before the command was split, so every check ran as
        bash .../Library/Application and failed (the second review of that commit, P1)."""
        hook = self._hook_in_process("app_engine_hook_spaces")
        installed = self.root / "Library/Application Support/RichOS"
        installed.mkdir(parents=True)
        (installed / "engine").symlink_to(ENGINE)
        hook.ENGINE = installed / "engine"
        checks = hook.registered("Stop")
        self.assertTrue(checks)
        for name, argv, _timeout in checks:
            self.assertEqual(argv[1], str(hook.ENGINE / "scripts/hooks" / name), argv)
        disk = [argv for name, argv, _timeout in checks if name == "notice-disk-alert.sh"]
        self.assertEqual(disk[0][2:], ["--event", "Stop"])

    def test_the_claim_check_sees_the_connected_repositories_in_the_app(self):
        """The terminal refuses "commit X has been pushed" for a commit only on the local branch;
        it finds the commit because its repository sits beside the lead's. The app's coordination
        folder sits beside nothing: on 0aa9a71f60cf the app let the same false claim through (the
        second review of that commit, finding 1). A connected repository whose path has a space."""
        product = self.root / "my projects/website"
        product.mkdir(parents=True)
        git_env = {**self.env, "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.invalid",
                   "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.invalid"}
        def git(*args, body=None):
            return subprocess.run(["git", "-C", str(product), *args], input=body, text=True, env=git_env,
                                  capture_output=True, check=True, timeout=10).stdout.strip()
        git("init", "-q", "--template=", "--initial-branch=main")
        sha = git("commit-tree", git("mktree", body=""), body="fixture\n")
        git("update-ref", "refs/heads/main", sha)
        self.env["RICHOS_APP_READ_ROOTS"] = json.dumps([str(product)])
        result = self.hook("Stop", last_assistant_message="Commit %s has been pushed." % sha, stop_hook_active=False)
        self.assertEqual(result.returncode, 2, result.stderr + result.stdout)
        self.assertIn("PUSHED", result.stderr)

    def test_a_question_left_unanswered_is_put_back_until_his_own_words_answer_it(self):
        """notice-unanswered-question.sh reads earlier replies and whose turn each input started
        from Claude Code's own transcript. The app sends every input over the SDK (turnOrigin
        sdk), his words and his teammates' messages alike, so in the app his answer is the input
        whose text is his original words in the app's ledger. Here: the lead asks, a teammate's
        message wakes it and the question is put back; then his answer clears it. On 2f9632e77
        (w4c merged onto main) his answer was never his (no turnOrigin human in the app), so the
        question was put back after he had answered it."""
        self.scope.write_text(json.dumps({"version": 1, "actions_allowed": True, "binding": {
            "entity_id": "fictional-company", "thread_id": "fictional-thread", "session_id": "fictional-session"}}))
        ledger = self.root / "conversation-ledger.jsonl"
        transcript = self.root / "transcript.jsonl"

        def said(text):
            turn = "turn-%d" % (len(ledger.read_text().splitlines()) if ledger.exists() else 0)
            with ledger.open("a") as out:
                out.write(json.dumps({"event": "PromptReceived", "entity_id": "fictional-company",
                    "thread_id": "fictional-thread", "source": "text", "turn_id": turn, "text": text}) + "\n")

        def row(kind, text, at):
            body = ({"type": "user", "turnOrigin": "sdk", "promptSource": "sdk",
                     "message": {"role": "user", "content": [{"type": "text", "text": text}]}}
                    if kind == "user" else
                    {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}})
            with transcript.open("a") as out:
                out.write(json.dumps({**body, "isSidechain": False, "timestamp": at}) + "\n")

        question = "QUESTION FOR YOU: Should I publish the website?"
        said("Prepare the website.")
        row("user", "Prepare the website.", "2026-11-01T10:00:00Z")
        row("assistant", question, "2026-11-01T10:01:00Z")
        asked = self.hook("Stop", transcript_path=str(transcript), last_assistant_message=question, stop_hook_active=False)
        self.assertEqual(asked.returncode, 0, asked.stderr + asked.stdout)
        self.assertNotIn("STILL WAITING FOR YOUR ANSWER", asked.stdout)
        row("user", json.dumps({"from": "stu", "text": "The worker finished."}), "2026-11-01T10:05:00Z")
        later = self.hook("Stop", transcript_path=str(transcript), last_assistant_message="Noted.", stop_hook_active=False)
        self.assertEqual(later.returncode, 0, later.stderr + later.stdout)
        self.assertIn("STILL WAITING FOR YOUR ANSWER", later.stdout)
        row("assistant", "Noted.", "2026-11-01T10:05:30Z")
        said("Yes, publish it.")
        row("user", "Yes, publish it.", "2026-11-01T10:09:00Z")
        answered = self.hook("Stop", transcript_path=str(transcript), last_assistant_message="Publishing.", stop_hook_active=False)
        self.assertEqual(answered.returncode, 0, answered.stderr + answered.stdout)
        self.assertNotIn("STILL WAITING FOR YOUR ANSWER", answered.stdout + answered.stderr)
        self.assertNotIn("WATCH DID NOT RUN", answered.stdout + answered.stderr)

    def test_a_turn_end_check_the_terminal_runs_refuses_stus_false_claim_in_the_app(self):
        """guard-unresolved-claims.sh refuses a reply that says a role is working when none was ever
        dispatched. It reads the session's team folder; the app's are under RICHOS_SA_TEAMS_DIR."""
        (self.root / "teams/session-fictiona").mkdir(parents=True)
        self.env["RICHOS_SA_TEAMS_DIR"] = str(self.root / "teams")
        result = self.hook("Stop", last_assistant_message="Worker is fixing the login page now.",
                           stop_hook_active=False)
        self.assertEqual(result.returncode, 2, result.stderr + result.stdout)
        self.assertIn("A CLAIM IN THE FINAL MESSAGE CONTRADICTS THE REPOSITORY", result.stderr)
        self.assertIn("Worker is fixing", result.stderr)


class NoticesBelongToTheirConversation(unittest.TestCase):
    """A notice reaches only the conversation it belongs to (2026-12-23: a conversation of one
    company was told, at a turn end, two escalations of a terminal session's teammate, and its
    Rich tried to close them). Everything here goes through the real writer, the real Stop hook
    and the real commands, over one HOME, as on one Mac."""

    def setUp(self):
        DesktopHooks.setUp(self)
        for name in [n for n in self.env if n.startswith(("RICHOS_", "CLAUDE", "STALL_WATCH_"))
                     and n not in ("CLAUDE_CONFIG_DIR",)]:
            self.env.pop(name)
        self.terminal = dict(self.env, CLAUDE_CONFIG_DIR=str(self.root / "home/.claude"))
        self.acme = self.lease("acme", "thr_a", "11111111-aaaa-4000-8000-000000000001")
        self.globex = self.lease("globex", "thr_b", "22222222-bbbb-4000-8000-000000000002")

    def lease(self, entity, thread, session):
        """The names engine_profile.rs `configure` puts on a lease, and the host's session binding."""
        state = self.root / "home/Library/Application Support/com.richos.app/engine-state"
        partition = hashlib.sha256(json.dumps([entity, thread], separators=(",", ":")).encode()).hexdigest()
        bound = state / "evidence" / session
        bound.mkdir(parents=True)
        (bound / "binding.json").write_text(json.dumps(
            {"session_id": session, "role": "rich", "entity_id": entity, "thread_id": thread}))
        return {**self.env, "RICHOS_APP_STATE": str(state), "RICHOS_APP_SCOPE": str(self.scope),
                "RICHOS_APP_ENTITY": entity, "RICHOS_APP_THREAD": thread, "RICHOS_SESSION_ID": session,
                "RICHOS_WORKSPACES_DIR": str(state / "workspaces" / partition),
                "RICHOS_AGENT_HOLD_DIR": str(state / "agent-hold"), "STALL_WATCH_STATE_DIR": str(state / "stall-watch"),
                "RICHOS_ENGINE_ROOT": str(ENGINE), "RICHOS_ENTITY_ROOT": str(self.coordination),
                "RICHOS_SA_ENTITY_ROOT": str(self.coordination), "RICHOS_SA_TEAMS_DIR": str(state / "teams"),
                "CLAUDE_PROJECT_DIR": str(self.coordination)}

    def escalate(self, env, *args):
        return subprocess.run(["/bin/bash", str(ENGINE / "scripts/escalate.sh"), *args], env=env, text=True,
                              capture_output=True, cwd=self.root, timeout=30)

    def raised(self, env, teammate, title, **extra):
        """A teammate's own Bash call: the lease's names plus the tags agent_hold.py exports."""
        worker = dict(env, RICHOS_AGENT_OWNER="a0123456789abcdef", **extra)
        if env.get("RICHOS_SESSION_ID"):
            worker["RICHOS_AGENT_SESSION"] = env["RICHOS_SESSION_ID"]
        done = self.escalate(worker, "raise", "--title", title, "--state", "proceeding", "--teammate", teammate,
                             "--question", "Which of the two should " + title + " use?", "--worktree", str(self.root),
                             "--no-record")
        self.assertEqual(done.returncode, 0, done.stderr)
        return next(word for word in done.stdout.split() if word.startswith("esc-"))

    def turn_end(self, env, session=None):
        """Everything one app turn end puts into the conversation, for the lead and the person."""
        session = session or env["RICHOS_SESSION_ID"]
        payload = {"session_id": session, "transcript_path": str(self.root / (session + ".jsonl")),
                   "cwd": str(self.coordination), "prompt_id": "turn-1", "permission_mode": "bypassPermissions",
                   "hook_event_name": "Stop", "stop_hook_active": False, "last_assistant_message": "Done.",
                   "background_tasks": [], "session_crons": []}
        done = subprocess.run([sys.executable, str(ENGINE / "scripts/app-engine-hook.py")], input=json.dumps(payload),
                              text=True, capture_output=True, env=env, timeout=60)
        self.assertIn(done.returncode, (0, 2), done.stderr)
        return done.stdout + (done.stderr if done.returncode == 2 else "")

    def session_start(self, env, session):
        """The terminal's SessionStart notice. The app does not register it."""
        done = subprocess.run(["/bin/bash", str(ENGINE / "scripts/hooks/session-start-escalations.sh")],
                              input=json.dumps({"session_id": session, "hook_event_name": "SessionStart",
                                                "source": "startup", "cwd": str(self.coordination)}),
                              text=True, capture_output=True, timeout=30,
                              env=dict(env, RICHOS_ENTITY_ROOT=str(self.coordination)))
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout

    def test_each_conversation_gets_its_own_escalations_and_no_other(self):
        ids = {"acme": self.raised(self.acme, "worker-a", "the invoice draft"),
               "globex": self.raised(self.globex, "worker-b", "the launch plan"),
               "terminal": self.raised(self.terminal, "worker-t", "the release walk", CLAUDE_SESSION_ID="terminal-1")}

        def only(owner, text, where):
            self.assertIn(ids[owner], text, "%s: its own escalation is missing" % where)
            for other in set(ids) - {owner}:
                self.assertNotIn(ids[other], text, "%s was given the escalation of %s" % (where, other))
            for name in {"worker-a", "worker-b", "worker-t"} - {{"acme": "worker-a", "globex": "worker-b",
                                                                "terminal": "worker-t"}[owner]}:
                self.assertNotIn(name, text, where)

        for owner, env in (("acme", self.acme), ("globex", self.globex)):
            # The app runs no escalation notice at session start (app-engine-hook.py): a conversation
            # gets its escalations at the end of its first turn.
            only(owner, self.turn_end(env), owner + " at its turn end")
            only(owner, self.escalate(env, "list").stdout, owner + " in the list")
            # Its Rich closes its own and nobody else's, and is not shown a foreign one either.
            for other in set(ids) - {owner}:
                for command in (("show", ids[other]), ("ack", ids[other], "--disposition", "x" * 40)):
                    refused = self.escalate(env, *command)
                    self.assertEqual((refused.returncode, refused.stdout), (2, ""), refused.stderr)
        # The terminal's next session still gets what the last one left, and no conversation's row.
        only("terminal", self.session_start(self.terminal, "terminal-2"), "a later terminal session")
        only("terminal", self.escalate(self.terminal, "list").stdout, "the terminal's list")
        self.assertEqual(self.escalate(self.terminal, "ack", ids["acme"], "--disposition", "x" * 40).returncode, 2)
        ledger = (self.root / "home/.claude/state/escalations.jsonl").read_text()
        self.assertNotIn("EscalationAck", ledger)
        for owner, env in (("acme", self.acme), ("globex", self.globex), ("terminal", self.terminal)):
            closed = self.escalate(env, "ack", ids[owner], "--disposition", "Answered: use the second one of the two.")
            self.assertEqual(closed.returncode, 0, closed.stderr)

    def test_an_escalation_is_still_there_for_its_conversation_in_a_new_session(self):
        """RichOS restarted, or the thread went on in a new session: another session id, the
        same company and thread. It is told at the end of the new session's first turn. Rows written before the ledger named the conversation too."""
        new = self.raised(self.acme, "worker-a", "the invoice draft")
        old = self.raised(self.acme, "worker-a", "the older question")
        ledger = self.root / "home/.claude/state/escalations.jsonl"
        rows = [json.loads(line) for line in ledger.read_text().splitlines()]
        for row in rows:
            if row["id"] == old:
                row.pop("conversation", None)
        ledger.write_text("".join(json.dumps(row) + "\n" for row in rows))
        again = dict(self.acme, RICHOS_SESSION_ID="33333333-aaaa-4000-8000-000000000003")
        told = self.turn_end(again)
        self.assertIn(new, told)
        self.assertIn(old, told)
        self.assertNotIn("esc-", self.turn_end(self.globex))
        self.assertNotIn("esc-", self.escalate(self.terminal, "list").stdout)

    def runs(self, env):
        """This lead's session record, as the app's SessionStart writes it, over a live process."""
        process = subprocess.Popen(["/bin/sleep", "300"])
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        start = subprocess.run(["ps", "-o", "lstart=", "-p", str(process.pid)], text=True, capture_output=True,
                               env={**os.environ, "LC_ALL": "C", "TZ": "UTC0"}).stdout
        sessions = Path(env["RICHOS_WORKSPACES_DIR"]) / "sessions"
        sessions.mkdir(parents=True, exist_ok=True)
        (sessions / (env["RICHOS_SESSION_ID"] + ".json")).write_text(json.dumps(
            {"session_id": env["RICHOS_SESSION_ID"], "pid": process.pid, "pid_start": " ".join(start.split())}))
        return process

    def watcher(self, env, now):
        """One look of the stall watcher that only a running Stu job has, told the lead is this session."""
        lead = Path(env["RICHOS_APP_STATE"]) / "stall-watch-lead" / (env["RICHOS_SESSION_ID"] + ".json")
        lead.parent.mkdir(parents=True, exist_ok=True)
        lead.write_text(json.dumps({"session": env["RICHOS_SESSION_ID"], "started": now}))
        transcript = self.root / (env["RICHOS_SESSION_ID"] + "-watched.jsonl")
        transcript.write_text("")
        look = "import json, sys, stall_watch as s; " \
               "print(json.dumps(s.escalation_watch(s.Sources(sys.argv[1]), float(sys.argv[2]), sys.argv[3], {}, " \
               "s.thresholds())[0]))"
        done = subprocess.run([sys.executable, "-c", look, str(ENGINE), str(now), env["RICHOS_SESSION_ID"]],
                              env={**env, "RICHOS_WATCH_LEAD": str(lead), "STALL_WATCH_LEAD_TRANSCRIPT": str(transcript)},
                              cwd=ENGINE / "scripts/lib", text=True, capture_output=True, timeout=30)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout

    def told_lead(self, env):
        """What one turn end gives the lead itself, not the person."""
        out = self.turn_end(env)
        return (json.loads(out).get("hookSpecificOutput") or {}).get("additionalContext", "") if out else ""

    def test_the_cleanup_alarm_reaches_exactly_one_live_app_lead_without_a_stu_job(self):
        """Only a Stu job has a stall watcher: a conversation without one no longer gave Rich this
        Mac's cleanup alarm at all. Its teammates did not raise it, so nobody else is told."""
        alarm = self.raised(self.terminal, "scratch-reaper", "the scheduled cleanup")
        first, _second = self.runs(self.acme), self.runs(self.globex)
        self.assertIn(alarm, self.told_lead(self.acme))
        self.assertNotIn(alarm, self.told_lead(self.acme), "told twice")
        self.assertNotIn(alarm, self.told_lead(self.globex))
        self.assertNotIn(alarm, self.watcher(self.globex, time.time()), "a Stu job elsewhere is told it too")
        first.kill()
        first.wait()
        self.assertIn(alarm, self.told_lead(self.globex), "the one that was told it has ended")
        self.assertIn(alarm, self.session_start(self.terminal, "terminal-2"))
        self.assertEqual(self.escalate(self.globex, "show", alarm).returncode, 0)
        closed = self.escalate(self.globex, "ack", alarm, "--disposition", "Repaired; the next scheduled run is healthy.")
        self.assertEqual(closed.returncode, 0, closed.stderr)

    def test_the_cleanup_alarm_a_stu_job_was_woken_with_is_no_other_leads(self):
        alarm = self.raised(self.terminal, "scratch-reaper", "the scheduled cleanup")
        self.runs(self.acme), self.runs(self.globex)
        self.assertIn(alarm, self.watcher(self.acme, time.time()))
        self.assertNotIn(alarm, self.told_lead(self.globex))

    def test_the_disk_notice_names_no_folder_of_another_conversation(self):
        """The scheduled cleanup's result is one file for the whole Mac, and the notice copied the
        first failure, with the path of the workspace it was in, into every conversation."""
        state, agents = self.root / "home/.claude/state", self.root / "home/Library/LaunchAgents"
        state.mkdir(parents=True)
        agents.mkdir(parents=True)
        for name in ("disk-watchdog", "scratch-reaper"):
            (agents / f"com.richos.{name}.plist").touch()
        workspace = "/fixture/Globex: launch plan/worktree"
        (state / "scratch-reaper-state.json").write_text(json.dumps(
            {"source": "launchd", "outcome": "unresolved", "last_apply_epoch": time.time(), "roots": [workspace],
             "unresolved": [{"scope": workspace, "class": "deletion", "count": 1,
                             "cause": f"1 deletion(s) failed, e.g. {workspace}/x: Permission denied"}]}))
        told = self.turn_end(dict(self.acme, CLAUDE_CONFIG_DIR=str(self.root / "home/.claude")))
        self.assertIn("cleanup has not recovered: 1 deletion(s) failed", told)
        self.assertNotIn("Globex", told)
        self.assertNotIn("/fixture", told)
        terminal = subprocess.run(["/bin/bash", str(ENGINE / "scripts/hooks/notice-disk-alert.sh")],
                                  input=json.dumps({"hook_event_name": "Stop", "session_id": "terminal-1",
                                                    "cwd": str(self.coordination)}),
                                  env=self.terminal, text=True, capture_output=True, timeout=60).stdout
        self.assertIn(workspace, terminal)

    def test_a_job_waiting_in_line_stops_only_its_own_conversations_turn_end(self):
        """The waits of ~/.richos-waits are one folder for the whole Mac: a terminal teammate's
        wait for the test VM refused the turn end of every app conversation, by name."""
        waiting = "import resource_waits as r, sys, time; " \
                  "r.Wait(r.VM, 'the slot is held', waiter=sys.argv[1]).start(); " \
                  "print('waiting', flush=True); time.sleep(120)"
        for env, name in ((self.acme, "worker-a"), (self.terminal, "worker-t")):
            child = subprocess.Popen([sys.executable, "-c", waiting, name], env=env, text=True,
                                     stdout=subprocess.PIPE, cwd=ENGINE / "scripts/lib")
            self.addCleanup(child.stdout.close)
            self.addCleanup(child.wait)
            self.addCleanup(child.kill)
            self.assertEqual(child.stdout.readline().strip(), "waiting")
        later = {"RICHOS_RESOURCE_WAITS_NOW": str(time.time() + 1200)}
        acme, globex = self.turn_end({**self.acme, **later}), self.turn_end({**self.globex, **later})
        self.assertIn("worker-a has waited", acme)
        self.assertNotIn("worker-t", acme)
        self.assertNotIn("has waited", globex)
        listed = subprocess.run([sys.executable, str(ENGINE / "scripts/lib/resource_waits.py"), "list"],
                                env={**self.terminal, **later}, text=True, capture_output=True, timeout=30).stdout
        self.assertIn("worker-t has waited", listed)
        self.assertNotIn("worker-a", listed)

    def test_repeated_waivers_told_in_the_app_are_the_apps_own(self):
        """The notice also read the machine-wide state folder and Claude Code's team folders, where
        the terminal's rows are: a conversation was told of nine waivers of guard-ci-red-lands.sh."""
        home = self.root / "home/.claude"
        app = dict(self.acme, CLAUDE_CONFIG_DIR=str(home))
        terminal_repo = self.root / "terminal-repo"
        terminal_repo.mkdir()
        (terminal_repo / "orchestration.config").write_text("")
        subprocess.run(["git", "init", "-q", str(terminal_repo)], check=True, capture_output=True)

        def waive(folder, ledger, subject):
            folder.mkdir(parents=True, exist_ok=True)
            with (folder / ledger).open("a") as rows:
                for ago in (2, 1, 0):
                    day = time.strftime("%Y-%m-%d", time.gmtime(time.time() - ago * 86400))
                    rows.write(f"{day}T00:00:01Z\t{subject}\tthe same fictional reason is given again\n")

        def terminal_turn_end(session):
            done = subprocess.run(["/bin/bash", str(ENGINE / "scripts/hooks/notice-waiver-repetition.sh")],
                                  input=json.dumps({"session_id": session, "hook_event_name": "Stop",
                                                    "cwd": str(terminal_repo)}),
                                  text=True, capture_output=True, env=self.terminal, cwd=terminal_repo, timeout=60)
            self.assertEqual(done.returncode, 0, done.stderr)
            return done.stdout

        waive(home / "state", "ci-red-acks.log", "example/product")
        waive(home / "teams/session-terminal", "resume-acks.log", "to=worker-t")
        waive(terminal_repo / ".claude/state", "model-ceiling-acks.log", "to=worker-t")
        self.assertNotIn("REPEATED WAIVERS", self.turn_end(app))

        waive(self.coordination / ".claude/state", "reference-ledger-acks.log", "to=worker-a")
        told = self.turn_end(app)
        self.assertIn("1 escape hatch was used over", told)
        self.assertIn("guard-reference-ledger.sh (3x one reason", told)

        # The CI turn gate runs in the app too, and logs machine-wide with the session it ran for.
        waive(home / "state", "ci-turn-gate-acks.log", "terminal-1\texample/product\t1234567890ab\tproduct")
        waive(self.coordination / ".claude/state", "model-ceiling-acks.log", "to=worker-a")
        told = self.turn_end(app)
        self.assertIn("guard-model-ceiling.sh (3x one reason", told)
        self.assertNotIn("guard-ci-turn-gate", told)
        waive(home / "state", "ci-turn-gate-acks.log",
              app["RICHOS_SESSION_ID"] + "\texample/product\t1234567890ab\tproduct")
        told = self.turn_end(app)
        self.assertIn("3 escape hatches were used over", told)
        self.assertIn("guard-ci-turn-gate.py (3x one reason", told)

        told = terminal_turn_end("terminal-1")
        for guard in ("guard-ci-red-lands.sh", "guard-resume-isolation.sh", "guard-model-ceiling.sh"):
            self.assertIn(guard + " (3x one reason", told)
        self.assertNotIn("guard-reference-ledger.sh", told)

    def test_who_holds_a_busy_resource_is_told_only_to_the_holders_own_conversation(self):
        """A wait refused the turn end with the purpose of another company's test-VM run, or the
        command and reason of its older run."""
        testvm = ENGINE.parent / "app/scripts/testvm"
        writer = """
import fcntl, os, sys, time
sys.path.insert(0, sys.argv[1])
import slots, resource_waits as r
from pathlib import Path
kind, slot = sys.argv[2], Path(sys.argv[3])
if kind == "waiter":
    held = r.waiting(r.VM, "every slot is executing a run (%s)" % slots.describe_holders([slot]), waiter="worker-a")
elif kind == "older":
    lock = slot.open("w"); fcntl.flock(lock, fcntl.LOCK_EX)
    held = r.waiting(r.CPU, "SECRET reason", holding=[slot], waiter="worker-b")
else:
    held = slots.guest_slot(purpose="SECRET purpose", guests=lambda: [], admit=lambda: {}, memory=lambda s, b: "")
with held:
    print("ready", flush=True)
    sys.stdin.read()
"""

        def job(env, kind, slot):
            child = subprocess.Popen([sys.executable, "-c", writer, str(testvm), kind, str(slot), "SECRET-command"],
                                     env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
            self.addCleanup(child.communicate)
            self.addCleanup(child.kill)
            self.assertEqual(child.stdout.readline().strip(), "ready")

        def refused(env, vm):
            return self.turn_end({**env, "TESTVM_ROOT": str(vm), "RICHOS_RESOURCE_WAITS_NOW": str(time.time() + 1200)})

        for kind, own in (("holder", "SECRET purpose"), ("older", "SECRET reason")):
            for owner, waits in ((self.globex, self.acme), (self.acme, self.acme), (self.terminal, self.terminal)):
                with self.subTest(kind=kind, own=owner is waits, terminal=owner is self.terminal):
                    vm = self.root / f"vm-{kind}-{owner.get('RICHOS_APP_ENTITY')}"
                    vm.mkdir()
                    waits_dir = {"RICHOS_WAITS_DIR": str(vm / "waits"), "TESTVM_ROOT": str(vm)}
                    job({**owner, **waits_dir}, kind, vm / "guest.lock")
                    job({**waits, **waits_dir}, "waiter", vm / "guest.lock")
                    if waits is self.terminal:
                        told = subprocess.run(["/bin/bash", str(ENGINE / "scripts/hooks/guard-resource-waits.sh")],
                                              input=json.dumps({"hook_event_name": "Stop", "session_id": "terminal-1",
                                                                "cwd": str(self.coordination)}), text=True,
                                              capture_output=True, timeout=60, env={
                                                  **waits, **waits_dir, "RICHOS_ENTITY_ROOT": str(self.coordination),
                                                  "RICHOS_RESOURCE_WAITS_NOW": str(time.time() + 1200)}).stderr
                    else:
                        told = refused({**waits, **waits_dir}, vm)
                    self.assertIn("worker-a has waited", told)
                    if owner is waits:
                        self.assertIn(own, told)
                    else:
                        self.assertNotIn("SECRET", told)
                        self.assertIn("in use by other work for", told)

    def test_what_uses_the_cpu_is_named_only_to_the_conversation_that_runs_it(self):
        """The CPU refusal lists the largest processes on the Mac with their commands."""
        child = subprocess.Popen([sys.executable, "-c", "print('up', flush=True); import sys; sys.stdin.read()"],
                                 env=self.globex, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(child.communicate)
        self.addCleanup(child.kill)
        self.assertEqual(child.stdout.readline().strip(), "up")
        facts = "import sys, resource_waits as r; pid = int(sys.argv[1]); " \
                "print(r.cpu_facts({pid: r.Proc(pid, 1, 300, 90.0, 'SECRET-command')})[-1])"
        told = {name: subprocess.run([sys.executable, "-c", facts, str(child.pid)], env=env, text=True,
                                     capture_output=True, cwd=ENGINE / "scripts/lib", timeout=30).stdout.strip()
                for name, env in (("acme", self.acme), ("globex", self.globex), ("terminal", self.terminal))}
        named = f"pid {child.pid} at 90% CPU for 5 min: SECRET-command"
        self.assertEqual(told, {"acme": "other work at 90% CPU for 5 min", "globex": named, "terminal": named})

    def test_a_proof_run_waiting_in_line_names_another_conversations_run_only_as_other_work(self):
        """The line's text is the reason of the wait, which the turn-end refusal repeats."""
        line = "import sys, time, proof_slots as p; now = time.time(); " \
               "print(p.describe_holders([{'waiter': 'SECRET', 'pid': 7, 'since': now - 60, " \
               "'conversation': sys.argv[1]}], now))"
        owner = Path(self.globex["RICHOS_WORKSPACES_DIR"]).name
        for env, named in ((self.acme, False), (self.globex, True), (self.terminal, True)):
            told = subprocess.run([sys.executable, "-c", line, owner], env=env, text=True, capture_output=True,
                                  cwd=ENGINE.parent / "app/scripts/lib", timeout=30).stdout
            self.assertTrue(told.startswith("SECRET (pid 7) for 60 s" if named else "other work for 60 s"), told)


if __name__ == "__main__":
    unittest.main()
