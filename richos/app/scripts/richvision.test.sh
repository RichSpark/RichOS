#!/usr/bin/env bash
# run-tests: no-host-screen: in-memory form and computer controls, pure amount matching, Escape transitions, a hand on the mouse and what was allowed with stand-ins for macOS, native callback and selection decoding only
# run-tests: inputs richos/app/scripts/richvision.test.sh richos/app/scripts/lib/cargo-cache-env.sh richos/app/src-tauri richos/app/crates richos/app/native/vision richos/app/ui/main.js richos/engine/app/vision.md richos/engine/app/computer.md
# run-tests: covers richos/app/crates/richos-core/src/vision/session.rs richos/app/crates/richos-core/src/vision/computer.rs richos/app/src-tauri/src/vision/computer.rs richos/app/src-tauri/src/vision.rs richos/app/native/vision/tests/escape.c richos/app/native/vision/tests/amount.m richos/app/native/vision/tests/mark.m richos/app/native/vision/Mark.m richos/app/native/vision/tests/hold.c richos/app/native/vision/tests/hand.m richos/app/native/vision/tests/allow.m richos/app/native/vision/tests/form.m richos/app/native/vision/tests/computer.m richos/app/native/vision/Computer.m richos/app/native/vision/Panel.m richos/app/native/vision/Panel.h richos/app/native/vision/Form.m richos/app/native/vision/Amount.h richos/app/native/vision/Escape.h richos/app/native/vision/Hold.h richos/app/native/vision/Control.m richos/app/native/vision/Allow.m richos/app/native/vision/Allow.h richos/app/native/vision/Recipients.m richos/app/native/vision/Recipients.h richos/app/native/vision/Ax.h richos/app/native/vision/Control.h richos/app/native/vision/Computer.h
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=lib/cargo-cache-env.sh
source "$PWD/scripts/lib/cargo-cache-env.sh"
scratch="$(mktemp -d "${TMPDIR:?}/vision.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
clang -Wall -Wextra -Werror native/vision/tests/escape.c -o "$scratch/escape"
"$scratch/escape"
clang -Wall -Wextra -Werror native/vision/tests/hold.c -o "$scratch/hold"
"$scratch/hold"
clang -Wall -Wextra -Werror -fobjc-arc -framework AppKit -framework ApplicationServices native/vision/tests/hand.m -o "$scratch/hand"
"$scratch/hand"
clang -Wall -Wextra -Werror -fobjc-arc -framework AppKit native/vision/tests/allow.m native/vision/Allow.m -o "$scratch/allow"
"$scratch/allow"
clang -Wall -Wextra -Werror -fobjc-arc -framework Foundation native/vision/tests/amount.m -o "$scratch/amount"
"$scratch/amount"
clang -Wall -Wextra -Werror -fobjc-arc -framework Foundation -framework Vision -framework CoreImage -framework CoreGraphics -framework CoreText -framework ImageIO native/vision/tests/mark.m -o "$scratch/mark"
"$scratch/mark"
clang -Wall -Wextra -Werror -fobjc-arc -framework AppKit -framework ApplicationServices native/vision/tests/form.m -o "$scratch/form"
"$scratch/form"
clang -Wall -Wextra -Werror -fobjc-arc -framework AppKit -framework ApplicationServices -framework ScreenCaptureKit -framework QuartzCore native/vision/tests/computer.m native/vision/{Allow,Panel,Card,Ways,Look,Eye,Hand}.m -o "$scratch/computer"
"$scratch/computer"
node --check ui/main.js
cargo test --manifest-path src-tauri/Cargo.toml --locked --bin richos-tauri vision::
cargo test --locked -p richos-core --lib -- vision::session:: vision::computer::
