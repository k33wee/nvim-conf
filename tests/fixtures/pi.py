#!/usr/bin/env python3
"""Deterministic stand-in for `pi --mode rpc`: no credentials, network, tools, or terminal needed."""
import json
import os
import sys
import time

mode = os.environ.get("NVIM_PI_FIXTURE", "normal")
replies = {"completion": " b", "fenced": "```lua\n b\n```", "multiline": " b\n+ 1", "empty": ""}
log = os.environ.get("NVIM_PI_LOG")


def record(value):
    if log:
        with open(log, "a", encoding="utf-8") as stream:
            stream.write(json.dumps(value, ensure_ascii=False) + "\n")


def emit(value):
    # CRLF and a split record: the client must cope with both.
    data = (json.dumps(value, ensure_ascii=False) + "\r\n").encode()
    os.write(1, data[: len(data) // 2])
    time.sleep(0.002)
    os.write(1, data[len(data) // 2 :])


record({"argv": sys.argv[1:], "cwd": os.getcwd()})
for line in sys.stdin.buffer:
    command = json.loads(line)
    record(command)
    kind = command["type"]
    if kind == "prompt":
        emit({"type": "response", "id": command.get("id"), "command": kind, "success": True, "data": {"disposition": "started"}})
        if mode == "slow":
            time.sleep(2)
        message = replies.get(mode, " b")
        if mode == "stream":
            for piece in [" b", " + 1", " + 2"]:
                emit({"type": "message_update", "assistantMessageEvent": {"type": "text_delta", "contentIndex": 0, "delta": piece}})
                time.sleep(0.15)
        emit({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "text", "text": message}], "stopReason": "stop"}})
        emit({"type": "agent_settled", "aborted": False})
    elif kind == "get_state":
        emit({"type": "response", "id": command.get("id"), "command": kind, "success": True, "data": {"isStreaming": False}})
