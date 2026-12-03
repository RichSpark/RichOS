#!/usr/bin/env bash
# Part 8 of 8 of app.test.py, the synthetic desktop dispatch across real Git workspaces and the
# actual ECS store. The suite was one unit (app.test.sh) until 2026-11-12; why it is eight and how
# the cases are divided is in app.test.py _part. app.test.sh runs part 1 and the mutation harness.
#
# Every engine file app.test.sh names is named here too, so a change to any of them selects this
# unit exactly as it selects that one (the selector's basename rule), and mega-lander/app.py
# selects it as it selects its sibling suite app.test.sh: app.test.py drives
# scripts/hooks/deliver-review-verdict.sh through scripts/app-engine-hook.py,
# scripts/lib/review_watch.py's app mode, scripts/lib/instruction_files.py, scripts/lib/scope_closure.py
# and scripts/lib/notice_once.py.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "${1:-}" == --recovery ]]; then
    shift
else
    python3 -B -W ignore "$HERE/app.test.py" --part 8/8
fi
python3 -B -W ignore - "$HERE" "$@" <<'PY'
from pathlib import Path
import runpy
import sys
import unittest
from unittest.mock import patch

DesktopWork = runpy.run_path(str(Path(sys.argv[1]) / "app.test.py"))["DesktopWork"]


class Recovery(DesktopWork):
    def test_recovery_prepared_revision(self):
        draft = self.refused_draft()
        draft_workspace = self.target_of(draft)
        revised = {**self.args, "request_id": "revised-draft", "revises": draft["id"],
                   "brief": "Write the corrected fixture report to result.txt."}
        ecs = self.app.ecs
        interrupted = []

        def fail_created(scope, request):
            work = request.get("work", {})
            if request["command"] == "observe" and work.get("status") == "created":
                interrupted.append(work["external_id"])
                raise OSError("fixture status service unavailable")
            return ecs(scope, request)

        with patch.object(self.app, "ecs", side_effect=fail_created):
            with self.assertRaisesRegex(OSError, "fixture status service unavailable"):
                self.call("prepare", revised)
        self.assertEqual(len(interrupted), 1)
        saved = self.record_of({"id": interrupted[0]})
        workspace = self.target_of(saved)
        self.assertEqual(saved["status"], "prepared")
        self.assertTrue(saved["revision_pending"] and saved["ecs_pending"])
        self.assertTrue(workspace.is_dir())
        self.assertTrue(draft_workspace.is_dir())
        self.assertNotIn("settled", self.record_of(draft))
        with self.assertRaisesRegex(ValueError, "revision is still being finalized"):
            self.app.dispatch_intent(self.scope, {"tool_input": self.app.agent_call(saved)})

        with patch.object(self.app, "build_spawn_command", side_effect=AssertionError("prepare spawned again")):
            recovered = self.call("prepare", revised)
            again = self.call("prepare", revised)
        self.assertEqual(recovered["id"], saved["id"])
        self.assertEqual(recovered["status"], "prepared")
        self.assertEqual(recovered["agent_call"], self.app.agent_call(saved))
        self.assertEqual(again["agent_call"], recovered["agent_call"])
        finalized = self.record_of(recovered)
        self.assertNotIn("revision_pending", finalized)
        self.assertNotIn("ecs_pending", finalized)
        self.assertTrue(workspace.is_dir())
        self.assertEqual(self.record_of(draft)["status"], "blocked")
        self.assertFalse(draft_workspace.exists())

    def test_recovery_output_on_completion(self):
        def edit(workspace):
            (workspace / "first.txt").write_text("First fixture result")
            (workspace / "second.txt").write_text("Second fixture result")

        args, worker, worktree = self.reviewed_change("output-completion", edit)
        load = self.app.load

        def interrupt_file_write(name, path):
            module = load(name, path)
            if name == "richos_app_evidence":
                append = module.append

                def append_row(path, row):
                    if row["source"] == "land" and Path(row["path"]).name == "second.txt":
                        raise OSError("fixture Output journal write interrupted")
                    append(path, row)

                module.append = append_row
            return module

        with patch.object(self.app, "load", side_effect=interrupt_file_write):
            integrated = self.call("integrate", args)
        self.assertTrue(integrated["work_integrated"])
        self.assertEqual(integrated["cleanup_pending"], [])
        self.assertEqual(integrated["output_pending"], [str(self.repo)])
        self.assertFalse(Path(worktree).exists())
        partial = self.land_rows()
        self.assertEqual([row["source"] for row in partial], ["land-marker", "land"])
        self.assertEqual(partial[-1]["path"], str(self.repo / "first.txt"))

        completion = {"worker_ids": [worker["id"]], "obligation_id": "fixture-task"}
        done = self.call("complete", completion)
        self.assertTrue(done["obligation_closed"])
        self.assertEqual(done["output_pending"], [])
        self.assertNotIn("output_pending", self.record_of(worker)["integration"])
        rows = self.land_rows()
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[:2], partial)
        self.assertEqual(rows[-1]["path"], str(self.repo / "second.txt"))
        self.assertTrue(self.call("complete", completion)["obligation_closed"])
        self.assertEqual(self.land_rows(), rows)

    def test_recovery_output_after_interrupted_receipt_save(self):
        args, worker, worktree = self.reviewed_change(
            "output-receipt", lambda target: (target / "result.txt").write_text("Fixture result")
        )
        git = self.app.git
        before = git(self.repo, "rev-parse", "main")
        reviewed = git(worktree, "rev-parse", "HEAD")
        save = self.app.save

        def interrupt_receipt(path, record):
            if record.get("integration", {}).get("output_pending"):
                raise OSError("fixture Output receipt write interrupted")
            save(path, record)

        # Even the best-effort land history may be unavailable when the receipt fails.
        with patch.object(self.app, "save", side_effect=interrupt_receipt), \
                patch.object(self.app.W, "append_land_record", return_value=""):
            with self.assertRaisesRegex(OSError, "fixture Output receipt write interrupted"):
                self.call("integrate", args)
        landed = git(self.repo, "rev-parse", "main")
        self.assertNotEqual(landed, before)
        self.assertEqual(git(self.repo, "show", "-s", "--format=%P", landed).split(), [before, reviewed])
        interrupted = self.record_of(worker)["integration"]
        self.assertFalse(interrupted["verified"])
        self.assertNotIn("output_pending", interrupted)
        self.assertEqual(self.land_rows(), [])
        self.assertEqual(self.app.W.land_records(self.repo), [])

        (self.repo / "separate.txt").write_text("Later fixture change")
        git(self.repo, "add", "separate.txt")
        git(self.repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "commit", "-qm", "Later unrelated commit")
        later = git(self.repo, "rev-parse", "main")
        integrated = self.call("integrate", args)
        self.assertTrue(integrated["work_integrated"])
        self.assertEqual(integrated["output_pending"], [])
        self.assertEqual(git(self.repo, "rev-parse", "main"), later)
        marker, row = self.land_rows()
        self.assertEqual((marker["source"], marker["path"], marker["commit"]),
                         ("land-marker", str(self.repo), landed))
        self.assertEqual((marker["land_marker"]["before"], marker["land_marker"]["reviewed"]),
                         (before, reviewed))
        self.assertEqual((row["source"], row["path"], row["from"], row["commit"]),
                         ("land", str(self.repo / "result.txt"), str(Path(worktree) / "result.txt"), landed))
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        self.assertEqual(self.land_rows(), [marker, row])

    def test_recovery_output_from_a_legacy_land_record(self):
        args = self.reviewed_pair("legacy-output-receipt")
        save = self.app.save

        def legacy_receipt(path, record):
            if integration := record.get("integration"):
                if integration.get("output_pending"):
                    raise OSError("fixture legacy receipt write interrupted")
                integration = {key: value for key, value in integration.items() if key != "output_session"}
                record = {**record, "integration": integration}
            save(path, record)

        with patch.object(self.app, "save", side_effect=legacy_receipt), \
                patch.object(self.app, "land_receipt_trailer", return_value="Legacy fixture merge"):
            with self.assertRaisesRegex(OSError, "fixture legacy receipt write interrupted"):
                self.call("integrate", args)
        worker = self.record_of({"id": args["worker_id"]})
        self.assertNotIn("output_session", worker["integration"])
        self.assertEqual(len(self.app.W.land_records(self.repo)), 1)
        self.assertEqual(self.land_rows(), [])
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        self.assertEqual([row["source"] for row in self.land_rows()], ["land-marker", "land"])

    def interrupted_land_cleaned_at_turn_end(self, *, legacy_path=False):
        args, worker, worktree = self.reviewed_change(
            "output-after-cleanup", lambda target: (target / "result.txt").write_text("Fixture result")
        )
        save = self.app.save

        def interrupt_receipt(path, record):
            if integration := record.get("integration"):
                if integration.get("output_pending"):
                    raise OSError("fixture Output receipt write interrupted")
                if legacy_path:
                    integration = {key: value for key, value in integration.items() if key != "output_worktree"}
                    record = {**record, "integration": integration}
            save(path, record)

        with patch.object(self.app, "save", side_effect=interrupt_receipt):
            with self.assertRaisesRegex(OSError, "fixture Output receipt write interrupted"):
                self.call("integrate", args)
        landed = self.app.git(self.repo, "rev-parse", "main")
        self.assertTrue(Path(worktree).is_dir())
        self.assertEqual(self.land_rows(), [])
        self.assertTrue(self.app.W.gate_stop({"session_id": self.session}, "depot")[0])
        self.assertFalse(Path(worktree).exists())
        self.assertTrue(self.app.registry_landed(self.record_of(worker)))
        self.assertEqual(self.land_rows(), [])
        return args, worktree, landed

    def assert_replayed_after_turn_end(self, worktree, landed):
        marker, row = self.land_rows()
        self.assertEqual((marker["source"], marker["commit"]), ("land-marker", landed))
        self.assertEqual((row["source"], row["from"], row["commit"]),
                         ("land", str(Path(worktree) / "result.txt"), landed))
        self.assertEqual(self.app.git(self.repo, "rev-parse", "main"), landed)
        return [marker, row]

    def test_recovery_integrate_after_turn_end_cleanup(self):
        args, worktree, landed = self.interrupted_land_cleaned_at_turn_end(legacy_path=True)
        with patch.object(self.app.W, "merge_and_land", side_effect=AssertionError("already merged")):
            retry = self.call("integrate", args)
            self.assertTrue(retry["work_integrated"])
            self.assertEqual(retry["cleanup_pending"], [])
            self.assertEqual(retry["output_pending"], [])
            rows = self.assert_replayed_after_turn_end(worktree, landed)
            self.assertTrue(self.call("integrate", args)["work_integrated"])
        self.assertEqual(self.land_rows(), rows)

    def test_recovery_complete_after_turn_end_cleanup(self):
        args, worktree, landed = self.interrupted_land_cleaned_at_turn_end()
        self.app.git(self.repo, "config", "grep.patternType", "fixed")
        completion = {"worker_ids": [args["worker_id"]], "obligation_id": "fixture-task"}
        done = self.call("complete", completion)
        self.assertTrue(done["obligation_closed"])
        self.assertEqual(done["output_pending"], [])
        self.assertIn("landed-by-registry:", done["evidence"][0])
        rows = self.assert_replayed_after_turn_end(worktree, landed)
        self.assertTrue(self.call("integrate", args)["work_integrated"])
        self.assertEqual(self.call("complete", completion)["evidence"], done["evidence"])
        self.assertEqual(self.land_rows(), rows)

    def test_recovery_marker_acknowledgement_is_idempotent(self):
        args = self.reviewed_pair("output-marker")
        completion = {"worker_ids": [args["worker_id"]], "obligation_id": "fixture-task"}
        load = self.app.load
        interrupt_after_append = False

        def interrupt_marker_write(name, path):
            module = load(name, path)
            if name == "richos_app_evidence":
                append = module.append_land_marker

                def append_marker(*args):
                    if interrupt_after_append:
                        append(*args)
                    raise OSError("fixture marker write interrupted")

                module.append_land_marker = append_marker
            return module

        with patch.object(self.app, "load", side_effect=interrupt_marker_write):
            integrated = self.call("integrate", args)
            self.assertTrue(integrated["work_integrated"])
            self.assertEqual(integrated["output_pending"], [str(self.repo)])
            self.assertEqual([row["source"] for row in self.land_rows()], ["land"])
            interrupt_after_append = True
            completed = self.call("complete", completion)
            self.assertTrue(completed["obligation_closed"])
            self.assertEqual(completed["output_pending"], [str(self.repo)])

        rows = self.land_rows()
        self.assertEqual([row["source"] for row in rows], ["land", "land-marker"])
        self.assertTrue(self.call("complete", completion)["obligation_closed"])
        self.assertNotIn("output_pending", self.record_of({"id": args["worker_id"]})["integration"])
        self.assertEqual(self.land_rows(), rows)


loader = unittest.defaultTestLoader
methods = sys.argv[2:] or [name for name in loader.getTestCaseNames(Recovery)
                           if name.startswith("test_recovery_")]
suite = loader.loadTestsFromNames([f"Recovery.{name}" for name in methods], sys.modules[__name__])
raise SystemExit(not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful())
PY
