import http.server, sys, time
from pathlib import Path
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args): pass
    def do_GET(self):
        p = self.path
        if p == "/target":
            Path(sys.argv[2]).write_text("redirect followed")
        if self.headers.get("Range") != "bytes=0-1" or self.headers.get("Accept-Encoding") != "identity":
            self.send_error(400); return
        if p == "/cancel":
            time.sleep(2)
        status = 200 if p == "/full" else 302 if p == "/redirect" else 400 if p == "/error" else 206
        body = b"ab" if p != "/short" else b"a"
        if p == "/long": body = b"abc"
        if p == "/full": body = b"x" * 1048576
        self.send_response(status)
        self.send_header("Content-Type", "text/html" if p == "/html" else "audio/flac")
        if p != "/missing": self.send_header("Content-Range", "bytes 1-2/10" if p == "/wrong" else "bytes 0-1/10")
        if p == "/encoded": self.send_header("Content-Encoding", "gzip")
        if p == "/redirect": self.send_header("Location", "/target")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        try: self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
