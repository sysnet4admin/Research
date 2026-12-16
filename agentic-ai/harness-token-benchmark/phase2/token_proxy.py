#!/usr/bin/env python3
"""token_proxy.py: 하네스와 모델 서버 사이에서 호출마다 토큰 사용량을 기록하는 프록시(harness-token-benchmark 2단계, 2026-11-19).

요청과 응답은 바꾸지 않고 그대로 넘긴다. 응답을 클라이언트에 흘려보내면서 사본을 모아 끝난 뒤 usage 를 읽는다.

  python token_proxy.py --listen 11435 --upstream http://127.0.0.1:11434 --log calls.jsonl --tag-file CURRENT_RUN

기록(호출마다 한 줄): 시각, 태그(런 이름), 경로, 상태, 모델, 메시지 수, 시스템 프롬프트 글자 수, 도구 수와 도구 정의 글자 수,
정규화한 토큰(input_total = 캐시 포함 전체 프롬프트, cache_read, cache_write, output)과 원래 usage.
태그는 러너가 런마다 --tag-file 에 쓴 문자열이다. 파일이 없으면 빈 문자열이다.
--bodies-dir 를 주면 태그마다 첫 요청의 본문 전체를 남긴다(시스템 프롬프트와 도구 정의 확인용. 프롬프트 전문이 저장되므로 공유할 때 주의한다).
"""
import argparse, asyncio, gzip, json, os, time
from pathlib import Path

from aiohttp import ClientSession, ClientTimeout, web

HOP = {"host", "content-length", "transfer-encoding", "connection", "keep-alive", "proxy-connection", "upgrade", "te", "trailer"}
# 응답 사본에서 usage 를 읽으려면 압축되지 않은 응답이 필요하다. 요청 본문은 그대로이고 이 헤더만 넘기지 않는다.
REQ_DROP = HOP | {"accept-encoding"}


def tag_of(path):
    try:
        return Path(path).read_text().strip()
    except Exception:
        return ""


def req_meta(body):
    m = {"req_bytes": len(body)}
    try:
        j = json.loads(body)
    except Exception:
        return m
    if not isinstance(j, dict):
        return m
    m["model"] = j.get("model")
    m["stream"] = j.get("stream")
    msgs = j.get("messages") or j.get("input") or []
    m["n_messages"] = len(msgs) if isinstance(msgs, list) else None
    sys_chars = 0
    if isinstance(j.get("system"), (str, list)):                     # Anthropic
        sys_chars += len(json.dumps(j["system"], ensure_ascii=False))
    if isinstance(j.get("instructions"), str):                       # Responses API
        sys_chars += len(j["instructions"])
    if isinstance(msgs, list):
        for x in msgs:
            if isinstance(x, dict) and x.get("role") in ("system", "developer"):
                sys_chars += len(json.dumps(x.get("content"), ensure_ascii=False))
    m["sys_chars"] = sys_chars
    tools = j.get("tools") or []
    m["tools_n"] = len(tools) if isinstance(tools, list) else None
    m["tools_chars"] = len(json.dumps(tools, ensure_ascii=False)) if tools else 0
    return m


def norm_usage(u, kind):
    """여러 형식의 usage 를 input_total(캐시 포함 전체 프롬프트), cache_read, cache_write, output 으로 맞춘다."""
    if not u:
        return {}
    if kind == "anthropic":
        inp = u.get("input_tokens") or 0; cw = u.get("cache_creation_input_tokens") or 0; cr = u.get("cache_read_input_tokens") or 0
        return {"input_total": inp + cw + cr, "cache_read": cr, "cache_write": cw, "output": u.get("output_tokens")}
    if kind == "responses":
        d = u.get("input_tokens_details") or {}
        return {"input_total": u.get("input_tokens"), "cache_read": d.get("cached_tokens") or 0, "cache_write": 0,
                "output": u.get("output_tokens")}
    if kind == "openai":
        d = u.get("prompt_tokens_details") or {}
        return {"input_total": u.get("prompt_tokens"), "cache_read": d.get("cached_tokens") or 0, "cache_write": 0,
                "output": u.get("completion_tokens")}
    if kind == "ollama":
        return {"input_total": u.get("prompt_eval_count"), "cache_read": 0, "cache_write": 0, "output": u.get("eval_count")}
    return {}


def parse_usage(ctype, data):
    """응답 본문(스트림이면 전체 사본)에서 usage 를 찾는다. (kind, raw_usage) 를 돌려준다."""
    text = data.decode("utf-8", "replace")
    found = (None, None)
    anth = {}
    lines = text.splitlines()
    if "ndjson" in ctype or (ctype.startswith("application/json") and "\n{" in text.strip()):
        for ln in lines:
            try:
                j = json.loads(ln)
            except Exception:
                continue
            if isinstance(j, dict) and j.get("done") and "prompt_eval_count" in j:
                found = ("ollama", {k: j.get(k) for k in ("prompt_eval_count", "eval_count")})
        if found[0]:
            return found
    # ollama 0.33.2 의 Responses API 는 SSE 본문에 Content-Type application/x-ndjson 을 붙이는 경우가 있다(헤더로만 판단하면 이런
    # 호출을 놓친다). 헤더가 아니라 본문에 data: 줄이 있는지로 SSE 를 판단한다.
    if "event-stream" in ctype or any(ln.startswith("data:") for ln in lines):
        for ln in lines:
            if not ln.startswith("data:"):
                continue
            s = ln[5:].strip()
            if not s or s == "[DONE]":
                continue
            try:
                j = json.loads(s)
            except Exception:
                continue
            t = j.get("type")
            if t == "message_start":
                anth.update((j.get("message") or {}).get("usage") or {})
            elif t == "message_delta" and j.get("usage"):
                anth.update({k: v for k, v in j["usage"].items() if v is not None})
            elif t == "response.completed":
                found = ("responses", (j.get("response") or {}).get("usage"))
            elif j.get("usage"):
                found = ("openai", j["usage"])
        if anth:
            return ("anthropic", anth)
        return found
    try:
        j = json.loads(text)
    except Exception:
        return found
    if isinstance(j, dict):
        if "prompt_eval_count" in j:
            return ("ollama", {k: j.get(k) for k in ("prompt_eval_count", "eval_count")})
        u = j.get("usage")
        if u:
            if "cache_creation_input_tokens" in u or j.get("type") == "message":
                return ("anthropic", u)
            if "input_tokens" in u:
                return ("responses", u)
            return ("openai", u)
    return found


def make_app(args):
    upstream = args.upstream.rstrip("/")
    logf = open(args.log, "a", buffering=1)
    seen_tags = set()
    bodies = Path(args.bodies_dir) if args.bodies_dir else None
    if bodies:
        bodies.mkdir(parents=True, exist_ok=True)

    async def handler(request):
        body = await request.read()
        t0 = time.time()
        tag = tag_of(args.tag_file) if args.tag_file else ""
        meta = req_meta(body)
        # 모델 정보 조회(/api/show 등)는 건너뛰고 대화가 있는 첫 요청을 남긴다(goose 1.60 은 /api/show 를 먼저 부른다)
        if bodies and tag and tag not in seen_tags and body and meta.get("n_messages"):
            seen_tags.add(tag)
            (bodies / f"{tag.replace('/', '_')}.first.json.gz").write_bytes(gzip.compress(body))
        headers = {k: v for k, v in request.headers.items() if k.lower() not in REQ_DROP}
        headers["Accept-Encoding"] = "identity"   # aiohttp 가 기본값(gzip)을 다시 넣지 않게 명시한다
        url = upstream + request.rel_url.raw_path_qs if hasattr(request.rel_url, "raw_path_qs") else upstream + str(request.rel_url)
        rec = {"ts": round(t0, 3), "tag": tag, "method": request.method, "path": request.path, **meta}
        sess = request.app["sess"]
        try:
            async with sess.request(request.method, url, headers=headers, data=body, allow_redirects=False) as up:
                resp = web.StreamResponse(status=up.status, headers={k: v for k, v in up.headers.items() if k.lower() not in HOP})
                await resp.prepare(request)
                buf = bytearray()
                client_gone = False
                async for chunk in up.content.iter_any():
                    buf.extend(chunk)
                    if not client_gone:
                        try:
                            await resp.write(chunk)
                        except (ConnectionResetError, RuntimeError):
                            client_gone = True   # 하네스가 먼저 끊어도 응답은 끝까지 읽어 usage 를 남긴다
                if not client_gone:
                    try:
                        await resp.write_eof()
                    except (ConnectionResetError, RuntimeError):
                        client_gone = True
                rec["client_gone"] = client_gone
                kind, raw = parse_usage(up.headers.get("Content-Type", ""), bytes(buf))
                rec.update({"status": up.status, "resp_bytes": len(buf), "usage_kind": kind, "usage_raw": raw,
                            **norm_usage(raw, kind), "dur_s": round(time.time() - t0, 3)})
                return resp
        except Exception as e:
            rec.update({"status": "proxy_error", "error": repr(e)[:300], "dur_s": round(time.time() - t0, 3)})
            raise
        finally:
            logf.write(json.dumps(rec, ensure_ascii=False) + "\n")

    async def on_start(app):
        app["sess"] = ClientSession(timeout=ClientTimeout(total=None, sock_read=args.read_timeout), auto_decompress=False)

    async def on_stop(app):
        await app["sess"].close()

    app = web.Application(client_max_size=256 * 1024 * 1024)
    app.router.add_route("*", "/{tail:.*}", handler)
    app.on_startup.append(on_start)
    app.on_cleanup.append(on_stop)
    return app


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--listen", type=int, required=True)
    ap.add_argument("--upstream", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--tag-file", default="")
    ap.add_argument("--bodies-dir", default="")
    ap.add_argument("--read-timeout", type=float, default=3600)
    a = ap.parse_args()
    web.run_app(make_app(a), host="127.0.0.1", port=a.listen, print=None)
