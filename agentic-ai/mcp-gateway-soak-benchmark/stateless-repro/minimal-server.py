import sys
import uvicorn
from mcp.server import MCPServer

mcp = MCPServer("demo")

@mcp.tool(name="get-sum")
def get_sum(a: float, b: float) -> str:
    return str(a + b)

uvicorn.run(mcp.streamable_http_app(), host="127.0.0.1", port=int(sys.argv[1]) if len(sys.argv) > 1 else 8000)
