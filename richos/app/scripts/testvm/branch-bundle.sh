#!/usr/bin/env bash
#
# branch-bundle.sh — a walkable RichOS.app zip of THIS checkout, for run-walk.py --bundle.
#
#   testvm/branch-bundle.sh --out <zip> --engine-version V --engine-url URL --engine-sha256 SHA [--richplace] [--richfiles] [--richdesktop] [--companion] [--cleaner] [--connect] [--splash]
#
# WHY. A fix is proved on the real app in a guest before it is handed over, and a walk needs a
# bundle. A release zip is not this branch, and a debug executable copied into a release
# bundle does not start: update_startup sees a changed application with no publication receipt
# (2026-10-21, "Changed application has no publication receipt.", 0 windows). This builds the
# debug executable the guest suites already run (lib/gui-launch.sh `cargo build --bin
# richos-tauri`) and wraps it with the harness's own gui_bundle, whose Info.plist carries the
# identity the binary reports, so the app starts as itself.
#
# THE ENGINE PIN. A new user's first setup fetches the engine only when the build carries a pin
# (setup.rs engine_pin, compile-time RICHOS_ENGINE_VERSION/_URL/_SHA256; without one the setup
# refuses with EngineUnpinned), so a first-run walk needs it. Give the pin of the release whose
# engine the walk should install; a release's executable carries its own (the 1.2.1 walk of
# 2026-10-21 used engine 1.2.0, sha256 c772156f…).
#
# --richplace includes the installed path tracer so a fresh guest needs no developer tools.
#
# --richfiles also builds RichFiles from this checkout and puts it where the packaged app has it
# (package-app.sh's package_richfiles: Contents/Applications/RichFiles.app and
# Contents/Frameworks/libRichFilesIntegration.dylib), so a walk of the RichFiles page and its standalone app runs this branch's RichFiles. Without it the rail
# item is hidden (richfiles_integration.rs).
#
# --companion also puts the meeting-notes capture companion (prepare-companion.py --binary, the
# cached build) at Contents/MacOS/richos-companion, ad-hoc signed as package-app.sh signs it, so a
# meeting walk (Take Notes, the notes and their Source links) runs. Without it the app runs with no
# meeting notes (meetings.rs looks for that file).
#
# --cleaner also builds RichCleaner's native helper and metadata tools from this checkout
# (build-cleaner-resources.py, cached) and puts them where the packaged app has them
# (package-app.sh: Contents/Resources/RichCleaner), so a walk can turn RichCleaner on and choose its
# folder. Without them cleaner_native.rs refuses: "This RichOS build does not contain RichCleaner"
# (added with the round 145 build).
#
# --connect also puts the pinned RichConnect helper (prepare-connect-helper.py, cached) at
# Contents/MacOS/cloudflared, so a phone can be paired over RichConnect for RichOS in a walk. Without
# it the setup refuses: "This RichOS build is missing its Connect helper".
#
# --splash also puts the two standard opening films, their stills and sounds where the packaged app
# has them (tauri.conf.json's own list), so a start in a walk plays the film in the native player.
# Without it a start falls back to the page's own opening.
#
# --release builds the executable with `cargo build --release`, so a launch-time measurement in the
# guest (testvm/launch-speed-walk.py) times optimized code: the opening limit is a release-build
# number, and a debug build's Rust before the window is slower (the splash trials of 2026-11-14,
# whose throwaway release-bundle.sh this replaces). Run it through reserve.py with
# CARGO_BUILD_JOBS=2 on a host whose CPU breaker stops a release rustc above three cores.
#
# Unsigned (ad-hoc), never for anyone's own Mac: the guest is the only place it runs.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$HERE/../.." && pwd)"
OUT=""; ENGINE_VERSION=""; ENGINE_URL=""; ENGINE_SHA256=""; RICHPLACE=0; RICHFILES=0; RICHDESKTOP=0; COMPANION=0; CLEANER=0; CONNECT=0; SPLASH=0; PROFILE=()
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --engine-version) ENGINE_VERSION="$2"; shift 2 ;;
    --engine-url) ENGINE_URL="$2"; shift 2 ;;
    --engine-sha256) ENGINE_SHA256="$2"; shift 2 ;;
    --richplace) RICHPLACE=1; shift ;;
    --richfiles) RICHFILES=1; shift ;;
    --richdesktop) RICHDESKTOP=1; shift ;;
    --companion) COMPANION=1; shift ;;
    --cleaner) CLEANER=1; shift ;;
    --connect) CONNECT=1; shift ;;
    --splash) SPLASH=1; shift ;;
    --release) PROFILE=(--release); shift ;;
    -h|--help) sed -n '2,53p' "$0"; exit 0 ;;
    *) echo "branch-bundle.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$OUT" ] || { echo "branch-bundle.sh: --out <zip> is required" >&2; exit 2; }
[ -n "$ENGINE_VERSION" ] && [ -n "$ENGINE_URL" ] && [ -n "$ENGINE_SHA256" ] || {
  echo "branch-bundle.sh: --engine-version, --engine-url and --engine-sha256 are required: a first run cannot install an engine without a pin" >&2; exit 2; }

# Resolve the destination before entering disposable staging directories.
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac

SHA="$(git -C "$APP_DIR" rev-parse HEAD)"
JSON="$(mktemp "${TMPDIR:-/tmp}/branch-bundle.XXXXXX")"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/branch-bundle.XXXXXX")"
trap 'rm -rf "$JSON" "$STAGE"' EXIT
echo "branch-bundle.sh: building richos-tauri at $SHA with engine $ENGINE_VERSION pinned" >&2
BUILD_RUNNER=()
if [ "$RICHDESKTOP" -eq 1 ]; then
  BUILD_RUNNER=(python3 "$APP_DIR/../engine/scripts/lib/native-work.py" --)
fi
( cd "$APP_DIR/src-tauri" && RICHOS_SOURCE_SHA="$SHA" RICHOS_ENGINE_VERSION="$ENGINE_VERSION" \
    RICHOS_ENGINE_URL="$ENGINE_URL" RICHOS_ENGINE_SHA256="$ENGINE_SHA256" \
    ${BUILD_RUNNER[@]+"${BUILD_RUNNER[@]}"} cargo build ${PROFILE[@]+"${PROFILE[@]}"} --quiet --bin richos-tauri --message-format=json-render-diagnostics ) > "$JSON"
EXE="$(sed -n 's/.*"executable":"\([^"]*richos-tauri\)".*/\1/p' "$JSON" | tail -1)"
[ -x "$EXE" ] || { echo "branch-bundle.sh: cargo reported no richos-tauri executable" >&2; exit 1; }

GUI_APP_DIR="$APP_DIR"; export GUI_APP_DIR
# shellcheck source=../lib/gui-launch.sh
. "$APP_DIR/scripts/lib/gui-launch.sh"
read -r IDENTIFIER VERSION < <(gui_identity "$EXE")
gui_bundle "$STAGE/RichOS.app" "$EXE" "$IDENTIFIER" "$VERSION"
# The app's own Info.plist keys, as the packaged app has them (tauri merges src-tauri/Info.plist):
# without NSMicrophoneUsageDescription macOS ends the process the moment it asks for the
# microphone (the round 145 walk, 2026-12-10: RichOS gone right after Allow microphone).
if [ -f "$APP_DIR/src-tauri/Info.plist" ] && [ -f "$STAGE/RichOS.app/Contents/Info.plist" ]; then
  /usr/libexec/PlistBuddy -c "Merge $APP_DIR/src-tauri/Info.plist" "$STAGE/RichOS.app/Contents/Info.plist" >/dev/null
fi
mkdir -p "$STAGE/RichOS.app/Contents/Resources"
python3 "$APP_DIR/scripts/chat-sounds.py" --copy "$STAGE/RichOS.app/Contents/Resources"
install -m 644 "$APP_DIR/ui/assets/app-icons/richbrief-128.png" "$STAGE/RichOS.app/Contents/Resources/RichBrief.png"
install -m 644 "$APP_DIR/ui/fonts/Inter-Variable.woff2" "$APP_DIR/ui/fonts/Newsreader-Regular.woff2" "$STAGE/RichOS.app/Contents/Resources/"
if [ "$RICHPLACE" -eq 1 ]; then
  place_renderer="$STAGE/RichOS.app/Contents/MacOS/richplace-render"
  bash "$APP_DIR/scripts/package-richplace.sh" "$place_renderer"
  codesign --force --sign - --timestamp=none "$place_renderer"
fi
if [ "$RICHFILES" -eq 1 ]; then
  echo "branch-bundle.sh: building RichFiles from this checkout" >&2
  RICHOS_SUITE_VERSION="$VERSION" bash "$APP_DIR/scripts/package-richfiles.sh" --embedded "$STAGE/richfiles"
  mkdir -p "$STAGE/RichOS.app/Contents/Applications" "$STAGE/RichOS.app/Contents/Frameworks"
  ditto "$STAGE/richfiles/RichFiles.app" "$STAGE/RichOS.app/Contents/Applications/RichFiles.app"
  install -m 755 "$STAGE/richfiles/libRichFilesIntegration.dylib" "$STAGE/RichOS.app/Contents/Frameworks/libRichFilesIntegration.dylib"
fi
if [ "$RICHDESKTOP" -eq 1 ]; then
  RICHOS_SUITE_VERSION="$VERSION" bash "$APP_DIR/scripts/package-richdesktop.sh" --embedded "$STAGE/richdesktop"
  mkdir -p "$STAGE/RichOS.app/Contents/Applications"
  ditto "$STAGE/richdesktop/RichDesktop.app" "$STAGE/RichOS.app/Contents/Applications/RichDesktop.app"
fi
if [ "$COMPANION" -eq 1 ]; then
  # The shipping app includes this signed llama.cpp helper for local spelling and formatting.
  SEARCH_RESOURCES="$(python3 "$APP_DIR/scripts/build-search-resources.py")"
  mkdir -p "$STAGE/RichOS.app/Contents/Resources/RichFinder"
  install -m 755 "$SEARCH_RESOURCES/llama-server" "$STAGE/RichOS.app/Contents/Resources/RichFinder/llama-server"
  codesign --force --sign - --timestamp=none "$STAGE/RichOS.app/Contents/Resources/RichFinder/llama-server"
  COMPANION_BIN="$(python3 "$APP_DIR/scripts/prepare-companion.py" --binary)"
  install -m 755 "$COMPANION_BIN" "$STAGE/RichOS.app/Contents/MacOS/richos-companion"
  codesign --force --sign - --timestamp=none "$STAGE/RichOS.app/Contents/MacOS/richos-companion"
fi
if [ "$CLEANER" -eq 1 ]; then
  CLEANER_RESOURCES="$(python3 "$APP_DIR/scripts/build-cleaner-resources.py")"
  mkdir -p "$STAGE/RichOS.app/Contents/Resources"
  ditto "$CLEANER_RESOURCES" "$STAGE/RichOS.app/Contents/Resources/RichCleaner"
fi
if [ "$CONNECT" -eq 1 ]; then
  python3 "$APP_DIR/scripts/prepare-connect-helper.py" >/dev/null
  install -m 755 "$APP_DIR/src-tauri/connect-helper/cloudflared-$(uname -m | sed s/arm64/aarch64/)-apple-darwin" "$STAGE/RichOS.app/Contents/MacOS/cloudflared"
  codesign --force --sign - --timestamp=none "$STAGE/RichOS.app/Contents/MacOS/cloudflared"
fi
if [ "$SPLASH" -eq 1 ]; then
  python3 - "$APP_DIR/src-tauri" "$STAGE/RichOS.app/Contents/Resources" <<'PY'
import json, pathlib, shutil, sys
source, resources = map(pathlib.Path, sys.argv[1:])
for file, place in json.loads((source / "tauri.conf.json").read_text())["bundle"]["resources"].items():
    if place.startswith("Splash/"):
        (resources / place).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / file, resources / place)
PY
fi
codesign --force -s - "$STAGE/RichOS.app" >/dev/null 2>&1
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
( cd "$STAGE" && ditto -c -k --keepParent RichOS.app "$OUT" )
echo "bundle=$OUT commit=$SHA identity=$IDENTIFIER $VERSION engine=$ENGINE_VERSION richplace=$RICHPLACE richfiles=$RICHFILES companion=$COMPANION cleaner=$CLEANER connect=$CONNECT splash=$SPLASH profile=${PROFILE[0]:-debug}"
