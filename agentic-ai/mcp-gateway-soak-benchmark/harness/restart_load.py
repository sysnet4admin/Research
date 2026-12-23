#!/usr/bin/env python3
"""백엔드가 재시작할 때 이미 연 세션과 새 세션이 어떻게 되는지 요청 단위로 기록한다(2026-12-23).

soak_load.py 는 구간 단위 백분위만 남겨 재시작 앞뒤를 가를 수 없어서 새로 만들었다. 경로마다 다음을 동시에 보낸다.
  keep  시작할 때 연 세션을 끝까지 사용한다. 실패해도 다시 열지 않는다(soak_load.py 의 워커와 같은 동작)
  spec  세션 ID 를 보낸 요청이 404 를 받으면 initialize 부터 다시 한다(MCP 2025-06-18 스펙의 클라이언트 동작)
  new   NEW_EVERY 초마다 새 세션을 열고 도구를 1번 호출한 뒤 닫는다
사용: restart_load.py run --out cell.jsonl --dur 70 --path label=url=tool ...
      restart_load.py sum --out cell.jsonl --fault-at <epoch>     경로와 종류마다 요약 1줄(JSON)
"""
import argparse, collections, json, threading, time
import httpx

H = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
INIT = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
    "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "restart", "version": "1"}}})
INITED = json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"})


def result_ok(r):
    if r.status_code != 200:
        return False
    for line in r.text.splitlines():
        if line.startswith("data: ") or line.startswith("{"):
            try:
                j = json.loads(line[6:] if line.startswith("data: ") else line)
            except json.JSONDecodeError:
                continue
            if "result" in j:
                return not j["result"].get("isError")
    return False


class Client:
    def __init__(self, a, path, kind, wid, emit):
        self.label, self.url, tool = path
        self.kind, self.wid, self.emit, self.timeout = kind, wid, emit, a.timeout
        self.call_body = json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                     "params": {"name": tool, "arguments": {"a": 1, "b": 2}}})
        self.c, self.sid = httpx.Client(timeout=a.timeout), None

    def post(self, op, body):
        h = dict(H, **({"Mcp-Session-Id": self.sid} if self.sid else {}))
        t0 = time.time()
        try:
            r = self.c.post(self.url, headers=h, content=body)
            ok = r.status_code in (200, 202) if op == "inited" else result_ok(r)
            code, note, sid = r.status_code, "" if ok else r.text[:160], r.headers.get("mcp-session-id")
        except Exception as e:
            ok, code, note, sid = False, type(e).__name__, str(e)[:120], None
        self.emit({"t": round(t0, 3), "path": self.label, "kind": self.kind, "w": self.wid, "op": op, "code": code,
                   "ok": ok, "ms": round((time.time() - t0) * 1000, 1), **({"note": note} if note else {})})
        return ok, code, sid

    def open(self):
        self.sid = None
        ok, _, sid = self.post("init", INIT)
        if ok:
            self.sid = sid
            ok, _, _ = self.post("inited", INITED)
        return ok

    def close(self):
        if self.sid:
            try:
                self.c.delete(self.url, headers=dict(H, **{"Mcp-Session-Id": self.sid}))
            except Exception:
                pass


def worker(a, path, kind, wid, emit, stop, offset):
    cl = Client(a, path, kind, wid, emit)
    opened = cl.open()
    nxt = time.time() + offset
    while not stop.is_set():
        d = nxt - time.time()
        if d > 0 and stop.wait(d):
            break
        nxt = max(nxt + 1 / a.rate, time.time() - 1 / a.rate)
        if not opened and kind == "spec":
            opened = cl.open()
            if not opened:
                continue
        _, code, _ = cl.post("call", cl.call_body)
        if kind == "spec" and code == 404 and cl.sid:
            opened = cl.open()
    cl.close()


def opener(a, path, emit, stop):
    nxt = time.time()
    while not stop.is_set():
        cl = Client(a, path, "new", 0, emit)
        if cl.open():
            cl.post("call", cl.call_body)
        cl.close()
        cl.c.close()
        nxt = max(nxt + a.new_every, time.time())
        stop.wait(max(0, nxt - time.time()))


def run(a):
    rows, lock, stop, ts = [], threading.Lock(), threading.Event(), []

    def emit(r):
        with lock:
            rows.append(r)
    for p in a.path:
        path = p.split("=", 2)
        path = (path[0], path[1], path[2])
        for i in range(a.workers):
            for j, k in enumerate(("keep", "spec")):
                ts.append(threading.Thread(target=worker, args=(a, path, k, i, emit, stop, (2 * i + j) / (2 * a.workers * a.rate)), daemon=True))
        ts.append(threading.Thread(target=opener, args=(a, path, emit, stop), daemon=True))
    for t in ts:
        t.start()
    time.sleep(a.dur)
    stop.set()
    for t in ts:
        t.join(a.timeout + 5)
    with open(a.out, "w") as f:
        for r in sorted(rows, key=lambda r: r["t"]):
            f.write(json.dumps(r, ensure_ascii=False) + "\n")


def summarize(a):
    rows = [json.loads(l) for l in open(a.out)]
    end = max(r["t"] for r in rows)
    g = collections.defaultdict(list)
    for r in rows:
        g[(r["path"], r["kind"])].append(r)
    for (p, k), rs in g.items():
        calls = [r for r in rs if r["op"] == "call"]
        # new 는 세션 1개를 시도 1건으로 센다. initialize 가 실패하면 도구를 호출하지 않으므로 실패한 initialize 도 넣는다
        tries = sorted(calls + [r for r in rs if r["op"] != "call" and not r["ok"]], key=lambda r: r["t"]) if k != "keep" else calls
        after = [r for r in tries if r["t"] + r["ms"] / 1000 >= a.fault_at]
        bad = [r for r in after if not r["ok"]]
        lastbad = max((r["t"] + r["ms"] / 1000 for r in bad), default=None)
        good = [r["t"] + r["ms"] / 1000 for r in after if r["ok"] and (lastbad is None or r["t"] >= lastbad - 0.001)]
        tail = [r for r in after if r["t"] >= end - a.tail]
        print(json.dumps({"path": p, "kind": k, "before": len(tries) - len(after), "before_err": sum(not r["ok"] for r in tries if r not in after),
                          "after": len(after), "after_err": len(bad), "codes": dict(collections.Counter(str(r["code"]) for r in bad)),
                          "tail_ok": sum(r["ok"] for r in tail), "tail_n": len(tail), "recovered": bool(tail) and all(r["ok"] for r in tail),
                          "recover_s": round(min(good) - a.fault_at, 1) if bad and good else (0 if not bad else None),
                          "reopened": sum(r["op"] == "init" and r["ok"] and r["t"] > a.fault_at for r in rs) if k == "spec" else None,
                          "max_ms": max((r["ms"] for r in after), default=None)}, ensure_ascii=False))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["run", "sum"])
    ap.add_argument("--out", required=True)
    ap.add_argument("--path", action="append", default=[], help="label=url=tool")
    ap.add_argument("--dur", type=float, default=70)
    ap.add_argument("--rate", type=float, default=2, help="워커 1개의 초당 요청")
    ap.add_argument("--workers", type=int, default=2, help="keep 과 spec 각각의 수")
    ap.add_argument("--new-every", type=float, default=1)
    ap.add_argument("--timeout", type=float, default=10)
    ap.add_argument("--fault-at", type=float)
    ap.add_argument("--tail", type=float, default=10, help="끝에서 이 시간 동안 모두 성공하면 회복으로 본다")
    a = ap.parse_args()
    (run if a.cmd == "run" else summarize)(a)
