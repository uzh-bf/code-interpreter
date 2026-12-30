"""Render one artifact-build result as an unprivileged process inside the VM."""

import base64
import json
import mimetypes
import re
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from threading import Thread
from urllib.parse import unquote

MAX_BYTES = 10_000_000
REQUIRED = {"index.html", "index.css", "index.js"}

# The iframe keeps its opaque origin. Its URL supplies a base for imported assets.
FRAME = b"""<!doctype html><link rel="icon" href="data:,">
<style>*{margin:0;border:0}iframe{width:100vw;height:100vh;display:block}</style>
<iframe sandbox="allow-scripts" src="/index.html"></iframe>"""

# A successful Chromium exit alone also accepts an empty root after a failed
# script. This is a functional signal only. The artifact is always untrusted.
OBSERVER = b"""<script>
(() => {
  let failed = false;
  const fail = () => {
    if (!failed) fetch('/_failed');
    failed = true;
  };
  addEventListener('error', fail, true);
  addEventListener('unhandledrejection', fail);
  addEventListener('load', () => {
    const timer = setInterval(async () => {
      const root = document.getElementById('root');
      if (!root?.hasChildNodes() || failed) return;
      clearInterval(timer);
      try {
        await Promise.all([document.fonts.ready, ...Array.from(document.images, img => img.decode())]);
        if (!failed && root.hasChildNodes()) await fetch('/_ready');
      } catch { fail(); }
    }, 50);
  });
})();
</script>"""


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON key")
    return result


def read_bundle(source):
    raw = source.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        raise ValueError("oversized build")
    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    if (
        not isinstance(doc, dict)
        or doc.get("ok") is not True
        or doc.get("entry") != "index.html"
    ):
        raise ValueError("expected a successful build")
    toolchain = doc.get("toolchain")
    if not isinstance(toolchain, str) or not re.fullmatch("[0-9a-f]{16}", toolchain):
        raise ValueError("invalid toolchain")
    files = doc.get("files")
    if not isinstance(files, list) or not 3 <= len(files) <= 256:
        raise ValueError("invalid file count")
    contents = {}
    size = 0
    for item in files:
        if not isinstance(item, dict) or not isinstance(item.get("content"), str):
            raise TypeError("invalid file")
        name = item.get("path")
        if (
            not isinstance(name, str)
            or len(name.encode()) > 512
            or name in contents
            or (name not in REQUIRED and not name.startswith("assets/"))
            or any(part in ("", ".", "..") for part in name.split("/"))
            or any(c in "\\?#%" or ord(c) < 32 or ord(c) == 127 for c in name)
        ):
            raise ValueError("invalid or duplicate path")
        data = item["content"].encode()
        if "encoding" in item:
            if name in REQUIRED or item["encoding"] != "base64":
                raise ValueError("invalid encoding")
            decoded = base64.b64decode(data, validate=True)
            if base64.b64encode(decoded) != data:
                raise ValueError("noncanonical base64")
            data = decoded
        size += len(data)
        if size > MAX_BYTES:
            raise ValueError("oversized files")
        contents[name] = data
    if not REQUIRED.issubset(contents) or not contents["index.js"].strip():
        raise ValueError("incomplete build")
    page = contents["index.html"]
    if b"<head>" not in page:
        raise ValueError("missing document head")
    contents["index.html"] = page.replace(b"<head>", b"<head>" + OBSERVER, 1)
    return contents


class Handler(BaseHTTPRequestHandler):
    # Bound idle speculative connections from the browser on this single-use server.
    timeout = 1

    def log_message(self, *args):
        pass

    def do_GET(self):
        name = unquote(self.path.partition("?")[0][1:])
        if name == "":
            data, mime = FRAME, "text/html"
        elif name in ("_ready", "_failed"):
            self.server.signals.add(name)
            data, mime = b"", "text/plain"
        elif name in self.server.files:
            self.server.served.add(name)
            data = self.server.files[name]
            mime = mimetypes.guess_type(name)[0] or "application/octet-stream"
        else:
            self.server.signals.add("_failed")
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(data)


def render(files, browser):
    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        server.files = files
        server.signals = set()
        server.served = set()
        thread = Thread(target=server.serve_forever, args=(0.05,), daemon=True)
        thread.start()
        try:
            subprocess.run(
                [*browser, f"http://127.0.0.1:{server.server_port}/"], check=True
            )
        finally:
            server.shutdown()
            thread.join()
        if server.signals != {"_ready"} or not REQUIRED.issubset(server.served):
            raise ValueError("incomplete render")


if __name__ == "__main__":
    with open("/tmp/source", "rb") as source:
        render(read_bundle(source), sys.argv[1:])
