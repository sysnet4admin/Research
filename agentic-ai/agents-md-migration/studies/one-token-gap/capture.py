# Records request BODIES only (never headers, which carry the auth token) and answers with an error,
# so nothing is forwarded to Anthropic. Bound to 127.0.0.1.
import http.server, json, os, sys, itertools
OUT = sys.argv[1]; n = itertools.count(1)
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("content-length", 0) or 0))
        i = next(n)
        with open(os.path.join(OUT, f"{os.environ.get('TAG','x')}-{i:02d}{self.path.replace('/','_')[:40]}.json"), "wb") as f: f.write(body)
        msg = json.dumps({"type": "error", "error": {"type": "invalid_request_error", "message": "capture only"}}).encode()
        self.send_response(400); self.send_header("content-type", "application/json"); self.send_header("content-length", str(len(msg))); self.end_headers(); self.wfile.write(msg)
    def do_GET(self): self.do_POST()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[2])), H).serve_forever()
