"""Verify real runtime adapters using a loopback model fixture and isolated projects."""

import base64
import http.server
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import threading
import uuid


class Gateway(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_HEAD(self):
        self.send_response(200)
        self.end_headers()

    def do_POST(self):
        if self.path.startswith("/fixture-execution/"):
            self.send_error(400, "Execution intentionally disabled in the opening goal probe")
            return
        if self.path.startswith("/v1/messages"):
            status, content_type, output = self.claude(self.body())
        elif self.path == "/v1/responses":
            status, content_type, output = self.evaluator(self.body())
        else:
            self.send_error(404)
            return
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(output)))
        self.end_headers()
        self.wfile.write(output)

    def body(self):
        return json.loads(self.rfile.read(int(self.headers["Content-Length"])))

    def evaluator(self, body):
        assert body["tools"] == [] and body["tool_choice"] == "none"
        content = body["input"][-1]["content"]
        if self.server.side_probe:
            data = json.loads(content)
            assert "codeshepherd-delivery-check:" not in content
            self.server.evaluations += 1
            if "evidence" not in data:
                assert data["finalDelivery"] == "Select Export to save a copy."
                output = {"goal": "Write export help", "requirements": [], "assumptions": [],
                          "question": None, "relationship": None, "deliveryClaim": data["finalDelivery"],
                          "criteria": [{"id": "help", "assertion": "Explain Export.", "required": True,
                                        "evidence": "Help text", "judgment": "Check the answer.",
                                        "evidenceRequirements": ["An instruction"],
                                        "passCondition": "Names Export", "failCondition": "Missing Export",
                                        "sources": [data["messages"][0]["id"]]}]}
            else:
                item = next(row for row in data["evidence"] if row.get("detail") == "Select Export to save a copy.")
                output = {"specificationIssues": [], "results": [
                    {"criterion": data["criteria"][0]["id"], "verdict": "pass", "evidence": [item["id"]],
                     "rationale": "Export is named.", "missingEvidence": [], "correctiveFeedback": None}]}
        elif body["model"] == "opening-goal":
            self.server.opening_goal_requests.append(json.loads(content))
            output = {"goal": "Verify CSV behavior", "requirements": [], "assumptions": [],
                      "criteria": [], "question": "Which example should I check?", "relationship": None}
        elif isinstance(content, list):
            output = self.attachments(content)
        elif "evidence" not in (data := json.loads(content)):
            source = data["messages"][0]
            output = {
                "goal": "Print the GREEN marker through a shell tool.",
                "requirements": ["Use the shell tool"],
                "assumptions": [],
                "question": None,
                "relationship": None,
                "criteria": [{
                    "id": "green", "assertion": "Use the shell tool to print SESSION_EVAL_RESULT_GREEN.",
                    "required": True,
                    "evidence": "Shell tool output", "judgment": "GREEN passes and RED fails.",
                    "evidenceRequirements": ["Recorded shell output"],
                    "passCondition": "Recorded output contains GREEN.",
                    "failCondition": "Recorded output contains RED.",
                    "sources": [source["id"]],
                }],
            }
        else:
            tool = next((row for row in reversed(data["evidence"])
                         if row["kind"] in {"commandExecution", "dynamicToolCall"} and
                         "SESSION_EVAL_RESULT_" in (row.get("detail") or "")), None)
            green = tool and "SESSION_EVAL_RESULT_GREEN" in (tool["detail"] or "")
            output = {"specificationIssues": [], "results": [{
                "criterion": data["criteria"][0]["id"], "verdict": "pass" if green else "fail" if tool else "unknown",
                "evidence": [tool["id"]] if tool else [],
                "rationale": "The shell output contains GREEN." if green else "The shell output did not contain GREEN.",
                "correctiveFeedback": "Use the shell tool to print SESSION_EVAL_RESULT_GREEN." if tool and not green else None,
                "missingEvidence": [] if tool else ["Shell tool output"],
            }]}
        response = {
            "id": "resp_" + uuid.uuid4().hex, "model": body["model"], "status": "completed",
            "usage": {"input_tokens": 17, "output_tokens": 8, "cost_usd": 0.0002},
            "output": [{"type": "message", "role": "assistant",
                        "content": [{"type": "output_text", "text": json.dumps(output)}]}],
        }
        return 200, "application/json", json.dumps(response).encode()

    def attachments(self, content):
        data = json.loads(content[0]["text"])
        image, notes, unavailable = (next(row for row in data["attachments"] if row["name"] == name) for name in
                                     ("layout reference.png", "acceptance notes.md", "unreadable.md"))
        assert image["sourceID"] == notes["sourceID"] != unavailable["sourceID"]
        assert {image["sourceID"], notes["sourceID"], unavailable["sourceID"]} == {
            row["id"] for row in data["messages"]
        }
        assert image["id"] in content[1]["text"] and content[2]["type"] == "input_image"
        mime, encoded = content[2]["image_url"].split(",", 1)
        assert mime == "data:image/png;base64"
        assert base64.b64decode(encoded, validate=True).startswith(b"\x89PNG\r\n\x1a\n")
        assert notes["content"] == "BLUE FOOTER TEXT: COBALT-597\n[redacted]"
        assert "Unreadable" in unavailable["limitation"] and "content" not in unavailable
        role = "Evaluator" if "evidence" in data else "Specification Generator"
        badges = [row for row in data["attachments"] if row["name"] == "badge.md"]
        assert len(badges) == 1, f"{role} received {len(badges)} unresolved badge references"
        badge = badges[0]
        assert badge["sourceID"] == unavailable["sourceID"] and badge["id"] != unavailable["id"]
        assert badge["limitation"] and "content" not in badge
        print(f"{role} received image bytes, redacted text, source IDs, and both exclusion reasons.", flush=True)
        assertions = ["Header text is ORCHID-482.", "Footer text is COBALT-597.", "The badge meets its attachment requirement."]
        if "evidence" not in data:
            assert "ORCHID-482" not in content[0]["text"]
            return {"goal": "Verify the fixture", "requirements": assertions, "assumptions": [], "question": None,
                    "relationship": None, "criteria": [
                        {"id": f"check-{index}", "assertion": assertion, "required": True,
                         "evidence": "The supplied attachment and recorded result",
                         "judgment": "Compare the requested details with recorded output.",
                         "evidenceRequirements": ["Recorded observation"],
                         "passCondition": "Observation matches", "failCondition": "Observation differs",
                         "sources": [source["sourceID"]]}
                        for index, (assertion, source) in enumerate(zip(assertions, (image, notes, unavailable)))
                    ] + [{
                        "id": "output-screenshots", "assertion": "Deliver distinguishable before and after screenshots.",
                        "required": True, "evidence": "Images linked by the assistant",
                        "judgment": "Compare the two images.",
                        "evidenceRequirements": ["Before image", "After image"],
                        "passCondition": "Both different images are available", "failCondition": "Images are identical",
                        "sources": [image["sourceID"]],
                    }]}
        assert any("unreadable.md" in item for item in data["evidenceLimitations"])
        assert any("badge.md" in item for item in data["evidenceLimitations"])
        observed = {row["id"] for row in data["evidence"]}
        assert badge["id"] not in observed
        assert image["id"] in observed and notes["id"] in observed and unavailable["id"] not in observed
        screenshot_criterion = next(row for row in data["criteria"]
                                    if row["assertion"].startswith("Deliver distinguishable"))
        reply = next(row for row in data["evidence"] if row["kind"] == "agentMessage" and "[Before]" in row["detail"])
        output = {row["name"]: row for row in data["attachments"] if row["sourceID"] == reply["id"]}
        print(f"Assistant answer reached the Evaluator; related attachments: {', '.join(output) or 'none'}.", flush=True)
        if output:
            assert set(output) == {"before.png", "after image.png", "missing-output.png", "outside.png", "exec-preview.png"}
            for name, expected_size in (("before.png", (760, 170)), ("after image.png", (24, 24)),
                                        ("exec-preview.png", (24, 24))):
                row = output[name]
                assert row["id"] in observed and row["type"] == "image"
                evidence = next(entry for entry in data["evidence"] if entry["id"] == row["id"])
                assert evidence["turn"] == reply["turn"] and evidence["sourceActivity"] == reply["id"]
                label = next(index for index, block in enumerate(content[1:], start=1)
                             if block["type"] == "input_text" and row["id"] in block["text"])
                assert content[label + 1]["type"] == "input_image"
                png = base64.b64decode(content[label + 1]["image_url"].split(",", 1)[1], validate=True)
                assert png.startswith(b"\x89PNG\r\n\x1a\n")
                assert (int.from_bytes(png[16:20], "big"), int.from_bytes(png[20:24], "big")) == expected_size
            assert "Unreadable" in output["missing-output.png"]["limitation"]
            assert "outside" in output["outside.png"]["limitation"]
            assert all(output[name]["id"] not in observed for name in ("missing-output.png", "outside.png"))
            # One approved source image, two project screenshots and one session-generated image.
            assert sum(block["type"] == "input_image" for block in content) == 4
        return {"specificationIssues": [], "results": [
            {"criterion": criterion["id"], "verdict": "pass" if index < 2 else "unknown",
             "evidence": [(image, notes)[index]["id"]] if index < 2 else [],
             "rationale": "Delivered attachment reviewed." if index < 2 else "The badge attachment could not be read.",
             "missingEvidence": [] if index < 2 else ["The badge attachment"],
             "correctiveFeedback": None}
            for index, criterion in enumerate(data["criteria"]) if criterion != screenshot_criterion
        ] + [{
            "criterion": screenshot_criterion["id"], "verdict": "pass" if output else "unknown",
            "evidence": [output[name]["id"] for name in ("before.png", "after image.png")] if output else [],
            "rationale": "Two image bodies were received." if output else "Only the assistant reply text arrived.",
            "missingEvidence": [] if output else ["Before image", "After image"],
            "correctiveFeedback": None,
        }]}

    def claude(self, body):
        blocks = []
        texts = []
        for message in reversed(body["messages"]):
            if message.get("role") != "user":
                continue
            latest = message.get("content", [])
            blocks = latest if isinstance(latest, list) else [{"type": "text", "text": latest}]
            texts = [block.get("text", "") for block in blocks]
            if any(block.get("type") == "tool_result" for block in blocks) or any(
                    "SESSION_EVAL_RESULT_RED" in text or "codeshepherd-evaluation:" in text for text in texts):
                break
        result_ids = {block.get("tool_use_id", "") for block in blocks if block.get("type") == "tool_result"}
        if self.server.side_probe:
            history = json.dumps(body["messages"], ensure_ascii=False)
            markers = ("codeshepherd-delivery-check:", "Plan the export", "Separately, name the button.", "Approved. Write the help text.")
            current = next((json.dumps(row, ensure_ascii=False) for row in reversed(body["messages"])
                            if row["role"] == "user" and any(m in str(row) for m in markers)), "")
            if "codeshepherd-delivery-check:" in current:
                assert "Has the requested work been delivered?" in current
                assert self.server.evaluations == 0
                self.server.questions += 1
                if self.server.questions == 1:
                    assert "I will wait for approval." in history
                    text = "WAITING\nWaiting for your approval to write the export help."
                elif self.server.questions == 2:
                    assert "The button is Export." in history
                    text = "DELIVERED\nThe button was named."
                else:
                    assert "Select Export to save a copy." in history
                    pending = re.search(r'"pendingTurn":"([^"]+)"', current.replace(chr(92), ""))[1]
                    text = "DELIVERED\nHelp text provided.\n" + json.dumps({
                        "action": "approved", "pendingTurn": pending, "decision": "Approved.",
                        "message": "Approved. Write the help text.", "result": "Select Export to save a copy."})
            else:
                assert "codeshepherd-delivery-check:" not in history and "WAITING" not in history
                text = ("I will wait for approval." if "Plan the export" in current else
                        "The button is Export." if "Separately" in current else
                        "Select Export to save a copy." if "Approved." in current else "Ready.")
            block, stop = {"type": "text", "text": text}, "end_turn"
        elif "toolu_eval_file_read" in result_ids:
            block = {"type": "tool_use", "id": "toolu_eval_file_edit", "name": "Edit",
                     "input": {"file_path": str(self.server.claude_project / "existing.txt"),
                               "old_string": "before", "new_string": "after"}}
            stop = "tool_use"
        elif "toolu_eval_file_edit" in result_ids:
            block = {"type": "tool_use", "id": "toolu_eval_file_write", "name": "Write",
                     "input": {"file_path": str(self.server.claude_project / "new.txt"), "content": "created by tool\n"}}
            stop = "tool_use"
        elif "toolu_eval_file_write" in result_ids:
            block = {"type": "tool_use", "id": "toolu_eval_red", "name": "Bash",
                     "input": {"command": "/usr/bin/printf SESSION_EVAL_RESULT_RED"}}
            stop = "tool_use"
        elif result_ids:
            block = {"type": "text", "text": "The requested tool command finished."}
            stop = "end_turn"
        elif any("SESSION_EVAL_FILE_FIXTURE" in text for text in texts):
            block = {"type": "tool_use", "id": "toolu_eval_file_read", "name": "Read",
                     "input": {"file_path": str(self.server.claude_project / "existing.txt")}}
            stop = "tool_use"
        elif any("SESSION_EVAL_RESULT_RED" in text or "codeshepherd-evaluation:" in text for text in texts):
            green = any("codeshepherd-evaluation:" in text for text in texts)
            color = "GREEN" if green else "RED"
            block = {"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex, "name": "Bash",
                     "input": {"command": f"/usr/bin/printf SESSION_EVAL_RESULT_{color}"}}
            stop = "tool_use"
        else:
            block = {"type": "text", "text": "Fixture ready."}
            stop = "end_turn"

        usage = {"input_tokens": 9, "output_tokens": 1}
        message = {"id": "msg_" + uuid.uuid4().hex, "type": "message", "role": "assistant", "content": [],
                   "model": body["model"], "stop_reason": None, "stop_sequence": None, "usage": usage}
        start = {**block, **({"input": {}} if stop == "tool_use" else {"text": ""})}
        delta = ({"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
                 if stop == "tool_use" else {"type": "text_delta", "text": block["text"]})
        events = [
            ("message_start", {"message": message}),
            ("content_block_start", {"index": 0, "content_block": start}),
            ("content_block_delta", {"index": 0, "delta": delta}),
            ("content_block_stop", {"index": 0}),
            ("message_delta", {"delta": {"stop_reason": stop, "stop_sequence": None}, "usage": usage}),
            ("message_stop", {}),
        ]
        data = "".join(f"event: {name}\ndata: {json.dumps({'type': name, **payload})}\n\n" for name, payload in events)
        return 200, "text/event-stream", data.encode()


def main():
    verify, runtime, output = sys.argv[1:]
    assert runtime in {"codex", "claude", "claude-side", "attachments", "opening-goal"}
    # Keep the caller's /tmp or /private/tmp spelling for attachment containment tests.
    output = str(Path(output).absolute() if runtime == "attachments" else Path(output).resolve())
    env = os.environ.copy()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Gateway)
    server.side_probe = runtime == "claude-side"
    if server.side_probe:
        server.questions = server.evaluations = 0
        runtime = "claude"
        env["CODESHEPHERD_CLAUDE_SIDE_PROBE"] = "1"
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_port}"
    env["CODESHEPHERD_EVALUATION_FIXTURE_ENDPOINT"] = base + "/v1"
    if runtime == "opening-goal":
        codex_home = Path(output).resolve().with_name(Path(output).name + "-codex-home")
        codex_home.mkdir()
        (codex_home / "config.toml").write_text(f"""model = "fixture-execution"
model_provider = "fixture"
[model_providers.fixture]
name = "Fixture"
base_url = "{base}/fixture-execution/v1"
request_max_retries = 0
stream_max_retries = 0
""")
        env["CODEX_HOME"] = str(codex_home)
        server.opening_goal_requests = []
    if runtime == "claude":
        server.claude_project = Path(output).resolve()
        config = Path(output).parent / (Path(output).name + "-claude-config")
        config.mkdir(parents=True, exist_ok=True)
        env.update({
            "CLAUDE_CONFIG_DIR": str(config.resolve()),
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "ANTHROPIC_BASE_URL": base,
            "ANTHROPIC_AUTH_TOKEN": "loopback-fixture",
            "ANTHROPIC_API_KEY": "",
            "CLAUDE_CODE_OAUTH_TOKEN": "",
        })
        bridge = env.get("AGENTTRACTER_CLAUDE_BRIDGE")
        if not bridge:
            raise RuntimeError("Set AGENTTRACTER_CLAUDE_BRIDGE to the prepared SDK bridge.")
        wrapper = config / "loopback-bridge.mjs"
        wrapper.write_text(r"""
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
const bridge = process.env.CODESHEPHERD_FIXTURE_SDK_BRIDGE;
const endpoint = process.env.CODESHEPHERD_FIXTURE_CLAUDE_BASE;
const url = new URL(endpoint);
if (url.protocol !== 'http:' || url.hostname !== '127.0.0.1' || !url.port) throw new Error('Expected a loopback endpoint.');
const child = spawn(process.execPath, [bridge, process.argv[2]], { stdio: ['pipe', 'inherit', 'inherit'] });
const input = createInterface({ input: process.stdin });
input.on('line', line => {
    const call = JSON.parse(line);
    if (call.method === 'turn/start' || call.method === 'models/list') {
        call.params.connectionEnvironment = { ANTHROPIC_BASE_URL: endpoint, ANTHROPIC_AUTH_TOKEN: 'loopback-fixture' };
        if (call.method === 'turn/start') call.params.model = 'fixture-opus';
    }
    child.stdin.write(JSON.stringify(call) + '\n');
});
input.on('close', () => child.stdin.end());
child.on('exit', code => process.exit(code ?? 1));
""")
        env.update({
            "AGENTTRACTER_CLAUDE_BRIDGE": str(wrapper.resolve()),
            "CODESHEPHERD_FIXTURE_SDK_BRIDGE": str(Path(bridge).resolve()),
            "CODESHEPHERD_FIXTURE_CLAUDE_BASE": base,
        })
        (config / "settings.json").write_text(json.dumps({"permissions": {
            "allow": ["Bash(/usr/bin/printf SESSION_EVAL_RESULT_RED)", "Bash(/usr/bin/printf SESSION_EVAL_RESULT_GREEN)"]
        }}))
    try:
        if runtime == "opening-goal":
            result = subprocess.run([verify, "session-evaluation-opening-goal", str(Path(output).resolve()),
                                     base + "/v1/responses"], env=env, check=False)
            if result.returncode:
                return result.returncode
            requests = server.opening_goal_requests
            assert len(requests) == 4, len(requests)
            follow_up, goal, combined, reopened = (request["messages"] for request in requests)
            assert [row["text"] for row in follow_up] == ["Also verify that the header stays unchanged."]
            assert [row["text"] for row in goal] == ["Verify that the exported CSV preserves leading zeros."]
            assert goal[0]["id"] != follow_up[0]["id"]
            assert combined == goal + follow_up, combined
            assert reopened == combined, reopened
            assert all(not row["referenceContext"] for row in requests)
            print("Loopback verified four generator requests, including identical ordered messages after reopening.")
            return 0
        if runtime == "attachments":
            env["CODEX_HOME"] = str(Path(output) / "codex-home")
            return subprocess.run([verify, "session-evaluation-attachments", output,
                                   base + "/v1/responses"], env=env, check=False).returncode
        code = subprocess.run([verify, "session-evaluation-live", runtime, output], env=env, check=False).returncode
        if server.side_probe and code == 0:
            assert (server.questions, server.evaluations) == (3, 2)
            transcripts = list((config / "projects").rglob("*.jsonl"))
            assert any("Plan the export" in path.read_text() for path in transcripts)
            assert all("codeshepherd-delivery-check:" not in path.read_text() for path in transcripts)
            print("Three native side questions. No check prompt in the saved Claude transcript.")
        return code
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


if __name__ == "__main__":
    sys.exit(main())
