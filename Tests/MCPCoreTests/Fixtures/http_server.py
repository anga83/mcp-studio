"""Loopback-only MCP fixture with strict authentication and protocol headers."""

import base64
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

modern = "2026-07-28"
legacy = "2025-11-25"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send(self, code, body=None, headers=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(code)
        if body is not None:
            self.send_header("Content-Type", "application/json")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data:
            self.wfile.write(data)

    def authorized(self):
        if self.headers.get("Authorization") == "Bearer fixture" and self.headers.get("X-Key") == "fixture-key":
            return True
        self.send(401)
        return False

    def do_GET(self):
        if self.authorized():
            self.send(405)

    def do_DELETE(self):
        if self.authorized():
            self.send(204 if self.headers.get("Mcp-Session-Id") == "fixture-session" else 400)

    def do_POST(self):
        if not self.authorized():
            return
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            self.wfile.write(b'data: {"jsonrpc":"2.0","method":"notifications/progress"}\n\n')
            self.wfile.flush()
            time.sleep(1.5)
            self.wfile.write(b'data: {"jsonrpc":"2.0","id":1,"result":{}}\n\n')
            self.wfile.flush()
            return
        method = body["method"]
        request_id = body.get("id")
        params = body.get("params", {})
        result = {}

        def error(status, code, message):
            self.send(status, {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}})

        is_modern = self.path == "/modern"
        if is_modern:
            meta = params.get("_meta", {})
            if (
                self.headers.get("MCP-Protocol-Version") != modern
                or self.headers.get("Mcp-Method") != method
                or self.headers.get("Mcp-Session-Id") is not None
                or meta.get("io.modelcontextprotocol/protocolVersion") != modern
                or meta.get("io.modelcontextprotocol/clientCapabilities") != {}
            ):
                error(400, -32020, "Modern request headers or metadata do not match")
                return
        elif method not in ("server/discover", "initialize"):
            if self.headers.get("MCP-Protocol-Version") != legacy or self.headers.get("Mcp-Session-Id") != "fixture-session":
                self.send(404)
                return

        if method == "server/discover":
            if not is_modern:
                discovery_status = 200 if self.path == "/legacy-json-rpc-error" else 400
                error(discovery_status, -32601, "Unknown method")
                return
            result = {
                "resultType": "complete",
                "supportedVersions": [modern],
                "_meta": {"io.modelcontextprotocol/serverInfo": {"name": "HTTP Modern", "version": "1"}},
                "capabilities": {"tools": {}, "resources": {}},
                "ttlMs": 0,
                "cacheScope": "private",
            }
        elif method == "initialize":
            if is_modern:
                error(404, -32601, "Unexpected initialize")
                return
            result = {"protocolVersion": legacy, "serverInfo": {"name": "HTTP Legacy", "version": "1"},
                      "capabilities": {"tools": {}, "resources": {}}}
        elif method == "notifications/initialized":
            self.send(202)
            return
        elif method == "tools/list":
            if params.get("cursor") == "second":
                result = {"tools": [{"name": "slow", "inputSchema": {"type": "object"}}]}
            else:
                result = {"tools": [{
                    "name": "über",
                    "inputSchema": {"type": "object", "properties": {
                        "nested": {"type": "object", "properties": {"label": {"type": "string", "x-mcp-header": "Label"}}}
                    }},
                }], "nextCursor": "second"}
        elif method == "resources/list":
            error(200, -32603, "Fixture resource catalog failure")
            return
        elif method == "resources/templates/list":
            result = {"resourceTemplates": []}
        elif method == "tools/call":
            if params["name"] == "slow":
                time.sleep(2)
                result = {"content": [{"type": "text", "text": "finished"}]}
            else:
                if is_modern:
                    encode = lambda value: "=?base64?" + base64.b64encode(value.encode()).decode() + "?="
                    if self.headers.get("Mcp-Name") != encode("über") or self.headers.get("Mcp-Param-Label") != encode("Köln"):
                        error(400, -32020, "Missing or incorrect mirrored headers")
                        return
                result = {"structuredContent": {"label": params["arguments"]["nested"]["label"]},
                          "content": [{"type": "text", "text": "OK"}]}
        else:
            error(200, -32601, "Unknown fixture method")
            return

        if is_modern:
            result.setdefault("resultType", "complete")
        reply = {"jsonrpc": "2.0", "id": request_id, "result": result}
        if method == "tools/call" and params["name"] != "slow":
            notification = '{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"test","progress":1}}'
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.end_headers()
            self.wfile.write(("id: first\r\ndata: " + notification + "\r\n\r\n"
                              + "id: reply\r\ndata: " + json.dumps(reply) + "\r\n\r\n").encode())
            self.wfile.flush()
        else:
            headers = {"Mcp-Session-Id": "fixture-session"} if method == "initialize" else None
            try:
                self.send(200, reply, headers)
            except (BrokenPipeError, ConnectionResetError):
                pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
