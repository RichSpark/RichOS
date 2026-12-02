# shellcheck shell=bash
# A nightly coordinator gives each owned command a private directory for its
# external-service clock. Standalone release commands keep their usual behavior.
release_external() {
    if [ -z "${RICHOS_PHASE_EXTERNAL_DIR:-}" ]; then
        "$@"
        return
    fi
    local marker result=0
    marker="$(mktemp "$RICHOS_PHASE_EXTERNAL_DIR/wait-XXXXXX")" || return 1
    "$@" || result=$?
    rm -f "$marker"
    return "$result"
}
