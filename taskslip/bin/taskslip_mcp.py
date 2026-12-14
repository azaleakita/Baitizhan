#!/usr/bin/env python3
"""Zero-dependency stdio MCP Server for TaskSlip.app (cross-project floating slip)."""

import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Optional

SUPPORT_DIR = Path.home() / "Library" / "Application Support" / "TaskSlip"
RUNTIME_JSON = SUPPORT_DIR / "runtime.json"
DEFAULT_URL = "http://127.0.0.1:17321"

NO_PROXY_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def find_app_bundle() -> Optional[Path]:
    candidates = [
        Path("/Applications/TaskSlip.app"),
        Path.home() / "Applications" / "TaskSlip.app",
    ]
    resolved_self = Path(__file__).resolve()
    if len(resolved_self.parents) >= 4 and resolved_self.parents[3].suffix == ".app":
        candidates.append(resolved_self.parents[3])
    candidates.extend([
        Path("/Users/icarus/Documents/antigravity/学习/复习小纸条/TaskSlip.app"),
        Path("/Users/icarus/Documents/antigravity/学习/复习小纸条/复习小纸条.app"),
    ])
    for c in candidates:
        if c.exists():
            return c
    return None


def resolve_base_url() -> str:
    env_port = os.environ.get("TASKSLIP_PORT")
    if env_port:
        return f"http://127.0.0.1:{env_port}"
    if RUNTIME_JSON.exists():
        try:
            data = json.loads(RUNTIME_JSON.read_text(encoding="utf-8"))
            if isinstance(data, dict) and isinstance(data.get("url"), str):
                return data["url"].rstrip("/")
        except Exception:
            pass
    return DEFAULT_URL


def http_get(base_url: str, path: str, timeout: float = 2.0):
    req = urllib.request.Request(f"{base_url}{path}", method="GET")
    with NO_PROXY_OPENER.open(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def http_post(base_url: str, path: str, payload: dict, timeout: float = 2.5):
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        f"{base_url}{path}",
        data=data,
        headers={"Content-Type": "application/json; charset=utf-8"},
        method="POST",
    )
    try:
        with NO_PROXY_OPENER.open(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        try:
            return json.loads(raw)
        except Exception:
            return {"ok": False, "status": e.code, "error": raw}


def ensure_running() -> str:
    base_url = resolve_base_url()
    try:
        res = http_get(base_url, "/health", timeout=0.6)
        if res.get("ok"):
            return base_url
    except Exception:
        pass
    app_bundle = find_app_bundle()
    if app_bundle is None:
        raise RuntimeError("TaskSlip.app not found")
    subprocess.run(["open", str(app_bundle)], check=True)
    deadline = time.time() + 3.5
    while time.time() < deadline:
        time.sleep(0.15)
        base_url = resolve_base_url()
        try:
            res = http_get(base_url, "/health", timeout=0.5)
            if res.get("ok"):
                return base_url
        except Exception:
            continue
    raise RuntimeError("TaskSlip did not start in time")


TOOLS = [
    {
        "name": "taskslip_status",
        "description": "Read the live status of the floating slip (active project, active task, current step, countdown, window position, mode).",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "taskslip_projects",
        "description": "List, switch/create, or delete projects on the floating slip so different workspaces can share one top bar cleanly.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["list", "use", "delete"]},
                "project": {"type": "string", "description": "Project slug (required for use/delete)"},
                "name": {"type": "string", "description": "Optional display name when creating/updating a project"},
                "menu_label": {"type": "string", "description": "Optional short menu bar label"},
                "tasks_file": {"type": "string", "description": "Optional custom JSON path for the project's tasks"},
            },
            "required": ["action"],
            "additionalProperties": False,
        },
    },
    {
        "name": "taskslip_push_task",
        "description": "Push a new or updated hourly task onto the floating slip (optionally targeting a specific project) and start a focus countdown.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string", "description": "Main hourly task title"},
                "steps": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "List of sub-step descriptions",
                },
                "minutes": {"type": "integer", "description": "Optional focus countdown minutes"},
                "label": {"type": "string", "description": "Short badge label (default: NOW)"},
                "block_id": {"type": "string", "description": "Optional block ID (default: AGENT-LIVE)"},
                "project": {"type": "string", "description": "Optional project slug (auto-creates if new)"},
                "project_name": {"type": "string", "description": "Optional display name if creating new project"},
                "menu_label": {"type": "string", "description": "Optional short menu bar label if creating new project"},
            },
            "required": ["title"],
            "additionalProperties": False,
        },
    },
    {
        "name": "taskslip_update_current",
        "description": "Update the active block's title and/or current incomplete sub-step text.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string"},
                "step_text": {"type": "string"},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "taskslip_complete_step",
        "description": "Mark the current sub-step completed and advance to the next sub-step.",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "taskslip_control",
        "description": "Control block switching, display mode, window position, timer, or visibility of the floating slip.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {
                    "type": "string",
                    "enum": [
                        "next_block",
                        "prev_block",
                        "select_block",
                        "mode",
                        "move",
                        "timer",
                        "reset_timer",
                        "show",
                        "hide",
                    ],
                },
                "value": {
                    "type": "string",
                    "description": "Block ID for select_block; compact|expanded|mini for mode; top-center|top-left|top-right for move; minutes string for timer",
                },
                "x": {"type": "number", "description": "Optional X coordinate for move"},
                "y": {"type": "number", "description": "Optional Y coordinate for move"},
            },
            "required": ["action"],
            "additionalProperties": False,
        },
    },
]


def handle_tool_call(name: str, args: dict) -> dict:
    base_url = ensure_running()
    if name == "taskslip_status":
        return http_get(base_url, "/status")
    if name == "taskslip_projects":
        act = args["action"]
        if act == "list":
            return http_get(base_url, "/projects")
        if act == "use":
            payload = {"action": "select_project", "project": args.get("project", "")}
            if args.get("name"):
                payload["name"] = args["name"]
            if args.get("menu_label"):
                payload["menuBarLabel"] = args["menu_label"]
            if args.get("tasks_file"):
                payload["tasksFile"] = args["tasks_file"]
            return http_post(base_url, "/action", payload)
        if act == "delete":
            return http_post(base_url, "/action", {"action": "delete_project", "project": args.get("project", "")})
    if name == "taskslip_push_task":
        payload = {"action": "push", "title": args["title"], "steps": args.get("steps", [])}
        if "minutes" in args and args["minutes"] is not None:
            payload["minutes"] = int(args["minutes"])
        if args.get("label"):
            payload["label"] = args["label"]
        if args.get("block_id"):
            payload["id"] = args["block_id"]
        if args.get("project"):
            payload["project"] = args["project"]
        if args.get("project_name"):
            payload["projectName"] = args["project_name"]
        if args.get("menu_label"):
            payload["menuBarLabel"] = args["menu_label"]
        return http_post(base_url, "/action", payload)
    if name == "taskslip_update_current":
        payload = {"action": "update"}
        if args.get("title"):
            payload["title"] = args["title"]
        if args.get("step_text"):
            payload["stepText"] = args["step_text"]
        return http_post(base_url, "/action", payload)
    if name == "taskslip_complete_step":
        return http_post(base_url, "/action", {"action": "complete_step"})
    if name == "taskslip_control":
        act = args["action"]
        val = args.get("value")
        if act in ("next_block", "prev_block", "reset_timer", "show", "hide"):
            return http_post(base_url, "/action", {"action": act})
        if act == "select_block":
            return http_post(base_url, "/action", {"action": "select_block", "id": val or ""})
        if act == "mode":
            return http_post(base_url, "/action", {"action": "mode", "mode": val or "compact"})
        if act == "timer":
            return http_post(base_url, "/action", {"action": "timer", "minutes": int(val or 60)})
        if act == "move":
            if "x" in args and "y" in args and args["x"] is not None and args["y"] is not None:
                return http_post(base_url, "/action", {"action": "move", "x": args["x"], "y": args["y"]})
            return http_post(base_url, "/action", {"action": "move", "preset": val or "top-center"})
    return {"ok": False, "error": f"Unknown tool: {name}"}


def write_message(msg: dict, framed: bool):
    body = json.dumps(msg, ensure_ascii=False)
    if framed:
        encoded = body.encode("utf-8")
        sys.stdout.buffer.write(f"Content-Length: {len(encoded)}\r\n\r\n".encode("ascii") + encoded)
        sys.stdout.buffer.flush()
    else:
        sys.stdout.write(body + "\n")
        sys.stdout.flush()


def read_messages():
    buf = sys.stdin.buffer
    while True:
        line = buf.readline()
        if not line:
            return
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.lower().startswith(b"content-length:"):
            length = int(stripped.split(b":", 1)[1].strip())
            while True:
                hdr = buf.readline()
                if not hdr or hdr.strip() == b"":
                    break
            raw = buf.read(length)
            if not raw:
                return
            yield json.loads(raw.decode("utf-8")), True
        else:
            yield json.loads(stripped.decode("utf-8")), False


def main():
    for msg, framed in read_messages():
        method = msg.get("method")
        req_id = msg.get("id")
        params = msg.get("params") or {}

        if method == "notifications/initialized":
            continue
        if req_id is None:
            continue

        if method == "initialize":
            resp = {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": params.get("protocolVersion", "2024-11-05"),
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "taskslip-mcp", "version": "2.1.0"},
                },
            }
            write_message(resp, framed)
        elif method == "tools/list":
            write_message({"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}, framed)
        elif method == "tools/call":
            tool_name = params.get("name", "")
            tool_args = params.get("arguments") or {}
            try:
                result_obj = handle_tool_call(tool_name, tool_args)
                is_err = isinstance(result_obj, dict) and result_obj.get("ok") is False
                write_message(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": json.dumps(result_obj, ensure_ascii=False, indent=2)}],
                            "isError": is_err,
                        },
                    },
                    framed,
                )
            except Exception as exc:
                write_message(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": f"Error: {exc}"}],
                            "isError": True,
                        },
                    },
                    framed,
                )
        elif method == "ping":
            write_message({"jsonrpc": "2.0", "id": req_id, "result": {}}, framed)
        else:
            write_message(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Method not found: {method}"},
                },
                framed,
            )


if __name__ == "__main__":
    main()
