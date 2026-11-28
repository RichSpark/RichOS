#!/usr/bin/env bash
#
# codex-watch.test.sh: CODEX'S MESSAGES WAKE THE LEAD (scripts/codex-watch.sh
# running scripts/lib/codex_watch.py), on fixture channels and fixture state
# only. Never the operator's ~/.richos-coordination files or ~/.claude/state.
#
# 2026-10-05: Codex's 08:11Z "READY TO LAND" entry sat unlanded for about five
# hours because the watcher on to-rich.md had to be started by hand. Every case
# below fails on a checkout without scripts/codex-watch.sh.
#
#   C01  END TO END: --monitor, an entry appended to rich-codex/to-rich.md:
#        exactly ONE wake, carrying every line of the entry, and none of the
#        backlog that was there before
#   C02  two entries appended at once to the questions channel: two wakes,
#        each with its own lines, naming that channel
#   C03  an entry written in two parts: nothing while it grows, then ONE wake
#        with both parts
#   C04  the next look says nothing (told once)
#   C05  a NEW session starts where the last one stopped: an entry written
#        while nothing watched is told, the older backlog is not
#   C06  the first start on a machine replays no backlog, and the next entry
#        is told
#   C07  monitors.json starts `codex-watch.sh --monitor` always
#   C08  a repository that never adopted the engine: silent, exit 0
#   C09  --monitor --host-json, the RichOS app's own child (richos-core
#        codex_watch.rs runs scripts/lib/codex_watch.py so, with no --config):
#        an appended entry is ONE JSON line carrying every line of it, and the
#        watcher ends once its host (the parent whose pid RICHOS_WATCH_HOST
#        names) is gone
#   C10  the user's setting: CODEX_CHANNELS in orchestration.config names the
#        channel folders; an entry in a configured folder is told, one in a
#        folder the setting leaves out is not; an empty value watches none
#   C11  a SIGTERM that lands after a look told an entry but before it saved
#        how far it told: the next start tells each entry exactly once
#   C12  a running terminal monitor uses changed watcher and channel code
#        on its very next look
#   C13  unreadable framed metadata or journals wake their lead once per
#        failure, and repaired journals deliver the waiting replies
#
# Exit 0 = every case passed; exit 1 = at least one failed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="$(cd "$SCRIPT_DIR/.." && pwd)"
CW="$SCRIPT_DIR/codex-watch.sh"

command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 required" >&2; exit 1; }

# shellcheck source=lib/scratch.sh
. "$SCRIPT_DIR/lib/scratch.sh"
SB="$(scratch_new codex-watch-test)" || { echo "FATAL: no scratch" >&2; exit 1; }

# Every process this suite signals is one it started, its pid captured at spawn.
PIDS=()
spawn_sleeper() { sh -c 'sleep 900 >/dev/null 2>&1 & echo $!'; }
cleanup() {
    local p
    for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done
    scratch_release "$SB" >/dev/null 2>&1 || true
}
trap cleanup EXIT

PASS=0; FAIL=0
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1 -- $3"; fi; }
has()   { printf '%s' "$1" | grep -qF -- "$2"; }
count() { printf '%s' "$1" | grep -cF -- "$2" || true; }
wait_for() { # <seconds> <test command...>
    local n="$1"; shift
    local i=0
    while [ "$i" -lt $((n * 10)) ]; do "$@" && return 0; sleep 0.1; i=$((i + 1)); done
    return 1
}

# --- isolation -------------------------------------------------------------
unset CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_ROOT RICHOS_ENGINE_ROOT
SLEEPER="$(spawn_sleeper)"; PIDS+=("$SLEEPER")
export RICHOS_ENTITY_ROOT="$SB/entity"
export RICHOS_WORKSPACES_DIR="$SB/workspaces"
export RICHOS_SESSIONS_DIR="$SB/platform-sessions"
export RICHOS_SESSION_PID="$SLEEPER"
export RICHOS_SESSION_ID="beadfeed-0000-4000-8000-00000000c001"
export CODEX_WATCH_STATE_DIR="$SB/state"
export CODEX_COORDINATION_ROOT="$SB/coord"
CH1="$SB/coord/rich-codex/to-rich.md"
CH2="$SB/coord/rich-codex-questions/to-rich.md"
export CODEX_WATCH_CHANNELS="$CH1:$CH2"
mkdir -p "$RICHOS_ENTITY_ROOT" "$RICHOS_WORKSPACES_DIR" "$RICHOS_SESSIONS_DIR" "$(dirname "$CH1")" "$(dirname "$CH2")"
printf 'PROTECTED_PATHS=""\n' >"$RICHOS_ENTITY_ROOT/orchestration.config"
printf '## 2026-10-05 07:00Z — OLD BACKLOG ENTRY\nold-backlog-line\n\n' >"$CH1"
printf '## 2026-10-05 06:00Z — OLD QUESTION\nold-question-line\n\n' >"$CH2"

tick() { OUT="$(bash "$CW" --tick 2>&1)"; RC=$?; }
headers() { printf '%s\n' "$1" | grep -c '^CODEX-WATCH' || true; }

echo "=== codex-watch tests ==="
[ -f "$CW" ] || echo "  (scripts/codex-watch.sh is missing: every case below fails)"

# --- C01: the monitor, end to end -----------------------------------------
( CODEX_WATCH_POLL_SECONDS=1 exec bash "$CW" --monitor >"$SB/monitor.out" 2>"$SB/monitor.err" ) &
MON=$!; PIDS+=("$MON")
sleep 2.5                                   # its first looks: the backlog is where it starts
printf '## 2026-10-05 08:11Z — READY TO LAND: codex/split-proof-evidence\nBranch tip 3ec820348.\nfixture-line-three\n\n' >>"$CH1"
wait_for 15 grep -q '^CODEX-WATCH' "$SB/monitor.out"
sleep 3.5                                   # several more looks: it must not be told again
kill "$SLEEPER" 2>/dev/null                 # the session ends: so does its monitor
wait_for 15 sh -c "! kill -0 $MON 2>/dev/null"; ENDED=$?
MOUT="$(cat "$SB/monitor.out")"
check "C01  END TO END: one appended entry is ONE wake carrying all its lines, none of the backlog; it ends with its session" \
    "$( [ "$(headers "$MOUT")" -eq 1 ] && has "$MOUT" "rich-codex/to-rich.md" \
        && has "$MOUT" "## 2026-10-05 08:11Z — READY TO LAND: codex/split-proof-evidence" \
        && has "$MOUT" "Branch tip 3ec820348." && has "$MOUT" "fixture-line-three" \
        && ! has "$MOUT" "old-backlog-line" && [ "$ENDED" -eq 0 ]; echo $?)" \
    "out=$MOUT err=$(cat "$SB/monitor.err") ended=$ENDED"
SLEEPER="$(spawn_sleeper)"; PIDS+=("$SLEEPER"); export RICHOS_SESSION_PID="$SLEEPER"

# --- C02-C04: one session, look by look -----------------------------------
export RICHOS_SESSION_ID="beadfeed-0000-4000-8000-00000000c002"
tick; tick
printf '## 2026-10-05 09:00Z — Q1\nq1-a\nq1-b\n\n## 2026-10-05 09:01Z — Q2\nq2-a\n' >>"$CH2"
tick; FIRST="$OUT"; tick
check "C02  two entries at once: nothing while unsettled, then two wakes, each with its own lines, naming the channel" \
    "$( [ -z "$FIRST" ] && [ "$(headers "$OUT")" -eq 2 ] && [ "$(count "$OUT" "rich-codex-questions/to-rich.md")" -eq 2 ] \
        && has "$OUT" "q1-a" && has "$OUT" "q1-b" && has "$OUT" "q2-a" && ! has "$OUT" "old-question-line" \
        && [ "$(printf '%s\n' "$OUT" | awk '/^CODEX-WATCH/{n++} /q2-a/{print n}')" = 2 ]; echo $?)" \
    "first=$FIRST out=$OUT"
printf '## 2026-10-05 09:30Z — PARTIAL\npart-one\n' >>"$CH1"
tick; A="$OUT"
printf 'part-two\n\n' >>"$CH1"
tick; B="$OUT"; tick; C="$OUT"
check "C03  an entry written in two parts is ONE wake with both parts" \
    "$( [ -z "$A" ] && [ -z "$B" ] && [ "$(headers "$C")" -eq 1 ] && has "$C" "part-one" && has "$C" "part-two"; echo $?)" \
    "a=$A b=$B c=$C"
tick
check "C04  the next look says nothing" "$( [ -z "$OUT" ]; echo $?)" "out=$OUT"

# --- C05: a new session starts where the last one stopped -------------------
printf '## 2026-10-05 10:00Z — WRITTEN WHILE NOTHING WATCHED\nbetween-sessions\n\n' >>"$CH1"
export RICHOS_SESSION_ID="beadfeed-0000-4000-8000-00000000c003"
tick; X="$OUT"; tick; Y="$OUT"
check "C05  a new session tells what was written while nothing watched, and none of what was already told" \
    "$( [ "$(headers "$X$Y")" -eq 1 ] && has "$X$Y" "between-sessions" && ! has "$X$Y" "part-one" \
        && ! has "$X$Y" "old-backlog-line"; echo $?)" "x=$X y=$Y"

# --- C06: the very first start replays nothing ------------------------------
export CODEX_WATCH_STATE_DIR="$SB/state-fresh"
tick; X="$OUT"; tick; Y="$OUT"
printf '## 2026-10-05 11:00Z — AFTER A FRESH START\nfresh-line\n' >>"$CH2"
tick; tick; Z="$OUT"
check "C06  the first start on a machine replays no backlog; the next entry is told" \
    "$( [ -z "$X$Y" ] && [ "$(headers "$Z")" -eq 1 ] && has "$Z" "fresh-line"; echo $?)" "x=$X y=$Y z=$Z"

# --- C07: wiring --------------------------------------------------------------
python3 - "$ENGINE" <<'PY'; RC=$?
import json, os, sys
mons = json.load(open(os.path.join(sys.argv[1], "monitors", "monitors.json")))
m = [x for x in mons if x.get("name") == "codex-watch"]
sys.exit(0 if len(m) == 1 and m[0].get("when") == "always"
         and m[0].get("command", "").endswith("/scripts/codex-watch.sh --monitor") else 1)
PY
check "C07  monitors.json starts codex-watch.sh --monitor always" "$RC" "monitors.json wiring"

# --- C08: not adopted ---------------------------------------------------------
mkdir -p "$SB/not-adopted"
OUT="$(RICHOS_ENTITY_ROOT="$SB/not-adopted" bash "$CW" --monitor 2>&1)"; RC=$?
check "C08  a repository that never adopted the engine: the monitor is silent and exits 0" \
    "$( [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ -f "$CW" ]; echo $?)" "rc=$RC out=$OUT"

# --- C09: the app host's child -----------------------------------------------
# A stand-in host: a process that starts the watcher as its child, names itself in
# RICHOS_WATCH_HOST, and waits. Ending it is the app ending without a quit.
python3 - "$CW" "$SB" <<'PY' &
import os, subprocess, sys, time
cw, sb = sys.argv[1:3]
env = dict(os.environ, RICHOS_WATCH_HOST=str(os.getpid()), CODEX_WATCH_POLL_SECONDS="0.3",
           CODEX_WATCH_STATE_DIR=os.path.join(sb, "state-host"))
lib = os.path.join(os.path.dirname(cw), "lib", "codex_watch.py")
child = subprocess.Popen([sys.executable, lib, "--monitor", "--host-json"], env=env,
                         stdout=open(os.path.join(sb, "host.out"), "w"), stderr=open(os.path.join(sb, "host.err"), "w"))
with open(os.path.join(sb, "host.child.tmp"), "w") as fh:
    fh.write(str(child.pid))
os.replace(os.path.join(sb, "host.child.tmp"), os.path.join(sb, "host.child"))
time.sleep(900)
PY
HOST=$!; PIDS+=("$HOST")
wait_for 10 test -s "$SB/host.child"
CHILD="$(cat "$SB/host.child")"; PIDS+=("$CHILD")
sleep 1.5                                   # its first looks: where the channels end
printf '## 2026-10-05 12:00Z — READY TO LAND: codex/host-child\nhost-line-two\n' >>"$CH1"
wait_for 15 grep -q 'host-line-two' "$SB/host.out"
kill "$HOST" 2>/dev/null                    # the app is gone: so is its watcher
wait "$HOST" 2>/dev/null
wait_for 15 sh -c "! kill -0 $CHILD 2>/dev/null"; ENDED=$?
python3 - "$SB/host.out" <<'PY'; RC=$?
import json, sys
lines = [l for l in open(sys.argv[1]).read().splitlines() if l.strip()]
text = json.loads(lines[0])["text"] if len(lines) == 1 else ""
sys.exit(0 if text.startswith("CODEX-WATCH") and "## 2026-10-05 12:00Z — READY TO LAND: codex/host-child" in text
         and text.rstrip().endswith("host-line-two") else 1)
PY
check "C09  --host-json: ONE JSON line with every line of the entry; the watcher ends once its host is gone" \
    "$( [ "$RC" -eq 0 ] && [ "$ENDED" -eq 0 ]; echo $?)" \
    "out=$(cat "$SB/host.out") err=$(cat "$SB/host.err") ended=$ENDED"

# --- C10: the user's setting ---------------------------------------------------
# The setting names folders. CODEX_WATCH_CHANNELS, which the cases above and the app set, is unset.
CFG="$SB/configured"
mkdir -p "$CFG/team-codex" "$CFG/left-out"
printf '## 2026-10-05 06:00Z — CONFIGURED BACKLOG\nconfigured-backlog\n\n' >"$CFG/team-codex/to-rich.md"
printf '## 2026-10-05 06:00Z — LEFT OUT BACKLOG\nleft-out-backlog\n\n' >"$CFG/left-out/to-rich.md"
printf 'PROTECTED_PATHS=""\nexport CODEX_CHANNELS="%s" # the user setting\n' "$CFG/team-codex" \
    >"$RICHOS_ENTITY_ROOT/orchestration.config"
cfg_tick() { OUT="$(env -u CODEX_WATCH_CHANNELS CODEX_WATCH_STATE_DIR="$SB/state-config" bash "$CW" --tick 2>&1)"; }
cfg_tick; cfg_tick
printf '## 2026-10-05 13:00Z — FROM THE CONFIGURED CHANNEL\nconfigured-line\n' >>"$CFG/team-codex/to-rich.md"
printf '## 2026-10-05 13:00Z — FROM A FOLDER NOT CONFIGURED\nleft-out-line\n' >>"$CFG/left-out/to-rich.md"
cfg_tick; cfg_tick; X="$OUT"
printf 'PROTECTED_PATHS=""\nCODEX_CHANNELS=""\n' >"$RICHOS_ENTITY_ROOT/orchestration.config"
printf '## 2026-10-05 14:00Z — WHILE NONE IS WATCHED\nnone-watched-line\n' >>"$CFG/team-codex/to-rich.md"
cfg_tick; cfg_tick; Y="$OUT"
check "C10  CODEX_CHANNELS names the watched folders: the configured one is told, one it leaves out is not; empty watches none" \
    "$( [ "$(headers "$X")" -eq 1 ] && has "$X" "team-codex/to-rich.md" && has "$X" "configured-line" \
        && ! has "$X" "left-out-line" && ! has "$X" "configured-backlog" && [ -z "$Y" ]; echo $?)" "x=$X y=$Y"

# --- C11: a stop between telling and saving -----------------------------------
# The app stops its child with SIGTERM (richos-core owned_process.rs terminate_leader). One
# that lands after a look has told an entry but before it saved how far it told used to leave
# the old offset on disk, and the next start told the same entries again (nightly gate
# 2026-11-01, codex_watch.rs legacy_spool_survives_quit...). The second entry here is larger
# than any pipe holds, and nothing reads past the first line until the SIGTERM has gone, so
# the stop lands inside that window every time, never by luck.
python3 - "$CW" "$SB" <<'PY'; RC=$?
import json, os, signal, subprocess, sys, threading, time
cw, sb = sys.argv[1:3]
lib = os.path.join(os.path.dirname(cw), "lib", "codex_watch.py")
channel = os.path.join(sb, "c11", "to-rich.md")
state = os.path.join(sb, "state-c11")
os.makedirs(os.path.dirname(channel))
with open(channel, "w") as fh:
    fh.write("## old\nold backlog\n")
env = dict(os.environ, CODEX_WATCH_POLL_SECONDS="0.2", CODEX_WATCH_STATE_DIR=state,
           CODEX_WATCH_CHANNELS=channel)
for key in ("RICHOS_WATCH_HOST", "RICHOS_CODEX_CHANNEL_STATE"):
    env.pop(key, None)
offsets = os.path.join(state, "app-host", "live-offsets.json")

def ino():
    try:
        return os.stat(offsets).st_ino
    except OSError:
        return None

def looks(n, deadline=30):
    """Waits until the watcher has saved its state n more times (each save is a new file)."""
    seen, last, began = 0, ino(), time.time()
    while seen < n and time.time() - began < deadline:
        now = ino()
        if now is not None and now != last:
            seen, last = seen + 1, now
        time.sleep(0.02)
    return seen >= n

def start():
    return subprocess.Popen([sys.executable, lib, "--monitor", "--host-json"], env=env,
                            stdout=subprocess.PIPE, stderr=open(os.path.join(sb, "c11.err"), "a"))

def told(raw):
    out = []
    for line in raw.split(b"\n")[:-1]:      # a cut-off last line is not delivered
        try:
            out.append(json.loads(line)["text"])
        except ValueError:
            pass
    return out

first = start()
if not looks(2):
    print("watcher did not start looking", file=sys.stderr); first.kill(); sys.exit(1)
with open(channel, "a") as fh:
    fh.write("## first\nfirst task\n## second\n" + "x" * (2 << 20) + "\n")
raw = b""
while b"\n" not in raw:
    chunk = os.read(first.stdout.fileno(), 4096)
    if not chunk:
        break
    raw += chunk
first.send_signal(signal.SIGTERM)          # the first entry is told; the second cannot be yet
raw += first.stdout.read()
first.wait(timeout=30)
second = start()
heard = []                                 # read as it comes, as the app's reader does
reader = threading.Thread(target=lambda: heard.append(second.stdout.read()))
reader.start()
ok = looks(3)
second.send_signal(signal.SIGTERM)
reader.join(timeout=30)
second.wait(timeout=30)
again = b"".join(heard)
texts = told(raw) + told(again)
firsts = sum("## first\nfirst task" in t for t in texts)
seconds = sum("\n## second\n" in t for t in texts)
print("C11 restart looked=%s told 'first' %d time(s), 'second' %d time(s)" % (ok, firsts, seconds), file=sys.stderr)
sys.exit(0 if ok and firsts == 1 and seconds == 1 else 1)
PY
check "C11  a stop that lands after an entry is told but before it is saved: the next start tells each entry once" \
    "$RC" "see the C11 line above; err=$(cat "$SB/c11.err" 2>/dev/null)"

# --- C12: each terminal look loads the engine on disk -------------------------
python3 -B - "$ENGINE" "$SB" <<'PY'; RC=$?
import os, select, shutil, subprocess, sys, time
from pathlib import Path

engine, scratch = map(Path, sys.argv[1:])
lib = scratch / "c12-lib"
shutil.copytree(engine / "scripts/lib", lib)
watch = lib / "codex_watch.py"
reader = lib / "codex_channels.py"
reader_source = reader.read_text()
watch_source = watch.read_text()

def replace(path, content):
    temporary = path.with_suffix(".new")
    temporary.write_text(content)
    temporary.replace(path)

def install(watcher, channel):
    replace(reader, reader_source + f"\nfixture_version = {channel!r}\n")
    # Pause the running parent between looks so the source change happens
    # strictly after one look and before the next.
    instrument = f"""
def fixture_nap(seconds, alive):
    print("fixture look finished", flush=True)
    if not sys.stdin.readline():
        raise SystemExit(0)

stall_watch._nap = fixture_nap
original_tick = tick

def tick(*args, **kwargs):
    result = original_tick(*args, **kwargs)
    print("fixture watcher: {watcher}; reader:", codex_channels.fixture_version, flush=True)
    return result

"""
    marker = 'if __name__ == "__main__":'
    replace(watch, watch_source.replace(marker, instrument + marker, 1))

install("before", "old")
env = dict(os.environ, CODEX_WATCH_STATE_DIR=str(scratch / "state-c12"),
           CODEX_WATCH_CHANNELS="")
monitor = subprocess.Popen(
    [sys.executable, "-B", str(watch), "--monitor", "--engine-root", str(engine),
     "--config", str(Path(env["RICHOS_ENTITY_ROOT"]) / "orchestration.config")],
    env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)

def look():
    deadline = time.monotonic() + 15
    lines = []
    # The deadline only guards a hung fixture. The marker proves the look finished.
    while select.select([monitor.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
        line = monitor.stdout.readline().decode().strip()
        if line == "fixture look finished":
            return lines
        if not line:
            break
        lines.append(line)
    raise AssertionError(f"Monitor did not finish a look: {lines!r}")

try:
    before = look()
    assert before == ["fixture watcher: before; reader: old"], before
    install("after", "new channel code")
    monitor.stdin.write(b"next\n")
    after = look()
    assert after == ["fixture watcher: after; reader: new channel code"], after
finally:
    monitor.stdin.close()
    monitor.wait(timeout=15)
PY
check "C12  the next look of the same terminal monitor runs the changed watcher and channel code" \
    "$RC" "see the C12 assertion above"

# --- C13: unreadable framed connections are visible to the terminal lead ------
CODEX_COORDINATION_ROOT="$SB/coord-c13" CODEX_WATCH_STATE_DIR="$SB/state-c13" \
CODEX_WATCH_CHANNELS="" python3 -B - "$CW" <<'PY'; RC=$?
import os, subprocess, sys
from pathlib import Path

watch = Path(sys.argv[1])
sys.path.insert(0, str(watch.parent / "lib"))
import codex_channels as channels

sid = os.environ["RICHOS_SESSION_ID"]

def reply(name, owner=sid):
    connection = channels.connect("fixture task", "fixture", terminal_session=owner)
    locator = Path(connection["locator"])
    channels.send(locator, name, name + " body")
    return locator

def make_unreadable(path):
    # Non-regular files cannot be read even with elevated test permissions.
    backup = path.with_suffix(".saved")
    path.replace(backup)
    path.mkdir()
    return backup

def tick():
    return subprocess.run(["bash", str(watch), "--tick"], check=True, capture_output=True, text=True)

reply("healthy")
unreadable = reply("waiting") / "to-rich.jsonl"
metadata = reply("unlisted") / "connection.json"
foreign = reply("foreign", owner="another-terminal") / "connection.json"
unreadable_backup = make_unreadable(unreadable)
metadata_backup = make_unreadable(metadata)
make_unreadable(foreign)

first = tick()
for path in (unreadable, metadata):
    assert first.stdout.count(f"Could not read connection at {path} (") == 1, first.stdout
    assert f"Channel held at {path}:" in first.stderr, first.stderr
assert "healthy body" in first.stdout and "waiting body" not in first.stdout, first.stdout
assert "unlisted body" not in first.stdout and str(foreign) not in first.stdout, first.stdout
second = tick()
assert not (second.stdout or second.stderr), second

for path, backup in ((unreadable, unreadable_backup), (metadata, metadata_backup)):
    path.rmdir()
    backup.replace(path)
# An active writer is ordinary contention. Retry it without waking the lead.
with channels.locked(unreadable, create=False):
    busy = tick()
    assert str(unreadable) not in busy.stdout and not busy.stderr, busy
    assert "unlisted body" in busy.stdout, busy.stdout
repaired = tick()
assert "waiting body" in repaired.stdout and "unlisted body" not in repaired.stdout, repaired
assert not repaired.stderr, repaired.stderr

make_unreadable(unreadable)
failed_again = tick()
assert failed_again.stdout.count(f"Could not read connection at {unreadable} (") == 1, failed_again
assert "waiting body" not in failed_again.stdout, failed_again.stdout
PY
check "C13  unreadable metadata and journals wake the lead once, and repaired connections deliver waiting replies" \
    "$RC" "see the C13 assertion above"

if [ "$FAIL" -gt 0 ]; then
    echo "=== codex-watch tests: $FAIL FAILED, $PASS passed ==="
    exit 1
fi
echo "=== codex-watch tests: all $PASS passed ==="
exit 0
