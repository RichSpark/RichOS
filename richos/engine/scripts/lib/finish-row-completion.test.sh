#!/usr/bin/env bash
#
# finish-row-completion.test.sh — a finish row names the WHOLE assignment and
# knows who it was, whichever of the three hooks writes it.
#
# ===========================================================================
# THE DEFECT, MEASURED 2026-09-10 over 15,728 finish rows in the real ledger
# ===========================================================================
#   finished rows naming a CROSS-REPOSITORY (`<repo>-wt/`) workspace :      0
#   finished rows naming a NATIVE worktree                           : 10,749
#   finished rows with a BLANK teammate                              : 15,728
#
# Both follow from the payload. `cwd` is the agent's native isolation
# worktree, which is where a worker runs, and SubagentStop carries none of the
# name keys the hooks look for. So an assignment holding four folders was
# recorded as holding one, and the one field that could have joined it to the
# other three -- the teammate name the cross-repo folders are named after --
# was blank on every row ever written.
#
# The entry side always had it: 65 agents had folders registered at spawn that
# day and 61 had MORE THAN ONE. So the fix RESOLVES rather than guesses, and it
# lives in ONE place -- worktree-ledger.append() completes the row itself, so
# all three writers get it and none of them gains a line.
#
# WHAT THIS IS NOT. The row is advisory and stays advisory: `judge()` prints
# finish signals as "advisory, never decisive". A workspace is deleted only
# when its work is landed or discarded (docs/plans/worktree-spec-2026-09-11.md),
# never on a finish row. F5 is that boundary, asserted. The assignment is read
# from the workspace registry (mega-lander/workspaces.py); until 2026-09-11 it
# was read from the transaction store, which was removed.
#
# ===========================================================================
# THE SECOND DEFECT — this file was GREEN while the fix produced NOTHING
# ===========================================================================
# F1-F8 all send a payload whose `agent_id` IS the owner. The platform has
# never emitted one. `SubagentStop`'s agent_id is a PER-RUN identifier, so the
# completion resolved a key nothing is registered under and returned empty on
# essentially every row it ever ran on. Re-measured 2026-09-10, later the same
# day, over 15,889 finish rows:
#
#   rows whose PAYLOAD id any registration has ever mentioned :    62  (0.4%)
#   rows whose cwd's `agent-<id>` basename does               : 2,908 (18.3%)
#   rows naming a teammate                                    :     4  (0.03%)
#   distinct payload agent ids on ONE worktree's finish rows   :   211
#
# The fix is one sentence — PREFER THE KEY THAT RESOLVES, NOT THE KEY THAT IS
# PRESENT — and F9-F14 are the cases that can see it, because they send the
# real shape: a per-run id in the payload, the owner's id in the path, the two
# different. F1-F8 are kept exactly as they were and become the negative case:
# a payload id that genuinely IS the owner must still win.
#
# And because this suite was green for two days while covering nothing, it does
# not certify itself: finish-row-completion.mutation.sh removes one property at
# a time from the shipped source and demands the NAMED case go red.
#
# Run directly: scripts/lib/finish-row-completion.test.sh
# Exit 0 = all cases pass; exit 1 = at least one failure.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS="$SCRIPT_DIR/../hooks"
LEDGER_PY="$SCRIPT_DIR/worktree-ledger.py"

PASS=0
FAIL=0
SANDBOX="$(mktemp -d -t finish-row-test.XXXXXX)" && [ -n "$SANDBOX" ] || exit 1
SANDBOX="$(CDPATH='' cd -- "$SANDBOX" && pwd -P)" || exit 1
trap 'rm -rf "$SANDBOX"' EXIT
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }
[ -f "$LEDGER_PY" ] || { echo "FATAL: missing $LEDGER_PY" >&2; exit 1; }

export RICHOS_WORKTREE_LEDGER="$SANDBOX/ledger.jsonl"
export RICHOS_WORKSPACES_DIR="$SANDBOX/workspaces"
SID="feedbeef-0000-4000-8000-000000000001"

# ===========================================================================
# THE EVENT LOG IS REDIRECTED, AND THE REDIRECT IS PROVEN (Sage D4, round
# three, 2026-09-10). Every hook this suite fires also writes the platform-
# shaped row worker-ended-handoff.sh keeps -- and for a session with no team
# directory that row goes to ~/.claude/worker-events.jsonl, the FALLBACK
# file, which is a real file on the operator's machine that the reclaim lane
# reads as its second source (row 5). Nothing here redirected it: 130 rows
# with this fixture's session id were in the operator's real log by the time
# Sage looked, written between 13:20Z and 16:30Z on 2026-09-10 by this suite.
#
# HOME and WORKER_EVENTS_TEAMS_DIR both move into the sandbox, and the move is
# asserted BOTH WAYS at the end (F15, F16), the way escalations.test.sh 17o
# does it: the sandbox log must have received the rows (so the negative check
# can fail for the right reason), and the count of fixture rows in the REAL
# log -- read from its real path, captured before HOME moves -- must not
# change. A suite that leaks into the operator's record is a suite that
# writes evidence the lane will later read as a fact about a session.
# ===========================================================================
REAL_EVENTS_LOG="$HOME/.claude/worker-events.jsonl"
count_real_fixture_rows() {
    if [ -f "$REAL_EVENTS_LOG" ]; then
        grep -c "\"session_id\": \"$SID\"" "$REAL_EVENTS_LOG" 2>/dev/null || printf '0'
    else
        printf '0'
    fi
}
REAL_FIXTURE_ROWS_BEFORE="$(count_real_fixture_rows)"
export HOME="$SANDBOX/home"
export WORKER_EVENTS_TEAMS_DIR="$HOME/.claude/teams"
mkdir -p "$WORKER_EVENTS_TEAMS_DIR"

seal_tx() { # <agent-id> <teammate> -- register the assignment in the workspace registry
    python3 - "$SCRIPT_DIR/workspaces.py" "$SID" "$1" "$2" "$SANDBOX" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ws", sys.argv[1])
ws = importlib.util.module_from_spec(spec); spec.loader.exec_module(ws)
sid, aid, teammate, sandbox = sys.argv[2:6]
rec = ws.new_record(ws.named_key(sid, teammate), name=teammate, session_id=sid, agent_id=aid)
ws._add_workspace(rec, "native", sandbox + "/entity", sandbox + "/entity/.claude/worktrees/agent-" + aid,
                  "worktree-agent-" + aid, "fixture")
ws._add_workspace(rec, "cc", sandbox + "/richos", sandbox + "/richos-wt/" + teammate, "cc/" + teammate, "fixture")
ws._add_workspace(rec, "cc", sandbox + "/deeply", sandbox + "/deeply-wt/" + teammate, "cc/" + teammate, "fixture")
ws.save_agent(rec)
PY
}

fire() { # <hook-basename> <event-name> <agent-id> [extra-json]
    local hook="$1" event="$2" aid="$3" extra="${4:-}"
    printf '{"session_id":"%s","hook_event_name":"%s","agent_id":"%s","cwd":"%s/entity/.claude/worktrees/agent-%s"%s}' \
        "$SID" "$event" "$aid" "$SANDBOX" "$aid" "$extra" | bash "$HOOKS/$hook" >/dev/null 2>&1
    printf '%s' "$?"
}

last_row() {
    python3 -c '
import json, os
rows = [json.loads(l) for l in open(os.environ["RICHOS_WORKTREE_LEDGER"]) if l.strip()]
rows = [r for r in rows if r.get("event") == "finished"]
print(json.dumps(rows[-1]) if rows else "{}")
'
}

names_all() { # <row-json> <teammate>
    printf '%s' "$1" | grep -q "\"teammate\": \"$2\"" \
        && printf '%s' "$1" | grep -q "richos-wt/$2" \
        && printf '%s' "$1" | grep -q "deeply-wt/$2"
}

echo "=== finish-row completion tests ==="

# --- F1-F3. all three writers, one implementation --------------------------
seal_tx a00000000000fr01 zach-opus-fr1
RC="$(fire worker-ended-handoff.sh SubagentStop a00000000000fr01)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && names_all "$ROW" zach-opus-fr1; then
    ok "F1  worker-ended-handoff.sh: the row carries the teammate AND all three workspaces, including the two cross-repository ones no finish row has ever named"
else
    bad "F1  row=$ROW rc=$RC"
fi

seal_tx a00000000000fr02 zach-opus-fr2
RC="$(fire teammate-idle-handoff.sh TeammateIdle a00000000000fr02)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && names_all "$ROW" zach-opus-fr2; then
    ok "F2  teammate-idle-handoff.sh: the same, with NO change to that hook -- the completion is in the ledger, so a fourth writer was never created"
else
    bad "F2  row=$ROW rc=$RC"
fi

# F3 is asserted at the implementation rather than through the third hook, and
# deliberately: task-completed-handoff.sh is a delivery GATE whose contract is
# to exit 2 when integration is unproven, so driving it here would test that
# gate rather than this row. What matters is that all three writers reach ONE
# implementation, which is a fact about the code and is checked as one.
WRITERS=0
for _h in worker-ended-handoff.sh teammate-idle-handoff.sh task-completed-handoff.sh; do
    grep -q '"event": "finished"' "$HOOKS/$_h" && grep -q 'wl.append(rec)' "$HOOKS/$_h" \
        && WRITERS=$((WRITERS + 1))
done
seal_tx a00000000000fr03 zach-opus-fr3
ROW="$(RICHOS_WORKTREE_LEDGER="$RICHOS_WORKTREE_LEDGER" python3 - "$LEDGER_PY" "$SID" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("wl", sys.argv[1])
wl = importlib.util.module_from_spec(spec); spec.loader.exec_module(wl)
wl.append({"event": "finished", "signal": "TaskCompleted", "agent_id": "a00000000000fr03",
           "teammate": "", "session_id": sys.argv[2], "worktree": "", "task_id": "t-1",
           "source": "task-completed-handoff.sh"})
rows = [json.loads(l) for l in open(os.environ["RICHOS_WORKTREE_LEDGER"]) if l.strip()]
print(json.dumps(rows[-1]))
PY
)"
if [ "$WRITERS" = "3" ] && names_all "$ROW" zach-opus-fr3; then
    ok "F3  all three writers reach ONE implementation (wl.append), and that implementation completes the row -- so the third hook gets this without a line of its own and a fourth writer was never created"
else
    bad "F3  writers=$WRITERS row=$ROW"
fi

# --- F4. `worktree` is unchanged -------------------------------------------
seal_tx a00000000000fr02b zach-opus-fr2b
RC="$(fire teammate-idle-handoff.sh TeammateIdle a00000000000fr02b)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && printf '%s' "$ROW" | python3 -c '
import json, sys
r = json.load(sys.stdin)
sys.exit(0 if r.get("worktree", "").endswith("/.claude/worktrees/agent-a00000000000fr02b") else 1)
'; then
    ok "F4  the 'worktree' field still carries the native cwd exactly as before: this ADDS a field, it never redefines an old one, so no existing reader changes meaning"
else
    bad "F4  worktree field changed meaning: $ROW"
fi

# --- F5. the boundary: advisory, and never a claim --------------------------
# The completion resolves from the record. It does not create one, it does not
# make the row decisive, and the reclaim path does not consult it.
if grep -q 'advisory, never decisive' "$LEDGER_PY"; then
    ok "F5  the ledger still prints finish signals as advisory and never decisive -- a truer breadcrumb is not a new authority"
else
    bad "F5  the advisory framing disappeared from worktree-ledger.py"
fi

# --- F6. no record: silence, never an invention -----------------------------
RC="$(fire worker-ended-handoff.sh SubagentStop a00000000000fr09)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && printf '%s' "$ROW" | grep -q '"agent_id": "a00000000000fr09"' \
   && ! printf '%s' "$ROW" | grep -q '"workspaces"'; then
    ok "F6  an agent nothing has registered still gets its row, and NO workspaces are invented for it"
else
    bad "F6  row=$ROW rc=$RC"
fi

# --- F7. id-less preparation rows join, but only unambiguously --------------
# create-teammate-worktree.sh writes a `prepared` row BEFORE any spawn exists
# to carry an agent id. That row is this assignment's when exactly one agent id
# has ever been recorded for the teammate in this session -- and nobody's when
# a second one has.
python3 "$LEDGER_PY" record prepared --teammate zach-opus-fr4 --session-id "$SID" \
    --repo "$SANDBOX/repo" --worktree "$SANDBOX/late-wt/zach-opus-fr4" --branch cc/zach-opus-fr4 \
    --class hand-rolled --source test >/dev/null 2>&1
python3 "$LEDGER_PY" record registered --teammate zach-opus-fr4 --session-id "$SID" --agent-id a00000000000fr04 \
    --repo "$SANDBOX/repo" --worktree "$SANDBOX/entity/.claude/worktrees/agent-a00000000000fr04" \
    --branch worktree-agent-a00000000000fr04 --class native --source test >/dev/null 2>&1
RC="$(fire worker-ended-handoff.sh SubagentStop a00000000000fr04)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && printf '%s' "$ROW" | grep -q "late-wt/zach-opus-fr4"; then
    ok "F7  a folder prepared BEFORE the spawn -- with no agent id, because none existed yet -- joins the row through the teammate name when that name is unambiguous in the session"
else
    bad "F7  row=$ROW rc=$RC"
fi

python3 "$LEDGER_PY" record registered --teammate zach-opus-fr4 --session-id "$SID" --agent-id a00000000000fr05 \
    --repo "$SANDBOX/repo" --worktree "$SANDBOX/entity/.claude/worktrees/agent-a00000000000fr05" \
    --branch worktree-agent-a00000000000fr05 --class native --source test >/dev/null 2>&1
RC="$(fire worker-ended-handoff.sh SubagentStop a00000000000fr04)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && ! printf '%s' "$ROW" | grep -q "late-wt/zach-opus-fr4"; then
    ok "F8  ...and a SECOND agent id recorded for that teammate makes the name ambiguous, so the id-less folder joins nobody (the negative control for F7)"
else
    bad "F8  row=$ROW rc=$RC"
fi

# ===========================================================================
# F9-F13. THE PAYLOAD'S agent_id IS A PER-RUN ID — the case every one of the
# cases above misses, and the reason this file was green for two days while
# the feature produced NOTHING.
# ===========================================================================
# `fire` sends a payload whose agent_id IS the owner and whose cwd names the
# same id. No live payload has ever looked like that. Measured in the real
# ledger 2026-09-10: ONE worktree (agent-a42c90096292136f0) carries 211
# DISTINCT payload agent ids across its finish rows, one per turn its agent
# took. Of 15,889 finish rows, 62 carry a payload id any registration has ever
# mentioned (0.4%) and 2,908 carry a cwd whose agent-<id> basename does
# (18.3%). So the completion resolved the wrong key on essentially every row
# it ever ran on, and a suite that hands it the right key cannot see that.
#
# fire_run sends the REAL shape: a per-run id in the payload, the owner's id
# in the path, and the two different.

fire_run() { # <hook-basename> <event-name> <owner-id> <per-run-id> [cwd-override]
    local hook="$1" event="$2" owner="$3" run="$4" cwd="${5:-}"
    [ -n "$cwd" ] || cwd="$SANDBOX/entity/.claude/worktrees/agent-$owner"
    printf '{"session_id":"%s","hook_event_name":"%s","agent_id":"%s","cwd":"%s"}' \
        "$SID" "$event" "$run" "$cwd" | bash "$HOOKS/$hook" >/dev/null 2>&1
    printf '%s' "$?"
}

seal_tx a00000000000fr90 zach-opus-fr90
RC="$(fire_run worker-ended-handoff.sh SubagentStop a00000000000fr90 a99999999run0009)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && names_all "$ROW" zach-opus-fr90 \
   && printf '%s' "$ROW" | grep -q '"agent_id": "a99999999run0009"' \
   && printf '%s' "$ROW" | grep -q '"owner_agent_id": "a00000000000fr90"'; then
    ok "F9  a PER-RUN payload id that resolves to nothing does not defeat the completion: the owning id is taken from the worktree path, the row names the teammate and all three workspaces, the run's own id is preserved, and owner_agent_id records which key was used"
else
    bad "F9  row=$ROW rc=$RC"
fi

RC="$(fire_run teammate-idle-handoff.sh TeammateIdle a00000000000fr90 a99999999run0010)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && names_all "$ROW" zach-opus-fr90; then
    ok "F10  the same for the second writer, with no line of its own -- the resolution is in the ledger, where all three hooks already converge"
else
    bad "F10  row=$ROW rc=$RC"
fi

# --- F11. PREFER-THE-RESOLVABLE, not prefer-the-cwd -------------------------
# When the payload's own id DOES resolve, it wins and nothing changes. A
# blanket "always trust the path" would let a worker running inside somebody
# else's folder be recorded as that somebody.
seal_tx a00000000000fr11 zach-opus-fr11
seal_tx a00000000000fr12 zach-opus-fr12
RC="$(fire_run worker-ended-handoff.sh SubagentStop a00000000000fr12 a00000000000fr11)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && names_all "$ROW" zach-opus-fr11 \
   && ! printf '%s' "$ROW" | grep -q 'zach-opus-fr12' \
   && ! printf '%s' "$ROW" | grep -q '"owner_agent_id"'; then
    ok "F11  a payload id that DOES resolve still wins over the path it is running in, and no owner_agent_id is written -- the rule is prefer-the-resolvable, never prefer-the-path"
else
    bad "F11  row=$ROW rc=$RC"
fi

# --- F12. neither key resolves: a row, and nothing invented -----------------
RC="$(fire_run worker-ended-handoff.sh SubagentStop a0000000000nobody a99999999run0012)"
ROW="$(last_row)"
if [ "$RC" = "0" ] && printf '%s' "$ROW" | grep -q '"agent_id": "a99999999run0012"' \
   && ! printf '%s' "$ROW" | grep -q '"workspaces"' \
   && ! printf '%s' "$ROW" | grep -q '"owner_agent_id"'; then
    ok "F12  when NEITHER key names a registered assignment the row is still written and stays empty -- a hole in the record, never a guess at ownership"
else
    bad "F12  row=$ROW rc=$RC"
fi

RC="$(fire_run worker-ended-handoff.sh SubagentStop unused a99999999run0013 "$SANDBOX/entity")"
ROW="$(last_row)"
if [ "$RC" = "0" ] && printf '%s' "$ROW" | grep -q '"agent_id": "a99999999run0013"' \
   && ! printf '%s' "$ROW" | grep -q '"workspaces"'; then
    ok "F13  a cwd that is not an agent-<id> worktree at all (the lead's own checkout, which is where 5,070 of the real rows were written) yields no second key and invents nothing"
else
    bad "F13  row=$ROW rc=$RC"
fi

# --- F14. bookkeeping can NEVER prevent a terminal event --------------------
# The completion is wrapped in a bare except for this reason; the new
# resolution runs inside that same wrapper and must not narrow it.
ROW="$(python3 - "$LEDGER_PY" "$SID" "$SANDBOX" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("wl", sys.argv[1])
wl = importlib.util.module_from_spec(spec); spec.loader.exec_module(wl)
def boom(*a, **k):
    raise RuntimeError("resolver exploded")
wl.assignment_workspaces = boom
wl.append({"event": "finished", "signal": "SubagentStop", "agent_id": "a99999999run0014",
           "teammate": "", "session_id": sys.argv[2],
           "worktree": sys.argv[3] + "/entity/.claude/worktrees/agent-a00000000000fr90",
           "task_id": "", "source": "worker-ended-handoff.sh"})
rows = [json.loads(l) for l in open(os.environ["RICHOS_WORKTREE_LEDGER"]) if l.strip()]
print(json.dumps(rows[-1]))
PY
)"
if printf '%s' "$ROW" | grep -q '"agent_id": "a99999999run0014"'; then
    ok "F14  a resolver that raises still leaves the row on disk exactly as the hook wrote it -- a terminal event is never prevented by bookkeeping"
else
    bad "F14  row=$ROW"
fi

# --- F15/F16. the platform-shaped event rows stayed in the sandbox ----------
# F15 is the positive arm: the fallback log INSIDE the sandbox received this
# fixture's rows, so F16 is not green because nothing was written anywhere.
SANDBOX_EVENTS_LOG="$HOME/.claude/worker-events.jsonl"
SANDBOX_FIXTURE_ROWS="$(if [ -f "$SANDBOX_EVENTS_LOG" ]; then grep -c "\"session_id\": \"$SID\"" "$SANDBOX_EVENTS_LOG" 2>/dev/null || printf '0'; else printf '0'; fi)"
if [ "${SANDBOX_FIXTURE_ROWS:-0}" -gt 0 ]; then
    ok "F15  POSITIVE  the hooks' event rows landed in the SANDBOX fallback log ($SANDBOX_FIXTURE_ROWS rows at $SANDBOX_EVENTS_LOG) -- so F16 can fail for the right reason"
else
    bad "F15  no fixture row reached the sandbox log at $SANDBOX_EVENTS_LOG; the redirect is not being exercised and F16 would pass for the wrong reason"
fi
REAL_FIXTURE_ROWS_AFTER="$(count_real_fixture_rows)"
if [ "$REAL_FIXTURE_ROWS_AFTER" = "$REAL_FIXTURE_ROWS_BEFORE" ]; then
    ok "F16  and no fixture row reached the operator's REAL event log at $REAL_EVENTS_LOG ($REAL_FIXTURE_ROWS_BEFORE before, $REAL_FIXTURE_ROWS_AFTER after)"
else
    bad "F16  fixture rows in $REAL_EVENTS_LOG went $REAL_FIXTURE_ROWS_BEFORE -> $REAL_FIXTURE_ROWS_AFTER; something ignored HOME / WORKER_EVENTS_TEAMS_DIR"
fi

echo ""
if [ "$FAIL" -gt 0 ]; then
    echo "=== finish-row completion tests: $FAIL FAILED, $PASS passed ==="
    exit 1
fi
echo "=== finish-row completion tests: all $PASS passed ==="

# This suite was green for two days while the thing it covers produced nothing,
# so it does not get to certify itself: the harness removes one property at a
# time from the shipped source and demands the NAMED case go red. It is invoked
# here so the runner that discovers *.test.sh runs it too — a harness nobody
# runs proves nothing about anything.
if [ -f "$SCRIPT_DIR/finish-row-completion.mutation.sh" ]; then
    bash "$SCRIPT_DIR/finish-row-completion.mutation.sh" || exit 1
fi
exit 0
