#!/usr/bin/env python3
import json, sys, time, os, uuid

def emit(obj):
    print(json.dumps(obj), flush=True)

def valid_uuid(value):
    try:
        uuid.UUID(value)
        return True
    except (TypeError, ValueError):
        return False

root = "chat-fixture"
session = {"id":root,"name":"Verify export settings","cwd":os.getcwd(),"status":{"type":"idle"}}
start = int(time.time() * 1000) - 60000
history = [
 {"turnId":"history","startedAtMs":start,"completedAtMs":start,"item":{"id":"prompt","type":"userMessage","content":[{"type":"text","text":"Check that export settings are preserved."}]}},
 {"turnId":"history","startedAtMs":start+3000,"completedAtMs":start+4000,"item":{"id":"verify","type":"commandExecution","command":"swift test","status":"completed","exitCode":0}},
 {"turnId":"history","startedAtMs":start+6000,"completedAtMs":start+6000,"item":{"id":"reply","type":"agentMessage","phase":"final_answer","text":"The export settings check passed. The saved settings survived reopening."}},
]
for line in sys.stdin:
    msg = json.loads(line)
    method = msg.get("method")
    if "id" not in msg:
        continue
    i, params = msg["id"], msg.get("params",{})
    reply = {"id":i,"result":{}}
    if method == "thread/list":
        reply["result"] = {"data":[] if "ancestorThreadId" in params else [session]}
    elif method in ("thread/read","thread/resume"):
        reply["result"] = {"thread":session}
    elif method == "thread/items/list":
        reply["result"] = {"data":history}
    elif method == "skills/list":
        reply["result"] = {"data":[{"cwd":cwd,"skills":[
            {"name":"verify-export","path":os.path.join(cwd,"verify-export","SKILL.md"),"enabled":True}
        ]} for cwd in params.get("cwds",[])]}
    elif method == "thread/turns/list" and params.get("sortDirection") == "asc":
        if params.get("itemsView") != "full" or params.get("limit") != 1:
            emit({"id":i,"error":{"code":-32602,"message":"Expected one full opening turn"}})
            continue
        if params.get("cursor") == "later-turn":
            reply["result"] = {"data":[{"id":"later","items":[{"id":"follow-up","type":"userMessage",
                "content":[{"type":"text","text":"This is a follow-up."}]}]}]}
        else:
            reply["result"] = {"data":[{"id":"history","items":[row["item"] for row in history[:3]]}],
                               "nextCursor":"later-turn"}
    elif method in ("thread/loaded/list","thread/turns/list"):
        reply["result"] = {"data":[]}
    elif method in ("turn/start","turn/steer"):
        text = params.get("input",[{}])[0].get("text")
        client_id = params.get("clientUserMessageId")
        if text and text.startswith("<send_user_message_question_reply>\n"):
            _, payload, close = text.splitlines()
            item_id = "live-question" if method == "turn/steer" else "idle-question"
            expected_replies = [{"questionItemId":json.dumps(["request_user_input_async",item_id,0],separators=(",",":")),
                                 "question":"Which build?", "answer":"Debug"}]
            if close != "</send_user_message_question_reply>" or json.loads(payload) != expected_replies or not client_id or params.get("threadId") != root or params.get("expectedTurnId") != ("chat-live" if method == "turn/steer" else None):
                emit({"id":i,"error":{"code":-32602,"message":"Unexpected async question reply"}})
                continue
            turn_id = "chat-live" if method == "turn/steer" else "answer-followup"
            if method == "turn/start":
                emit({"method":"turn/started","params":{"threadId":root,"turn":{"id":turn_id,"status":"inProgress"}}})
            emit({"method":"item/completed","params":{"threadId":root,"turnId":turn_id,
                "item":{"id":item_id+"-answer","type":"userMessage","clientId":client_id,
                "content":[{"type":"text","text":text}]}}})
            emit({"id":i,"result":{"turn":{"id":turn_id,"status":"inProgress"}} if method == "turn/start" else {"turnId":turn_id}})
            continue
        if text == "Verify the pending waterfall message":
            time.sleep(1.5)
        if text == "Reject this waterfall message":
            emit({"id": i, "error": {"code": -32602, "message": "Fixture rejected the pending message"}})
            continue
        expected = "Start the isolated verification" if method == "turn/start" else "Keep the verification scoped"
        expected_id = (client_id is None or valid_uuid(client_id)) if method == "turn/start" else (client_id or "").startswith("codeshepherd-steer:")
        accepted_text = text == expected or (method == "turn/steer" and text == "Keep --oneline in this message")
        accepted_text = accepted_text or text == "Verify the pending waterfall message"
        if not expected_id or not accepted_text or params.get("threadId") != root or params.get("expectedTurnId") != (None if method=="turn/start" else "chat-live"):
            emit({"id":i,"error":{"code":-32602,"message":"Unexpected chat payload"}})
            continue
        if method == "turn/start":
            emit({"method":"turn/started","params":{"threadId":root,"turn":{"id":"chat-live","status":"inProgress"}}})
            reply["result"] = {"turn":{"id":"chat-live","status":"inProgress"}}
        else:
            reply["result"] = {"turnId":"chat-live"}
        emit({"method":"item/completed","params":{"threadId":root,"turnId":"chat-live","item":{"id":method,"type":"userMessage","clientId":client_id,"content":[{"type":"text","text":text}]}}})
    emit(reply)
