#!/usr/bin/env bash
# run-tests: no-host-screen: exercise the offline project bridge and drawing helpers with the packaged library. No application launch.
# run-tests: inputs richos/engine/skills/richplace/starter richos/app/scripts/richplace.test.sh richos/app/native/place richos/app/third-party/three
# run-tests: covers richos/app/native/place/bridge.js richos/app/native/place/models.js richos/app/native/place/furniture.js richos/app/native/place/render.m richos/app/native/place/scene.js richos/app/native/place/scene.test.js richos/app/third-party/three/three.min.js
set -euo pipefail
cd "$(dirname "$0")/.."
node native/place/scene.test.js
if [ "$(uname -s)" = Darwin ]; then
  xcrun clang -fsyntax-only -fobjc-arc -Wall -Wextra -Werror -mmacosx-version-min=13.0 native/place/render.m
fi
