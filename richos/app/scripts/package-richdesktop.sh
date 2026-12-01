#!/usr/bin/env bash
# Build a verified RichDesktop.app in a new output directory. The suite re-signs it with its identity.
set -euo pipefail

configuration=debug
if [ "${1:-}" = "--embedded" ]; then
  configuration=release
  shift
fi
if [ "$#" -ne 1 ] || [[ "$1" != /* || "$1" == */ ]]; then
  echo "Usage: $0 [--embedded] /absolute/new-output-directory" >&2
  exit 2
fi
output="$1"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
machine_lib="$root/richos/engine/scripts/lib"
# shellcheck source=../../engine/scripts/lib/machine-settings.sh
. "$machine_lib/machine-settings.sh"
richos_machine_settings
cache="$(python3 "$machine_lib/machine_settings.py" cache)"
checkout_key="$(printf '%s' "$root" | shasum -a 256 | cut -c1-10)"
build="$cache/richdesktop/proof/$checkout_key"
package="$root/richos/tools/richdesktop"
scripts="$root/richos/app/scripts"

version="${RICHOS_SUITE_VERSION:-}"
if [ -z "$version" ]; then
  version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$scripts/../src-tauri/Cargo.toml" | head -1)"
fi
suite_stamp="$(python3 "$scripts/lib/suite_version.py" resolve "$version")"
read -r suite_base suite_build <<< "$suite_stamp"
suite_build="${RICHOS_SUITE_BUILD:-$suite_build}"

swift_args=(--package-path "$package" --scratch-path "$build" --configuration "$configuration" --product RichDesktop)
if [ "$configuration" = release ]; then
  swift_args+=(-Xswiftc -file-prefix-map -Xswiftc "$root=/build/richos" -Xlinker -S)
fi
python3 "$machine_lib/native-work.py" -- swift build "${swift_args[@]}"

mkdir "$output"
complete=0
trap 'if [ "$complete" -eq 0 ]; then rm -rf -- "$output"; fi' EXIT
app="$output/RichDesktop.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/RichDesktop"
plist="$app/Contents/Info.plist"
install -m 755 "$build/$configuration/RichDesktop" "$binary"
install -m 644 "$package/Info.plist" "$plist"
install -m 644 "$package/MenuBarPointer.png" "$package/RichDesktop.icns" "$app/Contents/Resources/"
fonts="$root/richos/app/ui/fonts"
install -m 644 "$fonts/Inter-Variable.woff2" "$fonts/Newsreader-Regular.woff2" \
  "$fonts/LICENSE-Inter.txt" "$fonts/LICENSE-Newsreader.txt" "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $suite_base" -c "Add :CFBundleVersion string $suite_build" "$plist"
if [ "$configuration" = release ]; then
  /usr/libexec/PlistBuddy -c "Add :RichOSSuiteVersion string $version" "$plist"
  while IFS= read -r rpath; do
    case "$rpath" in
      @*|/usr/lib/*|/System/*) ;;
      *) install_name_tool -delete_rpath "$rpath" "$binary" ;;
    esac
  done < <(otool -l "$binary" | awk '$1 == "cmd" { in_rpath = ($2 == "LC_RPATH") }
    in_rpath && $1 == "path" { sub(/^ *path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }')
fi
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
complete=1
