#!/usr/bin/env python3
"""Deterministic Pi wire peer: no credentials, network, tools, or terminal needed."""
import json
import os
import sys
import time

mode = os.environ.get("NVIM_PI_FIXTURE", "normal")
log = os.environ.get("NVIM_PI_LOG")


def record(value):
    if log:
        with open(log, "a", encoding="utf-8") as stream:
            stream.write(json.dumps(value, ensure_ascii=False) + "\n")


def emit(value):
    data = (json.dumps(value, ensure_ascii=False) + "\r\n").encode()
    # Deliberately split inside a UTF-8 codepoint and across JSONL boundaries.
    split = data.find("✓".encode()) + 1 if "✓".encode() in data else len(data) // 2
    os.write(1, data[:split])
    time.sleep(0.002)
    os.write(1, data[split:])


def response(command, data=None, error=None):
    emit({"type": "response", "id": command.get("id"), "command": command["type"],
          "success": not error, "data": data, "error": error})


record({"argv": sys.argv[1:], "cwd": os.getcwd()})
if "--print" in sys.argv:
    record({"stdin": sys.stdin.read()})
    if mode in ("completion", "slow_completion"):
        if mode == "slow_completion":
            time.sleep(2)
        sys.stdout.write(" b\n")
        sys.exit(0)
    if mode == "failure":
        print("provider unavailable", file=sys.stderr)
        sys.exit(1)
    if mode == "empty":
        sys.exit(0)
    print("```text\nfix: preserve the full message\n\n- Keep both highlights\n- Handle errors\n```")
    sys.exit(0)

if mode == "exit":
    print("fixture startup failed", file=sys.stderr)
    sys.exit(7)
if mode == "invalid":
    print("not JSON", flush=True)

held = None
session_file = os.environ.get("NVIM_PI_SESSION_FILE")
for line in sys.stdin.buffer:
    command = json.loads(line)
    record(command)
    kind = command["type"]
    if mode == "hang":
        continue
    if kind == "extension_ui_response":
        continue
    if kind == "hold":
        held = command
    elif kind == "release":
        response(command, {"order": 2})
        response(held, {"order": 1})
    elif kind == "fail":
        response(command, error="rejected request")
    elif kind == "get_state":
        state = {"isStreaming": False, "sessionId": "fixture"}
        if session_file:
            state["sessionFile"] = session_file
        response(command, state)
    elif kind == "prompt":
        if mode == "ui":
            method = command["message"]
            response(command, {"disposition": "handled"})
            emit({"type": "extension_ui_request", "id": "dialog-" + method, "method": method,
                  "title": "Permission", "message": "Proceed?", "options": ["Allow", "Block"],
                  "prefill": "edit\nme", "text": "from extension"})
            continue
        if command["message"] == "reject":
            response(command, error="prompt rejected")
            continue
        response(command, {"disposition": "started"})
        emit({"type": "agent_start"})
        emit({"type": "message_end", "message": {"role": "user", "content": command["message"]}})
        emit({"type": "message_start", "message": {"role": "assistant", "content": []}})
        emit({"type": "message_update", "assistantMessageEvent": {"type": "text_delta", "contentIndex": 0, "delta": "draft ✓\u2028"}})
        if mode == "pause_stream":
            time.sleep(0.1)
        emit({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "text", "text": "Final ✓\u2028line"}], "stopReason": "stop"}})
        emit({"type": "tool_execution_start", "toolName": "read", "toolCallId": "tool-1"})
        emit({"type": "tool_execution_end", "toolName": "read", "toolCallId": "tool-1", "result": {"content": [{"type": "text", "text": "tool output"}]}, "isError": False})
        emit({"type": "agent_end", "messages": []})
        time.sleep(0.02)
        emit({"type": "agent_settled", "aborted": False})
    elif kind == "fixture_ui":
        response(command)
        emit({"type": "extension_ui_request", "id": "dialog-1", "method": "confirm", "title": "Permission", "message": "Proceed?"})
    elif kind == "clear_queue" and mode == "queue":
        response(command, {"steering": ["steer me"], "followUp": ["follow up"]})
    elif kind == "get_available_models":
        response(command, {"models": [{"provider": "fixture", "id": "model"}]})
    elif kind == "new_session":
        if mode != "cancel":
            session_file = None
        response(command, {"cancelled": mode == "cancel"})
    else:
        response(command, {})
