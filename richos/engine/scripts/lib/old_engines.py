"""The engine copies an update left behind (CEO §54 addendum 2).

The app installs its engine at `<folder>/engine` and moves the one that was there aside as
`<folder>/engine.previous.<uuid>` (richos-core setup.rs, StagedEngine::swap). Nothing took those
away: about 450 MB for every update. scratch-reaper.py scan_app_old_engines plans them and calls
this file, which answers what one copy holds and removes it.

WHOSE A FILE IS. The release archive gives every file RichOS delivers one and the same
modification time, a whole second (app/scripts/make-engine-asset.sh, "TIME"), and extraction keeps
it. So in a copy the time most files share is the delivery's, and a file with any other time was
written after it: by the installer (the names in INSTALLER), by the delivered Python (its bytecode
caches), by the Finder (.DS_Store), by the app (a retired skill's link), or by the user. So was a
file with the delivery's time that was put there or altered after the installation (a copy keeps the
time of what it was copied from; the change time, which nothing can set, does not). The last kind is
his, unless the installed engine has the same file at the same place. A copy where no delivery time
covers more than half of the files, or that has no install record, cannot be judged and stays.
"""
import collections
import filecmp
import os
import re
import shutil
import stat
import time

RECORD = "INSTALLED-FROM"
INSTALLER = frozenset((RECORD, "ADOPTION-PRESERVED.json"))
# Written into a copy once nothing of the user's is left in it and its removal has begun, and
# deleted last, so a removal that was cut off is finished by the next pass instead of being
# judged by what remains.
REMOVING = ".richos-removing"
SAVED = "Saved from earlier RichOS versions"
UUID4 = r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
CACHE_RE = re.compile(r"(^|/)__pycache__/[^/]+\.pyc(\.[0-9]+)?$")


class Unjudged(Exception):
    """This copy cannot be judged, so it stays."""


def copies(engine):
    """Every earlier copy beside `engine`: a real directory named exactly as the swap names it."""
    folder, base = os.path.split(engine)
    named = re.compile(r"%s\.previous\.%s" % (re.escape(base), UUID4))
    with os.scandir(folder) as entries:
        return sorted(e.path for e in entries
                      if named.fullmatch(e.name) and e.is_dir(follow_symlinks=False))


def installed_at(engine):
    """When this engine was installed, or None without a record of it."""
    try:
        return os.lstat(os.path.join(engine, RECORD)).st_mtime
    except OSError:
        return None


def being_removed(copy):
    """True when an earlier pass began to remove it: marked, or only the empty folder is left.
    The mark is the empty file remove() makes; anything else of that name is a file like any other."""
    try:
        if not os.listdir(copy):
            return True
        mark = os.lstat(os.path.join(copy, REMOVING))
    except OSError:
        return False
    return stat.S_ISREG(mark.st_mode) and mark.st_size == 0


def newest(paths):
    """The copy to keep: the last one installed. None when no copy says when it was."""
    dated = [(installed_at(p), p) for p in paths if not being_removed(p)]
    return max((d for d in dated if d[0] is not None), default=(None, None))[1]


def _files(root):
    """(path below root, lstat) of everything in `root` that is not a directory. Links are
    listed, never followed. A folder that cannot be read raises."""
    stack = [""]
    while stack:
        below = stack.pop()
        with os.scandir(os.path.join(root, below)) as entries:
            for e in entries:
                rel = os.path.join(below, e.name)
                if e.is_dir(follow_symlinks=False):
                    stack.append(rel)
                else:
                    yield rel, e.stat(follow_symlinks=False)


def linked(engine, paths):
    """The copies the installed engine still reaches through a link, every one a path passes
    through on the way included."""
    found = set()
    for rel, st in _files(engine):
        if not stat.S_ISLNK(st.st_mode):
            continue
        at, ahead, hops = "/", os.path.join(engine, rel).split("/"), 0
        while ahead and hops < 64:
            part = ahead.pop(0)
            if part in ("", "."):
                continue
            step = os.path.normpath(os.path.join(at, part))
            if os.path.islink(step):
                target, hops = os.readlink(step), hops + 1
                ahead = target.split("/") + ahead
                at = "/" if os.path.isabs(target) else at
                continue
            at = step
            found.update(p for p in paths if at == p)
    return found


def _same(a, b):
    """The same link, or the same bytes."""
    if os.path.islink(a) or os.path.islink(b):
        return os.path.islink(a) and os.path.islink(b) and os.readlink(a) == os.readlink(b)
    return os.path.isfile(b) and filecmp.cmp(a, b, shallow=False)


def judge(copy, engine):
    """(bytes on disk, [the user's files the installed engine does not have]). Raises Unjudged."""
    if installed_at(copy) is None:
        raise Unjudged("it has no record of its installation")
    try:
        files = list(_files(copy))
    except OSError as exc:
        raise Unjudged("it could not be read whole (%s)" % exc) from exc
    delivered, count = collections.Counter(st.st_mtime_ns for _rel, st in files).most_common(1)[0]
    if delivered % 10 ** 9 or count * 2 <= len(files):
        raise Unjudged("no delivery time covers most of its files, so RichOS's own files cannot "
                       "be told from the user's")
    installed = int(installed_at(copy) * 10 ** 9) + 10 ** 9
    after = {rel for rel, st in files if st.st_ctime_ns > installed}
    if len(after) * 2 > len(files):
        after = set()       # the whole copy was restored or its permissions reset: it says nothing
    retired = re.compile(r"/%s\.previous\.%s/(app/skills/[^/]+)$"
                         % (re.escape(os.path.basename(engine)), UUID4))
    his = []
    for rel, st in files:
        path = os.path.join(copy, rel)
        if (st.st_mtime_ns == delivered and rel not in after) or rel in INSTALLER or CACHE_RE.search(rel) \
                or os.path.basename(rel) == ".DS_Store":
            continue
        if stat.S_ISLNK(st.st_mode):
            target = os.readlink(path)
            skill = retired.search(target)
            if skill and skill.group(1) == rel:
                continue
            if not os.path.isabs(target) or target.startswith(copy + "/"):
                raise Unjudged("%s is a link of the user's that would lead nowhere outside it" % rel)
        elif not stat.S_ISREG(st.st_mode):
            continue        # a socket or a pipe holds nothing to save
        try:
            if _same(path, os.path.join(engine, rel)):
                continue
        except OSError as exc:
            raise Unjudged("%s could not be read (%s)" % (rel, exc)) from exc
        his.append(rel)
    return sum(st.st_blocks * 512 for _rel, st in files), sorted(his)


def _save(copy, engine, his):
    """Move the user's files into SAVED beside the engine, at their own place below a folder named
    for the day that engine was installed. A move on one disk: it needs no space and is never half
    done. A file already saved from another copy, byte for byte, is not saved twice."""
    saved = os.path.join(os.path.dirname(engine), SAVED)
    day = time.strftime("%Y-%m-%d %H.%M.%S", time.localtime(installed_at(copy)))
    for rel in his:
        path = os.path.join(copy, rel)
        folders = os.listdir(saved) if os.path.isdir(saved) else []
        if any(_same(path, os.path.join(saved, f, rel)) for f in folders):
            continue
        n, target = 1, os.path.join(saved, day, rel)
        while os.path.lexists(target):
            n += 1
            target = os.path.join(saved, "%s (%d)" % (day, n), rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        os.rename(path, target)


def remove(copy, engine):
    """Save what is the user's, then delete the copy. Bytes freed; raises Unjudged or OSError."""
    if being_removed(copy):
        size = sum(st.st_blocks * 512 for _rel, st in _files(copy))
    else:
        size, his = judge(copy, engine)
        _save(copy, engine, his)
    mark = os.path.join(copy, REMOVING)
    os.close(os.open(mark, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600))
    for name in os.listdir(copy):
        path = os.path.join(copy, name)
        if name == REMOVING:
            continue
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path)
        else:
            os.unlink(path)
    os.unlink(mark)
    os.rmdir(copy)
    return size
