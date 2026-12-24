#!/usr/bin/env python3
"""Keep the app's own record of native hook callbacks; the guards read Claude Code's transcript.

Every hook call is appended whole to `<state>/<session>/callbacks.jsonl`, the app's own event
feed (read by steering.rs, output.rs, work_host.rs and app_workers.rs), and the output record's
witnesses go to `writes.jsonl`. The payload goes on to the guards unchanged, with Claude Code's
own `transcript_path`, as in the terminal.

Until 2026-10-31 each call was also projected into a second transcript, `guard-transcript.jsonl`,
and the guards were handed that file instead (e94b7a2c2): 262 MB on the CEO's Mac, and a guard
reading the projection missed what only Claude Code's transcript holds, the host's compaction
lines (3dd003945). The projection's one addition was marking which input the app's ledger
attests as the user's words; the guards that need his words read that ledger directly
(pierce.py `desktop_messages`, under the app's `RICHOS_APP_SCOPE`). richos-hq
docs/research/2026-10-31-app-terminal-differences.md finding 10.
"""
import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
import time


def append(path, value):
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "a") as stream:
        stream.write(json.dumps(value, ensure_ascii=False) + "\n")
        stream.flush()
        os.fsync(stream.fileno())


# ---- The output record's witnesses (b) and (c) --------------------------------------
#
# Output side panel PRD, richos-hq docs/prds/2026-10-05-output-side-panel.md, §4.1 (b)/(c)
# and §4.8. Two kinds of row go to evidence/<session>/writes.jsonl, PATHS ONLY (no file
# content, no command text), and the app joins them to a thread by session:
#   (b) a PostToolUse for Write/Edit/MultiEdit/NotebookEdit, the tool's own path;
#   (c) a file a Bash command made, seen on the DISK: a regular file in a directory the
#       command ran in or named, or a file it named, whose mtime is at or after the command
#       started. A second pass at Stop / SubagentStop catches what finished in the background.
# A pass that fails never fails the tool call: it is reported and appends nothing.

WRITE_TOOLS = ("Write", "Edit", "MultiEdit", "NotebookEdit")
WRITES_FILE = "writes.jsonl"
DIRECTORY_ENTRY_CAP = 2000
NEVER_INSIDE = frozenset((".git", "node_modules", "target"))
SAFE_NAME = re.compile(r"[A-Za-z0-9_-]{1,128}")


def now_ms():
    return time.time_ns() // 1_000_000


def _absolute(raw, cwd):
    if not isinstance(raw, str) or not raw or "\0" in raw:
        return None
    path = os.path.expanduser(raw)
    if not os.path.isabs(path):
        if not isinstance(cwd, str) or not os.path.isabs(cwd):
            return None
        path = os.path.join(cwd, path)
    return os.path.normpath(path)


def _under(path, root):
    return path == root or path.startswith(root.rstrip("/") + "/")


def _excluded(path, excluded, allowed=()):
    """Never inside .git, node_modules or target; never anything under the app's own data,
    EXCEPT under an `allowed` root (§4.1 (c)'s carve-out, slice S2b): every back-end worker's
    workspace is `<app-data>/engine-state/target-worktrees/<scope>/<name>`, so excluding the data
    directory wholesale dropped every file a worker's command made (a `pandoc` PDF built in its
    worktree, 2026-10-05). The NEVER_INSIDE names still apply inside an allowed root: a
    worktree's `.git` is a file, and its build output is not a deliverable."""
    if any(part in NEVER_INSIDE for part in Path(path).parts):
        return True
    if any(_under(path, root) for root in allowed):
        return False
    return any(_under(path, root) for root in excluded)


# Keep in step with output.rs. New engine logs and provider state are
# private by default. This applies to account homes, never project folders.
CLAUDE_AUTHOR_DIRS = ("skills", "commands", "agents", "rules", "hooks", "output-styles")
CLAUDE_AUTHOR_FILES = ("settings.json", "settings.local.json", "CLAUDE.md", "CLAUDE.local.md",
                       "keybindings.json", "statusline.sh")


def _user_path(path, accounts, attachments):
    for root in accounts:
        if _under(path, root):
            relative = os.path.relpath(path, root)
            return relative in CLAUDE_AUTHOR_FILES or relative.partition("/")[0] in CLAUDE_AUTHOR_DIRS
    return any(_under(path, root) for root in attachments)


def _private_command_roots(payload, accounts):
    """Claude appends to its own records independently of the command. A read
    can name a whole directory of live sessions, including another lease's."""
    # The callback identifies the actual account, including a linked projects
    # folder and subagent transcripts below the session directory.
    transcript = _absolute(payload.get("transcript_path"), None)
    if transcript:
        for parent in Path(transcript).parents:
            if parent.name == "projects":
                yield os.path.realpath(parent)
                break
    # Also cover other sessions and calls with no transcript path. Candidates
    # use real paths, so resolve projects itself (added accounts share it).
    home = os.path.expanduser("~")
    yield os.path.realpath(os.path.join(home, ".claude.json"))
    for account in accounts:
        yield os.path.realpath(os.path.join(account, "projects"))
    yield os.path.realpath(os.environ.get("CODEX_COORDINATION_ROOT") or os.path.join(home, ".richos-coordination"))


def command_tokens(command):
    """The command's words: split on whitespace and ; && || | > >> ( ), quotes stripped,
    --flag=value split on '='. Bare flags are not paths."""
    if not isinstance(command, str):
        return []
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|<>()")
        lexer.whitespace_split = True
        lexer.commenters = ""
        words = list(lexer)
    except ValueError:
        # An apostrophe in a heredoc body must not break the quoted paths
        # on the redirection line (Application Support contains a space).
        if "\n" in command:
            return [word for line in command.splitlines() for word in command_tokens(line)]
        words = re.split(r"[\s;&|<>()]+", command)
    out = []
    for word in words:
        word = word.strip("'\"")
        if not word or set(word) <= set(";&|<>()"):
            continue
        if word.startswith("-"):
            if "=" not in word:
                continue
            word = word.split("=", 1)[1]
        out.append(word)
    return out


def candidates(cwd, command, excluded, allowed=()):
    """The call's candidate set (§4.1 (c)): the working directories (the callback's cwd and
    every word that is an existing directory) and the explicit files (every word that is an
    existing regular file)."""
    dirs, files = set(), set()
    start = _absolute(cwd, None)
    if start and os.path.isdir(start):
        dirs.add(os.path.realpath(start))
    for word in command_tokens(command):
        path = _absolute(word, cwd)
        if not path:
            continue
        try:
            st = os.lstat(path)
        except (OSError, ValueError):
            continue
        if stat.S_ISDIR(st.st_mode):
            dirs.add(os.path.realpath(path))
        elif stat.S_ISREG(st.st_mode):
            files.add(os.path.realpath(path))
    return ({d for d in dirs if not _excluded(d, excluded, allowed)},
            {f for f in files if not _excluded(f, excluded, allowed)})


def _command_paths(cwd, command):
    yield _absolute(cwd, None)
    cd = False
    for word in command_tokens(command):
        path = _absolute(word, cwd)
        if cd:
            cwd = path
            cd = False
            yield path
            continue
        if word == "cd":
            cd = True
            continue
        yield path


def _stamp(st):
    seconds, nanos = divmod(st.st_mtime_ns, 1_000_000_000)
    return f"{st.st_ino}:{seconds}:{nanos}:{st.st_size}"


def _is_upload(path, stamp):
    # AttachmentDesk marks the staged copy before renaming it. Copies and
    # edits no longer match, even if the extended attribute survives.
    if sys.platform == "darwin":
        # macOS Python lacks os.getxattr. Read a bounded stamp with
        # XATTR_NOFOLLOW (1), without spawning a process in the hook.
        import ctypes
        buf = ctypes.create_string_buffer(128)
        get = ctypes.CDLL(None).getxattr
        get.restype = ctypes.c_ssize_t
        size = get(os.fsencode(path), b"user.com.richos.upload", buf, ctypes.c_size_t(len(buf)), 0, 1)
        return size == len(stamp) and buf.raw[:size] == stamp.encode()
    try:
        return os.getxattr(path, "user.com.richos.upload", follow_symlinks=False) == stamp.encode()
    except (AttributeError, OSError):
        return False


def _snapshot(folder):
    """One level, regular files only. An incomplete baseline is unusable."""
    if os.path.realpath(folder) != folder:
        return None
    result = {}
    try:
        with os.scandir(folder) as entries:
            for i, entry in enumerate(entries):
                if i >= DIRECTORY_ENTRY_CAP:
                    return None
                if entry.name.startswith(".") or entry.name in NEVER_INSIDE:
                    continue
                st = entry.stat(follow_symlinks=False)
                if stat.S_ISREG(st.st_mode):
                    result[entry.name] = _stamp(st)
    except OSError:
        return None
    return result


def _attachment_snapshots(cwd, command, roots, private):
    """A converter may pick its own output name beside a named input."""
    if not roots:
        return {}
    folders = set()
    for path in _command_paths(cwd, command):
        if not path or not any(_under(path, root) for root in roots):
            continue
        folder = path if os.path.isdir(path) else os.path.dirname(path)
        real = os.path.realpath(folder)
        if any(_under(real, root) for root in roots) and not _excluded(real, private):
            folders.add(real)
    return {d: files for d in folders if (files := _snapshot(d)) is not None}


def _named_user_files(cwd, command, accounts, attachments, private):
    """Also keep explicit paths for account files and for folders over the cap."""
    found = {}
    for path in _command_paths(cwd, command):
        if not path or not _user_path(path, accounts, attachments) or _excluded(path, private):
            continue
        try:
            st = os.lstat(path)
        except OSError:
            continue
        real = os.path.realpath(path)
        if stat.S_ISREG(st.st_mode) and _user_path(real, accounts, attachments) and not _excluded(real, private):
            found[real] = _stamp(st)
    return found


def scan(dirs, files, start_ns, excluded, allowed=(), named=None, snapshots=None):
    """Every regular file (lstat, no follow) among the explicit files and one level inside
    each directory whose mtime is at or after the start. A directory over the entry cap is
    not listed; dot-entries are skipped; names and lstat only, never contents.

    The start is floored to its whole second: a file system that stamps whole seconds would
    otherwise put a file written in the same second as the start before it. The cost is a
    file changed earlier in that same second, inside the declared false-positive class."""
    floor = start_ns - start_ns % 1_000_000_000
    found = {}

    def consider(path):
        try:
            st = os.lstat(path)
        except OSError:
            return
        if stat.S_ISREG(st.st_mode) and st.st_mtime_ns >= floor and not _excluded(path, excluded, allowed):
            found[path] = st.st_mtime_ns

    # Compare with the same pre-command baseline at PostToolUse and Stop.
    # A read of an unchanged input, however recent, is never a write here.
    comparisons = dict(named or {})
    for folder, before in (snapshots or {}).items():
        for name, stamp in (_snapshot(folder) or {}).items():
            if before.get(name) != stamp:
                comparisons[os.path.join(folder, name)] = before.get(name)
    # Older actor ledgers have an integer mtime rather than a stamp.
    for path, previous in comparisons.items():
        if os.path.realpath(path) != path:
            continue
        try:
            st = os.lstat(path)
        except OSError:
            continue
        stamp = _stamp(st)
        if stat.S_ISREG(st.st_mode) and previous not in (stamp, st.st_mtime_ns) and not _is_upload(path, stamp):
            found[path] = st.st_mtime_ns
    for path in files:
        consider(path)
    for folder in dirs:
        try:
            entries = list(os.scandir(folder))
        except OSError:
            continue
        if len(entries) > DIRECTORY_ENTRY_CAP:
            continue
        for entry in entries:
            if not entry.name.startswith("."):
                consider(os.path.join(folder, entry.name))
    return found


def _write_row(payload, path, source, tool_use_id=None, mtime_ns=None):
    row = {"schema": 1, "session_id": payload["session_id"], "agent_id": payload.get("agent_id") or None,
           "tool_use_id": tool_use_id, "path": path, "at": now_ms(), "source": source}
    if mtime_ns is not None:
        row["mtime_ns"] = mtime_ns
    return row


def _read_json(path):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        return None
    with os.fdopen(fd) as stream:
        try:
            return json.load(stream)
        except ValueError:
            return None


def _write_json(path, value):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w") as stream:
        json.dump(value, stream)


def _actor_file(commands, agent_id):
    """The turn-end ledger of one actor: the lead, or one worker."""
    if agent_id:
        return commands / f"turn-agent-{agent_id}.json" if SAFE_NAME.fullmatch(agent_id) else None
    return commands / "turn-lead.json"


def witness_writes(payload, folder, excluded, allowed=(), accounts=(), private=(), attachments=()):
    """The rows witnesses (b) and (c) owe this callback, and the bookkeeping (c) needs.
    Runs under the evidence folder's lock, after the callback itself is kept."""
    event = payload.get("hook_event_name")
    tool = payload.get("tool_name")
    tool_use_id = payload.get("tool_use_id")
    agent_id = payload.get("agent_id") or None
    commands = folder / "commands"
    rows = []
    if event == "PostToolUse" and tool in WRITE_TOOLS:
        ti = payload.get("tool_input") or {}
        raw = ti.get("file_path") or ti.get("notebook_path") or ti.get("path")
        path = _absolute(raw, payload.get("cwd"))
        # No exclusion here. The data-directory and .git rules are the command witness's (c):
        # (b) records the path the tool itself names, and a back-end worker's target worktree
        # lives under the app's data directory (engine-state/target-worktrees), so excluding it
        # dropped every back-end worker's write (seen on the test VM, 2026-10-05).
        if path:
            rows.append(_write_row(payload, path, "hook", tool_use_id=tool_use_id))
    elif tool == "Bash" and isinstance(tool_use_id, str) and SAFE_NAME.fullmatch(tool_use_id):
        start = commands / f"{tool_use_id}.json"
        command = (payload.get("tool_input") or {}).get("command")
        cwd = payload.get("cwd")
        if event == "PreToolUse":
            # Taken BEFORE the command runs, which is what makes "mtime >= start" a write.
            commands.mkdir(mode=0o700, exist_ok=True)
            _write_json(start, {"at_ns": time.time_ns(), "cwd": cwd, "agent_id": agent_id,
                                "snapshots": _attachment_snapshots(cwd, command, attachments, private),
                                "named": _named_user_files(cwd, command, accounts, attachments, private)})
        elif event in ("PostToolUse", "PostToolUseFailure"):
            began = _read_json(start)
            if isinstance(began, dict) and isinstance(began.get("at_ns"), int):
                cwd = began.get("cwd") or cwd
                dirs, files = candidates(cwd, command, excluded, allowed)
                before = began.get("named", {})
                named = {p: before.get(p) for p in _named_user_files(cwd, command, accounts, attachments, private)}
                snapshots = began.get("snapshots", {})
                for path, mtime in sorted(scan(dirs, files, began["at_ns"], excluded, allowed, named, snapshots).items()):
                    rows.append(_write_row(payload, path, "command", tool_use_id=tool_use_id, mtime_ns=mtime))
                # Kept for this actor's turn-end pass: its directories, and its earliest start.
                ledger = _actor_file(commands, agent_id)
                if ledger is not None:
                    held = _read_json(ledger) or {}
                    _write_json(ledger, {
                        "at_ns": min(held.get("at_ns", began["at_ns"]), began["at_ns"]),
                        "dirs": sorted(set(held.get("dirs", [])) | dirs),
                        "files": sorted(set(held.get("files", [])) | files),
                        "snapshots": {**snapshots, **held.get("snapshots", {})},
                        "named": {**named, **held.get("named", {})},  # earliest observation wins
                    })
            try:
                os.unlink(start)
            except FileNotFoundError:
                pass
    elif event in ("Stop", "SubagentStop"):
        # Stop is the lead's turn end, SubagentStop a worker's run end.
        ledger = _actor_file(commands, agent_id if event == "SubagentStop" else None)
        held = _read_json(ledger) if ledger is not None else None
        if isinstance(held, dict) and isinstance(held.get("at_ns"), int):
            dirs = {d for d in held.get("dirs", []) if isinstance(d, str)}
            files = {f for f in held.get("files", []) if isinstance(f, str)}
            named = held.get("named", {})
            for path, mtime in sorted(scan(dirs, files, held["at_ns"], excluded, allowed, named, held.get("snapshots")).items()):
                rows.append(_write_row(payload, path, "command", mtime_ns=mtime))
            os.unlink(ledger)
    return rows


@contextlib.contextmanager
def _session_folder(state_root, session):
    """`<state_root>/<session>`, created and held under its `.lock` for the duration: the one
    lock every writer of a session's evidence takes (the hook's `capture`, and the land
    witness's `append_land_rows`)."""
    if not isinstance(session, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", session):
        raise ValueError("Invalid native session identity")
    root = Path(state_root)
    if not root.is_absolute():
        raise ValueError("Evidence root must be explicit and absolute")
    folder = root / session
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    if folder.is_symlink():
        raise ValueError("Session evidence directory cannot be a symlink")
    lock_fd = os.open(folder / ".lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock_fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield folder


COMMIT = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})")


def append_land_marker(state_root, session_id, repo, branch, before, after, reviewed):
    """One marker in the same session evidence as file writes, even for a land with no files."""
    if not all(isinstance(oid, str) and COMMIT.fullmatch(oid) for oid in (before, after, reviewed)):
        raise ValueError("A land marker needs three Git object IDs")
    root = Path(repo).resolve(strict=True)
    identity = root.stat()
    administrative = (root / ".git").lstat()
    marker = {"before": before, "reviewed": reviewed, "branch": branch,
              "device": identity.st_dev, "inode": identity.st_ino,
              "gitDevice": administrative.st_dev, "gitInode": administrative.st_ino}
    with _session_folder(state_root, session_id) as folder:
        append(folder / WRITES_FILE, {"schema": 1, "session_id": session_id,
               "path": str(root), "commit": after, "at": now_ms(), "source": "land-marker",
               "land_marker": marker})


def _land_row_key(row):
    return row.get("path"), row.get("from"), row.get("commit")


def append_land_rows(state_root, session_id, rows):
    """Witness (d), the land (Output side panel PRD §4.1 (d), slice S2b): one row per file a
    land wrote into the connected repository, appended to the back-end session's own
    `writes.jsonl` under the folder lock `capture` takes, so the app joins it to the thread by
    the same session as every other row of that job.

    `rows` are `{path, from, commit, worker: {name, agent_id}}`: `path` is the landed copy,
    `from` the worker's worktree copy it retires, `commit` the commit the ref moved to. Paths
    only, like every other row. A row that is not that shape refuses the whole call before
    anything is written. Retrying a partially written land adds only its missing rows."""
    out = []
    for row in rows:
        worker = row.get("worker") if isinstance(row, dict) else None
        if not (isinstance(worker, dict) and isinstance(worker.get("name"), str) and worker["name"]
                and all(isinstance(row.get(k), str) and os.path.isabs(row[k]) and "\0" not in row[k]
                        for k in ("path", "from"))
                and isinstance(row.get("commit"), str) and COMMIT.fullmatch(row["commit"])):
            raise ValueError("a land row needs absolute path and from, a commit and the worker's name")
        out.append({"schema": 1, "session_id": session_id, "agent_id": None, "tool_use_id": None,
                    "path": row["path"], "from": row["from"], "commit": row["commit"],
                    "worker": {"name": worker["name"], "agent_id": worker.get("agent_id") or None},
                    "at": now_ms(), "source": "land"})
    if not out:
        return 0
    missing = {_land_row_key(row): row for row in out}
    with _session_folder(state_root, session_id) as folder:
        journal = folder / WRITES_FILE
        fd = os.open(journal, os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "a+b") as stream:
            stream.seek(0)
            line = b""
            for line in stream:
                try:
                    prior = json.loads(line)
                except ValueError:
                    continue
                if isinstance(prior, dict) and prior.get("source") == "land":
                    key = _land_row_key(prior)
                    if all(isinstance(value, str) for value in key):
                        missing.pop(key, None)
            if line and not line.endswith(b"\n"):
                # Keep any torn last record apart from the next valid append.
                stream.write(b"\n")
                stream.flush()
                os.fsync(stream.fileno())
        for row in missing.values():
            append(journal, row)
    return len(missing)


def capture(payload, state_root, app_data=None, worktrees=None):
    session = payload.get("session_id", "")
    with _session_folder(state_root, session) as folder:
        root = folder.parent
        append(folder / "callbacks.jsonl", {"schema": 1, "callback": payload})
        # Workers build in target-worktrees. Attachment folders and Claude
        # configuration need a pre-command comparison instead of an mtime floor.
        data = os.path.realpath(app_data) if app_data else None
        excluded = [os.path.realpath(root)] + ([data] if data else [])
        allowed = [os.path.realpath(worktrees)] if worktrees else []
        accounts, private, attachments = [], [], []
        try:
            if payload.get("tool_name") == "Bash" or payload.get("hook_event_name") in ("Stop", "SubagentStop"):
                homes = (os.path.expanduser("~/.claude"), os.environ.get("CLAUDE_CONFIG_DIR"),
                         os.environ.get("RICHOS_CLAUDE_HOME"))
                accounts = {p for p in homes if p and os.path.isabs(p)}
                resolved = {os.path.realpath(p) for p in accounts}
                private = list(_private_command_roots(payload, resolved))
                accounts |= resolved
                if data:
                    attachments = [os.path.join(p, "attachments") for p in {data, os.fspath(app_data)}]
                    excluded.extend(attachments)
                excluded.extend(private)
                excluded.extend(accounts)
            for row in witness_writes(payload, folder, excluded, allowed, accounts, private, attachments):
                append(folder / WRITES_FILE, row)
        except (OSError, ValueError, TypeError) as error:
            print(f"RichOS output witness skipped this callback: {error}", file=sys.stderr)
    return payload


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-root", required=True)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    try:
        payload = capture(json.load(sys.stdin), args.state_root)
        command = args.command
        if command[:1] == ["--"]:
            command = command[1:]
        if command:
            return subprocess.run(command, input=json.dumps(payload), text=True).returncode
        print(json.dumps(payload))
        return 0
    except (OSError, ValueError) as error:
        print(f"RichOS guard evidence unavailable: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
