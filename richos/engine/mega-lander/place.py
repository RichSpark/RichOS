"""RichPlace uses the existing assignment lock, work receipts and stop signal.

Only the lead can request materialization. Data comes from observed consult
handbacks. No code, user-selected destination or shell command is accepted.
"""
import hashlib
import json
import time
from pathlib import Path

STUDIO = Path(__file__).resolve().parents[1] / "skills/richplace"
NAMES = {p.stem for p in (STUDIO / "team").glob("place*.md")}
# Size describes the brief. A consultation count measures neither cost nor
# progress. The work service handles stop, authorization and duplicate work.
SIZES = ("edit", "room", "site")
LEADS = {"placeliv", "placeada", "placejune", "placebram"}


def digest(value):
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def location(root, obligation):
    directory = root / ("place-" + digest(obligation))
    if directory.is_symlink():
        raise ValueError("redirected project")
    return directory / "current.json"


def current(app, root, obligation):
    path = location(root, obligation)
    return app.bounded(path) if path.exists() else None


def checkpoint(app, root, obligation, job):
    path = location(root, obligation)
    path.parent.mkdir(mode=0o700, exist_ok=True)
    app.save(path, job)


def stamp(app, root, request):
    job = current(app, root, request["obligation_id"])
    if not job:
        return None
    name = request["teammate"]
    if name not in NAMES or request["role"] != "consult":
        raise ValueError("use a named RichPlace consult on this assignment")
    if job["size"] == "edit" and name not in (job["editor"], "placewynn"):
        raise ValueError("a single edit stays with its specialist")
    return {"revision": job["revision"], "candidate": job.get("candidate", {}).get("key"),
            "design": job.get("design", {}).get("key")}


def contribution(app, root, obligation, job, identity, actor=None, reviewing=False):
    record = app.read_record(root, identity)
    request = record["request"]
    stamp = record.get("place", {})
    answer = record.get("consult_answer", {})
    who = request["teammate"]
    if (request["obligation_id"] != obligation or request["role"] != "consult"
            or stamp.get("revision") != job["revision"] or record["id"] != identity
            or record["status"] != "run-ended" or who not in NAMES
            or not answer.get("answered") or answer.get("truncated")
            or not answer.get("provider_agent_id") or digest(answer["message"]) != answer["message_sha256"]):
        raise ValueError("need a complete observed answer from this assignment and revision")
    if actor and who != actor:
        raise ValueError("expected a contribution from " + actor)
    stage = "design" if reviewing == "design" else "candidate"
    if reviewing and stamp.get(stage) != job[stage]["key"]:
        raise ValueError("the reviewer must see the current files")
    message = answer["message"]
    if actor == "placewynn" and not reviewing and job.get("size") != "edit":
        # Wynn can explain the nomination in a separate paragraph. Preserve
        # the complete receipt and never infer a choice from prose.
        message = message.strip()
        value, end = json.JSONDecoder().raw_decode(message)
        notes = message[end:]
        if notes and (not notes.startswith("\n\n") or "{" in notes or "}" in notes):
            raise ValueError("return a single nomination")
    else:
        value = json.loads(message)
    if not isinstance(value, dict):
        raise ValueError("the specialist must return a JSON object")
    return who, value


def begin(app, root, obligation, args, old):
    brief = app.text(args, "brief", 16000)
    size, mode = args.get("size"), args.get("mode")
    editor = args.get("editor")
    if size not in SIZES or mode not in ("preview", "design", "film", "still"):
        raise ValueError("choose a project size and requested results")
    if size == "edit":
        if editor not in NAMES or mode != "still":
            raise ValueError("name the specialist for a single still edit")
    elif editor or mode == "still":
        raise ValueError("only a single edit names an editor")
    spec = dict(brief=brief, size=size, mode=mode, editor=editor)
    if old and all(old[k] == v for k, v in spec.items()):
        return old
    if args.get("revision", 0) != (old["revision"] if old else 0):
        raise ValueError("the brief has changed. Inspect before revising.")
    job = dict(spec, revision=1)
    if old:
        job.update(revision=old["revision"] + 1,
                   checked=old.get("checked"), previous=old.get("candidate", old.get("previous")))
    checkpoint(app, root, obligation, job)
    return job


def inspect(app, root, obligation, job):
    calls = [dict(id=r["id"], who=r["request"]["teammate"], status=r["status"], **r["place"])
             for _, r in app.receipts(root)
             if r.get("place") and r["request"]["obligation_id"] == obligation]
    public = {k: v for k, v in job.items() if k not in ("boot", "started", "seconds", "deadline", "paused", "limit")}
    return {**public, "calls": calls}


def measured(app, scope, args, drawing=False):
    """Publish only bounded operation metadata for RichDoctor."""
    start = time.monotonic()
    action = "draw" if drawing else args.get("action")
    outcome = "failed"
    try:
        value = draw(app, scope, args) if drawing else run(app, scope, args)
        outcome = "ok"
        return value
    except ValueError as exc:
        message = str(exc)
        if "stopped" in message:
            outcome = "stopped"
        elif "superseded" in message or "stale" in message:
            outcome = "superseded"
        elif "exhausted" in message or "limit reached" in message:
            outcome = "limit"
        elif "timed out" in message:
            outcome = "timeout"
        else:
            outcome = "refused"
        raise
    finally:
        try:
            if action in ("begin", "draw", "produce", "accept"):
                row = {"stage": action, "outcome": outcome, "at_ms": int(time.time() * 1000),
                       "elapsed_ms": int((time.monotonic() - start) * 1000)}
                app.save(app.state() / ("place-" + action + ".json"), row)
        except (OSError, ValueError):
            pass


def run(app, scope, args):
    obligation = app.carried_obligation(scope) or app.text(args, "obligation_id")
    action = args.get("action")
    app.require_not_stopped(scope, obligation)
    item = app.ecs(scope, {"protocol": 1, "command": "inspect", "binding": scope["binding"],
                           "query": {"item_id": obligation}})["item"]
    if item["status"] not in ("accepted", "active", "pending", "blocked"):
        raise ValueError("RichPlace requires an open assignment")
    if not (app.assignment_instruction(scope, obligation) or {}).get("ledger_ref"):
        raise ValueError("RichPlace requires the original user request")
    with app.locked(scope) as root:
        job = current(app, root, obligation)
        if action == "begin":
            job = begin(app, root, obligation, args, job)
        if not job:
            raise ValueError("begin the project first")
        if action in ("inspect", "begin"):
            return inspect(app, root, obligation, job)
        if job["revision"] != args.get("revision"):
            raise ValueError("stale RichPlace revision")
        if action == "accept":
            return accept(app, root, obligation, job, args)
        if action == "stock":
            keys = args.get("models")
            if not isinstance(keys, list) or not 1 <= len(keys) <= 8 or not all(isinstance(i, str) for i in keys):
                raise ValueError("name only the approved Poly Haven catalogue models")
        elif action != "produce":
            raise ValueError("unknown RichPlace action")
        if action == "produce":
            inputs = inputs_for(app, root, obligation, job, args)
    if action == "stock":
        def active():
            app.require_not_stopped(scope, obligation)
            if current(app, root, obligation)["revision"] != job["revision"]:
                raise ValueError("model request superseded")
        media = app.load("place_media", STUDIO / "media.py")
        assets = media.library({"objects": [{"asset": k} for k in keys]}, active, fetch=True)
        return {"source": "Poly Haven, CC0", "models": sorted(assets)}
    return produce(app, scope, obligation, job, inputs)


TOOL = {"name": "place", "description": "RichPlace only. Begin or update one scoped design, inspect, produce from observed specialist receipt IDs or accept checked results. Follow the RichPlace skill.",
        "inputSchema": {"type": "object", "required": ["action"], "additionalProperties": False,
                        "properties": {
                            "action": {"enum": ["begin", "inspect", "stock", "produce", "accept"], "type": "string"},
                            "revision": {"type": "integer", "minimum": 0},
                            "size": {"type": "string", "enum": list(SIZES)},
                            "mode": {"type": "string", "enum": ["preview", "storyboard", "animatic", "style", "motion", "design", "film", "still"]},
                            "models": {"type": "array", "maxItems": 8, "items": {"type": "string"},
                                       "description": "Stock only. Download the specified public Poly Haven files only when authorized. No project data."},
                            "reviews": {"type": "array", "items": {"type": "string"}, "maxItems": 10},
                            **{key: {"type": "string"} for key in
                               ("obligation_id", "brief", "editor", "lead", "plan", "scene", "story", "cut", "finish")}}}}

PREVIOUS = {"style": "animatic", "motion": "style", "film": "motion"}


def inputs_for(app, root, obligation, job, args):
    def get(key, actor=None):
        identity = args.get(key)
        value = contribution(app, root, obligation, job, identity, actor)[1]
        if key == "scene" and "draft" in value:
            # Resolve only the maker's own last inspected scene. A receipt
            # can never select a path or silently switch to a different draft.
            scene = app.bounded(location(root, obligation).parent / (identity + ".draft"))
            if value != {"draft": scene_key(scene)}:
                raise ValueError("the inspected scene changed. Ask its maker to recheck it.")
            return scene
        return value

    if job["size"] == "edit":
        return {"scene": get("scene", job["editor"]), "mode": "still"}
    # An opening view needs no shopping list, lead decision or completed cut.
    # Producing it never changes the person's requested scope or revision.
    if job["mode"] == "preview" or args.get("mode") == "preview":
        return {"scene": get("scene", "placemax"), "mode": "preview"}
    if args.get("mode") in ("storyboard", "animatic", "style", "motion") and job["mode"] != "film":
        raise ValueError("film production needs a film brief")
    if args.get("mode") == "animatic":
        board = job.get("storyboard")
        if not board:
            raise ValueError("inspect the untimed storyboard in the actual model before timing the film")
        verify(board)
        source = app.bounded(Path(board["source"]))
        if source["cut"].get("key") != job.get("design", {}).get("key"):
            raise ValueError("storyboard the current design before timing")
        timing = get("cut", "placemae")
        if timing.get("key") != board["key"] or "shots" in timing:
            raise ValueError("use timing from the current storyboard")
        app.text(timing, "evidence", 8000)
        lengths = timing.get("seconds")
        shots = source["cut"]["shots"]
        if not isinstance(lengths, list) or len(lengths) != len(shots):
            raise ValueError("supply the length of each directed shot in seconds")
        cut = dict(timing, shots=[dict(s, seconds=t) for s,t in zip(shots, lengths)])
        return {"mode": "animatic", "scene": source["scene"], "cut": cut}
    author = get("lead", "placewynn").get("author")
    if author not in LEADS:
        raise ValueError("Wynn must nominate a single design author")
    if args.get("mode") == "storyboard":
        design = job.get("design")
        if not design:
            raise ValueError("produce the design and practical plan before storyboarding")
        verify(design)
        source = app.bounded(Path(design["source"]))
        story = get("story", "placemae")
        if story.get("key") != design["key"] or author != source["author"]:
            raise ValueError("storyboard the current design with its author")
        return dict(mode="storyboard", scene=source["scene"], author=author, cut=story)
    inputs = {"scene": get("scene", "placemax"), "mode": job["mode"], "author": author,
              "plan": get("plan", author)}
    if job["mode"] == "film":
        mode = args.get("mode") or "film"
        if mode == "design":
            return dict(inputs, mode="design")
        if mode not in PREVIOUS:
            raise ValueError("choose a production stage for this film")
        prior = job.get(PREVIOUS[mode])
        if not prior:
            raise ValueError("produce the timed cut and its proofs in order. Missing " + PREVIOUS[mode])
        verify(prior)
        source = app.bounded(Path(prior["source"]))
        inputs.update(mode=mode, cut=source["cut"])
        if get("cut", "placemae") != {k:v for k,v in source["cut"].items() if k != "shots"}:
            raise ValueError("the edit changed. Produce a new animatic before finishing")
        if mode != "style" and source["scene"] != inputs["scene"]:
            raise ValueError("the scene changed. Recheck the style frames")
        who, finish = contribution(app, root, obligation, job, args.get("finish"))
        allowed = ("placemae", "placeed") if mode == "style" else ("placecole",)
        if (who not in allowed or finish.get("key") != prior["key"]
                or finish.get("pass") is not True):
            raise ValueError("need the current " + prior["mode"] + " decision from " + " or ".join(allowed))
        app.text(finish, "evidence", 8000)
        inputs["finish"] = finish
        if mode != "film":
            inputs["selection"] = finish.get("frames" if mode == "style" else "interval")
    return inputs


def comparison_photo(app, scope, scene, *, drawing=False):
    """Only a matching photo in this conversation can supply the existing view."""
    import re

    view = scene.get("view", {})
    name = view.get("photo")
    if name is None:
        return None
    thread = scope["binding"]["thread_id"]
    # Same segment rule as richos-core/src/attachments.rs.
    segment = thread if re.fullmatch("[a-zA-Z0-9_-]{1,64}", thread) else "x." + digest(thread)[:32]
    root = app.state().parent / "attachments" / segment
    if not isinstance(name, str) or not name:
        raise ValueError("use the original photo attachment path")
    path = Path(name)
    if (path.parent.parent != root or ".." in path.parts or path.resolve() != path or
            not path.is_file() or path.stat().st_nlink != 1 or
            path.suffix.lower() not in {".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp"}):
        raise ValueError("use a photo attached to this conversation")
    checksum = fingerprint(path)
    if not drawing and checksum != view.get("photo_sha256"):
        raise ValueError("draw and inspect this photo before production")
    view["photo_sha256"] = checksum
    return path


def fingerprint(path):
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ValueError("missing RichPlace output")
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def verify(candidate):
    for path, expected in candidate["files"].items():
        if fingerprint(Path(path)) != expected:
            raise ValueError("a RichPlace file changed. Rebuild and review before delivery.")


def check_objections(app, root, obligation, candidate, resolved=None):
    # A hand-picked list of positive receipts cannot erase an observed failure.
    # The same check runs at completion in case a late objection arrived.
    for _, record in app.receipts(root):
        stamp = record.get("place") or {}
        if record["request"]["obligation_id"] != obligation or not stamp:
            continue
        answer = record.get("consult_answer") or {}
        if not answer.get("answered") or answer.get("truncated"):
            continue
        try:
            review = json.loads(answer["message"])
        except ValueError:
            continue  # ordinary consultations can be prose
        reviewed = review.get("key") if isinstance(review, dict) else None
        if (reviewed and reviewed in (stamp.get("candidate"), stamp.get("design")) and
                (review.get("pass") is False or review.get("private") is False)):
            if reviewed == candidate["key"]:
                raise ValueError("open RichPlace objection " + record["id"] +
                                 ". Correct the work and recheck the new version.")
            if not isinstance(resolved, dict) or record["id"] not in resolved:
                raise ValueError("document the recheck or withdrawal of " + record["id"])
            app.text(resolved, record["id"], 2000)


def check_playback(app, candidate, playback):
    # A reviewer must interpret actual timing and pixels. A successful decode
    # or a human-sounding assertion in prose is not evidence of motion.
    if not isinstance(playback, dict):
        raise ValueError("missing actual playback evidence")
    app.text(playback, "method")
    app.text(playback, "observation", 4000)
    folder = Path(candidate["source"]).parent
    rows = app.bounded(folder / "Motion.json")
    frame = playback.get("frame")
    count = rows[-1]["first_frame"] + rows[-1]["frames"]
    if type(frame) is not int or not 0 <= frame < count:
        raise ValueError("playback observation must reference a frame in the delivered film")
    if playback.get("method") == "desktop-1x":
        path = folder / "Playback.json"
        if str(path) not in candidate["files"] or fingerprint(path) != candidate["files"][str(path)]:
            raise ValueError("missing current desktop playback")
        trace = app.bounded(path)
        if (trace["frames"] != count or trace["fps"] != 24 or len(trace["samples"]) != count
                or len(trace["shots"]) != len(rows)
                or any(abs(m[0] - i/24) >= .001 for i, m in enumerate(trace["samples"]))):
            raise ValueError("incomplete or mistimed desktop playback")
        for topic in ("pace", "continuity", "stability"):
            app.text(playback, topic, 4000)
        if playback.get("watched"):
            raise ValueError("describe instrumented playback accurately")
    elif playback.get("watched") is not True:
        raise ValueError("missing actual playback evidence")


def accept(app, root, obligation, job, args):
    partial = args.get("mode") == "design" and job["mode"] == "film"
    stage = "design" if partial else "candidate"
    candidate = job.get(stage)
    mode = "design" if partial else job["mode"]
    if not candidate or mode == "preview" or candidate["mode"] != mode:
        raise ValueError("a preview cannot close the project")
    verify(candidate)
    decider = job["editor"] if job["size"] == "edit" else "placewynn"
    required = {job["editor"]} if job["size"] == "edit" else {"placeruth", "placezane", "placewynn"}
    if mode == "film":
        required.update(("placeeve", "placerhys"))
    reports = {}
    decision = {}
    for identity in args.get("reviews", []):
        who, review = contribution(app, root, obligation, job, identity, reviewing=stage)
        if who in reports or who not in required or review.get("key") != candidate["key"]:
            raise ValueError("supply one current report per required reviewer")
        app.text(review, "evidence", 8000)
        if who == decider:
            if review.get("pass") is not True:
                raise ValueError("missing final decision")
            decision = review
        elif review.get("pass") is not True and review.get("observed") is not True:
            raise ValueError("return the independent observations or repair the named issue")
        if who == "placerhys" and mode == "film":
            check_playback(app, candidate, review.get("playback"))
        if who in ("placezane", job["editor"]) and review.get("private") is not True:
            raise ValueError("privacy inspection missing")
        reports[who] = identity
    if required - reports.keys():
        raise ValueError("missing current checks from " + ", ".join(sorted(required - reports.keys())))
    if job["size"] != "edit":
        considered = decision.get("considered")
        others = {identity for who, identity in reports.items() if who != decider}
        if (not isinstance(considered, list) or not all(isinstance(i, str) for i in considered)
                or sorted(considered) != sorted(others)):
            raise ValueError("Wynn must consider the exact current independent reports")
    resolved = decision.get("resolved", {})
    check_objections(app, root, obligation, candidate, resolved)
    destination = "checked_design" if partial else "checked"
    job[destination] = dict(candidate, reviews=reports, resolved=resolved)
    checkpoint(app, root, obligation, job)
    return job[destination]


def check_completion(app, scope, root, obligation, answer):
    job = current(app, root, obligation)
    if not job:
        return
    result = job.get("checked")
    if (not result or result["revision"] != job["revision"]
            or result["key"] != job.get("candidate", {}).get("key")):
        raise ValueError("RichPlace results are still provisional")
    verify(result)
    check_objections(app, root, obligation, result, result.get("resolved"))
    if any(path not in answer for path in result["deliver"]):
        raise ValueError("return all checked files to Rich")
    # richos_files.attach_file records the job's obligation as the turn for
    # work seats. A path in an answer alone does not put a card in the chat.
    missing = {str(Path(path).resolve()) for path in result["deliver"]}
    log = app.state() / "rich-files" / "files.jsonl"
    if log.is_file() and not log.is_symlink() and not log.parent.is_symlink():
        with log.open(encoding="utf-8") as rows:
            for line in rows:
                if not line.endswith("\n"):
                    break
                try:
                    card = json.loads(line)
                except ValueError:
                    continue
                if (isinstance(card, dict) and card.get("schema") == 1
                        and card.get("entityId") == scope["binding"]["entity_id"]
                        and card.get("threadId") == scope["binding"]["thread_id"]
                        and card.get("turnId") == (app.carried_obligation(scope) or scope["binding"]["turn_id"])
                        and isinstance(card.get("path"), str)):
                    missing.discard(card["path"])
                if not missing:
                    break
    if missing:
        raise ValueError("attach the checked RichPlace files to this conversation before completing")


def produce(app, scope, obligation, job, inputs):
    import fcntl
    import os
    import tempfile

    root = app.folder(scope)
    directory = location(root, obligation).parent
    revision = job["revision"]
    # Commit the design independently. A failed encode still leaves the
    # comparison, plan and sources available for review and recovery.
    base = None
    if inputs["mode"] == "film":
        design = {**inputs, "mode": "design"}
        del design["cut"]
        design.pop("finish", None)
        base = produce(app, scope, obligation, job, design)
    photo = comparison_photo(app, scope, inputs["scene"]) if inputs["mode"] in ("preview", "still", "design") else None
    key = digest(json.dumps([revision, inputs], allow_nan=False, sort_keys=True))
    target = directory / key
    media = app.load("place_media", STUDIO / "media.py")
    # Serialize expensive work across this installation. Never hold the
    # conversation lock while rendering or waiting for an encoder.
    fd = os.open(app.state() / ".place-render", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("another render is active. Inspect before continuing") from exc

        def active():
            app.require_not_stopped(scope, obligation)
            latest = current(app, root, obligation)
            if latest["revision"] != revision or (base and latest.get("design", {}).get("key") != base["key"]):
                raise ValueError("revision superseded")
            if (inputs["mode"] == "storyboard"
                    and inputs["cut"]["key"] != latest.get("design", {}).get("key")):
                raise ValueError("the design changed during storyboarding")
            if (inputs["mode"] == "animatic"
                    and inputs["cut"]["key"] != latest.get("storyboard", {}).get("key")):
                raise ValueError("the storyboard changed during timing")
            prior = PREVIOUS.get(inputs["mode"])
            if inputs.get("finish") and latest.get(prior, {}).get("key") != inputs["finish"]["key"]:
                raise ValueError("the timed cut changed during finishing")

        active()
        if target.is_symlink():
            raise ValueError("redirected render")
        if not target.exists():
            with tempfile.TemporaryDirectory(dir=directory, prefix=".build-") as path:
                build = Path(path)
                app.save(build / "Source.json", inputs)
                if base:
                    import shutil
                    for name in ("Comparison.png", "Plan.txt", "Use.json"):
                        source = Path(base["source"]).with_name(name)
                        if str(source) in base["files"]:
                            shutil.copyfile(source, build / name)
                            if fingerprint(build / name) != base["files"][str(source)]:
                                raise ValueError("the design changed before film production")
                    outputs = media.finish_film(build, inputs, active)
                else:
                    outputs = media.render(build, dict(inputs, original=photo), active)
                active()
                candidate = {"key": key, "revision": revision, "mode": inputs["mode"],
                             "conversation": [scope["binding"]["entity_id"], scope["binding"]["thread_id"]],
                             "source": str(target / "Source.json"),
                             "deliver": [str(target / name) for name in outputs],
                             "files": {str(target / p.name): fingerprint(p) for p in build.iterdir()}}
                app.save(build / "manifest.json", candidate)
                build.rename(target)
        candidate = app.bounded(target / "manifest.json")
        verify(candidate)
        with app.locked(scope):
            active()
            fresh = current(app, root, obligation)
            if candidate["mode"] != job["mode"]:
                stage = candidate["mode"]
                if fresh.get(stage, {}).get("key") != key:
                    fresh.pop("candidate", None)
                    if stage == "preview":
                        fresh.pop("design", None)
                    sequence = ("preview", "storyboard", "animatic", "style", "motion")
                    if stage in sequence:
                        for dependent in sequence[sequence.index(stage) + 1:]:
                            fresh.pop(dependent, None)
                fresh[stage] = candidate
            else:
                fresh["candidate"] = candidate
            checkpoint(app, root, obligation, fresh)
        return candidate


DRAW = {"name": "place_draw", "description": "Inspect your RichPlace work. Send an initial scene, then changed objects, tests, evidence or view. Set sketch true for a side study. Set base to your earlier draft or sketch hash to restore it. Optional cut up to five seconds. Use only your own consult ID.",
        "inputSchema": {"type": "object", "required": ["receipt"], "additionalProperties": False,
                        "properties": {
                            "receipt": {"type": "string"}, "scene": {"type": "object"},
                            "base": {"type": "string", "pattern": "^[a-f0-9]{64}$"},
                            "sketch": {"type": "boolean"},
                            "tests": {"type": "array", "items": {"type": "object"}},
                            "evidence": {"type": "string"},
                            "view": {"type": "object"}, "cut": {"type": "object"},
                            "daylight": {"type": "object"},
                            "objects": {"type": "array", "items": {"type": "object"}},
                            "remove": {"type": "array", "items": {"type": "string"}}}}}


def maker(app, root, scope, identity):
    record = app.refresh(app.read_record(root, identity))
    request = record["request"]
    obligation = request["obligation_id"]
    job = current(app, root, obligation)
    if (not job or record["id"] != identity or record["status"] != "running" or not record.get("agent_id")
            or record["binding"]["session_id"] != scope["binding"]["session_id"]
            or request["role"] != "consult" or request["teammate"] not in NAMES
            or record.get("place", {}).get("revision") != job["revision"]
            or app.carried_obligation(scope) not in (None, obligation)):
        raise ValueError("drawing requires your active RichPlace assignment")
    app.require_not_stopped(scope, obligation)
    return location(root, obligation).parent


def scene_key(scene):
    return digest(json.dumps(scene, sort_keys=True, allow_nan=False))


def revise_scene(scene, args):
    if not scene:
        raise ValueError("start with a scene")
    for key in ("view", "tests", "evidence", "sky", "daylight"):
        if key in args:
            scene[key] = args[key]
    if "objects" in args or "remove" in args:
        objects = {o["id"]: o for o in scene["objects"]}
        if len(objects) != len(scene["objects"]):
            raise ValueError("duplicate object identity")
        for key in args.get("remove", []):
            del objects[key]
        for part in args.get("objects", []):
            key = part["id"]
            objects[key] = {**objects.get(key, {}), **part}
        scene["objects"] = list(objects.values())
    return scene


def draw(app, scope, args):
    import base64
    import fcntl
    import os
    import tempfile

    identity = args.get("receipt")
    root = app.folder(scope)
    directory = maker(app, root, scope, identity)
    media = app.load("place_media", STUDIO / "media.py")
    path = directory / (identity + ".draft")
    fd = os.open(app.state() / ".place-render", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("a draw is in progress. Continue independent work first") from exc
        def sketch(key):
            if not isinstance(key, str) or len(key) != 64 or any(c not in "0123456789abcdef" for c in key):
                raise ValueError("use your returned draft or sketch hash")
            return directory / (identity + "." + key + ".sketch")

        previous = app.bounded(path) if path.exists() else None
        initial = previous
        if "base" in args:
            key = args["base"]
            saved = sketch(key)
            if not saved.exists():
                raise ValueError("that sketch is unavailable on this assignment")
            initial = app.bounded(saved)
            if scene_key(initial) != key:
                raise ValueError("that sketch is unavailable on this assignment")
        update = args.get("scene", {})
        if "objects" in update and "view" in update and "evidence" in update:
            initial = update
        elif update:
            # A tests-only scene used to discard the shell and fail with 'view'.
            args = {**update, **args}
        if not initial:
            raise ValueError("start with a complete scene including evidence, view and objects")
        scene = revise_scene(dict(initial), args)
        if len(json.dumps(scene, ensure_ascii=False).encode()) >= 1024 * 1024:
            raise ValueError("simplify the scene before saving a draft")
        photo = comparison_photo(app, scope, scene, drawing=True)
        inputs = {"mode": "preview", "scene": scene, "original": photo}
        if args.get("cut"):
            inputs.update(mode="film", cut=args["cut"])
        count = media.validate(inputs)
        if count > 120:
            raise ValueError("inspect a stretch of at most five seconds")
        active = lambda: maker(app, root, scope, identity)
        with tempfile.TemporaryDirectory(dir=directory) as folder:
            build = Path(folder)
            image = media.frames(build, inputs, count, active)
            if count:
                media.review_material(build, media.analyse(scene, inputs["cut"]["shots"]), active)
                pictures = sorted(build.glob("Review-*.jpg"))
            else:
                pictures = [build / image]
            checks = media.clearances(scene)
            active()
            key = scene_key(scene)
            # Side studies never change the scene selected for delivery. A
            # maker can return to an earlier picture without retyping geometry.
            saved = sketch(key)
            if not saved.exists():
                app.save(saved, scene)
            if not args.get("sketch"):
                app.save(path, scene)
            blocks = [{"type": "image", "mimeType": "image/jpeg" if count else "image/png",
                       "data": base64.b64encode(p.read_bytes()).decode("ascii")} for p in pictures]
            blocks.append({"type": "text", "text": json.dumps({"sketch" if args.get("sketch") else "draft": key})})
            if checks:
                blocks.append({"type": "text", "text": json.dumps(checks, ensure_ascii=False)})
            return blocks
