#!/usr/bin/env bash
# run-tests: no-host-screen: compiles the suite bridge and parses the RichFinder and Output handlers without launching the app
# run-tests: inputs richos/app/scripts/richdesktop-suite.test.sh richos/app/src-tauri/Cargo.toml richos/app/src-tauri/Cargo.lock richos/app/src-tauri/src/richdesktop.rs richos/app/src-tauri/src/glance_chat.rs richos/app/src-tauri/src/main.rs richos/app/ui/main.js richos/app/ui/output-panel.js richos/engine/scripts/lib/native-work.py
# run-tests: covers richos/app/src-tauri/src/richdesktop.rs
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
if [ "$(uname -s)" != Darwin ] || ! command -v node >/dev/null 2>&1; then
  echo '  NOT RUN  richdesktop-suite: macOS and Node are required'
  exit 2
fi
cargo_path="$(command -v cargo || true)"
if [ -z "$cargo_path" ] && [ -x "$HOME/.cargo/bin/cargo" ]; then cargo_path="$HOME/.cargo/bin/cargo"; fi
if [ -z "$cargo_path" ]; then
  echo '  NOT RUN  richdesktop-suite: Cargo is required'
  exit 2
fi
node --check "$root/richos/app/ui/main.js"
node --check "$root/richos/app/ui/output-panel.js"
check_args=(check --locked --manifest-path "$root/richos/app/src-tauri/Cargo.toml")
python3 "$root/richos/engine/scripts/lib/native-work.py" -- "$cargo_path" "${check_args[@]}"
printf '  ok  richdesktop-suite: native bridge and both webview handlers checked\n'
