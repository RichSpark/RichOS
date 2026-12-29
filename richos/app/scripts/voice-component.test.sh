#!/usr/bin/env bash
# Source and consumer integration for engine/voice, including Rust's compiled metadata.
# run-tests: inputs richos/app/scripts/voice-component.test.sh richos/engine/scripts/lib/scratch.sh richos/engine/voice richos/engine/ecs/core/legacy_codex_move.sql richos/engine/.env.example richos/engine/scripts/lib/machine_settings.fixtures.json richos/app/crates/richos-voice richos/app/ui/assets/app-icons/richscribe-glyph.css richos/app/ui/vision-controls.json richos/engine/app/vision.md richos/engine/app/computer.md richos/app/crates/richos-core richos/app/crates/richos-command richos/app/crates/richos-search richos/app/third-party/qdrant-edge richos/engine/scripts/lib/dialect/dialect-en-US.generated.dict richos/app/Cargo.toml richos/app/scripts/bin/cargo richos/app/scripts/lib/cargo_identity.py richos/app/scripts/lib/cargo-cache-env.sh richos/app/scripts/lib/cargo-target.sh richos/tools/richpass/RichPass.html richos/tools/richpass/releases.json
# run-tests: covers richos/app/crates/richos-voice/build.rs
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VOICE="$HERE/../../engine/voice"
CARGO_BIN="$HERE/bin/cargo"
CARGO="$CARGO_BIN" node "$VOICE/tests/consumers.test.mjs"
node "$VOICE/tests/relocation.test.mjs"
node "$VOICE/tests/mutation-runner.test.mjs"

# The reduced source build needs the model subtree and the tray glyph.
APP="$(cd "$HERE/.." && pwd)"
# Register the copied workspace and all its outputs for recovery after a killed gate.
. "$HERE/../../engine/scripts/lib/scratch.sh"
SCRATCH="$(scratch_new voice-build)"
trap 'scratch_release "$SCRATCH"' EXIT
PRODUCT="$SCRATCH/product with spaces"
mkdir -p "$PRODUCT/app/crates" "$PRODUCT/engine/voice"
cp "$APP/Cargo.toml" "$APP/Cargo.lock" "$PRODUCT/app/"
# Every member the workspace manifest lists must exist in the copy, or Cargo refuses
# the whole workspace before building anything (richos-command joined with the command rule).
cp -R "$APP/crates/richos-core" "$APP/crates/richos-voice" "$APP/crates/richos-command" "$APP/crates/richos-search" "$PRODUCT/app/crates/"
# The core embeds the verified standalone RichPass artifact. Preserve that source
# dependency in the relocated workspace without copying unrelated tool sources.
mkdir -p "$PRODUCT/tools/richpass"
cp "$HERE/../../tools/richpass/RichPass.html" "$HERE/../../tools/richpass/releases.json" "$PRODUCT/tools/richpass/"
# The workspace patches qdrant-edge to the vendored copy, so the copied product carries it too.
mkdir -p "$PRODUCT/app/third-party" && cp -R "$APP/third-party/qdrant-edge" "$PRODUCT/app/third-party/"
cp -R "$VOICE/models" "$PRODUCT/engine/voice/"
# The voice build script rasterizes the shared nav rail SVG into tray masks.
GLYPH="ui/assets/app-icons/richscribe-glyph.css"
mkdir -p "$PRODUCT/app/$(dirname "$GLYPH")"
cp "$APP/$GLYPH" "$PRODUCT/app/$GLYPH"
# richos-core's library embeds the American-spelling table from the engine
# (american_spelling.rs, since 8a11f174), so the copied product carries it too.
DICT="engine/scripts/lib/dialect/dialect-en-US.generated.dict"
mkdir -p "$PRODUCT/$(dirname "$DICT")"
cp "$HERE/../../$DICT" "$PRODUCT/$DICT"
for CORE_INPUT in app/ui/vision-controls.json engine/app/vision.md engine/app/computer.md engine/.env.example engine/scripts/lib/machine_settings.fixtures.json engine/ecs/core/legacy_codex_move.sql; do
  mkdir -p "$PRODUCT/$(dirname "$CORE_INPUT")"
  cp "$HERE/../../$CORE_INPUT" "$PRODUCT/$CORE_INPUT"
done
# The original uses the configured cache. Each copy has a different workspace
# key, so its private build must leave with the copy, even if the check fails.
copy_target="$SCRATCH/cargo"
"$CARGO_BIN" run --quiet --locked --manifest-path "$APP/Cargo.toml" -p richos-voice --example model_metadata > "$SCRATCH/original.json"
"$CARGO_BIN" run --quiet --locked --target-dir "$copy_target" --manifest-path "$PRODUCT/app/Cargo.toml" -p richos-voice --example model_metadata > "$SCRATCH/copied.json"
test -f "$copy_target"/workspaces/*/debug/examples/model_metadata
cmp "$SCRATCH/original.json" "$SCRATCH/copied.json"
echo '  PASS  Rust source build without voice tools embeds the same metadata'
rm "$PRODUCT/engine/voice/models/model-pins.json"
if "$CARGO_BIN" check --quiet --locked --target-dir "$copy_target" --manifest-path "$PRODUCT/app/Cargo.toml" -p richos-voice > "$SCRATCH/missing.log" 2>&1; then
    echo '  FAIL  Rust build accepted missing canonical model data' >&2
    exit 1
fi
grep -q 'model-pins.json' "$SCRATCH/missing.log"
echo '  PASS  Rust rebuild refuses missing canonical model data'
