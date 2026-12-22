#!/usr/bin/env bash
# Exercise scripts/richmeet_key.py without creating a key or opening a browser.
set -euo pipefail
cd "$(dirname "$0")"
python3 -B - <<'PY'
from pathlib import Path
import subprocess, sys
helper = Path("richmeet_key.py")
compile(helper.read_bytes(), str(helper), "exec")
if sys.platform == "darwin":
    for action, value in (("open", "https://example.org/host#" + "A"*32),
                          ("sign", "RICHMEET-HOST-V1\nother data")):
        result = subprocess.run([sys.executable, "-B", str(helper), action],
                                input=value, text=True, capture_output=True, timeout=5)
        assert result.returncode and not result.stdout
        assert result.stderr.strip() == "RichMeet could not complete the Mac request."
PY
