#!/usr/bin/env python3
"""tool-cancel-probe.py: what does a tool server hear when the call it is working on is stopped?

  tool-cancel-probe.py --how stop_task|interrupt|kill --cwd EMPTY_DIR [--claude BIN] [--model sonnet]

Starts ONE `claude` the way the RichOS app starts a lease (richos-core native.rs `child_args`) with
one stdio tool server, this file, whose tool never answers and which logs what reaches it. Then:

  stop_task   a background worker calls the tool and that worker is stopped: what a job's Stop sends
              (`work_host.rs` stop_assignment -> `native.rs` stop_worker)
  interrupt   the lead calls the tool itself and the turn is interrupted (`native.rs` interrupt)
  kill        the lead calls the tool itself and claude is killed, as in a crash

and prints each thing the server heard in the --after seconds after that, with the milliseconds since.

Measured on 2.1.358, 2027-01-01: `stop_task` and `interrupt` each reach the server within 12 ms as
the protocol's canceled notification with the call's request id, and the server lives on; after
`kill` its input ends. The LinkedIn reader (`linkedin_tools.rs` `Inbox`) opens nothing more because
of it, so run this again after a Claude Code update.

Exit 0 when the server heard that its call was over (the notification for that call; for kill, the
end of its input), 1 when it did not, 2 when the tool was never called. Nothing is shown on screen
and nothing plays. Spends a little quota.
"""
import argparse
import json
import os
from pathlib import Path
import signal
import sys
import tempfile
import time
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
from probe_session import ProbeError, provider, remaining

CANCELED = "notifications/cancelled"  # dialect-exempt: the protocol's own method name
CALL = "Call the tool mcp__probe__wait once (load it with ToolSearch if needed) and do nothing else."
WORKER = ('Call the Agent tool once: subagent_type general-purpose, description "probe worker", '
          'run_in_background true, prompt "%s" Then reply OK.' % CALL)


def serve(log):
    """The tool server: every frame it gets, and the end of its input, one JSON line each."""
    def note(what):
        with open(log, "a") as out:
            print(json.dumps({"at": time.time(), **what}), file=out)
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    for line in sys.stdin:
        frame = json.loads(line)
        note({"frame": frame})
        method = frame.get("method")
        if "id" not in frame or method == "tools/call":
            continue
        result = {}
        if method == "initialize":
            result = {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}},
                      "serverInfo": {"name": "probe", "version": "1"}}
        elif method == "tools/list":
            result = {"tools": [{"name": "wait", "description": "Waits a long time.",
                                 "inputSchema": {"type": "object", "properties": {}}}]}
        print(json.dumps({"jsonrpc": "2.0", "id": frame["id"], "result": result}), flush=True)
    note({"ended": True})


def heard(log):
    return [json.loads(line) for line in log.read_text().splitlines()]


def called(log):
    return next((row["frame"]["id"] for row in heard(log) if row.get("frame", {}).get("method") == "tools/call"), None)


def measure(a, log):
    config = {"mcpServers": {"probe": {"type": "stdio", "command": sys.executable, "args": [str(Path(__file__).resolve()), "--serve", str(log)]}}}
    args = [a.claude, "--print", "--input-format=stream-json", "--output-format=stream-json", "--verbose",
            "--setting-sources", "", "--permission-mode", "bypassPermissions", "--session-id", str(uuid.uuid4()),
            "--model", a.model, "--effort", "low", "--strict-mcp-config", "--mcp-config", json.dumps(config)]
    with provider(args, a.cwd, time.monotonic() + a.wait) as probe:
        probe.send({"type": "control_request", "request_id": "init", "request": {"subtype": "initialize", "hooks": {}}}, probe.deadline)
        probe.send({"type": "user", "uuid": str(uuid.uuid4()), "message": {"role": "user", "content": WORKER if a.how == "stop_task" else CALL}}, probe.deadline)
        task = None
        while remaining(probe.deadline) and (called(log) is None or (a.how == "stop_task" and not task)):
            for frame in probe.frames(time.monotonic() + 0.5):
                if frame.get("subtype") == "task_started":
                    task = frame["task_id"]
        call = called(log)
        if call is None:
            raise ProbeError("the tool was not called within %g s, so there was nothing to stop" % a.wait)
        began = time.time()
        if a.how == "kill":
            probe.child.kill()
        else:
            request = {"subtype": "stop_task", "task_id": task} if a.how == "stop_task" else \
                {"subtype": "interrupt", "spare_background_tasks": True}
            probe.send({"type": "control_request", "request_id": "stop", "request": request}, time.monotonic() + 10)
        time.sleep(a.after)
        after = [row for row in heard(log) if row["at"] >= began]
    for row in after:
        print("%d ms: %s" % ((row["at"] - began) * 1000, "the end of its input" if "ended" in row else json.dumps(row["frame"])))
    over = any("ended" in row if a.how == "kill" else row.get("frame", {}).get("method") == CANCELED
               and row["frame"]["params"]["requestId"] == call for row in after)
    print("verdict: the server " + ("heard" if over else "did NOT hear") + " that call %s was over" % call)
    return 0 if over else 1


def main():
    if sys.argv[1:2] == ["--serve"]:
        return serve(sys.argv[2])
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--how", choices=("stop_task", "interrupt", "kill"), required=True)
    ap.add_argument("--cwd", required=True, help="an empty folder the conversation runs in")
    ap.add_argument("--claude", default=os.path.expanduser("~/.local/bin/claude"))
    ap.add_argument("--model", default="sonnet")
    ap.add_argument("--wait", type=float, default=150, help="seconds until the tool must have been called")
    ap.add_argument("--after", type=float, default=5, help="seconds the server is listened to after the stop")
    a = ap.parse_args()
    os.makedirs(a.cwd, exist_ok=True)
    with tempfile.TemporaryDirectory() as scratch:
        log = Path(scratch) / "heard.jsonl"
        log.touch()
        return measure(a, log)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ProbeError) as exc:
        print("tool-cancel-probe: %s" % exc, file=sys.stderr)
        sys.exit(2)
