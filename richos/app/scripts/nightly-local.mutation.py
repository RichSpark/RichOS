#!/usr/bin/env python3
"""nightly-local.mutation.py -- each property of gates-at-once, watched going red.

A green case is evidence of nothing until it has been seen to fail for its own reason. For
each mutant this removes ONE property from nightly-local.py, runs the case that owns the
property against the mutated module, and demands that case fail -- after first demanding it
pass against the unmutated source, so a case that cannot pass is never scored as a catch.

THE SHIPPED FILE IS NEVER OPENED FOR WRITING. The mutated text is compiled in memory under
the real file's name, so every path the module derives from `__file__` (the engine's
worker_tokens.py and proc_tree.py, the repository root) is the real one; nothing needs to
be restored however this run ends. The engine's mutation-harness.sh is the same idea for
engine files; this file lives outside the engine, so it carries its own small loop.

Invoked by nightly-local.test.sh. Exit 0 = every property proven load-bearing.
"""
# THE MERGE GATE LEAVES THIS PASS TO THE NIGHTLY (richos/app/scripts/autocheck/README.md): the
# gate runs the suite with RICHOS_MUTATION_PASSES=0; the app nightly's script suites run it.
# The gate still runs text_only() below: no case runs, but a mutant that no longer matches its
# source, or names a case that is gone, is refused there instead of at the nightly.
import importlib.util
import io
import os
from pathlib import Path
import sys
import time
import types
import unittest

HERE = Path(__file__).resolve().parent
SOURCE = HERE / "nightly-local.py"
TESTS = HERE / "nightly-local.test.py"

# (name, case in GatesAtOnceTests, old text, new text, what the build would do without it)
MUTANTS = (
    ("gates-run-one-at-a-time-despite-all",
     "test_independent_gates_run_at_the_same_time",
     'limit = len(gates) if self.gates_at_once == "all" else int(self.gates_at_once)',
     'limit = 1',
     "every gate would wait for the one before it however free the Mac is."),
    ("a-gate-starts-before-what-it-reads",
     "test_a_gate_waits_only_for_the_gate_whose_output_it_reads",
     'if not all(d in passed for d in GATE_AFTER.get(name, ())):',
     'if False:',
     "the lint would read a suite receipt not yet written."),
    ("more-gates-than-the-operator-chose",
     "test_the_number_of_gates_at_once_is_honored",
     'if len(running) >= limit:',
     'if False:',
     "ten busy engineers' Mac would get every gate at once whatever number was chosen."),
    ("a-failure-does-not-stop-the-rest",
     "test_one_failing_gate_refuses_the_build_and_stops_the_rest",
     'first = (name, error)\n                    self.groups.stop()',
     'first = (name, error)',
     "a refused build would keep simulators and cores busy until its slowest gate finished."),
    ("a-failure-does-not-refuse-the-build",
     "test_one_failing_gate_refuses_the_build_and_stops_the_rest",
     'raise self.deadline_failure or first[1]',
     'pass',
     "a build with a red gate would go on to sign, notarize and publish."),
    ("the-phone-count-never-reaches-the-suites",
     "test_the_simulated_phone_count_reaches_the_suites_and_nothing_else_sets_it",
     'SIMULATED_PHONES_ENV: str(simulated_phones)}',
     'SIMULATED_PHONES_ENV: "1"}',
     "the chosen number of phones would be logged and ignored."),
    ("the-desktop-build-runs-the-phone-apps-suites",
     "test_the_desktop_build_runs_only_the_desktop_apps_suites",
     '"run-tests.sh", "--for", "desktop",',
     '"run-tests.sh",',
     "every phone-app suite, simulators included, would run inside the desktop nightly again."),
    ("the-desktop-build-asks-for-the-iphone-middle-size",
     "test_the_desktop_build_runs_only_the_desktop_apps_suites",
     '"RICHOS_IOS_POOL_WAIT": str(SCRIPT_IOS_POOL_WAIT),',
     '"RICHOS_NATIVE_IOS_APP_A8": "1", "RICHOS_IOS_POOL_WAIT": str(SCRIPT_IOS_POOL_WAIT),',
     "the desktop build would ask for A8, a phone-app case, the moment native-ios-app ran in it."),
    # Since 419e71e71 (hunt part 2 v3, R48) only --gates-at-once is required; a desktop build
    # is no longer made to name a simulated-phone count none of its gates uses.
    ("a-build-starts-without-the-gates-at-once",
     "test_a_build_that_does_not_name_the_gates_at_once_does_not_start",
     'if runs_gates and args.gates_at_once is None:',
     'if False:',
     "a forgotten decision would be a silent default, not a refusal."),
    ("the-chosen-numbers-are-not-logged",
     "test_the_chosen_numbers_and_who_chose_them_are_the_logs_first_lines",
     '            self.record_settings()\n            if command == "build":',
     '            pass\n            if command == "build":',
     "nobody could tell from a run log how it was told to run, or who told it."),
)


def load(text):
    """nightly-local.py from `text`, under the real file's name and path."""
    module = types.ModuleType("nightly_local_under_test")
    module.__file__ = str(SOURCE)
    exec(compile(text, str(SOURCE), "exec"), module.__dict__)
    return module


def tests_against(module):
    spec = importlib.util.spec_from_file_location("nightly_local_tests", TESTS)
    tests = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tests)
    tests.m = module
    return tests


def passes(module, case):
    tests = tests_against(module)
    suite = unittest.defaultTestLoader.loadTestsFromName(f"GatesAtOnceTests.{case}", tests)
    result = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(suite)
    return result.testsRun == 1 and result.wasSuccessful()


def main():
    shipped = SOURCE.read_text()
    print("=== nightly-local gates-at-once: every property, proven load-bearing by removing it ===")
    failed = 0
    for case in sorted({case for _, case, *_ in MUTANTS}):
        if not passes(load(shipped), case):
            print(f"  FAIL  control: {case} is red on the UNMUTATED source, so it proves nothing")
            failed += 1
    proven = 0
    for name, case, old, new, why in MUTANTS:
        started = time.monotonic()
        count = shipped.count(old)
        if count != 1:
            print(f"  FAIL  {name}: the text to mutate appears {count} times, not once")
            failed += 1
            continue
        caught = not passes(load(shipped.replace(old, new)), case)
        took = time.monotonic() - started
        if caught:
            proven += 1
            print(f"  PASS  {name} -- removing it turns {case} red  [{took:.1f}s]")
        else:
            print(f"  FAIL  {name} -- {case} stayed green without it: {why}")
            failed += 1
    print(f"=== mutation: {proven} of {len(MUTANTS)} properties proven"
          f"{'' if failed else ' -- all load-bearing'} ===")
    return 1 if failed else 0


def text_only():
    """What the merge gate checks while it skips this pass: each mutant's text appears exactly
    once in nightly-local.py, and each case it names is a test in GatesAtOnceTests. A text
    search; no case runs. Until 2026-10-05 the gate checked nothing here, so 419e71e71 renamed
    a case and the text a mutant read, and only the nightly refused (fixed in df0feab6e)."""
    shipped = SOURCE.read_text()
    tests = TESTS.read_text()
    start = tests.find("\nclass GatesAtOnceTests(")
    end = tests.find("\nclass ", start + 1) if start >= 0 else -1
    cases = tests[start:end if end >= 0 else len(tests)] if start >= 0 else ""
    problems = []
    for name, case, old, *_ in MUTANTS:
        if shipped.count(old) != 1:
            problems.append(f"{name}: the text to mutate appears {shipped.count(old)} times in {SOURCE.name}, not once")
        if f"    def {case}(" not in cases:
            problems.append(f"{name}: {case} is not a test in GatesAtOnceTests ({TESTS.name})")
    for problem in problems:
        print(f"  FAIL  {problem}")
    print("NOT RUN: %s, a mutation pass (RICHOS_MUTATION_PASSES=0, the merge gate; the nightly runs it); "
          "text check of its %d mutants: %s" % (Path(__file__).name, len(MUTANTS),
                                                "%d problem(s)" % len(problems) if problems else "all match"))
    return 1 if problems else 0


if __name__ == "__main__":
    if os.environ.get("RICHOS_MUTATION_PASSES") == "0":
        sys.exit(text_only())
    sys.exit(main())
