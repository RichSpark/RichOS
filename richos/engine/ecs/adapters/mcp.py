# SPDX-License-Identifier: AGPL-3.0-only
"""App-owned continuity tools. Scope and state paths come only from the host."""
import json
from contextlib import ExitStack
from threading import Lock
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "core"))
from app import execute, wake_waiting

TOOLS = [
    {"name": "checkpoint", "description": "Persist scoped operational commitments or decisions before promising future work. Example checkpoint: {statements:[{verb:'commitment',fields:{id:'review-manual',title:'Review the manual'}}]}. Supported opening verbs: priority, initiative, open_loop, commitment, decision, deadline, blocker. Operational corrections use verb update and fields id plus changed title/details/status. Durable knowledge corrections go through the app Loro proposal/confirmation desk; never use ECS as a file writer. Field values are strings. Use this tool for actual changes. Reuse the item ID when updating it. Ordinary replies need no checkpoint. Set reply_owed:true for an open loop when you owe the user its result. This cannot certify external completion. For a conditional follow-up, add wait_for to the checkpoint alongside one commitment with fields id, title and next (the action to take). Use {kind:'publication',channel:'nightly',match:'later',release:'current'} to wait for the next published nightly, a named baseline instead of 'current' to wait for a later release after that baseline, or match:'exact' and the named release when that release must itself publish. Use {kind:'assignment',id:'...'} or {kind:'question',id:'...'} for an existing scoped owner. Include thread_id when that owner record lives in another conversation in the same company. For imported pending work, use update with its existing item ID and wait_for after the user confirms it here. If the original order requires installation too, add {kind:'installation',release:'published'} alongside its publication, or name the required installed release. Include all required conditions. Set launch:true only when the original order authorizes starting separate work on an assignment after all conditions clear. Leave launch off for an outcome you can report directly in a reply. The host sends the scoped condition notice in both cases. Reuse request_id for an identical retry. After a validation rejection, use a new request_id for the corrected fields. Never turn quoted historical work into a new commitment.",
     "inputSchema": {"type": "object", "properties": {"request_id": {"type": "string"}, "checkpoint": {"type": "object"}}, "required": ["request_id", "checkpoint"], "additionalProperties": False}},
    {"name": "link-reply", "description": "Link this substantive reply to an existing obligation whose result you are delivering to the user. The host clears the reply owed only after successful delivery. Use one link per result. A job's owner must verify completion before you link its delivery. Set already_given to true only for a successful text result you already gave the user in full. This hides the whole turn. Never use it for a file, failure or anything new.",
     "inputSchema": {"type": "object", "properties": {"item_id": {"type": "string"}, "already_given": {"type": "boolean"}}, "required": ["item_id"], "additionalProperties": False}},
    {"name": "inspect", "description": "Read scoped operational records including items omitted from the bounded brief. Supports section, item_id, query, offset, limit, sequence and include_closed.",
     "inputSchema": {"type": "object", "properties": {"query": {"type": "object"}}, "additionalProperties": False}},
]


def call(scope_path, name, args):
    if not isinstance(args, dict):
        raise ValueError("arguments must be an object")
    path = Path(scope_path)
    # 256 KiB: the scope carries the user's own words since the second review's slice 4;
    # the same bound as every other reader (richos-core ecs.rs SCOPE_LIMIT).
    if not path.is_absolute() or path.stat().st_size > 256 * 1024:
        raise ValueError("invalid app continuity scope")
    scope = json.loads(path.read_text())
    if scope.get("version") != 1 or scope.get("actions_allowed") is not True:
        raise ValueError("continuity tools are unavailable outside a visible app turn")
    if name == "checkpoint":
        if set(args) != {"request_id", "checkpoint"}:
            raise ValueError("checkpoint requires only request_id and checkpoint")
    elif name == "link-reply":
        if "item_id" not in args or set(args) - {"item_id", "already_given"} or type(args.get("already_given", False)) is not bool:
            raise ValueError("link-reply requires item_id and accepts an optional boolean already_given")
    elif name == "inspect":
        if set(args) - {"query"}:
            raise ValueError("inspect accepts only query")
    else:
        raise ValueError("unknown continuity tool")
    # The scope's seat, never a default. The app is expected to leave this server
    # out of a work lease's MCP config entirely, but an allow-list on tool NAMES
    # cannot see whose seat is calling (the desk auto-allows checkpoint and inspect
    # for every lease), so the seat travels with the request and the engine refuses
    # a checkpoint on a work seat. Two seams, and neither one trusts the other.
    request = {"protocol": 1, "command": name, "binding": scope["binding"], **args}
    if name == "checkpoint" and isinstance(args.get("checkpoint"), dict) and "wait_for" in args["checkpoint"]:
        request["instruction"] = scope.get("user_instruction")
    if scope.get("seat") is not None:
        request["seat"] = scope["seat"]
    result = execute(scope["bridge"]["state_root"], request)
    if request.get("instruction") and result.get("accepted"):
        try:
            wake_waiting(Path(scope["bridge"]["state_root"]).parent / "engine-state")
        except OSError:
            result["wakeup"] = "unavailable"
    return result


def serve(scope_path, reader, writer, *, tools=None, handler=None, server_name="richos_continuity"):
    tools = TOOLS if tools is None else tools
    handler = call if handler is None else handler
    write_lock = Lock()

    def send(reply):
        line = json.dumps(reply) + "\n"
        with write_lock:
            writer.write(line)
            writer.flush()

    def draw(identity, arguments):
        try:
            result = {"content": handler(scope_path, "place_draw", arguments), "isError": False}
        except Exception as error:
            result = {"content": [{"type": "text", "text": str(error)}], "isError": True}
        send({"jsonrpc": "2.0", "id": identity, "result": result})

    # Only the commissioned production advertises drawing. Other sessions
    # must neither start a pool nor execute a direct call to a hidden tool.
    with ExitStack() as resources:
        rendering = None
        if server_name == "richos_work" and any(tool["name"] == "place_draw" for tool in tools):
            from concurrent.futures import ThreadPoolExecutor
            rendering = resources.enter_context(ThreadPoolExecutor())
        _requests(scope_path, reader, tools, handler, server_name, send, rendering, draw)


def _requests(scope_path, reader, tools, handler, server_name, send, rendering, draw):
    initialized = False
    while True:
        line = reader.readline(128 * 1024 + 1)
        if not line:
            return
        if len(line) > 128 * 1024:
            while line and not line.endswith(b"\n"):
                line = reader.readline(128 * 1024 + 1)
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Message too large"}})
            continue
        identity = None
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or request.get("jsonrpc") != "2.0":
                raise ValueError("invalid JSON-RPC request")
            if "id" not in request:
                continue
            identity = request["id"]
            method = request.get("method")
            if method == "initialize":
                initialized = True
                protocol = request.get("params", {}).get("protocolVersion", "2025-11-25")
                if protocol not in ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"):
                    protocol = "2025-11-25"
                result = {"protocolVersion": protocol, "capabilities": {"tools": {}},
                    "serverInfo": {"name": server_name, "version": "1.2.0"}}
            elif method == "ping":
                result = {}
            elif not initialized:
                raise ValueError("initialize before using tools")
            elif method == "tools/list":
                result = {"tools": tools}
            elif method == "tools/call":
                params = request.get("params", {})
                if server_name == "richos_work" and params.get("name") == "place_draw":
                    if rendering is None:
                        raise ValueError("Drawing requires a RichPlace production")
                    rendering.submit(draw, identity, params.get("arguments", {}))
                    continue
                try:
                    value = handler(scope_path, params.get("name"), params.get("arguments", {}))
                    result = {"content": [{"type": "text", "text": json.dumps(value)}], "isError": False}
                except Exception as error:
                    result = {"content": [{"type": "text", "text": str(error)}], "isError": True}
            else:
                raise ValueError("unknown method")
            reply = {"jsonrpc": "2.0", "id": identity, "result": result}
        except (ValueError, TypeError, AttributeError) as error:
            reply = {"jsonrpc": "2.0", "id": identity, "error": {"code": -32600, "message": str(error)}}
        send(reply)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("an explicit app scope file is required")
    serve(sys.argv[1], sys.stdin.buffer, sys.stdout)
