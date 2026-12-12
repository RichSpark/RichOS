#!/usr/bin/env bash
# run-tests: no-host-screen: model tests, native application build and signature verification
# run-tests: inputs richos/app/scripts/richdesktop.test.sh richos/app/scripts/package-richdesktop.sh richos/app/scripts/lib/suite_version.py richos/app/ui/fonts/Inter-Variable.woff2 richos/app/ui/fonts/Newsreader-Regular.woff2 richos/app/ui/fonts/LICENSE-Inter.txt richos/app/ui/fonts/LICENSE-Newsreader.txt richos/app/src-tauri/Cargo.toml richos/tools/richdesktop richos/engine/scripts/lib/native-work.py richos/engine/scripts/lib/machine-settings.sh richos/engine/scripts/lib/machine_settings.py
# run-tests: covers richos/tools/richdesktop/Sources/RichDesktopCore/WorkingLayout.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/WorkingLayoutTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/LayoutStore.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/LayoutStoreTests.swift richos/tools/richdesktop/Sources/RichDesktopApp/DockCommandPanel.swift richos/tools/richdesktop/Sources/RichDesktopApp/RestingWindows.swift richos/tools/richdesktop/Sources/RichDesktopCore/RestingDesktop.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/RestingDesktopTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockCancel.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockCancelTests.swift richos/tools/richdesktop/Sources/RichDesktopApp/DockGrips.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockControls.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockControlsTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockAdjustment.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockAdjustmentTests.swift richos/tools/richdesktop/Sources/RichDesktopApp/NativeOrder.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockOrder.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockOrderTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockSizing.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockSizingTests.swift richos/tools/richdesktop/Sources/RichDesktopApp/DockDrag.swift richos/tools/richdesktop/Sources/RichDesktopApp/DockInput.swift richos/tools/richdesktop/Sources/RichDesktopApp/DockOutline.swift richos/tools/richdesktop/Sources/RichDesktopApp/DockPlacement.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockDrop.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockDropTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockArrangement.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockArrangementTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/DockLayout.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/DockLayoutTests.swift richos/app/scripts/package-richdesktop.sh richos/tools/richdesktop/Info.plist richos/tools/richdesktop/Package.swift richos/tools/richdesktop/MenuBarPointer.png richos/tools/richdesktop/RichDesktop.icns richos/tools/richdesktop/Sources/RichDesktopCore/CanvasArrangement.swift richos/tools/richdesktop/Sources/RichDesktopCore/CanvasGeometry.swift richos/tools/richdesktop/Sources/RichDesktopCore/WheelNavigation.swift richos/tools/richdesktop/Sources/RichDesktopCore/Workspace.swift richos/tools/richdesktop/Tests/RichDesktopCoreTests/WorkspaceTests.swift richos/tools/richdesktop/Sources/RichDesktopApp/CanvasSurface.swift richos/tools/richdesktop/Sources/RichDesktopApp/SweepReveal.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopPanels.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopPreferences.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopLogin.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopShortcuts.swift richos/tools/richdesktop/Sources/RichDesktopApp/NativeFocus.swift richos/tools/richdesktop/Sources/RichDesktopApp/NativeWindows.swift richos/tools/richdesktop/Sources/RichDesktopApp/RichDesktop.swift richos/tools/richdesktop/Sources/RichDesktopApp/SavedViewsPanel.swift richos/tools/richdesktop/Sources/RichDesktopApp/WindowPicker.swift richos/tools/richdesktop/Sources/RichDesktopApp/SaveFramingSheet.swift richos/tools/richdesktop/Sources/RichDesktopApp/SourceRestore.swift richos/tools/richdesktop/Sources/RichDesktopApp/SuiteSources.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopTiming.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopUpdate.swift richos/tools/richdesktop/Tests/RichDesktopAppTests/DesktopUpdateTests.swift richos/tools/richdesktop/Tests/RichDesktopAppTests/DesktopShortcutTests.swift richos/tools/richdesktop/Sources/RichDesktopCore/SuiteWindowRequest.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopDesign.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopSettings.swift richos/tools/richdesktop/Sources/RichDesktopApp/WorkspaceBar.swift richos/tools/richdesktop/Sources/RichDesktopApp/MembersPanel.swift richos/tools/richdesktop/Sources/RichDesktopApp/DesktopGestures.swift richos/tools/richdesktop/Sources/RichDesktopApp/WindowEdges.swift richos/tools/richdesktop/Tests/RichDesktopAppTests/DesktopResizeDragTests.swift richos/tools/richdesktop/Tests/RichDesktopAppTests/CompactRecoveryTests.swift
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

TMPDIR="$scratch" bash "$root/richos/app/scripts/package-richdesktop.sh" "$scratch/bundle"
desktop="$scratch/bundle/RichDesktop.app"
identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$desktop/Contents/Info.plist")"
if [ "$identifier" != app.richos.richdesktop ] || [ ! -x "$desktop/Contents/MacOS/RichDesktop" ]; then
  echo '  FAIL  richdesktop: missing app executable or incorrect bundle identity' >&2
  exit 1
fi
pointer="$desktop/Contents/Resources/MenuBarPointer.png"
if ! cmp -s "$pointer" "$root/richos/tools/richdesktop/MenuBarPointer.png"; then
  echo '  FAIL  richdesktop: missing or altered menu bar pointer' >&2
  exit 1
fi
printf '  ok  richdesktop: signed application built and identified\n'
icon="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$desktop/Contents/Info.plist")"
if [ "$icon" != RichDesktop.icns ] || ! cmp -s "$desktop/Contents/Resources/$icon" "$root/richos/tools/richdesktop/RichDesktop.icns"; then
  echo '  FAIL  richdesktop: missing or altered application icon' >&2
  exit 1
fi
printf '  ok  richdesktop: signed application declares and ships its icon\n'

# This release defers screen capture. Keep an executable check alongside the
# source, so an old permission or preference cannot start it indirectly.
binary="$desktop/Contents/MacOS/RichDesktop"
libraries="$(otool -L "$binary")"
imports="$(nm -u "$binary")"
if [[ "$libraries" == *ScreenCaptureKit* ]] ||
   [[ "$imports" =~ CG(Request|Preflight)ScreenCaptureAccess|CGWindowListCreateImage|CGDisplayCreateImage ]]; then
  echo '  FAIL  richdesktop: the signed application can access screen capture' >&2
  exit 1
fi
printf '  ok  richdesktop: signed application has no screen capture imports\n'
