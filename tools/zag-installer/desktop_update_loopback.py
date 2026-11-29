"""Read-only loopback-only Sparkle harness server."""
import http.server
import os
from pathlib import Path
import sys

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = {"/appcast.xml": "appcast.xml", "/zLoader-update-test-9.zip": "zLoader-update-test-9.zip"}.get(self.path)
        if name is None:
            self.send_error(404)
            return
        path = self.server.folder / name
        if not path.is_file() or path.is_symlink():
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/xml" if name.endswith(".xml") else "application/zip")
        self.send_header("Content-Length", str(path.stat().st_size))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        with path.open("rb") as stream:
            import shutil
            shutil.copyfileobj(stream, self.wfile)

if __name__ == "__main__":
    folder = Path(sys.argv[1]).resolve()
    port_file = Path(sys.argv[2])
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.folder = folder
        with port_file.open("x") as stream:
            stream.write(str(server.server_port))
        server.serve_forever()
