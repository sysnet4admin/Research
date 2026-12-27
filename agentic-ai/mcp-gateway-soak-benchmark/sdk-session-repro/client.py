"""Opens and closes N sessions, one after another: initialize, notifications/initialized, one tools/call, DELETE."""
import collections, http.client, json, subprocess, sys, time
port, pid, total, version, mode = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5]
WARMUP = 500; conn = http.client.HTTPConnection("127.0.0.1", port, timeout=20); status = collections.Counter()
def request(method, body=None, session=None, path="/mcp"):
    h = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}
    if session: h["Mcp-Session-Id"] = session
    if not body or body["method"] != "initialize": h["MCP-Protocol-Version"] = "2025-06-18"
    conn.request(method, path, json.dumps(body) if body else None, h); r = conn.getresponse(); return r, r.read()
def held():
    d = json.loads(request("GET", path="/sessions")[1])
    if d["pid"] != pid: sys.exit(f"port {port} is used by another process")
    return d["held"]
def rss():
    time.sleep(1); return int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)])) / 1024
def session():
    r, _ = request("POST", {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "repro", "version": "1"}}})
    sid = r.getheader("mcp-session-id"); request("POST", {"jsonrpc": "2.0", "method": "notifications/initialized"}, sid)
    r, data = request("POST", {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "get-sum", "arguments": {"a": 1, "b": 2}}}, sid)
    status["call ok" if r.status == 200 and b'"3.0"' in data else f"call {r.status}"] += 1
    if sid: status[f"DELETE {request('DELETE', session=sid)[0].status}"] += 1
for _ in range(100):  # wait until the server answers
    try: held(); break
    except (OSError, ValueError): conn.close(); time.sleep(.2)
else: sys.exit("the server did not start")
for _ in range(WARMUP): session()
warm = rss()
for _ in range(total - WARMUP): session()
end = rss(); closed = status["DELETE 200"] if mode == "stateful" else "-"
if status["call ok"] != total or closed not in (total, "-"): sys.exit(f"unexpected responses: {dict(status)}")
print(f"{version:<8} {mode:<10} {total:>8} {closed:>8} {held():>11} {warm:>10.1f} -> {end:.1f} MiB {(end - warm) * 1024 / (total - WARMUP):>9.2f} KiB")
