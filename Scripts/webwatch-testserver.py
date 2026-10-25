#!/usr/bin/env python3
"""A tiny local server for Web Watcher's self-test: python3 webwatch-testserver.py <port>"""
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

state = {"price": "120.00", "flaky": "up"}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body, ctype="text/html; charset=utf-8", extra=None):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if u.path == "/shop":
            self.send(200, f'<html><body><h1>Shoes</h1><span class="price">${state["price"]}</span><span class="was">$150.00</span></body></html>')
        elif u.path == "/set":
            state["price"] = q["price"][0]; self.send(200, "ok")
        elif u.path == "/reset":
            state["price"] = "120.00"; state["flaky"] = "up"; self.send(200, "ok")
        elif u.path == "/feed.xml":
            self.send(200, '<?xml version="1.0"?><rss version="2.0"><channel><title>Blog</title><item><title>Post one</title></item><item><title>Post two</title></item></channel></rss>', "application/rss+xml")
        elif u.path == "/big":
            self.send(200, b"<html><body>" + b"x" * (4 * 1024 * 1024) + b"</body></html>")
        elif u.path == "/latin1":
            self.send(200, '<html><body><p>Café crème</p></body></html>'.encode("latin-1"), "text/html; charset=iso-8859-1")
        elif u.path == "/echo-header":
            self.send(200, "<html><body><p>token=" + (self.headers.get("X-Watch-Token") or "none") + "</p></body></html>")
        elif u.path == "/js":
            self.send(200, '<html><body><span id="price">loading…</span><script>setTimeout(function(){document.getElementById("price").textContent="$42.00"},300)</script></body></html>')
        elif u.path == "/flaky":
            if "mode" in q: state["flaky"] = q["mode"][0]; self.send(200, "ok")
            elif state["flaky"] == "down": self.send(503, "unavailable")
            else: self.send(200, "<html><body>up</body></html>")
        else:
            self.send(404, "nope")

HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
