"""Shared assignment files and offline drawing. No production state machine."""
import base64
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
import unicodedata

import place_image


def job(carried, args):
    key = carried or args.get("obligation_id")
    if not key:
        raise ValueError("use this job's obligation_id to open its folder")
    return key


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def local(root, name):
    path = root / name
    if not name or Path(name).is_absolute() or ".." in Path(name).parts or path.resolve() != path:
        raise ValueError("use a local project file")
    if path.exists() and (not path.is_file() or path.stat().st_nlink != 1):
        raise ValueError("expected a regular project file")
    return path


@contextmanager
def writing(root, name, active):
    """Serialize a destination across workers and sessions, including macOS aliases."""
    path = local(root, name)
    key = digest(unicodedata.normalize("NFD", str(path).casefold()))
    # Keep a stable inode outside the editable project. Replacing the picture
    # itself must not release the lock while another maker is waiting.
    fd = os.open(root.parent / (".place-write-" + key), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "a") as lock:
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                active()
                time.sleep(.1)
        active()
        yield local(root, name)


def attachment(state, thread, name):
    segment = thread if re.fullmatch("[a-zA-Z0-9_-]{1,64}", thread) else "x." + digest(thread)[:32]
    path = Path(name)
    if (path.parent.parent != state.parent / "attachments" / segment or ".." in path.parts
            or path.resolve() != path or not path.is_file() or path.stat().st_nlink != 1
            or path.suffix.lower() not in {".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".pdf"}):
        raise ValueError("use a photo or PDF plan attached to this conversation")
    return path


def import_photo(root, state, thread, name, source, media, active):
    path = attachment(state, thread, source)
    if path.suffix.lower() == ".pdf" and Path(name).suffix.lower() in (".jpg", ".jpeg"):
        # Legacy callers requesting a preview must retain all pages too.
        import_photo(root, state, thread, str(Path(name).with_suffix(".pdf")), source, media, active)
    with writing(root, name, active) as dest:
        if dest.suffix.lower() == path.suffix.lower():
            # Preserve the original including every PDF page. Only decoded
            # image pixels may be passed to a connected generation service.
            dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
                staged = Path(tmp) / "original"
                shutil.copyfile(path, staged)
                active()
                os.replace(staged, dest)
        elif dest.suffix.lower() in (".jpg", ".jpeg"):
            write(dest, media.photo_pixels(path, active), active)
        else:
            raise ValueError("keep the source extension or use JPEG for a converted image")


def write(path, data, active):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        try:
            stream.write(data)
            stream.close()
            active()
            os.replace(stream.name, path)
        finally:
            Path(stream.name).unlink(missing_ok=True)


def specialist(request):
    name = request.get("teammate", "")
    return (request["role"] == "consult" and re.fullmatch("place[a-z]+", name)
            and (Path(__file__).resolve().parents[1] / "skills/richplace/team" / (name + ".md")).is_file())


def project(folder, obligation):
    root = folder / ("place-" + digest(obligation))
    if root.is_symlink():
        raise ValueError("redirected project")
    root.mkdir(mode=0o700, exist_ok=True)
    return root


def continue_project(folder, previous, current, active, save):
    """Start from an editable copy. Leave the delivered files at their original paths."""
    source = folder / ("place-" + digest(previous))
    target = folder / ("place-" + digest(current))
    if previous != current and read_record(target, "origin").get("source") == source.name:
        return  # An interrupted acknowledgement must not replace subsequent edits.
    if (previous == current or source.is_symlink() or not source.is_dir()
            or target.is_symlink() or (target.exists() and not target.is_dir())):
        raise ValueError("continue an existing project into a new assignment")
    # An intake status may have been saved before Stan opened the old job.
    # No other files may be displaced. Keep the note recoverable even if
    # interrupted between emptying the destination and publishing the copy.
    note = record(target, "checkpoint")
    parked = local(folder, "." + target.name + "-intake")
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        for path in source.rglob("*"):
            active()
            relative = path.relative_to(source)
            if relative.parts[0].startswith(".place-tmp-"):
                continue
            dest = Path(temp) / relative
            dest.parent.mkdir(parents=True, exist_ok=True)
            if path.is_symlink():
                # Rebase even absolute links. Never walk a linked directory,
                # which can point back to a parent in the same scene.
                try:
                    ref = path.resolve(strict=True)
                    ref.relative_to(source)
                except (OSError, RuntimeError, ValueError):
                    raise ValueError(f"redirected or broken project input: {relative}") from None
                dest.symlink_to(os.path.relpath(ref, path.parent))
            elif path.is_dir():
                dest.mkdir(exist_ok=True)
            else:
                shutil.copyfile(local(source, str(relative)), dest)
        # Bring forward the brief, never automatic authority to trace a revision.
        saved = read_record(Path(temp), "checkpoint")
        if saved:
            persist(Path(temp), "checkpoint", {**saved, "slow_outputs":[]}, save)
        with writing(target, ".richplace/checkpoint.json", active):
            if target.exists() and (set(target.iterdir()) - {note.parent} or
                    (note.parent.exists() and set(note.parent.iterdir()) - {note})):
                raise ValueError("continue into a new assignment without project files")
            origin = {"source":source.name}
            if note.exists() or parked.exists():
                origin["intake"] = json.loads((note if note.exists() else parked).read_text())
                origin["intake"].pop("slow_outputs", None)
            persist(Path(temp), "origin", origin, save)
            active()
            if note.exists():
                os.replace(note, parked)
            if note.parent.exists():
                note.parent.rmdir()
            os.rename(temp, target)
            parked.unlink(missing_ok=True)


def record(root, name):
    return local(root, ".richplace/" + name + ".json")


def read_record(root, name):
    try:
        return json.loads(record(root, name).read_text())
    except FileNotFoundError:
        return {}


def persist(root, name, data, save):
    path = record(root, name)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    save(path, data)


def checkpoint(root, update, save):
    """Stan owns the current decision. Specialists can keep working on other files."""
    if not isinstance(update, dict) or update.keys() - CHECKPOINT.keys():
        raise ValueError("give the current stage, checked result and next dependency")
    for key in ("stage", "checked", "next"):
        if not isinstance(update.get(key), str) or not update[key].strip():
            raise ValueError("include stage, checked and next")
    if "brief" in update and not isinstance(update["brief"], str):
        raise ValueError("give the path to the current brief or a written brief")
    slow = update.get("slow_outputs", [])
    if not isinstance(slow, list) or not all(isinstance(item, str) and
            str(Path(item.rstrip("/"))) == item.rstrip("/") and Path(item).parts and
            not Path(item).is_absolute() and ".." not in Path(item).parts for item in slow):
        raise ValueError("name the approved files or specific output folders ending in /")
    with writing(root, ".richplace/checkpoint.json", lambda: None):
        result = {**read_record(root, "checkpoint"), **update, "at_ms":int(time.time()*1000)}
        persist(root, "checkpoint", result, save)
        return result


def progress(root):
    summary = {"checkpoint": read_record(root, "checkpoint"), "attempts":{}, "unconfirmed":[]}
    origin = read_record(root, "origin")
    if "intake" in origin:
        summary["intake"] = origin["intake"]
    folder = record(root, "attempts/index").parent
    for path in folder.glob("*.json"):
        event = read_record(root, "attempts/" + path.stem)
        counts = summary["attempts"].setdefault(event["method"], {})
        outcome = event["outcome"]
        counts[outcome] = counts.get(outcome, 0) + 1
        if event["method"] != "image" and outcome in ("started", "uncertain"):
            summary["unconfirmed"].append({key:event[key] for key in ("method","output","at_ms")})
    for path in record(root, "images/index").parent.glob("*.json"):
        pending = read_record(root, "images/" + path.stem)
        if not pending.get("sha"):
            summary["unconfirmed"].append(dict(method="image", output=pending["output"],
                                                retry_image=pending["attempt"]))
    return summary


@contextmanager
def attempt(root, method, output, save):
    import uuid
    name = "attempts/" + uuid.uuid4().hex
    start = time.monotonic()
    data = dict(attempt=name.split("/")[-1], method=method, output=output, at_ms=int(time.time()*1000), outcome="started")
    persist(root, name, data, save)
    try:
        yield data
    except Exception as error:
        data["outcome"] = "stopped" if "stopped" in str(error) else "failed"
        if method == "image" and not isinstance(error, place_image.NoImage):
            outcome = getattr(error, "outcome", "uncertain")
            data["outcome"] = outcome if outcome in ("refused", "limit") else "uncertain"
        raise
    else:
        data["outcome"] = "complete"
    finally:
        data["elapsed_ms"] = int((time.monotonic()-start)*1000)
        persist(root, name, data, save)


def check_method(root, args):
    if "trace" not in args:
        return
    output = str(local(root, args["output"]).relative_to(root))
    for name in read_record(root, "checkpoint").get("slow_outputs", []):
        if name == output or (name.endswith("/") and output.startswith(name)):
            return
    raise ValueError("Use fast WebGL and omit trace. Only Stan can record a user's explicit slow choice for this output.")


def generate(root, args, media, active, save):
    prompt = args["generate"]
    transparent = args.get("transparent", False)
    names = args.get("references", [])
    if (not isinstance(prompt, str) or not prompt.strip() or not isinstance(transparent, bool)
            or not isinstance(names, list) or not all(isinstance(n, str) for n in names)
            or set(args) - {"obligation_id", "generate", "references", "transparent", "output", "retry_image"}):
        raise ValueError("give the image brief, optional project references and a new PNG output")
    out = local(root, args.get("output", ""))
    if out.suffix.lower() != ".png":
        raise ValueError("use a new PNG name for this image")
    refs = []
    for name in names:
        source = local(root, name)
        if source.suffix.lower() not in (".jpg", ".jpeg", ".png") or not source.is_file():
            raise ValueError("use PNG or JPEG references from this project")
        refs.append((".png", media.project_pixels(source, active)))
    # A lost reply is not proof that a paid operation failed. Serialize the
    # request across filenames and save its identity before turn/start.
    identity = digest(json.dumps([prompt, transparent, [hashlib.sha256(b).hexdigest() for _,b in refs]]))
    key = "images/" + identity
    with writing(root, ".richplace/" + key + ".json", active):
        # A new destination requests a distinct variation. Only an exact
        # replay can reuse a checked result. Pending work spans destinations.
        completed = "pictures/" + digest(identity + str(out.relative_to(root)))
        if out.exists():
            if read_record(root, completed).get("sha") == fingerprint(out):
                return [{"type":"text", "text":str(out)}, image(media.project_pixels(out, active, preview=True))]
            raise ValueError("use a new PNG name for this image")
        pending = read_record(root, key)
        if pending and args.get("retry_image") != pending["attempt"]:
            raise ValueError("Previous image request unresolved. Check " + pending["output"] +
                             " and the saved attempt with Stan before any retry.")
        if not pending and "retry_image" in args:
            raise ValueError("That image attempt is no longer pending.")
        out.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with attempt(root, "image", args["output"], save) as event:
            def submitting(thread):
                persist(root, key, dict(output=args["output"], thread=thread, attempt=event["attempt"]), save)
            try:
                data = place_image.generate(prompt, refs, transparent, active, submitting)
            except place_image.ImageError as error:
                if isinstance(error, place_image.NoImage) or error.outcome in ("refused", "limit"):
                    if read_record(root, key).get("attempt") == event["attempt"]:
                        record(root, key).unlink()
                raise
            if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("Codex returned no PNG")
            with tempfile.NamedTemporaryFile(dir=out.parent, suffix=".png") as temp:
                temp.write(data)
                temp.flush()
                preview = media.project_pixels(Path(temp.name), active, preview=True)
                active()
                # Never replace another maker's file if it appeared during generation.
                os.link(temp.name, local(root, args["output"]))
            persist(root, completed, dict(sha=hashlib.sha256(data).hexdigest()), save)
            record(root, key).unlink(missing_ok=True)
    return [{"type":"text", "text":str(out)}, image(preview)]


def fingerprint(path):
    if not path.is_file():
        raise ValueError("missing project input: " + path.name)
    with path.open("rb") as stream:
        return hash_stream(stream)


def hash_stream(stream):
    value = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024*1024), b""):
        value.update(chunk)
    return value.hexdigest()


def output_key(root, output):
    relative = str(local(root, output).relative_to(root))
    return "outputs/" + digest(unicodedata.normalize("NFD", relative.casefold()))


def clip_review(root, name, sha):
    """Bind a review to these exact clip bytes and the current source versions."""
    saved = read_record(root, output_key(root, name))
    if not saved:
        return None, []
    if saved["sha"] != sha:
        raise ValueError("clip changed, check and redraw " + name)
    current = {}
    for n in saved["inputs"]:
        path = local(root, n)
        current[n] = fingerprint(path) if path.exists() else None
    if current != saved["inputs"]:
        return digest(json.dumps([name, sha, current], sort_keys=True)), [n for n, h in current.items() if h is None]
    return None, []


def render(root, args, media, active, save, out):
    """Keep finished pieces across retries. Invalidate on input, settings or output changes."""
    join = args.get("join")
    if join:
        names = join
    else:
        names = list(dict.fromkeys(media.asset_names(args.get("assets", []))))
    textures = args.get("trace", {}).get("textures", [])
    if not isinstance(textures, list) or not all(isinstance(n, str) for n in textures):
        raise ValueError("trace.textures takes project file names")
    inputs = list(dict.fromkeys([*args.get("scripts", []), *names, *textures]))
    if out in (local(root, name) for name in inputs):
        raise ValueError("keep the source separate from the output")
    first, count = args.get("frame", 0), args.get("frames", 1)
    pieces = args.get("pieces")
    if pieces is not None and (join or out.suffix.lower() != ".mp4" or not isinstance(pieces, list)
            or not pieces or any(type(n) is not int or n <= 0 for n in pieces)
            or type(count) is not int or sum(pieces) != count or count > 180 * media.frame_rate(args.get("fps", 24))):
        raise ValueError("use positive piece lengths adding up to the film frame count within three minutes")

    def snapshot():
        result = {}
        for name in inputs:
            active()
            result[name] = fingerprint(local(root, name))
        return result

    hashes = snapshot()
    def check_clips():
        for name in join or []:
            active()
            version, _ = clip_review(root, name, hashes[name])
            if version and args.get("reviewed", {}).get(name) != version:
                raise ValueError("inputs changed, use look to review or redraw " + name)
    check_clips()
    spec = {k:args[k] for k in ("join","scripts","assets","frame","frames","fps","trace","pieces") if k in args}
    signature = digest(json.dumps([spec,hashes], sort_keys=True))
    key = output_key(root, args["output"])
    saved = read_record(root, key)
    if saved.get("signature") == signature and out.is_file() and saved["sha"] == fingerprint(out):
        return media.project_pixels(out, active, preview=True) if out.suffix.lower() == ".png" else None

    def publish(result, destination, receipt):
        active()
        check_method(root, args)
        if snapshot() != hashes:
            raise ValueError("source changed during production, reconcile the affected work before retrying")
        check_clips()
        data = dict(signature=signature, inputs=hashes, sha=fingerprint(result))
        active()
        os.replace(result, destination)
        persist(root, receipt, data, save)

    out.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root, prefix=".place-tmp-") as temp:
        result = Path(temp) / ("result" + out.suffix.lower())
        clips = []
        if join:
            clips = [local(root, n) for n in join]
        else:
            source = [local(root, n).read_text() for n in args["scripts"]]
            def encoded(n):
                active()
                return base64.b64encode(local(root, n).read_bytes()).decode()
            files = {n:encoded(n) for n in names}
            options = {"fps": args["fps"]} if "fps" in args else {}
            if "trace" in args:
                options["trace"] = {k:v for k,v in args["trace"].items() if k != "textures"}
                if textures:
                    if any(Path(n).suffix.lower() not in (".png",".jpg",".jpeg") for n in textures):
                        raise ValueError("use PNG or JPEG textures from this project")
                    options["textures"] = {n:encoded(n) for n in textures}
            method = "trace" if "trace" in options else "webgl"
            for length in pieces or [count]:
                active()
                check_method(root, args)
                if pieces:
                    part = "pieces/" + digest(json.dumps([key,signature,first,length]))
                    path = record(root, part).with_suffix(".mp4")
                    clips.append(path)
                    if path.is_file() and read_record(root,part).get("sha") == fingerprint(path):
                        first += length
                        continue
                    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                with attempt(root, method, args["output"], save) as event:
                    event.update(frame=first, frames=length)
                    media.draw(source, files, first, length, result, active, **options)
                    if pieces:
                        publish(result, path, part)
                        first += length
                    else:
                        preview = media.project_pixels(result, active, preview=True) if result.suffix == ".png" else None
                        publish(result, local(root, args["output"]), key)
                        return preview
        with attempt(root, "join", args["output"], save):
            media.join(clips, result, active)
            publish(result, local(root, args["output"]), key)
    return None


def collection(root, args, active, save):
    """An explicit selection. Never sweep a project folder into a delivery."""
    import zipfile
    names = args["collection"]
    if (not isinstance(names, list) or not names or not all(isinstance(n, str) for n in names)
            or set(args) - {"obligation_id", "collection", "output"}):
        raise ValueError("select individual checked files and a ZIP name")
    with writing(root, args.get("output",""), active) as out:
        if out.suffix.lower() != ".zip":
            raise ValueError("use a ZIP output")
        selection = {}
        seen = set()
        for name in names:
            path = local(root, name)
            key = unicodedata.normalize("NFD", path.name.casefold())
            if (not path.is_file() or out == path or key in seen or "\\" in name
                    or any(p.startswith(".") for p in Path(name).parts)):
                raise ValueError("select distinct finished files with unique visible names")
            seen.add(key)
            selection[path] = fingerprint(path)
            active()
        receipt = "collections/" + digest(str(out.relative_to(root)))
        files = {str(k.relative_to(root)):v for k,v in selection.items()}
        previous = read_record(root, receipt)
        if out.exists():
            if previous.get("files") != files or previous.get("sha") != fingerprint(out):
                raise ValueError("keep the earlier delivery and choose a new ZIP name")
        else:
            out.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=root, prefix=".place-tmp-") as temp:
                path = Path(temp)/"checked.zip"
                with zipfile.ZipFile(path, "w") as archive:
                    for source in selection:
                        active()
                        archive.write(source, source.name)
                with zipfile.ZipFile(path) as archive:
                    for source, expected in selection.items():
                        active()
                        with archive.open(source.name) as stream:
                            if hash_stream(stream) != expected or fingerprint(source) != expected:
                                raise ValueError("the selection changed while collecting files")
                persist(root, receipt, dict(files=files, sha=fingerprint(path)), save)
                active()
                os.replace(path, local(root, args["output"]))
        return [{"type":"text","text":str(path)} for path in (root, out)] + [
            {"type":"text","text":json.dumps([p.name for p in selection], ensure_ascii=False)}]


def work(root, state, thread, args, media, active, save):
    active()
    if root.is_symlink():
        raise ValueError("redirected project")
    root.mkdir(mode=0o700, exist_ok=True)
    blocks = [{"type":"text", "text":str(root)}]
    if "collection" in args:
        return collection(root, args, active, save)
    if args.get("progress"):
        return blocks + [{"type":"text", "text":json.dumps(progress(root), ensure_ascii=False)}]
    if "trace" in args and ("generate" in args or args.get("join") or not args.get("scripts")
                            or not isinstance(args["trace"], dict)):
        raise ValueError("trace needs scene scripts and a settings object")
    check_method(root, args)
    if "generate" in args:
        with writing(root, args.get("output", ""), active):
            return blocks + generate(root, args, media, active, save)
    if args.get("starter"):
        source = Path(media.__file__).parent / "starter"
        for file in source.glob("*.js"):
            with writing(root, file.name, active) as dest:
                if not dest.exists():
                    write(dest, file.read_bytes(), active)
    for name, source in args.get("photos", {}).items():
        import_photo(root, state, thread, name, source, media, active)
    if args.get("stock"):
        for name, files in media.library(args["stock"], active).items():
            for filename, data in files.items():
                with writing(root, f"{name}/{filename}", active) as dest:
                    write(dest, data, active)
    if args.get("scripts") or args.get("join"):
        with writing(root, args["output"], active) as out:
            preview = render(root, args, media, active, save, out)
        blocks.append({"type":"text", "text":str(out)})
        if preview is not None:
            blocks.append(image(preview))
    if args.get("look"):
        path = local(root, args["look"])
        if path.suffix.lower() == ".pdf":
            pixels = media.pdf_page(path, args.get("page", 1), args.get("dpi", 144), active)
            if "output" in args:
                with writing(root, args["output"], active) as dest:
                    if dest.suffix.lower() != ".png":
                        raise ValueError("use PNG for a plan sheet")
                    write(dest, pixels, active)
                    pixels = media.project_pixels(dest, active, preview=True)
            blocks.append(image(pixels))
        elif path.suffix.lower() == ".mp4":
            pixels, detail = media.look(path, args.get("frame", 0), args.get("frames", 1), active)
            try:
                version, missing = clip_review(root, args["look"], fingerprint(path))
            except (OSError, ValueError):
                detail += "\nCannot verify this clip against the project. Check the source before assembly."
            else:
                if version:
                    if missing:
                        detail += "\nMissing original sources: " + json.dumps(missing)
                    detail += "\nInputs changed. If the footage still matches, join with reviewed " + json.dumps({args["look"]:version})
            blocks.extend(({"type":"text", "text":detail}, image(pixels)))
        else:
            blocks.append(image(media.photo_pixels(path, active), "jpeg"))
    if len(blocks) == 1:
        names = sorted(str(p.relative_to(root)) for p in root.rglob("*") if p.is_file() and not p.is_symlink() and ".richplace" not in p.parts
                       and not p.relative_to(root).parts[0].startswith(".place-tmp-"))
        blocks.append({"type":"text", "text":"\n".join(names) or "Empty project"})
    active()
    return blocks


def image(data, kind="png"):
    return {"type":"image", "mimeType":"image/" + kind, "data":base64.b64encode(data).decode()}


def draw(folder, state, thread, obligation, args, media, active, save):
    start = time.monotonic()
    stage = "produce" if args.get("join") or args.get("scripts") else "draw"
    if "generate" in args:
        stage = "image"
    outcome = "failed"
    try:
        result = work(folder / ("place-" + digest(obligation)), state, thread, args, media, active, save)
        outcome = "ok"
        return result
    except place_image.ImageError as error:
        outcome = error.outcome
        raise
    except ValueError as error:
        if "stopped" in str(error):
            outcome = "stopped"
        raise
    finally:
        try:
            save(state / ("place-" + stage + ".json"),
                 dict(stage=stage, outcome=outcome, at_ms=int(time.time()*1000),
                      elapsed_ms=int((time.monotonic()-start)*1000)))
        except (OSError, ValueError):
            pass


FILES = {"type":"object", "additionalProperties":{"type":"string"}}
NAMES = {"type":"array", "items":{"type":"string"}}
CHECKPOINT = {
    "stage":{"type":"string"}, "checked":{"type":"string"}, "next":{"type":"string"},
    "brief":{"type":"string","description":"Decisions, permissions and current versions or their project file."},
    "slow_outputs":{**NAMES, "description":"Only on explicit user choice. Exact project outputs or dedicated subfolders ending in /. An empty list restores fast rendering everywhere."}}
DRAW = {"name":"place_draw",
        "description":"Shared RichPlace folder. Generate or edit a PNG with Codex using authorized references. Draw Three.js scripts to PNG or MP4, join clips or look at actual frames. See richplace/PRODUCTION.md.",
        "inputSchema":{"type":"object", "properties":{
            "obligation_id":{"type":"string", "description":"Assignment for an independent session."},
            "collection":{**NAMES,"description":"Explicit checked project files to package privately into a new ZIP output. Unique visible filenames. Use a separate call."},
            "checkpoint":{"type":"object","description":"Stan only. Save actual progress and update the assignment. Omitted optional fields stay unchanged.",
                          "properties":CHECKPOINT,"required":["stage","checked","next"],"additionalProperties":False},
            "progress":{"type":"boolean","description":"Read the saved checkpoint, tool counts and outstanding attempts. Reconcile with inspect before retrying."},
            "continue_from":{"type":"string", "description":"For Stan. On a user request to revise or resume, copy a finished, failed or stopped project from this conversation into the empty new assignment before dispatch."},
            "generate":{"type":"string", "description":"Visual brief sent to OpenAI through Codex. Give a fresh PNG output."},
            "retry_image":{"type":"string","description":"Stan only. After reconciliation use the pending attempt ID from progress to authorize one replacement for an uncertain image request."},
            "references":NAMES, "transparent":{"type":"boolean"},
            "starter":{"type":"boolean"}, "photos":FILES, "stock":NAMES,
            "scripts":NAMES, "assets":NAMES, "frame":{"type":"integer"}, "frames":{"type":"integer"},
            "pieces":{"type":"array","items":{"type":"integer","minimum":1},"description":"Optional frame counts totaling frames for an expensive MP4. Reissue unchanged to reuse verified pieces."},
            "fps":{"description":"Frames per second as a positive number or fraction such as 30000/1001.",
                   "anyOf":[{"type":"number"},{"type":"string"}]},
            "page":{"type":"integer","description":"Page of the imported PDF, starting at 1."},
            "dpi":{"type":"integer","description":"Resolution for rendering the selected PDF page."},
            "trace":{"type":"object", "description":"Omit for fast WebGL (default). Any object requests slower Metal path tracing with trace.js and requires a matching checkpoint approval. Use only for outputs the user explicitly selected for slower rendering. Optional width, height, samples, warm, cell, textures (image names) and lighting state. See PRODUCTION.md."},
            "reviewed":{**FILES,"description":"For join only. Map clips independently checked after source changes to their review IDs from look."},
            "output":{"type":"string"}, "join":NAMES, "look":{"type":"string"}
        }}}
