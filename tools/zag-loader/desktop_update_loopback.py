"""Read-only loopback-only Sparkle harness server."""
import http.server
import os
import shutil
import socket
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
        mode = "normal"
        if self.server.control is not None:
            mode = self.server.control.read_text().strip()
            if mode not in ("normal", "bad-feed", "bad-archive", "interrupted"):
                self.send_error(503)
                return
            with self.server.events.open("a") as log:
                log.write(f"{mode} {name}\n")
        self.send_response(200)
        self.send_header("Content-Type", "application/xml" if name.endswith(".xml") else "application/zip")
        self.send_header("Content-Length", str(path.stat().st_size))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            with path.open("rb") as stream:
                if mode == "bad-feed" and name == "appcast.xml":
                    data = stream.read()
                    needle = b"<title>Build 9</title>"
                    assert needle in data
                    self.wfile.write(data.replace(needle, b"<title>Build X</title>", 1))
                elif mode == "bad-archive" and name.endswith(".zip"):
                    first = stream.read(1)
                    self.wfile.write(bytes([first[0] ^ 1]))
                    shutil.copyfileobj(stream, self.wfile)
                elif mode == "interrupted" and name.endswith(".zip"):
                    self.wfile.write(stream.read(min(65536, path.stat().st_size // 2)))
                    self.wfile.flush()
                    self.close_connection = True
                    self.connection.shutdown(socket.SHUT_WR)
                else:
                    shutil.copyfileobj(stream, self.wfile)
        except (BrokenPipeError, ConnectionResetError):
            pass

if __name__ == "__main__":
    folder = Path(sys.argv[1]).resolve()
    port_file = Path(sys.argv[2])
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.folder = folder
        server.control = Path(sys.argv[3]) if len(sys.argv) == 5 else None
        server.events = Path(sys.argv[4]) if len(sys.argv) == 5 else None
        with port_file.open("x") as stream:
            stream.write(str(server.server_port))
        server.serve_forever()
