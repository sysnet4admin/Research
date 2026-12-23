"""One legacy (2025-06-18) client session: initialize, initialized, then N tools/call."""
import http.client, json, subprocess, sys, time, collections
gw, be, N, name = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
c = http.client.HTTPConnection("127.0.0.1", gw, timeout=20); sid = None; st = collections.Counter()
def rq(b):
    global sid
    h = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json"}
    if b["method"] != "initialize": h["MCP-Protocol-Version"] = "2025-06-18"
    if sid: h["Mcp-Session-Id"] = sid
    c.request("POST", "/mcp", json.dumps(b), h); r = c.getresponse(); d = r.read(); sid = r.getheader("mcp-session-id") or sid; return r.status, d
def count():
    k = http.client.HTTPConnection("127.0.0.1", be, timeout=20); k.request("GET", "/count"); d = json.loads(k.getresponse().read())
    d["rss"] = int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(d["pid"])])) / 1024; return d
s0 = rq({"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "repro", "version": "1"}}})
s1 = rq({"jsonrpc": "2.0", "method": "notifications/initialized"}); time.sleep(.5); base = count()
def calls(n):
    for i in range(n):
        s, d = rq({"jsonrpc": "2.0", "id": i + 1, "method": "tools/call", "params": {"name": "get-sum", "arguments": {"a": 1, "b": 2}}})
        st[(s, b'"3.0"' in d)] += 1
calls(500); time.sleep(1); warm = count(); calls(N - 500); time.sleep(1); end = count()
d = {k: end["seen"].get(k, 0) - base["seen"].get(k, 0) for k in end["seen"]}
ok = st[(200, True)]
if ok != N: sys.exit(f"only {ok} of {N} calls succeeded: {dict(st)}")
print(f"{'2025-06-18':<12} {sys.argv[5]:<10} {name:<26} {N:>7} {sum(d.values()):>9} {sum(d.values()) / N:>9.1f}   {d}")
print(f"{'':12} sessions still registered: {end['registered']}, server RSS {warm['rss']:.1f} -> {end['rss']:.1f} MiB (call 500 -> {N}), new backend connections: {end['conns'] - base['conns']}")
