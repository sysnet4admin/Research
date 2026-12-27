"""The MCP server of this study plus GET /sessions, which reports how many sessions the SDK still holds."""
import importlib.util, json, os, sys
import uvicorn
path, port, mode = sys.argv[1], int(sys.argv[2]), sys.argv[3]
spec = importlib.util.spec_from_file_location("study_server", path)
study = importlib.util.module_from_spec(spec); spec.loader.exec_module(study)
# study.app is what ran in the cluster: the SDK default, stateful. "stateless" serves the same tools with stateless_http=True.
inner = study.app if mode == "stateful" else study.mcp.streamable_http_app(stateless_http=True, transport_security=study.security)
async def app(scope, receive, send):
    if scope["type"] != "http" or scope["path"] != "/sessions": return await inner(scope, receive, send)
    body = json.dumps({"pid": os.getpid(), "held": len(study.mcp.session_manager._server_instances)}).encode()
    await send({"type": "http.response.start", "status": 200, "headers": [(b"content-type", b"application/json")]})
    await send({"type": "http.response.body", "body": body})
uvicorn.run(app, host="127.0.0.1", port=port, log_level="warning")
