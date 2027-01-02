"""Offline rendering and viewing for ordinary Three.js project files."""
import json
import math
from fractions import Fraction
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def catalog():
    return json.loads(Path(__file__).with_name("sources.json").read_text())


def asset_names(names):
    """Expand a catalog group into its known files without walking arbitrary folders."""
    groups = catalog()
    for name in names:
        if name in groups:
            for member in groups[name]:
                yield name + "/" + member
        else:
            yield name


def library(names, active):
    import hashlib
    from urllib.request import HTTPRedirectHandler, Request, build_opener

    groups = catalog()
    require(set(names) <= groups.keys(), "unknown model in catalog")
    root = Path(os.environ["RICHOS_APP_STATE"]) / "place-library"
    require(root.is_absolute() and not root.is_symlink(), "invalid model library")
    root.mkdir(mode=0o700, exist_ok=True)
    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    assets = {}
    for name in sorted(names):
        group = {}
        for file, (source, size, sha) in groups[name].items():
            active()
            origins = ("https://dl.polyhaven.org/file/ph-assets/",
                       "https://raw.githubusercontent.com/makehumancommunity/makehuman/"
                       "a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data/")
            require(source.startswith(origins) and re.fullmatch("[0-9a-f]{64}", sha)
                    and size > 0, "invalid library entry")
            path = root / sha
            require(not path.is_symlink(), "redirected model")
            if not path.exists():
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
            group[file] = data
        assets[name] = group
    return assets


def finish(process, active):
    while True:
        active()
        try:
            data, error = process.communicate(timeout=.5)
            break
        except subprocess.TimeoutExpired:
            continue
    if process.returncode:
        raise ValueError((error or b"").decode(errors="replace").strip() or "media operation failed")
    return data


def stop(process):
    if process and process.poll() is None:
        process.kill()
        process.wait()


def background(command, **pipes):
    # nice execs the child in place so cancellation still targets the actual worker.
    return subprocess.Popen(["/usr/bin/nice", "-n", "10", *command], **pipes)


def run(command, active):
    active()
    process = background(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        return finish(process, active)
    finally:
        stop(process)


def project_pixels(source, active, *, preview=False):
    """Only pass decoded pixels, without source names, EXIF or trailing data."""
    codec = "png" if source.suffix.lower() == ".png" else "mjpeg"
    scale = ["-vf", "scale='min(1024,iw)':'min(1024,ih)':force_original_aspect_ratio=decrease"] if preview else []
    data = run([*FFMPEG, "-f", "image2", "-pattern_type", "none", "-c:v", codec, "-i", str(source),
                "-map_metadata", "-1", "-frames:v", "1", *scale, "-c:v", "png", "-f", "image2pipe", "-"], active)
    require(data.startswith(b"\x89PNG\r\n\x1a\n"), "expected an image")
    return data


def pdf_page(source, page, dpi, active):
    require(type(page) is int and page > 0 and type(dpi) is int and dpi > 0,
            "use a page number starting at one and a positive resolution")
    return run(["/usr/bin/osascript", "-l", "JavaScript", str(Path(__file__).with_name("pdf-page.js")),
                str(source), str(page), "png", str(dpi)], active)


def photo_pixels(source, active):
    with tempfile.TemporaryDirectory(dir=os.environ["RICHOS_APP_STATE"]) as directory:
        scaled = Path(directory) / "image.jpg"
        run(["/usr/bin/sips", "--setProperty", "format", "jpeg",
             str(source), "--out", str(scaled)], active)
        return scaled.read_bytes()


# Convert the RGB frames and signal the same matrix in the stream and container.
HD_COLOR = ["-vf", "scale=out_color_matrix=bt709:out_range=tv", "-colorspace", "bt709",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv"]
FFMPEG = ["ffmpeg", "-nostdin", "-v", "error", "-xerror"]
MOV = ["-protocol_whitelist", "file", "-f", "mov", "-enable_drefs", "0", "-i"]


def probe(path, active, *, times=False):
    fields = "stream=duration,nb_frames,avg_frame_rate" + (":packet=pts_time" if times else "")
    info = json.loads(run(["ffprobe", "-v", "error", *MOV, str(path), "-select_streams", "v:0",
                           "-show_entries", fields, "-of", "json"], active))
    require(float(info["streams"][0]["duration"]) <= 180, "film exceeds three minutes")
    return info


def inspect(path, active):
    return int(probe(path, active)["streams"][0]["nb_frames"])


def trace_settings(trace, assets, count, still):
    settings = dict(width=1920, height=1080, samples=32, warm=0, cell=.08,
                    state={"sky":{"level":400, "zenith":[.68,.83,1], "horizon":[1,1,1], "ground":[.3,.3,.3]}})
    require(isinstance(trace, dict) and trace.keys() <= settings.keys(), "unknown trace setting")
    settings.update(trace)
    for field in ("width", "height", "samples", "warm"):
        require(type(settings[field]) is int, "expected integer " + field)
    for field in ("width", "height"):
        size = settings[field]
        require(32 <= size <= 16384 and (still or size % 2 == 0), "check dimensions, use even sizes for film")
    require(settings["samples"] > 0 and settings["warm"] >= 0, "check samples and warm-up")
    require(isinstance(settings["state"], dict), "expected lighting state")
    settings["frames"] = count
    settings["textures"] = {n:v for n,v in assets.items() if Path(n).suffix.lower() in (".png", ".jpg", ".jpeg")}
    return settings


def encode(renderer, source, output, count, active):
    still = output.suffix == ".png"
    codec = (["-frames:v", "1", "-pix_fmt", "rgb24", "-f", "image2"] if still else
             [*HD_COLOR, "-c:v", "h264_videotoolbox", "-allow_sw", "1",
              "-b:v", "18M", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-f", "mp4"])
    encoder = background([*FFMPEG, *source, "-i", "pipe:0", "-an", *codec, str(output)],
                               stdin=renderer.stdout, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    renderer.stdout.close()
    try:
        finish(encoder, active)
        while renderer.poll() is None:
            active()
            try:
                renderer.wait(timeout=.5)
            except subprocess.TimeoutExpired:
                continue
        require(renderer.returncode == 0, "incomplete render")
        if not still:
            require(inspect(output, active) == count, "incomplete clip")
    finally:
        stop(encoder)


def frame_rate(value):
    if type(value) not in (int, float) and not (isinstance(value, str) and re.fullmatch(r"[0-9]+/[0-9]+", value)):
        raise ValueError("expected a positive fps or a frame-rate fraction")
    try:
        rate = Fraction(str(value)).limit_denominator(2**31 - 1)
    except (ValueError, ZeroDivisionError, OverflowError):
        raise ValueError("invalid frame rate") from None
    # FFmpeg stores the frame rate as a pair of signed 32-bit integers.
    require(0 < rate.numerator < 2**31, "frame rate outside the encoder range")
    return rate


def draw(scripts, assets, first, count, output, active, *, trace=None, textures=None, fps=24):
    binary = os.environ.get("RICHOS_RESOURCE_READER")
    require(binary and os.path.isabs(binary), "installed RichPlace renderer unavailable")
    still = output.suffix == ".png"
    require(still or output.suffix == ".mp4", "use PNG or MP4 output")
    count = 1 if still else count
    rate = frame_rate(fps)
    require(type(count) is int and count > 0 and (still or count <= 180 * rate),
            "render a positive stretch within three minutes")
    settings = trace_settings(trace, assets, count, still) if trace is not None else None
    if settings and textures:
        # Material maps used only by Metal need no WebKit or ImageBitmap copy.
        settings["textures"].update(textures)
    payload = dict(scripts=scripts, files=assets, first=first, frames=count, fps=float(rate), trace=bool(settings))
    if settings:
        settings["fps"] = float(rate)
    active()
    # Stop remains available during export, tracing and encoding. A caller publishes only the verified file.
    with (tempfile.TemporaryFile(dir=output.parent) as request,
          tempfile.TemporaryFile(dir=output.parent) as errors,
          tempfile.TemporaryDirectory(dir=output.parent) as scratch):
        for part in json.JSONEncoder(allow_nan=False).iterencode(payload):
            request.write(part.encode())
        active()
        request.seek(0)
        scene = Path(scratch)/"scene.bin"
        renderer = None
        try:
            if settings or still:
                with (scene if settings else output).open("wb") as target:
                    renderer = background([binary, "--render-richplace"], stdin=request, stdout=target,
                                                stderr=errors)
                    finish(renderer, active)
            if settings:
                helper = Path(binary).with_name("richplace-render")
                require(helper.is_file() and os.access(helper, os.X_OK), "installed path tracer unavailable")
                with scene.open("rb") as file:
                    require(file.read(4) == b"LOOK", "expected traceScene output")
                config = Path(scratch)/"settings.json"
                config.write_text(json.dumps(settings, allow_nan=False))
                active()
                renderer = background([str(helper), str(scene), str(config)], stdin=subprocess.DEVNULL,
                                            stdout=subprocess.PIPE, stderr=errors)
                size = f"{settings['width']}x{settings['height']}"
                encode(renderer, ["-f", "rawvideo", "-pix_fmt", "rgba", "-s", size, "-r", str(rate)], output, count, active)
            elif not still:
                renderer = background([binary, "--render-richplace"], stdin=request, stdout=subprocess.PIPE,
                                            stderr=errors)
                encode(renderer, ["-f", "image2pipe", "-framerate", str(rate), "-c:v", "png"], output, count, active)
            if still:
                with output.open("rb") as file:
                    require(file.read(8) == b"\x89PNG\r\n\x1a\n", "unreadable picture")
        except ValueError as exc:
            errors.seek(0)
            detail = errors.read(4096).decode(errors="replace").strip()
            if detail and renderer and renderer.poll() and "stopped" not in str(exc):
                raise ValueError(detail) from exc
            raise
        finally:
            stop(renderer)


def join(clips, output, active):
    streams = [probe(clip, active)["streams"][0] for clip in clips]
    rates = {frame_rate(stream["avg_frame_rate"]) for stream in streams}
    require(len(rates) == 1, "use a common frame rate for a straight join")
    count = sum(int(stream["nb_frames"]) for stream in streams)
    require(count <= 180 * rates.pop(), "film exceeds three minutes")
    # Generated names only. No project-provided playlists, URLs or FFmpeg options.
    listing = output.parent / "clips.txt"
    names = []
    for i, clip in enumerate(clips):
        name = f"clip{i}.mp4"
        # A killed join must never leave a second link on a reusable project file.
        active()
        shutil.copyfile(clip, output.parent / name)
        names.append("file " + name)
    listing.write_text("\n".join(names) + "\n")
    run([*FFMPEG, "-protocol_whitelist", "file", "-format_whitelist", "concat,mov",
         "-f", "concat", "-safe", "1", "-i", str(listing), "-map", "0:v:0", "-map_metadata", "-1",
         "-c:v", "copy", "-movflags", "+faststart", "-f", "mp4", str(output)], active)
    require(inspect(output, active) == count, "incomplete join")


def look(path, first, count, active):
    info = probe(path, active, times=True)
    stream = info["streams"][0]
    total = int(stream["nb_frames"])
    count = min(count, total - first)
    require(first >= 0 and count > 0, "frame outside this file")
    filters = f"trim=start_frame={first}:end_frame={first+count},setpts=PTS-STARTPTS"
    if count > 1:
        columns = math.ceil(math.sqrt(count))
        rows = math.ceil(count / columns)
        filters += f",scale=320:-2,tile={columns}x{rows}:nb_frames={count}"
    data = run([*FFMPEG, *MOV, str(path), "-vf", filters, "-frames:v", "1", "-c:v", "png",
                "-f", "image2pipe", "pipe:1"], active)
    require(data, "no picture decoded")
    detail = f"Frames {first}–{first+count-1} (zero-based) of {total}. Average {stream['avg_frame_rate']} fps."
    # Decode order may differ from presentation order.
    times = sorted(float(p["pts_time"]) for p in info["packets"] if "pts_time" in p)
    if len(times) == total:
        detail += " Presentation times (s): " + ", ".join(f"{t:.6f}" for t in times[first:first+count])
    return data, detail
