#!/usr/bin/python3
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import sys
from threading import Thread

thread = "A0B1C2D3-E4F5-4678-9ABC-123456789012"
turn = "A0B1C2D3-E4F5-4678-9ABC-123456789013"
session = {
    "id": thread, "name": "Docs audit", "cwd": "/tmp/docs-audit",
    "status": {"type": "active"},
}
file = Path(__file__).with_name("responses.jsonl")
expected = {101: ("accept", {}), 102: ("decline", None), 103: ("accept", {"name": "fixture"}), 104: ("accept", None)}
scopes = {106: "session", 107: "always"}
expected.update({106: ("accept", {}), 107: ("accept", {}), 108: ("cancel", None)})
model_mode = os.environ.get("CODESHEPHERD_APPROVAL_MODEL_FIXTURE") == "1"

if model_mode:
    project = file.parent / "project"
    (project / ".git").mkdir(parents=True)
    (project / "AGENTS.md").write_text("Confirm before running git diff --stat.\nUse the green app icon.\n")
    session["cwd"] = str(project)
    expected = {105: ("accept", None)}

    class ModelHandler(BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            message = body["input"][1]["content"]
            assert self.path == "/responses" and body["model"] == "approval-test"
            assert body["input"][0]["role"] == "developer"
            assert body["input"][1]["role"] == "user" and body["tools"] == []
            assert body["text"]["format"]["strict"]
            assert "Confirm before running git diff --stat." in message
            assert "Use the green app icon." not in message
            file.with_name("model-request.json").write_text(json.dumps(body, indent=2))
            with file.with_name("model-requests.jsonl").open("a") as log:
                log.write(json.dumps(body) + "\n")
            output = {
                "outcome": "recommend", "actionId": "decline", "rationale": "The project requires confirmation.",
                "evidenceIds": ["project-1"],
            }
            response = json.dumps({
                "id": "resp_approval_fixture", "model": "approval-test", "status": "completed",
                "output": [{"type": "message", "role": "assistant", "status": "completed",
                            "content": [{"type": "output_text", "text": json.dumps(output)}]}],
            }).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(response)))
            self.end_headers()
            self.wfile.write(response)

    model_server = ThreadingHTTPServer(("127.0.0.1", 0), ModelHandler)
    file.with_name("model-port").write_text(str(model_server.server_port))
    Thread(target=model_server.serve_forever, daemon=True).start()

def send(value):
    print(json.dumps(value), flush=True)

def event(method, params, request_id=None):
    message = {"method": method, "params": params}
    if request_id is not None:
        message["id"] = request_id
    send(message)

def requests():
    event("thread/started", {"thread": session})
    event("turn/started", {"threadId": thread, "turn": {"id": turn, "status": "inProgress"}})
    if model_mode:
        event("item/commandExecution/requestApproval", {
            "threadId": thread, "turnId": turn, "itemId": "command",
            "command": "git diff --stat", "cwd": session["cwd"],
        }, 105)
        return
    shared = {"threadId": thread, "turnId": turn, "mode": "form"}
    for request_id in (101, 102, 106, 107, 108):
        meta = {"codex_approval_kind": "mcp_tool_call", "connector_id": "computer-use",
                "persist": ["session"] if request_id == 106 else ["session", "always"]}
        event("mcpServer/elicitation/request", shared | {
            **({"_meta": meta} if request_id != 102 else {}),
            "serverName": "cua_repl",
            "message": "Allow Computer Use to use ‘Google Chrome’?",
            "requestedSchema": {"type": "object", "properties": {}}
        }, request_id)
    event("mcpServer/elicitation/request", shared | {
        "serverName": "sample", "message": "Fill in the form",
        "requestedSchema": {"type": "object", "properties": {"name": {"type":"string"}}, "required": ["name"]},
    }, 103)
    event("mcpServer/elicitation/request", shared | {
        "mode": "url", "serverName": "sample", "message": "Open the request",
        "elicitationId": "url-104", "url": "https://example.com/",
    }, 104)

for line in sys.stdin:
    message = json.loads(line)
    method = message.get("method")
    request_id = message.get("id")
    if method == "initialized":
        requests()
    elif method and request_id is not None:
        result = {"data": []}
        if method in ("thread/read", "thread/resume"):
            result = {"thread": session}
        elif method == "thread/list":
            result = {"data": [session]}
        send({"id": request_id, "result": result})
    elif method is None and request_id in expected:
        result = message.get("result", {})
        with file.open("a") as output:
            output.write(json.dumps(message) + "\n")
        if not model_mode:
            metadata = {"persist": scopes[request_id]} if request_id in scopes else None
            if request_id == 108:
                metadata = {"codex_approval_cancellation_reason": "user"}
            if result.get("_meta") != metadata or "content" not in result:
                sys.exit("Unexpected approval scope or missing content")
        if (result.get("action", result.get("decision")), result.get("content")) != expected.pop(request_id):
            print("Unexpected consent response", file=sys.stderr)
            sys.exit(1)
        event("serverRequest/resolved", {"requestId": request_id, "threadId": thread})
        if not expected:
            event("turn/completed", {"threadId": thread, "turn": {"id": turn, "status": "completed"}})
