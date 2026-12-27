#!/usr/bin/env bash
# run-tests: no-host-screen: pure Escape transitions, native callback and selection decoding only
# run-tests: inputs richos/app/scripts/richvision.test.sh richos/app/scripts/lib/cargo-cache-env.sh richos/app/src-tauri richos/app/crates richos/app/native/vision richos/app/ui/main.js richos/engine/app/vision.md
# run-tests: covers richos/app/src-tauri/src/vision.rs richos/app/native/vision/tests/escape.c richos/app/native/vision/Escape.h
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=lib/cargo-cache-env.sh
source "$PWD/scripts/lib/cargo-cache-env.sh"
scratch="$(mktemp -d "${TMPDIR:?}/vision.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
clang -Wall -Wextra -Werror native/vision/tests/escape.c -o "$scratch/escape"
"$scratch/escape"
node --check ui/main.js
cargo test --manifest-path src-tauri/Cargo.toml --locked --bin richos-tauri vision::tests::
