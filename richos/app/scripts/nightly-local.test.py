#!/usr/bin/env python3
"""Local release entry point: explicit trigger, isolation and private credentials."""
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import re
import shlex
import shutil
import signal
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
import uuid
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location("local_nightly", Path(__file__).with_name("nightly-local.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

# Every publish, release and stable ends by raising one escalation for the lead. No test reaches
# the operator's real escalation ledger by accident: each Runner records the (tag, stable) it was
# asked to report instead, and the ledger is pointed at a file of this run's own besides.
# PublishedReportTests runs the real step, with the real escalate.sh, against a ledger and a
# real main and remote of its own.
REPORT_PUBLISHED = m.Runner.report_published
PREPARE_CHANGELOG = m.Runner.prepare_changelog
COMPLETED_BUILD = m.Runner.completed_build
# No test asks this Mac's memory or tart by accident: a Runner's guest always fits unless the test
# says otherwise. GuestMemoryTests drives the real method against a stand-in slots.py.
GUEST_MEMORY_FIT = m.Runner.guest_memory_fit
# No test reads Cloudflare: every publish takes the live services as matching unless a test runs the
# real check (LiveServicesTests in LocalTests drive REQUIRE_LIVE_SERVICES with a stand-in answer).
REQUIRE_LIVE_SERVICES = m.Runner.require_live_services
GUEST_FITS = {"fits": True, "reason": "", "waitable": False, "running": []}
LEDGER = tempfile.TemporaryDirectory(prefix="nightly-local-ledger-")
LEDGER_ENV = "RICHOS_ESCALATION_LEDGER"
LEDGER_BEFORE = os.environ.get(LEDGER_ENV)


def setUpModule():
    def record(runner, tag, stable=False):
        runner.__dict__.setdefault("published_reported", []).append((tag, stable))
    m.Runner.report_published = record
    def prepare(runner, info, out):
        runner.__dict__.setdefault("changelog_prepared", []).append((info["tag"], str(out)))
    m.Runner.prepare_changelog = prepare
    m.Runner.guest_memory_fit = lambda runner: dict(GUEST_FITS)
    m.Runner.require_live_services = lambda runner: "fixture services match main"
    os.environ[LEDGER_ENV] = str(Path(LEDGER.name) / "escalations.jsonl")


def tearDownModule():
    m.Runner.report_published = REPORT_PUBLISHED
    m.Runner.prepare_changelog = PREPARE_CHANGELOG
    m.Runner.guest_memory_fit = GUEST_MEMORY_FIT
    m.Runner.require_live_services = REQUIRE_LIVE_SERVICES
    if LEDGER_BEFORE is None:
        os.environ.pop(LEDGER_ENV, None)
    else:
        os.environ[LEDGER_ENV] = LEDGER_BEFORE
    LEDGER.cleanup()


class LocalTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def file(self, value, mode=0o600):
        path = self.root / "notary.env"
        path.write_text(value)
        path.chmod(mode)
        return path

    def test_notary_file_is_parsed_without_shell_execution(self):
        key = self.root / "private key.p8"
        key.write_text("fixture")
        key.chmod(0o600)
        path = self.file(f'export RICHOS_NOTARY_KEY="{key}"\nRICHOS_NOTARY_KEY_ID=id\nRICHOS_NOTARY_ISSUER=issuer\n')
        result = m.notary_environment(path)
        self.assertEqual(result["RICHOS_NOTARY_KEY"], str(key))
        self.assertEqual(result["RICHOS_NOTARY_ISSUER"], "issuer")

    def test_notary_profile_is_supported(self):
        self.assertEqual(m.notary_environment(self.file('RICHOS_NOTARY_PROFILE="nightly profile"\n')),
                         {"RICHOS_NOTARY_PROFILE": "nightly profile"})

    def test_unsafe_credentials_refuse(self):
        cases = ['RICHOS_NOTARY_PROFILE="$(touch /tmp/never-run)"',
                 'RICHOS_NOTARY_PROFILE="`id`"', 'OTHER=value',
                 'RICHOS_NOTARY_KEY_ID=partial', 'RICHOS_NOTARY_PROFILE=value; echo unsafe']
        for value in cases:
            with self.subTest(value=value), self.assertRaises(ValueError):
                m.notary_environment(self.file(value))
        with self.assertRaises(ValueError):
            m.notary_environment(self.file('RICHOS_NOTARY_PROFILE=value', 0o644))

    # The credential set as nightly-local.py would assemble it, with values that are
    # obviously fixtures. Names are what these tests assert on; values never leave here.
    CREDENTIALS = {"RICHOS_NOTARY_KEY": "/fixture/AuthKey_FIXTURE000.p8",
                   "RICHOS_NOTARY_KEY_ID": "FIXTURE000", "RICHOS_NOTARY_ISSUER": "fixture-issuer",
                   "RICHOS_NOTARY_PROFILE": "fixture-profile", "RICHOS_NOTARIZE": "1",
                   "RICHOS_SIGNING_IDENTITY": "Developer ID Application: Fixture (FIXTURE000)",
                   "RICHBRIEF_GOOGLE_DESKTOP_CLIENT": "/fixture/desktop.json",
                   "RICHBRIEF_MICROSOFT_DESKTOP_CLIENT_ID": "12345678-1234-4234-8234-123456789abc",
                   "RICHBRIEF_GOOGLE_VERIFIED_CLIENT_ID": "123-demo.apps.googleusercontent.com",
                   "TAURI_SIGNING_PRIVATE_KEY_PATH": "/fixture/richos-updater.key",
                   "TAURI_SIGNING_PRIVATE_KEY_PASSWORD": "fixture-password",
                   "APPLE_ID": "fixture@example.invalid", "APPLE_PASSWORD": "fixt-fixt-fixt-fixt",
                   "APPLE_TEAM_ID": "FIXTURETM1"}

    def test_exported_signing_variables_leave_the_gate_environment(self):
        # The operator's own shell is a source of these, not only notary.env, and the
        # gates must not inherit them from either.
        env = dict(self.CREDENTIALS, PATH="/usr/bin", RICHOS_NAMED_PERSONS_FILE="/fixture/list",
                   RICHOS_NIGHTLY_RUN_ID="20260917T000000Z-fixture", RICHOS_RUNTIME_DIR="/fixture/runtime")
        credentials = m.split_credentials(env)
        self.assertEqual(credentials, self.CREDENTIALS)
        self.assertEqual(sorted(env), ["PATH", "RICHOS_NAMED_PERSONS_FILE",
                                       "RICHOS_NIGHTLY_RUN_ID", "RICHOS_RUNTIME_DIR"])

    def test_gates_receive_no_signing_credential_and_still_get_the_privacy_list(self):
        # The 2026-09-16 nightly published nothing because package-app.test.sh's
        # "no credentials" cases ran with the operator's complete API key. This asserts
        # the environment of every gate subprocess, not the suite's verdict.
        base = {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"}
        r = m.Runner(self.root, self.root / "state", dict(base), io.StringIO(), self.CREDENTIALS)
        seen = []

        def record(args, **kwargs):
            seen.append(kwargs["env"])
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), contextlib.redirect_stdout(io.StringIO()):
            r.gates()
        # Nine gates (workspace-mutants runs two commands: the fourteen-point pass and, since hunt
        # part 4 finding 19, the other workspace passes), the UI suite's own worktree
        # (rev-parse, worktree add), its cleanup.
        self.assertEqual(len(seen), 13)
        for env in seen:
            self.assertEqual([name for name in env if m.is_credential(name)], [])
            self.assertEqual(env["RICHOS_NAMED_PERSONS_FILE"], "/fixture/list")
        # ...and the same runner still hands the whole set to a step that signs.
        with patch.object(m, "owned_run", side_effect=record):
            r.command("codesign", credentials=True)
        self.assertEqual({name: seen[-1][name] for name in self.CREDENTIALS}, self.CREDENTIALS)

    def test_one_declared_host_gap_reaches_the_runner_and_nothing_else(self):
        # The nightly build of candidate .10 failed on front-door.test.sh, a suite that
        # drives the shipped window and has no window on a build host. run-tests.sh
        # tolerates its "this host cannot answer" ONLY under a caller declaration naming
        # it WITH a reason. This asserts the declaration is on the runner's step and on
        # NOTHING else, and that it is ONE well-formed line -- run-tests.sh:117-133
        # refuses a bare name, and a second suite smuggled in here would be tolerated
        # without anyone reading it.
        base = {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list",
                "RUN_TESTS_DECLARED_GAPS": "smuggled.test.sh: from the operator's shell"}
        r = m.Runner(self.root, self.root / "state", dict(base), io.StringIO(), self.CREDENTIALS)
        seen = []

        def record(args, **kwargs):
            seen.append((args, kwargs["env"]))
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), contextlib.redirect_stdout(io.StringIO()):
            r.gates()
        declared = [(args, env["RUN_TESTS_DECLARED_GAPS"]) for args, env in seen
                    if env.get("RUN_TESTS_DECLARED_GAPS") != base["RUN_TESTS_DECLARED_GAPS"]]
        self.assertEqual(len(declared), 1)
        args, value = declared[0]
        # The declaration reaches the SUITE RUNNER and nothing else. Matched anywhere in
        # argv rather than at its end: the runner grew `--results-out` (and may grow
        # `--no-host-screen`), and an assertion about an argument's POSITION would fail on
        # a change that has nothing to do with what this case is about.
        self.assertTrue([a for a in args if str(a).endswith("run-tests.sh")], args)
        lines = [line for line in value.splitlines() if line.strip()]
        self.assertEqual(len(lines), 1, lines)
        suite, _, reason = lines[0].partition(":")
        self.assertEqual(suite, "front-door.test.sh")
        self.assertGreater(len(reason.strip()), 40, reason)
        # Every other gate keeps whatever the environment held: this value is stated about
        # one step, and the pop in local_environment() is what keeps a shell out of it.
        for other_args, env in seen:
            if other_args is not args:
                self.assertEqual(env["RUN_TESTS_DECLARED_GAPS"], base["RUN_TESTS_DECLARED_GAPS"])

    def test_an_exported_commit_identity_leaves_the_release_environment(self):
        # These override every level of git config, so a stray export in the operator's
        # shell would author the release as someone else while `git config user.email`
        # still reported the configured address.
        env = dict.fromkeys(m.IDENTITY_OVERRIDES, "someone-else@example.invalid")
        env.update(PATH="/usr/bin", RICHOS_NAMED_PERSONS_FILE="/fixture/list")
        removed = m.strip_identity_overrides(env)
        self.assertEqual(sorted(removed), sorted(m.IDENTITY_OVERRIDES))
        self.assertEqual(sorted(env), ["PATH", "RICHOS_NAMED_PERSONS_FILE"])
        for name in ("GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL",
                     "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL"):
            self.assertIn(name, m.IDENTITY_OVERRIDES)

    def test_a_variable_nobody_thought_about_reaches_no_gate(self):
        """The allowlist's whole claim, tested the only way that proves it: by surprise.

        Every other case here names a variable somebody already knew was dangerous, so
        every one of them would still pass against the deny-list this replaced -- which
        is exactly how the deny-list looked right on 2026-09-18 and broke the build on
        2026-09-19. The variable planted below is deliberately one NO list anywhere in
        this repository mentions. A deny-list passes it through; an allowlist cannot,
        and it cannot for a reason that does not depend on anyone having foreseen it.
        """
        stray = "RICHOS_TEST_STRAY_" + uuid.uuid4().hex
        with patch.dict(os.environ, {stray: "from the operator's shell", "HOME": os.environ["HOME"]}):
            env, credentials = m.local_environment()
        self.assertNotIn(stray, env)
        self.assertNotIn(stray, credentials)
        # Not vacuous: the planting worked, and an allowlisted name from the SAME
        # os.environ did come through. Without this the case would pass just as well
        # against a local_environment() that returned an empty dict.
        self.assertIn("HOME", env)
        # And the property in general, not one specimen of it: nothing in the returned
        # environment came from the shell except by being named in the allowlist.
        #
        # BOTH SIDES SUBTRACT GATE_SET_BY_BUILD, and the first version of this case
        # subtracted it from only the left -- which passed in a terminal and failed inside
        # a build, the exact shape of defect this file's allowlist exists to end. The
        # cause is that RICHOS_NAMED_PERSONS_FILE is in BOTH tuples: the operator may set
        # it, and the build sets it regardless. So in a terminal it is absent from
        # os.environ and the asymmetry is invisible; inside a gate it is present and the
        # two sides disagree about a name that never came from a shell at all. A name
        # this script sets is not evidence about what the shell got through, whichever
        # tuple also lists it.
        from_shell = sorted(set(env) - set(m.GATE_SET_BY_BUILD))
        self.assertEqual(from_shell,
                         sorted(n for n in m.GATE_PASSTHROUGH
                                if n in os.environ and n not in m.GATE_SET_BY_BUILD))

    def test_private_storage_reaches_isolated_gates_with_environment_precedence(self):
        bulk = self.root / "bulk"
        bulk.mkdir()
        private = self.root / "machine.env"
        private.write_text(f"RICHOS_BULK_ROOT={bulk}\nCARGO_TARGET_DIR={bulk}/cargo\n"
                           f"RICHOS_BUILD_CACHE={bulk}/build\n")
        source = {"HOME": str(self.root), "RICHOS_ENV_FILE": str(private),
                  "RICHOS_CARGO_CACHE_ROOT": str(bulk / "selected-cargo")}
        self.assertEqual(m.settings_this_build_drops(source, "build"), [])
        env = m.gate_environment(source, strict=False)
        self.assertEqual(env["TMPDIR"], str(bulk / "tmp/richos-gates") + "/")
        self.assertEqual(env["RICHOS_CARGO_CACHE_ROOT"], str(bulk / "selected-cargo"))
        self.assertEqual(env["RICHOS_BUILD_CACHE"], str(bulk / "build"))
        self.assertNotIn("CARGO_TARGET_DIR", env)
        del source["RICHOS_CARGO_CACHE_ROOT"]
        self.assertEqual(m.gate_environment(source, strict=False)["RICHOS_CARGO_CACHE_ROOT"], str(bulk / "cargo"))
        private.write_text(f"RICHOS_BULK_ROOT={bulk}/changed\n")
        env["HOME"] = str(self.root / "isolated-home")
        self.assertEqual(m.M.load(env)["RICHOS_BULK_ROOT"], str(bulk))

    def test_relative_cargo_environment_is_resolved_before_private_settings(self):
        private = self.root / "machine.env"
        private.write_text(f"CARGO_TARGET_DIR={self.root}/file-target\n")
        source = {"HOME": str(self.root), "RICHOS_ENV_FILE": str(private),
                  "CARGO_TARGET_DIR": "build output"}
        original = dict(source)
        cwd = Path.cwd()
        try:
            os.chdir(self.root)
            env = m.gate_environment(source, strict=False)
            self.assertEqual(env["RICHOS_CARGO_CACHE_ROOT"], str(self.root / "build output"))
            self.assertNotIn("CARGO_TARGET_DIR", env)
            self.assertEqual(source, original)
            source["RICHOS_CARGO_CACHE_ROOT"] = str(self.root / "explicit-cache")
            self.assertEqual(m.gate_environment(source, strict=False)["RICHOS_CARGO_CACHE_ROOT"],
                             str(self.root / "explicit-cache"))
            private.write_text("CARGO_TARGET_DIR=relative-file-target\n")
            with self.assertRaisesRegex(ValueError, "literal absolute path"):
                m.gate_environment(source, strict=False)
        finally:
            os.chdir(cwd)

    def test_every_gate_runs_whole_whatever_checkout_or_shell_it_starts_from(self):
        # A runner started from a teammate workspace narrows to the branch's cases by default
        # (engine/scripts/lib/workspace_scope.py, 2026-10-01). A nightly never does: its gates
        # and the checks proof-run.py runs under its conditions are told RICHOS_TEST_SCOPE=full,
        # and a `narrow` exported in the operator's shell does not reach them.
        with patch.dict(os.environ, {"RICHOS_TEST_SCOPE": "narrow", "HOME": os.environ["HOME"]}):
            env, _credentials = m.local_environment()
            conditions, _ = m.gate_conditions("gates/script-suites")
        self.assertEqual(env["RICHOS_TEST_SCOPE"], "full")
        self.assertEqual(conditions["RICHOS_TEST_SCOPE"], "full")
        self.assertIn("RICHOS_TEST_SCOPE", m.GATE_SET_BY_BUILD)
        self.assertNotIn("RICHOS_TEST_SCOPE", m.GATE_PASSTHROUGH)

    def test_gates_and_author_checks_share_a_root_independent_of_caller_tmpdir(self):
        # Nightly attempt 2 (2026-10-01): cargo-cache-env.test.sh failed with "path must be
        # shorter than SUN_LEN" under the build's long TMPDIR after passing where TMPDIR was
        # short. One folder for every launcher, regardless of its shell's TMPDIR.
        platform_root = subprocess.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True,
                                       text=True, check=True).stdout.strip()
        expected = platform_root
        for name, value in ((".richos-signing/notary.env", "RICHOS_NOTARY_PROFILE=fixture\n"),
                            (".richos-signing/richos-updater.key", "fixture"),
                            (".richos-privacy/named-persons", "Fixture Person\n")):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(value)
            path.chmod(0o600)
        for caller in ("/tmp/", str(self.root) + "/", None):
            with self.subTest(caller=caller):
                planted = {"HOME": str(self.root)}
                if caller:
                    planted["TMPDIR"] = caller
                with patch.dict(os.environ, planted, clear=True):
                    if caller is None:
                        os.environ.pop("TMPDIR", None)
                    env, _credentials = m.local_environment()
                self.assertEqual(env["TMPDIR"], expected)
                conditions, _ = m.gate_conditions(m.UI_SUITE_GATE, planted)
                self.assertEqual(conditions["TMPDIR"], expected)
        with patch.object(Path, "is_mount", return_value=False):
            self.assertEqual(m.gate_tmpdir({"HOME": str(self.root), "TMPDIR": str(self.root)}), platform_root)
        bulk = self.root / "bulk"; bulk.mkdir()
        self.assertEqual(m.gate_tmpdir({"HOME": str(self.root), "RICHOS_BULK_ROOT": str(bulk)}), str(bulk / "tmp/richos-gates") + "/")
        missing = "/Volumes/RichOSMissingGateFixture/cache" # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
        with self.assertRaisesRegex(ValueError, "not mounted"), patch.object(Path, "mkdir") as mkdir:
            m.gate_tmpdir({"HOME": str(self.root), "RICHOS_BULK_ROOT": missing})
        mkdir.assert_not_called()
        self.assertNotIn("TMPDIR", m.GATE_PASSTHROUGH)
        self.assertIn("TMPDIR", m.GATE_SET_BY_BUILD)

    def test_the_conditions_proof_run_reads_are_exactly_what_the_gates_hand_their_suites(self):
        # gate_conditions() is what proof-run.py hands a check of a suite a nightly gate runs.
        # Its claim is "what the gate hands its command, minus what the shell gives both
        # anyway". Measured the only way that holds whatever is edited later: by running the
        # real gates() with a recording owned_run, so a value written inline at a call site
        # (not through script_suites_environment) turns this red.
        base = m.gate_environment(os.environ, m.CONDITIONS_RUN_ID, strict=False)
        r = m.Runner(self.root, self.root / "state", dict(base), io.StringIO(), self.CREDENTIALS,
                     simulated_phones=m.CONDITIONS_SIMULATED_PHONES)
        seen = {}

        def record(args, **kwargs):
            args = [str(a) for a in args]
            if any(a.endswith("run-tests.sh") for a in args):
                seen["gates/script-suites"] = kwargs["env"]
            elif args[:2] == ["node", "run.js"]:
                seen[m.UI_SUITE_GATE] = kwargs["env"]
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), contextlib.redirect_stdout(io.StringIO()):
            r.gates()
        self.assertEqual(sorted(seen), sorted(m.CONDITIONS_GATES))
        for gate in m.CONDITIONS_GATES:
            with self.subTest(gate=gate):
                conditions, missing = m.gate_conditions(gate)
                handed = {name: value for name, value in seen[gate].items()
                          if name not in m.CONDITIONS_NOT_REPRODUCED
                          and (name not in m.GATE_PASSTHROUGH or name in m.GATE_SET_BY_BUILD)}
                self.assertEqual(conditions, handed)
                # Only the privacy list can be unreproducible (a machine without it), and
                # then it is named, never silently dropped.
                self.assertEqual(sorted(set(missing) - {"RICHOS_NAMED_PERSONS_FILE"}), [])
                self.assertEqual("RICHOS_NAMED_PERSONS_FILE" in missing,
                                 "RICHOS_NAMED_PERSONS_FILE" not in conditions)
        # The variable nightly attempt 2 tripped on reaches the checks, with the gate's value.
        conditions, _ = m.gate_conditions("gates/script-suites")
        self.assertEqual(conditions["RICHOS_IOS_POOL_WAIT"], str(m.SCRIPT_IOS_POOL_WAIT))
        self.assertEqual(conditions["TMPDIR"], m.gate_tmpdir())
        # Every name declared as not reproduced is one the build really sets, so the list
        # cannot quietly excuse a name that no longer exists.
        declared = set(m.GATE_SET_BY_BUILD) | set(m.GATE_SET_PER_STEP)
        self.assertEqual(sorted(set(m.CONDITIONS_NOT_REPRODUCED) - declared), [])
        with self.assertRaises(ValueError):
            m.gate_conditions(m.WORKSPACE_MUTANTS_GATE)

    def test_the_allowlist_is_the_only_door_and_e1_derives_its_list_from_it(self):
        """`gate-environment` is what run-tests.test.sh case E1 reads instead of copying.

        E1 re-runs the whole script suite under the environment a build hands it. Its
        list used to be hand-written, so it went stale in silence the next time anyone
        added a variable. This asserts the printed contract is complete and well-formed:
        if a name is added to either tuple and this is the only copy, E1 picks it up for
        free; if the printing ever stops covering a tuple, this fails rather than E1
        quietly testing less than it claims to.
        """
        printed = subprocess.run(
            [sys.executable, str(Path(__file__).with_name("nightly-local.py")), "gate-environment"],
            capture_output=True, text=True, check=True).stdout
        rows = [line.split("\t") for line in printed.splitlines() if line]
        self.assertTrue(all(len(row) == 2 for row in rows), rows)
        by_kind = {}
        for kind, name in rows:
            by_kind.setdefault(kind, []).append(name)
        self.assertEqual(by_kind.get("passthrough"), list(m.GATE_PASSTHROUGH))
        self.assertEqual(by_kind.get("set"), list(m.GATE_SET_BY_BUILD))
        self.assertEqual(by_kind.get("per-step"), list(m.GATE_SET_PER_STEP))
        # No credential name may ever be printed here: E1 exports every name this prints.
        self.assertEqual([name for _, name in rows if m.is_credential(name)], [])

    def identity_runner(self, configured=True):
        state = self.root / "state"
        source = state / "source"
        source.mkdir(parents=True)
        env = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull,
               "GIT_CONFIG_SYSTEM": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        m.strip_identity_overrides(env)
        subprocess.run(["git", "init", "-q", str(source)], check=True, env=env)
        if configured:
            for name, value in (("user.name", "Fixture Operator"),
                                ("user.email", "fixture@example.invalid")):
                subprocess.run(["git", "config", name, value], cwd=source, check=True, env=env)
        return m.Runner(self.root, state, env, io.StringIO())

    def test_release_is_authored_with_the_checkouts_own_identity(self):
        self.assertEqual(self.identity_runner().identity(),
                         "Fixture Operator <fixture@example.invalid>")

    def test_unset_identity_is_refused_before_any_other_preflight_check(self):
        # The 2026-09-17 attempt found its wrong identity at the tag push, after every
        # gate had passed. This is the same class of defect found in milliseconds.
        r = self.identity_runner(configured=False)
        r.command = Mock()
        with self.assertRaisesRegex(ValueError, "no configured git identity"), \
                contextlib.redirect_stdout(io.StringIO()):
            r.preflight()
        r.command.assert_not_called()

    def test_preflight_asks_the_publisher_whether_branches_are_still_banned(self):
        """The check that used to REQUIRE a hole in the branch rule now forbids one.

        Until 2026-09-17 this preflight called
        `gh api repos/<repo>/rules/branches/nightly-channel` and refused to run if any
        `creation`/`update` rule applied -- "configure its narrow exception first". A
        publisher that demands an exemption is how `refs/heads/nightly-channel` came to
        be added to the `main-only` ruleset on 2026-09-16 and how the public repository
        page came to read "2 Branches" the next morning. The channel is a release tag
        now, so no exemption is wanted and the absence of one is the precondition.
        """
        r = self.identity_runner()
        r.command = Mock(return_value="true")
        with contextlib.redirect_stdout(io.StringIO()), contextlib.suppress(Exception):
            r.preflight()
        commands = [call.args for call in r.command.call_args_list]
        checks = [c for c in commands if "check-rules" in c]
        self.assertEqual(len(checks), 1, commands)
        self.assertEqual(Path(checks[0][1]).name, "nightly.py")
        # The old shape must not come back under any spelling.
        for command in commands:
            joined = " ".join(str(part) for part in command)
            self.assertNotIn("rules/branches", joined)
            self.assertNotIn("nightly-channel", joined)

    def test_lock_rejects_concurrent_manual_commands_and_releases_after_failure(self):
        state = self.root / "state"
        with self.assertRaises(RuntimeError):
            with m.exclusive(state):
                with self.assertRaisesRegex(ValueError, "another local"):
                    with m.exclusive(state):
                        self.fail("second publisher acquired lock")
                raise RuntimeError("failed build")
        with m.exclusive(state):
            pass

    def runner(self, build=True):
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        r.checkout = Mock(return_value="source-sha")
        r.plan = Mock(return_value=(self.root / "plan.json", {
            "build": build, "reason": "already published", "tag": "v1.2.0-nightly.20260916.1"}))
        for name in ("preflight", "runtime", "gates", "command"):
            setattr(r, name, Mock())
        r.restore_build_commit = Mock()
        r.installed_dependencies_digest = Mock(return_value=self.DEPENDENCIES)
        def completed(out):
            if not (out / "candidate.json").exists():
                self.write_candidate(out)
            return COMPLETED_BUILD(r, out)
        r.completed_build = completed
        return r

    def test_check_never_builds_or_publishes(self):
        r = self.runner()
        r.perform("check")
        r.preflight.assert_called_once()
        r.gates.assert_not_called()
        r.runtime.assert_not_called()
        r.command.assert_not_called()

    def test_a_changed_runtime_recipe_builds_its_own_runtime(self):
        # Frank's media-tools review M3: the cache used to be <state>/runtime whatever the
        # recipe said, so the first nightly after a recipe change found the old runtime and
        # verify-runtime.py refused it. Keyed to the recipe, a changed recipe names a new
        # directory, which runtime() builds; the old one is left unused.
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        recipe = r.source / m.SCRIPTS / "runtime-sources.json"
        recipe.parent.mkdir(parents=True)
        recipe.write_text('{"recipe": 1}')
        old = r.runtime_path()
        old.mkdir(parents=True)
        (r.state / "runtime").mkdir()  # the pre-keying cache: never used again
        r.command = Mock()
        r.runtime(None)
        self.assertEqual([Path(c.args[1]).name for c in r.command.call_args_list], ["verify-runtime.py"])
        self.assertEqual(r.command.call_args.args[2], old)
        recipe.write_text('{"recipe": 2}')
        new = r.runtime_path()
        self.assertNotEqual(new, old)
        self.assertEqual(new.parent, r.state)
        self.assertRegex(new.name, r"^runtime-[0-9a-f]{12}$")
        r.command = Mock()
        r.runtime(None)
        self.assertEqual([(Path(c.args[1]).name, c.args[2]) for c in r.command.call_args_list],
                         [("build-runtimes.py", new), ("verify-runtime.py", new)])
        self.assertEqual(r.env["RICHOS_RUNTIME_DIR"], str(new))
        # An operator's --runtime-dir is used as given.
        self.assertEqual(r.runtime_path(self.root / "mine"), self.root / "mine")

    def test_runtime_hands_gui_boot_the_speech_models_only_when_both_are_there(self):
        # The video tools are a setup essential (media-tools plan, slice 3), so gui-boot's
        # healthy machine needs a pinned speech model; runtime() hands it the one this Mac has
        # (lib/runtime_cache.py) and sets nothing when the file is absent, so gui-boot refuses
        # by name rather than booting a machine missing something.
        sys.path.insert(0, str(Path(__file__).resolve().with_name("lib")))
        import runtime_cache
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        r.command = Mock()
        (self.root / "mine").mkdir()
        small, large = self.root / "ggml-small.en.bin", self.root / "ggml-large-v3-turbo-q5_0.bin"
        with patch.object(runtime_cache, "GUI_SPEECH_MODELS", (small, large)):
            r.runtime(self.root / "mine")
            self.assertNotIn("RICHOS_GUI_SPEECH_MODELS", r.env)
            small.write_bytes(b"weights")
            r.runtime(self.root / "mine")
            self.assertNotIn("RICHOS_GUI_SPEECH_MODELS", r.env, "one model is not both")
            large.write_bytes(b"weights")
            r.runtime(self.root / "mine")
            self.assertEqual(r.env["RICHOS_GUI_SPEECH_MODELS"], f"{small}:{large}")
        self.assertIn("RICHOS_GUI_SPEECH_MODELS", m.GATE_SET_BY_BUILD)

    def test_command_timeout_does_not_expose_signing_password(self):
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        args = ["cargo", "tauri", "signer", "sign", "-p", "secret-password"]
        with patch.object(m, "owned_run", side_effect=subprocess.TimeoutExpired(args, 30)):
            with self.assertRaisesRegex(RuntimeError, "cargo timed out") as raised:
                r.command(*args, timeout=30)
        self.assertNotIn("secret-password", str(raised.exception))

    def test_capture_cannot_wait_forever_on_a_descendants_inherited_pipe(self):
        # The leader exits, but its child keeps the stdout pipe open. A timeout
        # must stop that child too, otherwise communicate() cannot finish.
        # Normal-exit cleanup now closes it before a timeout is necessary.
        script = self.root / "pipe.py"
        script.write_text("""import subprocess, sys
from pathlib import Path
p = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
Path(sys.argv[1]).write_text(str(p.pid))
""")
        pid_file = self.root / "pipe-child"
        with (self.root / "pipe.log").open("w") as log:
            # Its own worker budget: the wall bound below is about the pipe, not the queue.
            r = m.Runner(self.root, self.root, self.private_budget()[0], log)
            start = time.monotonic()
            r.command(sys.executable, script, pid_file, cwd=self.root,
                      capture=True, timeout=5)
            # The child sleeps 60 s; returning well before that proves the pipe was not waited on.
            # A tight bound here failed on a busy Mac (5.37 s), so it has room for a loaded host.
            # load-bound: a hang catcher only; the verdict is the child's pid being gone below
            self.assertLess(time.monotonic() - start, 45)
        self.assert_pid_gone(int(pid_file.read_text()))

    def private_budget(self):
        """An environment whose machine worker budget is this test's own, every token free,
        and the tool that makes it. Nothing inherited from a runner around this test."""
        tool = Path(m.__file__).resolve().parents[2] / "engine/scripts/lib/worker_tokens.py"
        workers = self.root / "workers"
        # The size worker_tokens.py's machine_directory() insists on, so its init agrees.
        subprocess.run([sys.executable, str(tool), "init", str(workers),
                        str(max(1, int((os.cpu_count() or 4) * 0.8)))], check=True)
        env = dict(os.environ, RICHOS_MACHINE_WORKERS=str(workers))
        for key in ("RICHOS_WORKER_TOKENS", "RICHOS_WORKER_TOKENS_TOOL", "RICHOS_WORKER_SLOT_HELD",
                    "RICHOS_WORKER_BORROW_LOCK", "RICHOS_WORKER_TOKENS_RESERVED"):
            env.pop(key, None)
        return env, workers

    def test_a_deadline_counts_execution_never_the_wait_for_a_worker_token(self):
        # Run 20260929T003824Z-01545196: the UI gate's 30 s `git status` cleanup "timed out"
        # while the mutation pool held the machine's worker tokens, because the deadline ran
        # from the spawn. Here every token is held until the command has been seen queued for
        # longer than its whole budget; it must then run, pass, and say how long it queued.
        env, workers = self.private_budget()
        budget = 5
        held = []
        for token in sorted(workers.glob("token-*")):
            fd = os.open(token, os.O_RDWR)
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            held.append(fd)

        def release_once_queued_past_the_budget():
            try:
                guard = time.monotonic() + 120            # a hang guard only
                while not list(workers.glob("wait-*")) and time.monotonic() < guard:
                    time.sleep(0.05)
                time.sleep(budget + 1)                     # queued for longer than the budget
            finally:
                for fd in held:
                    os.close(fd)

        releaser = threading.Thread(target=release_once_queued_past_the_budget)
        releaser.start()
        try:
            with (self.root / "run.log").open("w") as log:
                r = m.Runner(self.root, self.root, env, log)
                with r.phase("gates/fixture"):
                    r.command("/usr/bin/true", cwd=self.root, timeout=budget)
        finally:
            releaser.join()
        admission, execution = r.clocks["gates/fixture"]
        self.assertGreaterEqual(admission, budget + 1, "the queueing is reported as admission")
        text = (self.root / "run.log").read_text()
        self.assertIn("gates/fixture: admission", text)
        self.assertIn("command execution and phase elapsed use separate clocks", text)

    def test_missing_nested_marker_refuses_admission_without_charging_execution(self):
        import owned_command as owned
        clock = [0.0]
        process = Mock(returncode=None, stdout=None, stderr=None)
        finish = Mock()

        def start(_args, **kw):
            Path(kw['env'][owned.EXECUTION_MARKER_ENV]).with_name('admitted').touch()
            return process

        def wait(timeout):
            clock[0] += timeout
            raise subprocess.TimeoutExpired(['fixture'], timeout)

        process.communicate.side_effect = wait
        with patch.object(owned.subprocess, 'Popen', side_effect=start), \
                patch.object(owned.time, 'monotonic', side_effect=lambda: clock[0]):
            with self.assertRaises(subprocess.TimeoutExpired) as caught:
                owned.owned_run(['fixture'], library=self.root, finish=finish,
                                timeout=5, nested_wait=3, env={})
        self.assertFalse(caught.exception.admitted)
        self.assertEqual(caught.exception.execution_seconds, 0)
        self.assertAlmostEqual(caught.exception.admission_seconds, 3, delta=owned.ADMISSION_POLL)
        finish.assert_called_once_with(process)
        runner = m.Runner(self.root, self.root, {}, io.StringIO())
        with patch.object(m, 'owned_run', side_effect=caught.exception), \
                self.assertRaisesRegex(m.GateNotAdmitted, 'nested execution admission was not confirmed'):
            # load-bound: owned_run is mocked with the controlled-clock refusal above; no wall time is measured.
            runner.command('fixture', timeout=5, nested_wait=3)

    def test_gate_admission_deadline_stops_a_queued_command_without_execution(self):
        env, workers = self.private_budget()
        tokens = []
        for token in workers.glob("token-*"):
            fd = os.open(token, os.O_RDWR)
            tokens.append(fd)
            self.addCleanup(os.close, fd)
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.assertTrue(tokens)
        gate = "gates/release-smoke"
        started = self.root / "unexpected-execution"
        with (self.root / "run.log").open("w") as log:
            r = m.Runner(self.root, self.root, env, log)
            r.raise_release_job = Mock()
            with patch.object(m, "GATE_ADMISSION_FLOOR", 2), \
                    self.assertRaisesRegex(m.PhaseTimedOut, "timed out after 2s of gate admission"):
                with r.phase(gate):
                    r.command("/usr/bin/touch", started, cwd=self.root)
        self.assertFalse(started.exists())
        self.assertEqual(r.clocks[gate][1], 0)
        self.assertEqual(r.raise_release_job.call_args.kwargs["state"], "stopped")

    def test_successive_gate_commands_spend_separate_cumulative_budgets(self):
        gate = "gates/release-smoke"
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        first = subprocess.CompletedProcess([], 0)
        first.admission_seconds, first.execution_seconds = 80, 10
        second = subprocess.CompletedProcess([], 0)
        second.admission_seconds, second.execution_seconds = 1, 2
        with patch.object(m, "owned_run", side_effect=(first, second)) as run:
            with r.phase(gate):
                r.command("true")
                r.command("true")
        self.assertEqual(r.clocks[gate], (81, 12))
        self.assertEqual(run.call_args_list[1].kwargs["timeout"], 50)
        self.assertEqual(run.call_args_list[1].kwargs["admission_timeout"], 40)

    def test_vm_slot_wait_can_outlast_the_execution_limit(self):
        env, _ = self.private_budget()
        name = m.VM_PROOF_PHASE
        child = "import time; time.sleep(1.5); print('slot held: fixture', flush=True); time.sleep(.1)"
        with m.TimestampedLog(self.root / "vm.log") as log:
            r = m.Runner(self.root, self.root, env, log)
            r._history = {name: {"fixture": 0.5}}
            with patch.dict(m.PHASE_FLOORS, {name: 1}), r.phase(name):
                r.command(sys.executable, "-c", child, cwd=self.root)
        admission, execution = r.clocks[name]
        # load-bound: the scripted admission exceeds the fixture's one-second execution budget.
        self.assertGreater(admission, 1)
        # load-bound: subprocess work after admission fits the one-second fixture budget.
        self.assertLess(execution, 1)

    def test_external_service_wait_can_outlast_the_execution_limit(self):
        import owned_command as owned

        name = "plan"
        clock = 10.0
        service_marker = None
        process = Mock(returncode=0, stdout=None, stderr=None)

        def start(_args, **kwargs):
            nonlocal service_marker
            directory = Path(kwargs["env"][owned.EXTERNAL_WAIT_ENV])
            directory.with_name("admitted").touch()
            service_marker = directory / "fixture"
            service_marker.touch()
            return process

        def wait(timeout):
            nonlocal clock
            if clock < 12:
                clock += timeout
            elif service_marker.exists():
                service_marker.unlink()
            else:
                clock += 0.2
                return "completed", None
            raise subprocess.TimeoutExpired(["fixture"], timeout)

        process.communicate.side_effect = wait
        log = io.StringIO()
        r = m.Runner(self.root, self.root, {}, log)
        r._history = {name: {"fixture": 0.5}}
        with patch.object(owned.subprocess, "Popen", side_effect=start), \
                patch.object(owned.time, "monotonic", side_effect=lambda: clock), \
                patch.object(m, "finish_group"), patch.object(m, "PHASE_FLOOR", 1), r.phase(name):
            self.assertEqual(r.command("fixture", capture=True), "completed")
        self.assertIn("external-service time", log.getvalue())

    def test_external_service_wait_has_its_own_terminal_deadline(self):
        env, _ = self.private_budget()
        library = Path(m.__file__).with_name("lib") / "release-wait.sh"
        child = '. "$1"; release_external /bin/sleep 120; echo unexpected'
        with (self.root / "service.log").open("w") as log:
            r = m.Runner(self.root, self.root, env, log)
            r.raise_release_job = Mock()
            with patch.dict(m.PHASE_SERVICE_FLOORS, {"plan": 2}), \
                    self.assertRaisesRegex(m.PhaseTimedOut, "timed out after 2s of phase external service"):
                with r.phase("plan"):
                    r.command("/bin/bash", "-c", child, "fixture", library, cwd=self.root)
        self.assertNotIn("unexpected", (self.root / "service.log").read_text())
        self.assertEqual(r.raise_release_job.call_args.kwargs["state"], "stopped")

    def test_core_gate_counts_a_cold_compile_as_execution(self):
        gate = m.LAND_PROVEN_GATE
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        result = subprocess.CompletedProcess([], 0)
        result.admission_seconds, result.execution_seconds = 2, 200 + 60
        with patch.object(m, "owned_run", return_value=result) as run, \
                patch.object(r, "run_gates", side_effect=lambda gates: dict(gates)[gate]()):
            r.gates()
        self.assertEqual(r.clocks[gate], (2, 260))
        self.assertNotIn("nested_wait", run.call_args.kwargs)
        self.assertGreaterEqual(run.call_args.kwargs["timeout"], 1800 + 420)
        self.assertIn(m.CORE_EXECUTION_CLOCK, r.log.getvalue())

    def test_core_gate_stops_a_hung_compile_before_tests_start(self):
        gate = m.LAND_PROVEN_GATE
        env, _ = self.private_budget()
        state = self.root / "state"
        cargo = state / "source" / m.SCRIPTS / "bin" / "cargo"
        cargo.parent.mkdir(parents=True)
        cargo.write_text(
            f"#!{sys.executable}\n"
            "import os, time\n"
            "from pathlib import Path\n"
            "Path(os.environ['FIXTURE_PID_FILE']).write_text(str(os.getpid()))\n"
            "print('Fixture compilation started.', flush=True)\n"
            "time.sleep(120)\n"
            "print('Fixture tests started.')\n"
        )
        cargo.chmod(0o700)
        pid_file = self.root / "compile.pid"
        env["FIXTURE_PID_FILE"] = str(pid_file)
        log_path = self.root / "core.log"
        with log_path.open("w") as log:
            r = m.Runner(self.root, state, env, log)
            r.raise_release_job = Mock()
            with patch.dict(m.PHASE_FLOORS, {gate: 5}), \
                    patch.object(r, "run_gates", side_effect=lambda gates: dict(gates)[gate]()):
                with self.assertRaisesRegex(m.PhaseTimedOut, "5s of gate execution"):
                    r.gates()
        self.assert_pid_gone(int(pid_file.read_text()))
        self.assertIn("Fixture compilation started.", log_path.read_text())
        self.assertNotIn("Fixture tests started.", log_path.read_text())
        self.assertEqual(r.raise_release_job.call_args.kwargs["state"], "stopped")

    def test_nested_success_without_a_marker_is_not_a_pass(self):
        import owned_command as owned
        for status in (0, 1, 75):
            with self.subTest(status=status):
                process = Mock(returncode=status, stdout=None, stderr=None)
                process.communicate.return_value = ('captured output', '')
                finish = Mock()

                def start(_args, **kw):
                    scratch = Path(kw['env'][owned.EXECUTION_MARKER_ENV]).parent
                    (scratch / 'admitted').touch()
                    (scratch / 'timing.json').write_text(json.dumps({
                        'admitted': True, 'admission_seconds': 1, 'execution_seconds': 50}))
                    return process

                with patch.object(owned.subprocess, 'Popen', side_effect=start):
                    result = owned.owned_run(['fixture'], library=self.root, finish=finish,
                                             timeout=5, nested_wait=3, env={})
                self.assertEqual(result.returncode, status if status else 75)
                self.assertEqual(result.stdout, 'captured output')
                self.assertFalse(result.admitted)
                self.assertEqual(result.execution_seconds, 0)
                self.assertIn('marker was not received', result.admission_reason)
                finish.assert_called_once_with(process)
                if status == 0:
                    runner = m.Runner(self.root, self.root, {}, io.StringIO())
                    with patch.object(m, 'owned_run', return_value=result), \
                            self.assertRaisesRegex(m.GateNotAdmitted, 'marker was not received'):
                        # load-bound: owned_run returns the mocked result immediately; no wall time is measured.
                        runner.command('fixture', timeout=5, nested_wait=3)

    def test_the_gate_line_says_admission_and_execution_and_a_refusal_says_nothing_ran(self):
        r = m.Runner(self.root, self.root / "state", {"PATH": "/usr/bin"}, io.StringIO(),
                     gates_at_once="all")

        def run(args, **kwargs):
            result = subprocess.CompletedProcess(args, 0, "", "")
            result.admitted, result.admission_seconds, result.execution_seconds = True, 2.0, 3.0
            return result

        def gate(name):
            def body():
                with r.phase(name):
                    r.command("true", timeout=10)
            return (name, body)

        # Two gates, so they run side by side and each gets a verdict line.
        with patch.object(m, "owned_run", side_effect=run), \
                contextlib.redirect_stdout(io.StringIO()) as out:
            r.run_gates([gate("gates/fixture"), gate("gates/other")])
        line = next(l for l in out.getvalue().splitlines() if "PASSED gates/fixture" in l)
        self.assertRegex(line, r"PASSED gates/fixture in [\d.]+s \(admission 2\.0s, execution 3\.0s\)$")
        self.assertTrue(m.Runner.GATE_VERDICT.match(line), "--gates-passed-in still reads the line")

        def refused(args, **kwargs):
            result = subprocess.CompletedProcess(args, 75, "", "")
            result.admitted, result.admission_seconds, result.execution_seconds = False, 1800.0, 0.0
            return result

        with patch.object(m, "owned_run", side_effect=refused), \
                self.assertRaisesRegex(RuntimeError, "never admitted: waited 1800s .* nothing ran"):
            m.Runner(self.root, self.root, {}, io.StringIO()).command("true", timeout=10)

    def test_a_gate_passing_past_half_its_deadline_says_so_and_still_passes(self):
        # workspace-mutants passed at 2980 s of its 3600 s in run 20261010T211905Z-62031055 and
        # timed out a passing build in run 20261011T213131Z-6a01bbe6, unannounced. Past half of
        # the deadline is said, never refused.
        gate = m.WORKSPACE_MUTANTS_GATE
        deadline = m.GATE_BUDGETS[gate]
        for execution, said in ((deadline / 2 + 1, True), (deadline / 2, False)):
            with self.subTest(execution=execution):
                log = io.StringIO()
                r = m.Runner(self.root, self.root, {}, log)

                def run(args, **kwargs):
                    result = subprocess.CompletedProcess(args, 0, "", "")
                    result.admitted, result.admission_seconds = True, 0.0
                    result.execution_seconds = execution
                    return result

                with patch.object(m, "owned_run", side_effect=run), \
                        contextlib.redirect_stdout(io.StringIO()) as out:
                    with r.phase(gate):
                        r.command("true", timeout=deadline)
                lines = [l for l in out.getvalue().splitlines() if "NEAR DEADLINE" in l]
                if said:
                    self.assertEqual(lines, [f"  NEAR DEADLINE {gate}: passed after {execution:.1f}s "
                                             f"of execution, more than half of its {deadline}s deadline"])
                    self.assertIn(lines[0], log.getvalue(), "the run log carries the line too")
                    self.assertFalse(m.Runner.GATE_VERDICT.match(lines[0]),
                                     "--gates-passed-in never reads it as a verdict")
                else:
                    self.assertEqual(lines, [])

    def test_a_mutation_unit_is_never_stopped_before_its_gate_deadline(self):
        # Review rv-20261011T224950Z-e0dcac9e-f4e7 P1: the gate's 7200 s reached proof-run only;
        # ci-shard.sh still stopped the fourteen-point unit at min(3600, max(900, 3 x weight)).
        # Each mutation command's environment is applied to ci-shard.sh's own deadline line,
        # in an environment holding nothing else, for the unit's committed weight and a huge one.
        gate = m.GATE_BUDGETS[m.WORKSPACE_MUTANTS_GATE]
        engine = Path(__file__).resolve().parents[2] / "engine"
        shard = (engine / "scripts/ci-shard.sh").read_text()
        rule = shard[shard.index("UNIT_TIMEOUT_FACTOR="):shard.index("# Run argv with")]
        line = next(l.strip() for l in shard.splitlines() if l.strip().startswith('DEADLINE="'))
        weights = dict(row.split("\t")[:2] for row in
                       (engine / "scripts/lib/ci-unit-weights.tsv").read_text().splitlines()
                       if row and not row.startswith("#"))
        sys.path.insert(0, str(Path(__file__).with_name("lib")))
        try:
            import proof_evidence
        finally:
            sys.path.pop(0)
        repo = Path(__file__).resolve().parents[3]
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        calls = []
        with patch.object(r, "command", side_effect=lambda *a, **kw: calls.append(kw)):
            r.mutation_units(["mega-lander/tests/workspace-spec-fourteen.test.sh"],
                             {"RICHOS_FOURTEEN_MUTANTS": "1"}, "fourteen")
            r.mutation_units(m.MUTATION_PASS_UNITS, {"RICHOS_MUTATION_PASSES": "1"}, "workspace")
        units = [["mega-lander/tests/workspace-spec-fourteen.test.sh"], list(m.MUTATION_PASS_UNITS)]
        for kw, batch in zip(calls, units):
            self.assertEqual(kw["timeout"], gate)
            for unit in batch:
                # proof-run hands an isolated check only its recipe's named variables.
                recipe = proof_evidence.contract_for(repo, "engine " + unit)
                if recipe.get("isolation"):
                    self.assertIn("CI_SHARD_UNIT_TIMEOUT",
                                  set(recipe["environment"]) | set(recipe["external"]))
                for weight in (weights[unit], "1000000"):
                    with self.subTest(unit=unit, weight=weight):
                        env = {"PATH": os.environ["PATH"], **kw["env_extra"], "WEIGHT": weight}
                        inner = subprocess.run(["bash", "-c", rule + line + '\necho "$DEADLINE"'],
                                               env=env, capture_output=True, text=True, check=True)
                        self.assertGreaterEqual(int(inner.stdout), gate,
                                                "ci-shard.sh would stop the unit before the gate's deadline")

    def test_a_long_proof_slot_wait_never_spends_the_mutation_gates_deadline(self):
        self.mutation_admission_wait()

    def test_a_worker_wait_after_the_proof_slot_never_spends_the_mutation_deadline(self):
        self.mutation_admission_wait(inner_worker=True)

    def test_only_the_mutation_batch_names_the_nightly_state_to_go_first(self):
        # Run 20261101T104504Z-3ecb70df: the nightly's script-suites gate ran the queue tests
        # from the source tree while release.lock was held, and every fixture run there went
        # first. The build's own proof run is named on its command line, by this method only.
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        calls = []
        with patch.object(r, "command", side_effect=lambda *a, **kw: calls.append([str(x) for x in a])):
            r.mutation_units(["fixture.test.sh"], {}, "fixture")
        args = calls[0]
        self.assertEqual(args[args.index("--release-state") + 1], str(self.root / "state"))
        self.assertEqual(args[1], str(self.root / "state" / "source" / m.SCRIPTS / "proof-run.py"))

    def mutation_admission_wait(self, inner_worker=False):
        # Review rv-20261011T232800Z-6d2774ef-374f P1: the deadline's clock started at the
        # machine token, before proof-run.py waited for its proof-run slot, so a long wait in
        # that line killed a gate whose work fit. Here the REAL proof-run.py waits behind a slot
        # this test holds for longer than the whole (shortened) deadline, then runs one check of
        # one second. The gate must pass and count the wait as admission, not execution.
        budget = 20
        env, workers = self.private_budget()
        # Leave one token for the outer command. After its proof slot opens the
        # inner scheduler needs another token, which this fixture keeps occupied.
        held_workers = []
        if inner_worker:
            for token in sorted(workers.glob("token-*"))[1:]:
                fd = os.open(token, os.O_RDWR)
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                held_workers.append(fd)
        slots = self.root / "slots"
        slots.mkdir()
        (slots / "limit").write_text("1\n")
        env.update(RICHOS_PROOF_RUN_SLOTS_DIR=str(slots), RICHOS_WAITS_DIR=str(self.root / "waits"),
                   RICHOS_PROOF_RUN_DIR=str(self.root / "proof-runs"),
                   RICHOS_RUNTIME_DIR=str(self.root / "no-runtime"), RICHOS_WAITER="slot-wait-fixture")
        env.pop("RICHOS_PROOF_RUN_SLOT_HELD", None)  # this suite may itself run inside a proof run
        # The source tree's proof-run.py starts the real one with an idle CPU sample, as
        # proof-run.test.py does, so the check's own CPU admission never stands in for the slot.
        here = Path(__file__).resolve().parent
        engine_lib = here.parents[1] / "engine/scripts/lib"
        idle = {"cpu_user_percent": 5.0, "cpu_system_percent": 2.0, "cpu_idle_percent": 93.0,
                "swapout_mb_per_s": 0.0, "memory_pressure": "normal", "memory_free_percent": 80,
                "swap_used_mb": 0.0}
        state = self.root / "state"
        shim = state / "source" / m.SCRIPTS / "proof-run.py"
        shim.parent.mkdir(parents=True)
        shim.write_text("import runpy, sys\n"
                        f"sys.path.insert(0, {str(here / 'testvm')!r})\n"
                        f"import reserve\nreserve.host_sample = lambda: {idle!r}\n"
                        f"sys.path.insert(0, {str(engine_lib)!r})\n"
                        "import engine_pass\nengine_pass.is_main_checkout = lambda *a: False\n"
                        f"sys.argv = [{str(here / 'proof-run.py')!r}] + sys.argv[1:]\n"
                        "runpy.run_path(sys.argv[0], run_name='__main__')\n")
        held = os.open(slots / "slot-000", os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        waited = []

        def release_once_waited_past_the_deadline():
            try:
                guard = time.monotonic() + 120            # a hang guard only
                while not list(slots.glob("wait-*.json")) and time.monotonic() < guard:
                    time.sleep(0.05)
                waited.append(bool(list(slots.glob("wait-*.json"))))
                time.sleep(budget + 2)                     # in line for longer than the deadline
            finally:
                os.close(held)
            if inner_worker:
                try:
                    guard = time.monotonic() + 120
                    while not list((workers / "admission").glob("wait-*.json")) and time.monotonic() < guard:
                        time.sleep(0.05)
                    waited.append(bool(list((workers / "admission").glob("wait-*.json"))))
                    time.sleep(budget + 2)
                finally:
                    for fd in held_workers:
                        os.close(fd)

        releaser = threading.Thread(target=release_once_waited_past_the_deadline)
        with (self.root / "run.log").open("w") as log:
            r = m.Runner(self.root, state, env, log)
            command = r.command

            def one_second_check(*args, **kwargs):
                # The batch's selection becomes one check of one second; nothing else changes.
                Path(args[list(args).index("--commands") + 1]).write_text("cd richos/app && sleep 1\n")
                return command(*args, **kwargs)

            releaser.start()
            try:
                with patch.dict(m.GATE_BUDGETS, {m.WORKSPACE_MUTANTS_GATE: budget}), \
                        patch.object(r, "command", side_effect=one_second_check), \
                        contextlib.redirect_stdout(io.StringIO()):
                    with r.phase(m.WORKSPACE_MUTANTS_GATE):
                        r.mutation_units(["fixture.test.sh"], {}, "fixture")
            finally:
                releaser.join()
        self.assertEqual(waited, [True, True] if inner_worker else [True],
                         "proof-run waited at every held admission boundary")
        text = (self.root / "run.log").read_text()
        self.assertRegex(text, r"proof-run slot 0 on this Mac \(1 run\(s\) at once\), waited \d+ s for it")
        admission, execution = r.clocks[m.WORKSPACE_MUTANTS_GATE]
        self.assertGreaterEqual(admission, (budget + 2) * (2 if inner_worker else 1),
                                "both the proof-slot and inner worker waits are admission")
        self.assertLess(execution, budget, "the slot wait is not reported as execution")

    def test_every_gate_has_a_named_deadline(self):
        for (phase, budget), at_once in [(item, n) for item in m.GATE_BUDGETS.items()
                                         for n in (1, "all")]:
            with self.subTest(phase=phase, gates_at_once=at_once):
                r = m.Runner(self.root, self.root, {}, io.StringIO(), gates_at_once=at_once)
                r.restore_source_tree = Mock()
                def run(args, **kwargs):
                    if r.active_phase == phase:
                        self.assertEqual(kwargs["timeout"], budget)
                        raise subprocess.TimeoutExpired(args, budget)
                    return subprocess.CompletedProcess(args, 0, "", "")
                with patch.object(m, "owned_run", side_effect=run), \
                        contextlib.redirect_stdout(io.StringIO()), \
                        self.assertRaisesRegex(RuntimeError, f"{phase} timed out after {budget}s"):
                    r.gates()

    def assert_executed_gate_deadlines(self, checks_done_at_land=None, gates_at_once=1):
        """Discover phases by executing gates(), independently of the budget table."""
        r = m.Runner(self.root, self.root, {}, io.StringIO(), gates_at_once=gates_at_once)
        r.restore_source_tree = Mock()
        original_phase = r.phase
        phases, commands = set(), set()

        @contextlib.contextmanager
        def registered_phase(name):
            if name.startswith("gates/"):
                self.assertIn(name, m.GATE_BUDGETS, f"{name} has no registered deadline")
                phases.add(name)
            with original_phase(name):
                yield

        def run(args, **kwargs):
            name = r.active_phase
            if name and name.startswith("gates/"):
                self.assertEqual(kwargs.get("timeout"), m.GATE_BUDGETS[name],
                                 f"{name} did not pass its registered deadline")
                self.assertEqual(kwargs.get("admission_timeout"), r.gate_admission_limit(name))
                self.assertIsNone(kwargs.get("wall_deadline"))
                commands.add(name)
            return subprocess.CompletedProcess(args, 0, "", "")

        r.phase = registered_phase
        with patch.object(m, "owned_run", side_effect=run), \
                contextlib.redirect_stdout(io.StringIO()):
            r.gates(checks_done_at_land)
        self.assertTrue(phases)
        self.assertEqual(commands, phases)

    def test_executed_gates_have_registered_and_wired_deadlines(self):
        for at_once in (1, "all"):
            with self.subTest(gates_at_once=at_once):
                self.assert_executed_gate_deadlines(gates_at_once=at_once)
                self.assert_executed_gate_deadlines("land-proof-fixture", gates_at_once=at_once)

    def test_gate_coverage_detects_a_missing_budget_entry(self):
        budgets = dict(m.GATE_BUDGETS)
        del budgets["gates/lint-tauri"]
        with patch.object(m, "GATE_BUDGETS", budgets), \
                self.assertRaisesRegex(AssertionError, "gates/lint-tauri has no registered deadline"):
            self.assert_executed_gate_deadlines()

    def test_gate_coverage_detects_an_unwired_timeout(self):
        command = m.Runner.command

        def without_lint_timeout(runner, *args, **kwargs):
            if runner.active_phase != "gates/lint-tauri":
                return command(runner, *args, **kwargs)
            kwargs.pop("timeout", None)
            with patch.object(runner._local, "deadline", None):
                return command(runner, *args, **kwargs)

        with patch.object(m.Runner, "command", without_lint_timeout), \
                self.assertRaisesRegex(AssertionError, "gates/lint-tauri did not pass its registered deadline"):
            self.assert_executed_gate_deadlines()

    def test_cleanup_commands_have_deadlines(self):
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        r.command = Mock(side_effect=[" M fixture", None])
        with contextlib.redirect_stdout(io.StringIO()):
            r.restore_source_tree("fixture")
        self.assertEqual(len(r.command.call_args_list), 2)
        for call in r.command.call_args_list:
            self.assertEqual(call.kwargs["timeout"], m.CLEANUP_TIMEOUT)

    def test_ui_does_not_restore_files_when_group_cleanup_failed(self):
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        r.command = Mock(side_effect=m.CommandCleanupError("owned group still running"))
        r.restore_source_tree = Mock()
        with contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(RuntimeError, "owned group still running"):
            r.ui_suite()
        r.restore_source_tree.assert_not_called()

    def test_a_red_ui_suite_names_its_failed_check_and_the_reason(self):
        # Run 20260928T233221Z-56bcde43 refused the build with "home.js (exit 1, 1 failed
        # check(s))" and the run log had lost the lines that said which. The receipt carries
        # the failed check's name and message; the gate's own FAILED line must repeat them.
        receipts = self.root / "receipts"
        receipts.mkdir()
        (receipts / "home.receipt.json").write_text(json.dumps({
            "suite": "home.js", "exit": 1, "records": [{
                "suite": "home.js", "label": "The home screen", "checks": 38, "failed": 1,
                "failures": [{"check": "12  the settle deadline holds",
                              "message": "settled after 2731 ms of 1500\nexpected 1\nactual   0"}]}]}))
        (receipts / "splash.receipt.json").write_text(json.dumps({
            "suite": "splash.js", "exit": 0, "records": [{"checks": 4, "failed": 0}]}))
        red = m.Runner.red_ui_suites(receipts)
        self.assertEqual(len(red), 1, red)
        self.assertIn("home.js (exit 1, 1 failed check(s))", red[0])
        self.assertIn("12  the settle deadline holds: settled after 2731 ms of 1500", red[0])
        self.assertNotIn("expected 1", red[0], "only the message's first line belongs in the verdict")

    def ui_gate_with_a_flaky_suite(self, failures):
        """Run the real gate over the real run.js and two fake suites: `steady.js` passes and
        `flaky.js` fails its first `failures` runs. Returns (runner, log text, error or None,
        how many times each suite ran)."""
        tree = self.root / "ui-tree"
        tests = tree / m.UI_TESTS
        (tests / "lib").mkdir(parents=True)
        ui = Path(__file__).resolve().parents[1] / "ui/tests"
        for name in ("run.js", "lib/ui-sources.js", "lib/blocking-stdio.js"):
            shutil.copyfile(ui / name, tests / name)
        counts = self.root / "counts"
        counts.mkdir()
        suite = """const fs = require('fs');
const run = {check() {}};
run.check();
const counter = COUNTER;
const n = fs.existsSync(counter) ? Number(fs.readFileSync(counter, 'utf8')) : 0;
fs.writeFileSync(counter, String(n + 1));
const failed = n < FAILS ? 1 : 0;
fs.appendFileSync(process.env.RICHOS_UI_TESTS_LEDGER, JSON.stringify({suite: NAME, label: 'fixture',
  checks: 1, failed, failures: failed ? [{check: '10b  the shutter window holds',
  message: 'moved from 238ms to 353ms'}] : []}) + '\\n');
process.exit(failed);
"""
        for name, fails in (("steady.js", 0), ("flaky.js", failures)):
            (tests / name).write_text(suite.replace("COUNTER", json.dumps(str(counts / name)))
                                      .replace("FAILS", str(fails)).replace("NAME", json.dumps(name)))
        scratch = self.root / "tmp"
        scratch.mkdir()
        log = io.StringIO()
        r = m.Runner(self.root, self.root / "state",
                     {"PATH": os.environ["PATH"], "GITHUB_SHA": "a" * 40, "TMPDIR": str(scratch)}, log)
        r.ui_checkout = lambda: tree
        r.restore_source_tree = Mock()

        def direct(args, *, timeout=None, groups=None, cleanup=False, release_build=False,
                   wall_deadline=None, admission_timeout=None, **kwargs):
            out = kwargs.pop("stdout")
            kwargs.pop("stderr")
            if wall_deadline is not None:
                remaining = max(0, wall_deadline - time.monotonic())
                timeout = remaining if timeout is None else min(timeout, remaining)
            done = subprocess.run(args, timeout=timeout, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, **kwargs)
            if out is subprocess.PIPE:
                return subprocess.CompletedProcess(args, done.returncode, done.stdout, "")
            log.write(done.stdout)
            return subprocess.CompletedProcess(args, done.returncode, None, None)

        error = None
        with patch.object(m, "owned_run", side_effect=direct), patch.object(m, "UI_SHARDS", 2), \
                contextlib.redirect_stdout(io.StringIO()):
            try:
                r.ui_suite()
            except RuntimeError as raised:
                error = raised
        ran = {name: int((counts / name).read_text()) for name in ("steady.js", "flaky.js")}
        return r, log.getvalue(), error, ran

    def test_a_ui_suite_that_fails_in_the_sharded_run_and_passes_alone_lets_the_build_go_on(self):
        # Run 20261010T025551Z-f0359d9b: splash.js 10b failed under the build's own load ("the
        # shutter's window moved from 238ms to 353ms") and passed alone on the same tree, and the
        # whole build was thrown away. The gate now gives a red suite ONE attempt alone, after
        # the shards finish, as run-tests.sh does for a script suite, and quotes both results.
        r, log, error, ran = self.ui_gate_with_a_flaky_suite(failures=1)
        self.assertIsNone(error, log)
        self.assertEqual(ran, {"steady.js": 1, "flaky.js": 2}, "only the red suite runs again, once")
        retry = log[log.index("retrying it ONCE, alone"):]
        self.assertIn("flaky.js PASSED on the retry, alone", retry)
        self.assertIn("First attempt: flaky.js (exit 1, 1 failed check(s)) "
                      "[10b  the shutter window holds: moved from 238ms to 353ms]", retry)
        self.assertIn("ui-suite: 2/2 discovered suite(s) ran, all green", retry,
                      "the coverage job over every receipt is still the verdict")
        r.restore_source_tree.assert_called()

    def test_a_ui_suite_that_fails_again_alone_refuses_the_build_quoting_both_attempts(self):
        r, log, error, ran = self.ui_gate_with_a_flaky_suite(failures=2)
        self.assertIsNotNone(error, log)
        self.assertEqual(ran, {"steady.js": 1, "flaky.js": 2}, "one solo attempt, never more")
        message = str(error)
        self.assertIn("FAILED AGAIN alone", message)
        quoted = "flaky.js (exit 1, 1 failed check(s)) [10b  the shutter window holds: moved from 238ms to 353ms]"
        self.assertIn("first attempt: " + quoted, message)
        self.assertIn("solo attempt: " + quoted, message)
        self.assertIn("FAILED AGAIN on the retry, alone", log)

    def process_fixture(self):
        script = self.root / "tree.py"
        script.write_text("""import os, signal, subprocess, sys, time
from pathlib import Path
root = Path(sys.argv[1])
level = int(sys.argv[2])
signal.signal(signal.SIGTERM, signal.SIG_IGN)
(root / ('pid' + str(level))).write_text(str(os.getpid()))
if level < 2:
    subprocess.Popen([sys.executable, __file__, str(root), str(level + 1)])
while True: time.sleep(.02)
""")
        return [sys.executable, str(script), str(self.root), "0"]

    def assert_pid_gone(self, pid):
        # GONE MEANS GONE OR A ZOMBIE, READ ONCE (audit R13, 2026-09-29). This used to poll
        # `os.kill(pid, 0)` for 3 s, and that call still finds a zombie: a group member
        # whose parent died waits for launchd to reap it, which on a loaded Mac takes
        # longer than any number here. Every caller asks after cleanup has returned, and
        # m.finish_group returns only once the group is gone, so the kernel's state is
        # read once, with no wait: a survivor is still a running process at that moment.
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)],
                               capture_output=True, text=True).stdout.strip()
        if state and "Z" not in state:
            self.fail(f"owned process {pid} survived cleanup (state {state})")

    def test_an_exited_process_nobody_has_reaped_reads_gone(self):
        # A zombie is an exited process: cleanup stopped it, and only the reaping is left,
        # which launchd does when it gets round to it (audit R13, 2026-09-29).
        child = os.fork()
        if child == 0:
            os._exit(0)
        try:
            while "Z" not in subprocess.run(["ps", "-o", "stat=", "-p", str(child)],
                                            capture_output=True, text=True).stdout:
                time.sleep(.02)
            os.kill(child, 0)  # Positive evidence: the kernel still lists it.
            self.assert_pid_gone(child)
        finally:
            os.waitpid(child, 0)

    def test_parent_only_kill_leaves_descendants_but_group_cleanup_does_not(self):
        p = subprocess.Popen(self.process_fixture(), start_new_session=True)
        try:
            # The tree is three Python starts deep: wait for the fact, or for the tree to die,
            # never for a number of seconds (a loaded Mac starts Python in more than 5).
            while not (self.root / "pid2").exists() and p.poll() is None:
                time.sleep(.02)
            ids = [int((self.root / f"pid{i}").read_text()) for i in range(3)]
            p.kill()
            p.wait()  # SIGKILL is certain; only the kernel's time is left
            for pid in ids[1:]:
                os.kill(pid, 0)  # Positive evidence: parent-only kill left both alive.
            m.finish_group(p)
            for pid in ids:
                self.assert_pid_gone(pid)
        finally:
            m.finish_group(p)

    def test_real_timeout_escalates_and_preserves_unrelated_process(self):
        sentinel = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"],
                                    start_new_session=True)
        try:
            with (self.root / "log").open("w") as log:
                # Its own worker budget: the wall bound below is about cleanup, not the queue.
                r = m.Runner(self.root, self.root, self.private_budget()[0], log)
                start = time.monotonic()
                with self.assertRaisesRegex(RuntimeError, "timed out after 1s"):
                    r.command(*self.process_fixture(), cwd=self.root, timeout=1)
                # The supervisor gives EXIT traps eight seconds to clean up.
                # Bound this by the caller's complete cleanup allowance rather
                # than the former, shorter grace period.
                # load-bound: cleanup hang guard under the private token budget; pid removal is the verdict.
                self.assertLess(time.monotonic() - start,
                                1 + m.TERM_GRACE + 2 * m.KILL_GRACE + 2)
            for i in range(3):
                self.assert_pid_gone(int((self.root / f"pid{i}").read_text()))
            self.assertIsNone(sentinel.poll())
        finally:
            sentinel.kill()
            sentinel.wait()  # SIGKILL is certain; only the kernel's time is left

    def test_a_release_candidate_requires_the_new_user_walk_too(self):
        # Review rv-20261021T173525Z-f1f16a31-356b: only `build` wrote the requirement into the
        # plan, so a `release` candidate skipped the walk and publish never asked for it.
        r = self.runner()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("release")
        plan = json.loads((self.root / "plan.json").read_text())
        self.assertIs(plan.get("new_user_walk_required"), True)
        self.assertNotIn("screen_suites_required", plan, "release keeps its own on-screen gate policy")

    def test_only_release_reaches_publisher(self):
        r = self.runner()
        r.perform("release")
        r.runtime.assert_called_once()
        r.gates.assert_called_once()
        args = r.command.call_args.args
        self.assertEqual(args[2], "build")
        # The publisher is the step that signs, notarizes and signs the updater manifest.
        self.assertIs(r.command.call_args.kwargs["credentials"], True)
        self.assertEqual(r.plan.call_count, 2)
        self.assertEqual(r.changelog_prepared[0][0], "v1.2.0-nightly.20260916.1")
        self.assertNotIn("published_reported", r.__dict__)

    def test_only_the_build_step_is_registered_with_the_cpu_guard_as_a_release_build(self):
        # Run 20260928T190111Z-40a16163: every gate passed, then the CPU guard's 10-second
        # rule stopped rustc in the build step. The build step's supervisor carries the
        # release-build role (cpu_guard.BUILD_WINDOW); no gate's does.
        for command in ("release", "build"):
            with self.subTest(command=command):
                r = self.runner()
                r.env = {"RICHOS_NIGHTLY_RUN_ID": "fixture-run-id"}
                if command == "build":
                    r.command = Mock(side_effect=lambda *a, **k: self.write_candidate(
                        Path(a[a.index("--out") + 1])))
                with contextlib.redirect_stdout(io.StringIO()):
                    r.perform(command)
                self.assertIs(r.command.call_args.kwargs.get("release_build"), True)
        seen = []
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        with patch.object(m, "owned_run", side_effect=lambda args, **kwargs: seen.append(kwargs) or
                          subprocess.CompletedProcess(args, 0, "", "")):
            r.command("cargo", "test")
            r.command("cargo", "build", release_build=True)
        self.assertNotIn("release_build", seen[0])
        self.assertIs(seen[1]["release_build"], True)
        launched = []
        def popen(argv, **kwargs):
            launched.append(argv)
            raise OSError("fixture stops before anything starts")
        with patch.object(m.subprocess, "Popen", side_effect=popen):
            for flag in (True, False):
                with self.assertRaises(OSError):
                    m.owned_run(["cargo", "build"], release_build=flag)
        role = launched[0].index("--guard-role")
        self.assertEqual(launched[0][role:role + 2], ["--guard-role", "release-build"])
        self.assertLess(role, launched[0].index("--"))
        self.assertNotIn("--guard-role", launched[1])

    # ── --gates-passed-in: resume after the gates (run 20260928T190111Z-40a16163) ─────────
    RESUMED = "20260928T190111Z-40a16163"
    SOURCE = "9fbf4332b47093be6539dac4b898f2e754eaa78b"

    DEPENDENCIES = "d" * 64

    def recorded_run(self, verdicts=None, at_once=2, grade="release", reached_recheck=True,
                     inside=(), suites_run=None, suites_commit=None, dependencies=DEPENDENCIES,
                     finished=True):
        """A run log shaped like the coordinator writes it, and its script-suites record. A run
        that announced its build ends, as a finished one does, with its phase timings."""
        verdicts = verdicts or {}
        lines = [f"Gates at once: {at_once} (--gates-at-once {at_once}, chosen by fixture)",
                 "=== phase fetch begins ===", "=== phase fetch ends: 1.0s ===", f"Source: {self.SOURCE}"]
        for gate in m.GATE_NAMES:
            verdict = verdicts.get(gate, "PASSED")
            if verdict == "SKIPPED":
                lines += [f"SKIPPED {gate}: the land already ran it"] + ([f"  SKIPPED {gate}"] if at_once != 1 else [])
                continue
            lines += [f"=== phase {gate} begins ===", "gate output",
                      *(inside if gate == "gates/script-suites" else ()),
                      f"=== phase {gate} ends: 1.0s ==="]
            if verdict is None:
                lines.pop()   # the section never ended: this gate recorded nothing
            elif at_once != 1:
                lines.append(f"  {verdict} {gate} {'in' if verdict == 'PASSED' else 'after'} 1.0s")
        if dependencies:
            lines.append(f"Installed dependencies: {dependencies}")
        if reached_recheck:
            # grade None: the run stopped AT plan-recheck, before it said which build it was.
            lines += ["=== phase plan-recheck begins ===", "=== phase plan-recheck ends: 5.0s ==="]
            lines += (["Building and publishing v1.2.0-nightly.20260928.28..."] if grade == "release"
                      else ["Building v1.2.0-nightly.20260928.28..."] if grade == "build" else [])
            if grade and finished:
                lines += [f"phase timings for run {self.RESUMED}:", "  build : 3.0s"]
        logs = self.root / "state" / "logs"
        logs.mkdir(parents=True, exist_ok=True)
        (logs / f"{self.RESUMED}.log").write_text(
            "".join(f"[2026-09-28T19:01:11.429Z] {line}\n" for line in lines))
        (self.root / "state" / m.SUITE_RESULTS).write_text(json.dumps(
            {"run_id": suites_run or self.RESUMED, "commit": suites_commit or self.SOURCE, "suites": []}))

    def test_a_run_whose_gates_all_passed_is_built_without_running_any_gate(self):
        self.recorded_run()
        r = self.runner()
        r.checkout = Mock(return_value=self.SOURCE)
        (self.root / "plan.json").write_text("{}")
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("release", gates_passed_in=self.RESUMED)
        r.gates.assert_not_called()
        r.checkout.assert_called_once_with(self.SOURCE)       # that run's commit, not main's tip
        ancestry, build = r.command.call_args_list
        self.assertEqual(ancestry.args[:4], ("git", "merge-base", "--is-ancestor", self.SOURCE))
        self.assertEqual(build.args[2], "build")
        self.assertIs(build.kwargs["release_build"], True)
        plan = json.loads((self.root / "plan.json").read_text())
        self.assertEqual(plan["gates_passed_in"], {"run_id": self.RESUMED, "source_commit": self.SOURCE})
        self.assertEqual(plan["checks_skipped"], sorted(m.GATE_NAMES))
        self.assertEqual(plan["script_suites"]["run_id"], self.RESUMED)

    def test_a_pass_is_reused_only_where_the_installed_dependencies_are_the_ones_it_ran_against(self):
        # Codex hunt part 2, finding 11, second reuse path: a saved pass certifies the
        # dependencies it ran against (node_modules, browsers, toolchain), not only the commit.
        cases = {
            "the dependencies changed": (self.DEPENDENCIES, "e" * 64, "differ"),
            "the run recorded none": (None, self.DEPENDENCIES, "recorded no identity"),
            "they cannot be read now": (self.DEPENDENCIES, None, "cannot be read"),
        }
        for name, (recorded, now, why) in cases.items():
            with self.subTest(name):
                self.recorded_run(dependencies=recorded)
                r = self.runner()
                r.installed_dependencies_digest = Mock(return_value=now)
                r.checkout = Mock(return_value="main-tip")
                (self.root / "plan.json").write_text("{}")
                out = io.StringIO()
                with contextlib.redirect_stdout(out):
                    r.perform("release", gates_passed_in=self.RESUMED)
                r.gates.assert_called_once()                   # the gates run
                r.checkout.assert_called_once_with(None)       # on main's tip, not the old commit
                self.assertIn("Gates run", out.getvalue())
                self.assertIn(why, out.getvalue())
        # Where they match, the pass is reused and says the dependencies are the same.
        self.recorded_run()
        r = self.runner()
        r.checkout = Mock(return_value=self.SOURCE)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            r.perform("release", gates_passed_in=self.RESUMED)
        r.gates.assert_not_called()
        self.assertIn("installed dependencies are the ones they ran against", out.getvalue())

    def test_a_run_that_runs_the_gates_records_the_dependencies_they_ran_against(self):
        r = self.runner()
        r.log = io.StringIO()
        r.gates.return_value = None
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("release")
        self.assertIn(f"Installed dependencies: {self.DEPENDENCIES}", r.log.getvalue())

    def test_a_run_whose_gates_did_not_all_pass_is_refused_before_anything_runs(self):
        cases = {
            "a gate failed": dict(verdicts={"gates/lint-tauri": "FAILED"}, reached_recheck=False),
            "a gate was stopped": dict(verdicts={"gates/ui-suite": "STOPPED"}, reached_recheck=False),
            "a gate was skipped": dict(verdicts={m.LAND_PROVEN_GATE: "SKIPPED"}),
            "a gate never recorded a pass": dict(verdicts={"gates/privacy-sweep": None}),
            "passes forged into a run that failed": dict(reached_recheck=False),
            "a build run reused by release": dict(grade="build"),
            "the suite record is another run's": dict(suites_run="20260928T180049Z-bed5009b"),
            "the suite record is another commit's": dict(suites_commit="0" * 40),
        }
        for name, shape in cases.items():
            with self.subTest(name):
                self.recorded_run(**shape)
                r = self.runner()
                with self.assertRaises(ValueError), contextlib.redirect_stdout(io.StringIO()):
                    r.perform("release", gates_passed_in=self.RESUMED)
                r.checkout.assert_not_called()
                r.gates.assert_not_called()
                r.command.assert_not_called()

    def test_only_the_coordinators_own_lines_count_and_one_at_a_time_runs_count_too(self):
        # A suite printing a verdict-shaped line inside its own section is not a verdict.
        self.recorded_run(inside=("  FAILED gates/core-tests after 0.0s: a fixture",
                                  "Source: " + "1" * 40))
        r = self.runner()
        self.assertEqual(r.accept_passed_gates(self.RESUMED, "release")["source_commit"], self.SOURCE)
        self.recorded_run(at_once=1)
        self.assertEqual(r.accept_passed_gates(self.RESUMED, "release")["source_commit"], self.SOURCE)
        self.recorded_run(grade="build")
        self.assertEqual(r.accept_passed_gates(self.RESUMED, "build")["source_commit"], self.SOURCE)
        for bad in ("", "../x", "20260928T190111Z-40a1616"):
            with self.assertRaisesRegex(ValueError, "run id"):
                r.accept_passed_gates(bad, "release")

    def test_a_build_reuses_a_run_whose_gates_all_passed_and_which_stopped_at_plan_recheck(self):
        # Run 20261014T135757Z-c7955224: every gate passed on 4f80e5322, then GitHub refused one
        # `ls-remote` in plan-recheck, and `build --gates-passed-in` called it "a unknown run".
        self.recorded_run(grade=None)
        r = self.runner()
        self.assertEqual(r.accept_passed_gates(self.RESUMED, "build")["source_commit"], self.SOURCE)
        r.checkout = Mock(return_value=self.SOURCE)
        (self.root / "plan.json").write_text("{}")
        (self.root / "state" / "releases" / "v1.2.0-nightly.20260916.1").mkdir(parents=True)
        (self.root / "state" / "releases" / "v1.2.0-nightly.20260916.1" / "candidate.json").write_text(
            json.dumps({"info": self.CANDIDATE_INFO}))
        r.record_run, r.needs_gui_proof, r.print_candidate = Mock(), Mock(return_value=False), Mock()
        r.env["RICHOS_NIGHTLY_RUN_ID"] = "20261014T160000Z-00000000"
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("build", gates_passed_in=self.RESUMED)
        r.gates.assert_not_called()
        r.checkout.assert_called_once_with(self.SOURCE)
        self.assertEqual(r.command.call_args_list[-1].args[2], "build")
        # `release` still reuses only a run that said it was a release.
        with self.assertRaisesRegex(ValueError, "unknown run"):
            r.accept_passed_gates(self.RESUMED, "release")
        # And a run that stopped at plan-recheck with a gate that did not pass is still refused.
        self.recorded_run(grade=None, verdicts={"gates/privacy-sweep": None})
        with self.assertRaisesRegex(ValueError, "no pass recorded"):
            r.accept_passed_gates(self.RESUMED, "build")

    def reused_in_the_run(self, gate, source_commit, evidence_run="20260928T180000Z-aaaaaaaa"):
        """Rewrite `gate`'s verdict in the recorded run as the REUSED line a build writes,
        naming a real evidence record of an actual pass on `source_commit`."""
        library = str(Path(m.__file__).parent / "lib")
        if library not in sys.path:
            sys.path.insert(0, library)
        from nightly_gate_evidence import GateEvidence
        store = GateEvidence(self.root / "state" / "gate-evidence", evidence_run,
                             lambda: None, lambda _: None)
        store.record(gate, {"source_commit": source_commit, "inputs_sha256": "0" * 64}, "passed", "green")
        record = store.selected[gate]
        log = self.root / "state" / "logs" / f"{self.RESUMED}.log"
        lines = log.read_text().splitlines(keepends=True)
        reused = (f"[2026-09-28T19:01:11.429Z] REUSED {gate}: actual pass in {record['run_id']} "
                  f"({record['record']}); source, dependencies and execution inputs match\n")
        at = next(i for i, l in enumerate(lines) if f"PASSED {gate} in" in l)
        lines[at] = reused
        log.write_text("".join(lines))

    def test_stable_counts_a_reused_gate_only_when_its_evidence_is_a_pass_on_the_same_source(self):
        gate = "gates/updater-tests"
        self.recorded_run(grade="build")
        self.reused_in_the_run(gate, self.SOURCE)
        r = self.runner()
        self.assertEqual(r.accept_passed_gates(self.RESUMED, "stable")["source_commit"], self.SOURCE)
        # Evidence of a pass on another commit does not count.
        self.recorded_run(grade="build")
        self.reused_in_the_run(gate, "0" * 40, "20260928T180100Z-bbbbbbbb")
        with self.assertRaisesRegex(ValueError, "no pass recorded for gates/updater-tests"):
            r.accept_passed_gates(self.RESUMED, "stable")

    NIGHTLY = "v1.2.0-nightly.20260928.28"

    def stable_runner(self, source_commit=None):
        """A Runner whose `stable_plan` resolves NIGHTLY to `source_commit` (SOURCE by default)."""
        r = self.runner()
        r.summary = Mock()
        r.stable_plan = Mock(return_value=(self.root / "stable-plan.json", {
            "tag": "v1.2.0", "version": "1.2.0", "source_commit": source_commit or self.SOURCE}))
        r.env["RICHOS_NIGHTLY_RUN_ID"] = "20261019T120000Z-0000000f"
        r.vm_boot_proof = Mock(return_value=None)
        r.new_user_walk = Mock(return_value=None)
        def completed(out):
            # nightly.py copies the plan it was given into the candidate's info.
            plan_file = r.stable_plan.return_value[0]
            plan = json.loads(plan_file.read_text()) if plan_file.exists() else {}
            info = {**self.CANDIDATE_INFO, **r.stable_plan.return_value[1], **plan,
                    "run_id": r.env["RICHOS_NIGHTLY_RUN_ID"], "channel": "stable"}
            out.mkdir(parents=True, exist_ok=True)
            (out / "candidate.json").write_text(json.dumps({"info": info}))
            return COMPLETED_BUILD(r, out)
        r.completed_build = completed
        return r

    def test_a_published_stable_ends_by_asking_for_its_changelog_entry_and_mains_bump(self):
        # CEO, 2026-10-19: "Can I assume that because v1.2.0 stable has now been published,
        # the next nightly version is automatically guaranteed to NOT start with
        # "1.2.0-nightly"?" and 2026-10-20: a worker writes, the release command does not. So
        # the stable run's last step asks the lead for both, as a stable.
        self.recorded_run(grade="build")
        r = self.stable_runner()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        self.assertEqual(r.changelog_prepared[0][0], "v1.2.0")
        self.assertNotIn("published_reported", r.__dict__)
        # A dry run publishes nothing, so it asks for nothing.
        r = self.stable_runner()
        r.describe_stable = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED,
                      dry_run=True)
        self.assertNotIn("published_reported", r.__dict__)

    def test_only_successfully_publishing_stable_releases_the_nightly_log(self):
        r = self.runner()
        marker = r.state / "promoted-nightlies" / self.NIGHTLY
        info = {"channel": "stable", "promoted_from": self.NIGHTLY}
        r.command.side_effect = subprocess.CalledProcessError(1, "finish")
        with self.assertRaises(subprocess.CalledProcessError):
            r.finish_candidate(info, self.root / "out")
        self.assertFalse(marker.exists())
        r.command.side_effect = None
        r.finish_candidate(info, self.root / "out")
        self.assertTrue(marker.is_file())

    def test_cli_stable_can_rerun_gates_screenlessly_then_boot_the_signed_bundle(self):
        r = self.stable_runner()
        r.state.mkdir(parents=True, exist_ok=True)
        receipt = {"commit": self.SOURCE, "suites": [{"name": "gui-boot.test.sh", "state": "gap"}]}
        r.gates.return_value = receipt
        argv = ["nightly-local.py", "stable", "--from-nightly", self.NIGHTLY, "--state-dir", str(r.state),
                "--no-host-screen", "--rerun-gates", "--gates-at-once", "1"]
        with patch.object(sys, "argv", argv), patch.dict(os.environ, {}, clear=True), \
                patch.object(m.platform, "system", return_value="Darwin"), \
                patch.object(m.platform, "machine", return_value="arm64"), \
                patch.object(m, "local_environment", return_value=(r.env, {})), \
                patch.object(m, "exclusive", return_value=contextlib.nullcontext()), \
                patch.object(m, "TimestampedLog", return_value=contextlib.nullcontext(io.StringIO())), \
                patch.object(m, "Runner", return_value=r), contextlib.redirect_stdout(io.StringIO()):
            m.main()
        r.gates.assert_called_once_with(no_host_screen=True)
        r.vm_boot_proof.assert_called_once_with(r.env["RICHOS_NIGHTLY_RUN_ID"])
        plan = json.loads(r.stable_plan.return_value[0].read_text())
        self.assertEqual(plan["script_suites"], receipt)
        self.assertTrue(plan["no_host_screen"])
        self.assertTrue(plan["screen_suites_required"])

    def test_stable_recovers_the_published_nightly_gate_seals_without_a_log(self):
        from nightly_gate_evidence import GateEvidence

        r = self.stable_runner()
        identity = {"source_commit": self.SOURCE, "inputs_sha256": "e" * 64}
        store = GateEvidence(r.state / "gate-evidence", self.RESUMED,
                             lambda: identity, lambda _: None)
        suites = {"commit": self.SOURCE, "run_id": self.RESUMED, "build": "desktop", "suites": []}
        for name in m.GATE_NAMES:
            if name != "gates/release-smoke":
                artifacts = {"script_suites": suites} if name == "gates/script-suites" else None
                store.record(name, identity, "passed", f"{name} passed\n", artifacts)
        nightly = {"run_id": self.RESUMED, "build_commit": "a" * 40, "gates": store.selected}
        checker_sha = "b" * 40
        proof = r.gui_proof_path(self.RESUMED)
        proof.parent.mkdir(parents=True)
        proof.write_text("richos-gui-proof 1\nsuite=shipped-bundle-boot\nresult=pass\n"
                         f"commit={nightly['build_commit']}\ngui-boot_commit={checker_sha}\n"
                         "front-door_exit=0\ngui-boot_exit=0\n")
        r.only_the_checker_changed = Mock(return_value=True)
        r.stable_plan.return_value[1]["promoted_nightly_proof"] = nightly
        with self.assertRaises(m.MissingNightlyBuildLog) as missing:
            r.run_that_built(self.NIGHTLY)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, missing_nightly_log=str(missing.exception))
        r.gates.assert_not_called()
        self.assertEqual(set(r.skipped), set(m.GATE_NAMES) - {"gates/release-smoke"})
        self.assertEqual(sum(call.args[2] == "release-smoke" for call in r.command.call_args_list), 1)
        self.assertEqual([c.args for c in r.only_the_checker_changed.call_args_list],
                         [(checker_sha, [self.SOURCE])] * 2)
        self.assertEqual(r.vm_boot_proof.call_args.args, (r.env["RICHOS_NIGHTLY_RUN_ID"],))
        self.assertEqual(r.vm_boot_proof.call_args.kwargs["checker"].name, "checker")
        self.assertTrue(any(c.args[:4] == ("git", "worktree", "add", "--detach")
                            for c in r.command.call_args_list))
        self.assertTrue(any(c.args[:4] == ("git", "worktree", "remove", "--force")
                            for c in r.command.call_args_list))
        r.new_user_walk.assert_called_once()
        plan = json.loads(r.stable_plan.return_value[0].read_text())
        self.assertTrue(plan["screen_suites_required"])
        self.assertEqual(plan["script_suites"], suites)
        self.assertEqual(set(plan["gate_evidence"]), set(store.selected))
        self.assertTrue(all(entry["status"] == "reused" for entry in plan["gate_evidence"].values()))

        # A syntactically valid pass with a new sidecar digest is still not the
        # pass the released nightly sealed.
        receipt = Path(store.selected["gates/core-tests"]["record"])
        altered = json.loads(receipt.read_text())
        altered["created_ns"] += 1
        receipt.write_text(json.dumps(altered))
        receipt.with_suffix(".sha256").write_text(m.hashlib.sha256(receipt.read_bytes()).hexdigest() + "\n")
        with self.assertRaisesRegex(ValueError, "does not match its published seal"):
            r.recover_stable_gates(nightly, self.SOURCE)

    def test_stable_resume_reuses_the_checker_selected_at_build(self):
        self.recorded_run(grade="build")
        r = self.stable_runner()
        nightly = {"run_id": self.RESUMED, "build_commit": "a" * 40}
        checker_sha = "c" * 40
        proof = r.gui_proof_path(self.RESUMED)
        proof.parent.mkdir(parents=True)
        proof.write_text("richos-gui-proof 1\nsuite=shipped-bundle-boot\nresult=pass\n"
                         f"commit={nightly['build_commit']}\ngui-boot_commit={checker_sha}\n"
                         "front-door_exit=0\ngui-boot_exit=0\n")
        r.only_the_checker_changed = Mock(return_value=True)
        r.stable_plan.return_value[1]["promoted_nightly_proof"] = nightly
        r.vm_boot_proof.return_value = "first boot failed"
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(RuntimeError, "first boot failed"):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        self.assertEqual(r.vm_boot_proof.call_args.kwargs["checker"].name, "checker")

        run = r.env["RICHOS_NIGHTLY_RUN_ID"]
        out, info = r.load_candidate(run)
        (out / f"RichOS-{info['version']}-macos-aarch64.zip").touch()
        proof.unlink()
        resumed = self.runner()
        resumed.source.mkdir(parents=True, exist_ok=True)
        resumed.require_clean_dedicated_source = Mock()
        resumed.restore_build_commit = Mock()
        resumed.only_the_checker_changed = Mock(return_value=True)
        resumed.require_gui_proof = Mock(side_effect=[ValueError("outstanding"), None])
        resumed.require_new_user_walk = Mock()
        resumed.vm_boot_proof = Mock(return_value=None)
        with contextlib.redirect_stdout(io.StringIO()):
            resumed.perform("resume-proofs", run_id=run)
        resumed.restore_build_commit.assert_called_once_with(info)
        self.assertEqual(resumed.vm_boot_proof.call_args.args, (run,))
        self.assertEqual(resumed.vm_boot_proof.call_args.kwargs.get("checker", resumed.source).name, "checker")
        resumed.command.assert_any_call("git", "worktree", "add", "--detach",
                                        resumed.vm_boot_proof.call_args.kwargs["checker"], checker_sha,
                                        cwd=resumed.repo)

    def test_stable_reuses_the_gates_of_the_run_that_built_the_promoted_nightly(self):
        # CEO, 2026-10-19: "what fucking checks are there needed if ALL OF THE FUCKING CHECKS
        # HAD BEEN ALREADY PREVIOUSLY DONE FOR THAT NIGHTLY VERSION?" Nightly 65's run passed
        # every gate on the very commit `stable` rebuilds; the rebuild runs none of them again.
        for grade in ("build", "release"):
            with self.subTest(grade):
                self.recorded_run(grade=grade)
                r = self.stable_runner()
                with contextlib.redirect_stdout(io.StringIO()):
                    r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
                r.gates.assert_not_called()
                self.assertEqual(r.checkout.call_args_list[-1].args, (self.SOURCE,))
                r.preflight.assert_called_once()
                r.runtime.assert_called_once()
                build = r.command.call_args_list[-1]
                self.assertEqual(build.args[2], "build")
                self.assertNotIn("finish", [c.args[2] for c in r.command.call_args_list])
                self.assertIs(build.kwargs["release_build"], True)
                self.assertEqual(sorted(r.skipped), sorted(m.GATE_NAMES))
        # A later run replacing the suite record is no reason to refuse: stable never reads it.
        self.recorded_run(grade="build", suites_run="20261019T000000Z-00000000")
        r = self.stable_runner()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        r.gates.assert_not_called()

    def test_the_rebuilt_stable_bundle_boots_in_the_test_vm_before_it_is_published(self):
        # Review rv-20261018T233835Z-9bcfb492-597f#1: stable ran `nightly.py run`, build and
        # publish in one motion, so the bundle every stable user installs was published
        # without the VM boot proof the nightly's own bundle had. It is a new artifact
        # (another version, signed again): built, booted in the test VM, then published.
        self.recorded_run(grade="build")
        r = self.stable_runner()
        order = []
        r.command.side_effect = lambda *a, **k: order.append(str(a[2]))
        r.vm_boot_proof.side_effect = lambda run: order.append(f"boot {run}")
        # And walked as a new user, as every new candidate is: the dead ends of 2026-10-21 were
        # on stable 1.2.1 (review rv-20261021T173525Z-f1f16a31-356b).
        r.new_user_walk.side_effect = lambda run, out, info: order.append(
            f"walk {run} {info.get('new_user_walk_required')}")
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        self.assertEqual(order, ["build", "boot 20261019T120000Z-0000000f", "walk 20261019T120000Z-0000000f True"])
        pointer = json.loads(r.run_pointer("20261019T120000Z-0000000f").read_text())
        self.assertEqual(pointer["out"], str(r.state / "releases" / "v1.2.0"))
        # A boot that was not proven publishes nothing and asks for nothing.
        r = self.stable_runner()
        r.vm_boot_proof.return_value = "THE CANDIDATE IS BUILT, AND ITS BOOT WAS NOT PROVEN"
        with self.assertRaisesRegex(RuntimeError, "v1.2.0 IS NOT PUBLISHED. THE CANDIDATE IS BUILT"), \
                contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        self.assertNotIn("finish", [str(c.args[2]) for c in r.command.call_args_list])
        self.assertNotIn("published_reported", r.__dict__)

    def test_stable_refuses_the_gates_of_another_source_a_failed_run_or_changed_dependencies(self):
        # Another commit's pass proves nothing about this one: refused after the plan names
        # the nightly's commit, before any checkout of it, gate or build.
        self.recorded_run(grade="build")
        r = self.stable_runner(source_commit="1" * 40)
        with self.assertRaisesRegex(ValueError, "prove nothing"), contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        self.assertEqual(r.checkout.call_args_list, [unittest.mock.call()])   # main only
        r.gates.assert_not_called()
        r.command.assert_not_called()
        # A run whose gates did not all pass, or that never said what it built, is refused
        # before anything runs at all.
        cases = {
            "a gate failed": dict(grade="build", verdicts={"gates/lint-tauri": "FAILED"},
                                  reached_recheck=False),
            "a gate never recorded a pass": dict(grade="build", verdicts={"gates/privacy-sweep": None}),
            "a gate was skipped": dict(grade="build", verdicts={m.LAND_PROVEN_GATE: "SKIPPED"}),
            "it never said which build it was": dict(grade=None),
        }
        for name, shape in cases.items():
            with self.subTest(name):
                self.recorded_run(**shape)
                r = self.stable_runner()
                with self.assertRaises(ValueError), contextlib.redirect_stdout(io.StringIO()):
                    r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
                r.checkout.assert_not_called()
                r.gates.assert_not_called()
                r.command.assert_not_called()
        # Changed dependencies: refused, never a silent rerun of every gate.
        self.recorded_run(grade="build")
        r = self.stable_runner()
        r.installed_dependencies_digest = Mock(return_value="e" * 64)
        with self.assertRaisesRegex(ValueError, "differ"), contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED)
        r.checkout.assert_not_called()
        r.gates.assert_not_called()
        r.command.assert_not_called()

    def write_log(self, run_id, lines):
        logs = self.root / "state" / "logs"
        logs.mkdir(parents=True, exist_ok=True)
        (logs / f"{run_id}.log").write_text(
            "".join(f"[2026-10-18T17:09:33.021Z] {line}\n" for line in lines))

    def test_stable_finds_the_run_that_built_the_nightly_by_itself(self):
        # Nightly 65's promotion: run 20261018T154953Z-c752908c had to be dug out of the
        # logs by hand to pass as --gates-passed-in. The run that says it built the nightly
        # is found by its own lines, for a build and for a release alike.
        for grade in ("build", "release"):
            with self.subTest(grade):
                self.recorded_run(grade=grade)
                self.assertEqual(self.runner().run_that_built(self.NIGHTLY), self.RESUMED)
        # Lines inside a gate's section are a suite's output, not the run's: a fixture that
        # prints the same words names no run. Neither does a run that built another nightly.
        self.write_log("20261018T000000Z-0000000a", [
            "=== phase gates/script-suites begins ===", f"Building {self.NIGHTLY}...",
            "=== phase gates/script-suites ends: 1.0s ==="])
        self.write_log("20261018T000000Z-0000000b", ["Building v1.2.0-nightly.20260928.27..."])
        self.assertEqual(self.runner().run_that_built(self.NIGHTLY), self.RESUMED)
        # And the run found is refused or reused exactly as a named one: its gates are what
        # `stable` skips, with every check of --gates-passed-in.
        r = self.stable_runner()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY,
                      gates_passed_in=r.run_that_built(self.NIGHTLY))
        r.gates.assert_not_called()
        self.assertEqual(sorted(r.skipped), sorted(m.GATE_NAMES))

    def test_stable_stops_when_no_single_run_on_this_mac_built_the_nightly(self):
        # Never a silent rerun of the gates: no run found says so and stops.
        self.write_log("20261018T000000Z-0000000b", ["Building v1.2.0-nightly.20260928.27..."])
        with self.assertRaisesRegex(ValueError, "no run log .* says it built v1\\.2\\.0-nightly\\.20260928\\.28,"):
            self.runner().run_that_built(self.NIGHTLY)

        self.recorded_run(grade="build")
        self.write_log("20261018T000000Z-0000000c", [f"Building and publishing {self.NIGHTLY}...",
                                                     "phase timings for run 20261018T000000Z-0000000c:"])
        with self.assertRaisesRegex(ValueError, "2 runs say they built"):
            self.runner().run_that_built(self.NIGHTLY)

    def test_completed_build_is_reusable_when_its_later_notes_dispatch_failed(self):
        self.write_log(self.RESUMED, [f"Building {self.NIGHTLY}...",
                       f"Candidate built: {self.NIGHTLY} at {'b' * 40}",
                       "release job could not be dispatched"])
        self.assertEqual(self.runner().run_that_built(self.NIGHTLY), self.RESUMED)

    def test_a_failed_stopped_or_merely_announced_build_never_supplies_the_builder(self):
        # Verification reliability PRD A13: one run that announced the tag was taken as its
        # builder whether or not it finished. A build that failed after its announcement, was
        # stopped, or is still going has built nothing; its gates are not reused on its say.
        cases = {
            "failed in the build": [f"Building {self.NIGHTLY}...", "=== phase build begins ===",
                                    "nightly: make-release.sh failed (exit 1)"],
            "stopped": [f"Building and publishing {self.NIGHTLY}...", "=== phase build begins ===",
                        "nightly: stopped by SIGTERM"],
            "merely announced": [f"Building {self.NIGHTLY}..."],
        }
        for name, lines in cases.items():
            with self.subTest(name):
                shutil.rmtree(self.root / "state" / "logs", ignore_errors=True)
                self.write_log("20261018T000000Z-0000000e", lines)
                with self.assertRaisesRegex(ValueError, "none of them finished building it"):
                    self.runner().run_that_built(self.NIGHTLY)
                # Nor beside another unfinished attempt: two failures are no builder either.
                self.write_log("20261018T000000Z-0000000f", [f"Building {self.NIGHTLY}..."])
                with self.assertRaisesRegex(ValueError, "2 run\\(s\\) announced .* none of them finished"):
                    self.runner().run_that_built(self.NIGHTLY)
        # The run that finished is still found by itself, beside an attempt that did not.
        self.recorded_run(grade="build")
        self.assertEqual(self.runner().run_that_built(self.NIGHTLY), self.RESUMED)
        # A summary written inside a gate's section is a suite's output, not the run finishing.
        shutil.rmtree(self.root / "state" / "logs")
        self.write_log("20261018T000000Z-0000000e", [
            f"Building {self.NIGHTLY}...", "=== phase gates/ui-suite begins ===",
            "phase timings for run manual:", "=== phase gates/ui-suite ends: 1.0s ==="])
        with self.assertRaisesRegex(ValueError, "none of them finished building it"):
            self.runner().run_that_built(self.NIGHTLY)

    def test_stable_finds_the_retry_that_built_the_nightly_beside_the_attempt_that_failed(self):
        # The announcement precedes the publisher's reservation of the version, so an attempt
        # that failed before it leaves the tag free and its retry announces the same tag
        # (review rv-20261019T004500Z-9d645b07-4e4f). Only the retry finished building.
        self.write_log("20261018T000000Z-0000000c", [
            f"Building and publishing {self.NIGHTLY}...", "=== phase build begins ===",
            "=== phase build ends: 3.0s ==="])
        self.recorded_run(grade="release")
        with (self.root / "state" / "logs" / f"{self.RESUMED}.log").open("a") as log:
            log.write(f"[2026-09-28T19:01:11.429Z] phase timings for run {self.RESUMED}:\n")
        self.assertEqual(self.runner().run_that_built(self.NIGHTLY), self.RESUMED)
        # Two that both finished are still two builders: named by hand, never guessed.
        self.write_log("20261018T000000Z-0000000d", [
            f"Building {self.NIGHTLY}...", "phase timings for run 20261018T000000Z-0000000d:"])
        with self.assertRaisesRegex(ValueError, "3 runs say they built"):
            self.runner().run_that_built(self.NIGHTLY)

    def test_his_words_reach_the_stable_plan(self):
        r = self.runner()
        plan = self.root / "state" / "stable-plan.json"
        plan.parent.mkdir(parents=True, exist_ok=True)
        plan.write_text(json.dumps({"tag": "v1.2.0"}))
        r.stable_plan(self.NIGHTLY, "his sentence, verbatim")
        argv = [str(a) for a in r.command.call_args.args]
        self.assertEqual(argv[2:8], ["stable-plan", "--from-nightly", self.NIGHTLY,
                                     "--ceo-words", "his sentence, verbatim", "--output"])
        r.stable_plan(self.NIGHTLY)
        self.assertNotIn("--ceo-words", [str(a) for a in r.command.call_args.args])
        self.recorded_run(grade="build")
        r = self.stable_runner()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("stable", from_nightly=self.NIGHTLY, gates_passed_in=self.RESUMED,
                      ceo_words="his sentence, verbatim")
        r.stable_plan.assert_called_once_with(self.NIGHTLY, "his sentence, verbatim")

    DENIED = ("git@github.com: Permission denied (publickey).\n"
              "fatal: Could not read from remote repository.\n")

    def fetching(self, *outcomes):
        """A Runner whose `git fetch` meets `outcomes` in turn: ssh's error text, or None for it working."""
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        fetches = []

        def command(*args, **kwargs):
            if args[:2] != ("git", "fetch"):
                return None
            fetches.append(args)
            outcome = outcomes[len(fetches) - 1]
            if isinstance(outcome, Exception):
                raise outcome
            if outcome is not None:
                kwargs["stderr"].write(outcome)
                raise RuntimeError("git failed (exit 128); see the run log")
        r.command = Mock(side_effect=command)
        return r, fetches

    def test_a_github_refusal_in_the_fetch_is_tried_again_and_a_lasting_one_says_so(self):
        r, fetches = self.fetching(self.DENIED, None)
        with patch.object(m.github_access, "sleep") as slept, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(r.checkout("abc123"), "abc123")
        self.assertEqual(fetches, [("git", "fetch", "origin", "main")] * 2)
        self.assertEqual([c.args[0] for c in slept.call_args_list], [m.github_access.WAITS[0]])
        self.assertIn("Permission denied (publickey)", r.log.getvalue())   # ssh's words stay in the log
        # Refused on every attempt over about a minute: GitHub access, with ssh's own error.
        r, fetches = self.fetching(*[self.DENIED] * (len(m.github_access.WAITS) + 1))
        with patch.object(m.github_access, "sleep") as slept, contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaises(RuntimeError) as caught:
            r.checkout("abc123")
        self.assertEqual(len(fetches), len(m.github_access.WAITS) + 1)
        self.assertTrue(45 <= sum(c.args[0] for c in slept.call_args_list) <= 90)
        self.assertIn("GitHub access refused", str(caught.exception))
        self.assertIn("git@github.com: Permission denied (publickey).", str(caught.exception))
        # GitHub ANSWERING, and the run's own refusals, are not tried again.
        for outcome in ("fatal: couldn't find remote ref refs/candidates/9\n",
                        m.GateStopped("fetch was stopped: another gate already refused this build")):
            r, fetches = self.fetching(outcome)
            with patch.object(m.github_access, "sleep") as slept, self.assertRaises(RuntimeError) as caught:
                r.checkout("abc123")
            self.assertEqual(len(fetches), 1)
            slept.assert_not_called()
            self.assertNotIn("GitHub access", str(caught.exception))

    def test_fetch_phase_preserves_all_github_attempts_and_backoffs(self):
        r = m.Runner(self.root, self.root, {}, io.StringIO())
        failures = []
        for _ in m.github_access.WAITS:
            error = subprocess.TimeoutExpired(["git"], m.github_access.TIMEOUT)
            error.external_deadline = error.admitted = True
            error.admission_seconds, error.execution_seconds = 0, 0
            error.external_seconds = m.github_access.TIMEOUT
            failures.append(error)
        success = subprocess.CompletedProcess([], 0)
        success.admission_seconds, success.execution_seconds = 0, 0
        success.external_seconds = m.github_access.TIMEOUT
        with patch.object(m, "owned_run", side_effect=[*failures, success]) as run, \
                patch.object(m.github_access, "sleep") as slept, contextlib.redirect_stdout(io.StringIO()):
            with r.phase("fetch"):
                r.fetch("main")
        self.assertEqual([call.args[0] for call in slept.call_args_list], list(m.github_access.WAITS))
        self.assertEqual(run.call_count, len(failures) + 1)
        self.assertTrue(all(call.kwargs["external_timeout"] == m.github_access.TIMEOUT
                            for call in run.call_args_list))
        self.assertEqual(r.clocks["fetch"], (0, 0))

    def test_a_resume_is_refused_for_any_other_command_or_beside_other_gate_options(self):
        r = self.runner()
        self.recorded_run()
        for kwargs in (dict(checks_done_at_land=self.SOURCE), dict(no_host_screen=True)):
            with self.subTest(**kwargs), self.assertRaisesRegex(ValueError, "alone"):
                r.perform("build", gates_passed_in=self.RESUMED, **kwargs)
        with self.assertRaisesRegex(ValueError, "alone"):
            r.perform("stable", gates_passed_in=self.RESUMED, from_nightly="v1", no_host_screen=True)
        script = Path(m.__file__)
        for argv in (["publish", "--run", "x", "--gates-passed-in", self.RESUMED],
                     ["release", "--gates-passed-in", self.RESUMED, "--gates-at-once", "2"]):
            result = subprocess.run([sys.executable, str(script), *argv], capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn("--gates-passed-in", result.stderr)

    def test_unchanged_source_does_not_build(self):
        r = self.runner(False)
        r.perform("release")
        r.gates.assert_not_called()
        r.command.assert_not_called()

    CANDIDATE_INFO = {"tag": "v1.2.0-nightly.20260916.1", "version": "1.2.0-nightly.20260916.1",
                      "candidate_ref": "refs/candidates/1",
                      "source_commit": "deadbeefcafe0123456789", "run_id": "fixture-run-id",
                      "run_attempt": "1", "build_commit": "b" * 40}

    def write_candidate(self, out, info=None):
        out.mkdir(parents=True, exist_ok=True)
        (out / "candidate.json").write_text(json.dumps({"info": info or self.CANDIDATE_INFO, "files": {}}))

    def test_build_stops_before_publishing_and_records_the_run(self):
        r = self.runner()
        r.env = {"RICHOS_NIGHTLY_RUN_ID": "fixture-run-id"}
        def fake_command(*args, **kwargs):
            self.assertEqual(args[2], "build")
            self.assertIs(kwargs.get("credentials"), True)
            out = Path(args[args.index("--out") + 1])
            self.write_candidate(out)
        r.command = Mock(side_effect=fake_command)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build")
        r.command.assert_called_once()  # only "build" -- never "run" or "finish"
        pointer = self.root / "state" / "runs" / "fixture-run-id.json"
        self.assertTrue(pointer.exists())
        recorded_out = Path(json.loads(pointer.read_text())["out"])
        self.assertTrue((recorded_out / "candidate.json").exists())
        self.assertIn("publish --run fixture-run-id", buf.getvalue())
        self.assertIn("RICHOS_ACTIVATION=regular", buf.getvalue())
        self.assertIn("the update channel has not moved", buf.getvalue())

    # ---- 2026-09-29: the build boots its own candidate in the test VM ----------------------
    def screenless_candidate(self, out):
        info = {**self.CANDIDATE_INFO, "no_host_screen": True, "screen_suites_required": True, "script_suites": {"suites": [
            {"name": "gui-boot.test.sh", "state": "not-run", "reason": "no screen"}]}}
        out.mkdir(parents=True, exist_ok=True)
        (out / "candidate.json").write_text(json.dumps({"info": info, "files": {}}))

    def build_that_takes_its_vm_proof(self, proof_result):
        r = self.runner()
        r.env = {"RICHOS_NIGHTLY_RUN_ID": "fixture-run-id"}
        r.gui_host, r.vm_settings = "richos-test-1", {"TESTVM_ROOT": "/Volumes/E1TB/testvm"} # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
        calls = []

        def fake_command(*args, **kwargs):
            calls.append((args, kwargs))
            if args[2] == "build":
                plan = json.loads(Path(args[args.index("--plan") + 1]).read_text())
                self.assertIs(plan.get("screen_suites_required"), True,
                              "the built candidate must retain the two-suite publication requirement")
                self.screenless_candidate(Path(args[args.index("--out") + 1]))
            elif str(args[1]).endswith("gui-proof-in-vm.sh"):
                proof = Path(args[args.index("--out") + 1])
                proof.parent.mkdir(parents=True, exist_ok=True)
                proof.write_text(f"richos-gui-proof 1\nsuite=shipped-bundle-boot\n"
                                 f"commit={self.CANDIDATE_INFO['source_commit']}\nwhere=vm:richos-test-1\n"
                                 f"result={proof_result}\nfront-door_exit=0\ngui-boot_exit=0\n"
                                 f"gui-boot_commit={self.CANDIDATE_INFO['source_commit']}\n"
                                 "at=2026-09-29T12:00:00Z\n--- output ---\n")
                if proof_result != "pass":
                    raise RuntimeError("bash failed (exit 1); see the run log")
        r.command = Mock(side_effect=fake_command)
        return r, calls

    def test_a_screenless_build_boots_its_candidate_in_the_vm_and_publish_uses_that_proof(self):
        r, calls = self.build_that_takes_its_vm_proof("pass")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build", no_host_screen=True)
        proof_calls = [(a, k) for a, k in calls if str(a[1]).endswith("gui-proof-in-vm.sh")]
        self.assertEqual(len(proof_calls), 1, calls)
        args, kwargs = proof_calls[0]
        self.assertEqual(args[args.index("--run") + 1], "fixture-run-id")
        self.assertEqual(args[args.index("--vm") + 1], "richos-test-1")
        self.assertEqual(kwargs["env_extra"]["RICHOS_NIGHTLY_STATE"], str(self.root / "state"))
        self.assertEqual(kwargs["env_extra"]["TESTVM_ROOT"], "/Volumes/E1TB/testvm") # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
        self.assertIn("Screen suites: never on this Mac's display", buf.getvalue())
        self.assertIn("VM boot proof PASSED", buf.getvalue())
        # And publish takes it with nobody passing --gui-proof.
        (self.root / "state" / "source").mkdir(parents=True, exist_ok=True)
        publisher = self.runner()
        publisher.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            publisher.perform("publish", run_id="fixture-run-id")
        self.assertEqual(publisher.command.call_args.args[2], "finish")

    # ---- 2026-10-21: a new user's first run is a gate of its own -------------------------
    PREDECESSOR_VERSION = "1.1.9-nightly.20260915.1"

    def predecessor_archive(self, state):
        version = self.PREDECESSOR_VERSION
        return state / "releases" / f"v{version}" / f"RichOS-{version}-macos-aarch64.zip"

    def build_that_walks_as_a_new_user(self, steps, boot_result="pass"):
        """A build whose candidate carries the plan's `new_user_walk_required`, as nightly.py
        copies the plan into it, and whose walk writes `steps` as its report."""
        r, calls = self.build_that_takes_its_vm_proof(boot_result)
        proof_and_build = r.command.side_effect

        def fake_command(*args, **kwargs):
            if args[2] == "launch-predecessor":
                archive = self.predecessor_archive(r.state)
                archive.parent.mkdir(parents=True, exist_ok=True)
                archive.touch()
                return json.dumps({"archive": str(archive), "version": self.PREDECESSOR_VERSION,
                                   "tag": archive.parent.name, "sha256": "e" * 64})
            if str(args[1]).endswith("run-walk.py") and any(str(a).endswith("launch-speed-walk.py") for a in args):
                # The launch-speed gate's walk (LAUNCH_SPEED_PHASE): a report, and a refusal when
                # this fixture is told the launch is slow.
                calls.append((args, kwargs))
                walk = Path(args[args.index("--out") + 1])
                walk.mkdir(parents=True, exist_ok=True)
                slow = getattr(self, "launch_is_slow", False)
                p95 = 900 if slow else 300
                (walk / "report.json").write_text(json.dumps({
                    "sentence": "Launch speed, Dock click to the splash showing, against a p95 of 506 ms (500 ms on his Mac x 1.013): "
                                "p95 %d ms over 43 launches." % p95,
                    "summary": {"p95_ms": p95, "limit_ms": 506, "guest_ratio": 1.013, "refused": slow,
                                "incomplete": False, "routes_over": ["ordinary"] if slow else []},
                    "facts": {"version": self.CANDIDATE_INFO["version"], "older": self.PREDECESSOR_VERSION,
                              "taken_to_full": ["ordinary"] if slow else []},
                    "checks": [{"id": "install-path", "pass": True}]}))
                if slow:
                    report = Path(args[args.index("--report") + 1])
                    report.write_text(json.dumps({
                        "execution": "completed", "scenario_exit": 1, "cleanup_complete": True}))
                    raise RuntimeError("python3 failed (exit 1); see the run log")
                return
            if str(args[1]).endswith("run-walk.py"):
                calls.append((args, kwargs))
                walk = Path(args[args.index("--out") + 1])
                walk.mkdir(parents=True, exist_ok=True)
                (walk / "report.json").write_text(json.dumps({
                    "expect_sha": args[args.index("--expect-sha") + 1], "steps": steps,
                    "complete": [s["step"] for s in steps] == list(m.NEW_USER_WALK_STEPS)}))
                if any(s["outcome"] != "PASS" for s in steps):
                    raise RuntimeError("python3 failed (exit 1); see the run log")
                return
            proof_and_build(*args, **kwargs)
            if args[2] == "build":
                plan = json.loads(Path(args[args.index("--plan") + 1]).read_text())
                self.assertIs(plan.get("new_user_walk_required"), True, "a new build requires the new-user walk")
                out = Path(args[args.index("--out") + 1])
                candidate = json.loads((out / "candidate.json").read_text())
                for key in ("new_user_walk_required", "launch_speed_required", "install_path_required"):
                    if key in plan:
                        candidate["info"][key] = plan[key]
                (out / "candidate.json").write_text(json.dumps(candidate))
        r.command = Mock(side_effect=fake_command)
        return r, calls

    def test_a_build_walks_its_candidate_as_a_new_user_after_the_boot_proof_and_publish_requires_it(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        r, calls = self.build_that_walks_as_a_new_user(passed)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build", no_host_screen=True)
        order = [Path(str(a[1])).name for a, _ in calls if Path(str(a[1])).name in ("gui-proof-in-vm.sh", "run-walk.py")]
        self.assertEqual(order, ["gui-proof-in-vm.sh", "run-walk.py", "run-walk.py"],
                         "the new-user walk follows the boot proof and the launch-speed gate follows it, one guest at a time")
        args, kwargs = [(a, k) for a, k in calls if str(a[1]).endswith("run-walk.py")][0]
        self.assertIn("--new-user", args)
        self.assertEqual(Path(args[args.index("--bundle") + 1]).name,
                         f"RichOS-{self.CANDIDATE_INFO['version']}-macos-aarch64.zip")
        self.assertTrue(str(args[args.index("--") + 1]).endswith("new-user-walk.py"))
        self.assertEqual(kwargs["env_extra"]["TESTVM_ROOT"], "/Volumes/E1TB/testvm") # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
        self.assertIn("New-user walk PASSED", buf.getvalue())
        (self.root / "state" / "source").mkdir(parents=True, exist_ok=True)
        publisher = self.runner()
        publisher.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            publisher.perform("publish", run_id="fixture-run-id")
        self.assertEqual(publisher.command.call_args.args[2], "finish")

    def test_proof_retries_preserve_earlier_frames_and_reports_before_admission(self):
        r = self.runner()
        run = self.CANDIDATE_INFO["run_id"]
        out = self.root / "candidate"
        out.mkdir()
        info = self.CANDIDATE_INFO
        legacy_walks = [r.new_user_walk_dir(run), *(r.state / "launch-speed" / f"{run}.{n}" for n in (1, 2))]
        evidence = {}
        for walk in legacy_walks:
            walk.mkdir(parents=True)
            for path in (walk / "failed.png", walk / "report.json", walk.with_suffix(walk.suffix + ".run.json")):
                evidence[path] = b"previous failure"
                path.write_bytes(evidence[path])
        boot = r.gui_proof_path(run)
        boot.parent.mkdir(parents=True)
        evidence[boot] = b"previous boot failure"
        boot.write_bytes(evidence[boot])

        outputs, homes, reports = set(), set(), set()
        refused = False

        def command(*args, **kwargs):
            output = Path(args[args.index("--out") + 1])
            self.assertNotIn(output, outputs)
            outputs.add(output)
            for path, contents in evidence.items():
                self.assertTrue(path.is_file(), f"retry erased {path}")
                self.assertEqual(path.read_bytes(), contents)
            if "--home" in args:
                home = Path(args[args.index("--home") + 1])
                report = Path(args[args.index("--report") + 1])
                self.assertNotIn(home, homes)
                self.assertNotIn(report, reports)
                self.assertFalse(any(home.iterdir()))
                homes.add(home)
                reports.add(report)
                if not refused:
                    output.mkdir(parents=True, exist_ok=True)
                    for path in (output / "frame.png", output / "report.json", report):
                        path.write_bytes(b"new failure")
                        evidence[path] = b"new failure"
            elif not refused:
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(b"new boot failure")
                evidence[output] = b"new boot failure"
            if refused:
                raise m.GateNotAdmitted("fixture admission refused")
            raise RuntimeError("fixture attempt failed")

        r.command = command
        with contextlib.redirect_stdout(io.StringIO()):
            for refused in (False, True):
                self.assertIn("WAS NOT PROVEN", r.vm_boot_proof(run))
                self.assertIn("FIRST RUN OF IT FAILED", r.new_user_walk(run, out, info))
                self.assertIn("LAUNCH SPEED WAS REFUSED", r.launch_speed_check(run, out, info))
        self.assertEqual(len(outputs), 6)
        self.assertEqual(len(homes), 4)
        self.assertEqual(len(reports), 4)
        for path, contents in evidence.items():
            self.assertEqual(path.read_bytes(), contents)

    def test_resume_proofs_finishes_only_the_outstanding_proofs_in_build_order(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        failed = [{"step": "setup", "outcome": "FAIL", "detail": "setup failed"}]
        run = "fixture-run-id"
        first, _ = self.build_that_walks_as_a_new_user(passed, boot_result="fail:screen-suites")
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(RuntimeError, "ITS BOOT WAS NOT PROVEN"):
            first.perform("build", no_host_screen=True)
        out, info = first.load_candidate(run)
        bundle = out / f"RichOS-{info['version']}-macos-aarch64.zip"
        bundle.touch()
        earlier = self.predecessor_archive(first.state)
        first.source.mkdir(parents=True, exist_ok=True)

        repair, calls = self.build_that_walks_as_a_new_user(failed)
        repair.restore_build_commit = Mock()
        repair.require_clean_dedicated_source = Mock()
        with contextlib.redirect_stdout(io.StringIO()) as output, self.assertRaises(RuntimeError) as error:
            repair.perform("resume-proofs", run_id=run)
        self.assertIn("A NEW USER'S FIRST RUN OF IT FAILED", str(error.exception))
        self.assertNotIn("nightly-local.py publish --run", output.getvalue())
        self.assertEqual(self.slot_waits(calls), ["gui-proof-in-vm.sh", "run-walk.py"])
        repair.restore_build_commit.assert_called_once_with(info)
        boot = repair.gui_proof_results(run)[0]
        boot_stat = boot.stat()

        repair, calls = self.build_that_walks_as_a_new_user(passed)
        repair.restore_build_commit = Mock()
        repair.require_clean_dedicated_source = Mock()
        with contextlib.redirect_stdout(io.StringIO()) as output:
            repair.perform("resume-proofs", run_id=run)
        self.assertIn("vm-boot-proof: present", output.getvalue())
        self.assertEqual(
            [Path(str(args[args.index("--") + 1])).name for args, _ in calls],
            ["new-user-walk.py", "launch-speed-walk.py"])
        speed_args, _ = calls[-1]
        self.assertEqual(speed_args[speed_args.index("--previous-bundle") + 1], earlier)
        repair.restore_build_commit.assert_called_once_with(info)
        self.assertEqual(boot.stat().st_mtime_ns, boot_stat.st_mtime_ns)
        self.assertTrue(output.getvalue().strip().endswith(f"nightly-local.py publish --run {run}"))
        self.assertTrue(repair.require_gui_proof(info, None, run))
        self.assertTrue(repair.require_new_user_walk(info, run))
        self.assertTrue(repair.require_launch_speed(info, run))
        self.assertFalse(hasattr(repair, "changelog_prepared"))

        calls.clear()
        repair.restore_build_commit.reset_mock()
        with contextlib.redirect_stdout(io.StringIO()) as output:
            repair.perform("resume-proofs", run_id=run)
        self.assertEqual(calls, [])
        repair.restore_build_commit.assert_not_called()
        self.assertTrue(output.getvalue().strip().endswith(f"nightly-local.py publish --run {run}"))

    def test_resume_proofs_dry_run_validates_all_records_without_running_commands(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        run = "fixture-run-id"
        r, _ = self.build_that_walks_as_a_new_user(passed)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("build", no_host_screen=True)
        r.command = Mock(side_effect=AssertionError("dry run started a command"))
        with contextlib.redirect_stdout(io.StringIO()) as output:
            r.perform("resume-proofs", run_id=run, dry_run=True)
        for phase in (m.VM_PROOF_PHASE, m.NEW_USER_WALK_PHASE, m.LAUNCH_SPEED_PHASE):
            self.assertIn(f"{phase}: present", output.getvalue())
        self.assertTrue(output.getvalue().strip().endswith(f"nightly-local.py publish --run {run}"))

        report, = r.new_user_walk_dir(run).glob("attempt-*/walk/report.json")
        wrong = json.loads(report.read_text())
        wrong["expect_sha"] = "a" * 40
        report.write_text(json.dumps(wrong))
        with contextlib.redirect_stdout(io.StringIO()) as output:
            r.perform("resume-proofs", run_id=run, dry_run=True)
        self.assertIn(f"{m.NEW_USER_WALK_PHASE}: would run", output.getvalue())
        self.assertIn(f"{m.LAUNCH_SPEED_PHASE}: present", output.getvalue())
        self.assertNotIn("nightly-local.py publish --run", output.getvalue())
        r.command.assert_not_called()

    # ---- The launch-speed gate, a p95 against 500 ms ----------------------------
    def test_publish_requires_launch_speed_after_an_earlier_proof_is_repaired(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        failed = [{"step": "identity", "outcome": "FAIL", "detail": "wrong app version"}]
        run = "fixture-run-id"
        for boot, steps, error in (("fail", passed, "ITS BOOT WAS NOT PROVEN"),
                                   ("pass", failed, "A NEW USER'S FIRST RUN OF IT FAILED")):
            with self.subTest(error=error), tempfile.TemporaryDirectory(dir=self.root) as scratch, \
                    patch.object(self, "root", Path(scratch)), contextlib.redirect_stdout(io.StringIO()):
                r, calls = self.build_that_walks_as_a_new_user(steps, boot_result=boot)
                with self.assertRaisesRegex(RuntimeError, error):
                    r.perform("build", no_host_screen=True)
                self.assertFalse(any(str(arg).endswith("launch-speed-walk.py") for args, _ in calls for arg in args))

                repair, _ = self.build_that_walks_as_a_new_user(passed)
                out, info = repair.load_candidate(run)
                self.assertIsNone(repair.vm_boot_proof(run))
                self.assertIsNone(repair.new_user_walk(run, out, info))

                publisher = self.runner()
                (publisher.state / "source").mkdir(parents=True, exist_ok=True)
                with self.assertRaisesRegex(ValueError, "no complete launch-speed measurement"):
                    publisher.perform("publish", run_id=run)
                publisher.command.assert_not_called()
                self.assertIs(info.get("launch_speed_required"), True)
                self.assertIs(info.get("install_path_required"), True)

    def test_a_built_candidate_is_not_published_without_a_passing_install_path_check(self):
        # The build plan records the install-path requirement and the candidate carries it, so
        # `publish` refuses a launch-speed report whose install-path check failed or is missing.
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        r, _ = self.build_that_walks_as_a_new_user(passed)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("build", no_host_screen=True)
        _, info = r.load_candidate("fixture-run-id")
        self.assertIs(info.get("install_path_required"), True)
        report, = (r.state / "launch-speed" / "fixture-run-id").glob("attempt-*/walk/report.json")
        measured = json.loads(report.read_text())
        for checks in ([], [{"id": "install-path", "pass": False}]):
            measured["checks"] = checks
            report.write_text(json.dumps(measured))
            publisher = self.runner()
            publisher.command = Mock()
            (publisher.state / "source").mkdir(parents=True, exist_ok=True)
            with contextlib.redirect_stdout(io.StringIO()), \
                    self.assertRaisesRegex(ValueError, "missing a passing install path check"):
                publisher.perform("publish", run_id="fixture-run-id")
            publisher.command.assert_not_called()

    def test_required_launch_walk_uses_the_published_predecessor_or_never_starts(self):
        r = self.runner()
        info = {**self.CANDIDATE_INFO, "version": "1.3.9", "tag": "v1.3.9", "channel": "stable",
                "install_path_required": True}
        releases = r.state / "releases"
        out = releases / info["tag"]
        archives = {}
        for stamp, version in enumerate(("1.3.8", "1.3.10", "1.3.9"), start=1):
            archive = releases / f"v{version}" / f"RichOS-{version}-macos-aarch64.zip"
            archive.parent.mkdir(parents=True)
            archive.write_bytes(b"inert archive")
            os.utime(archive, (stamp, stamp))
            archives[version] = archive
        older = archives["1.3.8"]
        selected = {"archive": str(older), "version": "1.3.8", "tag": "v1.3.8", "sha256": "c" * 64}
        walk_calls = []

        def run(*args, **kwargs):
            if args[2] == "launch-predecessor":
                self.assertEqual(args[args.index("--channel") + 1], "stable")
                self.assertEqual(args[args.index("--version") + 1], "1.3.9")
                self.assertTrue(kwargs["capture"])
                return json.dumps(selected)
            self.assertEqual(Path(args[1]).name, "run-walk.py")
            walk_calls.append(args[args.index("--previous-bundle") + 1] if "--previous-bundle" in args else None)

        r.command = run
        with contextlib.redirect_stdout(io.StringIO()):
            with self.subTest("one published older bundle"):
                self.assertIsNone(r.launch_speed_check(info["run_id"], out, info))
                self.assertEqual(walk_calls, [older])
            walk_calls.clear()
            selected = None
            for version in ("1.3.8", "1.3.10"):
                archives[version].unlink()
            with self.subTest("no published older bundle"):
                problem = r.launch_speed_check(info["run_id"], out, info)
                self.assertEqual(walk_calls, [], "a required walk without a predecessor reached the guest")
                self.assertIn("no published earlier stable", problem)

    def test_a_build_times_its_launch_after_the_new_user_walk_and_states_the_p95(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        r, calls = self.build_that_walks_as_a_new_user(passed)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build", no_host_screen=True)
        gate = [a for a, _ in calls if any(str(x).endswith("launch-speed-walk.py") for x in a)]
        self.assertEqual(len(gate), 1, "a passing gate runs once")
        self.assertIn("--no-app", gate[0])
        self.assertEqual(Path(gate[0][gate[0].index("--candidate") + 1]).name,
                         f"RichOS-{self.CANDIDATE_INFO['version']}-macos-aarch64.zip")
        self.assertIn("a p95 against 500 ms", buf.getvalue())
        self.assertIn("p95 300 ms over 43 launches", buf.getvalue(), "the nightly does not state the p95")

    def test_launch_deadline_fails_build_and_escalates_once_with_evidence(self):
        steps = [{"step": step, "outcome": "PASS"} for step in m.NEW_USER_WALK_STEPS]
        r, _ = self.build_that_walks_as_a_new_user(steps)
        fixture_command = r.command
        r.env.update(self.private_budget()[0], RICHOS_NIGHTLY_RUN_ID="fixture-run-id")
        r.source.mkdir(parents=True)
        logs = r.state / "logs"
        logs.mkdir()
        # The longest qualified observation comes from a completed extended
        # attempt, even though its launch-speed verdict is red.
        for day, elapsed, outcome in ((1, 2, "passed"), (2, 4, "passed"), (3, 8400, "failed")):
            (logs / f"2026120{day}T000000Z-12345678.log").write_text(
                f"[time] === phase launch-speed ends: {elapsed}s ===\n"
                f"[time] === phase launch-speed {outcome} ===\n")
        receipts = r.state / "launch-speed"
        receipts.mkdir()
        run = "20261204T000000Z-12345678"
        (receipts / f"{run}.1.run.json").write_text(json.dumps({
            "execution": "completed", "scenario_exit": 0, "cleanup_complete": True,
            "elapsed_seconds": 3,
        }))
        for complete, seconds in ((True, 4.8), (False, 8400)):
            attempt = receipts / run / f"attempt-{complete}"
            (attempt / "walk").mkdir(parents=True)
            (attempt / "run.json").write_text(json.dumps({
                "execution": "completed", "scenario_exit": 1, "cleanup_complete": True,
                "elapsed_seconds": seconds,
            }))
            (attempt / "walk/report.json").write_text(json.dumps({
                "summary": {"incomplete": not complete, "refused": True},
            }))
        fixture = self.root / "hang.py"
        fixture.write_text("""import os, signal, sys, time
from pathlib import Path
evidence = Path(sys.argv[1])
def stopped(*_):
    evidence.with_suffix(".term").write_text(str(time.monotonic()))
    sys.exit(0)
signal.signal(signal.SIGTERM, stopped)
evidence.write_text(str(os.getpid()))
evidence.with_suffix(".start").write_text(str(time.monotonic()))
print("slot held: fixture", flush=True)
print("Stand-in entered the launch-speed walk", flush=True)
time.sleep(120)
""")
        attempts = []
        ledger = self.root / "timeout-escalations.jsonl"
        path = logs / "fixture.log"

        def command(*args, **kwargs):
            if any(str(arg).endswith("launch-speed-walk.py") for arg in args):
                attempt = Path(args[args.index("--report") + 1]).parent
                attempts.append(attempt)
                return m.Runner.command(r, sys.executable, fixture, attempt / "started.pid")
            return fixture_command(*args, **kwargs)

        r.command = command
        output = io.StringIO()
        with m.TimestampedLog(path) as log, patch.dict(os.environ, {LEDGER_ENV: str(ledger)}), \
                patch.dict(m.PHASE_FLOORS, {m.LAUNCH_SPEED_PHASE: 1}), contextlib.redirect_stdout(output):
            r.log = log
            limit, _ = r.phase_limit(m.LAUNCH_SPEED_PHASE)
            self.assertEqual(limit, 10)
            with self.assertRaisesRegex(m.PhaseTimedOut, "launch-speed timed out after 10s of phase execution"):
                r.perform("build", no_host_screen=True)
        self.assertEqual(len(attempts), 1)
        attempt = attempts[0]
        self.assertTrue((attempt / "started.term").is_file(), "the owned stand-in received TERM")
        signalled = float((attempt / "started.term").read_text())
        deadline = float((attempt / "started.start").read_text()) + limit
        # load-bound: bounded process signalling and scheduler grace; the verdict also checks exit and evidence.
        self.assertLessEqual(signalled, deadline + 2)
        self.assert_pid_gone(int((attempt / "started.pid").read_text()))
        self.assertIn("launch-speed timed out after 10s of phase execution", (attempt / "error.txt").read_text())
        self.assertIn("Stand-in entered the launch-speed walk", path.read_text())
        reason = next(line for line in output.getvalue().splitlines() if line.startswith("FAILED nightly"))
        self.assertIn(str(attempt), reason)
        self.assertNotIn("attempt 2", output.getvalue())
        rows = [json.loads(line) for line in ledger.read_text().splitlines()]
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0]["state"], rows[0]["for"]), ("stopped", "lead"))
        self.assertIn("launch-speed timed out after 10s of phase execution", rows[0]["question"])
        print(f"Stand-in received TERM {signalled - deadline:+.2f}s from the {limit}s execution deadline. "
              "One attempt, one stopped escalation for the lead and evidence preserved.", flush=True)

    def test_gate_deadline_uses_retained_pass_after_coordinator_log_rotation(self):
        r = self.runner()
        gate = m.UI_SUITE_GATE
        for index, status, seconds in ((1, "passed", 3000), (2, "passed", 1000), (3, "timed-out", 8400)):
            run = f"2026120{index}T000000Z-12345678"
            folder = r.state / "gate-evidence" / run
            folder.mkdir(parents=True)
            (folder / "gates-ui-suite.json").write_text(json.dumps({
                "gate": gate, "run_id": run, "status": status,
            }))
            wait = "machine worker tokens" if index == 1 else "admission"
            (folder / "gates-ui-suite.log").write_text(
                f"[time]   {gate}: admission {seconds * 2}s waiting for {wait}, "
                f"execution {seconds}s over 1 command(s); phase clock\n"
                f"[time] === phase {gate} ends: {seconds * 3}s ===\n")
        self.assertEqual(r.phase_limit(gate)[0], 6000)
        self.assertEqual(r.gate_admission_limit(gate), 12000)

    def test_history_separates_current_core_waits_and_conservatively_counts_legacy_cargo(self):
        r = self.runner()
        gate = m.LAND_PROVEN_GATE
        logs = r.state / "logs"
        logs.mkdir(parents=True)
        for run, basis, wait, admission, execution in (
                ("20261007T000000Z-12345678", "a deadline counts execution only", "machine worker tokens", 4, 128),
                ("20261201T000000Z-12345678", "execution excludes waits", "admission", 136.6, 286.1),
                ("20261202T000000Z-12345678", m.CORE_EXECUTION_CLOCK, "admission", 200, 720)):
            (logs / f"{run}.log").write_text(
                f"[time] === phase {gate} begins ===\n"
                f"[time]   {gate}: admission {admission}s waiting for {wait}, "
                f"execution {execution}s over 1 command(s); {basis}\n"
                f"[time] === phase {gate} ends: {admission + execution}s ===\n"
                f"[time] === phase {gate} passed ===\n")
        r.phase_limit(gate)
        self.assertEqual(r._gate_history[gate]["20261007T000000Z-12345678"], (4, 128))
        admission, execution = r._gate_history[gate]["20261201T000000Z-12345678"]
        self.assertEqual(admission, 0)
        self.assertAlmostEqual(execution, 422.7)
        self.assertEqual(r._gate_history[gate]["20261202T000000Z-12345678"], (200, 720))
        self.assertEqual(r.gate_admission_limit(gate), 400)

    def test_service_deadline_learns_only_successful_waits_with_retry_floor(self):
        r = self.runner()
        logs = r.state / "logs"
        logs.mkdir(parents=True)
        for index, status, seconds in ((1, "passed", 1700), (2, "failed", 8400)):
            (logs / f"2026120{index}T000000Z-12345678.log").write_text(
                "[time] === phase build begins ===\n"
                "[time]   build: admission 20s waiting for admission, "
                "execution 500s over 1 command(s); execution excludes waits\n"
                f"[time]   build: external-service time {seconds}s\n"
                f"[time] === phase build ends: {seconds + 520}s ===\n"
                f"[time] === phase build {status} ===\n")
        r.phase_limit("build")
        self.assertEqual(r.phase_wait_limits("build"), (120, 3400))
        self.assertEqual(r.phase_wait_limits("fetch"), (120, m.GITHUB_READ_WAIT))

    def test_a_broken_launch_refuses_the_candidate_after_one_walk(self):
        r = self.runner()
        out = self.root / "candidate"
        for kind, detail in (
            ("no-log", "no app log line within 5 s"),
            ("crash", "crash report at walk/crashes/fixture.ips"),
            ("crash-recovery", "macOS crash-recovery dialog"),
            ("modal-alert", "macOS modal alert"),
        ):
            reason = f"FAILED fresh:first (pid 42): {detail}."

            def fail(*args, **kwargs):
                walk = Path(args[args.index("--out") + 1])
                walk.mkdir(parents=True)
                (walk / "report.json").write_text(json.dumps({
                    "sentence": reason, "failure": {"kind": kind}, "checks": [],
                    "summary": {"incomplete": True, "refused": True}}))
                report = Path(args[args.index("--report") + 1])
                report.write_text(json.dumps({
                    "execution": "completed", "scenario_exit": 1, "cleanup_complete": True}))
                raise RuntimeError("walk exited 1")

            with self.subTest(kind=kind), contextlib.redirect_stdout(io.StringIO()):
                r.command = Mock(side_effect=fail)
                refused = r.launch_speed_check(kind, out, {"version": "1.3.9"})
                r.command.assert_called_once()
                self.assertIn("ITS LAUNCH FAILED", refused)
                self.assertIn(reason, refused)

    def test_a_launch_over_500_ms_p95_refuses_the_build_after_one_more_try(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        r, calls = self.build_that_walks_as_a_new_user(passed)
        self.launch_is_slow = True
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), self.assertRaises(RuntimeError) as refused:
            r.perform("build", no_host_screen=True)
        gate = [a for a, _ in calls if any(str(x).endswith("launch-speed-walk.py") for x in a)]
        self.assertEqual(len(gate), 2, "a complete p95 refusal gets one more measurement")
        self.assertIn("LAUNCH SPEED WAS REFUSED", str(refused.exception))
        self.assertIn("p95 900 ms", str(refused.exception))
        # And `publish` refuses the built candidate without passing evidence (review
        # rv-20261114T115101Z-10e7c6ac-7689, finding 2).
        (self.root / "state" / "source").mkdir(parents=True, exist_ok=True)
        publisher = self.runner()
        publisher.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(ValueError, "p95 at or under 500 ms"):
            publisher.perform("publish", run_id="fixture-run-id")
        self.assertFalse(any(len(c.args) > 2 and c.args[2] == "finish" for c in publisher.command.call_args_list),
                         "a candidate over the launch limit was published")

    def test_launch_speed_does_not_start_another_guest_after_final_infrastructure_failure(self):
        runner = self.runner()
        info = dict(self.CANDIDATE_INFO, install_path_required=False)
        for error_type in (m.GateTimedOut, m.GateNotAdmitted, m.GateStopped, m.CommandCleanupError):
            with self.subTest(error_type=error_type):
                reason = error_type.__name__
                runner.command = Mock(side_effect=error_type(reason))
                with contextlib.redirect_stdout(io.StringIO()):
                    failure = runner.launch_speed_check(reason, self.root, info)
                runner.command.assert_called_once()
                self.assertIn(reason, failure)
                self.assertIn(reason, next(
                    (runner.state / "launch-speed" / reason).glob("*/error.txt")
                ).read_text())

    def test_launch_speed_does_not_retry_guest_admission_exit(self):
        runner = self.runner()
        runner.command = m.Runner.command.__get__(runner)
        info = dict(self.CANDIDATE_INFO, install_path_required=False)
        with patch.object(m, "owned_run", return_value=subprocess.CompletedProcess([], 75)) as run:
            with contextlib.redirect_stdout(io.StringIO()):
                failure = runner.launch_speed_check(info["run_id"], self.root, info)
        run.assert_called_once()
        self.assertIn("refused a test VM guest", failure)

    def test_completed_launch_speed_refusal_can_pass_on_the_single_retry(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        runner, calls = self.build_that_walks_as_a_new_user(passed)
        command = runner.command.side_effect
        attempts = 0

        def slower_first(*args, **kwargs):
            nonlocal attempts
            if any(str(arg).endswith("launch-speed-walk.py") for arg in args):
                attempts += 1
                self.launch_is_slow = attempts == 1
            return command(*args, **kwargs)

        runner.command = slower_first
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            runner.perform("build", no_host_screen=True)
        self.assertEqual(attempts, 2)
        self.assertTrue(calls)
        self.assertIn("p95 300 ms", output.getvalue())

    def test_launch_speed_does_not_retry_install_or_guest_cleanup_refusal(self):
        runner = self.runner()
        info = dict(self.CANDIDATE_INFO, install_path_required=False)
        for kind in ("install", "cleanup"):
            def command(*args, **_kwargs):
                walk = Path(args[args.index("--out") + 1])
                walk.mkdir()
                (walk / "report.json").write_text(json.dumps({
                    "sentence": "Launch timed",
                    "summary": {"incomplete": False, "refused": True, "routes_over": ["ordinary"]},
                    "facts": {"taken_to_full": ["ordinary"]},
                    "checks": [{"id": "install-path", "pass": False, "detail": "fixture install refused"}]
                    if kind == "install" else [],
                }))
                report = Path(args[args.index("--report") + 1])
                report.write_text(json.dumps({
                    "execution": "completed", "scenario_exit": 1, "cleanup_complete": kind != "cleanup",
                    "cleanup_error": "fixture cleanup refused"}))
                raise RuntimeError("fixture walk refused")

            with self.subTest(kind=kind), contextlib.redirect_stdout(io.StringIO()):
                runner.command = Mock(side_effect=command)
                failure = runner.launch_speed_check(kind, self.root, info)
                runner.command.assert_called_once()
                self.assertIn(f"fixture {kind} refused", failure)

    def test_launch_speed_retries_only_a_completed_p95_refusal(self):
        runner = self.runner()
        info = dict(self.CANDIDATE_INFO, install_path_required=False)
        for case in ("missing-receipt", "incomplete-walk", "unfinished-extension", "harness-error", "missing-verdict"):
            def command(*args, **_kwargs):
                if case != "missing-receipt":
                    report = Path(args[args.index("--report") + 1])
                    report.write_text(json.dumps({
                        "execution": "completed", "scenario_exit": 2 if case == "harness-error" else 1,
                        "cleanup_complete": True}))
                walk = Path(args[args.index("--out") + 1])
                walk.mkdir()
                if case != "missing-verdict":
                    (walk / "report.json").write_text(json.dumps({
                        "sentence": "Launch speed refused", "checks": [],
                        "facts": {"taken_to_full": [] if case == "unfinished-extension" else ["ordinary"]},
                        "summary": {"incomplete": case == "incomplete-walk", "refused": True,
                                    "routes_over": ["ordinary"]}}))
                raise RuntimeError("fixture walk failed")

            with self.subTest(case=case), contextlib.redirect_stdout(io.StringIO()):
                runner.command = Mock(side_effect=command)
                failure = runner.launch_speed_check(case, self.root, info)
                runner.command.assert_called_once()
                self.assertIn("fixture walk failed", failure)

    def test_publish_takes_500_ms_scaled_by_the_fixed_ratio_on_record_and_nothing_else(self):
        # The CEO, 2026-11-14: "if the VM is slower, then the measurements need to be adjusted
        # accordingly", and "Stop all that retarded "launch-speed walk beside Dictionary"
        # fuckshit!". The walk scales 500 ms by the FIXED ratio on record (1.013, 506 ms) and launches
        # no Dictionary; publish holds the limit to exactly that, and refuses a ratio a guest measured.
        r = self.runner()
        info = {**self.CANDIDATE_INFO, "launch_speed_required": True}
        report = r.state / "launch-speed" / "fixture-run-id.2" / "report.json"
        report.parent.mkdir(parents=True, exist_ok=True)

        def walked(p95, limit, ratio):
            report.write_text(json.dumps({"sentence": "p95 %d ms against %d ms" % (p95, limit),
                "summary": {"p95_ms": p95, "limit_ms": limit, "guest_ratio": ratio, "refused": p95 > limit,
                            "incomplete": False}, "facts": {"version": info["version"]}}))

        walked(506, 506, 1.013)
        self.assertEqual(r.require_launch_speed(info, "fixture-run-id"), "p95 506 ms against 506 ms")
        for what, p95, limit, ratio in (("over the fixed limit", 507, 506, 1.013),
                                        ("the previous limit in an old report", 380, 385, 1.013),
                                        ("a ratio a guest measured with Dictionary, not the fixed one", 700, 1000, 2.0),
                                        ("no ratio, at 500 ms", 300, 500, None)):
            with self.subTest(what):
                walked(p95, limit, ratio)
                report.write_text(report.read_text().replace('"refused": true', '"refused": false'))
                with self.assertRaisesRegex(ValueError, "p95 at or under"):
                    r.require_launch_speed(info, "fixture-run-id")

    def test_publish_requires_a_passing_install_path_check_for_new_candidates(self):
        r = self.runner()
        info = {**self.CANDIDATE_INFO, "launch_speed_required": True, "install_path_required": True}
        root = r.state / "launch-speed" / info["run_id"]
        attempt = r.new_proof_attempt(root)
        report = attempt / "walk" / "report.json"
        report.parent.mkdir()
        result = {
            "sentence": "p95 300 ms against 506 ms",
            "summary": {"p95_ms": 300, "limit_ms": 506, "guest_ratio": 1.013, "refused": False, "incomplete": False},
            "facts": {"version": info["version"], "older": self.PREDECESSOR_VERSION},
        }
        for checks in ([], [{"id": "install-path", "pass": False}]):
            result["checks"] = checks
            report.write_text(json.dumps(result))
            with self.assertRaisesRegex(ValueError, "missing a passing install path check"):
                r.require_launch_speed(info, "fixture-run-id")
        result["checks"] = [{"id": "install-path", "pass": True}]
        report.write_text(json.dumps(result))
        with self.assertRaisesRegex(ValueError, "verified published predecessor"):
            r.require_launch_speed(info, "fixture-run-id")
        (attempt / "predecessor.json").write_text(json.dumps({
            "version": self.PREDECESSOR_VERSION, "tag": f"v{self.PREDECESSOR_VERSION}", "sha256": "e" * 64}))
        self.assertEqual(r.require_launch_speed(info, "fixture-run-id"), result["sentence"])
        result["facts"]["older"] = "1.2.1-nightly.20260916.2"
        report.write_text(json.dumps(result))
        with self.assertRaisesRegex(ValueError, "verified published predecessor"):
            r.require_launch_speed(info, "fixture-run-id")

    def test_publish_holds_the_cold_route_to_its_own_fixed_limit(self):
        # The cold route is judged against 500 ms scaled by the FIXED ratio on record after a purge
        # (7.84, 3920 ms), recorded in `route_limits`; publish holds it to exactly that, its own p95
        # under it.
        r = self.runner()
        info = {**self.CANDIDATE_INFO, "launch_speed_required": True}
        report = r.state / "launch-speed" / "fixture-run-id.2" / "report.json"
        report.parent.mkdir(parents=True, exist_ok=True)

        def walked(cold_p95, cold_limit, cold_ratio):
            report.write_text(json.dumps({"sentence": "cold p95 %d ms against %d ms" % (cold_p95, cold_limit),
                "summary": {"p95_ms": 300, "limit_ms": 506, "guest_ratio": 1.013, "refused": False, "incomplete": False,
                            "routes": {"cold": {"p95_ms": cold_p95}},
                            "route_limits": {"cold": {"limit_ms": cold_limit, "ratio": cold_ratio}}},
                "facts": {"version": info["version"]}}))

        walked(3920, 3920, 7.84)
        self.assertEqual(r.require_launch_speed(info, "fixture-run-id"), "cold p95 3920 ms against 3920 ms")
        for what, cold_p95, cold_limit, cold_ratio in (("over its own limit", 3921, 3920, 7.84),
                                                       ("the previous limit in an old report", 2500, 2979, 7.84),
                                                       ("a ratio a guest measured, not the fixed one", 1800, 2500, 5.0)):
            with self.subTest(what):
                walked(cold_p95, cold_limit, cold_ratio)
                with self.assertRaisesRegex(ValueError, "p95 at or under"):
                    r.require_launch_speed(info, "fixture-run-id")

    def test_the_gates_limit_and_fixed_ratios_are_the_walks(self):
        spec = importlib.util.spec_from_file_location(
            "launch_speed_walk", Path(__file__).with_name("testvm") / "launch-speed-walk.py")
        walk = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(walk)
        self.assertEqual(m.LAUNCH_SPEED_LIMIT_MS, walk.LIMIT_MS)
        self.assertEqual((m.LAUNCH_SPEED_WARM_RATIO, m.LAUNCH_SPEED_COLD_RATIO), (walk.WARM_RATIO, walk.COLD_RATIO))

    def test_a_walk_that_stopped_before_its_end_is_refused_however_its_steps_went(self):
        # Review rv-20261021T163510Z-b612361c-0e62, finding 3: the walk rewrites report.json after
        # every step, and publish accepted any nonempty all-PASS list, so a walk that stopped after
        # `identity` published. Red before the gate required every step and the walk's own end.
        r = self.runner()
        info = {**self.CANDIDATE_INFO, "new_user_walk_required": True}
        walk = r.new_user_walk_dir("fixture-run-id")
        walk.mkdir(parents=True, exist_ok=True)
        cases = (
            ("identity only", [{"step": "identity", "outcome": "PASS"}], False),
            ("every step, no recorded end", [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS], False),
            ("a step missing, marked complete",
             [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS if s != "accounts"], True),
        )
        for what, steps, complete in cases:
            with self.subTest(what):
                (walk / "report.json").write_text(json.dumps({"expect_sha": info["build_commit"], "steps": steps,
                                                              **({"complete": True} if complete else {})}))
                with self.assertRaisesRegex(ValueError, "did not walk to its end"):
                    r.require_new_user_walk(info, "fixture-run-id")
        (walk / "report.json").write_text(json.dumps({"expect_sha": info["build_commit"], "complete": True,
            "steps": [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]}))
        self.assertTrue(r.require_new_user_walk(info, "fixture-run-id")["complete"])

    def test_the_gates_step_list_is_the_walks(self):
        spec = importlib.util.spec_from_file_location(
            "new_user_walk", Path(__file__).with_name("testvm") / "new-user-walk.py")
        walk = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(walk)
        self.assertEqual(list(m.NEW_USER_WALK_STEPS), walk.STEPS)

    def test_a_new_user_walk_that_fails_fails_the_build_and_publish_refuses_the_candidate(self):
        # The dead end a new user hit on 1.2.1, as the walk reports it.
        steps = [{"step": "identity", "outcome": "PASS"}, {"step": "setup", "outcome": "PASS"},
                 {"step": "signed-out", "outcome": "FAIL",
                  "detail": "message 1: the turn ended as 'transient', not as \"not signed in\""}]
        r, _ = self.build_that_walks_as_a_new_user(steps)
        with contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(RuntimeError, "A NEW USER'S FIRST RUN OF IT FAILED"):
            r.perform("build", no_host_screen=True)
        (self.root / "state" / "source").mkdir(parents=True, exist_ok=True)
        publisher = self.runner()
        publisher.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(ValueError, "signed-out: message 1"):
            publisher.perform("publish", run_id="fixture-run-id")
        publisher.command.assert_not_called()
        # No walk at all is refused too; a candidate from before the requirement is not.
        report, = publisher.new_user_walk_dir("fixture-run-id").glob("attempt-*/walk/report.json")
        report.unlink()
        info = {**self.CANDIDATE_INFO, "new_user_walk_required": True}
        with self.assertRaisesRegex(ValueError, "no new-user walk"):
            publisher.require_new_user_walk(info, "fixture-run-id")
        self.assertIsNone(publisher.require_new_user_walk(dict(self.CANDIDATE_INFO), "fixture-run-id"))

    # ---- guest memory is asked at once, never found at an hour's end ----
    # A shortfall used to be reported only at the slot wait's deadline ("guest slot refused after
    # N s: a guest needs ... MB"). On main the VM phase starts its slot wait whatever the memory
    # and says nothing until it ends, so these are red there. The figures are synthetic: a 32768 MB
    # machine, a 5120 MB guest, the 4096 MB default floor. Here a shortfall is reported AT ONCE, naming what holds it; the slot wait goes on while
    # processes hold enough to cover it, and only a shortfall no process could free ends the phase.
    SHORT_FOR_GOOD = {"fits": False, "waitable": False, "running": [], "needed_mb": 1024, "freeable_mb": 600,
                      "reason": (
        "a guest needs 5120 MB: 8192 MB available, 0 MB still owed to 0 running guest(s), would leave "
        "3072 MB (floor 4096 MB, default); 1024 MB more must be free; kernel leak data.kalloc.1024 holds "
        "4.0 GB; only a restart returns it; largest apps by memory: AppOne 2300 MB")}
    # Short by a little, while apps and other agents' builds hold gigabytes that end within minutes.
    SHORT_FOR_NOW = {"fits": False, "waitable": True, "running": [], "needed_mb": 416, "freeable_mb": 6200,
                     "reason": (
        "a guest needs 5120 MB: 8800 MB available, 0 MB still owed to 0 running guest(s), would leave "
        "3680 MB (floor 4096 MB, default); 416 MB more must be free; largest apps by memory: "
        "AppOne 2300 MB, AppTwo 800 MB")}

    @staticmethod
    def slot_waits(calls):
        return [Path(str(a[1])).name for a, _ in calls if Path(str(a[1])).name in ("gui-proof-in-vm.sh", "run-walk.py")]

    def test_a_shortfall_processes_could_free_is_reported_at_once_and_the_slot_wait_goes_on(self):
        """Second review, P2: memory other agents' builds hold for minutes must not end the phase."""
        r, calls = self.build_that_takes_its_vm_proof("pass")
        r.guest_memory_fit = Mock(return_value=dict(self.SHORT_FOR_NOW))
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build", no_host_screen=True)
        self.assertEqual(self.slot_waits(calls), ["gui-proof-in-vm.sh"], "the slot wait, and its hold, still run")
        out = buf.getvalue()
        before = out.index("GUEST MEMORY SHORT BEFORE THE GATES: a guest needs 5120 MB")
        self.assertLess(before, out.index("Building "), "reported before the gates, not at the hour's end")
        entry = out.index("GUEST MEMORY SHORT ON ENTERING THE VM BOOT PROOF")
        self.assertLess(entry, out.index("VM boot proof PASSED"), "reported before the slot wait, not after it")
        for words in ("416 MB more must be free", "AppOne 2300 MB", "6200 MB, 416 MB needed",
                      "the slot wait goes on, new test and proof admissions are held while it waits"):
            self.assertIn(words, out[entry:])

    def test_a_shortfall_only_a_restart_frees_ends_the_vm_phase_at_once_naming_the_leak(self):
        r, calls = self.build_that_takes_its_vm_proof("pass")
        r.guest_memory_fit = Mock(return_value=dict(self.SHORT_FOR_GOOD))
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), \
                self.assertRaisesRegex(RuntimeError, "ITS BOOT WAS NOT PROVEN IN THE TEST VM") as caught:
            r.perform("build", no_host_screen=True)
        self.assertEqual(self.slot_waits(calls), [], "a shortfall no slot wait can clear never starts one")
        for words in ("Nothing waited for a slot", "kernel leak data.kalloc.1024 holds 4.0 GB; only a restart",
                      "than every process on this Mac holds (600 MB)", "only a restart of this Mac does",
                      "Restart to free memory for the boot proof",
                      "Resume with nightly-local.py resume-proofs --run fixture-run-id"):
            self.assertIn(words, str(caught.exception))
        out = buf.getvalue()
        # Asked before the gates as well, and said then, not refused: the build still went on.
        before = out.index("GUEST MEMORY SHORT: a test-VM guest does not fit in memory before the gates")
        self.assertLess(before, out.index("Building "))
        self.assertIn("unless this Mac is restarted before then; the gates go on", out)
        self.assertIn("on entering the VM boot proof", out)
        self.assertIn("Candidate build", out)

    def test_a_shortfall_running_guests_hold_is_reported_and_left_to_the_slot_wait(self):
        r, calls = self.build_that_takes_its_vm_proof("pass")
        r.guest_memory_fit = Mock(return_value={"fits": False, "waitable": True, "running": ["walk-a"],
                                                "needed_mb": 900, "freeable_mb": 5120,
                                                "reason": "a guest needs 5120 MB: ... 5070 MB still owed"})
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build", no_host_screen=True)
        self.assertEqual(self.slot_waits(calls), ["gui-proof-in-vm.sh"])
        self.assertIn("running guests walk-a among them: the slot wait goes on", buf.getvalue())

    def test_a_guest_memory_check_that_cannot_be_asked_leaves_the_decision_to_the_slot_wait(self):
        r, calls = self.build_that_takes_its_vm_proof("pass")
        r.guest_memory_fit = Mock(return_value={"error": "tart could not say which guests are running"})
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("build", no_host_screen=True)
        self.assertEqual(self.slot_waits(calls), ["gui-proof-in-vm.sh"])
        self.assertIn("not checked (tart could not say", buf.getvalue())

    def test_the_new_user_walk_asks_again_on_entry_and_ends_at_once_when_only_a_restart_frees_it(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        r, calls = self.build_that_walks_as_a_new_user(passed)
        # Fits before the gates and for the boot proof; the kernel's leak grew before the walk.
        r.guest_memory_fit = Mock(side_effect=[dict(GUEST_FITS), dict(GUEST_FITS), dict(self.SHORT_FOR_GOOD)])
        with contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(RuntimeError, "A NEW USER'S FIRST RUN OF IT WAS NOT WALKED") as caught:
            r.perform("build", no_host_screen=True)
        self.assertEqual(self.slot_waits(calls), ["gui-proof-in-vm.sh"], "the walk never started its slot wait")
        self.assertIn("kernel leak data.kalloc.1024", str(caught.exception))
        self.assertEqual(r.guest_memory_fit.call_count, 3)

    def test_each_vm_phase_s_slot_wait_names_itself_so_reserve_holds_other_admissions(self):
        passed = [{"step": s, "outcome": "PASS"} for s in m.NEW_USER_WALK_STEPS]
        r, calls = self.build_that_walks_as_a_new_user(passed)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("build", no_host_screen=True)
        named = [(Path(str(a[1])).name, k["env_extra"].get(m.NIGHTLY_WAIT_ENV)) for a, k in calls
                 if Path(str(a[1])).name in ("gui-proof-in-vm.sh", "run-walk.py")]
        self.assertEqual(named, [("gui-proof-in-vm.sh", "vm-boot-proof (run fixture-run-id)"),
                                 ("run-walk.py", "new-user-walk (run fixture-run-id)"),
                                 ("run-walk.py", "launch-speed (run fixture-run-id)")])
        self.assertEqual(m.NIGHTLY_WAIT_ENV, "TESTVM_NIGHTLY_WAIT", "the name testvm/slots.py reads")

    def test_the_memory_question_is_slots_py_fits_and_a_garbled_answer_is_not_a_pass(self):
        r = self.runner()
        r.env, r.vm_settings = {"PATH": os.environ.get("PATH", "")}, {"TESTVM_RAM_MB": "5120"}
        stand_in = self.root / "slots.py"
        for body, expect in (
                ('import json, os, sys; assert sys.argv[1:] == ["fits"]; '
                 'print(json.dumps({"fits": False, "reason": os.environ["TESTVM_RAM_MB"], "waitable": False, '
                 '"running": []})); sys.exit(75)', {"fits": False, "reason": "5120"}),
                ('import sys; print("tart: not installed", file=sys.stderr); sys.exit(75)',
                 {"error": "tart: not installed"})):
            stand_in.write_text(body)
            with patch.object(m, "GUEST_FIT_SCRIPT", stand_in):
                answer = GUEST_MEMORY_FIT(r)
            for key, value in expect.items():
                self.assertEqual(answer.get(key), value, answer)

    def test_a_vm_proof_that_fails_fails_the_build_and_still_shows_the_candidate(self):
        r, _ = self.build_that_takes_its_vm_proof("fail:no-window")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), \
                self.assertRaisesRegex(RuntimeError, "THE CANDIDATE IS BUILT, AND ITS BOOT WAS NOT PROVEN"):
            r.perform("build", no_host_screen=True)
        self.assertIn("Candidate build", buf.getvalue())
        # The failed proof is kept and publish refuses it: a failed boot is not evidence.
        (self.root / "state" / "source").mkdir(parents=True, exist_ok=True)
        publisher = self.runner()
        publisher.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(ValueError, "not a pass"):
            publisher.perform("publish", run_id="fixture-run-id")
        publisher.command.assert_not_called()

    def test_publish_calls_finish_without_signing_credentials(self):
        r = self.runner()
        (self.root / "state" / "source").mkdir(parents=True)
        out = self.root / "state" / "releases" / self.CANDIDATE_INFO["tag"]
        self.write_candidate(out)
        r.record_run(self.CANDIDATE_INFO["run_id"], out)
        r.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        r.checkout.assert_not_called()
        r.plan.assert_not_called()
        args, kwargs = r.command.call_args
        self.assertEqual(args[2], "finish")
        self.assertEqual(Path(args[args.index("--out") + 1]), out)
        self.assertNotIn("credentials", kwargs)
        self.assertEqual(r.published_reported, [(self.CANDIDATE_INFO["tag"], False)])

    # ---- 2026-12-12: nothing is published while a live service differs from main ----------
    def live_publisher(self, answer):
        """A candidate ready to publish whose live check (the real method) gets `answer`."""
        r = self.runner()
        (self.root / "state" / "source").mkdir(parents=True)
        out = self.root / "state" / "releases" / self.CANDIDATE_INFO["tag"]
        self.write_candidate(out, {**self.CANDIDATE_INFO, "live_services_required": True})
        r.record_run(self.CANDIDATE_INFO["run_id"], out)
        r.require_live_services = types.MethodType(REQUIRE_LIVE_SERVICES, r)
        def command(*args, **kwargs):
            if len(args) > 3 and args[2:4] == ("live", "check"):
                return json.dumps({"ok": True, "result": answer})
            return None
        r.command = Mock(side_effect=command)
        return r

    def test_publish_refuses_while_a_live_service_differs_from_main(self):
        r = self.live_publisher({"matches": False, "checked": [], "listed": [], "differs": [
            {"name": "richos-connect", "why": ["connect-worker.mjs is 41b1d161a16cb085, this checkout's is d2a356094eb8e13a"]},
            {"name": "richos-report-test", "why": ["deployed, and nothing describes it"]}]})
        (self.root / "state" / m.LIVE_SERVICES).write_text("{}")
        with contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(ValueError, r"differs from main.*richos-connect: connect-worker.mjs is 41b1d161a16cb085.*"
                                                   r"richos-report-test: deployed, and nothing describes it"):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        self.assertNotIn("finish", [c.args[2] for c in r.command.call_args_list if len(c.args) > 2])
        self.assertFalse(getattr(r, "published_reported", None))

    def test_publish_checks_the_live_services_from_the_build_checkout_then_publishes(self):
        r = self.live_publisher({"matches": True, "differs": [], "checked": [{"name": "richos-connect"}, {"name": "richos-report"}],
                                 "listed": [{"name": "richos-update-policy", "deployed": False, "why": "waits on the CEO"}]})
        (self.root / "state" / m.LIVE_SERVICES).write_text("{}")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        calls = [c.args for c in r.command.call_args_list]
        live = next(i for i, a in enumerate(calls) if a[2:4] == ("live", "check"))
        finish = next(i for i, a in enumerate(calls) if len(a) > 2 and a[2] == "finish")
        self.assertLess(live, finish, "the live check comes before anything is uploaded")
        self.assertEqual(Path(calls[live][1]), r.source / "richos/mobile/cli/mobile.mjs")
        self.assertEqual(Path(calls[live][4]), self.root / "state" / m.LIVE_SERVICES)
        self.assertIn("Live services accepted: richos-connect, richos-report match main; not compared, "
                      "open decisions: richos-update-policy (waits on the CEO)", buf.getvalue())

    def test_a_candidate_built_before_the_live_check_keeps_its_contract(self):
        r = self.live_publisher({"matches": False, "checked": [], "listed": [], "differs": [{"name": "x", "why": ["y"]}]})
        out = self.root / "state" / "releases" / self.CANDIDATE_INFO["tag"]
        self.write_candidate(out)  # CANDIDATE_INFO carries no live_services_required
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        self.assertNotIn(("live", "check"), [c.args[2:4] for c in r.command.call_args_list])

    def test_every_new_candidate_requires_the_live_check(self):
        # The build plan, which nightly.py copies into the candidate, carries the requirement.
        r, calls = self.build_that_takes_its_vm_proof("pass")
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("build", no_host_screen=True)
        plan = next(a[a.index("--plan") + 1] for a, _ in calls if a[2] == "build")
        self.assertIs(json.loads(Path(plan).read_text()).get("live_services_required"), True)

    def test_publish_refuses_without_the_live_services_profile(self):
        r = self.live_publisher({"matches": True, "differs": [], "checked": [], "listed": []})
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(ValueError, "live-services.json does not exist"):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        self.assertFalse(getattr(r, "published_reported", None))

    def moved_worktree(self):
        """A real repository whose dedicated worktree built a release commit, then moved.

        The release commit exists only on the remote's candidate ref, the way a fresh clone
        of this repository sees it; the worktree is then checked out on main, which is what a
        `check` or another `build` does to it (hunt part 2, section 16).
        """
        git = ["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
               "-c", "core.hooksPath=/dev/null"]
        def run(*args, cwd):
            return subprocess.run([*git, *args], cwd=cwd, check=True, capture_output=True,
                                  text=True).stdout.strip()
        remote, repo, other = self.root / "remote.git", self.root / "repo", self.root / "other"
        run("init", "-q", "--bare", str(remote), cwd=self.root)
        run("init", "-q", "-b", "main", str(repo), cwd=self.root)
        (repo / "VERSION").write_text("1.2.0\n")
        run("add", ".", cwd=repo)
        run("commit", "-qm", "source", cwd=repo)
        run("remote", "add", "origin", str(remote), cwd=repo)
        run("push", "-q", "origin", "main", cwd=repo)
        run("clone", "-q", str(remote), str(other), cwd=self.root)
        (other / "nightly-build.json").write_text("{}\n")
        run("add", ".", cwd=other)
        run("commit", "-qm", "Build v1.2.0-nightly.20260916.1", cwd=other)
        build_commit = run("rev-parse", "HEAD", cwd=other)
        run("push", "-q", "origin", f"{build_commit}:refs/candidates/1", cwd=other)
        source = self.root / "state" / "source"
        run("worktree", "add", "-q", "--detach", str(source), "main", cwd=repo)
        info = {**self.CANDIDATE_INFO, "build_commit": build_commit}
        r = self.runner()
        r.restore_build_commit = types.MethodType(m.Runner.restore_build_commit, r)
        r.repo = repo
        at_finish = []
        def command(*args, cwd=None, capture=False, **kwargs):
            if len(args) > 2 and args[2] == "finish":
                at_finish.append(run("rev-parse", "HEAD", cwd=source))
                return None
            result = subprocess.run([str(a) for a in args], cwd=cwd or r.source,
                                    capture_output=True, text=True)
            if result.returncode:
                raise RuntimeError(f"{Path(str(args[0])).name} failed (exit {result.returncode})")
            return result.stdout.strip() if capture else None
        r.command = Mock(side_effect=command)
        out = self.root / "state" / "releases" / info["tag"]
        out.mkdir(parents=True)
        (out / "candidate.json").write_text(json.dumps({"info": info, "files": {}}))
        r.record_run(info["run_id"], out)
        return r, source, build_commit, at_finish, run

    def test_publish_puts_the_build_commit_back_instead_of_asking_for_a_rebuild(self):
        r, source, build_commit, at_finish, run = self.moved_worktree()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        # finish ran, from the commit the candidate was built from; nothing was rebuilt.
        self.assertEqual(at_finish, [build_commit])
        self.assertFalse([c for c in r.command.call_args_list
                          if len(c.args) > 2 and c.args[2] in ("build", "run")])
        self.assertIn(build_commit[:12], r.log.getvalue())

    def test_publish_never_discards_changes_in_the_dedicated_worktree(self):
        r, source, build_commit, at_finish, run = self.moved_worktree()
        (source / "VERSION").write_text("someone's edit\n")
        with contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(ValueError, "nightly worktree has changes"):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        self.assertEqual(at_finish, [])
        self.assertEqual((source / "VERSION").read_text(), "someone's edit\n")

    def test_candidate_prints_without_touching_anything(self):
        r = self.runner()
        out = self.root / "state" / "releases" / self.CANDIDATE_INFO["tag"]
        self.write_candidate(out)
        r.record_run(self.CANDIDATE_INFO["run_id"], out)
        r.command = Mock()
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.perform("candidate", run_id=self.CANDIDATE_INFO["run_id"])
        r.command.assert_not_called()
        r.checkout.assert_not_called()
        r.plan.assert_not_called()
        self.assertIn(str(out), buf.getvalue())
        self.assertIn("Candidate build 1:", buf.getvalue())
        self.assertIn("no public version tag or release-list entry", buf.getvalue())
        self.assertIn("RICHOS_ACTIVATION=regular", buf.getvalue())
        self.assertIn(f"publish --run {self.CANDIDATE_INFO['run_id']}", buf.getvalue())

    def test_a_superseded_stable_run_cannot_open_its_replacement(self):
        spec = importlib.util.spec_from_file_location("stable_release", Path(m.__file__).with_name("nightly.py"))
        release = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(release)

        r = self.runner()
        out = r.state / "releases" / "v1.2.0"
        out.mkdir(parents=True)
        old = {**self.CANDIDATE_INFO, "run_id": "older-attempt", "channel": "stable",
               "tag": "v1.2.0", "reservation_ref": "refs/candidates/stable/v1.2.0"}
        new = {**old, "run_id": "replacement-attempt", "build_commit": "c" * 40}
        (out / "build-info.json").write_text(json.dumps(old))
        (out / "candidate.json").write_text(json.dumps({"info": old}))
        r.record_run(old["run_id"], out)
        self.assertEqual(r.load_candidate(old["run_id"]), (out, old))

        release.clear_superseded_stable_attempt(new, out)
        self.assertFalse(out.exists())
        out.mkdir()
        (out / "candidate.json").write_text(json.dumps({"info": new}))
        r.record_run(new["run_id"], out)

        r.command.reset_mock()
        for command in ("candidate", "resume-proofs", "publish"):
            with self.subTest(command=command), self.assertRaisesRegex(
                    ValueError, "older-attempt.*superseded.*replacement-attempt"):
                r.perform(command, run_id=old["run_id"])
        r.command.assert_not_called()
        self.assertEqual(r.load_candidate(new["run_id"]), (out, new))

    def test_publish_and_candidate_require_a_recorded_run(self):
        r = self.runner()
        for command in ("publish", "candidate"):
            with self.subTest(command=command):
                with self.assertRaisesRegex(ValueError, "no recorded build"):
                    r.perform(command, run_id="never-built")
        r.command.assert_not_called()

    def test_publish_and_candidate_require_a_run_id(self):
        r = self.runner()
        for command in ("publish", "candidate"):
            with self.subTest(command=command):
                with self.assertRaisesRegex(ValueError, "valid --run"):
                    r.perform(command, run_id=None)

    def test_failed_gates_do_not_publish(self):
        for method in ("preflight", "runtime", "gates"):
            with self.subTest(method=method):
                r = self.runner()
                getattr(r, method).side_effect = RuntimeError("failed")
                with self.assertRaises(RuntimeError):
                    r.perform("release")
                r.command.assert_not_called()

    def test_fresh_plan_can_skip_after_checks(self):
        r = self.runner()
        r.plan.side_effect = [r.plan.return_value,
                             (self.root / "plan.json", {"build": False, "reason": "already published"})]
        r.perform("release")
        r.command.assert_not_called()

    def test_the_ui_suite_writes_nowhere_another_gates_leak_canary_watches(self):
        # Audit R5: workspace-mutants runs ci-shard.sh from `source`, whose leak canary fails
        # its unit for any new or changed `git status` line there, while the UI suite rewrites
        # committed screenshots in its own checkout. So its checkout must not be `source`.
        r, seen = self.gate_commands()
        calls = []

        def record(args, **kwargs):
            calls.append(([str(a) for a in args], Path(kwargs["cwd"])))
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), \
                contextlib.redirect_stdout(io.StringIO()):
            r.ui_suite()
        ui = [cwd for argv, cwd in calls if "run.js" in " ".join(argv)]
        self.assertEqual(len(ui), 1, calls)
        self.assertNotEqual(ui[0], r.source / m.UI_TESTS)
        self.assertFalse(ui[0].is_relative_to(r.source), f"the UI suite ran inside {r.source}: {ui[0]}")
        # ...and what it changed is looked for, and put back, THERE.
        status = [cwd for argv, cwd in calls if argv[:3] == ["git", "status", "--porcelain"]]
        self.assertEqual(status, [ui[0].parents[len(m.UI_TESTS.parts) - 1]], calls)

    def test_the_ui_worktree_is_this_commit_and_a_leftover_change_never_survives(self):
        repo = self.root / "repo"
        repo.mkdir()

        def git(*args, cwd=repo):
            return subprocess.check_output(["git", *args], cwd=cwd, text=True,
                                           stderr=subprocess.DEVNULL).strip()
        git("init", "-b", "main")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "fixture@example.invalid")
        git("config", "core.hooksPath", "/dev/null")
        (repo / "shot.png").write_text("committed picture")
        git("add", ".")
        git("commit", "-m", "one")
        first = git("rev-parse", "HEAD")
        state = self.root / "state"
        state.mkdir()
        with (self.root / "commands.log").open("w") as log:
            r = m.Runner(repo, state, self.private_budget()[0], log)
            git("worktree", "add", "--detach", str(r.source), first)
            tree = r.ui_checkout()
            self.assertNotEqual(tree.resolve(), r.source.resolve())
            self.assertEqual(git("rev-parse", "HEAD", cwd=tree), first)
            # A run that died before its restore left a rewritten shot behind.
            (tree / "shot.png").write_text("rewritten by a shard")
            (repo / "shot.png").write_text("committed picture, two")
            git("commit", "-am", "two")
            second = git("rev-parse", "HEAD")
            git("checkout", "--detach", second, cwd=r.source)
            self.assertEqual(r.ui_checkout(), tree)
            self.assertEqual(git("rev-parse", "HEAD", cwd=tree), second)
            self.assertEqual((tree / "shot.png").read_text(), "committed picture, two")
            self.assertEqual(git("status", "--porcelain", cwd=r.source), "")
            # Something else at that path is refused, never adopted or overwritten.
            other = self.root / "other"
            other.mkdir()
            git("init", "-b", "main", cwd=other)
            with patch.object(m.Runner, "UI_CHECKOUT", "../other"), \
                    self.assertRaisesRegex(ValueError, "not the UI suite's worktree"):
                r.ui_checkout()

    def test_checkout_uses_remote_main_without_touching_developer_edits(self):
        repo, remote = self.root / "repo", self.root / "remote.git"
        repo.mkdir()
        def git(*args, cwd=repo):
            return subprocess.check_output(["git", *args], cwd=cwd, text=True, stderr=subprocess.DEVNULL).strip()
        git("init", "--bare", str(remote))
        git("init", "-b", "main")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "fixture@example.invalid")
        git("config", "core.hooksPath", "/dev/null")
        (repo / "source").write_text("committed")
        git("add", ".")
        git("commit", "-m", "source")
        sha = git("rev-parse", "HEAD")
        git("remote", "add", "origin", str(remote))
        git("push", "origin", "main")
        (repo / "source").write_text("uncommitted developer work")
        state = self.root / "state"
        state.mkdir()
        with (self.root / "commands.log").open("w") as log:
            r = m.Runner(repo, state, os.environ.copy(), log)
            self.assertEqual(r.checkout(), sha)
            self.assertEqual((r.source / "source").read_text(), "committed")
            self.assertEqual((repo / "source").read_text(), "uncommitted developer work")
            self.assertEqual(r.checkout(), sha)
            (r.source / "unexpected").write_text("do not delete")
            with self.assertRaisesRegex(ValueError, "has changes"):
                r.checkout()
            self.assertTrue((r.source / "unexpected").exists())

    def test_dedicated_source_accepts_only_untracked_regular_finder_metadata(self):
        repo, state = self.root / "repo", self.root / "state"
        repo.mkdir()
        state.mkdir()
        source = state / "source"

        def git(*args, cwd=repo):
            return subprocess.check_output(
                ["git", "-c", "core.hooksPath=/dev/null", "-c", "core.excludesFile=/dev/null",
                 "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", *args],
                cwd=cwd, text=True, stderr=subprocess.DEVNULL).strip()

        git("init", "-b", "main")
        git("commit", "--allow-empty", "-m", "fixture")
        git("worktree", "add", "--detach", str(source))
        runner = m.Runner(repo, state, {}, io.StringIO())

        def capture_git(*argv, cwd=None, capture=False):
            self.assertTrue(capture)
            self.assertEqual(argv[0], "git")
            return git(*argv[1:], cwd=cwd or source)

        runner.command = capture_git
        metadata = [source / ".DS_Store", source / "nested folder" / ".DS_Store"]
        metadata[1].parent.mkdir()
        for path in metadata:
            path.write_text("finder fixture")

        other = source / "untracked"
        other.write_text("leave in place")
        with self.assertRaisesRegex(ValueError, "has changes"):
            runner.require_clean_dedicated_source()
        self.assertTrue(all(path.is_file() for path in metadata))
        other.unlink()

        git("add", "-f", "--", ".DS_Store", cwd=source)
        with self.assertRaisesRegex(ValueError, "has changes"):
            runner.require_clean_dedicated_source()
        git("reset", "HEAD", "--", ".DS_Store", cwd=source)

        runner.require_clean_dedicated_source()
        self.assertTrue(all(path.is_file() for path in metadata))
        metadata[0].unlink()
        metadata[0].symlink_to(repo)
        with self.assertRaisesRegex(ValueError, "has changes"):
            runner.require_clean_dedicated_source()
        self.assertTrue(metadata[0].is_symlink())

    # ---- where the time goes, and the one gate a land is allowed to have already run ----

    def gate_commands(self, checks_done_at_land=None):
        """Every gate subprocess a build would launch, as plain argv lists."""
        r = m.Runner(self.root, self.root / "state",
                     {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"},
                     io.StringIO())
        seen = []

        def record(args, **kwargs):
            seen.append([str(a) for a in args])
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), \
                contextlib.redirect_stdout(io.StringIO()):
            r.gates(checks_done_at_land)
        return r, seen

    def test_default_runs_every_gate_and_names_each_one_in_the_timings(self):
        r, seen = self.gate_commands()
        self.assertEqual(len(seen), 13)
        self.assertEqual(r.skipped, {})
        # ORDER IS PART OF THE ASSERTION, not incidental. The release smoke is first
        # because it is the cheapest refusal in the build (0.2 s against ~950 s), and the
        # defect class it catches -- a release-only step that rotted since the last
        # release -- is otherwise found by the release that needed it.
        self.assertEqual([name for name, _, _ in r.timings],
                         ["gates/release-smoke", "gates/core-tests", "gates/updater-tests",
                          "gates/script-suites", "gates/lint-tauri", m.WORKSPACE_MUTANTS_GATE,
                          m.UI_SUITE_GATE, "gates/privacy-sweep", "gates/compact-window", "gates-wall-clock"])
        # The workspace-spec mutation pass runs HERE, before every nightly, and on no land
        # (CEO, 2026-09-23, "Only before nightlies"): the unit through ci-shard.sh, with the
        # opt-in stated at this call site.
        mut = [argv for argv in seen if "fourteen.txt" in " ".join(argv)]
        self.assertEqual(len(mut), 1)
        self.assertIn("proof-run.py", " ".join(mut[0]))
        self.assertEqual(Path(mut[0][mut[0].index("--commands") + 1]).read_text().strip(),
                         "cd richos/engine && bash scripts/ci-shard.sh --only-units " +
                         "mega-lander/tests/workspace-spec-fourteen.test.sh")
        lint = [argv for argv in seen if any(a.endswith('/lint.sh') for a in argv)]
        self.assertEqual(lint, [["bash", str(r.source / m.SCRIPTS / "lint.sh"), "--all",
                                 "--suite-results", str(r.state / m.SUITE_RESULTS)]])
        smoke = [argv for argv in seen if "release-smoke" in " ".join(argv)]
        self.assertEqual(len(smoke), 1, seen)
        self.assertTrue([a for a in smoke[0] if a.endswith("nightly.py")], smoke)
        # THE UI SUITE IS ONE SUBPROCESS, not a fan-out written beside `command()`. If this
        # ever counts more than one `run.js`, the shards have been hoisted back into this
        # file and every assertion in this class about a gate's argv and environment has
        # quietly stopped covering four of the five gates.
        ui = [argv for argv in seen if "run.js" in " ".join(argv)]
        self.assertEqual(len(ui), 1, seen)
        self.assertIn(f"--shards={m.UI_SHARDS}", ui[0])
        # THE SUITE WRITES TO ITS OWN CHECKOUT (lib/harness.js:publishShot rewrites a
        # committed screenshot whose picture changed), and `checkout()` refuses a dirty
        # worktree on the NEXT build. So the gate asks git what moved. Losing this call
        # would not fail anything today; it would refuse to start tomorrow.
        self.assertTrue([argv for argv in seen if argv[:3] == ["git", "status", "--porcelain"]],
                        seen)

    def test_the_flag_alone_drops_nothing_a_land_did_not_prove(self):
        """`--checks-done-at-land` may drop what a land ran and NOTHING else.

        It does not run the updater crate, the fourteen script suites or the privacy sweep,
        so those stay on the candidate path no matter what the flag says. A flag that grew
        to cover them would be trading a gate for time nobody measured.

        THE SHA ALONE PROVES NO SCOPE (hunt part 2, finding 24). The core tests used to go
        on the sha alone, "because the land ALWAYS runs them". It does not: proof-for.sh
        selects only the integration target or the `--lib module::` tests a change touches,
        so a matching sha says which tree was checked, never how much of richos-core was.
        Both skips now need evidence of the whole gate on this tree (the land's receipt for
        the core tests, the coverage proof for the UI suite); with neither on this machine,
        both gates run, which is the safe direction for a missing file to fail in.
        """
        r, seen = self.gate_commands("a" * 40)
        joined = [" ".join(argv) for argv in seen]
        self.assertTrue([c for c in joined if "cargo test " in c and "-p richos-core" in c], joined)
        self.assertNotIn(m.LAND_PROVEN_GATE, r.skipped)
        self.assertTrue([c for c in joined if "richos-user-update" in c], joined)
        self.assertTrue([c for c in joined if "run-tests.sh" in c], joined)
        self.assertTrue([c for c in joined if "named-persons.sh" in c], joined)
        # The release smoke is NEVER dropped by this flag. A land does not run it, and
        # its input is the release path itself rather than a tree whose sha was proved.
        self.assertTrue([c for c in joined if "release-smoke" in c], joined)
        # NO PROOF ON THIS MACHINE: every gate runs, and none is recorded as skipped.
        self.assertEqual(len(seen), 13)
        # The workspace-spec mutation pass is never dropped by this flag: a land does not run it
        # (CEO, 2026-09-23, "Only before nightlies"), so there is nothing a land proved.
        self.assertTrue([c for c in joined if "fourteen.txt" in c], joined)
        self.assertTrue([c for c in joined if "run.js" in c], joined)
        self.assertNotIn(m.UI_SUITE_GATE, r.skipped)

    def landed_repository(self, commands, not_run=()):
        """A real repository whose HEAD tree has autocheck's land receipt, and HEAD's sha.

        The receipt is written exactly where and how autocheck.py's land_check writes one
        (`<git-common-dir>/richos-autocheck/land/<tree>`, JSON with `commands` and `not_run`),
        so this case reads the file the land really leaves, not a shape invented for it."""
        repo = self.root / "landed"
        repo.mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}

        def git(*args):
            return subprocess.run(
                ["git", "-C", str(repo), "-c", "user.name=fixture",
                 "-c", "user.email=fixture@example.invalid", "-c", "core.hooksPath=/dev/null",
                 "-c", "commit.gpgsign=false", *args],
                check=True, env=env, capture_output=True, text=True).stdout.strip()

        git("init", "-q")
        (repo / "tree.txt").write_text("the landed tree\n")
        git("add", "-A")
        git("commit", "-q", "-m", "fixture land")
        sha, tree = git("rev-parse", "HEAD"), git("rev-parse", "HEAD^{tree}")
        receipt = repo / ".git" / "richos-autocheck" / "land" / tree
        receipt.parent.mkdir(parents=True)
        receipt.write_text(json.dumps({
            "tree": tree, "what": "merge into main", "commands": list(commands),
            "not_run": [{"check": c, "why": "no-screen", "suites": []} for c in not_run],
            "seconds": 1.0, "at": "2026-09-30T00:00:00Z"}) + "\n")
        return repo, sha

    def core_gate(self, repo, sha):
        """(runner, whether `cargo test -p richos-core` was launched) for gates(sha)."""
        r = m.Runner(repo, self.root / "state",
                     {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"},
                     io.StringIO())
        seen = []

        def record(args, **kwargs):
            seen.append(" ".join(str(a) for a in args))
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), \
                contextlib.redirect_stdout(io.StringIO()):
            r.gates(sha)
        self.assertEqual(sum("--example compact_window" in c for c in seen), 1)
        return r, any("cargo test " in c and "-p richos-core" in c for c in seen)

    def test_the_core_tests_are_skipped_only_on_a_land_receipt_that_ran_the_whole_crate(self):
        """A land's receipt for this tree has to show `cargo test -p richos-core` unfiltered.

        proof-for.sh writes that command only when the whole crate is selected (its manifest
        changed); for an ordinary change it writes `--test <target>` or `--lib <module>::`,
        and those passing say nothing about the rest of the crate (hunt part 2, finding 24).
        """
        whole = "cd richos/app && cargo test -p richos-core"  # proof-for.sh's line, verbatim
        cases = (
            ("only the module the change touched", [whole + " --lib session::"], (), False),
            ("only an integration target", [whole + " --test resume"], (), False),
            ("the whole crate, listed as not run", [whole], [whole], False),
            ("the whole crate, run and passed", [whole + " --lib session::", whole], (), True),
        )
        for label, commands, not_run, skipped in cases:
            with self.subTest(label):
                for leftover in (self.root / "landed", self.root / "state"):
                    shutil.rmtree(leftover, ignore_errors=True)
                repo, sha = self.landed_repository(commands, not_run)
                r, ran = self.core_gate(repo, sha)
                self.assertEqual(ran, not skipped)
                self.assertEqual(m.LAND_PROVEN_GATE in r.skipped, skipped)
                if skipped:
                    self.assertIn(sha, r.skipped[m.LAND_PROVEN_GATE])
                    self.assertIn("land receipt", r.skipped[m.LAND_PROVEN_GATE])

    def test_a_ui_coverage_proof_for_this_sha_drops_the_ui_suite_and_a_wrong_one_refuses(self):
        """The proof is read the way every other proof in this file is: by its commit.

        A file named after the right sha whose CONTENTS name a different tree is the most
        useful lie available here -- it would buy 378 s by certifying a run over something
        else -- so both are checked, and disagreement raises rather than silently running
        the suite.
        """
        sha = "a" * 40
        r = m.Runner(self.root, self.root / "state",
                     {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"},
                     io.StringIO())
        proof_path = r.ui_proof_path(sha)
        proof_path.parent.mkdir(parents=True, exist_ok=True)

        # No file at all: nothing is accepted and nothing is raised.
        self.assertIsNone(r.accept_ui_proof(sha))

        proof_path.write_text(json.dumps(
            {"proof": "ui-suite-coverage", "commit": sha, "suites": 55, "ran": 55, "checks": 863,
             "at": "2026-09-20T00:00:00Z"}))
        self.assertEqual(r.accept_ui_proof(sha)["ran"], 55)

        seen = []

        def record(args, **kwargs):
            seen.append([str(a) for a in args])
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=record), \
                contextlib.redirect_stdout(io.StringIO()):
            r.gates(sha)
        self.assertFalse([c for c in seen if "run.js" in " ".join(c)], seen)
        self.assertIn(m.UI_SUITE_GATE, r.skipped)

        # A proof whose contents name a different tree proves nothing about this one.
        proof_path.write_text(json.dumps(
            {"proof": "ui-suite-coverage", "commit": "b" * 40, "ran": 55, "checks": 863}))
        with self.assertRaises(ValueError):
            r.accept_ui_proof(sha)

        # And a file that is not a coverage proof at all is not one.
        proof_path.write_text(json.dumps({"proof": "gui-boot", "commit": sha}))
        self.assertIsNone(r.accept_ui_proof(sha))

    def test_a_ui_coverage_proof_that_records_no_coverage_never_skips_the_ui_gate(self):
        """Hunt part 2, finding 17: the reader enforces the shape run.js writes on a PASS.

        `{proof, commit}` with no counts, or a one-character commit, used to skip the whole
        UI gate and announce "None suite(s), None checks". Each of these names this build's
        sha (or a prefix of it) and claims coverage it does not show, so each is refused, and
        the gate never skips on it.
        """
        sha = "b" * 40
        r = m.Runner(self.root, self.root / "state",
                     {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"},
                     io.StringIO())
        proof_path = r.ui_proof_path(sha)
        proof_path.parent.mkdir(parents=True, exist_ok=True)
        full = {"proof": "ui-suite-coverage", "commit": sha, "suites": 55, "ran": 55,
                "checks": 863, "at": "2026-09-30T00:00:00Z"}
        empty = [
            {"proof": "ui-suite-coverage", "commit": sha},
            {"proof": "ui-suite-coverage", "commit": "b", "suites": 55, "ran": 55, "checks": 863},
            {"proof": "ui-suite-coverage", "commit": sha[:12], "suites": 55, "ran": 55, "checks": 863},
            {"proof": "ui-suite-coverage", "commit": "b", "suites": 0, "ran": 0, "checks": 0},
            {**full, "ran": 0},
            {**full, "checks": 0},
            {**full, "suites": 0},
            {**full, "ran": 56},
            {**full, "ran": True},
            {**full, "checks": "863"},
            {k: v for k, v in full.items() if k != "suites"},
        ]
        for body in empty:
            with self.subTest(proof=body):
                proof_path.write_text(json.dumps(body))
                with self.assertRaises(ValueError):
                    r.accept_ui_proof(sha)
                seen = []

                def record(args, **kwargs):
                    seen.append([str(a) for a in args])
                    return subprocess.CompletedProcess(args, 0, "", "")

                with patch.object(m, "owned_run", side_effect=record), \
                        contextlib.redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
                    r.ui_suite(sha)
                self.assertNotIn(m.UI_SUITE_GATE, r.skipped)

        # The writer's real shape, with every suite run, is still accepted.
        proof_path.write_text(json.dumps(full))
        self.assertEqual(r.accept_ui_proof(sha)["checks"], 863)

    def test_a_ui_coverage_proof_that_admits_unrun_suites_never_skips_the_ui_gate(self):
        """Part 2 recheck, R17: a receipt that says suites were not run does not stand for them.

        run.js writes a PASS proof when a suite was skipped under --allow-skip or excused by
        a quarantine without any evidence, and it says so honestly: `ran` below `suites`. The
        gate this proof replaces runs EVERY discovered suite, so skipping it on a proof that
        ran one of 55 certified 54 suites nobody ran. Each partial proof below is refused and
        the gate is not skipped; the full proof beside them is still accepted.
        """
        sha = "c" * 40
        r = m.Runner(self.root, self.root / "state",
                     {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"},
                     io.StringIO())
        proof_path = r.ui_proof_path(sha)
        proof_path.parent.mkdir(parents=True, exist_ok=True)
        full = {"proof": "ui-suite-coverage", "commit": sha, "suites": 55, "ran": 55,
                "checks": 863, "at": "2026-09-30T00:00:00Z", "quarantined": [],
                "quarantined_red": []}
        for body in ({**full, "ran": 1, "checks": 1}, {**full, "ran": 54}):
            with self.subTest(ran=body["ran"]):
                proof_path.write_text(json.dumps(body))
                with self.assertRaisesRegex(ValueError, r"%d of %d" % (body["ran"], body["suites"])):
                    r.accept_ui_proof(sha)
                seen = []

                def record(args, **kwargs):
                    seen.append([str(a) for a in args])
                    return subprocess.CompletedProcess(args, 0, "", "")

                with patch.object(m, "owned_run", side_effect=record), \
                        contextlib.redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
                    r.ui_suite(sha)
                self.assertNotIn(m.UI_SUITE_GATE, r.skipped)

        proof_path.write_text(json.dumps(full))
        self.assertEqual(r.accept_ui_proof(sha)["ran"], 55)

    def test_a_sha_that_is_not_this_runs_source_is_refused(self):
        """The whole safety of the flag is this comparison.

        A flag that took its argument on trust would let yesterday's land wave a different
        tree's tests through today's candidate, which is worse than not having the flag:
        the candidate would carry a provenance record saying a gate was covered when the
        gate covered something else.
        """
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        source = "4f2d57c9f9519409427b86c7502b9a7588216bf1"
        self.assertEqual(r.accept_land_proof(source, source), source)
        self.assertEqual(r.accept_land_proof("4f2d57c", source), source)
        for wrong in ("deadbeefcafe0123456789012345678901234567", "4f2d57d", "4f2d5",
                      "", None, "not-hex", "4F2D57C9"):
            with self.subTest(sha=wrong), self.assertRaises(ValueError):
                r.accept_land_proof(wrong, source)

    def test_a_taken_skip_is_written_into_the_candidates_provenance(self):
        """A skip recorded only in a log lives on this Mac. This one travels.

        nightly.py copies the plan verbatim into `build-info.json` and into the commit it
        builds, so putting the record in the plan is what makes a candidate unable to
        claim a gate it did not run.
        """
        r = self.runner()
        r.env = {"RICHOS_NIGHTLY_RUN_ID": "fixture-run-id"}
        plan_path = self.root / "plan.json"
        r.plan = Mock(return_value=(plan_path, {
            "build": True, "tag": "v1.2.0-nightly.20260916.1",
            "source_commit": "4f2d57c9f9519409427b86c7502b9a7588216bf1"}))
        r.checkout = Mock(return_value="4f2d57c9f9519409427b86c7502b9a7588216bf1")
        r.command = Mock(side_effect=lambda *a, **k: self.write_candidate(
            Path(a[a.index("--out") + 1])))
        # `checks_skipped` is now read off the runner's OWN record of its skips rather than
        # being a literal, so the stand-in for gates() has to record one. That is the point
        # of the change: the plan cannot claim a skip that did not happen, or miss one that
        # did, the next time a gate becomes skippable.
        r.gates.side_effect = lambda *a, **k: r.skip(m.LAND_PROVEN_GATE, "fixture skip")
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("build", checks_done_at_land="4f2d57c9")
        recorded = json.loads(plan_path.read_text())
        self.assertEqual(recorded["checks_done_at_land"],
                         "4f2d57c9f9519409427b86c7502b9a7588216bf1")
        self.assertEqual(recorded["checks_skipped"], [m.LAND_PROVEN_GATE])
        # The land proof reaches gates() as the FIRST positional, which is what this case
        # is about. The keywords beside it (`--no-host-screen`, skip-when-unchanged) are a
        # different question with its own cases; asserting the exact call signature here
        # would make every future gate option fail a case about the land proof.
        self.assertEqual(r.gates.call_count, 1)
        self.assertEqual(r.gates.call_args.args[0],
                         "4f2d57c9f9519409427b86c7502b9a7588216bf1")

    def test_a_wrong_sha_refuses_before_any_gate_runs(self):
        r = self.runner()
        r.checkout = Mock(return_value="4f2d57c9f9519409427b86c7502b9a7588216bf1")
        with contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(ValueError, "not the source this run fetched"):
            r.perform("build", checks_done_at_land="deadbeef")
        r.gates.assert_not_called()
        r.preflight.assert_not_called()
        r.command.assert_not_called()

    def test_every_logged_line_carries_the_clock_and_a_child_needs_no_change(self):
        """The log is stamped by handing children a pipe, not by asking them to cooperate.

        nightly.py, make-release.sh and package-app.sh are read from the FETCHED tree, not
        from this checkout, so an instrument that needed their cooperation would not
        measure anything until it had been landed and fetched. This one measures the tree
        as it is.
        """
        path = self.root / "run.log"
        with m.TimestampedLog(path) as log:
            subprocess.run(["/bin/echo", "a child said this"], stdout=log, check=True)
            log.write("and this script said this\n")
        lines = path.read_text().splitlines()
        self.assertEqual(len(lines), 2, lines)
        for line, text in zip(lines, ("a child said this", "and this script said this")):
            self.assertRegex(line, r"^\[\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\] ")
            self.assertTrue(line.endswith(text), line)

    def test_every_line_is_on_disk_while_the_run_is_still_going(self):
        """Stable run 20261110T010443Z-8e6da0ab: 117,578 bytes stamped between 01:41:10 and
        02:07 sat in Python 3.14's 131,072-byte file buffer, so anyone reading the log saw
        nothing for 26 minutes. A line a child prints is readable from the file, by another
        reader, as soon as it is stamped, with the log still open."""
        path = self.root / "run.log"
        with m.TimestampedLog(path) as log:
            subprocess.run(["/bin/echo", "a child said this mid-run"], stdout=log, check=True)
            log.write("and this script said this\n")
            log.sync()
            on_disk = path.read_text()
            self.assertIn("a child said this mid-run", on_disk)
            self.assertIn("and this script said this", on_disk)

    def test_a_process_that_outlives_its_command_cannot_crash_or_hang_the_log(self):
        """Run 20260928T143332Z-1f0e1b3a: a gate's log was closed while a process its command
        started still held the pipe. close() closed a buffered reader under the pump thread,
        waited on that process, and Python 3.14 raised in the pump. Now the pump is told to
        stop, the log says it stopped, and nothing raises."""
        path = self.root / "run.log"
        errors = []
        previous = threading.excepthook
        threading.excepthook = lambda args: errors.append(repr(args.exc_value))
        self.addCleanup(setattr, threading, "excepthook", previous)
        log = m.TimestampedLog(path)
        log.CLOSE_WAIT_SECONDS = 1
        straggler = subprocess.Popen(["sh", "-c", "echo before; exec sleep 30"], stdout=log)
        self.addCleanup(straggler.wait)
        self.addCleanup(straggler.kill)
        began = time.monotonic()
        log.close()
        # load-bound: a hang catcher only; the straggler sleeps 30 s, so 25 s proves close() did not wait for it
        self.assertLess(time.monotonic() - began, 25, "close() waited on a process it does not own")
        self.assertEqual(errors, [])
        lines = path.read_text().splitlines()
        self.assertTrue(lines[0].endswith(" before"), lines)
        self.assertIn("still holds this log's pipe", lines[-1])

    def test_milestones_match_in_order_and_only_while_the_build_step_is_open(self):
        """In order first; armed inside `build` as the second condition.

        Order is what does the work -- the first marker gates every later one. Arming is
        the belt: on the real log of run 20260919T180454Z-ac11d13e not one of the eleven
        patterns matches any of the 2,727 lines before the build step, so today it changes
        nothing. It is kept because `make-engine-asset.test.sh` and `make-release.test.sh`
        drive the very scripts these markers come from, and the day one of them echoes a
        real banner instead of a shim's, an unarmed matcher puts the engine boundary in
        the middle of the suites and reports a compile that took nine minutes.

        This test asserts both: the decoy ahead of the build step is ignored, and a marker
        arriving after the step closes is ignored too.
        """
        path = self.root / "run.log"
        decoy = "https://github.com/WebDevBooster/richos/releases/tag/v-from-a-test-fixture"
        with m.TimestampedLog(path, m.BUILD_MILESTONES) as log:
            log.write(decoy + "\n")
            log.arm(True)
            log.write("building the engine asset for v1.2.0-nightly.20260919.9\n")
            log.write("=== --check: building a second time, in a DIFFERENT environment\n")
            log.arm(False)
            log.write("=== every member accounted for, against git ===\n")
        self.assertEqual([name for name, _ in log.seen],
                         ["build/engine-asset", "build/engine-asset-recheck"])

    def test_milestones_are_not_gated_on_a_release_url_the_build_never_prints(self):
        """R49: the build uploads into an existing release and prints no release URL, so a
        marker waiting for one stopped the collector before `verify-download` and after."""
        path = self.root / "run.log"
        with m.TimestampedLog(path, m.BUILD_MILESTONES) as log:
            log.arm(True)
            log.write("building the engine asset for v1.2.0-nightly.20260919.9\n")
            log.write("=== --check: building a second time, in a DIFFERENT environment\n")
            log.write("=== every member accounted for, against git ===\n")
            log.write("fetching the PUBLISHED asset \u2014 the bytes a customer's first run will get:\n")
        self.assertEqual([name for name, _ in log.seen],
                         ["build/engine-asset", "build/engine-asset-recheck",
                          "build/engine-member-audit", "build/engine-verify-download"])

    def test_an_unseen_milestone_is_reported_rather_than_folded_into_its_neighbor(self):
        """A boundary nobody saw must not silently inflate the segment beside it."""
        r = m.Runner(self.root, self.root / "state",
                     {"RICHOS_NIGHTLY_RUN_ID": "fixture-run-id"}, io.StringIO())
        start = time.time()
        r.timings = [("fetch", start, start + 3), ("build", start + 3, start + 63)]
        r.log.seen = [("build/engine-asset", start + 13)]
        rows = dict(r.segments())
        self.assertEqual(round(rows["fetch"]), 3)
        self.assertEqual(round(rows["build/tag-and-prepare"]), 10)
        self.assertEqual(round(rows["build/engine-asset"]), 50)
        self.assertIsNone(rows["build/app-compile"])
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            r.summary()
        self.assertIn("not observed", buf.getvalue())

    # =====================================================================================
    # `--no-host-screen`, and the evidence `publish` demands in exchange for it
    # =====================================================================================
    #
    # The CEO, 2026-09-19: *"So, every engineer will keep opening the app making me unable
    # to do anything here or WHAT???"*. `gui-boot.test.sh` boots the real app on the real
    # screen for ~162 s of every build, and `--no-host-screen` holds it back.
    #
    # THAT IS A TRADE, NOT A FREE WIN, and every case below is one way the second half of
    # the trade could quietly not happen — which would leave the mode as nothing but a way
    # of skipping a gate on the road to a published release.

    def gui_candidate(self, gui_state=None, no_host_screen=None, build_commit=None):
        """A staged candidate whose build-info records `gui_state` for gui-boot."""
        info = dict(self.CANDIDATE_INFO)
        if build_commit:
            info["build_commit"] = build_commit
        if no_host_screen is not None:
            info["no_host_screen"] = no_host_screen
        if gui_state is not None:
            info["script_suites"] = {"jobs": 3, "suites": [
                {"name": "make-release.test.sh", "state": "passed"},
                {"name": "gui-boot.test.sh", "state": gui_state,
                 "reason": "no screen this run may use"}]}
        r = self.runner()
        (self.root / "state" / "source").mkdir(parents=True, exist_ok=True)
        out = self.root / "state" / "releases" / info["tag"]
        out.mkdir(parents=True, exist_ok=True)
        (out / "candidate.json").write_text(json.dumps({"info": info, "files": {}}))
        r.record_run(info["run_id"], out)
        r.command = Mock()
        return r, info

    def proof(self, name="gui.proof", suite="gui-boot.test.sh", result="pass",
              commit="deadbeefcafe0123456789", where="vm:richos-test-1"):
        path = self.root / name
        path.write_text(f"richos-gui-proof 1\nsuite={suite}\ncommit={commit}\n"
                        f"where={where}\nresult={result}\nat=2026-09-19T20:00:00Z\n"
                        "--- output ---\n  PASS  B1 the app booted\n")
        return path

    def test_new_candidate_requires_both_screen_verdicts_even_after_a_gate_gui_pass(self):
        for gate_state in ("passed", "not-run", None):
            with self.subTest(gate_state=gate_state):
                r, info = self.gui_candidate(gui_state=gate_state, no_host_screen=True)
                info["screen_suites_required"] = True
                self.assertTrue(r.needs_gui_proof(info))
                with self.assertRaisesRegex(ValueError, "front-door exit 0"):
                    r.require_gui_proof(info, self.proof(suite="shipped-bundle-boot"))

    def test_resumed_stable_still_requires_its_own_rebuilt_bundle_boot(self):
        r, info = self.gui_candidate()
        info["channel"] = "stable"
        self.assertTrue(r.needs_gui_proof(info))
        with self.assertRaisesRegex(ValueError, "seen the app"):
            r.require_gui_proof(info, None)
        for suite, commit in (("gui-boot.test.sh", info["build_commit"]),
                              ("shipped-bundle-boot", info["source_commit"])):
            with self.subTest(suite=suite, commit=commit), self.assertRaisesRegex(ValueError, "rebuilt bundle"):
                r.require_gui_proof(info, self.proof(suite=suite, commit=commit))
        accepted = r.require_gui_proof(info, self.proof(suite="shipped-bundle-boot",
                                                     commit=info["build_commit"]))
        self.assertEqual(accepted["result"], "pass")

    def test_screen_proof_keeps_failure_refusal_missing_result_and_source_mismatch_red(self):
        r, info = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        info["screen_suites_required"] = True
        good = {"front-door_exit": "0", "gui-boot_exit": "0",
                "gui-boot_commit": info["source_commit"]}
        for key, value in (("front-door_exit", "1"), ("front-door_exit", "2"),
                           ("gui-boot_exit", "1"), ("gui-boot_exit", "2"),
                           ("gui-boot_exit", None), ("gui-boot_commit", "a" * 40)):
            with self.subTest(key=key, value=value):
                fields = {**good, key: value}
                proof = self.proof(suite="shipped-bundle-boot")
                proof.write_text(proof.read_text().replace("--- output ---",
                    "".join(f"{k}={v}\n" for k, v in fields.items() if v is not None) + "--- output ---"))
                with self.assertRaises(ValueError):
                    r.require_gui_proof(info, proof)

    def test_matching_two_suite_proof_is_accepted_for_new_candidate(self):
        r, info = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        info["screen_suites_required"] = True
        proof = self.proof(suite="shipped-bundle-boot")
        proof.write_text(proof.read_text().replace("--- output ---",
            "front-door_exit=0\ngui-boot_exit=0\n"
            f"gui-boot_commit={info['source_commit']}\n--- output ---"))
        self.assertEqual(r.require_gui_proof(info, proof)["gui-boot_exit"], "0")

    def test_a_gui_boot_commit_that_only_fixes_the_suite_is_accepted_and_nothing_wider(self):
        """Nightly 58: a stale A2 self-test failed a candidate that passed everything else.

        A descendant of the candidate's commit that changes only gui-boot.test.sh or
        front-door.test.sh boots the same product source, so its proof stands. A descendant
        that also changes product code, or does not descend from the candidate, is refused.
        """
        repo = self.root / "repo"
        repo.mkdir()

        def git(*args):
            return subprocess.check_output(["git", *args], cwd=repo, text=True,
                                           stderr=subprocess.DEVNULL).strip()
        git("init", "-q", "-b", "main")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "fixture@example.invalid")
        git("config", "core.hooksPath", "/dev/null")
        suite = repo / m.GUI_BOOT_SUITE
        front_door = repo / "richos/app/scripts/front-door.test.sh"
        product = repo / "richos/app/src-tauri/src/main.rs"
        for path in (suite, front_door, product):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("one\n")
        git("add", ".")
        git("commit", "-q", "-m", "candidate source")
        candidate = git("rev-parse", "HEAD")
        suite.write_text("two\n")
        git("commit", "-q", "-am", "fix the suite only")
        checker_only = git("rev-parse", "HEAD")
        # This exact fixture repair changes the shared prebuilder and its tests too.
        # Keep literal paths independent of the production allowlist.
        for name in ("gui-boot-launch-lines.unaccounted", "lib/gui-launch.sh",
                     "prepare-companion.py", "gui-launch-env.test.sh",
                     "companion-macos.test.sh", "run-tests.test.sh"):
            path = repo / "richos/app/scripts" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture repair\n")
        git("add", ".")
        git("commit", "-q", "-m", "fix the companion fixture and its proof admission")
        harness_only = git("rev-parse", "HEAD")
        product.write_text("two\n")
        git("commit", "-q", "-am", "and the product")
        with_product = git("rev-parse", "HEAD")
        git("checkout", "-q", "--orphan", "elsewhere")
        git("commit", "-q", "-m", "unrelated")
        unrelated = git("rev-parse", "HEAD")

        git("checkout", "-q", "--detach", candidate)
        front_door.write_text("two\n")
        git("commit", "-q", "-am", "fix the front-door check only")
        front_door_only = git("rev-parse", "HEAD")
        product.write_text("two\n")
        git("commit", "-q", "-am", "also change the app")
        front_door_and_product = git("rev-parse", "HEAD")

        r, info = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        r.repo = repo
        info["screen_suites_required"] = True
        info["source_commit"] = candidate

        def proof_at(gui_commit):
            proof = self.proof(suite="shipped-bundle-boot", commit=candidate)
            proof.write_text(proof.read_text().replace("--- output ---",
                "front-door_exit=0\ngui-boot_exit=0\n"
                f"gui-boot_commit={gui_commit}\n--- output ---"))
            return proof

        self.assertEqual(r.require_gui_proof(info, proof_at(checker_only))["gui-boot_commit"],
                         checker_only)
        self.assertEqual(r.require_gui_proof(info, proof_at(harness_only))["gui-boot_commit"],
                         harness_only)
        self.assertEqual(r.require_gui_proof(info, proof_at(front_door_only))["gui-boot_commit"],
                         front_door_only)
        # The tooltip fix must still prevent an old candidate borrowing a newer UI's proof.
        git("checkout", "-q", "--detach", harness_only)
        ui = repo / "richos/app/ui/main.js"
        ui.parent.mkdir(parents=True, exist_ok=True)
        ui.write_text("new tooltip behavior\n")
        git("add", ".")
        git("commit", "-q", "-m", "change shipped UI")
        with_ui = git("rev-parse", "HEAD")
        for refused in (with_product, front_door_and_product, with_ui, unrelated, checker_only[:12]):
            with self.subTest(gui_commit=refused):
                with self.assertRaisesRegex(ValueError, "gui-boot source"):
                    r.require_gui_proof(info, proof_at(refused))

    def test_a_candidate_whose_gui_boot_did_not_run_is_refused_without_a_proof(self):
        """THE CASE THE WHOLE MODE TURNS ON.

        A screenless build is only honest if the boot it did not watch has to be watched
        before anything becomes installable. Without this refusal, `--no-host-screen` is a
        way to publish an app nobody ever saw start.
        """
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with self.assertRaises(ValueError) as caught:
            with contextlib.redirect_stdout(io.StringIO()):
                r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        self.assertIn("gui-boot", str(caught.exception))
        self.assertIn("nightly-local.py resume-proofs --run fixture-run-id", str(caught.exception))
        # AND NOTHING WAS PUBLISHED. A refusal that still called `finish` would be a
        # warning wearing an exception's clothes.
        r.command.assert_not_called()

    def test_a_screenless_build_that_lost_its_report_is_refused_too(self):
        """Silence from a build that was TOLD not to use the screen is not a pass.

        The report could go missing for an innocent reason; what cannot happen is that the
        innocent reason and "the suite never ran" become indistinguishable. `no_host_screen`
        is recorded separately from the report for exactly this case.
        """
        r, _ = self.gui_candidate(gui_state=None, no_host_screen=True)
        with self.assertRaises(ValueError):
            with contextlib.redirect_stdout(io.StringIO()):
                r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        r.command.assert_not_called()

    def test_a_candidate_from_before_the_field_still_publishes(self):
        """...and the mirror image, which the first version of this got WRONG.

        "Silence is never read as a pass" sounds right and would have made every candidate
        already staged on this Mac unpublishable, because none of them carries a field that
        did not exist when it was built. Those builds ran gui-boot; it was not skippable
        then. This case is what stops that rule being rediscovered.
        """
        r, _ = self.gui_candidate(gui_state=None, no_host_screen=None)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"])
        self.assertEqual(r.command.call_args.args[2], "finish")

    def test_a_proof_against_this_candidate_lets_it_publish(self):
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                      gui_proof=str(self.proof()))
        self.assertEqual(r.command.call_args.args[2], "finish")

    def test_a_proof_taken_against_another_tree_is_refused(self):
        """The sha is the whole point, exactly as it is for --checks-done-at-land.

        A proof that is not required to name THIS commit is a proof that can be taken once
        and reused forever, which is worse than no proof: it reads as diligence.
        """
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with self.assertRaises(ValueError) as caught:
            with contextlib.redirect_stdout(io.StringIO()):
                r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                          gui_proof=str(self.proof(commit="0123456789abcdef")))
        self.assertIn("different tree", str(caught.exception))
        r.command.assert_not_called()

    def test_a_proof_naming_a_too_short_or_non_hex_commit_is_refused(self):
        """N03: one shared hex character is not this candidate's identity. The proof's commit
        must be 7-40 hex digits (as --checks-done-at-land's is) before a prefix match counts."""
        for bad in ("d", "deadbe", "DEADBEEF", "deadbeefcafe0123456789zz"):
            r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
            with self.subTest(commit=bad):
                with self.assertRaises(ValueError) as caught:
                    with contextlib.redirect_stdout(io.StringIO()):
                        r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                                  gui_proof=str(self.proof(commit=bad)))
                self.assertIn("different tree", str(caught.exception))
                r.command.assert_not_called()
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                      gui_proof=str(self.proof(commit="deadbee")))
        self.assertEqual(r.command.call_args.args[2], "finish")

    def test_a_proof_naming_the_build_commit_is_accepted(self):
        """The bundle is compiled from `build_commit` -- the version-bump commit whose
        parent is `source_commit`. A proof taken against the thing that was actually built
        must not be refused for naming it."""
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True,
                                  build_commit="abc123def456")
        # Putting the worktree back on the build commit has its own tests
        # (test_publish_puts_the_build_commit_back_...); this one is about the proof, and
        # the mocked `command` cannot answer the git questions that restore asks.
        r.restore_build_commit = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                      gui_proof=str(self.proof(commit="abc123def456")))
        self.assertEqual(r.command.call_args.args[2], "finish")

    def test_a_proof_that_records_a_failure_is_refused(self):
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with self.assertRaises(ValueError) as caught:
            with contextlib.redirect_stdout(io.StringIO()):
                r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                          gui_proof=str(self.proof(result="fail:1")))
        self.assertIn("not a pass", str(caught.exception))
        r.command.assert_not_called()

    def test_a_proof_for_a_different_suite_is_refused(self):
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with self.assertRaises(ValueError):
            with contextlib.redirect_stdout(io.StringIO()):
                r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                          gui_proof=str(self.proof(suite="front-door.test.sh")))

    def test_a_shipped_bundle_boot_in_a_guest_is_accepted_evidence(self):
        """`gui-proof-in-vm.sh` boots the SIGNED, NOTARIZED artifact this release will
        publish, on a clean guest with no developer environment -- fewer assertions than
        gui-boot.test.sh, and a truer artifact. It is accepted, under its OWN name: a proof
        that borrowed the suite's name would be the most useful lie in the release chain."""
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"],
                      gui_proof=str(self.proof(suite="shipped-bundle-boot")))
        self.assertEqual(r.command.call_args.args[2], "finish")

    def test_a_file_that_is_not_a_proof_is_refused_by_name(self):
        """A malformed proof is refused loudly rather than read past: this file is the one
        thing standing between an unexercised boot and a published release."""
        path = self.root / "not-a-proof"
        path.write_text("looks official enough\ncommit=deadbeefcafe0123456789\nresult=pass\n")
        r, _ = self.gui_candidate(gui_state="not-run", no_host_screen=True)
        with self.assertRaises(ValueError) as caught:
            with contextlib.redirect_stdout(io.StringIO()):
                r.perform("publish", run_id=self.CANDIDATE_INFO["run_id"], gui_proof=str(path))
        self.assertIn("richos-gui-proof 1", str(caught.exception))

    def test_the_flag_reaches_the_suite_runner_and_the_record_travels(self):
        """`--no-host-screen` has to arrive at `run-tests.sh` AND be written into the plan.

        Either half alone is a defect: a flag that does not reach the runner opens a window
        while claiming not to, and a run that does not record what it held back leaves
        `publish` unable to tell a screenless build from an old one.
        """
        # A real Runner: self.runner() mocks `gates` itself, which is the method under test.
        r = m.Runner(self.root, self.root / "state", {}, io.StringIO())
        r.state.mkdir(parents=True, exist_ok=True)
        (r.state / m.SUITE_RESULTS).write_text(json.dumps(
            {"jobs": 3, "suites": [{"name": "gui-boot.test.sh", "state": "not-run"}]}))
        r.command = Mock(return_value="")
        with contextlib.redirect_stdout(io.StringIO()):
            report = r.gates(no_host_screen=True, skip_unchanged=True)
        argvs = [" ".join(str(a) for a in call.args) for call in r.command.call_args_list]
        runner_calls = [c for c in argvs if "run-tests.sh" in c]
        self.assertEqual(len(runner_calls), 1, argvs)
        self.assertIn("--no-host-screen", runner_calls[0])
        self.assertEqual(report["suites"][0]["state"], "not-run")
        # ...and skip-when-unchanged is stated at the call site, never inherited.
        env = [c.kwargs["env_extra"] for c in r.command.call_args_list
               if "env_extra" in c.kwargs][0]
        self.assertEqual(env["RUN_TESTS_SKIP_UNCHANGED"], "1")
        # The phone apps are not this build (CEO, 2026-09-26), so the middle iPhone size is no
        # longer asked for here: it belongs to the iPhone app's release check.
        self.assertNotIn("RICHOS_NATIVE_IOS_APP_A8", env)
        self.assertIn("--for desktop", runner_calls[0])
        # The simulator suites queue for the one prepared-simulator lease for as long as this
        # gate may run, never the CLI's 300 s default that failed them side by side.
        self.assertEqual(env["RICHOS_IOS_POOL_WAIT"], str(m.SCRIPT_IOS_POOL_WAIT))
        # ...and so does the workspace-spec mutation pass, at its own gate.
        mut = [c for c in r.command.call_args_list
               if "fourteen.txt" in " ".join(str(a) for a in c.args)]
        self.assertEqual(len(mut), 1, argvs)
        # The batch's units run under the gate's own deadline, not ci-shard's 3600 s cap
        # (review rv-20261011T224950Z-e0dcac9e-f4e7).
        self.assertEqual(mut[0].kwargs.get("env_extra"), {
            "RICHOS_FOURTEEN_MUTANTS": "1",
            "RICHOS_NIGHTLY_RUN_ID": m.CONDITIONS_RUN_ID,
            "CI_SHARD_UNIT_TIMEOUT": str(m.GATE_BUDGETS[m.WORKSPACE_MUTANTS_GATE])})
        self.assertEqual(mut[0].kwargs.get("timeout"), m.GATE_BUDGETS[m.WORKSPACE_MUTANTS_GATE])
        # ...and, at the same gate, the other workspace suites' mutation passes, which no land
        # runs any more (hunt part 4 finding 19).
        others = [c for c in r.command.call_args_list
                  if "workspace.txt" in " ".join(str(a) for a in c.args)]
        self.assertEqual(len(others), 1, argvs)
        selection = Path(others[0].args[others[0].args.index("--commands") + 1])
        units = selection.read_text().strip().split("--only-units ", 1)[1].split(",")
        self.assertEqual(sorted(units), sorted(["mega-lander/tests/workspaces.test.sh",
                                                "mega-lander/tests/create-teammate-worktree.test.sh",
                                                "mega-lander/tests/workspace-probes.test.sh",
                                                "mega-lander/tests/app.test.sh"]))
        self.assertEqual(others[0].kwargs.get("env_extra"), {
            "RICHOS_MUTATION_PASSES": "1",
            "RICHOS_NIGHTLY_RUN_ID": m.CONDITIONS_RUN_ID,
            "CI_SHARD_UNIT_TIMEOUT": str(m.GATE_BUDGETS[m.WORKSPACE_MUTANTS_GATE])})

    def test_release_never_skips_a_suite_over_unchanged_inputs(self):
        """A proof file on this host may excuse a suite for a CANDIDATE. It may never
        excuse one for the command that makes a build installable in one motion."""
        r = self.runner()
        r.gates = Mock(return_value=None)
        r.plan = Mock(return_value=(self.root / "plan.json",
                                    {"build": True, **self.CANDIDATE_INFO}))
        (self.root / "plan.json").write_text("{}")
        r.checkout = Mock(return_value="deadbeefcafe0123456789")
        r.preflight = Mock()
        r.runtime = Mock()
        r.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("release")
        self.assertIs(r.gates.call_args.kwargs["skip_unchanged"], False)


class GatesAtOnceTests(unittest.TestCase):
    """The gates run side by side when the operator says so, and only as far as is true.

    THE CEO, 2026-09-25: "why the fuck do I fucking have to wait for ONE FUCKING HOUR WHEN THE
    WHOLE FUCKING MAC IS FREE???" -- then "how do I know that you won't fuck this up next
    time?". So: independent gates overlap, a gate that reads another's output waits for it,
    one failure refuses the build and stops the rest, the phone count reaches the suites,
    and a build that does not name both numbers does not start. Each is proven red by
    nightly-local.mutation.py.
    """

    # Every gate that reads nothing another gate writes. GATE_AFTER holds the other one.
    INDEPENDENT = ("gates/release-smoke", "gates/core-tests", "gates/updater-tests",
                   "gates/script-suites", "gates/workspace-mutants", "gates/ui-suite",
                   "gates/privacy-sweep", "gates/compact-window")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def runner(self, gates_at_once, simulated_phones=1, log=None):
        return m.Runner(self.root, self.root / "state",
                        {"PATH": "/usr/bin", "RICHOS_NAMED_PERSONS_FILE": "/fixture/list"},
                        log if log is not None else io.StringIO(),
                        gates_at_once=gates_at_once, simulated_phones=simulated_phones)

    def run_gates_recording(self, r, delay=0.0, barrier=None):
        """gates() with every command stood in for; returns the (event, phase, argv, env) list."""
        events, lock, firsts = [], threading.Lock(), set()

        def run(args, **kwargs):
            phase = r.active_phase
            with lock:
                events.append(("start", phase, [str(a) for a in args], kwargs.get("env")))
                first = phase not in firsts
                firsts.add(phase)
            if barrier is not None and first and phase in self.INDEPENDENT:
                barrier.wait()   # Raises BrokenBarrierError unless all seven are running at once.
            time.sleep(delay)
            with lock:
                events.append(("end", phase, [str(a) for a in args], kwargs.get("env")))
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=run), \
                contextlib.redirect_stdout(io.StringIO()):
            r.gates()
        return events

    def test_independent_gates_run_at_the_same_time(self):
        # Six commands wait for each other at one barrier: only six gates running at once
        # can pass it. One at a time, the first waits alone and the barrier breaks.
        r = self.runner("all")
        events = self.run_gates_recording(r, barrier=threading.Barrier(len(self.INDEPENDENT),
                                                                       timeout=10))
        self.assertEqual({p for e, p, _, _ in events if e == "start"},
                         set(self.INDEPENDENT) | {"gates/lint-tauri"})
        # Each gate still gets its own timing row, and the whole set one more.
        names = [name for name, _, _ in r.timings]
        self.assertEqual(sorted(names[:-1]), sorted(m.GATE_BUDGETS))
        self.assertEqual(names[-1], "gates-wall-clock")

    def test_a_gate_waits_only_for_the_gate_whose_output_it_reads(self):
        r = self.runner("all")
        events = self.run_gates_recording(r, delay=0.2)
        order = [(e, p) for e, p, _, _ in events]

        def last(event, phase):
            return max(i for i, row in enumerate(order) if row == (event, phase))

        def first(event, phase):
            return min(i for i, row in enumerate(order) if row == (event, phase))

        for gate, needs in m.GATE_AFTER.items():
            for need in needs:
                with self.subTest(gate=gate, needs=need):
                    self.assertGreater(first("start", gate), last("end", need), order)
        # And nothing ELSE waited: every independent gate started before the first one ended.
        first_end = min(i for i, (e, _) in enumerate(order) if e == "end")
        started_early = {p for i, (e, p) in enumerate(order) if e == "start" and i < first_end}
        self.assertEqual(started_early, set(self.INDEPENDENT), order)

    def test_the_number_of_gates_at_once_is_honored(self):
        for at_once in (1, 2, 3):
            with self.subTest(gates_at_once=at_once):
                r = self.runner(at_once)
                events = self.run_gates_recording(r, delay=0.05)
                live = peak = 0
                gates_live = {}
                for e, p, _, _ in events:
                    if e == "start":
                        gates_live[p] = gates_live.get(p, 0) + 1
                    else:
                        gates_live[p] -= 1
                    live = sum(1 for v in gates_live.values() if v)
                    peak = max(peak, live)
                self.assertEqual(peak, at_once, events)
                if at_once == 1:
                    # One at a time is the old order, exactly.
                    self.assertEqual([n for n, _, _ in r.timings][:-1],
                                     ["gates/release-smoke", "gates/core-tests",
                                      "gates/updater-tests", "gates/script-suites",
                                      "gates/lint-tauri", m.WORKSPACE_MUTANTS_GATE,
                                      m.UI_SUITE_GATE, "gates/privacy-sweep", "gates/compact-window"])

    def test_the_desktop_build_runs_only_the_desktop_apps_suites(self):
        """CEO, 2026-09-26: "the native mobile apps are 2 COMPLETELY INDEPENDENT DIFFERENT
        APPS ... So, WHY THE FUCK ARE THEY PART OF THE SAME FUCKING BUILD???"

        The script-suites gate asks run-tests.sh for the desktop build and nothing wider, and
        asks for no phone-only case. Which suites that is, is run-tests.sh's to decide from
        phone-app-suites.tsv; run-tests.test.sh case B7 holds the real list to it.
        """
        r = self.runner("all")
        events = self.run_gates_recording(r)
        suites = [(argv, env) for e, p, argv, env in events
                  if e == "start" and any(a.endswith("run-tests.sh") for a in argv)]
        self.assertEqual(len(suites), 1)
        argv, env = suites[0]
        self.assertIn("--for", argv)
        self.assertEqual(argv[argv.index("--for") + 1], "desktop")
        self.assertNotIn("--only", argv)
        self.assertNotIn("RICHOS_NATIVE_IOS_APP_A8", env or {})

    def test_the_simulated_phone_count_reaches_the_suites_and_nothing_else_sets_it(self):
        for phones in (1, 2, 3):
            with self.subTest(simulated_phones=phones):
                r = self.runner("all", simulated_phones=phones)
                events = self.run_gates_recording(r)
                suites = [env for e, p, argv, env in events
                          if e == "start" and any(a.endswith("run-tests.sh") for a in argv)]
                self.assertEqual(len(suites), 1)
                self.assertEqual(suites[0][m.SIMULATED_PHONES_ENV], str(phones))
                # Stated at that one call site only: no other gate is handed it.
                others = [p for e, p, argv, env in events if e == "start" and env
                          and m.SIMULATED_PHONES_ENV in env
                          and not any(a.endswith("run-tests.sh") for a in argv)]
                self.assertEqual(others, [])
        # A Runner nobody configured keeps the old single simulator.
        r = m.Runner(self.root, self.root / "state", {"PATH": "/usr/bin"}, io.StringIO())
        self.assertEqual(r.simulated_phones, 1)

    def test_one_failing_gate_refuses_the_build_and_stops_the_rest(self):
        """Real processes, real owned groups: the slow gate is stopped, not waited out."""
        workers = self.root / "workers"
        env = dict(os.environ, RICHOS_MACHINE_WORKERS=str(workers))
        pid_file = self.root / "slow.pid"
        slow = ("import os, sys, time; open(sys.argv[1], 'w').write(str(os.getpid())); "
                "time.sleep(30)")
        with m.TimestampedLog(self.root / "run.log") as log:
            r = m.Runner(self.root, self.root / "state", env, log, gates_at_once="all")

            def slow_gate():
                with r.phase("gates/slow"):
                    r.command(sys.executable, "-c", slow, pid_file, cwd=self.root, timeout=120)

            def failing_gate():
                with r.phase("gates/fails"):
                    r.command(sys.executable, "-c",
                              "import time; print('the failing gate says this'); "
                              "time.sleep(1); raise SystemExit(3)",
                              cwd=self.root, timeout=120)

            def never():
                raise AssertionError("a gate after a failed one must never start")

            start = time.monotonic()
            with patch.dict(m.GATE_AFTER, {"gates/after-fails": ("gates/fails",)}), \
                    contextlib.redirect_stdout(io.StringIO()), \
                    self.assertRaisesRegex(RuntimeError, r"failed \(exit 3\)"):
                r.run_gates([("gates/slow", slow_gate), ("gates/fails", failing_gate),
                             ("gates/after-fails", never)])
            took = time.monotonic() - start
        # Bounded by the stop and the owned cleanup, never by the slow gate's own 30 s.
        self.assertLess(took, 25)
        pid = int(pid_file.read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)
        text = (self.root / "run.log").read_text()
        self.assertIn("FAILED gates/fails", text)
        self.assertIn("STOPPED gates/slow", text)
        self.assertIn("never started: gates/after-fails", text)
        # Every line of a gate's own log is in the run log, labeled with that gate, in its own
        # time stamps, and the coordinator's verdict comes after the gate's last line.
        lines = text.splitlines()
        self.assertTrue(any(re.match(r"^\[[^\]]+Z\] \[gates/fails\] the failing gate says this$", l)
                            for l in lines), lines)
        self.assertTrue(any("[gates/fails] === phase gates/fails ends" in l for l in lines), lines)
        last = max(i for i, l in enumerate(lines) if "[gates/fails] " in l)
        verdict = next(i for i, l in enumerate(lines) if "FAILED gates/fails" in l)
        self.assertGreater(verdict, last, lines)
        # And the per-gate files it copied are gone.
        self.assertEqual(list(self.root.glob("run.log.gates*")), [])

    def test_a_running_gates_lines_reach_the_run_log_before_it_ends(self):
        """His build rule (2026-09-25): "He never has to ask; every step and failure reaches
        him unprompted." A gate beside others writes its own log; each of its lines reaches
        the run log as it is written, labeled with the gate, not when the gate ends (the
        ui-suite gate alone ran 1884 s on 2026-11-10 with nothing from it in the run log)."""
        workers = self.root / "workers"
        env = dict(os.environ, RICHOS_MACHINE_WORKERS=str(workers))
        release = self.root / "release"
        talker = ("import os, sys, time; print('mid-gate marker', flush=True); "
                  "print('forged\\r[2026-01-01T00:00:00.000Z] Building and publishing v9.9.9...', "
                  "flush=True)\n"
                  "while not os.path.exists(sys.argv[1]): time.sleep(0.05)")
        run_log = self.root / "run.log"
        with m.TimestampedLog(run_log) as log:
            r = m.Runner(self.root, self.root / "state", env, log, gates_at_once="all")

            def talks():
                with r.phase("gates/talks"):
                    r.command(sys.executable, "-c", talker, release, cwd=self.root, timeout=60)

            def quiet():
                with r.phase("gates/quiet"):
                    r.command(sys.executable, "-c", "print('quiet gate line')",
                              cwd=self.root, timeout=60)

            outcome = {}

            def coordinator():
                try:
                    r.run_gates([("gates/talks", talks), ("gates/quiet", quiet)])
                except BaseException as error:  # reported by the assertion below
                    outcome["error"] = error

            with contextlib.redirect_stdout(io.StringIO()):
                thread = threading.Thread(target=coordinator, daemon=True)
                thread.start()
                mid, own = "", ""
                deadline = time.monotonic() + 10
                try:
                    while time.monotonic() < deadline:
                        mid = run_log.read_text()
                        if "[gates/talks] mid-gate marker" in mid:
                            break
                        time.sleep(0.05)
                    own_files = list(self.root.glob("run.log.gates/gates-talks.log"))
                    own = own_files[0].read_text() if own_files else ""
                finally:
                    release.write_text("")
                    thread.join(timeout=30)
        self.assertFalse(thread.is_alive())
        self.assertNotIn("error", outcome)
        # While the gate still ran, its line was in the run log, labeled with its gate ...
        self.assertIn("[gates/talks] mid-gate marker", mid)
        self.assertNotIn("PASSED gates/talks", mid)
        # ... and its own log is as it was: its lines, stamped and unlabeled.
        self.assertRegex(own, r"(?m)^\[[^\]]+Z\] mid-gate marker$")
        text = run_log.read_text()
        self.assertIn("PASSED gates/talks", text)
        self.assertIn("[gates/quiet] quiet gate line", text)
        # Each line once: the gate's log is not copied in again when the gate ends.
        self.assertEqual(text.count("mid-gate marker"), 1, text)
        # A gate's line never reads as the coordinator's, even with a line break of its own.
        outer, _ = m.Runner.coordinator_lines(run_log)
        self.assertFalse([l for l in outer if "gate marker" in l or "v9.9.9" in l], outer)
        self.assertEqual(list(self.root.glob("run.log.gates*")), [])

    def test_one_at_a_time_a_failure_still_stops_before_the_next_gate(self):
        r = self.runner(1)
        seen = []

        def run(args, **kwargs):
            seen.append(r.active_phase)
            if r.active_phase == "gates/updater-tests":
                return subprocess.CompletedProcess(args, 1, "", "")
            return subprocess.CompletedProcess(args, 0, "", "")

        with patch.object(m, "owned_run", side_effect=run), \
                contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaisesRegex(RuntimeError, "cargo failed"):
            r.gates()
        self.assertEqual(seen, ["gates/release-smoke", "gates/core-tests", "gates/updater-tests"])

    # What a shell always has and that is no setting of this build's.
    BASE_ENVIRON = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/fixture", "LANG": "en_US.UTF-8"} # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default

    def main_refusal(self, *argv, environ=None):
        """Run main() in this process (so a mutation of it is what runs); (exit code, stderr).

        Anything past the argument checks is replaced by a tripwire, so a main() that failed
        to refuse can never go on to fetch, sign or run a gate from inside a test. `environ`,
        when given, is the WHOLE environment main() sees.
        """
        err = io.StringIO()
        tripwire = AssertionError("main() went past its argument checks")
        scoped = (patch.dict(os.environ, {**self.BASE_ENVIRON, **environ}, clear=True)
                  if environ is not None else contextlib.nullcontext())
        with scoped, patch.object(sys, "argv", ["nightly-local.py", *argv,
                                                "--state-dir", str(self.root / "state")]), \
                patch.object(m, "local_environment", side_effect=tripwire), \
                patch.object(m, "exclusive", side_effect=tripwire), \
                patch.object(m, "Runner", side_effect=tripwire), \
                contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()), \
                self.assertRaises(SystemExit) as stop:
            m.main()
        return stop.exception.code, err.getvalue()

    def test_there_is_no_changelog_command_any_more(self):
        # A missing entry is a worker started from changelog-worker-brief.md, like every entry.
        for argv in (("changelog", "--tag", "v1.2.0"), ("check", "--tag", "v1.2.0")):
            with self.subTest(argv=argv):
                code, err = self.main_refusal(*argv)
                self.assertEqual(code, 2)
                self.assertTrue("invalid choice: 'changelog'" in err
                                or "unrecognized arguments: --tag v1.2.0" in err, err)

    def test_a_build_that_does_not_name_the_gates_at_once_does_not_start(self):
        # `stable` is not in this list: without --gates-at-once it reuses the gates of the run
        # that built the nightly (test_stable_is_one_command_with_his_words).
        for command, extra in (("build", []), ("release", [])):
            for given in ([], ["--simulated-phones", "2"]):
                with self.subTest(command=command, given=given):
                    code, err = self.main_refusal(command, *extra, *given)
                    self.assertEqual(code, 2)
                    self.assertIn("refuses to start without --gates-at-once", err)
                    # Refused before anything: no state, no lock, no log.
                    self.assertFalse((self.root / "state").exists())
        # A number that is not one is refused, never read as a default.
        for flag, bad in (("--gates-at-once", "0"), ("--gates-at-once", "every"),
                          ("--simulated-phones", "0"), ("--simulated-phones", "all")):
            with self.subTest(flag=flag, value=bad):
                other = "--simulated-phones" if flag == "--gates-at-once" else "--gates-at-once"
                code, err = self.main_refusal("build", flag, bad, other, "1")
                self.assertEqual(code, 2)
                self.assertIn(flag, err)
        # And a command that runs no gate is not handed them.
        code, err = self.main_refusal("check", "--gates-at-once", "all")
        self.assertEqual(code, 2)
        self.assertIn("mean nothing to check", err)

    def test_a_desktop_build_is_not_made_to_name_a_simulated_phone_count(self):
        """R48 (hunt part 2 v3): no gate of the desktop build leases a simulated iPhone, so a build,
        release or stable that names only --gates-at-once starts; the log says no count was named
        and the script suites are told one at a time, literally."""
        for command in ("build", "release"):
            with self.subTest(command=command):
                kwargs, _ = self.main_with(command, "--gates-at-once", "2")
                self.assertIsNone(kwargs["simulated_phones"])
        kwargs, _ = self.main_with("build", *self.NUMBERS)
        self.assertEqual(kwargs["simulated_phones"], 1)
        log = io.StringIO()
        r = m.Runner(self.root, self.root / "state", {}, log, gates_at_once="all",
                     simulated_phones=None, chosen_by="fixture-user on the command line")
        r.record_settings()
        self.assertIn("Simulated phones at once: not named", log.getvalue())
        events = self.run_gates_recording(self.runner("all", simulated_phones=None))
        suites = [env for e, p, argv, env in events
                  if e == "start" and any(a.endswith("run-tests.sh") for a in argv)]
        self.assertEqual([env[m.SIMULATED_PHONES_ENV] for env in suites], ["1"])

    def test_the_chosen_numbers_and_who_chose_them_are_the_logs_first_lines(self):
        log = io.StringIO()
        r = m.Runner(self.root, self.root / "state", {}, log, gates_at_once="all",
                     simulated_phones=2, chosen_by="fixture-user on the command line")
        r.checkout = Mock(return_value="source-sha")
        r.plan = Mock(return_value=(self.root / "plan.json",
                                    {"build": False, "reason": "already published"}))
        with contextlib.redirect_stdout(io.StringIO()):
            r.perform("release")
        first, second = log.getvalue().splitlines()[:2]
        self.assertEqual(first, "Gates at once: all (--gates-at-once all, chosen by "
                                "fixture-user on the command line)")
        self.assertEqual(second, "Simulated phones at once: 2 (--simulated-phones 2, chosen by "
                                 "fixture-user on the command line)")
        # main() names the account and the command line, not a placeholder.
        self.assertIn(" on the command line", m.chosen_by())

    # ---- 2026-09-29: a build on a quiet Mac, the first time ---------------------------------
    # Attempt 1 (20260929T100554Z-3155ee52) ran gui-boot on this Mac's asleep display; attempt
    # 2 (20260929T101720Z-bee22332) was given RICHOS_GUI_HOST=richos-test-1, which the gates'
    # allowlisted environment dropped without a word.

    def main_with(self, *argv, environ=None, runner=None):
        """Run main() under exactly BASE_ENVIRON + `environ`, up to the Runner and no further:
        (the Runner's keyword arguments, perform()'s positional arguments)."""
        runner = runner or Mock()
        state = self.root / "state"
        state.mkdir(exist_ok=True)
        with patch.dict(os.environ, {**self.BASE_ENVIRON, **(environ or {})}, clear=True), \
                patch.object(sys, "argv", ["nightly-local.py", *argv, "--state-dir", str(state)]), \
                patch.object(m.platform, "system", return_value="Darwin"), \
                patch.object(m.platform, "machine", return_value="arm64"), \
                patch.object(m, "local_environment", return_value=({"RICHOS_NIGHTLY_RUN_ID": "run-x"}, {})), \
                patch.object(m, "exclusive", return_value=contextlib.nullcontext()), \
                patch.object(m, "TimestampedLog", return_value=contextlib.nullcontext(io.StringIO())), \
                patch.object(m, "Runner", runner), contextlib.redirect_stdout(io.StringIO()):
            m.main()
        runner.return_value.perform.assert_called_once()
        return runner.call_args.kwargs, runner.return_value.perform.call_args.args

    NUMBERS = ("--gates-at-once", "2", "--simulated-phones", "1")
    NO_HOST_SCREEN_ARG = 5  # perform(command, force, runtime, run, checks_done_at_land, no_host_screen, ...)
    GATES_PASSED_IN_ARG = 9  # ... gui_proof, from_nightly, dry_run, gates_passed_in, ceo_words)
    CEO_WORDS_ARG = 10

    def test_stable_is_one_command_with_his_words(self):
        # CEO, 2026-10-19: "Will this whole retarded shitshow be repeated all over again?"
        # Next time: one command with his words. No --gates-passed-in dug out of the logs, no
        # --gates-at-once (no gate runs), no promotion record committed first.
        one = ["stable", "--from-nightly", "v1.2.0-nightly.20261018.65",
               "--ceo-words", "go ahead and promote this nightly to stable"]
        runner = Mock()
        runner.return_value.run_that_built.return_value = "20261018T154953Z-c752908c"
        _, args = self.main_with(*one, runner=runner)
        runner.return_value.run_that_built.assert_called_once_with("v1.2.0-nightly.20261018.65")
        self.assertEqual(args[self.GATES_PASSED_IN_ARG], "20261018T154953Z-c752908c")
        self.assertEqual(args[self.CEO_WORDS_ARG], "go ahead and promote this nightly to stable")
        runner = Mock()
        runner.return_value.run_that_built.side_effect = m.MissingNightlyBuildLog("builder log is gone")
        _, args = self.main_with(*one, runner=runner)
        self.assertIsNone(args[self.GATES_PASSED_IN_ARG])
        self.assertEqual(runner.return_value.perform.call_args.kwargs,
                         {"missing_nightly_log": "builder log is gone"})
        # Asked to run every gate again, it looks for no run.
        runner = Mock()
        _, args = self.main_with(*one, "--rerun-gates", *self.NUMBERS, runner=runner)
        runner.return_value.run_that_built.assert_not_called()
        self.assertIsNone(args[self.GATES_PASSED_IN_ARG])
        # His words promote a nightly and nothing else.
        code, err = self.main_refusal("build", *self.NUMBERS, "--ceo-words", "ship it")
        self.assertEqual(code, 2)
        self.assertIn("--ceo-words is the CEO's decision to promote a nightly", err)

    def test_stable_reruns_the_promoted_nightlys_gates_only_when_told_to(self):
        # 2026-11-10: `stable --from-nightly ... --gates-at-once all` (the flag `build`
        # requires, carried over by habit) ran every gate fresh instead of reusing the passing
        # gates of the nightly's own run. CEO: "why is it taking so long again???" Nothing
        # already proven is redone by accident.
        tag = "v9.9.0-nightly.20990101.1"
        one = ["stable", "--from-nightly", tag, "--ceo-words", "promote this nightly to stable"]
        # The habit is refused, before any state, lock or log, with the way out in one line.
        code, err = self.main_refusal(*one, "--gates-at-once", "all", environ={})
        self.assertEqual(code, 2)
        self.assertIn("stable takes the promoted nightly's passing gates, so drop "
                      "--gates-at-once, or add --rerun-gates to deliberately execute them fresh",
                      err)
        self.assertFalse((self.root / "state").exists())
        # Allowed 1, unchanged: neither flag reuses the gates of the run that built the nightly.
        runner = Mock()
        runner.return_value.run_that_built.return_value = "20990101T000000Z-0000abcd"
        kwargs, args = self.main_with(*one, runner=runner)
        runner.return_value.run_that_built.assert_called_once_with(tag)
        self.assertEqual(args[self.GATES_PASSED_IN_ARG], "20990101T000000Z-0000abcd")
        self.assertIsNone(kwargs["gates_at_once"])
        # Allowed 2, exactly today's --gates-at-once: told to, every gate runs fresh.
        runner = Mock()
        kwargs, args = self.main_with(*one, "--rerun-gates", "--gates-at-once", "all",
                                      runner=runner)
        runner.return_value.run_that_built.assert_not_called()
        self.assertIsNone(args[self.GATES_PASSED_IN_ARG])
        self.assertEqual(kwargs["gates_at_once"], "all")
        # Told to rerun, it still names how many at once, like every command that runs gates.
        code, err = self.main_refusal(*one, "--rerun-gates", environ={})
        self.assertEqual(code, 2)
        self.assertIn("stable refuses to start without --gates-at-once", err)
        # And --rerun-gates means nothing where no promoted gates are reused or nothing runs.
        for argv in (("build", "--rerun-gates", *self.NUMBERS),
                     (*one, "--rerun-gates", "--dry-run")):
            with self.subTest(argv=argv):
                code, err = self.main_refusal(*argv, environ={})
                self.assertEqual(code, 2)
                self.assertIn("--rerun-gates", err)

    def build_with_gate_parent(self, parent_mode, foreign_owner=False):
        """main() `build` with its gate folder under a fresh parent created with `parent_mode`:
        (the refusal or None, what was reached, the Runner mock, the gate folder).

        `foreign_owner` models a parent another account owns, which a test cannot make without
        root: stat() reports another owner for it, and creating anything inside it is refused
        with the PermissionError the filesystem would raise."""
        volume = self.root / f"volume-{parent_mode:o}{'-foreign' if foreign_owner else ''}"
        previous = os.umask(0)  # Created with this mode; no existing folder is changed.
        try:
            volume.mkdir(mode=parent_mode)
        finally:
            os.umask(previous)
        folder = volume / "tmp" / "richos-gates"
        runner, reached = Mock(), []
        (self.root / "state").mkdir(exist_ok=True)

        def lock(_state):
            reached.append("lock")
            return contextlib.nullcontext()

        with patch.dict(os.environ, {**self.BASE_ENVIRON, "HOME": os.environ["HOME"], "RICHOS_BULK_ROOT": str(volume)}, clear=True), \
                patch.object(sys, "argv", ["nightly-local.py", "build", *self.NUMBERS,
                                           "--state-dir", str(self.root / "state")]), \
                patch.object(m.platform, "system", return_value="Darwin"), \
                patch.object(m.platform, "machine", return_value="arm64"), \
                patch.object(Path, "is_mount", return_value=True), \
                patch.object(m, "notary_environment", return_value={}), \
                patch.object(m, "private_file", side_effect=Path), \
                patch.object(m, "exclusive", side_effect=lock), \
                patch.object(m, "TimestampedLog", return_value=contextlib.nullcontext(io.StringIO())), \
                patch.object(m, "Runner", runner), contextlib.redirect_stdout(io.StringIO()), \
                (self.owned_by_another_account(volume) if foreign_owner else contextlib.nullcontext()):
            try:
                m.main()
            except (ValueError, OSError) as error:
                return str(error), reached, runner, folder
        return None, reached, runner, folder

    @contextlib.contextmanager
    def owned_by_another_account(self, volume):
        real_stat, real_mkdir, foreign = Path.stat, Path.mkdir, volume.resolve()

        def stat(path, *args, **kwargs):
            st = real_stat(path, *args, **kwargs)
            if Path(os.path.realpath(path)) != foreign:
                return st
            fields = list(st[:10])
            fields[4] = os.getuid() + 1  # st_uid
            return os.stat_result(fields)

        def mkdir(path, *args, **kwargs):
            if foreign in Path(os.path.realpath(path)).parents:
                raise PermissionError(13, "Permission denied", str(path))
            return real_mkdir(path, *args, **kwargs)

        with patch.object(Path, "stat", stat), patch.object(Path, "mkdir", mkdir):
            yield

    def test_a_gate_folder_the_updater_tests_would_refuse_stops_the_build_before_any_gate(self):
        # Nightly 49, first build (20261010T211748Z-87d4a826): gates/updater-tests failed in 3 s
        # with "home has an unsafe ancestor" because /Volumes/E1TB was group-writable. # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
        # richos-user-update root() refuses a home with a group- or world-writable ancestor
        # unless it is root's and sticky. The build now asks the same question first.
        refusal, reached, runner, folder = self.build_with_gate_parent(0o775)
        self.assertIsNotNone(refusal, "a group-writable parent of the gate folder did not stop the build")
        self.assertEqual(reached, [])  # No lock, no log, no gate.
        runner.assert_not_called()
        self.assertIn(str(folder.resolve()), refusal)
        self.assertIn(f"chmod go-w {shlex.quote(str(folder.parent.parent.resolve()))}", refusal)
        self.assertNotIn(". ", refusal)  # One sentence.

        refusal, reached, runner, folder = self.build_with_gate_parent(0o755)
        self.assertIsNone(refusal)
        self.assertEqual(reached, ["lock"])
        runner.return_value.perform.assert_called_once()
        self.assertEqual(runner.call_args.args[2]["TMPDIR"], str(folder) + "/")  # Runner(repo, state, env, ...)

    def test_a_foreign_owned_parent_is_refused_with_its_fix_before_the_gate_folder_is_created(self):
        # Review rv-20261011T040921Z-7ac03392-1fbf: the folder was created before its
        # ancestors were checked, so on first use under another account's 0755 parent the build
        # died with a bare PermissionError instead of naming the folder and the fix.
        refusal, reached, runner, folder = self.build_with_gate_parent(0o755, foreign_owner=True)
        self.assertIsNotNone(refusal, "a foreign-owned parent of the gate folder did not stop the build")
        self.assertIn(str(folder.resolve()), refusal)
        self.assertIn(f"sudo chown {shlex.quote(m.pwd.getpwuid(os.getuid()).pw_name)} "
                      f"{shlex.quote(str(folder.parent.parent.resolve()))}", refusal)
        self.assertNotIn("Permission denied", refusal)
        self.assertEqual(reached, [])  # No lock, no log, no gate.
        runner.assert_not_called()
        self.assertFalse(folder.parent.exists())  # Nothing was created under it.

    def test_an_acl_write_grant_on_an_ancestor_is_the_same_refusal(self):
        # The updater's no_write_acl(): an allow entry carrying any write right refuses the home.
        head = "drwxr-xr-x+ 3 fixture staff 96 1 Oct 00:00 /fixture\n"
        self.assertTrue(m.acl_write_grant(head + " 0: group:everyone allow add_file,add_subdirectory\n"))
        self.assertTrue(m.acl_write_grant(head + " 0: user:fixture allow list,search\n"
                                                 " 1: group:staff allow writesecurity\n"))
        self.assertFalse(m.acl_write_grant(head + " 0: group:everyone deny delete\n"))
        self.assertFalse(m.acl_write_grant(head + " 0: group:everyone allow list,search,readattr\n"))
        self.assertFalse(m.acl_write_grant(head.replace("+", " ")))

    def test_a_build_never_uses_this_macs_screen_unless_told_to(self):
        _, args = self.main_with("build", *self.NUMBERS)
        self.assertIs(args[self.NO_HOST_SCREEN_ARG], True)
        _, args = self.main_with("build", *self.NUMBERS, "--host-screen")
        self.assertIs(args[self.NO_HOST_SCREEN_ARG], False)
        # A build reusing a recorded run's gates runs no screen suite, so none is held back.
        _, args = self.main_with("build", "--gates-passed-in", "20260929T101720Z-bee22332")
        self.assertIs(args[self.NO_HOST_SCREEN_ARG], False)
        code, err = self.main_refusal("release", *self.NUMBERS, "--host-screen")
        self.assertEqual(code, 2)
        self.assertIn("--host-screen is for `build` alone", err)

    def test_stable_takes_gates_passed_in_and_then_names_no_gate_count(self):
        stable = ["stable", "--from-nightly", "v1.2.0-nightly.20261018.65",
                  "--gates-passed-in", "20261018T154953Z-c752908c"]
        runner = Mock()
        _, args = self.main_with(*stable, runner=runner)
        self.assertEqual(args[0], "stable")
        self.assertEqual(args[self.GATES_PASSED_IN_ARG], "20261018T154953Z-c752908c")
        runner.return_value.run_that_built.assert_not_called()
        self.assertIs(args[self.NO_HOST_SCREEN_ARG], False)
        code, err = self.main_refusal(*stable, *self.NUMBERS)
        self.assertEqual(code, 2)
        self.assertIn("which runs no gate", err)

    def test_the_guest_and_vm_settings_the_shell_gives_reach_the_vm_boot_proof(self):
        kwargs, _ = self.main_with("build", *self.NUMBERS, environ={
            "RICHOS_GUI_HOST": "richos-test-1", "TESTVM_ROOT": "/Volumes/E1TB/testvm", # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
            # Not settings of this build's, and never refused: the agent harness's identity,
            # and a credential read from the shell on purpose for the signing steps.
            "RICHOS_AGENT_OWNER": "zach", "RICHOS_NOTARY_PROFILE": "fixture-profile"})
        self.assertEqual(kwargs["gui_host"], "richos-test-1")
        self.assertEqual(kwargs["vm_settings"], {"TESTVM_ROOT": "/Volumes/E1TB/testvm"}) # machine-path-exempt: negative or parser fixture; this literal is test input, never a storage default
        # `stable` boots its rebuilt bundle in the test VM too, so the same settings reach it.
        runner = Mock()
        runner.return_value.run_that_built.return_value = "20261018T154953Z-c752908c"
        kwargs, _ = self.main_with("stable", "--from-nightly", "v1.2.0-nightly.20261018.65",
                                   runner=runner, environ={"RICHOS_GUI_HOST": "richos-test-1"})
        self.assertEqual(kwargs["gui_host"], "richos-test-1")

    def stand_in_gui_proof(self, result, exit_code, write_proof=True):
        """A gui-proof-in-vm.sh that writes the proof file it was given `--out` and exits."""
        script = self.root / "state" / "source" / "richos" / "app" / "scripts" / "gui-proof-in-vm.sh"
        script.parent.mkdir(parents=True, exist_ok=True)
        body = ""
        if write_proof:
            body = ('while [ $# -gt 0 ]; do [ "$1" = --out ] && OUT="$2"; shift; done\n'
                    'mkdir -p "$(dirname "$OUT")"\n'
                    'printf "richos-gui-proof 1\\nsuite=shipped-bundle-boot\\nwhere=vm:richos-test-7\\n'
                    f'result={result}\\nwindows=1\\n" > "$OUT"\n')
        script.write_text(f"#!/bin/bash\n{body}exit {exit_code}\n")
        r = m.Runner(self.root, self.root / "state", {"PATH": "/usr/bin:/bin"}, io.StringIO())

        def run_it(*args, **_):
            # Runner.command's contract without the worker machinery: a nonzero exit raises.
            code = subprocess.run([str(a) for a in args], stdin=subprocess.DEVNULL).returncode
            if code:
                raise RuntimeError(f"{Path(str(args[0])).name} failed (exit {code}); see the run log")
        r.command = run_it
        return r

    def boot_proof(self, runner):
        with contextlib.redirect_stdout(io.StringIO()):
            return runner.vm_boot_proof("run-1")

    def test_a_passing_proof_over_a_failed_guest_stop_says_the_boot_was_proven(self):
        """Since a4bbd0ba gui-proof-in-vm.sh exits 1 when the proof passed but the guest would not
        stop. The boot was proven; the leftover guest is what is wrong, and the sentence names it."""
        error = self.boot_proof(self.stand_in_gui_proof("pass", 1))
        self.assertIn("ITS BOOT WAS PROVEN", error)
        self.assertNotIn("WAS NOT PROVEN", error)
        self.assertIn("COULD NOT BE STOPPED", error)
        self.assertIn("richos-test-7", error)
        self.assertIn("testvm/stop.sh richos-test-7", error)
        self.assertIn("still accepts the proof", error)

    def test_a_failed_or_missing_proof_is_still_not_proven(self):
        for result, code, write in (("fail:no-window", 1, True), ("pass", 2, False)):
            with self.subTest(result=result, written=write):
                error = self.boot_proof(self.stand_in_gui_proof(result, code, write_proof=write))
                self.assertIn("ITS BOOT WAS NOT PROVEN", error)
        self.assertIsNone(self.boot_proof(self.stand_in_gui_proof("pass", 0)))

    def test_a_passing_proof_left_by_an_earlier_attempt_does_not_prove_this_one(self):
        runner = self.stand_in_gui_proof("pass", 1, write_proof=False)
        old = runner.gui_proof_path("run-1")
        old.parent.mkdir(parents=True, exist_ok=True)
        old.write_text("richos-gui-proof 1\nwhere=vm:old\nresult=pass\n")
        os.utime(old, (1_000_000_000, 1_000_000_000))
        self.assertIn("ITS BOOT WAS NOT PROVEN", self.boot_proof(runner))

    def test_a_setting_no_step_would_receive_refuses_before_anything_starts(self):
        for command, extra, name in (("build", self.NUMBERS, "RICHOS_MUTANT_JOBS"),
                                     ("build", self.NUMBERS, "RUN_TESTS_NO_HOST_SCREEN"),
                                     # release runs every gate on this Mac; a guest name
                                     # would be ignored, so it is refused, not dropped.
                                     ("release", self.NUMBERS, "RICHOS_GUI_HOST")):
            with self.subTest(command=command, name=name):
                code, err = self.main_refusal(command, *extra, environ={name: "1"})
                self.assertEqual(code, 2)
                self.assertIn(f"your shell sets {name}, and no step of `{command}` would receive it", err)
                self.assertIn("Nothing has started", err)
                self.assertFalse((self.root / "state").exists())


class PublishedReportTests(unittest.TestCase):
    """After a release is published, ONE escalation for the lead and nothing on main: the real
    escalate.sh, a ledger of this test's own, and a real main and remote.

    The CEO, 2026-10-20: "why do I think that automatically writing a changelog is a retarded
    idea? (as opposed to automatically triggering a worker for the job of writing)". So the
    command writes no changelog, commits nothing and pushes nothing; it asks the lead, through
    the escalation ledger whose watch repeats until it is acknowledged, to start the worker
    from changelog-worker-brief.md.
    """

    TAG = "v1.2.1-nightly.20261020.68"

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.main, check=True, text=True,
                              capture_output=True).stdout.strip()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        environment = patch.dict(os.environ, {})
        environment.start()
        self.addCleanup(environment.stop)
        for name in ("GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME",
                     "GIT_COMMITTER_EMAIL", "EMAIL", "GIT_DIR", "GIT_INDEX_FILE"):
            os.environ.pop(name, None)
        self.root = Path(temp.name).resolve()
        self.ledger = self.root / "escalations.jsonl"
        os.environ[LEDGER_ENV] = str(self.ledger)
        self.remote, self.main = self.root / "remote.git", self.root / "main"
        self.git("init", "--bare", "-q", str(self.remote), cwd=self.root)
        self.git("init", "-q", "-b", "main", str(self.main), cwd=self.root)
        for key, value in (("user.name", "Fixture"), ("user.email", "fixture@example.invalid"),
                           ("core.hooksPath", "/dev/null")):
            self.git("config", key, value)
        self.git("remote", "add", "origin", str(self.remote))
        (self.main / "docs").mkdir()
        (self.main / "docs" / "CHANGELOG-NIGHTLY.md").write_text("# Nightly changelog\n")
        self.git("add", ".")
        self.git("commit", "-qm", "main as it was published from")
        self.git("push", "-q", "origin", "main")
        self.tip = self.git("rev-parse", "HEAD")
        self.runner = m.Runner(self.main, self.root / "state", {}, io.StringIO())
        self.runner.report_published = types.MethodType(REPORT_PUBLISHED, self.runner)
        # Every program this command starts by itself, in the order it starts them.
        self.started = []
        real_run = subprocess.run

        def run(argv, *args, **kwargs):
            self.started.append([str(a) for a in argv])
            return real_run(argv, *args, **kwargs)
        patcher = patch.object(m.subprocess, "run", side_effect=run)
        patcher.start()
        self.addCleanup(patcher.stop)

    def rows(self):
        return ([json.loads(line) for line in self.ledger.read_text().splitlines()]
                if self.ledger.exists() else [])

    def main_untouched(self):
        self.assertEqual(self.git("rev-parse", "refs/heads/main"), self.tip)
        self.assertEqual(self.git("rev-parse", "refs/heads/main", cwd=self.remote), self.tip)
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")

    def prepare(self, channel="nightly", extra=None):
        self.runner.prepare_changelog = types.MethodType(PREPARE_CHANGELOG, self.runner)
        tag = "v1.2.1" if channel == "stable" else self.TAG
        def command(*args, **kwargs):
            self.assertEqual(args[2], "notes-request")
            request = Path(args[args.index("--output") + 1])
            request.parent.mkdir(parents=True, exist_ok=True)
            packet = {"schema": 1, "tag": tag, "version": tag[1:], "channel": channel,
                      "source_commit": "a" * 40,
                      "build_commit": ("c" if channel == "stable" else "b") * 40,
                      "previous_tag": None, "previous_source": None, "changes": "history"}
            request.write_text(json.dumps({**packet, **(extra or {})}))
        self.runner.command = Mock(side_effect=command)
        return self.runner.prepare_changelog({"tag": tag, "channel": channel,
                                              "build_commit": ("c" if channel == "stable" else "b") * 40,
                                              "run_id": "fixture-run"}, self.root / "candidate")

    def test_notes_dispatch_precedes_publication_and_survives_repeat_requests(self):
        with contextlib.redirect_stdout(io.StringIO()):
            first = self.prepare()
            second = self.prepare()
        self.assertEqual(first, second)
        (row,) = self.rows()
        self.assertEqual(row["id"], first)
        self.assertIn("before publication", row["title"])
        self.assertIn("Keep rejected drafts off main", row["question"])
        self.assertIn("establish the release facts from the pinned implementation", row["question"])
        self.assertIn("complete changed-file inventory before writing", row["question"])
        self.assertNotIn("second-review", row["question"])
        self.assertIn("publish --run fixture-run", row["question"])
        self.assertIn("No CEO", row["question"])
        self.assertIn("then immediately run nightly-local.py publish --run", row["question"])
        self.assertIn("Keep this job open", row["question"])
        self.assertIn("remove its entry and record through the normal gate", row["question"])
        self.assertIn("--type newt --model opus --effort high --brief", row["question"])
        self.assertIn("while QA walks it", row["question"])
        self.assertIn("After QA READY", row["question"])
        self.assertEqual([args[0] for args in self.started], [str(m.ESCALATE)])
        self.main_untouched()

    def test_a_stable_notes_job_says_no_qa_walk_gates_it(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.prepare(channel="stable")
        (row,) = self.rows()
        self.assertIn("a stable has no QA walk", row["question"])
        self.assertIn("Once the stable build proofs pass (no QA walk)", row["question"])
        self.assertNotIn("while QA walks it", row["question"])
        self.assertNotIn("After QA", row["question"])

    def test_richer_source_packet_keeps_the_existing_job_and_refreshes_its_brief(self):
        with contextlib.redirect_stdout(io.StringIO()):
            first = self.prepare()
            request = next(self.runner.state.rglob("request.json"))
            sent = request.with_name("dispatched.json")
            old = json.loads(sent.read_text())
            # The receipt emitted by the live controller before this change.
            sent.write_text(json.dumps({"request_sha256": old["request_sha256"],
                                        "escalation": old["escalation"]}))
            request.with_name("brief.md").write_text("obsolete brief")
            enriched = {"changed_files": [{"status": "M", "path": "recovery.rs"}],
                        "changes": "compact history"}
            second = self.prepare(extra=enriched)
            third = self.prepare(extra=enriched)
        self.assertEqual((first, second, third), (first, first, first))
        self.assertEqual(len(self.rows()), 1)
        saved = json.loads(sent.read_text())
        self.assertEqual(saved["escalation"], first)
        self.assertNotEqual(saved["request_sha256"], old["request_sha256"])
        self.assertIn("identity_sha256", saved)
        self.assertIn("facts.md", request.with_name("brief.md").read_text())
        self.assertEqual(list(self.runner.state.rglob("*.part")), [])
        self.main_untouched()

    def test_changed_published_baseline_gets_a_new_notes_job(self):
        with contextlib.redirect_stdout(io.StringIO()):
            first = self.prepare()
            second = self.prepare(extra={"previous_tag": "v1.2.1-nightly.20261019.67",
                                         "previous_source": "d" * 40})
        self.assertNotEqual(first, second)
        self.assertEqual(len(self.rows()), 2)
        self.main_untouched()

    def test_an_unproven_old_receipt_cannot_suppress_the_notes_job(self):
        with contextlib.redirect_stdout(io.StringIO()):
            first = self.prepare()
            sent = next(self.runner.state.rglob("dispatched.json"))
            sent.write_text(json.dumps({"request_sha256": "f" * 64, "escalation": first}))
            self.prepare(extra={"changed_files": []})
        self.assertEqual(len(self.rows()), 2)
        self.main_untouched()

    def test_dispatch_names_newt_and_materializes_the_brief_for_both_release_kinds(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.prepare()
            self.prepare(channel="stable")
        nightly, stable = self.rows()
        self.assertIn("newt-opus-high-", nightly["question"])
        self.assertIn("--type newt --model opus --effort high", nightly["question"])
        self.assertIn("newt-opus-high-", stable["question"])
        self.assertIn("--type newt --model opus --effort high", stable["question"])
        for row, model in ((nightly, "opus"), (stable, "opus")):
            # The question quotes the command so it runs from a checkout path containing
            # a space; parse it as a shell would instead of matching raw text.
            command = re.search(r"exact command: `([^`]+)`", row["question"]).group(1)
            argv = shlex.split(command)
            self.assertEqual(Path(argv[0]).name, "spawn.sh")
            name = argv[1]
            # The name is the spawn guard's shape, <role>-<model>-<effort>-<identifier>, and
            # its model and effort words are the ones the command itself names.
            effort = argv[argv.index("--effort") + 1]
            self.assertEqual(argv[argv.index("--model") + 1], model)
            self.assertIn(effort, ("low", "medium", "high", "xhigh", "max"))
            self.assertRegex(name, r"^[a-z][a-z0-9]{1,15}-%s-%s-[a-z0-9]{1,12}$" % (model, effort))
        for identity, tag in (("b", self.TAG), ("c", "v1.2.1")):
            brief = self.root / "state/changelogs" / (identity * 40) / "brief.md"
            text = brief.read_text()
            self.assertIn(tag, text)
            self.assertNotIn("<TAG>", text)
            self.assertNotIn("<REQUEST>", text)
            self.assertIn(str(brief.with_name("request.json")), text)
            self.assertRegex(text, r"(?m)^ceo-todos-deferred: \S")
            self.assertRegex(text, r"(?m)^owned-state-ack: ecs \u2014 \S")
        self.main_untouched()

    def test_failed_dispatch_refuses_and_leaves_no_false_receipt(self):
        (self.root / "not-a-folder").write_text("")
        os.environ[LEDGER_ENV] = str(self.root / "not-a-folder" / "ledger")
        with self.assertRaisesRegex(RuntimeError, "could not be dispatched"):
            self.prepare()
        self.assertEqual(list((self.root / "state").rglob("dispatched.json")), [])
        self.main_untouched()

    def test_a_damaged_dispatch_receipt_cannot_suppress_the_notes_job(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.prepare()
            sent = next((self.root / "state").rglob("dispatched.json"))
            sent.write_text("{")
            self.prepare()
        self.assertEqual(len(self.rows()), 2)
        self.assertIn("escalation", json.loads(sent.read_text()))
        self.assertEqual(list((self.root / "state").rglob("*.part")), [])
        self.main_untouched()

    def test_nightly_publishes_without_an_after_publish_writing_job(self):
        self.assertIsNone(self.runner.report_published(self.TAG))
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.started, [])
        self.main_untouched()

    def test_stable_after_publish_job_only_bumps_the_next_version(self):
        with contextlib.redirect_stdout(io.StringIO()):
            raised = self.runner.report_published("v1.2.1", stable=True)
        (row,) = self.rows()
        self.assertEqual(row["id"], raised)
        self.assertEqual(row["title"], "v1.2.1 published; bump main's next release version.")
        self.assertIn("next-version-worker-brief.md", row["question"])
        self.assertIn("already published", row["question"])
        self.assertRegex(row["question"], r"zach-(?P<model>[a-z0-9]+)-high-nv121 --repo richos "
                         r"--type zach --model (?P=model) --effort high --brief")
        brief = self.runner.state / "next-versions/v1-2-1/next-version-worker-brief.md"
        self.assertIn(shlex.quote(str(brief)), row["question"])
        text = brief.read_text()
        self.assertIn("v1.2.1 is a published stable release", text)
        self.assertNotIn("<TAG>", text)
        self.assertNotIn("--model ", text)
        self.assertEqual([args[0] for args in self.started], [str(m.ESCALATE)])
        self.main_untouched()

    def test_a_changed_shelf_model_changes_both_the_spawn_name_and_model_flag(self):
        repo = self.root / "checkout"
        shelf = repo / "richos/engine/team/shelf/zach.md"
        shelf.parent.mkdir(parents=True)
        shelf.write_text("---\nname: zach\nmodel: haiku\n---\n\nmodel: sonnet\n")
        template = m.SCRIPTS / "next-version-worker-brief.md"
        (repo / m.SCRIPTS).mkdir(parents=True)
        shutil.copyfile(m.ROOT / template, repo / template)
        with patch.object(m, "ROOT", repo), contextlib.redirect_stdout(io.StringIO()):
            self.runner.report_published("v1.2.1", stable=True)
        (row,) = self.rows()
        self.assertIn("zach-haiku-high-nv121 --repo richos --type zach --model haiku --effort high",
                      row["question"])
        self.assertEqual([args[0] for args in self.started], [str(m.ESCALATE)])
        self.main_untouched()

    def test_a_failed_version_bump_dispatch_does_not_claim_publication_failed(self):
        (self.root / "not-a-folder").write_text("")
        os.environ[LEDGER_ENV] = str(self.root / "not-a-folder" / "ledger")
        with contextlib.redirect_stdout(io.StringIO()) as output:
            self.runner.report_published("v1.2.1", stable=True)
        self.assertIn("The release itself is published", output.getvalue())
        self.assertEqual(self.rows(), [])

    def test_unwritable_next_version_brief_does_not_claim_publication_failed(self):
        self.runner.state.mkdir(parents=True, exist_ok=True)
        (self.runner.state / "next-versions").write_text("not a directory")
        with contextlib.redirect_stdout(io.StringIO()) as output:
            self.runner.report_published("v1.2.1", stable=True)
        self.assertIn("The release itself is published", output.getvalue())
        self.assertRegex(output.getvalue(), r"zach-(?P<model>[a-z0-9]+)-high-nv121 --repo richos "
                         r"--type zach --model (?P=model) --effort high --brief")
        self.assertIn("If its brief is missing", output.getvalue())
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.started, [])
        self.main_untouched()

    def test_a_missing_shelf_model_does_not_claim_publication_failed(self):
        repo = self.root / "checkout"
        shelf = repo / "richos/engine/team/shelf/zach.md"
        shelf.parent.mkdir(parents=True)
        shelf.write_text("---\nname: zach\n---\n\nmodel: sonnet\n")
        with patch.object(m, "ROOT", repo), contextlib.redirect_stdout(io.StringIO()) as output:
            self.runner.report_published("v1.2.1", stable=True)
        self.assertIn("The release itself is published", output.getvalue())
        self.assertIn("model in Zach's shelf", output.getvalue())
        self.assertNotIn("Start Zach with this exact command", output.getvalue())
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.started, [])
        self.main_untouched()

    def test_the_brief_keeps_rejected_notes_off_main_and_makes_newt_own_source_facts(self):
        brief = (m.ROOT / m.CHANGELOG_WORKER_BRIEF).read_text()
        for text in ("<TAG>", "<REQUEST>", "QA's READY", "no QA walk", "facts.md", "changed_files",
                     "Never land a rejected", "changelog-instructions.md", "notes-draft"):
            self.assertIn(text, brief)


class WalkRecipeTests(unittest.TestCase):
    """The printed walk recipe starts the candidate on ONE scratch home (2026-09-24).

    Under HOME alone, Foundation's NSHomeDirectory() still named the real home, so a
    walked candidate put WebKit's store and the URL cache in the real ~/Library, where the
    daily driver (same bundle identifier) keeps them. These run the recipe's own lines with
    lib/home-probe.sh standing in for the app: no build, no window."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def test_the_recipe_names_one_canonical_noindex_home_and_a_clean_environment(self):
        # The un-resolved temporary folder is the /var symlink the product refuses as a home.
        scratch, lines = m.walk_recipe(Path("/x/RichOS.zip"), "run1", temp_root=tempfile.gettempdir())
        home = scratch / "home.noindex"
        self.assertEqual(scratch, scratch.resolve())
        self.assertTrue(scratch.name.endswith(".noindex"))
        text = "\n".join(lines)
        self.assertIn(f"HOME={shlex.quote(str(home))} CFFIXED_USER_HOME={shlex.quote(str(home))}", text)
        self.assertIn("/usr/bin/env -i ", text)
        self.assertIn("PATH=/usr/bin:/bin:/usr/sbin:/sbin", text)

    @unittest.skipUnless(sys.platform == "darwin", "Foundation's NSHomeDirectory()")
    def test_the_recipe_as_printed_starts_the_app_on_its_scratch_home(self):
        app = self.root / "src" / "RichOS.app" / "Contents" / "MacOS"
        app.mkdir(parents=True)
        probe = app / "richos-tauri"
        probe.write_bytes((Path(__file__).parent / "lib" / "home-probe.sh").read_bytes())
        probe.chmod(0o755)
        bundle = self.root / "RichOS-probe.zip"
        subprocess.run(["ditto", "-c", "-k", "--keepParent", str(self.root / "src" / "RichOS.app"), str(bundle)],
                       check=True)
        scratch, lines = m.walk_recipe(bundle, "probe", temp_root=self.root)
        home = scratch / "home.noindex"
        env = {"USER": os.environ.get("USER", "probe"), "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
               "HOME": os.environ.get("HOME", "/"), "WALK_RECIPE_CANARY": "from-the-shell"}
        result = subprocess.run(["bash", "-c", "\n".join(lines)], env=env, capture_output=True, text=True,
                                timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[richos] boot complete", result.stdout)
        seen = dict(line.split("=", 1) for line in (home / ".home-probe" / "env").read_text().splitlines()
                    if "=" in line)
        for bash_own in ("PWD", "SHLVL", "_"):
            seen.pop(bash_own, None)
        self.assertEqual(sorted(seen), ["CFFIXED_USER_HOME", "HOME", "PATH", "RICHOS_ACTIVATION", "TMPDIR", "USER"])
        self.assertEqual((seen["HOME"], seen["CFFIXED_USER_HOME"]), (str(home), str(home)))
        self.assertEqual(seen["TMPDIR"], str(home / "tmp") + "/")
        nshome = (home / ".home-probe" / "nshome").read_text().strip()
        self.assertEqual(Path(nshome).resolve(), home)



class GateReconciliationTests(unittest.TestCase):
    setUp = LocalTests.setUp
    def store(self, run="20261007T170000Z-11111111", identity="same"):
        library = str(Path(m.__file__).parent / "lib")
        if library not in sys.path:
            sys.path.insert(0, library)
        from nightly_gate_evidence import GateEvidence
        return GateEvidence(self.root / "records", run, lambda: identity, lambda _: None)

    def test_pass_survives_another_gates_failure_and_names_its_actual_run(self):
        first = self.store()
        first.record("gates/core-tests", "same", "passed", "525 passed")
        first.record("gates/updater-tests", "same", "failed", "55 passed; 1 failed")
        retry = self.store("20261007T170100Z-22222222")
        self.assertIsNotNone(retry.reusable("gates/core-tests", "same"))
        self.assertIsNone(retry.reusable("gates/updater-tests", "same"))
        retry.reuse("gates/core-tests", "same")
        self.assertEqual(retry.selected["gates/core-tests"]["status"], "reused")
        self.assertEqual(retry.selected["gates/core-tests"]["run_id"], first.run_id)
        self.assertEqual(len(list((self.root / "records").glob("*/*.json"))), 2)

    def test_changed_inputs_never_reuse_a_pass(self):
        store = self.store()
        store.record("gates/core-tests", "same", "passed", "green")
        self.assertIsNone(store.reusable("gates/core-tests", "different"))

    def test_a_new_failure_does_not_fall_back_to_older_green(self):
        first = self.store()
        first.record("gates/core-tests", "same", "passed", "green")
        second = self.store("20261007T170100Z-22222222")
        second.record("gates/core-tests", "same", "failed", "red")
        self.assertIsNone(second.reusable("gates/core-tests", "same"))
        self.assertTrue(second.unresolved("gates/core-tests", "same"))

    def test_damaged_record_log_or_suite_evidence_cannot_certify_a_pass(self):
        for suffix in (".log", ".json", ".sha256"):
            with self.subTest(suffix=suffix):
                store = self.store("20261007T170100Z-" + uuid.uuid4().hex[:8])
                store.record("gates/core-tests", "same", "passed", "green")
                path = Path(store.selected["gates/core-tests"]["record"])
                path.with_suffix(suffix).write_text("damaged")
                self.assertIsNone(store.reusable("gates/core-tests", "same"))

    def test_a_record_rotated_during_discovery_is_a_cache_miss(self):
        store = self.store()
        store.record("gates/core-tests", "same", "passed", "green")
        self.assertIsNotNone(store.reusable("gates/core-tests", "same"))
        path = Path(store.selected["gates/core-tests"]["record"])
        def rotate(_):
            path.unlink()
            return [path]
        with patch.object(Path, "glob", side_effect=rotate):
            self.assertIsNone(store.reusable("gates/core-tests", "same"))

    def test_cancelled_skipped_and_input_changed_gates_are_never_passes(self):
        for state in ("stopped", "skipped", "inputs-changed", "unqualified"):
            with self.subTest(state=state):
                store = self.store("20261007T170100Z-" + uuid.uuid4().hex[:8])
                store.record("gates/core-tests", "same", state, state)
                self.assertIsNone(store.reusable("gates/core-tests", "same"))

    def test_successful_body_with_changing_inputs_is_recorded_without_reuse(self):
        store = self.store(identity="after")
        with self.assertRaisesRegex(RuntimeError, "inputs-changed"):
            store.wrap("gates/core-tests", lambda: None, "before", lambda: "green", lambda: None)()
        self.assertEqual(store.selected["gates/core-tests"]["status"], "inputs-changed")
        self.assertIsNone(store.reusable("gates/core-tests", "before"))

    def test_finder_metadata_during_a_gate_keeps_the_input_fingerprint(self):
        from nightly_gate_evidence import GateEvidence

        source, state, runtime = (self.root / name for name in ("source", "state", "runtime"))
        for folder in (source, state, runtime):
            folder.mkdir()
        subprocess.run(["git", "init", "-q", str(source)], check=True)
        subprocess.run(["git", "-C", str(source), "-c", "core.hooksPath=/dev/null",
                        "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                        "-c", "core.excludesFile=/dev/null", "commit", "--allow-empty", "-qm", "fixture"], check=True)
        subprocess.run(["git", "-C", str(source), "config", "core.excludesFile", os.devnull], check=True)
        env = {"HOME": str(self.root), "PATH": os.defpath, "RICHOS_RUNTIME_DIR": str(runtime)}
        runner = m.Runner(source, state, env, io.StringIO())
        runner.source = source
        payload = runtime / "payload"
        payload.write_text("runtime content")

        def identity():
            return runner.gate_input_identity(False, True)

        def finder_visit():
            for folder in (source, runtime):
                (folder / ".DS_Store").write_text("finder metadata")

        planned = identity()
        store = GateEvidence(state / "gate-evidence", "fixture", identity, lambda _: None)
        store.wrap("gates/script-suites", finder_visit, planned, lambda: "green", lambda: {})()
        self.assertEqual(store.selected["gates/script-suites"]["status"], "passed")
        payload.write_text("changed runtime content")
        self.assertNotEqual(planned, identity())
        payload.write_text("runtime content")
        subprocess.run(["git", "-C", str(source), "add", "-f", "--", ".DS_Store"], check=True)
        self.assertNotEqual(planned, identity())

    def test_exception_preserves_failure_evidence_and_propagates(self):
        store = self.store()
        def red():
            raise RuntimeError("real failure")
        with self.assertRaisesRegex(RuntimeError, "real failure"):
            store.wrap("gates/core-tests", red, "same", lambda: "red", lambda: None)()
        self.assertEqual(store.selected["gates/core-tests"]["status"], "failed")

    def test_deadline_refusal_and_cancellation_keep_their_actual_states(self):
        for error, state, stopped in ((m.GateTimedOut("deadline"), "timed-out", False),
                                      (m.GateNotAdmitted("queue"), "refused", False),
                                      (RuntimeError("child stopped"), "stopped", True)):
            with self.subTest(state=state):
                store = self.store("20261007T170100Z-" + uuid.uuid4().hex[:8])
                def fail(error=error):
                    raise error
                with self.assertRaises(RuntimeError):
                    store.wrap("gates/core-tests", fail, "same", lambda: str(error),
                               lambda: None, stopping=lambda: stopped)()
                self.assertEqual(store.selected["gates/core-tests"]["status"], state)
                self.assertIsNone(store.reusable("gates/core-tests", "same"))

    def test_identical_run_cannot_overwrite_completed_evidence(self):
        store = self.store()
        store.record("gates/core-tests", "same", "failed", "red")
        with self.assertRaisesRegex(ValueError, "already exists"):
            store.record("gates/core-tests", "same", "passed", "green")
        self.assertIsNone(store.reusable("gates/core-tests", "same"))

    def test_real_identity_binds_dirty_source_untracked_source_external_files_and_settings(self):
        library = str(Path(m.__file__).parent / "lib")
        if library not in sys.path:
            sys.path.insert(0, library)
        import proof_evidence
        source = self.root / "state/source"
        source.mkdir(parents=True)
        config = self.root / "fixture.gitconfig"
        config.write_text('[user]\nname = Verification Fixture\nemail = fixture@example.invalid\n')
        fixture_env = {**os.environ, "HOME": str(self.root), "GIT_CONFIG_GLOBAL": str(config),
                       "GIT_CONFIG_NOSYSTEM": "1"}
        subprocess.run(["git", "init", "-q", str(source)], env=fixture_env, check=True)
        text = source / "input.txt"
        text.write_text("original")
        subprocess.run(["git", "-C", str(source), "add", "."], env=fixture_env, check=True)
        subprocess.run(["git", "-C", str(source), "commit", "-qm", "fixture"],
                       env=fixture_env, check=True)
        private = self.root / "private-list"
        private.write_text("fixture roster")
        models = [self.root / "model-a", self.root / "model-b"]
        for model in models:
            model.write_text("model")
        env = {"PATH": os.environ["PATH"], "HOME": str(self.root / "home"),
               "TMPDIR": str(self.root), "RICHOS_NAMED_PERSONS_FILE": str(private),
               "RICHOS_GUI_SPEECH_MODELS": os.pathsep.join(map(str, models)),
               "RICHOS_NIGHTLY_RUN_ID": "20261007T170000Z-11111111"}
        r = m.Runner(source, self.root / "state", env, io.StringIO(), gates_at_once="all")
        with patch.object(proof_evidence, "installed_dependencies", return_value={"fixture": "dependencies"}):
            initial = r.gate_input_identity(None, True)
            env["RICHOS_NIGHTLY_RUN_ID"] = "20261007T170100Z-22222222"
            self.assertEqual(r.gate_input_identity(None, True), initial)
            text.write_text("dirty")
            self.assertNotEqual(r.gate_input_identity(None, True), initial)
            text.write_text("original")
            self.assertEqual(r.gate_input_identity(None, True), initial)
            extra = source / "untracked.txt"
            extra.write_text("fixture")
            self.assertNotEqual(r.gate_input_identity(None, True), initial)
            extra.unlink()
            private.write_text("another roster")
            self.assertNotEqual(r.gate_input_identity(None, True), initial)
            private.write_text("fixture roster")
            models[1].write_text("changed model")
            self.assertNotEqual(r.gate_input_identity(None, True), initial)
            models[1].write_text("model")
            self.assertNotEqual(r.gate_input_identity(None, False), initial)
            r.gates_at_once = 1
            self.assertNotEqual(r.gate_input_identity(None, True), initial)
            r.gates_at_once = "all"
            with patch.object(proof_evidence, "installed_dependencies", return_value={"fixture": "changed"}):
                self.assertNotEqual(r.gate_input_identity(None, True), initial)

    def test_a_branch_started_in_the_shared_repository_does_not_change_the_gate_identity(self):
        # `git worktree add -b <branch> ... origin/main` in another session writes that branch's
        # upstream into the .git/config the build's checkout shares; a build whose checks all
        # passed was refused as inputs-changed for it.
        source = self.root / "state/source"
        source.mkdir(parents=True)
        config = self.root / "fixture.gitconfig"
        config.write_text('[user]\nname = Verification Fixture\nemail = fixture@example.invalid\n')
        fixture_env = {**os.environ, "HOME": str(self.root), "GIT_CONFIG_GLOBAL": str(config),
                       "GIT_CONFIG_NOSYSTEM": "1"}
        git = lambda *args: subprocess.run(["git", "-C", str(source), *args], env=fixture_env, check=True)
        subprocess.run(["git", "init", "-q", str(source)], env=fixture_env, check=True)
        (source / "input.txt").write_text("original")
        git("add", ".")
        git("commit", "-qm", "fixture")
        git("remote", "add", "origin", str(source))
        git("fetch", "-q", "origin")
        env = {"PATH": os.environ["PATH"], "HOME": str(self.root / "home"), "TMPDIR": str(self.root),
               "RICHOS_NAMED_PERSONS_FILE": str(self.root / "private-list"),
               "RICHOS_NIGHTLY_RUN_ID": "20261007T170000Z-11111111"}
        r = m.Runner(source, self.root / "state", env, io.StringIO(), gates_at_once="all")
        library = str(Path(m.__file__).parent / "lib")
        if library not in sys.path:
            sys.path.insert(0, library)
        import proof_evidence
        with patch.object(proof_evidence, "installed_dependencies", return_value={"fixture": "dependencies"}):
            initial = r.gate_input_identity(None, True)
            default = subprocess.run(["git", "-C", str(source), "symbolic-ref", "--short", "HEAD"],
                                     env=fixture_env, capture_output=True, text=True, check=True).stdout.strip()
            git("branch", "-q", "--track", "codex/another-session", "origin/" + default)
            written = (source / ".git/config").read_text()
            self.assertIn('[branch "codex/another-session"]', written, "the fixture wrote no upstream entry")
            self.assertEqual(r.gate_input_identity(None, True), initial,
                             "another session's new branch changed the gate identity")
            # Any other setting is still an input.
            git("config", "core.hooksPath", str(self.root / "hooks"))
            self.assertNotEqual(r.gate_input_identity(None, True), initial)
            git("config", "--unset", "core.hooksPath")
            self.assertEqual(r.gate_input_identity(None, True), initial)
            git("config", "remote.origin.url", str(self.root / "elsewhere"))
            self.assertNotEqual(r.gate_input_identity(None, True), initial)

    def test_release_keeps_every_gate_fresh(self):
        r = self.retry_runner("20261007T170100Z-22222222")
        r.reconcile_gates = Mock(side_effect=AssertionError("release reused evidence"))
        r.run_gates = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            r.gates(skip_unchanged=False)
        self.assertEqual(tuple(name for name, _ in r.run_gates.call_args.args[0]), m.GATE_NAMES)
        r.reconcile_gates.assert_not_called()

    def retry_runner(self, run):
        r = m.Runner(self.root, self.root / "state", {"RICHOS_NIGHTLY_RUN_ID": run},
                     io.StringIO(), gates_at_once=1)
        r.gate_input_identity = Mock(return_value={"source_commit": "a" * 40, "inputs_sha256": "b" * 64})
        return r

    def test_provider_window_is_checked_again_even_after_a_pass(self):
        name = "gates/compact-window"
        first = self.retry_runner("20261007T170000Z-11111111")
        second = self.retry_runner("20261007T170100Z-22222222")
        with contextlib.redirect_stdout(io.StringIO()):
            first.run_gates(first.reconcile_gates([(name, lambda: None)], None, False))
            self.assertIn(name, first.gate_evidence.selected)
            with self.assertRaisesRegex(RuntimeError, "provider default"):
                second.run_gates(second.reconcile_gates(
                    [(name, Mock(side_effect=RuntimeError("provider default")))], None, False))

    def test_runner_retries_only_unresolved_gates_and_keeps_prerequisites(self):
        seen = []
        first = self.retry_runner("20261007T170000Z-11111111")
        gates = [("gates/core-tests", lambda: seen.append("core")),
                 ("gates/updater-tests", lambda: (_ for _ in ()).throw(RuntimeError("red")))]
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(RuntimeError, "red"):
            first.run_gates(first.reconcile_gates(gates, None, False))
        second = self.retry_runner("20261007T170100Z-22222222")
        gates = [("gates/core-tests", lambda: seen.append("core-again")),
                 ("gates/updater-tests", lambda: seen.append("updater-retry")),
                 ("gates/release-smoke", lambda: seen.append("smoke"))]
        with contextlib.redirect_stdout(io.StringIO()):
            second.run_gates(second.reconcile_gates(gates, None, False))
        self.assertEqual(seen, ["core", "updater-retry", "smoke"])
        self.assertEqual(second.gate_evidence.selected["gates/core-tests"]["status"], "reused")

    def test_resumed_script_lint_uses_its_actual_proven_run(self):
        first = self.retry_runner("20261007T170000Z-11111111")
        report = {"commit": "a" * 40, "run_id": first.env["RICHOS_NIGHTLY_RUN_ID"],
                  "suites": [{"name": "lint.test.sh", "state": "passed"}]}
        first.state.mkdir(parents=True)
        def scripts():
            (first.state / m.SUITE_RESULTS).write_text(json.dumps(report))
        with contextlib.redirect_stdout(io.StringIO()):
            first.run_gates(first.reconcile_gates([("gates/script-suites", scripts)], None, True))
        second = self.retry_runner("20261007T170100Z-22222222")
        lint = Path(m.__file__).parent / 'lint'
        with patch.object(sys, 'path', [str(lint), *sys.path]):
            spec = importlib.util.spec_from_file_location('reconciled_lint_driver', lint / 'driver.py')
            driver = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(driver)
        def run_lint(*args, **kwargs):
            self.assertEqual(args[:2], ('bash', second.source / m.SCRIPTS / 'lint.sh'))
            self.assertEqual(driver.main([str(a) for a in args[2:]]), 0)
        second.command = run_lint
        second.run_gates = lambda gates: dict(gates)['gates/lint-tauri']()
        with patch.dict(os.environ, second.env), \
                patch.object(driver, 'inventory', return_value={}), \
                patch.object(driver, 'checked', return_value='fixture'), \
                patch.object(driver, 'versions', return_value={}), \
                patch.object(driver, 'static_full') as static, \
                patch.object(driver, 'rust_fast') as fast, \
                patch.object(driver, 'tauri') as tauri, \
                contextlib.redirect_stdout(io.StringIO()):
            second.gates(skip_unchanged=True, no_host_screen=True)
        self.assertEqual((static.call_count, fast.call_count, tauri.call_count), (0, 0, 0))
        self.assertEqual(json.loads((second.state / m.SUITE_RESULTS).read_text()), report)
        self.assertEqual(second.gate_evidence.selected['gates/script-suites']['run_id'], report['run_id'])


    def test_a_reused_script_gate_restores_its_frozen_report(self):
        first = self.retry_runner("20261007T170000Z-11111111")
        report = {"commit": "a" * 40, "run_id": first.env["RICHOS_NIGHTLY_RUN_ID"], "suites": []}
        first.state.mkdir(parents=True)
        def scripts():
            (first.state / m.SUITE_RESULTS).write_text(json.dumps(report))
        with contextlib.redirect_stdout(io.StringIO()):
            first.run_gates(first.reconcile_gates([("gates/script-suites", scripts)], None, True))
        (first.state / m.SUITE_RESULTS).write_text('{"another": "run"}')
        second = self.retry_runner("20261007T170100Z-22222222")
        with contextlib.redirect_stdout(io.StringIO()):
            second.run_gates(second.reconcile_gates([
                ("gates/script-suites", lambda: self.fail("script gate repeated")),
                ("gates/lint-tauri", lambda: None)], None, True))
        self.assertEqual(json.loads((first.state / m.SUITE_RESULTS).read_text()), report)
        self.assertEqual(second.gate_evidence.selected["gates/script-suites"]["run_id"], report["run_id"])

    def test_ui_reuse_reconciles_frozen_receipts_instead_of_running_suites(self):
        first = self.retry_runner("20261007T170000Z-11111111")
        receipts = first.state / "ui-receipts"
        receipts.mkdir(parents=True)
        record = {"commit": "a" * 40, "suite": "fixture.js", "exit": 0, "records": []}
        def ui():
            (receipts / "fixture.receipt.json").write_text(json.dumps(record))
        with contextlib.redirect_stdout(io.StringIO()):
            first.run_gates(first.reconcile_gates([(m.UI_SUITE_GATE, ui)], None, True))
        second = self.retry_runner("20261007T170100Z-22222222")
        second.command = Mock()
        with contextlib.redirect_stdout(io.StringIO()):
            pending = second.reconcile_gates([(m.UI_SUITE_GATE, lambda: self.fail("UI repeated"))], None, True)
        self.assertEqual(pending, [])
        args = second.command.call_args.args
        self.assertEqual(args[:2], ("node", "run.js"))
        self.assertTrue(args[2].startswith("--coverage="))
        snapshot = Path(args[2].split("=", 1)[1])
        self.assertEqual(json.loads((snapshot / "fixture.receipt.json").read_text()), record)
        self.assertEqual(second.gate_evidence.selected[m.UI_SUITE_GATE]["status"], "reused")
        third = self.retry_runner("20261007T170200Z-33333333")
        third.command = Mock(side_effect=RuntimeError("missing coverage"))
        with contextlib.redirect_stdout(io.StringIO()):
            pending = third.reconcile_gates([(m.UI_SUITE_GATE, ui)], None, True)
        self.assertEqual([name for name, _ in pending], [m.UI_SUITE_GATE])
        self.assertNotIn(m.UI_SUITE_GATE, third.reused_gates)

    def test_sequential_retry_still_runs_the_prerequisite_before_its_failed_dependent(self):
        r = self.retry_runner("20261007T170000Z-11111111")
        seen = []
        r.run_gates([("gates/lint-tauri", lambda: seen.append("lint")),
                     ("gates/script-suites", lambda: seen.append("scripts"))])
        self.assertEqual(seen, ["scripts", "lint"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
