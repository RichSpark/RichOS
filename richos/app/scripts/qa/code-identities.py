#!/usr/bin/env python3
"""code-identities.py — which version each signed executable is, by its code directory hash.

    code-identities.py LABEL=PATH [LABEL=PATH ...] [--out FILE]

Every executable file under each PATH (an .app bundle, an unpacked engine, a single file)
is read with `codesign -dvvv`, and its CDHash is listed under LABEL. The answer is one JSON
object, `{"<cdhash>": ["<label>", ...]}`, printed or written to FILE. A hash found under two
labels carries both (an executable the two versions share byte for byte).

This is the `--identities` file `../testvm/update-processes-walk.py` reads: the walk asks the
guest's kernel for each running process's loaded CDHash (csops) and looks it up here, so an old
process is never labeled new because the bundle on disk was replaced under it. Give the old
release, the candidate and each engine its own label, e.g.

    code-identities.py 1.3.13-nightly.20261205.141=v141/RichOS.app \\
        1.3.13-nightly.20261206.142=v142/RichOS.app "engine 1.2.0=engine142/engine"

Symbolic links are not followed. A file whose signature carries no CDHash is skipped and
counted on stderr.

Exit 0 with the map. Exit 1 with a sentence when a PATH holds no signed executable at all
(nothing was identified, so a lookup in the map could only ever answer "unknown"). Exit 2 for
a malformed argument or a PATH that does not exist. Added with the nightly 142 walk
(2026-12-06), which needed the update walk's identity file a second time after Codex wrote it
in a report folder.
"""
import argparse
import collections
import json
from pathlib import Path
import subprocess
import sys


def cdhash(path):
    result = subprocess.run(['/usr/bin/codesign', '-dvvv', str(path)], capture_output=True, text=True)
    return next((line.removeprefix('CDHash=') for line in result.stderr.splitlines()
                 if line.startswith('CDHash=')), None)


def executables(root):
    if root.is_file():
        yield root
        return
    for path in sorted(root.rglob('*')):
        if path.is_symlink() or not path.is_file() or path.stat().st_mode & 0o111 == 0:
            continue
        yield path


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('pairs', nargs='+', metavar='LABEL=PATH')
    parser.add_argument('--out', type=Path, help='write the JSON here instead of printing it')
    args = parser.parse_args()
    versions = collections.defaultdict(set)
    for pair in args.pairs:
        label, sep, root = pair.partition('=')
        if not sep or not label or not root:
            print(f'code-identities: {pair!r} is not LABEL=PATH', file=sys.stderr)
            return 2
        root = Path(root)
        if not root.exists():
            print(f'code-identities: {root} does not exist', file=sys.stderr)
            return 2
        found = unsigned = 0
        for path in executables(root):
            digest = cdhash(path)
            if digest:
                versions[digest].add(label)
                found += 1
            else:
                unsigned += 1
        if not found:
            print(f'code-identities: no signed executable under {root} for {label!r} '
                  f'({unsigned} executable file(s) without a CDHash)', file=sys.stderr)
            return 1
        print(f'code-identities: {label}: {found} signed executable(s), {unsigned} without a CDHash', file=sys.stderr)
    text = json.dumps({key: sorted(values) for key, values in sorted(versions.items())}, indent=2) + '\n'
    if args.out:
        args.out.write_text(text)
    else:
        sys.stdout.write(text)
    return 0


if __name__ == '__main__':
    sys.exit(main())
