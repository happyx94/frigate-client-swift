#!/usr/bin/env python3
"""Local HTTP servers for LiveServerTests: redirects and file downloads.

Usage: test_server.py PORT_A PORT_B

Both ports answer /api/echo with the Authorization header they got and count the hits on /api/hits.
On port A:
  /api/same          302 to /api/echo
  /sub/api/rel       302 to the relative "echo", which is /sub/api/echo (a server behind a path prefix)
  /api/cross         307 to port B (another origin)
  /api/file/<n>.bin  n bytes, needs "Bearer t.o.k"
  /exports/<n>.mp4   n bytes, needs "Bearer t.o.k"
  /api/cases/c1/download  a small zip, same auth
  /api/cases/empty/download  404 "No exports available"
  /api/missing.bin   404 with a JSON message
  /api/sized/<n>     n bytes with Content-Length
  /api/chunked/<n>   n bytes, chunked, no Content-Length
  /api/stall         Content-Length of 100 MB, 600 bytes, then nothing for 20 s
  /api/bigerror      500 with a 1 MiB chunked body
"""
import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_A = int(sys.argv[1]) if len(sys.argv) > 1 else 8091
PORT_B = int(sys.argv[2]) if len(sys.argv) > 2 else 8092
hits = {PORT_A: 0, PORT_B: 0}
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        port = self.server.server_address[1]
        path = self.path.split("?")[0]
        if path == "/api/hits":
            with lock:
                return self.send(200, json.dumps(hits[port]).encode())
        if path == "/api/echo":
            with lock:
                hits[port] += 1
            body = {"auth": self.headers.get("Authorization"), "port": port}
            return self.send(200, json.dumps(body).encode())
        if port == PORT_A and path == "/sub/api/rel":
            return self.redirect(302, "echo")
        if port == PORT_A and path == "/sub/api/echo":
            return self.send(200, json.dumps({"auth": self.headers.get("Authorization"), "path": path}).encode())
        if port == PORT_A and path == "/api/same":
            return self.redirect(302, "/api/echo")
        if port == PORT_A and path == "/api/cross":
            return self.redirect(307, f"http://127.0.0.1:{PORT_B}/api/echo")
        if port == PORT_A and path.startswith("/api/file/") and path.endswith(".bin"):
            if self.headers.get("Authorization") != "Bearer t.o.k":
                return self.send(401, b'{"message":"unauthorized"}')
            n = int(path[len("/api/file/"):-4])
            return self.send(200, bytes(i % 251 for i in range(n)), "application/octet-stream")
        if port == PORT_A and path.startswith("/exports/") and path.endswith(".mp4"):
            # Frigate serves export files outside /api, behind the same auth.
            if self.headers.get("Authorization") != "Bearer t.o.k":
                return self.send(401, b'{"message":"unauthorized"}')
            n = int(path[len("/exports/"):-4])
            return self.send(200, bytes(i % 251 for i in range(n)), "video/mp4")
        if port == PORT_A and path == "/api/cases/c1/download":
            # A zip of the case's exports.
            if self.headers.get("Authorization") != "Bearer t.o.k":
                return self.send(401, b'{"message":"unauthorized"}')
            return self.send(200, b"PK\x03\x04" + bytes(i % 251 for i in range(5000)), "application/zip")
        if port == PORT_A and path == "/api/cases/empty/download":
            return self.send(404, b'{"success":false,"message":"No exports available"}')
        if port == PORT_A and path == "/api/missing.bin":
            return self.send(404, b'{"message":"Clip not found"}')
        if port == PORT_A and path.startswith("/api/sized/"):
            return self.send(200, b"s" * int(path[len("/api/sized/"):]), "application/octet-stream")
        if port == PORT_A and path.startswith("/api/chunked/"):
            return self.chunked(200, int(path[len("/api/chunked/"):]))
        if port == PORT_A and path == "/api/bigerror":
            return self.chunked(500, 1 << 20)
        if port == PORT_A and path == "/api/stall":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(100_000_000))
            self.end_headers()
            # Apple's URLSession sniffs the first 512 bytes before it hands over the response.
            self.wfile.write(b"s" * 600)
            self.wfile.flush()
            time.sleep(20)
            self.close_connection = True
            return
        self.send(404, b'{"detail":"Not Found"}')

    def redirect(self, code, location):
        self.send_response(code)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def send(self, code, body, ctype="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def chunked(self, code, n, size=16 << 10):
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            sent = 0
            while sent < n:
                part = b"c" * min(size, n - sent)
                self.wfile.write(b"%x\r\n%s\r\n" % (len(part), part))
                self.wfile.flush()
                sent += len(part)
            self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    def log_message(self, *args):
        pass


servers = [ThreadingHTTPServer(("127.0.0.1", p), Handler) for p in (PORT_A, PORT_B)]
for s in servers[1:]:
    threading.Thread(target=s.serve_forever, daemon=True).start()
servers[0].serve_forever()
