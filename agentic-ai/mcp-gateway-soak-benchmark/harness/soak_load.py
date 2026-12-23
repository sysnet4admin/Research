#!/usr/bin/env python3
"""장기 부하 시험의 구간(slot) 1개에 부하를 보내는 프로그램. agent-router-study/harness/rategen.py 의 사본이다(2026-12-04).

바뀐 것:
  (1) 세션 회전(churn): 정해진 간격마다 새 MCP 세션을 열고(initialize, notifications/initialized) 도구를 1번
      부른 뒤 세션 ID 가 있으면 DELETE 로 닫는다. 결과에 연 세션 수, 실패 수, 지연, DELETE 응답 코드를 남긴다.
      처음(12-04 리허설)에는 닫지 않고 버렸는데 백엔드(mcp-b) 메모리가 26분에 79 -> 132MiB 로 늘었다. 게이트웨이는
      클라이언트 세션 상태를 갖지 않으므로(agentgateway v1.8.1 은 세션 ID 를 주지 않고 Agent Router 는 상태를 암호화한 ID 에
      담는다) 버린 세션은 백엔드에만 쌓이고 2주 동안 백엔드 OOM 이 게이트웨이 측정을 오염시킨다. 그래서 닫는다.
  (1-1) 구간이 끝날 때 워커 세션도 DELETE 로 닫는다(rategen 은 닫지 않는다).
  (2) 결과를 --out 파일에 한 줄 JSON 으로 덧붙인다(jsonl). 표본 배열은 남기지 않고 백분위만 남긴다.
나머지(정한 시각에 보내고 빈 워커가 없으면 shed 로 세는 방식, reuse/close)는 rategen 과 같다.

원래 설명(rategen.py): 목표 rps를 고정해 재는 부하 측정기. agentgateway-study가 쓴 방식과 같은 잣대다.

동시성을 열어 놓고 쓸면 포화 지점만 보이고 "같은 부하에서 얼마를 더 쓰는가"를
못 낸다. 그래서 보낼 시각을 미리 정해 두고 그 일정대로 던진다. 일정 시각에 빈
워커가 없으면 그 요청은 보내지 못한 것으로 세고(shed) 달성 rps와 함께 적는다.

연결 모드가 둘이다. reuse는 keep-alive를 유지하고 close는 요청마다 연결을 새로
연다. MCP 프록시가 백엔드로 나갈 때 Go 기본 전송을 그대로 써서 호스트당 유휴
연결을 2개만 두므로 이 구분이 결과를 나눌 수 있다.
"""
import argparse, json, os, queue, statistics, threading, time
import httpx


def sse_json(text):
    for line in text.splitlines():
        if line.startswith("data: "):
            try:
                return json.loads(line[6:])
            except json.JSONDecodeError:
                return None
    return None


class Worker(threading.Thread):
    def __init__(self, url, tool, mode, q, res, lock):
        super().__init__(daemon=True)
        self.url, self.tool, self.mode = url, tool, mode
        self.q, self.res, self.lock = q, res, lock
        self.c = httpx.Client(timeout=30.0)
        self.h = {"Content-Type": "application/json",
                  "Accept": "application/json, text/event-stream"}
        self.ready = threading.Event()

    def open_session(self):
        r = self.c.post(self.url, headers=self.h, content=json.dumps(
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                        "clientInfo": {"name": "rate", "version": "1"}}}))
        sid = r.headers.get("mcp-session-id")
        if sid:
            self.h["Mcp-Session-Id"] = sid
        self.c.post(self.url, headers=self.h, content=json.dumps(
            {"jsonrpc": "2.0", "method": "notifications/initialized"}))
        self.ready.set()

    def run(self):
        try:
            self.open_session()
        except Exception as e:
            self.res["init_err"] = str(e)[:120]
            self.ready.set()
            return
        body = json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                           "params": {"name": self.tool, "arguments": {"a": 1, "b": 2}}})
        h = dict(self.h)
        if self.mode == "close":
            h["Connection"] = "close"
        while True:
            item = self.q.get()
            if item is None:
                break
            t0 = time.perf_counter()
            try:
                r = self.c.post(self.url, headers=h, content=body)
                ms = (time.perf_counter() - t0) * 1000
                j = sse_json(r.text)
                ok = r.status_code == 200 and j is not None and "result" in j
                with self.lock:
                    self.res["samples"].append(ms)
                    self.res["codes"][r.status_code] = self.res["codes"].get(r.status_code, 0) + 1
                    if ok:
                        self.res["ok"] += 1
                    else:
                        self.res["err"] += 1
            except Exception:
                with self.lock:
                    self.res["err"] += 1
        if "Mcp-Session-Id" in self.h:
            try:
                r = self.c.delete(self.url, headers=self.h)
                with self.lock:
                    self.res["del_codes"][r.status_code] = self.res["del_codes"].get(r.status_code, 0) + 1
            except Exception:
                with self.lock:
                    self.res["del_codes"]["exc"] = self.res["del_codes"].get("exc", 0) + 1
        self.c.close()


def pct(xs, p):
    if not xs:
        return None
    xs = sorted(xs)
    return round(xs[min(len(xs) - 1, int(round(p / 100 * (len(xs) - 1))))], 3)


def churn(url, tool, every, stop, cres):
    """every 초마다 새 세션을 열고 도구를 1번 호출한 뒤 DELETE 로 닫는다."""
    h0 = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    body = json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                       "params": {"name": tool, "arguments": {"a": 1, "b": 2}}})
    nxt = time.perf_counter()
    while not stop.is_set():
        nxt += every
        t0 = time.perf_counter()
        try:
            with httpx.Client(timeout=30.0) as c:
                h = dict(h0)
                r = c.post(url, headers=h, content=json.dumps(
                    {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                     "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": "soak-churn", "version": "1"}}}))
                sid = r.headers.get("mcp-session-id")
                if sid:
                    h["Mcp-Session-Id"] = sid
                c.post(url, headers=h, content=json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}))
                r2 = c.post(url, headers=h, content=body)
                j = sse_json(r2.text)
                ok = r.status_code == 200 and r2.status_code == 200 and j is not None and "result" in j
                if sid:
                    rd = c.delete(url, headers=h)
                    cres["del_codes"][rd.status_code] = cres["del_codes"].get(rd.status_code, 0) + 1
            cres["ms"].append((time.perf_counter() - t0) * 1000)
            cres["ok" if ok else "err"] += 1
            if sid:
                cres["with_sid"] += 1
        except Exception as e:
            cres["err"] += 1
            cres["last_err"] = str(e)[:120]
        d = nxt - time.perf_counter()
        if d > 0:
            stop.wait(d)


def run(url, tool, rate, dur, conc, mode, churn_every=0.0):
    q = queue.Queue(maxsize=conc)
    lock = threading.Lock()
    res = {"samples": [], "codes": {}, "ok": 0, "err": 0, "del_codes": {}}
    ws = [Worker(url, tool, mode, q, res, lock) for _ in range(conc)]
    for w in ws:
        w.start()
    for w in ws:
        w.ready.wait(30)
    cstop = threading.Event()
    cres = {"ms": [], "ok": 0, "err": 0, "with_sid": 0, "last_err": None, "del_codes": {}}
    ct = None
    if churn_every > 0:
        ct = threading.Thread(target=churn, args=(url, tool, churn_every, cstop, cres), daemon=True)
        ct.start()

    total = int(rate * dur)
    interval = 1.0 / rate
    start = time.perf_counter()
    shed = 0
    for i in range(total):
        due = start + i * interval
        now = time.perf_counter()
        if due > now:
            time.sleep(due - now)
        try:
            q.put_nowait(i)
        except queue.Full:
            shed += 1
    elapsed = time.perf_counter() - start
    cstop.set()
    for _ in ws:
        q.put(None)
    for w in ws:
        w.join(60)
    if ct:
        ct.join(60)

    s = res["samples"]
    return {"rate_target": rate, "dur": dur, "conc": conc, "mode": mode,
            "url": url, "tool": tool, "ts": time.strftime("%Y-%m-%dT%H:%M:%S"),
            "elapsed": round(elapsed, 2), "issued": total - shed, "shed": shed,
            "n": len(s), "ok": res["ok"], "err": res["err"],
            "codes": {str(k): v for k, v in res["codes"].items()},
            "init_err": res.get("init_err"),
            "rate_achieved": round(len(s) / elapsed, 2) if elapsed else None,
            "p50": pct(s, 50), "p95": pct(s, 95), "p99": pct(s, 99),
            "min": round(min(s), 3) if s else None,
            "mean": round(statistics.mean(s), 3) if s else None,
            "churn_every_s": churn_every, "churn_ok": cres["ok"], "churn_err": cres["err"],
            "churn_with_sid": cres["with_sid"], "churn_last_err": cres["last_err"],
            "churn_p50": pct(cres["ms"], 50), "churn_p99": pct(cres["ms"], 99),
            "worker_del_codes": {str(k): v for k, v in res["del_codes"].items()},
            "churn_del_codes": {str(k): v for k, v in cres["del_codes"].items()}}


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--tool", default="mcpb__get-sum")
    ap.add_argument("--rate", type=float, required=True)
    ap.add_argument("--dur", type=int, default=30)
    ap.add_argument("--conc", type=int, default=8)
    ap.add_argument("--mode", choices=["close", "reuse"], default="reuse")
    ap.add_argument("--churn-every", type=float, default=0.0, help="새 세션을 여는 간격(초). 0 이면 끔")
    ap.add_argument("--label", required=True)
    ap.add_argument("--out", required=True, help="한 줄 JSON 을 덧붙일 파일(jsonl)")
    ap.add_argument("--extra", default="{}", help="결과에 합칠 JSON(구간 번호 등)")
    a = ap.parse_args()
    r = run(a.url, a.tool, a.rate, a.dur, a.conc, a.mode, a.churn_every)
    r["label"] = a.label
    r.update(json.loads(a.extra))
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    with open(a.out, "a") as f:
        f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"[{a.label}] 목표={a.rate} 달성={r['rate_achieved']} p50={r['p50']} p99={r['p99']} shed={r['shed']} "
          f"오류={r['err']} 세션회전 ok={r['churn_ok']} err={r['churn_err']}")
