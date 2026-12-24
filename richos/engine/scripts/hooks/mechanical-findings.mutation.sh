#!/usr/bin/env bash
#
# mechanical-findings.mutation.sh — PROVES THE MECHANICAL-FINDINGS SUITE CAN
#                                   FAIL.
#
# 41 green ticks are evidence of nothing until somebody shows them turning red
# for the right reason. Thirteen instances of "green over code that never ran"
# were found in this codebase in the 24 hours before this file was written, and
# this suite's own first run had one: an exemption case passed its negative
# half and failed its positive half because the lint never printed the line
# the case was looking for. So: take the shipped source, remove ONE property at
# a time, and assert that
#   1. mechanical-findings.test.sh FAILS,
#   2. the SPECIFIC named case fails — not merely "something went red", and
#   3. the mutation actually applied (a replacement that matched nothing gives
#      a green run that looks like a green run, which is the same trap again).
#
# Every mutant is a throwaway copy of the engine subtree. Nothing here touches
# the real tree.
#
# NOT RUN BY ANY RUNNER, BY ITS OWN SWEEP'S DEFINITION — unless a suite names
# it on a code line. contract-integrity.test.sh is where the six other
# harnesses are invoked; the line for this one is reported to the lander
# rather than added here, because that file is held by another engineer today.
# Until it is added, this harness is itself an `unrun-harness` finding, which
# is the correct verdict and the loop will say so.
#
# Run directly: scripts/hooks/mechanical-findings.mutation.sh
# Exit 0 = every property is proven load-bearing.

# THE MERGE GATE LEAVES THIS PASS TO THE NIGHTLY (richos/app/scripts/autocheck/README.md): the
# gate runs the suite with RICHOS_MUTATION_PASSES=0; nightly-engine.py runs every pass.
if [ "${RICHOS_MUTATION_PASSES:-}" = 0 ]; then echo "NOT RUN: $(basename "$0"), a mutation pass (RICHOS_MUTATION_PASSES=0, the merge gate; the nightly runs it)"; exit 0; fi

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0
FAIL=0
SANDBOX="$(mktemp -d -t mechanical-mutation.XXXXXX)" && [ -n "$SANDBOX" ] || exit 1
SANDBOX="$(CDPATH='' cd -- "$SANDBOX" && pwd -P)" || exit 1
trap 'rm -rf "$SANDBOX"' EXIT

command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 required" >&2; exit 1; }

cat >"$SANDBOX/mutate.py" <<'PYEOF'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
old = old.replace("\\n", "\n")
new = new.replace("\\n", "\n")
with open(path, encoding="utf-8") as fh:
    src = fh.read()
if old not in src:
    sys.stderr.write("MUTATION TARGET ABSENT — the source has drifted:\n  %s\n" % old)
    sys.exit(3)
with open(path, "w", encoding="utf-8") as fh:
    fh.write(src.replace(old, new, 1))
PYEOF

# build <dir> — a throwaway copy of exactly the files the suite needs.
build() {
    local dir="$1"
    mkdir -p "$dir/scripts/hooks" "$dir/scripts/lib"
    cp "$ENGINE_ROOT/scripts/hooks/notice-mechanical-findings.sh" \
       "$ENGINE_ROOT/scripts/hooks/mechanical-findings.test.sh" "$dir/scripts/hooks/"
    cp "$ENGINE_ROOT/scripts/lib/mechanical-findings.sh" "$ENGINE_ROOT/scripts/lib/mechanical-findings.py" \
       "$ENGINE_ROOT/scripts/lib/unstarted-rows.sh" "$ENGINE_ROOT/scripts/lib/unstarted-rows.py" \
       "$ENGINE_ROOT/scripts/lib/row-currency.sh" "$ENGINE_ROOT/scripts/lib/row-currency.py" \
       "$ENGINE_ROOT/scripts/lib/ceo-todos.sh" "$ENGINE_ROOT/scripts/lib/ceo-todos.py" \
       "$ENGINE_ROOT/scripts/lib/declaration-path.sh" \
       "$ENGINE_ROOT/scripts/lib/resolve-roots.sh" \
       "$ENGINE_ROOT/scripts/lib/resolve-main-checkout.sh" \
       "$ENGINE_ROOT/scripts/lib/seat-jurisdiction.sh" \
       "$ENGINE_ROOT/scripts/lib/stop-hook-notice.sh" "$dir/scripts/lib/"
    cp "$ENGINE_ROOT/scripts/mechanical-findings-lint.sh" \
       "$ENGINE_ROOT/scripts/unstarted-rows-lint.sh" \
       "$ENGINE_ROOT/scripts/row-currency-lint.sh" "$dir/scripts/"
    chmod +x "$dir/scripts/hooks/"*.sh "$dir/scripts/"*.sh
}

# mutant <name> <expected-failing-case> <rel-file> <old> <new> <why>
# --- concurrency ------------------------------------------------------------
# Each mutant builds its own sandbox under $SANDBOX/<name> and runs a whole
# suite against it, so no two mutants share a path and none of them is ordered
# against another. They ran one at a time only because a `for` loop is what this
# harness was first written as. mutation-pool.sh bounds the fan-out, keeps the
# report in declaration order, and counts a KILLED mutant as a failure rather
# than letting it vanish from the tally. RICHOS_MUTANT_JOBS overrides the degree.
# shellcheck source=../lib/stopwatch.sh
. "$ENGINE_ROOT/scripts/lib/stopwatch.sh"
# shellcheck source=../lib/mutation-pool.sh
. "$ENGINE_ROOT/scripts/lib/mutation-pool.sh"
# shellcheck source=../lib/mutant-suite-run.sh
. "$ENGINE_ROOT/scripts/lib/mutant-suite-run.sh"
mut_pool_init
MUT_WALL_T0="$(sw_now_ms)"

_mutant_body() {
    local name="$1" want="$2" rel="$3" old="$4" new="$5" why="$6"
    local dir="$SANDBOX/$name"
    build "$dir"

    if ! python3 "$SANDBOX/mutate.py" "$dir/$rel" "$old" "$new" 2>"$dir/mutate.err"; then
        printf '  FAIL  %s — the mutation did not apply\n' "$name"
        sed 's/^/          /' "$dir/mutate.err"
        return 1
    fi

    # The run stops at the mutant's named FAIL line (scripts/lib/mutant-suite-run.sh,
    # hunt part 3 finding 9): in this suite a printed FAIL line always ends the run
    # red, and the stop matches the want as a fixed string, which is stricter than the
    # unescaped witness test below; when that line never appears the run
    # finishes and the test below decides, exactly as before.
    mutant_suite_run "$dir/out.txt" "$want" bash "$dir/scripts/hooks/mechanical-findings.test.sh"
    if [ "$MUTANT_STOPPED" = 1 ]; then
        printf '  PASS  %s — removing it turns %s red (stopped at that line)\n' "$name" "$want"
        return 0
    fi
    local rc=$MUTANT_RC
    if [ "$rc" -eq 0 ]; then
        printf '  FAIL  %s — the suite still PASSED without this property.\n' "$name"
        printf '          %s\n' "$why"
        return 1
    fi
    if ! grep -qF "FAIL  $want" "$dir/out.txt"; then
        printf '  FAIL  %s — the suite went red, but NOT at %s (so the red is unrelated).\n' "$name" "$want"
        grep '  FAIL' "$dir/out.txt" | sed 's/^/          /'
        return 1
    fi
    printf '  PASS  %s — removing it turns %s red\n' "$name" "$want"
    return 0
}
# mutant <name> ... — a SUBMISSION, not an execution. The body above is unchanged
# except that it returns its verdict instead of incrementing a counter: it runs
# in a pool worker, which is a subshell, so an increment in there would mutate a
# copy and be discarded. The pool prints the bodies in DECLARATION order, so this
# harness's report is byte-identical to the serial one but for the durations.
mutant() {
    mut_pool_submit "$1" _mutant_body "$@"
}

echo "=== mechanical findings: every property, proven load-bearing by removing it ==="

# The control first: the unmutated suite must be GREEN in this sandbox, or
# every "red" below is a red that was already there.
build "$SANDBOX/control"
if bash "$SANDBOX/control/scripts/hooks/mechanical-findings.test.sh" >"$SANDBOX/control.txt" 2>&1; then
    printf '  PASS  control — the unmutated suite is green (%s)\n' "$(tail -1 "$SANDBOX/control.txt" | sed 's/^ *//')"
    PASS=$((PASS + 1))
else
    printf '  FAIL  control — the unmutated suite is already RED; nothing below means anything\n'
    grep '  FAIL' "$SANDBOX/control.txt" | sed 's/^/          /'
    echo ""
    echo "  0 mutant(s) killed, 1 survived or misfired"
    exit 1
fi

H="scripts/hooks/notice-mechanical-findings.sh"
L="scripts/lib/mechanical-findings.sh"
P="scripts/lib/mechanical-findings.py"
T="scripts/mechanical-findings-lint.sh"

# --- 1. FINDING --------------------------------------------------------------
mutant no-skip-window "1b " "$P" \
    '                if not any(SKIP_WORD_RE.search(w) for w in window):' \
    '                if True:' \
    "a suite named in a workflow is not a finding; a suite named AND skipped is. Without the window every run line is an exclusion — and a.test.sh (1c) is reported too."

mutant comment-is-a-runner "1e " "$P" \
    '        if is_comment(text) or IGNORE_RE.search(path):' \
    '        if IGNORE_RE.search(path):' \
    "a harness named only in a comment is run by nobody; counting the comment hides z.mutation.sh."

mutant self-reference-runs "1d " "$P" \
    '        callers = {p for p in named.get(base, set()) if p != h}' \
    '        callers = named.get(base, set())' \
    "a harness's own header names it in its Run-directly line; counting that as a caller hides every orphan."

mutant comment-is-a-test "1g " "$P" \
    '    for path, n, text in refs:\n        if is_comment(text):\n            continue\n        for needle in needles:\n            if needle in text:\n                named.add(needle)' \
    '    for path, n, text in refs:\n        for needle in needles:\n            if needle in text:\n                named.add(needle)' \
    "h3 is named only in a test's comment; a comment is not a test."

mutant census-lies "1i " "$P" \
    '    census["unrun-harness"] = len(harnesses)' \
    '    census["unrun-harness"] = 0' \
    "the positive probe: a class that reports zero subjects examined cannot be told from a class that never ran."

# --- 2. WRITING ------------------------------------------------------------
mutant no-warrant "2c " "$P" \
    '    return "**State:** `OPEN` — " + ", ".join(stamps), None' \
    '    return "**State:** `OPEN` — `%s/%s`@`-`" % (f["prefix"], f["subject"]), None' \
    "a row without a real object-id stamp is a row the landing guard refuses at the next land; the stamp must come from identity()."

mutant no-evidence-stamp "2c " "$P" \
    '    for rel in [f["subject"]] + list(f.get("evidence") or []):' \
    '    for rel in [f["subject"]]:' \
    "the workflow that carries the exclusion must be pinned too, or fixing the workflow leaves the row current."

mutant key-not-written "2b " "$P" \
    '            "`finding:%s` | %s |"' \
    '            "`found:%s` | %s |"' \
    "the key inside the row IS the identity; without it every run writes the row again."

mutant append-at-top "2e " "$P" \
    '    return last["line0"] + len(last["span"]) - 1' \
    '    return last["line0"] - 1' \
    "rows go at the END of the section's table, after the last row, not before it."

mutant writer-names-nobody "2g " "$P" \
    'not by a person: ' \
    '' \
    "a row must say a machine wrote it, or it reads like a judgment somebody made."

# --- 3. IDENTITY -------------------------------------------------------------
mutant no-dedup "3a " "$P" \
    '    return key in known' \
    '    return False' \
    "the same defect on the next run must be the same row; without the one predicate both dedup sites are off and the row is written again."

mutant known-reported-as-new "3b " "$P" \
    '        if has_row(known, k):\n            if known[k]["closed"]:' \
    '        if False:\n            if known[k]["closed"]:' \
    "a finding that already has a row must be reported KNOWN with its id, not NEW — the sweep-time lookup is what the report and the notice are built from."

# --- 5. GONE / CONTRADICTION --------------------------------------------------
mutant gone-is-silent "5a " "$P" \
    '        if k in produced or info["closed"]:\n            continue\n        gone.append((k, info["id"]))' \
    '        continue\n        gone.append((k, info["id"]))' \
    "a row describing a defect the tree no longer has is the staleness this record's contract exists to remove."

mutant closed-is-fine "5c " "$P" \
    '            if known[k]["closed"]:\n                rows_out.append(("CLOSED-BUT-PRESENT", k, known[k]["id"], f["headline"]))' \
    '            if False:\n                rows_out.append(("CLOSED-BUT-PRESENT", k, known[k]["id"], f["headline"]))' \
    "a row that says CLOSED over a finding the tree still has is two statements disagreeing; one of them must be named."

# --- 6. EXEMPTION ------------------------------------------------------------
mutant bare-marker-exempts "6b " "$P" \
    '        if len(why) >= EXEMPT_MIN_REASON:\n            return why' \
    '        return why or "(bare marker)"' \
    "a bare marker must exempt nothing; the reason is the declaration."

mutant short-reason-exempts "6c " "$P" \
    '        if len(why) >= EXEMPT_MIN_REASON:' \
    '        if len(why) >= 0:' \
    "'finding-exempt: no' is not a reason; a marker has to say WHY where a reviewer reads it."

mutant exemption-silent "6a " "$T" \
    '$1=="EXEMPT" {printf' \
    '$1=="NEVER" {printf' \
    "an exemption that is honored and not shown decays into a rumor — this is the defect the suite's own first run had."

# --- 7. THE HOOK -------------------------------------------------------------
mutant hook-does-not-write "7c " "$H" \
    'mf_sweep write' \
    'mf_sweep' \
    "the whole point: the hook writes the row; a hook that only reports leaves the retyping to a person."

mutant hook-silent-on-write "7a " "$H" \
    'stop_notice_abnormal "$STATE" "MECHANICAL SWEEP: ${PIECES} Detail: scripts/mechanical-findings-lint.sh"' \
    'stop_notice_normal ""' \
    "rows written into somebody else's working tree, uncommitted, must be announced."

mutant hook-blocks "7b " "$H" \
    'stop_notice_abnormal "$STATE" "MECHANICAL SWEEP: ${PIECES} Detail: scripts/mechanical-findings-lint.sh"\nexit 0' \
    'stop_notice_abnormal "$STATE" "MECHANICAL SWEEP: ${PIECES} Detail: scripts/mechanical-findings-lint.sh"\nexit 2' \
    "a Stop hook that refuses turns over a coverage fact is the hook that gets waived."

mutant hook-announces-every-turn "7i " "$H" \
    'stop_notice_abnormal "$STATE" "MECHANICAL SWEEP:' \
    'stop_notice_abnormal "$STATE:$RANDOM" "MECHANICAL SWEEP:' \
    "a line under every turn is a line the eye is trained to skip, and then muted."

mutant gone-does-not-speak "7g " "$H" \
    'if [ -n "${MF_GONE_IDS:-}" ]; then' \
    'if false; then' \
    "the finding disappearing is exactly the moment the row must be closed; the operator has to hear it."

mutant receipt-hides-known "7f " "$L" \
    'echo "findings:      ${MF_N_FINDINGS:-0}  new ${MF_N_NEW:-0}  known ${MF_N_KNOWN:-0}' \
    'echo "findings:      ${MF_N_FINDINGS:-0}  new ${MF_N_NEW:-0}  known 0' \
    "a silent turn's receipt must prove the silence came from a sweep that saw every finding."

mutant standdown-writes-no-receipt "7h " "$H" \
    '    MF_VERDICT="STOOD-DOWN"\n    mf_receipt "$RECEIPT"' \
    '    MF_VERDICT="STOOD-DOWN"' \
    "a stand-down with no receipt cannot be told from a hook that never ran."

# --- 8. BLIND IS LOUD ----------------------------------------------------------
mutant no-table-is-fine "8a " "$P" \
    '    if not any(it.get("governed") for it in items):' \
    '    if False:' \
    "a governed section that parses to zero rows is an unread record, not an empty one."

mutant broken-reads-clean "8b " "$H" \
    'MECHANICAL SWEEP SWEPT NOTHING: ${MF_BROKEN_REASON:-unknown}' \
    'MECHANICAL SWEEP: clear again: ${MF_BROKEN_REASON:-unknown}' \
    "a failure that reads like a clean sweep is the whole failure class, restated."

mutant lock-ignored "8e " "$P" \
    '        ok, why = take_lock(lock_dir)' \
    '        ok, why = True, ""' \
    "two sessions can reach one record; the second writer must refuse, not race."

# --- the verdict ------------------------------------------------------------
# Drained rather than accumulated: PASS/FAIL below come from the workers' exit
# codes, and a worker that left no exit code is counted as a FAILURE. The tally
# that follows is unchanged and still decides this harness's exit status.
# ADDITIVE, NOT ASSIGNMENT, and that is a correction found by measurement rather
# than by reading: mechanical-findings.mutation.sh scores one case BEFORE its
# mutants, and `PASS="$MUT_POOL_PASS"` silently discarded it. A tally that
# overwrites an earlier verdict is a green fraction over a case that ran and was
# thrown away. Harnesses that score nothing beforehand are unaffected, because
# adding to zero is assignment.
mut_pool_drain
# A harness that declared mutants and ran NONE must not exit 0 -- see
# mut_pool_require_submissions for the run where exactly that happened.
mut_pool_require_submissions "$(basename "$0")"
PASS=$(( PASS + MUT_POOL_PASS ))
FAIL=$(( FAIL + MUT_POOL_FAIL ))
mut_pool_report_line "$(( $(sw_now_ms) - MUT_WALL_T0 ))"
mut_pool_cleanup

echo ""
echo "  $PASS mutant(s) killed, $FAIL survived or misfired"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
