# SPDX-License-Identifier: AGPL-3.0-only
"""Explicit app scope over the vendor-neutral ECS store. No cwd inference."""
from contextlib import closing
from dataclasses import asdict
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3

from ecs_core import (CEO_SEAT_PREFIX, EventStore, PERSON_ID, ScopeError, ValidationError,
                      ECSError, canonical_json, ceo_seat, is_ceo_row)
from ecs_inspect import inspect_records
from publication import API, ASSETS, later, publication_fact, read as read_publication, served_version, version_key

PROTOCOL_VERSION = 1
BINDING_FIELDS = ("entity_id", "thread_id", "session_id", "turn_id", "audience", "revision")
# THE WORK SEAT. ecs_active_context is a CURSOR keyed by person_id, not a store: it
# answers "which entity, thread, session and turn is this principal in right now",
# while the records themselves are keyed by entity and thread. The conversation
# rewrites that one row at the start of every turn, so a background assignment
# holding a binding frozen minutes ago is stale the moment the CEO speaks. It gets
# its own row instead -- one per assignment, never one per lease, because the table
# is person_id PRIMARY KEY and a second assignment on one seat upserts the first
# one's cursor out from under it. The seat is explicit or absent; absent is the
# CEO's own cursor and every call shape that predates seats is untouched.
#
# HIS OWN SEATS, ONE PER CONVERSATION THREAD, for the same reason and in the same
# table: he can run several conversation threads at once, each holding its own
# front desk, and N front desks on the one ceo-default row is the collision above
# with the CEO on both sides of it -- thread B's bind upserts thread A's cursor,
# and A's next checkpoint raises "stale app binding", which
# with_fresh_active_fence never retries (ecs_core.py:171-220: a ScopeError "is not
# a race"), so the turn dead-letters. A thread's seat is DERIVED from the thread
# (ceo_seat -> "ceo-thread:<thread_id>"), so the two halves below never ask
# whether a person equals the PERSON_ID literal: they ask is_ceo_row, which
# re-derives the seat from the row's own thread and requires the ceo audience. A
# work seat named after an assignment answers no, whatever audience it asks for.
CONVERSATION_ONLY = ("checkpoint", "receipt", "brief", "link-reply")
# Enumerating and releasing seats is the HOST's reconciliation, never a background
# lease's: a lease that could release seats could release another lease's.
HOST_ONLY = ("seats", "release-seat")


# THE OPERATOR'S COMPLETION (richos-hq operator back-end spec r1 (c), r3 (c)). His own
# team, run behind the app, reports through `richos_operator.report`; the host then
# closes the assignment's obligation through `operator-complete`, and nothing else
# can. The evidence is re-verified HERE, never taken from the report:
#   git:<absolute repo>:<branch>:<full sha>   the commit is in refs/heads/<branch>
#   answer:<sha256>                           the digest of `answer_text`, sent with it
# The status is `completed`, or the store's withdrawn status for a failed assignment,
# which only an answer can close: a land never closes a failure.
OPERATOR_ACTOR = "richos-operator-v1"
OPERATOR_WITHDRAWN = "cancelled"  # dialect-exempt: the store's own terminal status value (ecs_core.py)
OPERATOR_OPEN = ("candidate", "accepted", "active", "blocked", "pending")
_OPERATOR_GIT = re.compile(r"^git:(/[^:\n]+):([A-Za-z0-9._/][A-Za-z0-9._/-]{0,199}):([0-9a-f]{40}|[0-9a-f]{64})$")
_OPERATOR_ANSWER = re.compile(r"^answer:([0-9a-f]{64})$")
_OPERATOR_ANSWER_LIMIT = 262144


def _operator_git_verified(repo, branch, commit):
    import subprocess

    if ".." in branch.split("/") or branch.endswith((".lock", "/")) or "//" in branch:
        raise ValidationError(f"the land in {repo} could not be confirmed: {branch!r} is not a branch name")
    env = {**os.environ, "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"}
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"):
        env.pop(name, None)
    try:
        result = subprocess.run(["git", "-C", repo, "-c", "core.hooksPath=/dev/null", "merge-base",
                                 "--is-ancestor", commit, "refs/heads/" + branch],
                                capture_output=True, text=True, timeout=30, env=env)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ValidationError(f"the land in {repo} could not be confirmed: git could not run ({error})")
    if result.returncode != 0:
        raise ValidationError(f"the land in {repo} could not be confirmed: {commit[:12]} is not in {branch}")


def operator_evidence(request):
    """The sorted evidence list, every item verified, or a ValidationError."""
    items = request.get("evidence")
    if (not isinstance(items, list) or not 1 <= len(items) <= 20
            or any(not isinstance(e, str) or len(e) > 1024 for e in items) or len(set(items)) != len(items)):
        raise ValidationError("operator completion needs one to twenty distinct evidence strings")
    answers = 0
    for item in items:
        land = _OPERATOR_GIT.match(item)
        if land:
            repo, branch, commit = land.groups()
            if not Path(repo).is_dir():
                raise ValidationError(f"the land in {repo} could not be confirmed: no such repository")
            _operator_git_verified(repo, branch, commit)
            continue
        answer = _OPERATOR_ANSWER.match(item)
        if answer:
            answers += 1
            text = request.get("answer_text")
            if (not isinstance(text, str) or len(text.encode("utf-8")) > _OPERATOR_ANSWER_LIMIT
                    or hashlib.sha256(text.encode("utf-8")).hexdigest() != answer.group(1)):
                raise ValidationError("answer evidence must be the SHA-256 of the answer_text sent with it")
            continue
        raise ValidationError("operator evidence is git:<absolute repo>:<branch>:<full sha> or "
                              "answer:<sha256>, and nothing else")
    if answers > 1:
        raise ValidationError("operator completion carries at most one answer")
    return sorted(items)


def operator_complete(store, request, context):
    if not is_ceo_row(context):
        raise ScopeError("operator completion belongs to the conversation's own seat")
    obligation = required(request, "obligation_id")
    status = request.get("status", "completed")
    if status not in ("completed", OPERATOR_WITHDRAWN):
        raise ValidationError("operator completion closes an obligation as completed or withdrawn, nothing else")
    evidence = operator_evidence(request)
    if status == OPERATOR_WITHDRAWN and any(item.startswith("git:") for item in evidence):
        raise ValidationError("a land cannot close a failed assignment; send the failure's answer instead")
    identity = hashlib.sha256(canonical_json([obligation, status, evidence]).encode("utf-8")).hexdigest()
    payload = {"item_id": obligation, "status": status, "evidence_ref": "operator:" + ";".join(evidence)}
    key = "app-operator-complete:" + identity
    existing = store.existing_event(key)
    if existing:
        if (existing["entity_id"] != context["entity_id"] or existing["thread_id"] != context["thread_id"]
                or json.loads(existing["payload_json"]) != payload):
            raise ScopeError("operator completion receipt does not match its original scope or evidence")
        duplicate = True
    else:
        item = inspect_records(store, person_id=context["person_id"], item_id=obligation)["item"]
        if item["status"] not in OPERATOR_OPEN:
            raise ValidationError(f"only an open assignment can be closed; {obligation} is {item['status']}")
        store.append("continuity.item_closed", entity_id=context["entity_id"], thread_id=context["thread_id"],
                     session_id=context["session_id"], active_context_revision=context["revision"],
                     person_id=context["person_id"], actor_kind="authority_adapter", actor_id=OPERATOR_ACTOR,
                     source_ref=required(request, "source_ref"), idempotency_key=key,
                     expected_revision=item["revision"], payload=payload)
        duplicate = False
    return {"obligation_closed": True, "obligation_id": obligation, "status": status,
            "evidence_ref": payload["evidence_ref"], "duplicate": duplicate}


# THE APP'S OWN ANSWER CLOSE (richos-hq docs/verification/2026-09-27-background-command-
# finish, "Not done"). An assignment the back end handled ITSELF -- a command he asked
# for, or the reason it could not begin -- has no worker, so `complete` (which needs
# one, mega-lander/app.py) can never close it, and the back end used to tell him so.
# The host closes it here, on the digest of the answer he was given, from the
# conversation's own seat. Two refusals keep a code change on `complete`: the host
# calls this only when the assignment's receipts hold no helper, and this verb
# refuses any assignment whose work seat has a work unit recorded on it.
APP_ANSWER_ACTOR = "richos-app-v1"
WORK_SEAT_PREFIX = "work-seat:"  # the app's contract spelling (richos-core assignment.rs)


def answer_complete(store, request, context):
    if not (is_ceo_row(context) or (context["audience"] == "rich"
            and context["person_id"] == "stu-thread:" + context["thread_id"])):
        raise ScopeError("closing an assignment on its answer belongs to an independent conversation agent")
    obligation = required(request, "obligation_id")
    text = request.get("answer_text")
    if (not isinstance(text, str) or not text.strip()
            or len(text.encode("utf-8")) > _OPERATOR_ANSWER_LIMIT):
        raise ValidationError("an answer close needs the nonempty, bounded answer it closes on")
    conn = store.connect()
    try:
        helpers = conn.execute("SELECT COUNT(*) FROM ecs_work_units WHERE entity_id=? AND person_id=?",
                               (context["entity_id"], WORK_SEAT_PREFIX + obligation)).fetchone()[0]
    finally:
        conn.close()
    if helpers:
        raise ValidationError("a helper worked on this assignment, so it closes through complete "
                              "with its workers, never on an answer")
    digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
    payload = {"item_id": obligation, "status": "completed", "evidence_ref": "answer:" + digest}
    key = "app-answer-complete:" + hashlib.sha256(canonical_json([obligation, digest]).encode("utf-8")).hexdigest()
    existing = store.existing_event(key)
    if existing:
        if (existing["entity_id"] != context["entity_id"] or existing["thread_id"] != context["thread_id"]
                or json.loads(existing["payload_json"]) != payload):
            raise ScopeError("answer completion receipt does not match its original scope or answer")
        duplicate = True
    else:
        item = inspect_records(store, person_id=context["person_id"], item_id=obligation)["item"]
        if item["status"] not in OPERATOR_OPEN:
            raise ValidationError(f"only an open assignment can be closed; {obligation} is {item['status']}")
        store.append("continuity.item_closed", entity_id=context["entity_id"], thread_id=context["thread_id"],
                     session_id=context["session_id"], active_context_revision=context["revision"],
                     person_id=context["person_id"], actor_kind="authority_adapter", actor_id=APP_ANSWER_ACTOR,
                     source_ref=required(request, "source_ref"), idempotency_key=key,
                     expected_revision=item["revision"], payload=payload)
        duplicate = False
    return {"obligation_closed": True, "obligation_id": obligation, "status": "completed",
            "evidence_ref": payload["evidence_ref"], "duplicate": duplicate}


def required(document, key):
    value = document.get(key)
    if not isinstance(value, str) or not value.strip() or len(value) > 1024:
        raise ValidationError(f"{key} must be a nonempty bounded string")
    return value


def binding_of(row):
    return {key: row[key] for key in BINDING_FIELDS}


def seat_of(request):
    """The caller's explicit seat, or None for the CEO's own cursor."""
    return None if request.get("seat") is None else required(request, "seat")


def fence(store, binding, seat=PERSON_ID):
    if not isinstance(binding, dict) or set(binding) != set(BINDING_FIELDS):
        raise ScopeError("an explicit app entity/thread/session/turn/audience/revision binding is required")
    current = store.current_context(seat)
    if current is None or binding_of(current) != binding:
        raise ScopeError("stale app binding; reconcile in its original scope before retrying")
    return current


def fenced(store, binding, seat):
    # An absent seat calls fence with the arguments it has always been called with,
    # so the conversation's path through this adapter is byte-identical to the one
    # that shipped before seats existed.
    return fence(store, binding) if seat is None else fence(store, binding, seat)


def bind(store, request, seat=None, *, previous=None):
    scope = request.get("scope", {})
    if set(scope) != set(BINDING_FIELDS) - {"revision"}:
        raise ScopeError("bind requires explicit entity, thread, session, turn and audience")
    for key in scope:
        required(scope, key)
    source = required(request, "source_ref")
    request_id = required(request, "request_id")
    expected = request.get("expected_revision")
    if expected is not None and (type(expected) is not int or expected < 1):
        raise ValidationError("expected_revision must be a positive integer or null for first use")
    # Refused HERE as well as in the reducer, and before a single event is
    # written: the bind below is split into four appends, and a seat rejected on
    # the fourth would leave the first three behind for no reason. The reducer
    # keeps the same rule for every other writer (ecs_core.py _on_thread_activated).
    if seat is not None and seat.startswith(CEO_SEAT_PREFIX) and (
            seat != ceo_seat(scope["thread_id"]) or scope["audience"] != "ceo"):
        raise ScopeError(
            "a CEO thread seat must be derived from the thread it binds and carry the ceo audience")
    entity, thread, session = (scope[k] for k in ("entity_id", "thread_id", "session_id"))
    # Stable app identities are metadata. They are not claims about repository
    # ownership. The app repository registry owns those mappings separately.
    owner = f"app-entity:{entity}"
    common = dict(entity_id=entity, thread_id=thread, session_id=session,
                  actor_kind="app", actor_id="richos-app-v1", source_ref=source)
    # THE BIND IS SPLIT, and it is a decision rather than a typo. entity.registered,
    # thread.created and session.observed are statements about things that EXIST --
    # this entity, this thread, this session -- and they are the same facts whoever
    # is looking, so they stay on the registry person. Only thread.activated says who
    # is where right now, which is what a seat is, so only it carries the seat.
    # Carrying the seat on all four raises "entity ... is already registered
    # differently" (ecs_core.py:726-737) before the second seat exists at all.
    same_session = previous is not None and all(previous[key] == scope[key] for key in
                                               ("entity_id", "thread_id", "session_id"))
    for suffix, event, payload in (
        ("entity", "entity.registered", {"display_name": entity, "canonical_root": owner,
                                         "git_common_dir": owner, "status": "active"}),
        ("thread", "thread.created", {"title": thread}),
        ("session", "session.observed", {"vendor": "richos-app", "status": "active"}),
        ("active", "thread.activated", {"audience": scope["audience"], "turn_id": scope["turn_id"]}),
    ):
        if same_session and suffix != "active":
            # The existing binding attests these registrations. This turn
            # changes only the seat's cursor, still fenced by its revision.
            continue
        store.append(event, **common, payload=payload,
                     person_id=PERSON_ID if suffix != "active" or seat is None else seat,
                     expected_revision=expected if suffix == "active" else None,
                     idempotency_key=f"app-bind:{request_id}:{suffix}")
    current = store.current_context() if seat is None else store.current_context(seat)
    if any(current[k] != value for k, value in scope.items()):
        raise ScopeError("binding was superseded; an old bind receipt cannot reactivate it")
    return {"binding": binding_of(current)}


def handover(store, request):
    """Inspect one authorized local scope while the app is stopped."""
    entity = required(request, "entity_id")
    thread = required(request, "thread_id")
    person = ceo_seat(thread)
    wal = store.db_path.with_name(store.db_path.name + "-wal")

    def fingerprint(path):
        try:
            meta = path.stat()
        except FileNotFoundError:
            return None
        return meta.st_dev, meta.st_ino, meta.st_size, meta.st_mtime_ns, meta.st_ctime_ns

    original = fingerprint(store.db_path), fingerprint(wal)
    if original[0] is None:
        raise ScopeError("app ECS store is unavailable")
    query = request.get("query", {})
    if not isinstance(query, dict) or set(query) - {"section", "offset", "limit", "sequence", "item_id", "query", "include_closed"}:
        raise ValidationError("unsupported inspection fields")

    def inspect(db, *, immutable):
        uri = db.as_uri() + "?mode=ro"
        if immutable:
            uri += "&immutable=1"
        with closing(sqlite3.connect(uri, uri=True, timeout=1)) as conn:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA query_only = ON")
            conn.execute("BEGIN")
            known = {int(file.name.split("_", 1)[0]): file.name
                     for file in store.migrations_dir.glob("[0-9][0-9][0-9]_*.sql")}
            if not known or dict(conn.execute("SELECT version, name FROM schema_migrations")) != known:
                raise ValidationError("installed ECS engine and app store schema differ")
            return inspect_records(store, person_id=person, connection=conn, scope=(entity, thread), **query)

    if original[1] and original[1][2]:
        # SQLite can write or create the WAL index even when the database is
        # opened mode=ro. Read a disposable snapshot after a crash left a WAL.
        import shutil
        import tempfile

        with tempfile.TemporaryDirectory(prefix="richos-ecs-handover-") as directory:
            copy = Path(directory) / store.db_path.name
            shutil.copyfile(store.db_path, copy)
            shutil.copyfile(wal, copy.with_name(wal.name))
            result = inspect(copy, immutable=False)
    else:
        result = inspect(store.db_path, immutable=True)
    if original != (fingerprint(store.db_path), fingerprint(wal)):
        raise ScopeError("app ECS changed during handover; stop the app and retry")
    return result

_RELEASE = re.compile(r"[1-9][0-9]*|v?(?:0|[1-9][0-9]*)[.](?:0|[1-9][0-9]*)[.](?:0|[1-9][0-9]*)-nightly[.][0-9]{8}[.][1-9][0-9]*")


def prepare_waiting_checkpoint(store, document, context, instruction, request_id, reply_owed):
    """Bind real waiting work to the original visible input and its scope."""
    prefix = f"ledger:{context['thread_id']}:{context['turn_id']}"
    if (not isinstance(instruction, dict) or instruction.get("ledger_ref") != prefix
            or not re.fullmatch(r"[0-9a-f]{64}", str(instruction.get("sha256", "")))):
        raise ScopeError("waiting work requires its original visible user order")
    values = document.get("statements")
    waits = document["wait_for"]
    launch = document.get("launch", False)
    if type(launch) is not bool:
        raise ValidationError("launch must be true or false")
    if (not isinstance(values, list) or len(values) != 1 or not isinstance(values[0], dict)
            or values[0].get("verb") not in {"commitment", "open_loop", "update"}
            or not isinstance(waits, list) or not 1 <= len(waits) <= 8):
        raise ValidationError("record one waiting obligation with one to eight conditions")
    fields = values[0].get("fields")
    if not isinstance(fields, dict) or not fields.get("id") or not fields.get("next"):
        raise ValidationError("a waiting obligation needs a stable ID and the next action")
    for wait in waits:
        if not isinstance(wait, dict):
            raise ValidationError("use a typed waiting condition")
        kind = wait.get("kind")
        if kind == "publication":
            if (set(wait) != {"kind", "channel", "match", "release"}
                    or wait["channel"] != "nightly" or wait["match"] not in {"exact", "later"}
                    or not isinstance(wait["release"], str)
                    or (not _RELEASE.fullmatch(wait["release"])
                        and (wait["release"], wait["match"]) != ("current", "later"))):
                raise ValidationError("a publication condition needs its channel, release and comparison")
        elif kind == "installation":
            if (set(wait) != {"kind", "release"} or not isinstance(wait["release"], str)
                    or (wait["release"] != "published" and not _RELEASE.fullmatch(wait["release"]))):
                raise ValidationError("an installation condition needs a named release or its paired publication")
        elif kind in {"assignment", "question"}:
            owner_thread = wait.get("thread_id", context["thread_id"])
            if (set(wait) - {"kind", "id", "thread_id"} or not isinstance(wait.get("id"), str)
                    or not 1 <= len(wait["id"]) <= 120
                    or not isinstance(owner_thread, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", owner_thread)):
                raise ValidationError("a work or decision condition needs the owner's record ID")
        else:
            raise ValidationError("unknown waiting condition")
    if any(w["kind"] == "installation" and w["release"] == "published" for w in waits):
        if sum(w["kind"] == "publication" for w in waits) != 1:
            raise ValidationError("an installation paired to a publication needs exactly one publication condition")
    fields = {**fields, "reply_owed": "0" if reply_owed is False else "1"}
    document = {**document, "statements": [{**values[0], "fields": fields}]}
    digest = hashlib.sha256(canonical_json(document).encode()).hexdigest()
    source = f"structured-checkpoint:{context['session_id']}:{context['turn_id']}:{request_id}"
    conn = store.connect()
    try:
        prior = conn.execute(
            "SELECT status, condition_json FROM ecs_continuity_items WHERE item_id=? AND entity_id=? AND thread_id=?",
            (fields["id"], context["entity_id"], context["thread_id"]),
        ).fetchone()
    finally:
        conn.close()
    condition = json.loads(prior["condition_json"]) if prior and prior["condition_json"] else {}
    if condition.get("source_ref") == source:
        if condition["request_sha256"] != digest:
            raise ValidationError("waiting checkpoint request ID reused with different content")
    else:
        if values[0]["verb"] == "update" and (not prior or prior["status"] != "pending" or condition):
            raise ValidationError("only a pending item can take up a confirmed waiting order")
        waits = [dict(wait) for wait in waits]
        baseline = None
        for wait in waits:
            if wait.get("release") == "current":
                baseline = baseline or served_version()
                wait["release"] = baseline
        condition = {
            "instruction": {"ledger_ref": prefix, "sha256": instruction["sha256"]},
            "all": waits,
            "armed_at": store.clock(),
            "request_sha256": digest,
            "source_ref": source,
            "launch": launch,
        }
    return {**{key: val for key, val in document.items() if key not in {"wait_for", "launch"}}, "statements": [{
        **values[0],
        "fields": {**fields, "status": "blocked", "condition_json": canonical_json(condition)},
    }]}


def wake_waiting(state_root):
    messages = Path(state_root) / "messages"
    if messages.is_dir():
        (messages / "reconcile-waiting.json").touch()


def _timestamp_ms(value):
    if not isinstance(value, str):
        return None
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    try:
        instant = datetime.fromisoformat(value)
        if instant.tzinfo is not None:
            return int(instant.timestamp() * 1000)
    except (ValueError, OverflowError, OSError):
        pass
    return None


def _first_qualifying_move(reference, served, history):
    """Find a lower bound on readiness in the rolling channel's contiguous history."""
    if not isinstance(history, list):
        return None
    oldest_ms = None
    previous_key = None
    for entry in history:
        commit = entry["commit"]
        title = commit["message"].partition("\n")[0]
        if not title.startswith("Publish v"):
            return None
        version = title.removeprefix("Publish v")
        if previous_key is None and version != served:
            continue  # A pointer move ahead of the manifest is not served yet.
        key = version_key(version)
        if previous_key is not None and key >= previous_key:
            return None
        if not later(version, reference):
            return oldest_ms
        moved_ms = _timestamp_ms(commit.get("committer", {}).get("date"))
        if moved_ms is None:
            return None
        oldest_ms = moved_ms if oldest_ms is None else min(oldest_ms, moved_ms)
        previous_key = key
    return None  # The bounded history did not reach a nonqualifying version.


def waiting_work(store, since_ms=None):
    """Read the conditions owned elsewhere without scanning turn history."""
    conn = store.connect()
    try:
        rows = [dict(row) for row in conn.execute(
            "SELECT item_id, entity_id, thread_id, title, next_action, condition_json FROM ecs_continuity_items "
            "WHERE condition_json IS NOT NULL AND status='blocked' AND thread_id IS NOT NULL "
            "AND coalesce(evidence_ref,'') NOT LIKE 'waiting-skipped:%'"
        )]
    finally:
        conn.close()
    if not rows:
        return {"items": []}
    channel_failed = False
    served = None
    facts = {}
    package_dates = {}
    history_url = f"{API}/commits?sha=nightly&per_page=100"
    history = None

    def fetch_publication(url):
        nonlocal history
        if url == history_url:
            if history is None:
                history = []  # A failed read is shared by this reconciliation.
                history = read_publication(url) or []
            return history
        result = read_publication(url)
        if url.startswith(f"{ASSETS}/") and isinstance(result, dict):
            version = result.get("version")
            if isinstance(version, str):
                package_dates[version] = _timestamp_ms(result.get("pub_date"))
        return result

    def later_ready_not_before(reference, publication):
        earliest_ms = None
        if not reference.isdecimal():
            baseline, current = version_key(reference), version_key(publication)
            if baseline[:-1] == current[:-1] and current[-1] == baseline[-1] + 1:
                # No version lies between the baseline and this manifest. Its package
                # date is sufficient when it already proves the work became ready this run.
                earliest_ms = package_dates.get(publication)
                if earliest_ms is not None and (since_ms is None or earliest_ms > since_ms):
                    return earliest_ms
        try:
            moved_ms = _first_qualifying_move(reference, publication, fetch_publication(history_url))
        except (OSError, AttributeError, ValueError, TypeError, KeyError):
            return earliest_ms
        if moved_ms is not None:
            return max(earliest_ms or 0, moved_ms)
        return earliest_ms

    for row in rows:
        condition = json.loads(row.pop("condition_json"))
        row["instruction"] = condition["instruction"]
        row["launch"] = condition.get("launch", False)
        row["armed_at_ms"] = _timestamp_ms(condition.get("armed_at"))
        observations = []
        for wait in condition["all"]:
            if wait["kind"] != "publication":
                observations.append({"condition": wait, "state": "waiting"})
                continue
            key = (wait["match"], wait["release"])
            if key not in facts:
                try:
                    if channel_failed:
                        raise ValueError("channel unavailable")
                    served = served or served_version(fetch_publication)
                    fact = publication_fact(wait, served, fetch_publication)
                    if fact["state"] == "ready":
                        if wait["match"] == "exact":
                            ready_at = package_dates.get(fact["publication"])
                        else:
                            ready_at = later_ready_not_before(wait["release"], fact["publication"])
                        if ready_at is not None:
                            fact["ready_not_before_ms"] = ready_at
                    facts[key] = fact
                except (OSError, ValueError, TypeError, KeyError):
                    channel_failed = served is None
                    facts[key] = {"state": "waiting", "reason": "The publication source is unavailable."}
            observations.append({"condition": wait, **facts[key]})
        row["conditions"] = observations
        publication = next((o.get("publication") for o in observations
                            if o["condition"]["kind"] == "publication" and o["state"] == "ready"), None)
        for observation in observations:
            wait = observation["condition"]
            if wait["kind"] == "installation" and wait["release"] == "published":
                observation["condition"] = {**wait, "release": publication}
    return {"items": rows}


def pending_replies(store, entity=None, thread=None, turn=None):
    sql = ("SELECT item_id, entity_id, thread_id, reply_turn FROM ecs_continuity_items "
           "WHERE reply_owed=1 AND reply_turn IS NOT NULL")
    params = ()
    if entity is not None:
        sql += " AND entity_id=? AND thread_id=? AND reply_turn=?"
        params = (entity, thread, turn)
    conn = store.connect()
    try:
        return [dict(row) for row in conn.execute(sql, params)]
    finally:
        conn.close()


def update_obligation(store, context, item, key, *, closing=False, **fields):
    event = "continuity.item_closed" if closing else "continuity.item_updated"
    store.append(event, entity_id=context["entity_id"],
                 thread_id=context["thread_id"], session_id=context["session_id"],
                 person_id=context["person_id"], active_context_revision=context["revision"],
                 actor_kind="app", actor_id="richos-app-v1", source_ref=item["source_ref"],
                 expected_revision=item["revision"],
                 idempotency_key="reply:" + hashlib.sha256(key.encode()).hexdigest(),
                 payload={"item_id": item["item_id"], **fields})


def has_verified_skip(item):
    return (item["condition_json"] and item["status"] == "blocked"
            and (item["evidence_ref"] or "").startswith("waiting-skipped:"))


def awaits_owner(store, item):
    if item["status"] not in OPERATOR_OPEN:
        return False
    if has_verified_skip(item):
        return False
    if item["condition_json"]:
        if item["status"] == "blocked" or json.loads(item["condition_json"]).get("launch") is True:
            return True
    # A progress update changes the projection's source. The opening event
    # remains the evidence that the work owner must settle this obligation.
    suffix = ":assignment-obligation:" + item["item_id"]
    conn = store.connect()
    try:
        return conn.execute(
            "SELECT 1 FROM ecs_events WHERE entity_id=? AND thread_id=? AND event_type='continuity.item_opened' "
            "AND source_ref LIKE 'structured-checkpoint:%' AND substr(source_ref, -?)=? "
            "AND json_extract(payload_json, '$.item_id')=? LIMIT 1",
            (item["entity_id"], item["thread_id"], len(suffix), suffix, item["item_id"]),
        ).fetchone() is not None
    finally:
        conn.close()


def completed_answer(item):
    # Only answer-complete has this evidence. Worker deliverables, withdrawn jobs
    # and waiting notices still require a visible reply.
    return (item["status"] == "completed" and _OPERATOR_ANSWER.fullmatch(item["evidence_ref"] or "")
            and item["source_ref"].startswith(f"ledger:{item['thread_id']}:"))


def answer_delivered(store, request):
    entity, thread, turn = (required(request, field) for field in ("entity_id", "thread_id", "turn_id"))
    digest = required(request, "reply_sha256")
    if not re.fullmatch("[0-9a-f]{64}", digest):
        raise ValidationError("the delivered reply needs its ledger digest")
    seat = ceo_seat(thread)
    context = store.current_context(seat)
    if context is None or not is_ceo_row(context) or context["entity_id"] != entity:
        raise ScopeError("cannot record delivery outside its conversation")
    ref = f"ledger:{thread}:{turn}"
    prior = request.get("already_given")
    pending = pending_replies(store, entity, thread, ref)
    delivered = 0
    for link in pending:
        item = inspect_records(store, person_id=seat, item_id=link["item_id"])["item"]
        if item["reply_owed"] and item["reply_turn"] == ref and not awaits_owner(store, item):
            evidence = ref
            if prior is not None:
                if not completed_answer(item) or prior != {"item_id": item["item_id"], "source_ref": item["source_ref"]}:
                    continue
                evidence = item["source_ref"]
            key = f"delivered:{ref}:{link['item_id']}"
            fields = {"reply_owed": 0, "reply_evidence": f"{evidence}#{digest}"}
            if item["status"] in OPERATOR_OPEN and not has_verified_skip(item):
                update_obligation(store, context, item, key, closing=True, status="completed",
                             evidence_ref=fields["reply_evidence"], **fields)
            else:
                update_obligation(store, context, item, key, **fields)
            delivered += 1
    return {"delivered": delivered}


def waiting_noticed(store, request):
    entity, thread, item_id = (required(request, field) for field in ("entity_id", "thread_id", "item_id"))
    seat = ceo_seat(thread)
    context = store.current_context(seat)
    if context is None or not is_ceo_row(context) or context["entity_id"] != entity:
        raise ScopeError("the waiting notice must keep its own conversation")
    item = inspect_records(store, person_id=seat, item_id=item_id)["item"]
    if item["thread_id"] != thread or not item["condition_json"]:
        raise ScopeError("the waiting notice must refer to a scoped condition")
    state = required(request, "state")
    if state not in {"ready", "skipped"}:
        raise ValidationError("unknown waiting notice state")
    evidence = required(request, "evidence")
    if len(evidence) > 1024:
        raise ValidationError("waiting notice evidence is too long")
    fields = {"evidence_ref": f"waiting-{state}:{evidence}"}
    if item["status"] != "blocked" or has_verified_skip(item):
        return {"changed": False, "deliver": item["status"] in {"active", "blocked"}
                and item["evidence_ref"] == fields["evidence_ref"]}
    if state == "ready":
        fields["status"] = "active"
    update_obligation(store, context, item, f"waiting:{entity}:{thread}:{item_id}:{state}", **fields)
    return {"changed": True, "deliver": True}


def execute(state_root, request, *, store=None):
    if not isinstance(request, dict) or type(request.get("protocol")) is not int or request.get("protocol") != PROTOCOL_VERSION:
        raise ValidationError("unsupported ECS app protocol")
    command = required(request, "command")
    root = Path(state_root)
    if not root.is_absolute():
        raise ValidationError("ECS app state root must be explicit and absolute")
    if command == "hello":
        migrations = Path(__file__).resolve().parents[1] / "migrations"
        identity = hashlib.sha256()
        for file in sorted(migrations.glob("*.sql")):
            identity.update(file.name.encode())
            identity.update(file.read_bytes())
        # A positive capability answer, so the app never has to infer per-thread
        # support from a bind that would succeed on an older engine and then be
        # refused at the first checkpoint ("belong to the conversation's own seat").
        return {"protocol": PROTOCOL_VERSION, "event_schema": 1,
                "migration_digest": identity.hexdigest(), "state_root": str(root),
                "ceo_thread_seats": True, "ceo_seat_prefix": CEO_SEAT_PREFIX,
                "live_brief_revision": True,
                "commands": ["current", "bind", "prepare-turn", "checkpoint", "receipt", "brief", "inspect", "observe", "verified-work", "observation-receipt", "import-preview", "import-apply", "sync-loro-receipts", "complete-obligation", "operator-complete", "seats", "release-seat", "answer-complete", "waiting-work", "waiting-noticed", "pending-replies", "answer-delivered", "handover"]}
    if command == "prepare-turn":
        # The front desk's existing four requests, in one Python invocation. Keep
        # their handlers, revision fences, order and receipt-error behavior.
        scope = request.get("scope")
        if not isinstance(scope, dict) or scope.get("audience") != "ceo":
            raise ScopeError("turn preparation belongs to the conversation's own seat")
        budget = request.get("budget_chars", 6000)
        if type(budget) is not int or not 900 <= budget <= 24000:
            raise ValidationError("brief budget must be between 900 and 24000 characters")
        store = EventStore(root)
        seat = seat_of(request)
        if seat is not None and seat != ceo_seat(required(scope, "thread_id")):
            raise ScopeError("turn preparation belongs to the conversation's own seat")
        active = store.current_context(seat or PERSON_ID)
        current = binding_of(active) if active is not None else None
        if current is not None and all(current.get(k) == v for k, v in scope.items()) and set(scope) == set(BINDING_FIELDS) - {"revision"}:
            binding = current
        else:
            binding = bind(store, {**request,
                "expected_revision": current["revision"] if current else None}, seat, previous=current)["binding"]
        context = fenced(store, binding, seat)
        if not is_ceo_row(context):
            raise ScopeError("turn preparation belongs to the conversation's own seat")
        receipts, receipt_error = None, None
        try:
            from loro_receipts import synchronize
            receipts = synchronize(store, binding, context["person_id"])
        except (ECSError, ValueError, TypeError, OSError, sqlite3.Error) as error:
            # The app discloses receipt errors but refuses invalid bindings and briefs.
            receipt_error = str(error)
        brief = store.live_brief(context, budget_chars=budget, held_revision=request.get("held_brief_revision"))
        return {"binding": binding, **brief, "receipts": receipts, "receipt_error": receipt_error}
    if command == "import-preview":
        from import_records import preview
        return preview(root, request.get("envelope"), request.get("target"))
    store = store if store is not None else EventStore(root)
    if command == "handover":
        return handover(store, request)
    seat = seat_of(request)
    if command in {"waiting-work", "waiting-noticed", "pending-replies", "answer-delivered"}:
        if not store.db_path.is_file():
            return {"items": []}
        store.initialize()
        if command == "waiting-work":
            since_ms = request.get("since_ms")
            return waiting_work(store, since_ms if type(since_ms) is int and since_ms >= 0 else None)
        if command == "waiting-noticed":
            return waiting_noticed(store, request)
        if command == "pending-replies":
            return {"items": pending_replies(store)}
        return answer_delivered(store, request)
    if command == "current":
        current = store.current_context() if seat is None else store.current_context(seat)
        return {"binding": binding_of(current) if current is not None else None}
    if command == "bind":
        return bind(store, request, seat)
    binding = request.get("binding")
    context = fenced(store, binding, seat)
    # Checkpoints, their receipts and the executive brief are the CONVERSATION'S, and
    # they read or write the CEO's cursor by construction (ecs_checkpoint.py:15, 79,
    # 152 and the TurnScope person at :119-120; compile_checkpoint's caller below
    # passes no person). A background lease has no business writing his continuity,
    # and on a work seat these raise a revision conflict rather than refusing
    # cleanly. The refusal is here, in the engine, as well as in the app's per-lease
    # MCP config: an allow-list on tool NAMES cannot see whose seat is calling.
    if command in CONVERSATION_ONLY and not (is_ceo_row(context) or (
            context["audience"] == "rich" and context["person_id"] == "stu-thread:" + context["thread_id"])):
        raise ScopeError("checkpoint, receipt and brief belong to the conversation's own seat")
    if command in HOST_ONLY and not is_ceo_row(context):
        raise ScopeError("seat reconciliation belongs to the conversation's own seat")
    if command == "sync-loro-receipts":
        from loro_receipts import synchronize
        result = synchronize(store, binding, context["person_id"])
    elif command == "import-apply":
        from import_records import apply
        # The ENVELOPE's target person stays ceo-default: it is part of the receipt
        # digest, so an import stays idempotent no matter which of his threads
        # applied it. The fence and the append follow the calling seat, because
        # continuity.item_opened is conversational and is fenced against the row
        # belonging to the event's own person.
        return apply(root, request.get("envelope"), binding, seat=seat,
                     person_id=context["person_id"])
    elif command == "checkpoint":
        from ecs_checkpoint import checkpoint, checkpoint_receipt

        document = request.get("checkpoint")
        if not isinstance(document, dict):
            raise ValidationError("checkpoint must be an object")
        owed = document.get("reply_owed")
        if "reply_owed" in document and type(owed) is not bool:
            raise ValidationError("reply_owed must be true or false")
        # A model-authored checkpoint cannot certify external work. Cancellation
        # or rejection is still an explicit operational transition. Verified
        # completion must arrive through an app authority adapter.
        for statement in document.get("statements", []):
            if isinstance(statement, dict):
                fields = statement.get("fields", {})
                if isinstance(fields, dict) and ({"condition_json", "reply_owed"} & fields.keys()):
                    raise ValidationError("use the checkpoint's typed wait_for field")
                if isinstance(fields,dict) and fields.get("class") == "wiki_loro":
                    raise ValidationError("durable knowledge corrections must use the app's Loro proposal/confirmation desk; ECS consumes its writer receipt")
                if isinstance(fields, dict) and (fields.get("status") == "completed" or
                        (statement.get("verb") == "close" and "status" not in fields)):
                    raise ValidationError("completion needs an app verification receipt, not a checkpoint claim")
        request_id = required(request, "request_id")
        prior = store.existing_event(f"checkpoint:{context['session_id']}:{context['turn_id']}:{request_id}")
        if prior and json.loads(prior["payload_json"])["request_sha256"] == hashlib.sha256(
                canonical_json(document).encode()).hexdigest():
            return checkpoint_receipt(store, session=context["session_id"], turn=context["turn_id"],
                                      request_id=request_id, person_id=context["person_id"])
        document = {key: value for key, value in document.items() if key != "reply_owed"}
        statements = document.get("statements")
        if isinstance(statements, list):
            document = {**document, "statements": [
                {**statement, "fields": {**statement["fields"], "reply_owed": str(int(
                    owed if owed is not None else statement["verb"] == "commitment"))}}
                if isinstance(statement, dict) and statement.get("verb") in {"commitment", "open_loop"}
                and isinstance(statement.get("fields"), dict) else statement
                for statement in statements
            ]}
        if "wait_for" in document:
            document = prepare_waiting_checkpoint(store, document, context, request.get("instruction"),
                                                  required(request, "request_id"), owed)
        result = checkpoint(store, document, session=context["session_id"], turn=context["turn_id"],
                            revision=context["revision"], request_id=required(request, "request_id"),
                            person_id=context["person_id"])
    elif command == "link-reply":
        item_id = required(request, "item_id")
        item = inspect_records(store, person_id=context["person_id"], item_id=item_id)["item"]
        if not item["reply_owed"] or item["thread_id"] != context["thread_id"]:
            raise ScopeError("no reply is owed on this obligation in this conversation")
        if awaits_owner(store, item):
            raise ValidationError("the owner has not verified completion of this work")
        turn = f"ledger:{context['thread_id']}:{context['turn_id']}"
        already = request.get("already_given", False)
        if type(already) is not bool or (already and (
                not is_ceo_row(context) or not completed_answer(item) or item["source_ref"] == turn)):
            raise ValidationError("already_given requires a completed text answer to an earlier request")
        if item["reply_turn"] != turn:
            update_obligation(store, context, item, f"link:{turn}:{item_id}", reply_turn=turn)
        result = {"linked": True, "obligation_id": item_id, "reply_turn": turn}
        if already:
            result.update(already_given=True, source_ref=item["source_ref"])
    elif command == "receipt":
        from ecs_checkpoint import checkpoint_receipt

        result = checkpoint_receipt(store, session=required(request, "session_id"),
                                    turn=required(request, "turn_id"), request_id=required(request, "request_id"),
                                    person_id=context["person_id"])
    elif command == "brief":
        budget = request.get("budget_chars", 6000)
        if type(budget) is not int or not 900 <= budget <= 24000:
            raise ValidationError("brief budget must be between 900 and 24000 characters")
        result = {"text": store.compile_checkpoint(context["entity_id"], context["thread_id"],
                   expected_active_revision=context["revision"], session_id=context["session_id"],
                   budget_chars=budget, person_id=context["person_id"]),
                  "inspection": inspect_records(store, person_id=context["person_id"])}
    elif command == "inspect":
        query = request.get("query", {})
        if not isinstance(query, dict) or set(query) - {"section", "offset", "limit", "sequence", "item_id", "query", "include_closed"}:
            raise ValidationError("unsupported inspection fields")
        result = inspect_records(store, person_id=context["person_id"], **query)
    elif command == "seats":
        # Every cursor in the store, so reconciliation can see the seats a crash
        # left behind. health() reports them too, for the same reason: a diagnostic
        # that shows one cursor while two exist lies exactly when it is being used
        # to diagnose a second cursor.
        conn = store.connect()
        try:
            result = {"seats": [dict(row) for row in conn.execute(
                "SELECT person_id, entity_id, thread_id, session_id, turn_id, audience, revision "
                "FROM ecs_active_context ORDER BY person_id").fetchall()]}
        finally:
            conn.close()
    elif command == "release-seat":
        target = required(request, "person_id")
        if target == PERSON_ID:
            raise ScopeError("the conversation's own seat is never reconciled away")
        if target == context["person_id"]:
            raise ScopeError("a seat cannot reconcile itself away while it is the one calling")
        row = store.current_context(target)
        if row is None:
            result = {"released": False, "seat": target, "reason": "no such seat"}
        else:
            # A work seat is bound inside the conversation's own thread, so its
            # release stays inside that partition. One of HIS thread seats is in
            # another thread by construction -- that is what makes it reconcilable
            # from here at all -- so the boundary it keeps is the company's.
            his = is_ceo_row(row)
            if row["entity_id"] != context["entity_id"] or (
                    not his and row["thread_id"] != context["thread_id"]):
                raise ScopeError("a seat cannot be released from another company or thread")
            revision = int(row["revision"])
            if his:
                # THE LIVENESS PROOF, and it is the engine's half of "a live
                # thread's seat is never released". Whether a conversation thread
                # still exists is the app's knowledge, not the store's; what the
                # store can prove is MOVEMENT. The caller names the revision it saw
                # when it enumerated seats, and a seat that has bound a turn since
                # then belongs to a thread that is demonstrably alive, so the
                # release is refused rather than racing the front desk using it. A
                # work seat's release is unchanged and needs no proof.
                observed = request.get("expected_revision")
                if type(observed) is not int or observed < 1:
                    raise ValidationError(
                        "releasing one of his thread seats requires the revision it was enumerated at")
                if observed != revision:
                    raise ScopeError(
                        "that thread seat has moved since it was enumerated; a live thread's seat is never released")
            store.append("thread.deactivated", entity_id=row["entity_id"], thread_id=row["thread_id"],
                session_id=row["session_id"], person_id=target, expected_revision=revision,
                actor_kind="app", actor_id="richos-app-v1", source_ref=required(request, "source_ref"),
                idempotency_key=f"app-release-seat:{required(request, 'request_id')}",
                payload={"reason": request.get("reason") or "assignment settled"})
            result = {"released": True, "seat": target, "turn_id": row["turn_id"]}
    elif command == "observation-receipt":
        event = store.existing_event(f"app-observe:{required(request, 'request_id')}")
        if event is None:
            result = {"observed": False}
        else:
            if event["entity_id"] != context["entity_id"] or event["thread_id"] != context["thread_id"]:
                raise ScopeError("observation receipt belongs to another scope")
            result = {"observed": True, "work": json.loads(event["payload_json"]),
                      "source_ref": event["source_ref"], "expected_revision": event["expected_revision"]}
    elif command == "complete-obligation":
        # Host-only: every final implementation must have actual review, Git and
        # cleanup evidence. A model checkpoint cannot certify this transition.
        import importlib.util
        spec=importlib.util.spec_from_file_location("richos_completed_work",Path(__file__).resolve().parents[2]/"mega-lander/app.py")
        work=importlib.util.module_from_spec(spec);spec.loader.exec_module(work)
        identity=required(request,"completion_id")
        receipt=work.verify_completion({"binding":binding},identity)
        payload={"item_id":receipt["obligation_id"],"status":"completed","evidence_ref":receipt["evidence_ref"]}
        key="app-complete:"+identity
        existing=store.existing_event(key)
        if existing:
            if (existing["entity_id"] != context["entity_id"] or existing["thread_id"] != context["thread_id"]
                    or json.loads(existing["payload_json"]) != payload or existing["source_ref"] != receipt["source_ref"]
                    or existing["expected_revision"] != receipt["expected_revision"]):
                raise ScopeError("completion receipt does not match its original scope or evidence")
        else:
            # continuity.item_closed is a CONVERSATIONAL_EVENT (ecs_core.py:38-43), so
            # _reduce fences it through _fence_active (:607-608), which selects the row
            # belonging to the EVENT'S OWN person (:562) and compares that row's revision
            # against active_context_revision. EventStore.append defaults person_id to
            # PERSON_ID (:391), so this append without a seat compared the WORK row's
            # revision against the CEO's row and failed the moment he spoke. The fenced
            # row's own person is the seat, so it can never drift from what was fenced.
            store.append("continuity.item_closed",entity_id=context["entity_id"],thread_id=context["thread_id"],
                session_id=context["session_id"],active_context_revision=context["revision"],
                person_id=context["person_id"],
                actor_kind="authority_adapter",actor_id="richos-provider-v1",source_ref=receipt["source_ref"],
                idempotency_key=key,expected_revision=receipt["expected_revision"],payload=payload)
        result={"obligation_closed":True,"obligation_id":receipt["obligation_id"],"evidence_ref":receipt["evidence_ref"]}
    elif command == "operator-complete":
        # Host-only, like complete-obligation: his team's report never closes an
        # obligation by itself. The MCP server does not expose it (mcp.py TOOLS).
        result = operator_complete(store, request, context)
    elif command == "answer-complete":
        # Host-only, like operator-complete: the MCP server does not expose it.
        result = answer_complete(store, request, context)
    elif command in ("observe", "verified-work"):
        # Host-issued observations only. The app translates provider facts;
        # generic checkpoints cannot impersonate a task authority.
        payload = request.get("work")
        if not isinstance(payload, dict) or payload.get("authority") != "richos-provider-v1":
            raise ValidationError("unknown app task authority")
        if command == "verified-work":
            # This command is not exposed by the continuity MCP server. The app
            # work adapter must have a durable review/integration receipt and
            # Git must still prove the commit is in the recorded target branch.
            import importlib.util
            spec=importlib.util.spec_from_file_location("richos_verified_work",Path(__file__).resolve().parents[2]/"mega-lander/app.py")
            work=importlib.util.module_from_spec(spec);spec.loader.exec_module(work)
            evidence=work.verification_evidence({"binding":binding},payload.get("external_id"))
            if payload.get("status")!="completed" or payload.get("evidence_ref")!=evidence:
                raise ValidationError("completion does not match the verified Git receipt")
        elif payload.get("status") == "completed":
            raise ValidationError("provider completion is not verified assignment completion")
        # observe appends work_unit.upserted, which IS conversational and fails exactly
        # as complete-obligation does. verified-work appends
        # work_unit.authority_completed, which is NOT (ecs_core.py:609-610) and is
        # fenced on the session instead -- it carries the seat anyway, because the row
        # it writes carries person_id (:1053) and background records are the work
        # seat's. Between them these two are how a background assignment says anything
        # at all.
        result = asdict(store.append("work_unit.authority_completed" if command=="verified-work" else "work_unit.upserted", entity_id=context["entity_id"],
            thread_id=context["thread_id"], session_id=context["session_id"], person_id=context["person_id"],
            active_context_revision=context["revision"], source_ref=required(request, "source_ref"),
            idempotency_key=f"app-observe:{required(request, 'request_id')}",
            expected_revision=request.get("expected_revision"),
            actor_kind="authority_adapter", actor_id="richos-provider-v1", payload=payload))
    else:
        raise ValidationError(f"unsupported ECS command: {command}")
    # A read racing a scope switch must not return the new scope's records to
    # the old caller. Mutations also carry the core's transactional fence.
    fenced(store, binding, seat)
    return result
