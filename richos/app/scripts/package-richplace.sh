#!/usr/bin/env bash
# Embed the trusted Metal program in the executable before signing. Neither
# project files nor the runtime environment can supply executable source.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
src="$here/../native/place"
scratch="$(mktemp -d "${TMPDIR:?}/richplace-build.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
{
  echo 'let richPlaceShader = #"""'
  cat "$src/trace.metal"
  echo '"""#'
} > "$scratch/shader.swift"
python3 -B "$here/../../engine/scripts/lib/native-work.py" -- xcrun swiftc -O -j 1 \
  -target "$(uname -m)-apple-macosx13.0" -file-prefix-map "$src=/build/place" \
  -file-prefix-map "$scratch=/build/place" -Xlinker -S \
  "$src/main.swift" "$scratch/shader.swift" -o "${1:?expected output binary}"
