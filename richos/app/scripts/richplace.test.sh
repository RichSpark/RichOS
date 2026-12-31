#!/usr/bin/env bash
# run-tests: no-host-screen: exercise the offline project bridge and drawing helpers with the packaged library. No application launch.
# run-tests: inputs richos/app/scripts/package-richplace.sh richos/engine/skills/richplace/starter richos/app/scripts/richplace.test.sh richos/app/native/place richos/app/third-party/three
# run-tests: covers richos/app/scripts/package-richplace.sh richos/app/native/place/main.swift richos/app/native/place/trace.metal richos/app/native/place/bridge.js richos/app/native/place/models.js richos/app/native/place/furniture.js richos/app/native/place/render.m richos/app/native/place/scene.js richos/app/native/place/scene.test.js richos/app/third-party/three/three.min.js
set -euo pipefail
cd "$(dirname "$0")/.."
node native/place/scene.test.js
if [ "$(uname -s)" = Darwin ]; then
  work="$(mktemp -d "${TMPDIR:?}/place-package.XXXXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  bash scripts/package-richplace.sh "$work/richplace-render"
  codesign --force --sign - --timestamp=none "$work/richplace-render"
  codesign --verify --strict "$work/richplace-render"
  strings "$work/richplace-render" > "$work/symbols"
  grep -q 'kernel void shade(' "$work/symbols"
  xcrun clang -fsyntax-only -fobjc-arc -Wall -Wextra -Werror -mmacosx-version-min=13.0 native/place/render.m
fi
