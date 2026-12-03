#!/usr/bin/env bash
# One test per numbered point of docs/plans/worktree-spec-2026-09-11.md, then
# the mutation harness that proves each of them can fail (workspaces.mutation.sh).
# It also proves scripts/lib/hold_words.py, the words that hold work, through the
# SendMessage parser (workspaces.test.py NoSilentHolds; no silent holds, 2026-10-22).
# ci-units: sectioned
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_list_sections() {
    awk '/^if _section [A-Za-z0-9_.-]+; then$/ { id=$3; sub(/;$/, "", id); print id }' "${BASH_SOURCE[0]}"
}

if [ "${1:-}" = "--list" ] && [ "$#" -eq 1 ]; then
    _list_sections
    exit 0
fi

_section() {
    [ "${1:-}" = "$requested_section" ]
}

run_section() {
    local count
    count="$(_list_sections | awk 'END {print NR}')" || exit 2
    python3 -B -W ignore "$HERE/workspaces.test.py" --partition "${requested_section#cases-}" "$count" || exit 1
    exit 3  # ci-shard expects a distinct success code for a section.
}

requested_section=""
if [ "${1:-}" = "--only" ]; then
    [ "$#" -eq 2 ] || { echo "Usage: workspaces.test.sh --only SECTION" >&2; exit 2; }
    requested_section="$2"
fi
if _section cases-1; then
    run_section
fi  # _section
if _section cases-2; then
    run_section
fi  # _section
if _section cases-3; then
    run_section
fi  # _section
if _section cases-4; then
    run_section
fi  # _section
if _section cases-5; then
    run_section
fi  # _section
if _section cases-6; then
    run_section
fi  # _section
if _section cases-7; then
    run_section
fi  # _section
if _section cases-8; then
    run_section
fi  # _section
if [ "${1:-}" = "--only" ]; then
    echo "Unknown workspace test section: $requested_section" >&2
    exit 2
fi

python3 -B -W ignore "$HERE/workspaces.test.py" "$@" || exit 1
# ONLY BEFORE NIGHTLIES (hunt part 4 finding 19, 2026-09-30; the fourteen-point suite's
# ruling of 2026-09-23 applied to this one): the nightly's gates/workspace-mutants runs this
# unit with RICHOS_MUTATION_PASSES=1. Anywhere else the pass says NOT RUN and why.
if [ -z "${RICHOS_MUTATION_INNER:-}" ] && [ -f "$HERE/workspaces.mutation.sh" ]; then
    if [ "${RICHOS_MUTATION_PASSES:-}" = 1 ]; then
        bash "$HERE/workspaces.mutation.sh" || exit 1
    else
        echo "  NOT RUN  the mutation harness: it runs before each nightly (hunt part 4 finding 19); RICHOS_MUTATION_PASSES=1 runs it here"
    fi
fi
exit 0
