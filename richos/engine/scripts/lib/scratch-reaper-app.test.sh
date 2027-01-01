#!/usr/bin/env bash
# The app's own sweep: scratch-reaper.py scan_app, and old_engines.py for the engines updates left.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PYTHONDONTWRITEBYTECODE=1
python3 -B "$HERE/scratch-reaper-app.test.py" "$@"
