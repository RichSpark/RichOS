#!/usr/bin/env bash
# The phone protocol conformance corpus both native apps must pass (richos/mobile/conformance).
# Two checks, no simulator, no emulator, no device, no network:
#   1. the corpus regenerates BYTE-IDENTICALLY from the reference client modules (Node, ~1 s);
#   2. every signed request in it gets the recorded verdict from the Mac's production Rust
#      verifier, compiled in a detached test crate (cargo; seconds warm, about a minute cold),
#      and every Mac-defined expectation (attachments, FCM registration, capabilities, limits)
#      holds against the production code. A Mac that predates those additions makes the test
#      print NOT PROVEN HERE with the count, never a silent pass.
# run-tests: no-host-screen: Node and a detached Rust test crate only
# run-tests: inputs richos/app/scripts/bin/cargo richos/app/scripts/lib/cargo_identity.py richos/app/scripts/lib/machine_storage.py richos/engine/scripts/lib/machine_settings.py richos/app/scripts/native-conformance.test.sh richos/mobile/conformance richos/web/web-app/lib richos/mobile/core richos/mobile/platform/native.js richos/app/src-tauri/src/phone
# run-tests: covers richos/mobile/conformance/generate.mjs richos/mobile/conformance/generator/p256.mjs richos/mobile/conformance/generator/harness.mjs richos/mobile/conformance/generator/pairing.mjs richos/mobile/conformance/generator/signing.mjs richos/mobile/conformance/generator/transport.mjs richos/mobile/conformance/generator/events.mjs richos/mobile/conformance/generator/voice.mjs richos/mobile/conformance/generator/native.mjs richos/mobile/conformance/generator/chats.mjs richos/mobile/conformance/vectors/chats-and-jobs.json richos/mobile/conformance/vectors/index.json richos/mobile/conformance/vectors/keys.json richos/mobile/conformance/vectors/pairing.json richos/mobile/conformance/vectors/fingerprint.json richos/mobile/conformance/vectors/signing.json richos/mobile/conformance/vectors/challenge.json richos/mobile/conformance/vectors/retry.json richos/mobile/conformance/vectors/errors.json richos/mobile/conformance/vectors/events.json richos/mobile/conformance/vectors/voice.json richos/mobile/conformance/vectors/attachments.json richos/mobile/conformance/vectors/push-registration-fcm.json richos/mobile/conformance/verifier/Cargo.toml richos/mobile/conformance/verifier/build.rs richos/mobile/conformance/verifier/src/lib.rs richos/mobile/conformance/verifier/tests/corpus.rs
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/../../.." && pwd)"
CONFORMANCE="$ROOT/richos/mobile/conformance"

if ! command -v node >/dev/null 2>&1; then
  echo '  NOT RUN  native-conformance: Node is unavailable'
  exit 2
fi
node "$CONFORMANCE/generate.mjs" --check

cargo_bin="$(command -v cargo || true)"
if [[ -z "$cargo_bin" && -x "$HOME/.cargo/bin/cargo" ]]; then cargo_bin="$HOME/.cargo/bin/cargo"; fi
if [[ -z "$cargo_bin" ]]; then
  echo '  NOT RUN  native-conformance: the corpus is current, but the Rust toolchain is unavailable for the Mac verifier check'
  exit 2
fi
# Each physical checkout needs its own output. Route the detached verifier
# through the same managed workspace cache as the rest of the build.
if [[ -n "${NATIVE_CONFORMANCE_TARGET_DIR:-}" ]]; then
  export CARGO_TARGET_DIR="$NATIVE_CONFORMANCE_TARGET_DIR"
else
  cargo_bin="$DIR/bin/cargo"
fi
"$cargo_bin" test --quiet --manifest-path "$CONFORMANCE/verifier/Cargo.toml" --locked -- --nocapture
echo '  PASS  native conformance corpus current and verified by the Mac production verifier'
