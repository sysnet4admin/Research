#!/usr/bin/env python3
"""goose 를 ACP(Agent Client Protocol) 에이전트로 띄우고 traceparent 를 실은 프롬프트 1개를 보낸다.

goose 1.55(#12697)부터 session/prompt 의 _meta 에 담긴 traceparent 와 tracestate 가 그 턴의
MCP tools/call _meta 로 넘어간다. 이 클라이언트는 그 경로를 재려고 만들었다.

- session/new 에 MCP 서버 1개(HTTP)를 준다. 서버는 받은 헤더와 _meta 를 돌려주는 reflect 다.
- 권한 요청(session/request_permission)은 허용으로 답한다.
- 주고받은 메시지를 모두 --log 파일(JSON Lines)에 남기고, 결과 요약 1줄을 stdout 에 JSON 으로 찍는다.

사용:
  acp_client.py --goose <goose 실행 파일> --mcp-url <URL> --traceparent <값> [--tracestate <값>]
                --log <파일> [--timeout 300] [--prompt <문장>]
goose 의 provider 와 모델, OTLP 설정은 환경 변수로 넘긴다(러너가 정한다).
"""
import argparse
import json
import os
import subprocess
import sys
import threading
import time

DEFAULT_PROMPT = ("Call the reflect tool exactly once with note set to 'trace-check'. "
                  "Then reply with the single word DONE. Do not call any other tool.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--goose", required=True)
    ap.add_argument("--mcp-url", required=True)
    ap.add_argument("--mcp-name", default="reflect")
    ap.add_argument("--traceparent", required=True)
    ap.add_argument("--tracestate", default="")
    ap.add_argument("--log", required=True)
    ap.add_argument("--timeout", type=int, default=300)
    ap.add_argument("--prompt", default=DEFAULT_PROMPT)
    ap.add_argument("--cwd", default=os.getcwd())
    a = ap.parse_args()

    logf = open(a.log, "w", encoding="utf-8")
    lock = threading.Lock()

    def log(direction, obj):
        with lock:
            logf.write(json.dumps({"t": round(time.time(), 3), "dir": direction, "msg": obj},
                                  ensure_ascii=False) + "\n")
            logf.flush()

    proc = subprocess.Popen([a.goose, "acp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=open(a.log + ".stderr", "w"), text=True, bufsize=1)

    pending = {}
    tool_results = []
    tool_calls = []
    state = {"next_id": 1, "error": None}

    def send(obj):
        log("out", obj)
        proc.stdin.write(json.dumps(obj) + "\n")
        proc.stdin.flush()

    def request(method, params):
        rid = state["next_id"]
        state["next_id"] += 1
        ev = threading.Event()
        pending[rid] = {"event": ev, "resp": None}
        send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
        return rid, ev

    def reader():
        for line in proc.stdout:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except ValueError:
                log("in-raw", line)
                continue
            log("in", msg)
            if "id" in msg and ("result" in msg or "error" in msg) and msg["id"] in pending:
                pending[msg["id"]]["resp"] = msg
                pending[msg["id"]]["event"].set()
                continue
            method = msg.get("method")
            if method == "session/request_permission":
                opts = (msg.get("params") or {}).get("options") or []
                pick = next((o for o in opts if str(o.get("kind", "")).startswith("allow")), opts[0] if opts else None)
                outcome = ({"outcome": "selected", "optionId": pick.get("optionId")} if pick
                           else {"outcome": "cancelled"})
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"outcome": outcome}})
            elif method == "session/update":
                up = (msg.get("params") or {}).get("update") or {}
                kind = up.get("sessionUpdate")
                if kind == "tool_call":
                    tool_calls.append(up)
                elif kind == "tool_call_update":
                    for c in up.get("content") or []:
                        inner = c.get("content") if isinstance(c, dict) else None
                        text = (inner or {}).get("text") if isinstance(inner, dict) else None
                        if text:
                            tool_results.append(text)
                    raw = up.get("rawOutput")
                    if raw is not None:
                        tool_results.append(raw if isinstance(raw, str) else json.dumps(raw))
            elif "id" in msg and method:
                # fs/terminal 같은 다른 요청은 지원하지 않는다고 답한다.
                send({"jsonrpc": "2.0", "id": msg["id"],
                      "error": {"code": -32601, "message": "not supported by this client"}})

    threading.Thread(target=reader, daemon=True).start()

    summary = {"traceparent_sent": a.traceparent, "tracestate_sent": a.tracestate}
    deadline = time.time() + a.timeout

    def wait(ev, what):
        left = deadline - time.time()
        if left <= 0 or not ev.wait(left):
            raise TimeoutError(what)

    try:
        rid, ev = request("initialize", {
            "protocolVersion": 1,
            "clientCapabilities": {"fs": {"readTextFile": False, "writeTextFile": False}, "terminal": False},
        })
        wait(ev, "initialize")
        init = pending[rid]["resp"]
        summary["agent_info"] = (init.get("result") or {}).get("agentInfo")
        summary["agent_caps"] = (init.get("result") or {}).get("agentCapabilities")

        rid, ev = request("session/new", {
            "cwd": a.cwd,
            "mcpServers": [{"type": "http", "name": a.mcp_name, "url": a.mcp_url, "headers": []}],
        })
        wait(ev, "session/new")
        sresp = pending[rid]["resp"]
        if "error" in sresp:
            raise RuntimeError("session/new: " + json.dumps(sresp["error"]))
        sid = sresp["result"]["sessionId"]

        meta = {"traceparent": a.traceparent}
        if a.tracestate:
            meta["tracestate"] = a.tracestate
        rid, ev = request("session/prompt", {
            "sessionId": sid,
            "prompt": [{"type": "text", "text": a.prompt}],
            "_meta": meta,
        })
        wait(ev, "session/prompt")
        presp = pending[rid]["resp"]
        if "error" in presp:
            raise RuntimeError("session/prompt: " + json.dumps(presp["error"]))
        summary["stop_reason"] = presp["result"].get("stopReason")
    except Exception as e:  # noqa: BLE001
        summary["error"] = f"{type(e).__name__}: {e}"
    finally:
        try:
            proc.stdin.close()
        except Exception:  # noqa: BLE001
            pass
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()

    summary["tool_calls"] = len(tool_calls)
    seen = []
    for t in tool_results:
        try:
            obj = json.loads(t)
        except (ValueError, TypeError):
            continue
        if isinstance(obj, dict) and "headers" in obj:
            seen.append(obj)
    summary["reflect_seen"] = seen
    print(json.dumps(summary, ensure_ascii=False))
    return 0 if "error" not in summary else 1


if __name__ == "__main__":
    sys.exit(main())
