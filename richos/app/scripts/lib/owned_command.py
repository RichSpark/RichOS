"""Shared admission-aware command deadline used by commit and nightly checks."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

def finish_group(process, *, term_grace=15, kill_grace=2, error_type=RuntimeError):
    """Stop only the session/group we created, including surviving grandchildren.

    Descendants that deliberately call setsid/setpgid escape this boundary. This
    is process-group ownership, not an OS container or a claim to discover those
    descendants. No process-name lookup is used.
    """
    def exists():
        process.poll()  # Reap the leader before testing its group.
        try:
            os.killpg(process.pid, 0)
            return True
        except ProcessLookupError:
            return False
        except PermissionError:
            # macOS can briefly report EPERM while orphaned group members are
            # being reaped. Treat it as present and keep the bounded wait.
            return True

    for sig, grace in ((signal.SIGTERM, term_grace), (signal.SIGKILL, kill_grace)):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            break
        except PermissionError:
            # A group of exiting orphans may briefly reject signals on macOS.
            # The deadline and final presence check still apply.
            pass
        until = time.monotonic() + grace
        while exists() and time.monotonic() < until:
            time.sleep(0.02)
        if not exists():
            break
    try:
        process.wait(timeout=kill_grace)
    except subprocess.TimeoutExpired:
        raise error_type(f"owned command group {process.pid} did not exit after bounded cleanup") from None
    if exists():
        raise error_type(f"owned command group {process.pid} did not exit after bounded cleanup")


# Written by the command's first instruction AFTER worker_tokens.py admitted it, and before
# it execs the real command (same pid, so the owned group is unchanged).
ADMITTED_SHIM = ': > "$0" && exec "$@"'
ADMISSION_POLL = 0.1
# A command that waits for a second, nested admission of its own (proof-run.py waiting for a
# proof-run slot and first check's admission) creates this file once admitted; the deadline's
# clock starts then. Review rv-20261011T232800Z-6d2774ef-374f P1: the workspace-mutants gate's
# clock started at the machine token, so a long proof-slot wait could kill a healthy gate.
EXECUTION_MARKER_ENV = "RICHOS_EXECUTION_STARTS_MARKER"


def owned_run(args, *, library, finish, timeout=None, groups=None, cleanup=False, release_build=False,
              nested_wait=None, wall_deadline=None, **kwargs):
    """subprocess.run's result shape with bounded, owned-group cleanup on all exits.

    `groups`, when given, is the run's OwnedGroups: the command is registered there for as
    long as it lives, so a failing gate elsewhere can stop it (Runner.run_gates).

    `release_build` registers the supervisor with the CPU guard as a release build
    instead of a plain session, which gives the compiler under it the guard's longer
    per-process window (cpu_guard.BUILD_WINDOW). Only the build step passes it: on
    2026-09-28 the guard's 10-second rule stopped rustc compiling the app binary at
    4.52 cores after every gate had passed (run 20260928T190111Z-40a16163).

    `timeout` MEASURES EXECUTION, NEVER QUEUEING. Every command first waits in
    worker_tokens.py for one of the machine's worker tokens, and until 2026-09-29 the deadline
    ran from the spawn, so a gate beside the mutation pool spent its budget in the queue: run
    20260929T003824Z-01545196, the UI gate's 30 s `git status` cleanup "timed out" while the
    pool held the tokens. The clock now starts when the command is ADMITTED (the shim above
    writes a marker as its first act under the token), as ci-shard.sh does per unit. The wait
    for a token keeps its own bound: worker_tokens.py gives up after 1800 s and exits 75.
    The result carries `admission_seconds`, `execution_seconds` and `admitted`; so does the
    TimeoutExpired raised when execution runs past `timeout`.

    `nested_wait`, when given, says the command waits for a nested admission of its own after
    the token (proof-run.py's slot and first check) and bounds that wait in seconds: the clock starts
    when the command creates the file named in EXECUTION_MARKER_ENV, and that wait counts as
    admission. A command that never creates it is refused after `nested_wait` seconds;
    an absent marker never invents an execution start or a successful verdict.

    A coordinator can also supply an absolute monotonic `wall_deadline` shared by
    several commands. It bounds the entire phase, including admission. Its
    TimeoutExpired carries `phase_deadline` so the caller can distinguish it
    from a command's own execution or nested admission timeout."""
    worker = library / "worker_tokens.py"
    # The worker wrapper owns its command, but does not watch this coordinator.
    # Keep an independent supervisor tied to our identity around the entire
    # admission/worker lifetime, so even SIGKILL here cancels waiting or active work.
    supervisor = library / "proc_tree.py"
    role = ["--guard-role", "release-build"] if release_build else []
    scratch = Path(tempfile.mkdtemp(prefix="richos-nightly-admission-"))
    marker, timing = scratch / "admitted", scratch / "timing.json"
    execution_marker = scratch / "execution-starts"
    if nested_wait is not None:
        kwargs["env"] = {**(kwargs.get("env") or os.environ), EXECUTION_MARKER_ENV: str(execution_marker)}
    started = time.monotonic()
    token_at = admitted_at = None

    def admitted():
        nonlocal token_at, admitted_at
        if token_at is None and marker.exists():
            token_at = time.monotonic()
        if admitted_at is None and token_at is not None:
            if nested_wait is None:
                admitted_at = token_at
            elif execution_marker.exists():
                admitted_at = time.monotonic()
        return admitted_at is not None

    def phase_expired(now):
        expired = subprocess.TimeoutExpired(args, max(0, wall_deadline - started))
        expired.phase_deadline = True
        expired.admitted = admitted_at is not None
        expired.admission_seconds = (admitted_at or now) - started
        expired.execution_seconds = now - admitted_at if admitted_at is not None else 0.0
        return expired

    process = None
    try:
        process = subprocess.Popen([sys.executable, str(supervisor), "run", str(os.getpid()), *role, "--",
                                    sys.executable, str(worker), "machine", "--timing", str(timing), "--",
                                    "/bin/sh", "-c", ADMITTED_SHIM, str(marker), *map(str, args)],
                                   start_new_session=True, **kwargs)
        if groups is not None:
            groups.add(process, cleanup)
        while True:
            # Queued: look for the admission marker every ADMISSION_POLL seconds (communicate()
            # keeps draining the pipes meanwhile). Admitted: the rest of the budget, once.
            running = admitted()
            now = time.monotonic()
            remaining = wall_deadline - now if wall_deadline is not None else None
            if remaining is not None and remaining <= 0:
                raise phase_expired(now)
            if not running:
                if token_at is not None and nested_wait is not None and \
                        time.monotonic() >= token_at + nested_wait:
                    expired = subprocess.TimeoutExpired(args, nested_wait)
                    expired.admitted = False
                    expired.admission_seconds = time.monotonic() - started
                    expired.execution_seconds = 0.0
                    raise expired from None
                wait = ADMISSION_POLL
            elif timeout is None:
                wait = None
            else:
                wait = max(0.0, admitted_at + timeout - time.monotonic())
            if remaining is not None:
                wait = remaining if wait is None else min(wait, remaining)
            try:
                stdout, stderr = process.communicate(timeout=wait)
                break
            except subprocess.TimeoutExpired:
                # Retrying communicate() after its timeout loses no output (subprocess docs).
                now = time.monotonic()
                if wall_deadline is not None and now >= wall_deadline:
                    raise phase_expired(now) from None
                if admitted_at is not None and timeout is not None and \
                        time.monotonic() >= admitted_at + timeout:
                    expired = subprocess.TimeoutExpired(args, timeout)
                    expired.admitted = True
                    expired.admission_seconds = admitted_at - started
                    expired.execution_seconds = time.monotonic() - admitted_at
                    raise expired from None
        result = subprocess.CompletedProcess(args, process.returncode, stdout, stderr)
        ended = time.monotonic()
        admitted()
        try:
            row = json.loads(timing.read_text())
            result.admitted = bool(row["admitted"])
            result.admission_seconds = float(row["admission_seconds"])
            result.execution_seconds = float(row["execution_seconds"])
        except (OSError, ValueError, KeyError, TypeError):
            result.admitted = admitted_at is not None
            result.admission_seconds = (admitted_at or ended) - started
            result.execution_seconds = ended - admitted_at if admitted_at is not None else 0.0
        else:
            if token_at is not None and admitted_at is not None and admitted_at > token_at:
                # The token's timing row counts the nested wait as execution; it was admission.
                nested = admitted_at - token_at
                result.admission_seconds += nested
                result.execution_seconds = max(0.0, result.execution_seconds - nested)
        if nested_wait is not None and admitted_at is None:
            # The worker's timing only proves its outer token. No nested execution
            # start was confirmed, even if that wrapper returned successfully.
            result.admitted = False
            result.admission_seconds, result.execution_seconds = ended - started, 0.0
            result.admission_reason = "nested execution-start marker was not received"
            if result.returncode == 0:
                result.returncode = 75
        return result
    finally:
        failure = sys.exc_info()[1]
        try:
            if process is not None:
                try:
                    finish(process)
                except Exception as cleanup_error:
                    if not getattr(failure, "phase_deadline", False):
                        raise
                    failure.cleanup_error = cleanup_error
        finally:
            if groups is not None and process is not None:
                groups.discard(process)
            if process is not None:
                for stream in (process.stdout, process.stderr):
                    if stream is not None:
                        stream.close()
            shutil.rmtree(scratch, ignore_errors=True)

