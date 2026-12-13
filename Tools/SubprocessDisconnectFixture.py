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
partial = root / "partial"
buffer = bytearray()


def close_reader(*, during_write=False):
    # Keep stdout and the process alive to isolate a broken write from an EOF.
    signal.alarm(45)
    marker = root / "closing"
    marker.write_text(str(os.getpid()))
    if during_write:
        # The writer can terminate this process as soon as close wakes it.
        marker.rename(root / "closed-reader")
        os.close(0)
    else:
        os.close(0)
        marker.rename(root / "closed-reader")
    while True:
        signal.pause()


while True:
    if break_pipe.exists():
        break_pipe.unlink()
        close_reader()
    if b"\n" not in buffer:
        if not select.select([0], [], [], 0.05)[0]:
            continue
        chunk = os.read(0, 4096)
        if not chunk:
            break
        buffer.extend(chunk)
        if b"\n" not in buffer and b"mid-write-xxxxxxxx" in buffer and not partial.exists():
            partial.write_bytes(buffer)
            close_reader(during_write=True)
        continue
    line, _, buffer = buffer.partition(b"\n")
    message = json.loads(line)
    method = message["method"]
    params = message.get("params", {})
    if "id" not in message:
        continue
    target = params.get("threadId") or params.get("sessionId") or ""
    if method == "fixture/hold" or (method in ("sessions/read", "thread/turns/list") and target.startswith("hold-")):
        with (root / "held").open("a") as log:
            log.write((target or "held") + "\n")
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
