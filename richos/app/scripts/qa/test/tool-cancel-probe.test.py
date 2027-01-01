#!/usr/bin/env python3
"""The cancel probe judges what its tool server heard, with a stand-in for claude."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

QA = Path(os.environ.get("QA_PROBE_DIR", Path(__file__).resolve().parents[1]))
# A client that starts the configured server, calls its tool with id 7 and, told to stop it,
# sends the notification for the id FAKE_CANCELS names (none when it is empty).
FIXTURE = '''
import json, os, subprocess, sys
config = json.loads(sys.argv[sys.argv.index("--mcp-config") + 1])["mcpServers"]["probe"]
server = subprocess.Popen([config["command"], *config["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def tell(frame):
    server.stdin.write(json.dumps({"jsonrpc": "2.0", **frame}) + "\\n"); server.stdin.flush()
for line in sys.stdin:
    frame = json.loads(line)
    if frame["type"] == "user":
        if os.environ.get("FAKE_CALLS") != "no":
            tell({"id": 7, "method": "tools/call", "params": {"name": "wait"}})
        print(json.dumps({"type": "system", "subtype": "task_started", "task_id": "t1"}), flush=True)
    elif frame["request"]["subtype"] in ("stop_task", "interrupt") and os.environ["FAKE_CANCELS"]:
        tell({"method": "notifications/cancelled", "params": {"requestId": int(os.environ["FAKE_CANCELS"])}})  # dialect-exempt: the protocol's own method name
'''


class ToolCancelProbe(unittest.TestCase):
    def probe(self, how, cancels="7", calls="yes", wait="20"):
        with tempfile.TemporaryDirectory() as tmp:
            claude = Path(tmp) / "claude"
            claude.write_text("#!%s\n%s" % (sys.executable, FIXTURE))
            claude.chmod(0o700)
            # load-bound: a hang guard; the exit status and the printed verdict are the result.
            return subprocess.run([sys.executable, str(QA / "tool-cancel-probe.py"), "--how", how, "--cwd", tmp + "/cwd",
                                   "--claude", str(claude), "--wait", wait, "--after", "1"], capture_output=True, text=True, timeout=60,
                                  env={**os.environ, "FAKE_CANCELS": cancels, "FAKE_CALLS": calls})

    def test_the_stopped_call_s_own_notification_passes_and_nothing_else_does(self):
        for how, cancels, code in (("stop_task", "7", 0), ("interrupt", "7", 0), ("interrupt", "8", 1), ("stop_task", "", 1), ("kill", "", 0)):
            run = self.probe(how, cancels)
            self.assertEqual(run.returncode, code, (how, cancels, run.stdout, run.stderr))

    def test_a_tool_that_was_never_called_measures_nothing(self):
        run = self.probe("interrupt", calls="no", wait="2")
        self.assertEqual(run.returncode, 2, run.stdout)
        self.assertIn("not called", run.stderr)


if __name__ == "__main__":
    unittest.main()
