#!/usr/bin/env bash
#
# mutation-harness.test.sh — A MUTATION HARNESS MUST NOT BE ABLE TO LEAVE THE
# SHIPPED ENGINE MODIFIED, WHATEVER KILLS IT.
#
# ===========================================================================
# THE DEFECT THIS PINS
# ===========================================================================
# On 2026-09-05 an engineer working in this repository saw the SHIPPED
# guard-worktree-isolation.sh — the spawn gate — sitting in a live tree with
# its clause-6 comparison flipped from `-gt` to `-lt`: the model-tier gate
# enforcing the exact inverse of the CEO's ceiling, refusing upgrades and
# waving downgrades through. It was a mutant from that guard's own mutation
# harness, which mutated the shipped file in place and restored it with
#
#     trap 'restore; rm -f "$BAK"' EXIT
#
# That run finished, so the guard went back. AN `EXIT` TRAP IS A PROMISE
# CONDITIONAL ON EXITING: it does not survive `kill -9`, an OOM kill, a power
# cut, or a terminal that goes away. And `~/.claude/richos-engine` is a symlink
# to the main checkout, so the file at risk is the operator's live enforcement.
# Both affected harnesses are invoked by contract-integrity.test.sh, so the
# window was open on every CI verify, not only on a hand-run harness.
#
# ===========================================================================
# HOW IT IS PROVEN HERE, AND WHY IT IS NOT A SIMULATION
# ===========================================================================
# A test that "simulates a crash" by returning early proves nothing about a
# crash. So this suite actually sends `kill -9` to the harness's PROCESS GROUP
# while a mutation is live, and then looks at the file.
#
# It runs the same kill twice, against two synthetic harnesses that differ ONLY
# in the mechanism:
#   OLD SHAPE — mutate the shipped file, restore in an EXIT trap. This is the
#               NEGATIVE CONTROL, and it has to come out DAMAGED. If it did
#               not, this suite could not detect damage at all and its verdict
#               on the new shape would be worthless.
#   NEW SHAPE — mutate a copy from mutation_sandbox_engine. Must come out
#               UNTOUCHED, in contents AND mtime.
#
# AND THE CONTROL IS CHECKED FOR *WHY* IT FAILS, not merely that it does. Each
# case asserts that a mutation was OBSERVED LIVE before the kill, and that the
# process was really dead after it. Without those, "untouched" for the new
# shape would be satisfied by killing it before it did anything — which is
# exactly the wrong-reason pass this project keeps finding. That is not a
# hypothetical here either: the first hand-run of this experiment on
# 2026-09-05 killed the real isolation harness at 240s, during its baseline
# suite run, before any mutation existed. It reported "untouched" and proved
# nothing.
#
# WHAT THIS SUITE DOES NOT COVER, by name:
#   - It does not run the two REAL harnesses to completion under a kill. The
#     isolation harness needs about 320s before its first mutation exists, and
#     a suite that costs six minutes to make one assertion gets skipped. The
#     real harnesses carry that proof themselves, at run time, as their M99
#     case — which asserts the shipped guard's contents AND mtime across their
#     whole run, and which runs every time they do.
#   - Section 4 below is therefore a STRUCTURAL check on those two files, and
#     a structural check is a proxy. It is named as one rather than counted as
#     the kill proof.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0
FAIL=0
SANDBOX="$(mktemp -d "${TMPDIR:?}/mutation-harness-test.XXXXXX")" && [ -n "$SANDBOX" ] || exit 1
SANDBOX="$(CDPATH='' cd -- "$SANDBOX" && pwd -P)" || exit 1
trap 'rm -rf "$SANDBOX"' EXIT

# THE SUITE GETS ITS OWN $TMPDIR, the same shape as
# mutation-harness-guards.test.sh. Two reasons, and both are load-bearing:
#   1. mut_refuse_recursive_copy (added 2026-09-18, commit 84708285) refuses a
#      SOURCE under $TMPDIR — a mutant running mutants. $SANDBOX came from
#      mktemp, so it IS under the operator's $TMPDIR, and the fixture engine
#      below lived in it. Every copy of it was refused for that reason, and
#      section 2 and 3b/3c went red on 2026-09-18 for a rule working exactly
#      as designed. With $TMPDIR moved INSIDE the sandbox, the fixture sits
#      beside scratch rather than in it, which is what a shipped engine is.
#   2. Section 2 kills a harness that allocates a scratch sandbox. With the
#      operator's $TMPDIR and ledger, every run's kill -9 would leave a
#      directory in the real scratch root and a row in the real scratch
#      ledger. Here both land under $SANDBOX, and the EXIT trap above takes
#      them: test data never touches live data.
export TMPDIR="$SANDBOX/tmp"
# Fixture harnesses are timed against kills here; an outer run's worker budget (proof-run.py)
# must not make them queue for tokens, so it does not reach this suite.
unset RICHOS_WORKER_TOKENS RICHOS_WORKER_TOKENS_TOOL MUT_WORKER_TOKEN
export CLAUDE_CONFIG_DIR="$SANDBOX/claude"
mkdir -p "$TMPDIR" "$CLAUDE_CONFIG_DIR/state"

ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '          %s\n' "$2"; FAIL=$((FAIL + 1)); }

# shellcheck source=tree-witness.sh
. "$ENGINE_ROOT/scripts/lib/tree-witness.sh"
tw_pick_mtime "$SANDBOX"

echo "=== mutation-harness: a kill -9 must not damage the shipped engine ==="

# ---------------------------------------------------------------------------
# 0. The witness this suite depends on must itself be able to see a rewrite.
#    If it cannot, every verdict below is "no difference detected" for the
#    wrong reason, and section 1's control would fail to fail.
# ---------------------------------------------------------------------------
PROBE="$SANDBOX/witness-probe"
printf 'original\n' > "$PROBE"
W1="$(tw_file_witness "$PROBE")"
printf 'mutated!\n' > "$PROBE"
W2="$(tw_file_witness "$PROBE")"
if [ "$W1" != "$W2" ]; then
    ok "0a  the witness sees a content change — so a 'no change' verdict below means something"
else
    bad "0a  the witness sees a content change" "tw_file_witness returned '$W1' for both, so nothing below can detect damage"
fi
printf 'original\n' > "$PROBE"
W3="$(tw_file_witness "$PROBE")"
if tw_mtime_available; then
    if [ "$W3" != "$W1" ]; then
        ok "0b  and it sees a RESTORE: identical bytes written back still move the witness, so 'never opened for writing' is a checkable claim"
    else
        bad "0b  the witness sees a restore" "identical bytes written back gave the same witness even though an mtime was available; 'never touched' and 'put back' would be indistinguishable"
    fi
else
    ok "0b  no sub-second mtime format proved itself here, so this run can only check CONTENTS: 'never touched' and 'written and restored' are indistinguishable, and that is stated rather than assumed"
fi

# ---------------------------------------------------------------------------
# The shared fixture: a fake engine with a fake guard, and a marker line that
# a "mutation" removes. The guard is not the real engine's; the LIBRARY the
# harness runs on is, copied whole.
#
# THE FIXTURE IS DERIVED, NOT HAND-LISTED, because the hand list is how this
# suite broke. On 2026-09-17 (commit 09f1eca1) mutation_copy_engine began
# requiring ecs/ and agents/, which mega-lander/app.py needs at import. The
# real engine has both; this fixture had neither, so every copy of it failed at
# `cp -R "$src/ecs"`, and 2a, 3b and 3c went red for a production change that
# was correct. On 2026-09-18 (commit 84708285) mutation_sandbox_engine began
# sourcing scratch.sh from its own directory; the fixture carried two
# hand-picked libraries and not that one. So:
#   - every directory mutation_copy_engine REQUIRES (a `cp -R ... || return 1`
#     line) is read from the function itself and created here with a marker
#     file, and 3c checks each marker arrives. A directory added to the copy
#     list tomorrow is in this fixture tomorrow.
#   - every library in the real scripts/lib/ is copied, so whatever the harness
#     sources from its own directory is there.
#   - every single FILE it requires (a `cp "$src/F" "$dir/F" || return 1` line)
#     is read the same way. On 2026-09-30 the function began requiring
#     spawn-guard-audience.declaration; the fixture still derived only the
#     directories, every copy of it failed at that `cp`, and 2a and 3b went red
#     for a production change that was correct -- the 09-17 break again, one
#     level down. 3c checks each required file arrives, 3d that the real engine
#     has it.
# ---------------------------------------------------------------------------
FAKE_ENG="$SANDBOX/fake-engine"
REQUIRED_DIRS="$(awk '/^mutation_copy_engine\(\)/{f=1; next} f && /^}/{exit} f' \
        "$ENGINE_ROOT/scripts/lib/mutation-harness.sh" \
    | sed -nE 's#^[[:space:]]*cp -R "\$src/([A-Za-z0-9._-]+)" "\$dir/([A-Za-z0-9._-]+)" \|\| return 1[[:space:]]*$#\1#p')"
REQUIRED_FILES="$(awk '/^mutation_copy_engine\(\)/{f=1; next} f && /^}/{exit} f' \
        "$ENGINE_ROOT/scripts/lib/mutation-harness.sh" \
    | sed -nE 's#^[[:space:]]*cp "\$src/([A-Za-z0-9._-]+)" "\$dir/([A-Za-z0-9._-]+)" \|\| return 1[[:space:]]*$#\1#p')"
mkdir -p "$FAKE_ENG/scripts/hooks" "$FAKE_ENG/scripts/lib" "$FAKE_ENG/hooks"
for d in $REQUIRED_DIRS; do
    mkdir -p "$FAKE_ENG/$d"
    printf '# fixture marker for %s/\n' "$d" > "$FAKE_ENG/$d/.fixture-marker"
done
for f in $REQUIRED_FILES; do
    printf '# fixture marker for %s\n' "$f" > "$FAKE_ENG/$f"
done
printf '# fixture feature code\n' > "$FAKE_ENG/mega-lander/workspaces.py"
printf '# fixture predicate\n' > "$FAKE_ENG/ass-kicker/brief-scope.py"
printf 'PROTECTED_PATHS="app"\n' > "$FAKE_ENG/orchestration.config"
printf '0.0.0-fixture\n' > "$FAKE_ENG/VERSION"
cp "$ENGINE_ROOT"/scripts/lib/*.sh "$FAKE_ENG/scripts/lib/"
FAKE_GUARD="$FAKE_ENG/scripts/hooks/fake-guard.sh"
cat > "$FAKE_GUARD" <<'GUARDEOF'
#!/usr/bin/env bash
# A stand-in for a shipped guard. THE_LOAD_BEARING_LINE below is what a
# mutant removes, so its absence is unambiguous damage.
THE_LOAD_BEARING_LINE=1
exit 0
GUARDEOF
GUARD_PRISTINE="$(cat "$FAKE_GUARD")"

# run_and_kill <harness-path> — start it in its own process group, wait until a
# mutation is observably live SOMEWHERE, kill -9 the group, confirm death.
# Sets: RK_SAW_SHIPPED, RK_SAW_SANDBOX, RK_DEAD, RK_EXITED_EARLY.
#
# RK_EXITED_EARLY: the harness ended ON ITS OWN before any mutation was seen, so
# no kill landed on anything. On 2026-09-18 section 2's harness died FATAL in
# mutation_sandbox_engine on every run, and 2a reported "killed mid-mutation"
# with no word of the FATAL; the cause took a bisect to find. rk_why prints
# what the harness said, so the next red names its cause.
run_and_kill() {
    local harness="$1" deadline pid
    RK_SAW_SHIPPED=0; RK_SAW_SANDBOX=0; RK_DEAD=0; RK_EXITED_EARLY=0
    set -m
    bash "$harness" >"$SANDBOX/harness.out" 2>&1 &
    pid=$!
    set +m
    deadline=$(( $(date +%s) + 60 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        kill -0 "$pid" 2>/dev/null || { RK_EXITED_EARLY=1; break; }
        if ! grep -q THE_LOAD_BEARING_LINE "$FAKE_GUARD" 2>/dev/null; then RK_SAW_SHIPPED=1; break; fi
        if [ -f "$SANDBOX/mutation-was-applied" ]; then RK_SAW_SANDBOX=1; break; fi
        sleep 0.05
    done
    kill -9 -"$pid" 2>/dev/null || kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    kill -0 "$pid" 2>/dev/null || RK_DEAD=1
}

# rk_why — the failure detail for a case that saw no live mutation.
rk_why() {
    if [ "$RK_EXITED_EARLY" -eq 1 ]; then
        printf 'the harness EXITED ON ITS OWN before any mutation was observed (no kill landed on anything); its last output: %s' \
            "$(tail -5 "$SANDBOX/harness.out" 2>/dev/null | tr '\n' '|')"
    else
        printf 'no mutation was observed within 60s, and the harness was still running when it was killed'
    fi
}

# ---------------------------------------------------------------------------
# 1. THE NEGATIVE CONTROL: the old shape, killed mid-mutation, MUST be damaged.
# ---------------------------------------------------------------------------
OLD="$SANDBOX/old-shape.sh"
cat > "$OLD" <<OLDEOF
#!/usr/bin/env bash
set -uo pipefail
GUARD="$FAKE_GUARD"
BAK="\$(mktemp)"
cp "\$GUARD" "\$BAK"
restore() { cp "\$BAK" "\$GUARD"; }
trap 'restore; rm -f "\$BAK"' EXIT
grep -v THE_LOAD_BEARING_LINE "\$BAK" > "\$GUARD"
sleep 120
OLDEOF
W_BEFORE="$(tw_file_witness "$FAKE_GUARD")"
run_and_kill "$OLD"
if [ "$RK_SAW_SHIPPED" -eq 1 ]; then
    ok "1a  the control had a LIVE mutation in the shipped file when the kill was sent — it was not killed before it did anything"
else
    bad "1a  the control was killed mid-mutation" "$(rk_why) — so 1b cannot be attributed to the kill"
fi
if [ "$RK_DEAD" -eq 1 ]; then
    ok "1b  and kill -9 really killed it — this is a crash, not an early return dressed as one"
else
    bad "1b  the control process is dead" "it survived kill -9, so its EXIT trap may simply not have run yet"
fi
if grep -q THE_LOAD_BEARING_LINE "$FAKE_GUARD" 2>/dev/null; then
    bad "1c  THE CONTROL MUST COME OUT DAMAGED" "the old shape was killed mid-mutation and the shipped file is intact. This suite therefore cannot detect the damage it exists to detect, and its verdict in section 2 is worthless"
else
    ok "1c  DAMAGED, as it must be: the EXIT trap did not survive kill -9 and the shipped file is still mutated — this is the 2026-09-05 defect, reproduced"
fi
# Put the fixture back by hand; the harness could not.
printf '%s\n' "$GUARD_PRISTINE" > "$FAKE_GUARD"

# ---------------------------------------------------------------------------
# 2. THE NEW SHAPE: same kill, same moment, shipped file untouched.
# ---------------------------------------------------------------------------
NEW="$SANDBOX/new-shape.sh"
cat > "$NEW" <<NEWEOF
#!/usr/bin/env bash
set -uo pipefail
. "$FAKE_ENG/scripts/lib/mutation-harness.sh"
mutation_sandbox_engine "$FAKE_ENG"
G="\$MUT_SANDBOX_ENGINE/scripts/hooks/fake-guard.sh"
trap 'rm -rf "\$MUT_SANDBOX_DIR"' EXIT
grep -v THE_LOAD_BEARING_LINE "\$G" > "\$G.tmp" && mv "\$G.tmp" "\$G"
grep -q THE_LOAD_BEARING_LINE "\$G" || : > "$SANDBOX/mutation-was-applied"
sleep 120
NEWEOF
W_BEFORE="$(tw_file_witness "$FAKE_GUARD")"
rm -f "$SANDBOX/mutation-was-applied"
run_and_kill "$NEW"
if [ "$RK_SAW_SANDBOX" -eq 1 ]; then
    ok "2a  the new shape had a LIVE mutation in its SANDBOX when the kill was sent — so 2c is not the free pass you get by killing early"
else
    bad "2a  the new shape was killed mid-mutation" "$(rk_why) — so 'untouched' below proves nothing: it is what killing it before it started would also give"
fi
if [ "$RK_DEAD" -eq 1 ]; then
    ok "2b  and kill -9 really killed it — no EXIT trap ran"
else
    bad "2b  the new-shape process is dead" "it survived kill -9"
fi
W_AFTER="$(tw_file_witness "$FAKE_GUARD")"
if ! grep -q THE_LOAD_BEARING_LINE "$FAKE_GUARD" 2>/dev/null; then
    bad "2c  the shipped file is UNTOUCHED" "it was mutated: the new shape is writing to the shipped tree after all"
elif [ "$W_AFTER" != "$W_BEFORE" ]; then
    bad "2c  the shipped file is UNTOUCHED" "contents survived but the witness moved ($W_BEFORE -> $W_AFTER): it was opened for writing, and a kill in a narrower window could still have damaged it"
elif tw_mtime_available; then
    ok "2c  UNTOUCHED — contents AND mtime identical across a kill -9 that landed on a live mutation: the shipped file was never opened for writing"
else
    ok "2c  UNTOUCHED — contents identical across a kill -9 that landed on a live mutation. No sub-second mtime proved itself here, so this run cannot also rule out a write-and-restore; named rather than glossed"
fi

# ---------------------------------------------------------------------------
# 3. THE SANDBOX BUILDER REFUSES A SOURCE THAT IS NOT AN ENGINE.
#    A harness carrying on against an empty sandbox would report every mutant
#    "caught" by a guard that is not there — green over nothing, again.
# ---------------------------------------------------------------------------
# 3.0 first, because 3b and 3c are only as good as the fixture: a derivation
# that silently found nothing would build a fixture missing every directory,
# and 3b would go red with a message about the function rather than the parse.
case " $(echo $REQUIRED_DIRS) " in
    *" scripts "*" hooks "*|*" hooks "*" scripts "*)
        ok "3.0 the fixture was derived from mutation_copy_engine's own copy list: $(echo $REQUIRED_DIRS)" ;;
    *)
        bad "3.0 the fixture was derived from mutation_copy_engine's copy list" "the parse found '$(echo $REQUIRED_DIRS)', which lacks scripts or hooks — the function's copy lines changed shape, so update the sed pattern in this suite, not the fixture by hand" ;;
esac
case " $(echo $REQUIRED_FILES) " in
    *" orchestration.config "*)
        ok "3.0 and its required single files from the same list: $(echo $REQUIRED_FILES)" ;;
    *)
        bad "3.0 the required single files were derived from mutation_copy_engine's copy list" "the parse found '$(echo $REQUIRED_FILES)', which lacks orchestration.config — the function's file copy lines changed shape, so update the sed pattern in this suite, not the fixture by hand" ;;
esac

EMPTY="$SANDBOX/not-an-engine"
mkdir -p "$EMPTY"
if ( . "$ENGINE_ROOT/scripts/lib/mutation-harness.sh"; mutation_copy_engine "$SANDBOX/dest-a" "$EMPTY" ) 2>/dev/null; then
    bad "3a  mutation_copy_engine refuses a non-engine source" "it accepted a directory with no scripts/hooks and no orchestration.config"
else
    ok "3a  mutation_copy_engine refuses a source that is not a readable engine root"
fi
if ( . "$ENGINE_ROOT/scripts/lib/mutation-harness.sh"; mutation_copy_engine "$SANDBOX/dest-b" "$FAKE_ENG" ) 2>/dev/null; then
    ok "3b  and accepts one that is — so 3a was the check firing, not the function being broken"
else
    bad "3b  mutation_copy_engine accepts a real engine root" "it refused the fixture engine, so 3a proves nothing"
fi
MISSING_IN_COPY=""
for d in $REQUIRED_DIRS; do
    [ -f "$SANDBOX/dest-b/$d/.fixture-marker" ] || MISSING_IN_COPY="$MISSING_IN_COPY $d/"
done
for f in $REQUIRED_FILES; do
    [ -f "$SANDBOX/dest-b/$f" ] || MISSING_IN_COPY="$MISSING_IN_COPY $f"
done
for f in scripts/hooks/fake-guard.sh scripts/lib/scratch.sh orchestration.config \
         mega-lander/workspaces.py ass-kicker/brief-scope.py; do
    [ -f "$SANDBOX/dest-b/$f" ] || MISSING_IN_COPY="$MISSING_IN_COPY $f"
done
if [ -n "$REQUIRED_DIRS" ] && [ -z "$MISSING_IN_COPY" ]; then
    ok "3c  the copy carries the whole mechanical layer, not one file — the missing-dependency trap the old in-place harnesses cited"
else
    bad "3c  the copy carries the mechanical layer" "the sandbox is missing:${MISSING_IN_COPY:- the derived directory list itself (see 3.0)}"
fi

# 3d — THE OTHER DRIFT. The fixture follows the copy list, so it can no longer
# lag it; but the copy list can name a directory the REAL engine does not have,
# and then every real harness dies FATAL in mutation_sandbox_engine. A stat per
# directory, not a copy: this costs nothing.
MISSING_IN_ENGINE=""
for d in $REQUIRED_DIRS; do
    [ -d "$ENGINE_ROOT/$d" ] || MISSING_IN_ENGINE="$MISSING_IN_ENGINE $d/"
done
for f in $REQUIRED_FILES; do
    [ -f "$ENGINE_ROOT/$f" ] || MISSING_IN_ENGINE="$MISSING_IN_ENGINE $f"
done
if [ -n "$REQUIRED_DIRS" ] && [ -z "$MISSING_IN_ENGINE" ] && [ -f "$ENGINE_ROOT/orchestration.config" ]; then
    ok "3d  the real engine root has every directory and file mutation_copy_engine requires, so the real harnesses can build their sandbox"
else
    bad "3d  the real engine root has every directory the copy requires" "absent from $ENGINE_ROOT:${MISSING_IN_ENGINE:- orchestration.config or the derived list (see 3.0)} — every real mutation harness would refuse to start"
fi

# ---------------------------------------------------------------------------
# 4. STRUCTURAL, AND SAID TO BE STRUCTURAL: the two harnesses that carried the
#    defect use the sandbox. This is a proxy for sections 1-2, not a repeat of
#    them; their own M99 case is the run-time proof.
# ---------------------------------------------------------------------------
for h in guard-worktree-isolation guard-worktree-removal; do
    F="$ENGINE_ROOT/scripts/hooks/$h.mutation.sh"
    if [ ! -f "$F" ]; then
        bad "4  $h.mutation.sh exists" "not found at $F"
        continue
    fi
    if grep -q 'mutation_sandbox_engine' "$F"; then
        ok "4a  $h.mutation.sh builds a sandbox instead of mutating the shipped guard"
    else
        bad "4a  $h.mutation.sh builds a sandbox" "it does not call mutation_sandbox_engine, so it may be mutating the shipped tree again"
    fi
    # The old shape is recognizable by a GUARD assigned under the source engine
    # root. Matching the assignment rather than the word 'trap' keeps this
    # honest: the new shape still has a trap, and should.
    if grep -qE '^(GUARD|SUITE)="\$SRC_ENG/' "$F"; then
        bad "4b  $h.mutation.sh does not point GUARD at the shipped tree" "GUARD or SUITE resolves under SRC_ENG, which is the real engine root"
    else
        ok "4b  $h.mutation.sh points neither GUARD nor SUITE at the shipped tree"
    fi
    if grep -q 'SHIPPED_GUARD' "$F" && grep -q 'M99' "$F"; then
        ok "4c  $h.mutation.sh witnesses the shipped guard across its own run (M99)"
    else
        bad "4c  $h.mutation.sh witnesses the shipped guard (M99)" "no run-time check that it left the shipped file alone"
    fi
done


# ---------------------------------------------------------------------------
# 5. A MUTATION HARNESS MUST NOT LOSE A CASE IT HAS ALREADY FOUND.
#
# THE DEFECT THIS PINS. guard-worktree-isolation.mutation.sh and
# guard-worktree-removal.mutation.sh both detected an expected-red case with
#
#     printf '%s' "$out" | grep -qE "^  FAIL  ${want}" || missing="$missing $want"
#
# `grep -q` exits the instant it matches and closes the pipe. `$out` is about
# 11 KB, which bash's printf writes in several stdio-sized write(2)s, so when
# grep wins the race the next write gets EPIPE and printf dies of SIGPIPE with
# 141. Those files run under `set -o pipefail`, so the PIPELINE reports 141 —
# nonzero — and `|| missing=` fired on a case grep had just FOUND. The harness
# then printed `UNPROVEN <id> <- red but NOT at: <case>` and, three lines
# below, DUMPED that same case in its own FAIL list: the dump greps without
# `-q`, reads to EOF, never closes the pipe early, and so never loses what
# detection lost. One report, one string, two readers, two answers.
#
# It was escalated twice as an unexplained intermittent — 2026-09-13 against
# WTI1, 2026-09-14 against WTR1 — and read as a flaky guard both times. It is
# not: the guards are sound and no assertion here is weakened. Measured on
# ubuntu:24.04 at the real 11 KB size with the match on line 1, it is 1/300
# idle and 9/300 under 48-way CPU oversubscription; with the match at the END
# of the output it is 0/300, because grep then reads to EOF and there is no
# early close to race. The variable is match POSITION, not output size, which
# is why iteration counts at 11 KB came back clean and why macOS did not
# reproduce it.
#
# WHY THE CONTROL BELOW IS DETERMINISTIC RATHER THAN A RERUN OF THAT RACE. A
# test that has to win a 3%-of-the-time race is a test that reports green for
# the wrong reason 97% of the time. Once the payload exceeds the pipe buffer
# the writer MUST block and MUST still be writing when the reader leaves, so
# the false miss stops being a race and becomes a certainty: measured 20/20 on
# ubuntu:24.04 and 20/20 on macOS at 1 MB, and 40/40 on macOS at 680 KB. The
# control therefore fails the same way on every platform this suite runs on,
# and it is CHECKED for failing — if 5a ever comes out clean, 5b proves
# nothing and this section says so instead of passing.
# ---------------------------------------------------------------------------
CD_TARGET='  FAIL  S3.the-case-detection-is-looking-for'
CD_FILLER="$(yes '  ok    filler ..............................................' 2>/dev/null | head -n 16384 || true)"
CD_OUT="$CD_TARGET
$CD_FILLER"

# The payload must genuinely contain the case, or every verdict below is
# "not found" for the boring reason.
if grep -qE "^  FAIL  S3\." <<<"$CD_OUT" && [ "${#CD_OUT}" -gt 262144 ]; then
    ok "5.0 the probe payload contains the case and exceeds the pipe buffer (${#CD_OUT} bytes) — so a 'not found' below is a defect, not an absence"
else
    bad "5.0 the probe payload contains the case and is larger than the pipe buffer" \
        "built ${#CD_OUT} bytes; nothing in section 5 can distinguish a lost case from a missing one"
fi

# 5a — NEGATIVE CONTROL. The retired idiom, verbatim, under pipefail.
cd_old_shape() { printf '%s' "$CD_OUT" 2>/dev/null | grep -qE "^  FAIL  S3\."; }
cd_old_shape; CD_OLD_RC=$?
if [ "$CD_OLD_RC" -ne 0 ]; then
    ok "5a  CONTROL: the retired \`printf | grep -q\` idiom loses a case that IS present (rc=$CD_OLD_RC) — so this suite can detect the defect"
else
    bad "5a  CONTROL: the retired idiom loses a case that is present" \
        "it returned 0, so it did not reproduce the defect here and 5b's green would prove nothing about the fix"
fi

# 5b — THE FIX, on the identical payload. A here-string puts no second process
# in the pipeline, so pipefail has nothing to misreport.
cd_new_shape() { grep -qE "^  FAIL  S3\." <<<"$CD_OUT"; }
cd_new_shape; CD_NEW_RC=$?
if [ "$CD_NEW_RC" -eq 0 ]; then
    ok "5b  the shipped shape finds the same case on the same payload (rc=0)"
else
    bad "5b  the shipped shape finds the same case on the same payload" \
        "rc=$CD_NEW_RC — the fix does not hold"
fi

# 5c — and a grep that could not RUN must not be reported as a case that was
# not FOUND. `|| missing=` conflated the two, which is how a transport failure
# became a verdict about a mutant. An invalid ERE gives a real rc=2.
cd_triage() { # returns: 0 found, 1 missing, 2 fault
    local rc; grep -qE "$1" <<<"$CD_OUT" 2>/dev/null; rc=$?
    case "$rc" in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
}
cd_triage "^  FAIL  S3\."; CD_T_FOUND=$?
cd_triage "^  FAIL  NOPE-NOT-HERE"; CD_T_MISS=$?
cd_triage "[unterminated"; CD_T_FAULT=$?
if [ "$CD_T_FOUND" -eq 0 ] && [ "$CD_T_MISS" -eq 1 ] && [ "$CD_T_FAULT" -eq 2 ]; then
    ok "5c  exit-code triage separates found / not-found / could-not-run (0,1,2) — 'red but NOT at' is reachable only on a POSITIVE no-match"
else
    bad "5c  exit-code triage separates found / not-found / could-not-run" \
        "got found=$CD_T_FOUND missing=$CD_T_MISS fault=$CD_T_FAULT; a grep that cannot run can still be laundered into a verdict about a mutant"
fi

# 5d — SOURCE-LEVEL, so the idiom cannot come back by hand. Both files carried
# it; neither may carry it for case detection again. The DUMP line
# (`printf '%s\n' "$out" | grep '^  FAIL'`) is deliberately untouched and
# deliberately not matched here: it has no `-q`, reads to EOF, and is safe.
# root-contract is here because it was the THIRD carrier of the same line. It
# had never been seen to fail, which is the only reason it was not escalated
# too — its `$out` is a whole suite's output, exactly like the other two, and
# its `if !` turned the writer's death into "the fix is not load-bearing".
for h in guard-worktree-isolation guard-worktree-removal root-contract; do
    F="$ENGINE_ROOT/scripts/hooks/$h.mutation.sh"
    if [ ! -f "$F" ]; then
        bad "5d  $h.mutation.sh exists" "not found at $F"
        continue
    fi
    # Captured first and matched from a here-string, because piping a 35 KB
    # file into `grep -q` is the exact idiom under test.
    CODE="$(grep -vE '^[[:space:]]*#' "$F")"
    if grep -qE "printf '%s' \"\\\$out\" \| grep -q" <<<"$CODE"; then
        bad "5d  $h.mutation.sh does not pipe into \`grep -q\` for case detection" \
            "the SIGPIPE-under-pipefail idiom is back; it loses cases it has already found"
    elif ! grep -q 'HARNESS FAULT' "$F"; then
        bad "5d  $h.mutation.sh triages a grep that could not run" \
            "no HARNESS FAULT path, so a non-1 grep exit is still reported as a case that was not found"
    else
        ok "5d  $h.mutation.sh detects cases without a pipe and triages a grep that could not run"
    fi
done

# ---------------------------------------------------------------------------
# 6. A MUTANT WHOSE ENGINE COPY FAILED IS NOT A MUTANT THAT WAS KILLED.
#    (hunt part 5, P5-17) _mutant_body ignored the status of the engine copy, so
#    a copy that stopped part-way (a dependency missing from the sandbox) let an
#    unfocused mutant "turn the named case red" for the wrong reason: the suite
#    died on the missing dependency, printing the expected FAIL line. The fixture
#    suite below ALWAYS prints the expected FAIL line and exits 1, so the only
#    thing that can make the mutant honest is the copy's own status.
# ---------------------------------------------------------------------------
BROKEN_ENG="$SANDBOX/fake-engine-broken-copy"
cp -R "$FAKE_ENG" "$BROKEN_ENG"
rm -rf "$BROKEN_ENG/agents"          # mutation_copy_engine's `cp -R agents` now fails
printf '#!/usr/bin/env bash\necho "  FAIL  W1 the named case"\nexit 1\n' > "$BROKEN_ENG/scripts/fake-suite.sh"
cat > "$SANDBOX/broken-copy-harness.sh" <<BCEOF
#!/usr/bin/env bash
set -uo pipefail
. "$BROKEN_ENG/scripts/lib/mutation-harness.sh"
mutation_begin "broken-copy fixture" "scripts/fake-suite.sh"
mutant broken-copy "W1" "scripts/hooks/fake-guard.sh" "THE_LOAD_BEARING_LINE=1" "THE_LOAD_BEARING_LINE=0" "fixture"
mutation_end
BCEOF
bash "$SANDBOX/broken-copy-harness.sh" >"$SANDBOX/broken-copy.out" 2>&1; BC_RC=$?
if [ "$BC_RC" -ne 0 ] && grep -q '  FAIL  broken-copy' "$SANDBOX/broken-copy.out" \
        && ! grep -q '  PASS  broken-copy' "$SANDBOX/broken-copy.out"; then
    ok "6a  a mutant whose engine copy failed is reported FAILED and the harness exits non-zero, not credited as killed"
else
    bad "6a  a failed engine copy is not credited as a killed mutant" \
        "rc=$BC_RC; output: $(tail -8 "$SANDBOX/broken-copy.out" | tr '\n' '|')"
fi

# 6b. THE WANTED CASE LABEL IS A LITERAL (hunt part 3, 27). The fixture suite fails
#     only at "W10. other"; the mutant names "W1." -- as a regex "W1." matches
#     "W10", so the unrelated red was credited as the named case.
WRONG_ENG="$SANDBOX/fake-engine-wrong-witness"
cp -R "$FAKE_ENG" "$WRONG_ENG"
printf '#!/usr/bin/env bash\necho "  FAIL  W10. a different case"\nexit 1\n' > "$WRONG_ENG/scripts/fake-suite.sh"
cat > "$SANDBOX/wrong-witness-harness.sh" <<WWEOF
#!/usr/bin/env bash
set -uo pipefail
. "$WRONG_ENG/scripts/lib/mutation-harness.sh"
mutation_begin "wrong-witness fixture" "scripts/fake-suite.sh"
mutant wrong-witness "W1." "scripts/hooks/fake-guard.sh" "THE_LOAD_BEARING_LINE=1" "THE_LOAD_BEARING_LINE=0" "fixture"
mutation_end
WWEOF
bash "$SANDBOX/wrong-witness-harness.sh" >"$SANDBOX/wrong-witness.out" 2>&1; WW_RC=$?
if [ "$WW_RC" -ne 0 ] && ! grep -q '  PASS  wrong-witness' "$SANDBOX/wrong-witness.out"; then
    ok "6b  a different failed case (W10.) is not credited as the named witness (W1.)"
else
    bad "6b  a different failed case is credited as the named witness" \
        "rc=$WW_RC; output: $(tail -8 "$SANDBOX/wrong-witness.out" | tr '\n' '|')"
fi

# ---------------------------------------------------------------------------
# 7. THE SHIPPED ENGINE IS COPIED ONCE PER RUN, NOT ONCE PER MUTANT (hunt part
#    4 v3, V3-03). Every mutant used to copy every dependency directory from
#    the shipped tree again. A `cp` on PATH logs each call; three mutants must
#    read the shipped scripts/ once, and each must still get a sandbox of its
#    own: all three apply the SAME mutation to the same file, which fails
#    ("TARGET ABSENT") in any mutant whose file another one already changed.
# ---------------------------------------------------------------------------
CNT_ENG="$SANDBOX/fake-engine-copy-count"
cp -R "$FAKE_ENG" "$CNT_ENG"
cat > "$CNT_ENG/scripts/count-suite.sh" <<'CSEOF'
#!/usr/bin/env bash
E="$(cd "$(dirname "$0")/.." && pwd)"
if grep -q 'THE_LOAD_BEARING_LINE=1' "$E/scripts/hooks/fake-guard.sh"; then echo "  PASS  W1 the named case"; exit 0; fi
echo "  FAIL  W1 the named case"; exit 1
CSEOF
mkdir -p "$SANDBOX/cp-shim"
cat > "$SANDBOX/cp-shim/cp" <<CPEOF
#!/bin/sh
printf '%s\n' "\$*" >> "$SANDBOX/cp.log"
exec /bin/cp "\$@"
CPEOF
chmod +x "$SANDBOX/cp-shim/cp"
cat > "$SANDBOX/copy-count-harness.sh" <<CCEOF
#!/usr/bin/env bash
set -uo pipefail
. "$CNT_ENG/scripts/lib/mutation-harness.sh"
mutation_begin "copy-count fixture" "scripts/count-suite.sh"
for n in one two three; do
    mutant "copy-count-\$n" "W1" "scripts/hooks/fake-guard.sh" "THE_LOAD_BEARING_LINE=1" "THE_LOAD_BEARING_LINE=0" "fixture"
done
mutation_end
CCEOF
: > "$SANDBOX/cp.log"
PATH="$SANDBOX/cp-shim:$PATH" bash "$SANDBOX/copy-count-harness.sh" >"$SANDBOX/copy-count.out" 2>&1; CC_RC=$?
CC_COPIES="$(grep -cF -- "$CNT_ENG/scripts " "$SANDBOX/cp.log" || true)"
CC_PASSED="$(grep -c '  PASS  copy-count-' "$SANDBOX/copy-count.out" || true)"
if [ "$CC_COPIES" = 1 ]; then
    ok "7a  three mutants read the shipped engine's scripts/ once, not once each"
else
    bad "7a  the shipped engine is copied once per run" \
        "scripts/ was copied from the shipped tree $CC_COPIES time(s) for three mutants"
fi
if [ "$CC_RC" -eq 0 ] && [ "$CC_PASSED" = 3 ]; then
    ok "7b  and each mutant still had a sandbox of its own: the same mutation applied in all three"
else
    bad "7b  each mutant has a sandbox of its own" \
        "rc=$CC_RC, $CC_PASSED of 3 passed; output: $(tail -8 "$SANDBOX/copy-count.out" | tr '\n' '|')"
fi

printf '\n  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
