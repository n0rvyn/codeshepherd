#!/usr/bin/env python3
"""Minimal stdio peers for the native subprocess-disconnect probe."""

import json
import os
from pathlib import Path
import select
import signal
import sys


def emit(message):
    print(json.dumps(message), flush=True)


root = Path(os.environ["CODESHEPHERD_DISCONNECT_FIXTURE"])
exit_on_launch = root / "exit-on-launch"
if exit_on_launch.exists():
    exit_on_launch.unlink()
    sys.exit(73)

session = {"id": "pipe-fixture", "name": "Pipe fixture", "cwd": str(root), "status": {"type": "idle"}}
break_pipe = root / "break-pipe"
stdin = os.fdopen(0, "rb", buffering=0)
while True:
    if break_pipe.exists():
        break_pipe.unlink()
        os.close(0)
        # Keep stdout and the process alive so the parent's next write detects the break.
        signal.alarm(45)
        marker = root / "closing"
        marker.write_text(str(os.getpid()))
        marker.rename(root / "closed-reader")
        while True:
            signal.pause()
    if not select.select([0], [], [], 0.05)[0]:
        continue
    line = stdin.readline()
    if not line:
        break
    message = json.loads(line)
    method = message["method"]
    params = message.get("params", {})
    if "id" not in message:
        continue
    if method == "fixture/hold":
        with (root / "held").open("a") as log:
            log.write("held\n")
        continue
    result = {}
    if method == "thread/list":
        result = {"data": [session]}
    elif method in ("thread/resume", "thread/read"):
        result = {"thread": session}
    elif method in ("thread/loaded/list", "thread/turns/list", "thread/items/list", "sessions/read"):
        result = [] if method == "sessions/read" else {"data": []}
    elif method == "turn/start":
        if "sessionId" in params:
            with (root / "accepted").open("a") as log:
                log.write(params["text"])
            emit({"id": message["id"], "result": {"status": "accepted"}})
            emit({"event": "turn/ended", "sessionId": params["sessionId"], "turnId": params["turnId"]})
            continue
        with (root / "accepted").open("a") as log:
            log.write(params["input"][0]["text"])
        turn = {"id": f"fixture-turn-{os.getpid()}", "status": "completed", "items": []}
        emit({"method": "turn/completed", "params": {"threadId": session["id"], "turn": turn}})
        result = {"turn": turn}
    emit({"id": message["id"], "result": result})
