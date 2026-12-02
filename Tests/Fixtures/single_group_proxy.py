from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import json
import select
import socket
import sys
import threading

root = Path(sys.argv[1])
events = []
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path in ("/nodes", "/nodes-redirect"):
            if self.headers.get("Authorization") != "Bearer fixture":
                self.send_error(401)
                return
            if self.path == "/nodes-redirect":
                self.send_response(302)
                self.send_header("Location", "/nodes")
                self.end_headers()
                return
            data = (root / "nodes.yaml").read_bytes()
        elif self.path == "/events":
            with lock:
                data = json.dumps(events).encode()
                events.clear()
        else:
            data = b"origin"
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_CONNECT(self):
        if self.path == "single-group.fixture:80":
            port = origin.server_port
        elif self.path == f"127.0.0.1:{landing.server_port}":
            port = landing.server_port
        else:
            self.send_error(403)
            return
        with lock:
            events.append(self.server.role)
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=5) as destination:
                self.send_response(200)
                self.end_headers()
                self.wfile.flush()
                while True:
                    ready, _, _ = select.select([self.connection, destination], [], [], 5)
                    if not ready:
                        return
                    for peer in ready:
                        data = peer.recv(65536)
                        if not data:
                            return
                        (destination if peer is self.connection else self.connection).sendall(data)
        except OSError:
            pass


def serve(role):
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.role = role
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


origin = serve("origin")
landing = serve("landing")
upstream = serve("upstream")
with socket.socket() as controller, socket.socket() as proxy:
    controller.bind(("127.0.0.1", 0))
    proxy.bind(("127.0.0.1", 0))
    info = {server.role: server.server_port for server in (origin, upstream, landing)}
    info.update(controller=controller.getsockname()[1], proxy=proxy.getsockname()[1])
    (root / "ports.tmp").write_text(json.dumps(info))
(root / "ports.tmp").rename(root / "ports")
threading.Event().wait()
