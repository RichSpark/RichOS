#!/usr/bin/env bash
# Prove on this Mac's real WebKit that the picture of a window (src-tauri/src/window_picture.rs, for
# Make a video and Bust a bug) is the window's page and nothing else, in its own shape, with the
# pointer where the page has it (src-tauri/examples/window_picture_probe.rs). The strip the page does
# not fill under the title bar once stood in a video as a white bar below the page.
# run-tests: no-host-screen: the probe's window is never ordered on screen, its process may not show a Dock icon, and its clicks are handed to the view rather than posted to the system
# run-tests: inputs richos/app/scripts/window-picture-probe.test.sh richos/app/src-tauri/examples/window_picture_probe.rs richos/app/src-tauri/src/window_picture.rs richos/app/src-tauri/src/dictation/appkit.rs richos/app/src-tauri/Cargo.toml richos/app/src-tauri/Cargo.lock
# run-tests: covers richos/app/src-tauri/src/window_picture.rs richos/app/src-tauri/examples/window_picture_probe.rs
set -euo pipefail
cd "$(dirname "$0")/../src-tauri"
if [ "$(uname -s)" != Darwin ]; then
  echo "=== window-picture-probe: the picture is taken on macOS only; nothing to check here ==="
  exit 0
fi
cargo run --quiet --example window_picture_probe
echo "=== window-picture-probe: all passed ==="
