"""Minimal MCP backend: one tool, default (stateful) or stateless_http, plus a counter of what it receives."""
import collections, gc, json, os, sys
import uvicorn
from mcp.server import MCPServer
from mcp.server.transport_security import TransportSecuritySettings
port, stateless = int(sys.argv[1]), sys.argv[2] == "stateless"
mcp = MCPServer("repro")
@mcp.tool(name="get-sum")
def get_sum(a: float, b: float) -> str:
    return str(a + b)
inner = mcp.streamable_http_app(stateless_http=stateless, transport_security=TransportSecuritySettings(enable_dns_rebinding_protection=False))
seen, codes, conns, mgr = collections.Counter(), collections.Counter(), set(), None
async def app(scope, receive, send):
    global mgr
    if scope["type"] != "http": return await inner(scope, receive, send)
    if scope["path"] == "/count":
        mgr = mgr or next((o for o in gc.get_objects() if type(o).__name__ == "StreamableHTTPSessionManager"), None)
        body = json.dumps({"seen": dict(seen), "codes": dict(codes), "registered": len(getattr(mgr, "_server_instances", ())), "pid": os.getpid(), "conns": len(conns)}).encode()
        await send({"type": "http.response.start", "status": 200, "headers": [(b"content-type", b"application/json")]})
        return await send({"type": "http.response.body", "body": body})
    conns.add(tuple(scope["client"])); label = scope["method"]
    async def rx():
        nonlocal label
        m = await receive()
        if m["type"] == "http.request" and m.get("body") and label == "POST":
            label = "POST " + json.loads(m["body"]).get("method", "?"); seen[label] += 1
        return m
    async def tx(m):
        if m["type"] == "http.response.start": codes[f'{label} {m["status"]}'] += 1
        await send(m)
    if label != "POST": seen[label] += 1
    await inner(scope, rx, tx)
uvicorn.run(app, host="127.0.0.1", port=port, log_level="warning")
