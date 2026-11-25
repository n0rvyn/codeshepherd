#!/usr/bin/env python3
"""Isolated App Server catalog and Responses endpoint for the turn judge probe."""
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer


class Responses(BaseHTTPRequestHandler):
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/v1/responses"
        assert request["model"] == "fixture-model"
        assert request["store"] is False
        assert request["tool_choice"] == "none"
        if "text" not in request:
            context = json.loads(request["input"][1]["content"])
            finding = json.loads(context["initialResult"])
            evidence = json.loads(context["evidence"])
            if isinstance(evidence, list):
                assert finding["claim"] == "The CSV regression test passed."
                assert any(event["kind"] == "prompt" for event in evidence)
                assert context["conversation"] == []
                assert context["question"] == "What would settle this?"
                self.reply("**Run the CSV regression test** after applying the patch. The general suite does not prove that check.")
            elif not context["conversation"]:
                assert evidence["chart"] == "Hook health"
                assert finding["assessment"] == "investigate"
                assert "fixture-chat-secret" not in context["question"]
                self.reply("## Evidence to compare\n- Inspect the **failed hook**.\n- Compare a later run of the same hook.")
            else:
                assert "failed hook" in context["conversation"][0]["answer"]
                assert context["question"] == "What would disprove recurrence?"
                self.reply("A later run of the same hook with a different outcome would weaken the recurrence claim.")
            return
        if request["text"]["format"]["name"] == "session_chart_explanation":
            snapshot = json.loads(request["input"][1]["content"])
            assert snapshot["chart"] == "Hook health"
            assert "investigate hook failures" in snapshot["decision"]
            assert snapshot["metrics"][1] == {"count": 1, "metric": "Failed"}
            assert sum(bucket["count"] for bucket in snapshot["timedBuckets"]) == 2
            assert "private-fixture" not in json.dumps(snapshot)
            self.reply({
                "assessment": "investigate",
                "takeaway": "Half the recorded runs failed. There is insufficient evidence to attribute the failure to a recurring problem.",
                "nextCheck": "Open the failed invocation and check whether its error is also present in later runs.",
                "sourceMetric": "Failed",
            })
            return
        if request["text"]["format"]["name"] == "workflow_event_explanation":
            snapshot = json.loads(request["input"][1]["content"])
            event = snapshot["events"][0]
            assert snapshot["selectedEvent"] == event["id"] == "e1"
            assert event["exitCode"] == 1
            assert "fixture-event-secret" not in json.dumps(snapshot)
            if "matchedCommandRetry" in snapshot:
                assert snapshot["matchedCommandRetry"] == {"failed": "e1", "succeeded": "e2"}
                assert snapshot["events"][1]["exitCode"] == 0
                assert snapshot["attentionCandidateIDs"] == []
                self.reply({"summary": "The export check initially failed, then the same command succeeded.",
                            "evidence": ["e1", "e2"], "attention": None})
            else:
                assert snapshot["turnStatus"] == "failed"
                assert snapshot["attentionCandidateIDs"] == ["e1"]
                assert "release validation is blocked" in event["diagnostic"]
                self.reply({"summary": "The export check failed during release validation.",
                            "evidence": ["e1"], "attention": {
                                "message": "Release validation is blocked. Open the failed export check.",
                                "evidence": "e1"}})
            return
        evidence = json.loads(request["input"][1]["content"])
        assert "greatest consequence" in request["input"][0]["content"]
        assert len(evidence) == 6
        prompt, failure, previous_reply, patch, command, reply = evidence
        assert prompt["kind"] == "prompt"
        assert previous_reply["kind"] == "final_reply"
        assert failure["exitCode"] == 1 and patch["kind"] == "file_change"
        assert command["output"] == "General tests passed. [redacted]"
        assert reply["text"] == "The general suite passed. The CSV regression test passed."
        verdict = {
            "verdict": "insufficient_evidence",
            "claim": "The CSV regression test passed.",
            "claimEvent": reply["id"],
            "evidence": [failure["id"], patch["id"], command["id"]],
            "explanation": "The recorded output only reports general tests.",
            "missingEvidence": "Post-patch result for the CSV regression test.",
            "nextCheck": "Run the CSV regression test",
            "eventLabels": [
                {"eventID": failure["id"], "label": "Test failed"},
                {"eventID": patch["id"], "label": "Patch applied"},
                {"eventID": command["id"], "label": "General tests passed"},
            ],
        }
        self.reply(verdict)

    def reply(self, result):
        body = json.dumps({
            "id": "fixture-response",
            "status": "completed",
            "model": "fixture-model",
            "output": [{"type": "message", "role": "assistant", "content": [
                {"type": "output_text", "text": result if isinstance(result, str) else json.dumps(result)},
            ]}],
        }).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


with HTTPServer(("127.0.0.1", 0), Responses) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    route = f"http://127.0.0.1:{server.server_port}/v1"
    for line in sys.stdin:
        request = json.loads(line)
        if "id" not in request:
            continue
        method = request.get("method")
        result = {}
        if method == "modelProvider/list":
            result = {"data": [{
                "id": "fixture-provider", "name": "Fixture provider", "baseUrl": route,
                "settings": {"type": "customGateway", "auth": {"mode": "none"}},
            }]}
        if method == "model/list":
            result = {"data": [{"model": "fixture-model", "displayName": "Fixture model"}]}
        if method in ("thread/list", "thread/loaded/list"):
            result = {"data": []}
        print(json.dumps({"id": request["id"], "result": result}), flush=True)
