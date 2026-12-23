"""N tools/call from a 2026-07-28 client (no session), then what the backend received."""
import http.client, json, sys, collections
gw, be, N = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]); V = "2026-07-28"; P = "io.modelcontextprotocol/"
c = http.client.HTTPConnection("127.0.0.1", gw, timeout=20); st = collections.Counter(); bad = None
for i in range(N):
    b = {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": "get-sum", "arguments": {"a": 1, "b": 2}, "_meta": {P + "protocolVersion": V, P + "clientInfo": {"name": "repro", "version": "1"}, P + "clientCapabilities": {}}}}
    c.request("POST", "/mcp", json.dumps(b), {"Accept": "application/json, text/event-stream", "Content-Type": "application/json", "MCP-Protocol-Version": V, "Mcp-Method": "tools/call", "Mcp-Name": "get-sum"})
    r = c.getresponse(); d = r.read(); st[(r.status, b'"3.0"' in d)] += 1; bad = bad or (None if b'"3.0"' in d else d[:300])
k = http.client.HTTPConnection("127.0.0.1", be, timeout=20); k.request("GET", "/count"); d = json.loads(k.getresponse().read())
if st[(200, True)] != N: sys.exit(f"calls failed: {dict(st)} {bad}")
n = sum(d["seen"].values()); print(f"{V:<12} {sys.argv[5] if len(sys.argv) > 5 else '':<10} {sys.argv[4]:<26} {N:>7} {n:>9} {n / N:>9.1f}   {d['seen']}"); print(f"{'':12} new backend connections: {d['conns']}")
