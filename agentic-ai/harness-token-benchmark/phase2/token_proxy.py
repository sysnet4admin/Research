#!/usr/bin/env python3
"""token_proxy.py: a proxy that records token usage per call, between a harness and a model server
(harness-token-benchmark phase 2, 2026-11-19).

It forwards requests and responses unchanged. While streaming the response to the client it keeps a copy, and reads the usage
from that copy after the response ends.

  python token_proxy.py --listen 11435 --upstream http://127.0.0.1:11434 --log calls.jsonl --tag-file CURRENT_RUN

One line per call in the log: time, tag (run name), path, status, model, number of messages, system prompt characters, number of
tools and characters of the tool definitions, normalized tokens (input_total = full prompt including cache, cache_read,
cache_write, output) and the original usage.
The tag is the string the runner writes to --tag-file for each run. It is empty when the file does not exist.
With --bodies-dir, the full body of the first request of each tag is kept, to inspect the system prompt and the tool definitions.
The whole prompt is stored, so be careful when sharing these files.
"""
import argparse, asyncio, gzip, json, os, time
from pathlib import Path

from aiohttp import ClientSession, ClientTimeout, web

HOP = {"host", "content-length", "transfer-encoding", "connection", "keep-alive", "proxy-connection", "upgrade", "te", "trailer"}
# Reading usage from the response copy needs an uncompressed response. The request body is untouched; only this header is dropped.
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
    """Map the different usage formats to input_total (full prompt including cache), cache_read, cache_write and output."""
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
    """Find the usage in the response body (the full copy for a stream). Returns (kind, raw_usage)."""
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
    # The Responses API of ollama 0.33.2 sometimes sends an SSE body with Content-Type application/x-ndjson, so checking only the
    # header misses those calls. Treat the body as SSE when it has data: lines, whatever the header says.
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
        # Skip model lookups (/api/show and the like) and keep the first request that has messages (goose 1.60 calls /api/show first)
        if bodies and tag and tag not in seen_tags and body and meta.get("n_messages"):
            seen_tags.add(tag)
            (bodies / f"{tag.replace('/', '_')}.first.json.gz").write_bytes(gzip.compress(body))
        headers = {k: v for k, v in request.headers.items() if k.lower() not in REQ_DROP}
        headers["Accept-Encoding"] = "identity"   # set explicitly so that aiohttp does not add its default (gzip) back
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
                            client_gone = True   # keep reading to the end so usage is recorded even if the harness disconnects first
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
