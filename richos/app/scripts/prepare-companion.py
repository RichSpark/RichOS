#!/usr/bin/env python3
"""Build the macOS capture companion for the app bundle. Print a Tauri overlay.

Granola PRD V4: "Build the Swift companion in the Mac release process and sign it inside the app
bundle." The meeting watcher and the capture run as the app's child (`src-tauri/src/meetings.rs`
looks for `Contents/MacOS/richos-companion`), so macOS attributes their microphone and system
audio use to RichOS and its one permission grant.

The same shape as `prepare-connect-helper.py`: the binary is built outside the checkout (the
machine's cache, keyed by a hash of the package's sources, so an unchanged companion is never
rebuilt), `src-tauri/companion-helper` links to it, and the overlay names it as an `externalBin`
for `cargo tauri build` only. A development build of the shell never needs it, and the app runs
without meeting notes when it is absent. `package-app.sh` signs it inside the bundle, before the
bundle, with the app's own entitlements (each process that opens the microphone under the
hardened runtime is checked for `com.apple.security.device.audio-input`).

  prepare-companion.py            build if needed, link, print {"bundle": {"externalBin": [...]}}
  prepare-companion.py --check    print the source key and whether a build is cached; build nothing
  prepare-companion.py --binary   build if needed and print its path without changing checkout links
"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import machine_storage as M

HERE = Path(__file__).resolve().parent
APP = HERE.parent
PACKAGE = APP.parent / "tools/richos-service/companion-macos"
NATIVE_WORK = APP.parent / "engine/scripts/lib/native-work.py"
TRIPLES = {"arm64": "aarch64-apple-darwin", "x86_64": "x86_64-apple-darwin"}

# HOW IT IS BUILT, AND WHY EACH PART: no build-machine path may ship (package-app.sh refuses a
# bundle that carries one, and the first candidate with the companion, 2026-10-13, was refused:
# 19 source paths, 18 object paths in the debug map and the toolchain's LC_RPATH, all of this Mac).
#   -file-prefix-map  the package's own path becomes "companion-macos" in #file/#filePath strings
#   swiftbuild        relocatable resource lookups for SwiftPM dependencies
#   strip -S          remove debug-map object paths before signing
#   delete_rpath      SwiftPM adds the toolchain's swift-6.x directory; the system's /usr/lib/swift
#                     (macOS 14, Package.swift) is what runs, and it stays
# Part of the cache key, so a change here never reuses a binary built the old way.
SWIFT_FLAGS = ["-Xswiftc", "-file-prefix-map", "-Xswiftc", "{package}=companion-macos"]
RECIPE = "4"


def source_key():
    """sha256 over the package's build inputs (Package.swift and every file under Sources/),
    path and bytes, in a fixed order. Tests are not a build input."""
    digest = hashlib.sha256()
    digest.update(("recipe " + RECIPE + " " + " ".join(SWIFT_FLAGS)).encode() + b"\0")
    files = [PACKAGE / "Package.swift"] + sorted(p for p in (PACKAGE / "Sources").rglob("*") if p.is_file())
    for f in files:
        digest.update(str(f.relative_to(PACKAGE)).encode() + b"\0" + f.read_bytes() + b"\0")
    return digest.hexdigest()[:16]


def record_compiler_scratch(scratch):
    """Write scratch.sh's allocation record with the actual Python owner's PID.

    SwiftPM creates dependency checkouts. The reaper needs a declared
    producer as well as a dead owner to retire them after SIGKILL.
    """
    home = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    ledger = home / "state" / "scratch-ledger.jsonl"
    row = {"event": "new", "path": str(scratch.resolve()), "label": "companion-swift",
           "pid": os.getpid(), "ppid": os.getppid(), "cwd": os.getcwd(),
           "created": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    try:
        ledger.parent.mkdir(parents=True, exist_ok=True)
        with ledger.open("a", encoding="utf-8") as stream:
            stream.write(json.dumps(row) + "\n")
    except OSError:
        # Same fallback as scratch.sh. Without a record the sweeper
        # conservatively protects any unproven repository.
        pass


def prepare(directory, triple):
    target = directory / ("richos-companion-" + triple)
    if target.is_file() and os.access(target, os.X_OK):
        return target
    # Only the executable is reusable. Keep compiler intermediates under
    # the allocator root so a hard-killed builder is covered by the PID sweep.
    base = Path(os.environ.get("TMPDIR") or tempfile.gettempdir()) / "richos-scratch"
    base.mkdir(mode=0o700, parents=True, exist_ok=True)
    if base.is_symlink():
        raise SystemExit("Refusing a linked scratch root")
    pending = target.with_suffix(".pending")
    try:
        with tempfile.TemporaryDirectory(dir=base, prefix=f"{os.getpid()}-companion-swift-") as scratch:
            record_compiler_scratch(Path(scratch))
            build(Path(scratch), pending)
            pending.replace(target)
    finally:
        pending.unlink(missing_ok=True)
    return target


def build(scratch, pending):
    flags = [f.replace("{package}", str(PACKAGE)) for f in SWIFT_FLAGS]
    subprocess.run([sys.executable, str(NATIVE_WORK), "--", "swift", "build", "--build-system", "swiftbuild",
                    "--arch", platform.machine(), "--product", "richos-companion", "-c", "release",
                    "--package-path", str(PACKAGE), "--scratch-path", str(scratch), *flags],
                   check=True, stdout=sys.stderr, stderr=sys.stderr)
    built = scratch / (platform.machine() + "-apple-macosx") / "Products/Release/richos-companion"
    if not built.is_file():
        raise SystemExit(f"the companion did not build: no {built}")
    shutil.copyfile(built, pending)
    pending.chmod(0o755)
    subprocess.run(["strip", "-S", str(pending)], check=True)
    for rpath in toolchain_rpaths(pending):
        subprocess.run(["install_name_tool", "-delete_rpath", rpath, str(pending)], check=True)
    leaked = host_paths(pending.read_bytes(), scratch)
    if leaked:
        raise SystemExit("the companion carries build-machine paths: " + ", ".join(sorted(leaked)[:5]))


def toolchain_rpaths(binary):
    """The LC_RPATH entries outside the system (SwiftPM's toolchain directory)."""
    out = subprocess.run(["otool", "-l", str(binary)], check=True, capture_output=True, text=True).stdout
    paths, lines = [], out.splitlines()
    for i, line in enumerate(lines):
        if line.strip() == "cmd LC_RPATH":
            for follow in lines[i + 1:i + 4]:
                follow = follow.strip()
                if follow.startswith("path "):
                    path = follow[len("path "):].rsplit(" (offset", 1)[0]
                    if not (path.startswith("/usr/") or path.startswith("@")):
                        paths.append(path)
    return paths


def host_paths(data, scratch):
    """Every build-machine prefix the bytes still carry: the home folder, this checkout and the
    volume the cache lives on (when it is not the system's)."""
    prefixes = {str(Path.home()), str(APP.parent.parent), str(scratch), str(scratch.resolve())}
    cache_root = Path(M.cache("richos-companion")).resolve()
    if cache_root.parts[:2] == ("/", "Volumes"):
        prefixes.add("/".join(cache_root.parts[:3]).replace("//", "/"))
    return {p for p in prefixes if p.encode() in data}


def link(link_path, directory, root):
    if link_path.is_symlink():
        if not link_path.resolve().is_relative_to(root):
            raise SystemExit("Refusing to replace an unrelated companion link")
        link_path.unlink()
    elif link_path.exists():
        raise SystemExit("Refusing to replace an existing companion directory")
    link_path.symlink_to(directory, target_is_directory=True)


if __name__ == "__main__":
    if platform.system() != "Darwin" or platform.machine() not in TRIPLES:
        raise SystemExit("The capture companion is macOS only")
    triple = TRIPLES[platform.machine()]
    key = source_key()
    root = M.cache("richos-companion/bundle")
    directory = root / key
    if sys.argv[1:] == ["--check"]:
        print(json.dumps({"key": key, "cached": (directory / ("richos-companion-" + triple)).is_file()}))
        raise SystemExit(0)
    # Hold the parent shared from before opening a key until publishing
    # its link. The sweeper takes it exclusively before removing old keys.
    root.mkdir(parents=True, exist_ok=True)
    parent = os.open(root, os.O_RDONLY)
    try:
        fcntl.flock(parent, fcntl.LOCK_SH)
        directory.mkdir(exist_ok=True)
        with (directory / "prepare.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            binary = prepare(directory, triple)
        if sys.argv[1:] == ["--binary"]:
            print(binary)
            raise SystemExit(0)
        link(APP / "src-tauri/companion-helper", directory, root)
    finally:
        os.close(parent)
    # A relative source link keeps build-machine paths out of the executable (as the connect
    # helper's does); the bytes stay on the machine's cache volume.
    print(json.dumps({"bundle": {"externalBin": ["companion-helper/richos-companion"]}}))
