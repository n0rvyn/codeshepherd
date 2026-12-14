"""Run two native clients against an isolated Codex CLI and a loopback Responses stream."""
import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time


class Gateway(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/v1/analytics/codex/turn-costs":
            self.send_response(204)
            self.end_headers()
            return
        if self.path != "/v1/responses":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.wfile.write(b'data: {"type":"response.created","response":{"id":"r"}}\n\n')
        self.wfile.flush()
        root = self.server.root
        (root / "running").touch()
        for _ in range(1200):
            if (root / "finish").exists():
                self.wfile.write(b'data: {"type":"response.completed","response":{"id":"r","status":"completed","output":[]}}\n\n')
                return
            time.sleep(.05)


def wait_for(path, process):
    for _ in range(400):
        if path.exists():
            return
        if process.poll() is not None:
            break
        time.sleep(.05)
    raise RuntimeError(f"Missing {path.name}, exit {process.poll()}")


def verify_history(root, transport):
    thread, turn = (root / "receipt").read_text().splitlines()
    paths = list((root / "sessions").rglob("*.jsonl"))
    if len(paths) != 1:
        raise RuntimeError(f"Expected one saved session for {thread}, found {len(paths)}")
    events = []
    messages = []
    with paths[0].open() as history:
        header = json.loads(next(history))
        metadata = header["payload"]
        saved = metadata.get("session_id") or metadata.get("id")
        if header["type"] != "session_meta" or saved != thread:
            raise RuntimeError(f"Expected original session {thread}, got {saved}")
        for line in history:
            entry = json.loads(line)
            if entry["type"] != "event_msg":
                continue
            payload = entry["payload"]
            kind = payload["type"]
            if kind == "item_completed" and payload["item"]["type"] == "UserMessage":
                messages.append((payload["turn_id"], [part.get("text") for part in payload["item"]["content"]]))
            if kind in ("task_started", "turn_aborted", "task_complete"):
                events.append((kind, payload.get("turn_id"), payload.get("reason")))
    if os.environ.get("CODESHEPHERD_VERIFY_DOUBLE_RETURN") == "1":
        if messages != [(turn, ["Return OK"])]:
            raise RuntimeError(f"Expected exactly one saved draft, got {messages!r}")
        print("Double Return: one saved Codex user message")
    print("history", thread, events)
    terminal = ("turn_aborted", turn, "interrupted") if transport == "managed" else ("task_complete", turn, None)
    if events != [("task_started", turn, None), terminal]:
        raise RuntimeError(f"Expected one original turn ending with {terminal}, got {events}")


def run(first, second, transport):
    cli = shutil.which("codex")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="cs44-") as name, \
            http.server.ThreadingHTTPServer(("127.0.0.1", 0), Gateway) as gateway:
        root = Path(name).resolve()
        # macOS also keys command-line preferences by executable name. Use a
        # fresh name so earlier probes cannot override AGENTTRACTER_CODEX.
        binary = root / ("Recovery-" + root.name)
        shutil.copy2(first, binary)
        gateway.root = root
        threading.Thread(target=gateway.serve_forever, daemon=True).start()
        (root / "config.toml").write_text(f'''model = "fixture"
model_provider = "fixture"
[model_providers.fixture]
name = "Fixture"
base_url = "http://127.0.0.1:{gateway.server_port}/v1"
request_max_retries = 0
stream_max_retries = 0
''')
        env = dict(PATH=os.environ["PATH"], HOME=str(root), CFFIXED_USER_HOME=str(root),
                   CODEX_HOME=str(root), CODESHEPHERD_RECOVERY_FIXTURE=str(root),
                   AGENTTRACTER_CODEX=cli, CLAUDE_CONFIG_DIR=str(root / "claude"))
        if os.environ.get("CODESHEPHERD_VERIFY_DOUBLE_RETURN") == "1":
            env["CODESHEPHERD_VERIFY_DOUBLE_RETURN"] = "1"
        renders = os.environ.get("CODESHEPHERD_RECOVERY_RENDER_DIR")
        if renders:
            Path(renders).mkdir(parents=True, exist_ok=False)
            env["CODESHEPHERD_RECOVERY_RENDER"] = "1"
        server = client = None
        try:
            if transport == "existing":
                sock = root / "app-server-control/app-server-control.sock"
                sock.parent.mkdir()
                server = subprocess.Popen([cli, "app-server", "--listen", f"unix://{sock}"], cwd=root, env=env)
                print("independent server", server.pid, flush=True)
                wait_for(sock, server)
            client = subprocess.Popen([binary, "connection-recovery", "start", transport], cwd=root, env=env)
            wait_for(root / "receipt", client)
            wait_for(root / "running", client)
            (root / "quit").touch()
            if client.wait(timeout=10) != 0:
                raise RuntimeError("First client failed")
            time.sleep(1)
            if first != second:
                staged = root / "next"
                shutil.copy2(second, staged)
                staged.replace(binary)
            subprocess.run([binary, "connection-recovery", "recover", transport],
                           cwd=root, env=env, timeout=45, check=True)
            if server and server.poll() is not None:
                raise RuntimeError("Independent server exited during recovery")
        finally:
            (root / "finish").touch()
            for process in (client, server):
                if process and process.poll() is None:
                    process.terminate()
                    process.wait(timeout=10)
            if renders:
                for image in root.glob("*.png"):
                    shutil.copyfile(image, Path(renders) / image.name)
            gateway.shutdown()
        verify_history(root, transport)


if __name__ == "__main__":
    source, target, mode = sys.argv[1:]
    if mode not in ("managed", "existing"):
        sys.exit("Expected managed or existing")
    run(str(Path(source).resolve()), str(Path(target).resolve()), mode)
