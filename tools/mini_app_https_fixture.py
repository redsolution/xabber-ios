#!/usr/bin/env python3
"""Local HTTPS receiver for the mini-app simulator tests.

Supply a disposable certificate trusted by the test simulator and the built
xabber-apps-sdk JavaScript. This server accepts synthetic test data only.
Example: python3 tools/mini_app_https_fixture.py --certificate cert.pem \
    --key key.pem --sdk /path/to/xabber-apps-sdk/dist/xabber-app.js
"""

import argparse
import http.server
import ssl
from pathlib import Path
from urllib.parse import urlsplit


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--certificate", required=True)
    parser.add_argument("--key", required=True)
    parser.add_argument("--sdk", required=True, type=Path)
    args = parser.parse_args()
    sdk = args.sdk.read_bytes()
    counts = {"start": 0, "leak": 0}

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def reply(self, status, body=b"", content_type="text/plain", location=None):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            if location:
                self.send_header("Location", location)
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            path = urlsplit(self.path).path
            if path == "/health":
                self.reply(200, b"ok")
            elif path == "/reset":
                counts.update(start=0, leak=0)
                self.reply(200, b"ok")
            elif path == "/sdk":
                self.reply(200, sdk, "text/javascript")
            elif path == "/app":
                self.reply(200, b'<html><body><div id="status">Loading</div>'
                           b'<label for="fixture-input">Fixture value</label>'
                           b'<input id="fixture-input" aria-label="Fixture value" '
                           b'onkeydown="if(event.key===\'Enter\')this.blur()">'
                           b'<script src="/sdk"></script>'
                           b'<script>window.XabberApp.ready().then(function(){'
                           b'document.getElementById("status").innerText="SDK ready"})</script></body></html>',
                           "text/html; charset=utf-8")
            elif path == "/result":
                self.reply(200, f"{counts['start']},{counts['leak']}".encode())
            else:
                self.reply(404)

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(length)
            path = urlsplit(self.path).path
            if path == "/postok":
                counts["start"] += 1
                if body != b"marker=fixture-only":
                    self.reply(400)
                    return
                self.reply(200, b"<html><body>POST OK</body></html>", "text/html")
            elif path.startswith("/start"):
                counts["start"] += 1
                host = "localhost" if "cross" in path else "127.0.0.1"
                status = 308 if "308" in path else 307
                self.reply(status, location=f"https://{host}:18443/leak")
            else:
                counts["leak"] += 1
                self.reply(200)

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 18443), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(args.certificate, args.key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
