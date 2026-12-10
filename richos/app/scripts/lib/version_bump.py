"""Is this change only a move of richos-tauri's own package version? Called by proof-for.sh.

Usage: version_bump.py <repo-root> <base> <head>
  <base>, <head>  a commit, `:index` (what is staged) or `:worktree` (what is on disk).

Prints the paths of the bump, one per line, when the change to the three files a release
bump writes is exactly that bump, and prints nothing otherwise. Exit 0 either way; 2 when
git cannot be read.

Why it exists (2026-12-10): after every stable, the next-version job moves `version` in
`src-tauri/Cargo.toml`, the matching `richos-tauri` entry in `src-tauri/Cargo.lock` and that
lockfile's sha256 row in the dependency inventory. Those paths select every suite that reads
the shell's manifest, so a three-line change that alters no behavior ran 24 checks for over
25 minutes. The next nightly builds and proves the app at the new version anyway, and the
bump brief checks the lockfile with `cargo metadata --locked --offline`.

THE TEST IS TEXTUAL AND STRICT, so anything else in those files keeps today's selection:
  * Cargo.toml: one line differs, and it is `version = "..."` under `[package]`;
  * Cargo.lock: one line differs, and it is the `version` of the `name = "richos-tauri"`
    package;
  * both files are in the change, and at <head> the two versions agree;
  * at <head> the inventory's `richos/app/src-tauri/Cargo.lock` row carries the sha256 of
    the head lockfile, and if the inventory is in the change, that row's hash is the only
    thing that differs in it.
"""
import hashlib
import re
import subprocess
import sys

TOML = "richos/app/src-tauri/Cargo.toml"
LOCK = "richos/app/src-tauri/Cargo.lock"
INVENTORY = "docs/legal/THIRD-PARTY-RUST-DEPENDENCIES.md"
VERSION_LINE = re.compile(r'^version = "([0-9A-Za-z.+-]+)"$')
ROW = re.compile(r"^\| `richos/app/src-tauri/Cargo\.lock` \| `richos/app/src-tauri` \| `([0-9a-f]{64})` \|$")


def read(root, spec, path):
    """The file's bytes at <spec>, or None when it is absent there."""
    if spec == ":worktree":
        try:
            with open(f"{root}/{path}", "rb") as stream:
                return stream.read()
        except FileNotFoundError:
            return None
    obj = f":{path}" if spec == ":index" else f"{spec}:{path}"
    r = subprocess.run(["git", "-C", root, "cat-file", "-e", obj], capture_output=True)
    if r.returncode != 0:
        return None
    r = subprocess.run(["git", "-C", root, "cat-file", "blob", obj], capture_output=True)
    if r.returncode != 0:
        raise OSError(r.stderr.decode(errors="replace").strip())
    return r.stdout


def one_changed_line(old, new):
    """The index of the only differing line, or None."""
    a, b = old.decode().split("\n"), new.decode().split("\n")
    if len(a) != len(b):
        return None
    diff = [i for i, (x, y) in enumerate(zip(a, b)) if x != y]
    return diff[0] if len(diff) == 1 else None


def toml_version(text, at=None):
    """The `[package]` version, or None; with <at>, only when it is on line <at>."""
    section = None
    for i, line in enumerate(text.split("\n")):
        if line.startswith("["):
            section = line.strip()
        m = VERSION_LINE.match(line)
        if m and section == "[package]" and (at is None or i == at):
            return m.group(1)
    return None


def lock_version(text, at=None):
    """The richos-tauri package's version in the lockfile, or None; with <at>, only on line <at>."""
    lines = text.split("\n")
    for i in range(1, len(lines)):
        m = VERSION_LINE.match(lines[i])
        if m and lines[i - 1] == 'name = "richos-tauri"' and (at is None or i == at):
            return m.group(1)
    return None


def inventory_hash(text):
    found = [m.group(1) for m in map(ROW.match, text.split("\n")) if m]
    return found[0] if len(found) == 1 else None


def bump_paths(root, base, head):
    files = {p: (read(root, base, p), read(root, head, p)) for p in (TOML, LOCK, INVENTORY)}
    if any(new is None for _, new in files.values()):
        return []
    changed = [p for p, (old, new) in files.items() if old != new]
    if TOML not in changed or LOCK not in changed:
        return []
    try:
        texts = {p: (old.decode(), new.decode()) for p, (old, new) in files.items() if old is not None}
    except UnicodeDecodeError:
        return []
    if TOML not in texts or LOCK not in texts:
        return []
    at = one_changed_line(*files[TOML])
    if at is None or toml_version(texts[TOML][0], at) is None:
        return []
    head_version = toml_version(texts[TOML][1], at)
    at = one_changed_line(*files[LOCK])
    if at is None or lock_version(texts[LOCK][0], at) is None:
        return []
    if head_version is None or lock_version(texts[LOCK][1], at) != head_version:
        return []
    head_inventory = files[INVENTORY][1].decode(errors="replace")
    if inventory_hash(head_inventory) != hashlib.sha256(files[LOCK][1]).hexdigest():
        return []
    if INVENTORY in changed:
        if INVENTORY not in texts:
            return []
        at = one_changed_line(*files[INVENTORY])
        old_line = texts[INVENTORY][0].split("\n")[at] if at is not None else ""
        new_line = texts[INVENTORY][1].split("\n")[at] if at is not None else ""
        if not (ROW.match(old_line) and ROW.match(new_line)):
            return []
    return changed


def main(argv):
    if len(argv) != 4:
        sys.stderr.write(__doc__)
        return 2
    try:
        paths = bump_paths(*argv[1:])
    except OSError as exc:
        sys.stderr.write(f"version_bump.py: {exc}\n")
        return 2
    for p in paths:
        print(p)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
