#!/usr/bin/env python3
"""Serves the gold set editor to this Mac only, and saves what is corrected.

A server rather than a plain file because a page opened from disk may neither read
the clips nor write the corrections back. It listens on 127.0.0.1, answers only
requests addressed to it by that name, and can reach nothing outside its folder.
"""
import http.server
import json
import os
import re
import sys

FOLDER = os.path.realpath(sys.argv[1])
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
PAGE = os.path.join(os.path.dirname(os.path.realpath(__file__)), "gold-editor.html")
GOLD = os.path.join(FOLDER, "gold.json")
HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body=b"", kind="text/plain; charset=utf-8", extra=()):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy",
                         "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'")
        for name, value in extra:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def is_ours(self):
        # Another site can point a browser at this port. It cannot fake these.
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in HOSTS and (
            origin is None or origin.removeprefix("http://") in HOSTS)

    def do_GET(self):
        if not self.is_ours():
            return self.reply(403)
        if self.path == "/":
            return self.reply(200, open(PAGE, "rb").read(), "text/html; charset=utf-8")
        if self.path == "/gold.json":
            return self.reply(200, open(GOLD, "rb").read(), "application/json")
        if self.path == "/original.json":
            return self.reply(200, open(os.path.join(FOLDER, "heard-today.json"), "rb").read(), "application/json")
        found = re.fullmatch(r"/audio/(\d\d-(?:mixed|microphone|systemAudio)\.wav)", self.path)
        path = found and os.path.join(FOLDER, "audio", found[1])
        if not path or not os.path.isfile(path):
            return self.reply(404)
        data = open(path, "rb").read()
        # Browsers seek inside audio by asking for ranges.
        wanted = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if not wanted:
            return self.reply(200, data, "audio/wav", [("Accept-Ranges", "bytes")])
        start = int(wanted[1])
        end = min(int(wanted[2] or len(data) - 1), len(data) - 1)
        if start > end:
            return self.reply(416)
        self.reply(206, data[start:end + 1], "audio/wav",
                   [("Accept-Ranges", "bytes"), ("Content-Range", f"bytes {start}-{end}/{len(data)}")])

    def do_POST(self):
        if not self.is_ours() or self.path != "/gold.json" or self.headers.get("Origin") is None:
            return self.reply(403)
        try:
            new = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            old = json.load(open(GOLD, encoding="utf-8"))
            # A page that failed to load must not be able to save an empty set.
            if [c["clip"] for c in new] != [c["clip"] for c in old]:
                return self.reply(409, b"The clips do not match the ones on disk.")
        except (ValueError, KeyError, TypeError):
            return self.reply(400, b"That was not a gold set.")
        partial = GOLD + ".partial"
        with open(partial, "w", encoding="utf-8") as file:
            json.dump(new, file, ensure_ascii=False, indent=2, sort_keys=True)
        os.replace(partial, GOLD)
        self.reply(204)


print(f"Open http://127.0.0.1:{PORT} to correct the clips. Every change is saved as you make it.", flush=True)
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
