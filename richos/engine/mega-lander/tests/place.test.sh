#!/usr/bin/env bash
# The app fixture exercises mega-lander/place.py and the media fixture
# imports skills/richplace/media.py for the real offline FFmpeg path.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
python3 -B "$here/app.test.py" test_richplace_shared_files
python3 -B "$here/place_media.test.py"
