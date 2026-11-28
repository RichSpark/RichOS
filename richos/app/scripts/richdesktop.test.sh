#!/usr/bin/env bash
# run-tests: no-host-screen: model, geometry, persistence and wheel input unit tests
# run-tests: inputs richos/app/scripts/richdesktop.test.sh richos/tools/richdesktop richos/engine/scripts/lib/native-work.py richos/engine/scripts/lib/machine-settings.sh richos/engine/scripts/lib/machine_settings.py
# run-tests: covers richos/tools/richdesktop/Package.swift richos/tools/richdesktop/Sources/RichDesktopCore/CanvasArrangement.swift richos/tools/richdesktop/Sources/RichDesktopCore/CanvasGeometry.swift richos/tools/richdesktop/Sources/RichDesktopCore/WheelNavigation.swift richos/tools/richdesktop/Sources/RichDesktopCore/Workspace.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/WorkspaceTests.swift
set -euo pipefail

if [ "$(uname -s)" != Darwin ] || ! command -v swift >/dev/null 2>&1; then
  echo '  NOT RUN  richdesktop: macOS and Swift are required'
  exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
machine_lib="$root/richos/engine/scripts/lib"
# shellcheck source=../../engine/scripts/lib/machine-settings.sh
. "$machine_lib/machine-settings.sh"
richos_machine_settings
cache="$(python3 "$machine_lib/machine_settings.py" cache)"
checkout_key="$(printf '%s' "$root" | shasum -a 256 | cut -c1-10)"
scratch="$(mktemp -d "${TMPDIR:?}/richdesktop-test.XXXXXXXX")"
trap 'find "$scratch" -depth -delete' EXIT

TMPDIR="$scratch" python3 "$machine_lib/native-work.py" -- swift test \
  --package-path "$root/richos/tools/richdesktop" \
  --scratch-path "$cache/richdesktop/proof/$checkout_key" >"$scratch/test.log" 2>&1 || {
    cat "$scratch/test.log"
    exit 1
  }
cat "$scratch/test.log"
count="$(awk '/Executed [1-9][0-9]* tests?, with 0 failures/ { count = $2 } END { print count + 0 }' "$scratch/test.log")"
if [ "$count" -eq 0 ]; then
  echo '  FAIL  richdesktop: Swift did not report any passing XCTest cases' >&2
  exit 1
fi
printf '  ok  richdesktop: %s XCTest cases passed\n' "$count"
