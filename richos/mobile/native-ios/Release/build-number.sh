#!/usr/bin/env bash
# Prints the build number of a RichConnect iPhone build (CFBundleVersion, CURRENT_PROJECT_VERSION):
# the whole seconds from 2026-01-01T00:00Z to the committer time of the newest commit that changed
# this app's build inputs, the scheme the Android app uses for its versionCode
# (native-android/app/build.gradle.kts, AppBuildNumber).
#
#   Release/build-number.sh [<checkout> [<commit>]]     default: this checkout, HEAD
#
# The build inputs are richos/mobile/native-ios without Tools/, docs/, bin/ and README.md, the same
# set Tools/physical-device.mjs keys its store of built apps by (NOT_BUILD_INPUTS), so a reused build
# and a fresh build of the same app code carry the same number. Every change to the app numbers it
# higher, and the same app code always carries the same number, so Xcode's caches stay valid across
# commits elsewhere. Uncommitted edits carry their HEAD's number; an upload refuses them anyway.
# Every value (about 30 million in December 2026) is far above the 1 every build carried before.
#
# Every project generation exports it as RICHOS_BUILD_NUMBER (Release/generate.sh, bin/rios,
# Tools/review-walk.mjs, richos/app/scripts/native-ios-ui.test.sh) and project.yml expands it, so
# every build, Debug or Release, the CEO's app or the test copy, says which build it is. The update
# notice (UpdatePolicy) and App Store Connect both compare it as a number.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$(git -C "$HERE" rev-parse --show-prefix)"
APP="${APP%/}"
TOP="$(git -C "${1:-$HERE}" rev-parse --show-toplevel)"
COMMIT="${2:-HEAD}"
seconds="$(git -C "$TOP" log -1 --format=%ct "$COMMIT" -- "$APP" ":(exclude)$APP/Tools" ":(exclude)$APP/docs" \
  ":(exclude)$APP/bin" ":(exclude)$APP/README.md")"
if [ -z "$seconds" ]; then
  echo "build-number.sh: no commit of $APP at $COMMIT in $TOP" >&2
  exit 1
fi
number=$((seconds - 1767225600)) # 2026-01-01T00:00:00Z
if [ "$number" -lt 2 ]; then
  echo "build-number.sh: build number $number is below 2" >&2
  exit 1
fi
echo "$number"
