#!/usr/bin/env bash
#
# ci-affected-units.test.sh — the diff-to-unit mapping, and the premise it rests on.
#
# WHAT IS PROVEN:
#
#   A1   A changed suite selects itself.
#   A2   A changed file selects the sibling suite named after it.
#   A3   A changed file selects every suite that NAMES its basename. This is the
#        rule that carries the mapping.
#   A4   A change under the sectioned suite selects only the SECTIONS whose own
#        bodies mention the name, not all of them — the whole point of --only.
#   A5   THE PREMISE, RE-DERIVED RATHER THAN TRUSTED: every file under
#        scripts/hooks/ is named by at least one suite. The mapping is only
#        sufficient while that holds, so this case fails the moment it stops
#        holding, in the same run that makes it stop.
#   A6   A changed EXECUTABLE that no suite names is reported, and with --strict
#        it FAILS. An unmapped executable is the dangerous case: the gate would
#        otherwise certify the push against an empty set.
#   A7   Prose and data that no suite names map to nothing WITHOUT failing —
#        that is correct for a docs-only diff, and it is announced rather than
#        left implicit.
#   A8   A path outside richos/engine/ selects nothing here: app/ and tools/ have their
#        own workflows.
#   A9   The output is sorted and deduplicated, so a file named by six suites
#        does not produce six copies of one unit.
#   A10  THE REGRESSION: hooks/hooks.json and spawn-guard-audience.declaration
#        each select spawn-guard-audience.test.sh. Five guards landed
#        registered and undeclared (found by zach-opus-canary3 at fff77cb0)
#        because neither file's basename appeared, as a literal string, in any
#        *.test.sh — the wrapper only execed the .py that actually checks them.
#   A11  A committed range whose only change is one hook's timeout, in hooks.json
#        and settings.local.json, selects at most what that hook's script selects;
#        any other registration change keeps the inventory readers (2026-10-05).
#
# A NOTE ON THE FIXTURES FOR A6 AND A7: the invented file names are assembled
# from fragments at runtime rather than written as literals. Written out, they
# would appear in THIS file, `grep -lF` would find this suite naming them, and
# the "unmapped" cases would map — which is what happened on the first attempt,
# and is a fair demonstration that rule 3 works.
#
# Exit 0 = all cases pass; exit 1 = at least one failure.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
AFF="$SCRIPT_DIR/ci-affected-units.sh"
UNITS="$SCRIPT_DIR/ci-units.sh"
SECTIONED="scripts/hooks/contract-integrity.test.sh"

PASS=0; FAIL=0
SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/ci-affected-test.XXXXXX")" && [ -n "$SANDBOX" ] || exit 1
SANDBOX="$(CDPATH='' cd -- "$SANDBOX" && pwd -P)" || exit 1
trap 'rm -rf "$SANDBOX"' EXIT
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }

[ -f "$AFF" ] || { echo "FATAL: missing $AFF" >&2; exit 1; }

echo "=== ci-affected-units tests ==="

aff() { bash "$AFF" "$@" 2>"$SANDBOX/err"; }

# --- A1 --------------------------------------------------------------------
OUT="$(aff --paths richos/engine/scripts/lib/leak-canary.test.sh)"
if printf '%s\n' "$OUT" | grep -qxF 'scripts/lib/leak-canary.test.sh'; then
    ok "A1   a changed suite selects itself"
else
    bad "A1   got: $OUT"
fi

# --- A2 --------------------------------------------------------------------
OUT="$(aff --paths richos/engine/scripts/lib/leak-canary.sh)"
if printf '%s\n' "$OUT" | grep -qxF 'scripts/lib/leak-canary.test.sh'; then
    ok "A2   a changed file selects the sibling suite named after it"
else
    bad "A2   got: $OUT"
fi

# --- A3 --------------------------------------------------------------------
# run-all-tests.sh is named by run-all-tests.test.sh and by others; the point is
# that the mapping finds a suite that merely MENTIONS the basename.
OUT="$(aff --paths richos/engine/scripts/run-all-tests.sh)"
if printf '%s\n' "$OUT" | grep -qxF 'scripts/run-all-tests.test.sh'; then
    ok "A3   a changed file selects suites that name its basename"
else
    bad "A3   got: $OUT"
fi

# --- A4 --------------------------------------------------------------------
# guard-model-ceiling.sh is asserted by the sectioned suite's MC and MC6
# sections. The mapping must select those and not all 24.
if [ -f "$ENGINE_ROOT/scripts/hooks/guard-model-ceiling.sh" ]; then
    OUT="$(aff --paths richos/engine/scripts/hooks/guard-model-ceiling.sh)"
    N_SEC_SELECTED="$(printf '%s\n' "$OUT" | grep -c "^$SECTIONED:" || true)"
    N_SEC_TOTAL="$(bash "$UNITS" units | cut -f1 | grep -c "^$SECTIONED:" || true)"
    if [ "${N_SEC_SELECTED:-0}" -gt 0 ] && [ "${N_SEC_SELECTED:-0}" -lt "${N_SEC_TOTAL:-0}" ]; then
        ok "A4   one guard selects $N_SEC_SELECTED of $N_SEC_TOTAL sections, not all of them"
    else
        bad "A4   selected $N_SEC_SELECTED of $N_SEC_TOTAL sections — a per-guard change should not cost the whole suite"
    fi
else
    bad "A4   scripts/hooks/guard-model-ceiling.sh is missing, so section narrowing cannot be shown"
fi

# --- A5: THE PREMISE ------------------------------------------------------
# The mapping is sufficient only while every hook is named by some suite. That
# was measured once, on 2026-09-10, at 96 of 96. Measuring it once is not the
# same as it staying true, so it is re-derived here on every run.
UNNAMED=0
UNNAMED_NAMES=""
SUITE_LIST="$SANDBOX/suites.txt"
bash "$UNITS" suites > "$SUITE_LIST"
while IFS= read -r h; do
    [ -n "$h" ] || continue
    b="$(basename "$h")"
    hit=0
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        if grep -qF -- "$b" "$ENGINE_ROOT/$s" 2>/dev/null; then hit=1; break; fi
    done < "$SUITE_LIST"
    if [ "$hit" -eq 0 ]; then
        UNNAMED=$((UNNAMED + 1))
        UNNAMED_NAMES="$UNNAMED_NAMES $b"
    fi
done < <(find "$ENGINE_ROOT/scripts/hooks" -maxdepth 1 -type f -name '*.sh' ! -name '*.test.sh' 2>/dev/null | LC_ALL=C sort)
N_HOOKS="$(find "$ENGINE_ROOT/scripts/hooks" -maxdepth 1 -type f -name '*.sh' ! -name '*.test.sh' 2>/dev/null | grep -c . || true)"
if [ "$UNNAMED" -eq 0 ] && [ "${N_HOOKS:-0}" -gt 0 ]; then
    ok "A5   all $N_HOOKS hook(s) are named by at least one suite — the premise the diff mapping rests on still holds"
else
    bad "A5   $UNNAMED of $N_HOOKS hook(s) are named by NO suite:$UNNAMED_NAMES"
    printf '          A diff touching one of those selects nothing, so the required gate would certify\n'
    printf '          the push against an empty set. Give it a suite, or make a suite name it.\n'
fi

# --- A6: an unmapped executable ------------------------------------------
# A path that does not exist and that nothing names: `.sh` is enough to classify
# it as executable machinery, so this case needs no file on disk.
#
# THE NAMES ARE ASSEMBLED AT RUNTIME, and that is not a flourish. The first
# version of these two cases spelled the invented file names out as literals,
# and both cases failed — because THIS FILE then contained those literals, so
# `grep -lF <basename>` correctly found a suite naming them and the paths were
# not unmapped at all. The mapping worked; the fixture was self-referential. So
# the basenames below exist only as concatenations and appear in no file.
GHOST_SH="richos/engine/scripts/hooks/zz$(printf '%s' '-nobody-names-')probe.sh"
GHOST_MD="richos/engine/docs/zz$(printf '%s' '-untested-')note.md"

OUT="$(aff --paths "$GHOST_SH" || true)"
if grep -q 'named by NO suite' "$SANDBOX/err"; then
    ok "A6a  an unmapped executable is reported by name"
else
    bad "A6a  an unmapped executable was not reported"; sed 's/^/          /' "$SANDBOX/err"
fi
bash "$AFF" --paths "$GHOST_SH" --strict >/dev/null 2>&1
if [ "$?" -eq 1 ]; then
    ok "A6b  --strict FAILS on an unmapped executable rather than certifying the push against nothing"
else
    bad "A6b  --strict did not fail on an unmapped executable"
fi

# --- A7: prose maps to nothing, and says so ------------------------------
OUT="$(aff --paths "$GHOST_MD" --strict || true)"
RC=$?
if [ "$RC" -eq 0 ] && [ -z "$(printf '%s' "$OUT" | grep -v '^$' || true)" ] \
   && grep -q 'NOTHING TO RUN' "$SANDBOX/err"; then
    ok "A7   prose maps to nothing, exits 0, and announces it rather than leaving it implicit"
else
    bad "A7   rc=$RC out='$OUT'"; sed 's/^/          /' "$SANDBOX/err"
fi

# --- A8: outside the engine ----------------------------------------------
OUT="$(aff --paths app/src/main.rs,tools/thing.py || true)"
if [ -z "$(printf '%s' "$OUT" | grep -v '^$' || true)" ]; then
    ok "A8   paths outside richos/engine/ select nothing — app/ and tools/ have their own workflows"
else
    bad "A8   got: $OUT"
fi

# --- A9: sorted and unique ----------------------------------------------
OUT="$(aff --paths richos/engine/scripts/lib/leak-canary.sh,richos/engine/scripts/lib/leak-canary.test.sh)"
DUPES="$(printf '%s\n' "$OUT" | grep -v '^$' | LC_ALL=C sort | uniq -d | grep -c . || true)"
SORTED="$(printf '%s\n' "$OUT" | grep -v '^$' | LC_ALL=C sort | tr '\n' ' ')"
ASIS="$(printf '%s\n' "$OUT" | grep -v '^$' | tr '\n' ' ')"
if [ "${DUPES:-0}" -eq 0 ] && [ "$SORTED" = "$ASIS" ]; then
    ok "A9   the unit list is sorted and deduplicated"
else
    bad "A9   dupes=$DUPES sorted='$SORTED' as-is='$ASIS'"
fi

# --- A10: THE REGRESSION — a guard can be registered and never declared -----
# hooks/hooks.json is the registration surface and spawn-guard-audience.declaration
# is the classification checked against it; a diff touching either must select
# spawn-guard-audience.test.sh, or the completeness check it runs never gets a
# scoped run and a guard can land registered and undeclared, as five did.
OUT="$(aff --paths richos/engine/hooks/hooks.json)"
if printf '%s\n' "$OUT" | grep -qxF 'scripts/lib/spawn-guard-audience.test.sh'; then
    ok "A10a a change to hooks/hooks.json selects spawn-guard-audience.test.sh"
else
    bad "A10a hooks/hooks.json did not select spawn-guard-audience.test.sh — got: $OUT"
fi
OUT="$(aff --paths richos/engine/spawn-guard-audience.declaration)"
if printf '%s\n' "$OUT" | grep -qxF 'scripts/lib/spawn-guard-audience.test.sh'; then
    ok "A10b a change to spawn-guard-audience.declaration selects spawn-guard-audience.test.sh"
else
    bad "A10b spawn-guard-audience.declaration did not select spawn-guard-audience.test.sh — got: $OUT"
fi

# --- A11: A TIMEOUT-ONLY HOOK EDIT SELECTS THAT HOOK'S CONSUMERS (2026-10-05) ---
# The hold-leak merge (34c54f9f4) changed shell-evidence.sh's timeout from 5 to 86400 in
# hooks/hooks.json and .claude/settings.local.json. Those two lines selected 54 and 29 units,
# every PreToolUse inventory reader with all its sections and every suite naming
# settings.local.json, though no suite reads the value. The same edit, committed in a private
# copy of this engine, must select at most what the hook's own script selects. A positive
# control keeps the wide rule for a change that is NOT timeout-only (a new statusMessage).
A11="$SANDBOX/a11"
mkdir -p "$A11/richos/engine"
( cd "$ENGINE_ROOT" && git ls-files -z --cached --others --exclude-standard ) | python3 -c '
import os, shutil, sys
source, target = sys.argv[1], sys.argv[2]
for rel in sys.stdin.buffer.read().decode().split("\0"):
    path, copy = os.path.join(source, rel), os.path.join(target, rel)
    if rel and (os.path.islink(path) or os.path.isfile(path)):
        os.makedirs(os.path.dirname(copy), exist_ok=True)
        if os.path.islink(path):
            os.symlink(os.readlink(path), copy)
        else:
            shutil.copy2(path, copy)
' "$ENGINE_ROOT" "$A11/richos/engine"
a11git() { git -C "$A11" -c core.hooksPath=/dev/null -c user.name=fixture -c user.email=fixture@example.invalid "$@"; }
a11git init -q && a11git add -A && a11git commit -qm base
a11_edit() { # <file> timeout|status — one textual edit of shell-evidence.sh's registration, as a person makes it
    python3 - "$1" "$2" <<'PY'
import re, sys
path, mode = sys.argv[1], sys.argv[2]
text = open(path).read()
pattern = re.compile(r'(shell-evidence\.sh[^\n]*\n[ \t]*"timeout":[ \t]*)([0-9]+)')
if mode == "timeout":
    text, n = pattern.subn(lambda m: m.group(1) + str(int(m.group(2)) + 7), text, count=1)
else:
    text, n = pattern.subn(lambda m: m.group(1) + m.group(2) + ',\n            "statusMessage": "fixture"', text, count=1)
if n != 1:
    sys.exit("fixture: no shell-evidence.sh registration with a timeout in " + path)
open(path, "w").write(text)
PY
}
a11_edit "$A11/richos/engine/hooks/hooks.json" timeout
a11_edit "$A11/richos/engine/.claude/settings.local.json" timeout
a11git commit -qam "timeout only"
A11_SEL="$A11/richos/engine/scripts/ci-affected-units.sh"
A11_RANGE="$(bash "$A11_SEL" --range HEAD^..HEAD 2>"$SANDBOX/a11.err")"
A11_OWN="$(bash "$A11_SEL" --paths richos/engine/scripts/hooks/shell-evidence.sh 2>/dev/null)"
A11_EXTRA="$(comm -23 <(printf '%s\n' "$A11_RANGE" | grep . | LC_ALL=C sort) <(printf '%s\n' "$A11_OWN" | grep . | LC_ALL=C sort))"
A11_N="$(printf '%s\n' "$A11_RANGE" | grep -c . || true)"
if [ -n "$A11_RANGE" ] && [ -z "$A11_EXTRA" ]; then
    ok "A11a a timeout-only edit of one hook selects only that hook's consumers ($A11_N unit(s))"
else
    bad "A11a a timeout-only edit selected $A11_N unit(s), these beyond shell-evidence.sh's own consumers: $(printf '%s' "$A11_EXTRA" | tr '\n' ' ')"
    sed 's/^/          /' "$SANDBOX/a11.err" | tail -5
fi
a11git reset -q --hard HEAD^
a11_edit "$A11/richos/engine/hooks/hooks.json" status
a11git commit -qam "a registration field that is not the timeout"
A11_WIDE="$(bash "$A11_SEL" --range HEAD^..HEAD 2>/dev/null)"
if printf '%s\n' "$A11_WIDE" | grep -qxF 'scripts/lib/spawn-guard-audience.test.sh' \
   && [ "$(printf '%s\n' "$A11_WIDE" | grep -c .)" -gt "$(printf '%s\n' "$A11_OWN" | grep -c .)" ]; then
    ok "A11b POSITIVE CONTROL: any other registration change keeps the inventory readers"
else
    bad "A11b a statusMessage change no longer selects the inventory readers: $(printf '%s' "$A11_WIDE" | tr '\n' ' ')"
fi

# Voice imports cross directories inside the component; metadata must select code tests.
for input in voice/models/model-pins.json voice/models/model-costs.json voice/tests/support/harness.mjs; do
    OUT="$(aff --paths "richos/engine/$input")"
    if printf '%s\n' "$OUT" | grep -qxF 'voice/tests/run.test.sh'; then
        ok "voice dependency selects its core suite: $input"
    else
        bad "voice dependency selected no core suite: $input"
    fi
done

echo ""
if [ "$FAIL" -eq 0 ]; then
    echo "=== ci-affected-units tests: all $PASS passed ==="
    exit 0
fi
echo "=== ci-affected-units tests: $PASS passed, $FAIL FAILED ===" >&2
exit 1
