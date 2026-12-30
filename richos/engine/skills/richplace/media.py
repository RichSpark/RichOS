"""A single data-only scene drives the matched views and the final cut."""
from decimal import Decimal, InvalidOperation
import json
import math
import os
import re
import subprocess
import time


def require(ok, message):
    if not ok:
        raise ValueError(message)


def words(obj, field, length=1200):
    value = obj.get(field)
    require(isinstance(value, str) and value.strip() and len(value) <= length and
            all(c.isprintable() for c in value), "invalid " + field)
    return value.strip()


def narrative(obj, field):
    # The source already has an overall size bound. Accept the author's
    # paragraphs or separate notes without changing structured price fields.
    notes = obj.get(field)
    if isinstance(notes, str):
        notes = [notes]
    require(isinstance(notes, list) and notes and all(
        isinstance(note, str) and note.strip() and
        all(c.isprintable() or c in "\r\n\t" for c in note) for note in notes
    ), field + " must be nonempty text or a list of text notes")
    return "\n".join(note.strip() for note in notes)


def money(raw):
    try:
        value = Decimal(str(raw))
    except InvalidOperation as exc:
        raise ValueError("invalid price") from exc
    require(value.is_finite() and 0 <= value <= 10**11 and value.as_tuple().exponent >= -4,
            "price must be a nonnegative amount")
    return value


def shopping(plan):
    limit = money(plan["budget"]) if plan.get("budget") is not None else None
    lines, details, options = [], [], {}
    unpriced = False
    rows = plan.get("actions")
    require(isinstance(rows, list) and rows, "need prioritized actions")
    priced = any(row.get("action") == "Buy" or "price" in row or "estimate" in row for row in rows)
    if priced or limit is not None:
        currency = words(plan, "currency", 3)
        require(re.fullmatch("[A-Z]{3}", currency), "give the currency")
    total = Decimal(0)
    for index, row in enumerate(rows, 1):
        kind = words(row, "action")
        require(kind in ("Keep", "Move", "Change", "Buy", "Optional"), "invalid action")
        line = f"{index}. {kind}  {narrative(row, 'what')}"
        if "estimate" in row or "choice" in row:
            require(kind == "Optional" and "estimate" in row and "price" not in row
                    and row.get("currency") == currency, "give estimates separately in the plan currency")
            estimate = money(row["estimate"])
            group = words(row, "choice") if "choice" in row else index
            options.setdefault(group, []).append(estimate)
            line += f" · estimated {currency} {estimate}"
            if "choice" in row:
                line += f" · choose one for {group}"
        elif kind == "Optional":
            unpriced = True
        if kind == "Buy" or "price" in row:
            require(kind != "Optional", "keep uncertain options outside the total")
            quantity = row.get("quantity")
            require(type(quantity) is int and 1 <= quantity <= 10000, "invalid quantity")
            price = money(row["price"])
            require(row.get("fits") is True and row.get("available") is True and
                    row.get("currency") == currency, "exclude unverified fit, currency or availability")
            total += quantity * price
            line += (f"\n   {quantity} × {currency} {price} each · {words(row, 'dimensions')}"
                     f"\n   {words(row, 'source')} · available when checked {words(row, 'checked')}")
        if "details" in row:
            details.append(f"{index}. {narrative(row, 'details')}")
        lines.append(line)
    require(limit is None or total <= limit, "recommendation exceeds the furnishing budget")
    summary = []
    if options:
        low = total + sum(min(group) for group in options.values())
        high = total + sum(max(group) for group in options.values())
        amount = str(low) if low == high else f"{low} to {high}"
        summary.append(f"With priced options, estimated   {currency} {amount}")
        if limit is not None and high > limit:
            summary.append("Some options exceed the budget." if low <= limit else
                           "The estimated combination exceeds the budget.")
    if priced and (total or not (options or unpriced)):
        summary.append(f"Confirmed items   {currency} {total}")
    elif options or (unpriced and limit is not None):
        summary.append("No purchases confirmed.")
    if unpriced and (priced or limit is not None):
        summary.append("Unpriced options are extra. The full cost is unknown.")
    if limit is not None:
        summary.append(f"Budget   {currency} {limit}")
    if "first" in plan:
        summary.extend(["", "Check first", narrative(plan, "first")])
    lines = summary + ([""] if summary else []) + [narrative(plan, "idea"), ""] + lines
    lines.extend(["", "Assumptions", narrative(plan, "assumptions"), "",
                  "Excluded", narrative(plan, "excluded")])
    if details:
        lines.extend(["", "Details by item", *details])
    if priced:
        lines.extend(["", "Check measurements and prices before ordering. This is a design proposal."])
    return "\n".join(lines) + "\n"


def number(n, low, high):
    return type(n) in (float, int) and low <= n <= high and math.isfinite(n)


def vector(v, low=-10000, high=10000):
    require(isinstance(v, list) and len(v) == 3 and all(number(n, low, high) for n in v),
            "use three bounded coordinates in metres")


def camera(view):
    require(number(view.get("shift", 0), -1, 1), "invalid camera shift")
    vector(view["eye"])
    vector(view["at"])
    require(math.dist(view["eye"], view["at"]) > 0.01, "camera has no direction")
    require(number(view.get("fov", 48), 12, 100), "invalid lens")


def extent(obj):
    # Conservative world-axis half extents of an XYZ-rotated local box.
    x, y, z = map(math.radians, obj.get("rotation", [0, 0, 0]))
    a, b, c = math.cos(x), math.cos(y), math.cos(z)
    d, e, f = math.sin(x), math.sin(y), math.sin(z)
    basis = [[b*c, -b*f, e], [a*f + d*e*c, a*c - d*e*f, -d*b],
             [d*f - a*e*c, d*c + a*e*f, a*b]]
    return [sum(abs(k) * width / 2 for k, width in zip(row, obj["size"])) for row in basis]


def crosses(a, b, center, radii):
    # Segment against the obstacle expanded by the moving envelope. An open
    # interval permits exact contact with a supporting surface.
    start, end = 0, 1
    for u, v, p, r in zip(a, b, center, radii):
        if u == v:
            if abs(u - p) >= r:
                return False
            continue
        t0, t1 = (p - r - u) / (v - u), (p + r - u) / (v - u)
        start = max(start, min(t0, t1))
        end = min(end, max(t0, t1))
        if start >= end:
            return False
    return True


def clearances(scene):
    objects = {o["id"]: o for o in scene["objects"]
               if o.get("state") != "before" and o["shape"] != "light"}
    trials = scene.get("tests", [])
    require(isinstance(trials, list), "expected use tests")
    tasks = set()
    bounds = {name: extent(o) for name, o in objects.items()}
    results = []
    for trial in trials:
        task = words(trial, "task", 160)
        require(task not in tasks, "duplicate use test")
        tasks.add(task)
        # Fit the actual proposed item, including its installed position. A
        # hand-drawn envelope elsewhere cannot stand in for this measurement.
        item = trial.get("item")
        if item is not None:
            require(isinstance(item, str) and item in objects, "test a visible proposed item")
            require("size" not in trial and "moving" not in trial,
                    "item tests use the item's own dimensions and exclude only itself")
            trial = dict(trial, size=[2 * r for r in bounds[item]], moving=[item],
                         path=[objects[item]["position"], *trial.get("path", [])])
        path = trial["path"]
        require(isinstance(path, list) and path, "give an occupied position or a route")
        for point in path:
            vector(point)
        vector(trial["size"], .0001)
        moving = set(trial.get("moving", []))
        require(moving <= objects.keys(), "unknown moving part in " + task + ": " +
                ", ".join(str(name)[:96] for name in list(moving - objects.keys())[:4]))
        margin = trial.get("uncertainty", 0)
        require(number(margin, 0, 100), "invalid measurement range")
        collisions = []
        segments = list(zip(path, path[1:] or path))
        for name, obj in objects.items():
            if name in moving:
                continue
            radii = [r + m / 2 + margin for r, m in zip(bounds[name], trial["size"])]
            if any(crosses(a, b, obj["position"], radii)
                   for a, b in segments):
                collisions.append(name)
        results.append({"task": task, "conflicts": collisions, "uncertainty_m": margin})
        if item is not None:
            results[-1]["item"] = item
    return results


def check_placements(actions, checks):
    verified = {test["item"] for test in checks if test.get("item") and not test["conflicts"]}
    purchased = set()
    for action in actions:
        if action.get("action") not in ("Buy", "Move"):
            continue
        ids = action.get("objects")
        require(isinstance(ids, list) and ids and all(isinstance(i, str) and i in verified for i in ids),
                "each purchase or move needs its own measured scene item in objects")
        require(len(set(ids)) == len(ids), "do not count one item twice")
        if action["action"] == "Buy":
            require(len(ids) == action.get("quantity"), "check the placement of each unit purchased")
            require(purchased.isdisjoint(ids), "one scene item appears in two purchases")
            purchased.update(ids)


def shot_frames(shot):
    # Match the renderer's Math.round for positive durations, including ties.
    return math.floor(shot["seconds"] * 24 + .5)


def validate(inputs):
    scene = inputs["scene"]
    camera(scene["view"])
    if "daylight" in scene:
        sun = scene["daylight"]
        require(isinstance(sun, dict), "daylight requires a direction and shadow area")
        vector(sun.get("target"))
        vector(sun.get("direction"))
        require(sun["direction"][1] > 0 and number(sun.get("span"), .1, 5000),
                "point from the subject toward the sky and include the lit area")
        require(number(sun.get("power", 2.4), 0, 100) and number(sun.get("ambient", 1.9), 0, 20)
                and number(sun.get("exposure", 1.1), .01, 20), "invalid daylight intensity")
        if "color" in sun:
            require(re.fullmatch("#[0-9a-fA-F]{6}", words(sun, "color")), "invalid daylight color")
    # Evidence stays in the size-bounded source file. It never reaches the
    # renderer. Longer descriptions and paragraph breaks preserve uncertainties.
    evidence = scene.get("evidence")
    require(isinstance(evidence, str) and evidence.strip() and
            all(c.isprintable() or c in "\r\n\t" for c in evidence),
            "scene evidence must be nonempty text without control characters")
    seen = set()
    require(0 < len(scene["objects"]) <= 900, "invalid scene complexity")
    for obj in scene["objects"]:
        name = words(obj, "id", 96)
        require(name not in seen, "duplicate object identity")
        seen.add(name)
        require(obj.get("shape") in ("box", "ball", "cylinder", "panel", "light", "cone",
                                   "sofa", "armchair", "bed", "table", "desk", "chair", "shelf", "rug", "curtain", "reading-lamp", "plant", "print"),
                "unknown shape")
        vector(obj["size"], .0001)
        vector(obj["position"])
        vector(obj.get("rotation", [0, 0, 0]), -360, 360)
        require(obj.get("state", "both") in ("before", "after", "both"), "unknown object state")
        require(re.fullmatch("#[0-9a-fA-F]{6}", words(obj, "color")), "invalid color")
        if "asset" in obj:
            require(isinstance(obj["asset"], str) and obj["shape"] != "light", "invalid model name")
        if "surface" in obj:
            require(obj["surface"] in ("oak_wood_planks", "plank_flooring_03"), "invalid surface")
            tile = obj.get("tile", [1, 1])
            require(len(tile) == 2 and all(number(n,.01,100) for n in tile), "invalid material scale")
        for key in ("trim", "accent", "tint"):
            if key in obj:
                require(re.fullmatch("#[0-9a-fA-F]{6}", words(obj, key)), "invalid trim or accent")
        require(obj.get("finish", "paint") in ("paint", "wood", "cloth", "metal", "glass", "stone", "herringbone"),
                "invalid material")
        if obj.get("finish") == "herringbone":
            require(obj["shape"] == "box" and "surface" not in obj
                    and number(obj.get("boardWidth", .075), .01, .5), "use herringbone on a floor box")
        if obj["shape"] == "light":
            require(number(obj.get("power"), 0, 5000), "invalid lamp intensity")
    require(sum(o["shape"] == "light" for o in scene["objects"]) <= 12, "too many lamps")
    for state in ("before", "after"):
        require(any(o.get("state", "both") in ("both", state) and o["shape"] != "light"
                    for o in scene["objects"]), "missing comparison geometry")
    if inputs["mode"] not in ("storyboard", "animatic", "style", "motion", "film"):
        return 0
    board = inputs["mode"] == "storyboard"
    if board:
        narrative(inputs["cut"], "idea")
        require(not {"seconds","duration","runtime"} & inputs["cut"].keys(), "storyboard is untimed")
    shots = inputs["cut"]["shots"]
    require(isinstance(shots, list) and shots, "give the visual sequence")
    frames = 0
    for shot in shots:
        camera(shot["from"])
        camera(shot["to"])
        if board:
            require(not {"seconds","duration","runtime"} & shot.keys(), "storyboard is untimed")
            narrative(shot, "purpose")
            require(set(shot.get("focus", [])) <= seen, "show the real subjects")
        else:
            # Interpolation needs the starting and ending frames. The native
            # renderer bounds the entire export, independent of its edit.
            require(number(shot["seconds"], 0, 4320 / 24) and shot_frames(shot) >= 2,
                    "use at least two frames within the export range")
            frames += shot_frames(shot)
        require(shot.get("state", "after") in ("before", "after"), "invalid shot state")
        require(isinstance(shot.get("moves", []), list), "list the movements")
        if "label" in shot:
            words(shot, "label", 52)
        for motion in shot.get("moves", []):
            require(motion["id"] in seen, "missing animated object")
            vector(motion["delta"])
    require(frames <= 4320, "simplify the film to at most three minutes")
    return frames

def wait(proc, active, seconds):
    end = time.monotonic() + seconds
    while True:
        active()
        require(time.monotonic() < end, "media operation timed out")
        try:
            require(proc.wait(timeout=1) == 0, "media operation failed")
            return
        except subprocess.TimeoutExpired:
            continue


def stop(proc):
    if proc is not None and proc.poll() is None:
        proc.kill()
        proc.wait()


"""Only catalogue identifiers reach the downloader. The renderer stays offline."""
def library(scene, active, fetch=False):
    import base64
    import hashlib
    from pathlib import Path
    import tempfile
    from urllib.request import HTTPRedirectHandler, Request, build_opener

    names = {obj[key] for obj in scene["objects"] for key in ("asset", "surface") if key in obj}
    if "sky" in scene:
        require(scene["sky"] == "spruit_sunrise", "invalid sky")
        names.add(scene["sky"])
    if not names:
        return {}
    catalog = json.loads(Path(__file__).with_name("sources.json").read_text())
    require(names <= catalog.keys(), "unknown Poly Haven model")
    require(sum(v[1] for k in names for v in catalog[k].values()) <= 16000000, "use fewer models per scene")
    root = Path(os.environ["RICHOS_APP_STATE"]) / "place-library"
    require(root.is_absolute() and not root.is_symlink(), "invalid model library")
    root.mkdir(mode=0o700, exist_ok=True)
    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    assets = {}
    for name in sorted(names):
        group = {}
        for file, (source, size, sha) in catalog[name].items():
            active()
            require(source.startswith("https://dl.polyhaven.org/file/ph-assets/") and
                    re.fullmatch("[0-9a-f]{64}", sha) and 0 < size < 8000000, "invalid library entry")
            path = root / sha
            require(not path.is_symlink(), "redirected model")
            if not path.exists():
                require(fetch, "model unavailable locally. Ask Rich about the public asset download or use a built-in shape")
                request = Request(source, headers={"User-Agent":"RichOS/1 (https://github.com/RichSpark/RichOS; interior rendering)"})
                with build_opener(NoRedirect).open(request, timeout=25) as response:
                    data = response.read(size + 1)
                require(len(data) == size and hashlib.sha256(data).hexdigest() == sha, "invalid downloaded model")
                active()
                with tempfile.NamedTemporaryFile(dir=root, delete=False) as stream:
                    stream.write(data)
                os.replace(stream.name, path)
            require(path.is_file() and path.stat().st_size == size, "unexpected model size")
            data = path.read_bytes()
            require(hashlib.sha256(data).hexdigest() == sha, "model changed after download")
            group[file] = json.loads(data) if file == "model.gltf" else base64.b64encode(data).decode("ascii")
        assets[name] = group
    return assets


def photo_pixels(source):
    """Decode locally and hand the canvas only a bounded image, never a URL."""
    import base64
    import tempfile
    from pathlib import Path

    with tempfile.TemporaryDirectory(dir=os.environ["RICHOS_APP_STATE"]) as directory:
        scaled = Path(directory) / "image.jpg"
        result = subprocess.run(["/usr/bin/sips", "--resampleHeightWidthMax", "1920",
                                 "--setProperty", "format", "jpeg", str(source), "--out", str(scaled)],
                                timeout=30, capture_output=True)
        require(result.returncode == 0 and scaled.is_file(), "cannot decode the existing photo")
        return base64.b64encode(scaled.read_bytes()).decode("ascii")


def frames(build, inputs, count, active):
    binary = os.environ.get("RICHOS_RESOURCE_READER")
    require(binary and os.path.isabs(binary), "installed RichPlace renderer unavailable")
    data = {k: v for k, v in inputs.items() if k in ("scene", "mode", "cut")}
    data["frames"] = count
    if inputs.get("selection") is not None:
        data["selection"] = inputs["selection"]
    data["assets"] = library(inputs["scene"], active)
    data["scene"] = {k: v for k, v in data["scene"].items() if k in ("objects", "view", "daylight")}
    # Photo bytes are private comparison material only. Never use them in
    # a film or pass their filesystem location into the renderer.
    view = data["scene"]["view"] = dict(data["scene"].get("view", {}))
    view.pop("photo", None)
    view.pop("photo_sha256", None)
    if not count and inputs.get("original"):
        data["original"] = photo_pixels(inputs["original"])
        active()
    process = encoder = None
    draft = inputs.get("mode") == "animatic"
    film = "Animatic.mp4" if draft else "Film.mp4"
    board = inputs.get("mode") == "storyboard"
    still = board or inputs.get("mode") == "style"
    if board:
        film = f"Board-{inputs['selection'][0]+1:03d}.png"
    elif still:
        film = f"Style-{inputs['selection'][0]:04d}.png"
    elif inputs.get("mode") == "motion":
        film = "MotionTest.mp4"
    output = build / (film if count else "Comparison.png")
    try:
        process = subprocess.Popen([binary, "--render-richplace"], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        with process.stdin:
            process.stdin.write(json.dumps(data, allow_nan=False).encode())
        command = ["nice", "-n", "10", "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror",
                   "-threads", "2", "-f", "image2pipe", "-framerate", "24", "-c:v", "png",
                   "-i", "pipe:0", "-map_metadata", "-1", "-an"]
        if count and not still:
            command.extend(["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "2M" if draft else "18M",
                            "-pix_fmt", "yuv420p", "-movflags", "+faststart"])
        else:
            command.extend(["-frames:v", "1", "-c:v", "copy", "-f", "image2"])
        encoder = subprocess.Popen([*command, str(output)], stdin=process.stdout,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        process.stdout.close()
        wait(process, active, 60 + count * 3)
        wait(encoder, active, 90)
    finally:
        stop(encoder)
        stop(process)
    # Decode the actual file from start to finish. Timing and decode integrity
    # are separate from the specialists' review of content and perceived motion.
    probe = subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-show_entries",
                            "stream=nb_read_frames,width,height,codec_name,avg_frame_rate",
                            "-of", "json", str(output)], timeout=120, check=True, capture_output=True)
    streams = json.loads(probe.stdout)["streams"]
    require(not probe.stderr and len(streams) == 1, "unexpected streams or decode errors")
    stream = streams[0]
    moving = count and not still
    dimensions = (640, 360) if draft else (1920, 1080)
    if board:
        dimensions = (1920, 360)
    require(int(stream["nb_read_frames"]) == (count or 1) and
            stream["codec_name"] == ("h264" if moving else "png") and
            (stream["width"], stream["height"]) == (dimensions if count else (2560, 720))
            and (not moving or stream["avg_frame_rate"] == "24/1"), "incomplete or wrong export")
    return output.name




def direction(eye, target):
    distance = math.dist(eye, target)
    if distance < .01:
        raise ValueError("the camera crosses its target")
    return [(b - a) / distance for a, b in zip(eye, target)]


def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


def interpolate(a, b, t):
    return [x + (y - x) * t for x, y in zip(a, b)]


def coverage(eye, axis, position, size, fov):
    # Conservative bounding sphere. Occlusion must be checked in the export.
    offset = [p - e for p, e in zip(position, eye)]
    depth = dot(axis, offset)
    if depth <= 0:
        return 0
    half = depth * math.tan(math.radians(fov / 2))
    horizontal = [-axis[2], 0, axis[0]]
    length = math.hypot(*horizontal)
    horizontal = [v / length for v in horizontal] if length else [1, 0, 0]
    x = dot(offset, horizontal)
    y = math.sqrt(max(0, dot(offset, offset) - depth**2 - x**2))
    radius = math.hypot(*size) / 2
    if abs(x) > half * 16 / 9 + radius or y > half + radius:
        return 0
    return min(1, radius / half)


def analyse(scene, shots):
    objects = {o["id"]: o for o in scene["objects"]}
    rows = []
    frame = 0
    previous = {}
    for shot in shots:
        count = shot_frames(shot)
        a, b = shot["from"], shot["to"]
        moves = {m["id"]: m["delta"] for m in shot.get("moves", [])}
        subjects = shot.get("focus", [])
        if len(subjects) > 12 or not set(subjects) <= objects.keys():
            raise ValueError("identify the actual subjects of each shot")
        sizes = {name: [] for name in subjects}
        row = {"first_frame": frame, "frames": count, "max_m_s": 0, "max_m_s2": 0,
               "max_degrees_s": 0, "longest_hold": 0, "max_step_m": 0,
               "cut_position_changes": [], "inspect_frames": [frame]}
        hold = 0
        prior_eye = prior_axis = velocity = None
        visible = {name: obj for name, obj in objects.items()
                   if obj.get("state", "both") in ("both", shot.get("state", "after"))}
        for i in range(count):
            f = i / (count - 1)
            t = f * f * (3 - 2 * f)
            eye = interpolate(a["eye"], b["eye"], t)
            axis = direction(eye, interpolate(a["at"], b["at"], t))
            lens = a.get("fov", 48) + (b.get("fov", 48) - a.get("fov", 48)) * t
            positions = {}
            step = 0
            for name in (visible if i == 0 or i == count - 1 else moves.keys() | sizes.keys()):
                if name not in visible:
                    continue
                o = visible[name]
                p = o["position"]
                if name in moves:
                    p = [v + d * t for v, d in zip(p, moves[name])]
                positions[name] = p
                if name in previous:
                    delta = math.dist(previous[name], p)
                    if i == 0 and delta > .001:
                        row["cut_position_changes"].append(name)
                    step = max(step, delta)
                if name in sizes:
                    sizes[name].append(coverage(eye, axis, p, o["size"], lens))
            if i:
                v = [(x - y) * 24 for x, y in zip(eye, prior_eye)]
                speed = math.hypot(*v)
                turn = math.degrees(math.acos(max(-1, min(1, dot(prior_axis, axis))))) * 24
                acceleration = 24 * math.dist(v, velocity) if velocity else 0
                hold = hold + 1 if speed < .005 and step < .001 and turn < .1 and abs(lens - last_lens) < .01 else 0
                for field, value in (("max_m_s", speed), ("max_degrees_s", turn),
                                     ("max_m_s2", acceleration), ("max_step_m", step),
                                     ("longest_hold", hold / 24)):
                    if value > row[field]:
                        row[field] = value
                        row[field + "_frame"] = frame
                velocity = v
            prior_eye, prior_axis, previous, last_lens = eye, axis, positions, lens
            frame += 1
        row["inspect_frames"] += sorted(set(v for k, v in row.items() if k.endswith("_frame")))
        row["projected_bounds_before_occlusion"] = {
            name: dict(seconds=sum(x > 0 for x in values) / 24, max_screen_height=max(values, default=0))
            for name, values in sizes.items()}
        rows.append(row)
    return rows


def playback(build, rows, active):
    """Decode the export at native speed and measure against its media clock."""
    import tempfile
    film = build / "Film.mp4"
    count = rows[-1]["first_frame"] + rows[-1]["frames"]
    probe = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                            "frame=best_effort_timestamp_time", "-of", "json", str(film)],
                           timeout=120, capture_output=True, check=True)
    times = [float(f["best_effort_timestamp_time"]) for f in json.loads(probe.stdout)["frames"]]
    require(len(times) == count and all(abs(t - i/24) < .001 for i, t in enumerate(times)),
            "unexpected playback timestamps")
    # -re follows the source clock. Preserve discontinuities rather than
    # letting the decoder duplicate or drop pictures to force a cadence.
    command = ["nice", "-n", "10", "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror",
               "-threads", "2", "-re", "-i", str(film), "-an", "-vf", "scale=96:54:flags=area",
               "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo", "pipe:1"]
    metrics = []
    size = 96 * 54
    with tempfile.TemporaryFile(dir=build) as stream:
        proc = subprocess.Popen(command, stdout=stream, stderr=subprocess.DEVNULL)
        try:
            wait(proc, active, 120 + count/24)
        finally:
            stop(proc)
        require(stream.tell() == size * count, "unexpected decoded frame count")
        stream.seek(0)
        previous = None
        for t in times:
            pixels = stream.read(size)
            change = sum(abs(a-b) for a,b in zip(pixels,previous)) / size if previous else 0
            metrics.append((t, round(sum(pixels)/size,2), round(change,2)))
            previous = pixels
    trace = playback_report(rows, metrics)
    (build / "Playback.json").write_text(json.dumps(trace), encoding="utf-8")


def playback_report(rows, metrics):
    # Compare consecutive decoded images inside each shot. An intentional cut
    # is a boundary to inspect, not a camera speed measurement.
    events = []
    for shot in rows:
        first = shot["first_frame"]
        end = first + shot["frames"]
        inside = range(first+1, end)
        change = lambda i: metrics[i][2]
        brightness = lambda i: abs(metrics[i][1] - metrics[i-1][1])
        freeze = longest = 0
        hold = first
        for i in inside:
            freeze = freeze + 1 if change(i) <= .05 else 0
            if freeze > longest:
                longest, hold = freeze, i-freeze
        events.append(dict(first=first, last=end-1, largest_step=max(inside, key=change),
                           brightness_step=max(inside, key=brightness),
                           hold_start=hold, held_intervals=longest))
    return dict(method="local 1x decoded luminance analysis", frames=len(metrics),
                fps=24, shots=events,
                columns=["seconds", "mean_luma", "mean_absolute_step"], samples=metrics)


def review_material(build, rows, active, movie="Film.mp4"):
    # One sheet per second. The last sheet is padded only after the last
    # decoded frame. Keep the frame count so no tail or cut is skipped.
    (build / "Motion.json").write_text(json.dumps(rows, indent=2), encoding="utf-8")
    command = ["nice", "-n", "10", "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror",
               "-threads", "2", "-i", str(build / movie), "-an", "-vf",
               "scale=256:144,tile=4x6", "-fps_mode", "vfr", "-q:v", "3",
               str(build / "Review-%03d.jpg")]
    proc = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        wait(proc, active, 180)
    finally:
        stop(proc)
    count = rows[-1]["first_frame"] + rows[-1]["frames"]
    require(all((build / f"Review-{i+1:03d}.jpg").is_file() for i in range((count+23)//24)),
            "missing review frames")
    (build / "FrameIndex.json").write_text(json.dumps(list(range(count))), encoding="utf-8")
    if movie == "Film.mp4":
        playback(build, rows, active)


def finish_film(build, inputs, active):
    count = validate(inputs)
    rows = analyse(inputs["scene"], inputs["cut"]["shots"])
    movie = frames(build, inputs, count, active)
    review_material(build, rows, active)
    return ["Comparison.png", movie, "Plan.txt"]


def render(build, inputs, active):
    count = validate(inputs)
    if inputs["mode"] == "storyboard":
        return [frames(build, dict(inputs, selection=[i]), 1, active)
                for i in range(len(inputs["cut"]["shots"]))]
    if inputs["mode"] == "style":
        picks = inputs["selection"]
        require(isinstance(picks, list) and picks
                and all(type(i) is int and 0 <= i < count for i in picks)
                and len(picks) == len(set(picks)), "choose distinct stills in the timed cut")
        return [frames(build, dict(inputs, selection=[i]), 1, active) for i in picks]
    if inputs["mode"] == "motion":
        span = inputs["selection"]
        require(isinstance(span, list) and len(span) == 2 and all(type(i) is int for i in span)
                and 0 <= span[0] < span[1] < count, "choose a motion interval within the timed cut")
        sequence = list(range(span[0], span[1] + 1))
        movie = frames(build, dict(inputs, selection=sequence), len(sequence), active)
        review_material(build, [dict(first_frame=0, frames=len(sequence),
                                     inspect_frames=[0, len(sequence)-1])], active, movie)
        return [movie]
    if inputs["mode"] == "animatic":
        movie = frames(build, inputs, count, active)
        review_material(build, analyse(inputs["scene"], inputs["cut"]["shots"]), active, movie)
        return [movie]
    full = inputs["mode"] in ("design", "film")
    checks = clearances(inputs["scene"])
    if checks:
        (build / "Use.json").write_text(json.dumps(checks, ensure_ascii=False), encoding="utf-8")
    if full:
        for result in checks:
            require(not result["conflicts"], "occupied space conflicts with " + ", ".join(result["conflicts"][:8]))
        body = shopping(inputs["plan"])
        check_placements(inputs["plan"]["actions"], checks)
        sources = sorted({o[k] for o in inputs["scene"]["objects"] for k in ("asset", "surface") if k in o})
        if "sky" in inputs["scene"]:
            sources.append(inputs["scene"]["sky"])
        if sources:
            body += "\nIllustrative models by Poly Haven (CC0)\n" + "\n".join(
                "https://polyhaven.com/a/" + name for name in sources) + "\n"
        (build / "Plan.txt").write_text(body, encoding="utf-8")
    outputs = [frames(build, inputs, 0, active)]
    if inputs["mode"] == "film":
        return finish_film(build, inputs, active)
    if full:
        outputs.append("Plan.txt")
    return outputs
