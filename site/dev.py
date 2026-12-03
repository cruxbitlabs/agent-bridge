#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
"""The site, served on this machine with live reload: edit site/ or docs/ and the open pages reload.

    python3 site/dev.py [port]      # default 8642: http://127.0.0.1:8642/

Builds with site/build.sh into _site, watches site/ and docs/, rebuilds on a change, and tells the open pages to
reload (a server-sent event on /__reload; a small script is added to every HTML page it serves, never to the files).
Listens on 127.0.0.1 only. Standard library only.
"""
import functools
import http.server
import os
import shutil
import subprocess
import sys
import threading
import time

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(root, "_site")
port = int(sys.argv[1]) if len(sys.argv) > 1 else 8642
watched = [os.path.join(root, "site"), os.path.join(root, "docs"), os.path.join(root, ".claude-plugin", "plugin.json")]
SNIPPET = (b'<script>(()=>{const s=new EventSource("/__reload");s.onmessage=()=>location.reload();'
           b's.onerror=()=>{s.close();setTimeout(()=>location.reload(),1500)}})()</script>')

version = 0
changed = threading.Condition()


def bash():
    if os.name == "nt":  # Git's bash, not WSL's (System32\bash.exe)
        for p in (r"C:\Program Files\Git\bin\bash.exe", r"C:\Program Files (x86)\Git\bin\bash.exe"):
            if os.path.exists(p):
                return p
    return shutil.which("bash") or "bash"


def build(names=None):
    global version
    t = time.time()
    # only the landing page when no doc, docs template or filter changed (the docs take most of a build)
    docs = names is None or any(n.startswith("docs") or n.endswith(("doc.html", "links.lua", "build.sh")) for n in names)
    env = dict(os.environ, SITE_ONLY="" if docs else "landing")
    r = subprocess.run([bash(), os.path.join(root, "site", "build.sh"), out], cwd=root, capture_output=True, text=True,
                       encoding="utf-8", errors="replace", env=env)
    if r.returncode:
        print(f"[dev] build failed:\n{r.stdout}{r.stderr}", flush=True)
        return
    with changed:
        version += 1
        changed.notify_all()
    print(f"[dev] rebuilt in {time.time() - t:.1f}s, pages reloading", flush=True)


def snapshot():
    seen = {}
    for w in watched:
        if os.path.isfile(w):
            seen[w] = os.stat(w).st_mtime_ns
            continue
        for d, _, files in os.walk(w):
            for f in files:
                p = os.path.join(d, f)
                try:
                    seen[p] = os.stat(p).st_mtime_ns
                except OSError:
                    pass
    return seen


def watch():
    last = snapshot()
    while True:
        time.sleep(0.4)
        now = snapshot()
        if now != last:
            time.sleep(0.3)  # an editor saving several files: one build
            before, last = last, snapshot()
            names = sorted(os.path.relpath(p, root) for p in set(before) | set(last) if before.get(p) != last.get(p))
            print(f"[dev] changed: {', '.join(names[:4])}{' …' if len(names) > 4 else ''}", flush=True)
            build(names)


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):  # quiet
        pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def do_GET(self):
        if self.path == "/__reload":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            seen = version
            try:
                while True:
                    with changed:
                        changed.wait(timeout=15)
                    msg = b"data: reload\n\n" if version != seen else b": ping\n\n"
                    self.wfile.write(msg)
                    self.wfile.flush()
                    if version != seen:
                        return
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                return
        path = self.translate_path(self.path)
        if os.path.isdir(path):
            path = os.path.join(path, "index.html")
        if path.endswith(".html") and os.path.isfile(path):
            body = open(path, "rb").read().replace(b"</body>", SNIPPET + b"</body>", 1)
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()


if __name__ == "__main__":
    build()
    threading.Thread(target=watch, daemon=True).start()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=out))
    server.daemon_threads = True
    print(f"[dev] http://127.0.0.1:{port}/  (watching site/ and docs/; Ctrl+C stops)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
