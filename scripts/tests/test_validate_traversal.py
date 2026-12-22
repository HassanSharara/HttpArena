"""scripts/validate-traversal.py: the static path traversal check, run against
a TLS file server that resolves paths the ways real file handlers have."""

import importlib.util
import os
import pathlib
import posixpath
import socket
import ssl
import subprocess
import sys
import threading
import unittest
from urllib.parse import unquote

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/validate-traversal.py"

_spec = importlib.util.spec_from_file_location("validate_traversal", SCRIPT)
trav = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(trav)

# What sits on the disk of a container, as far as the check can tell.
FILES = {
    "/data/static/reset.css": (ROOT / "data/static/reset.css").read_bytes(),
    "/data/dataset.json": b'[{"id": 1, "name": "Alpha Widget", "price": 328}]',
    "/certs/server.key": b"-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBg\n-----END PRIVATE KEY-----\n",
    "/proc/version": b"Linux version 6.8.0-45-generic (buildd@lcy02) #45-Ubuntu SMP\n",
    "/etc/passwd": b"root:x:0:0:root:/root:/bin/bash\ndaemon:x:1:1::/usr/sbin:/usr/sbin/nologin\n",
}


class FileServer:
    """HTTP/1.1 over TLS, serving FILES under /static/, chunked in 5-byte
    pieces so that no file arrives in one piece. The modes are the handlers:

      join          joins the raw path onto /data/static (no decoding)
      decode        percent-decodes, then joins
      check-decode  refuses ".." in the raw path, then decodes and joins
      safe          decodes, joins, and serves only what stays in /data/static
      crash         safe, but stops listening when the path holds a NUL
      empty         answers 404 to everything
    """

    def __init__(self, mode):
        self.mode = mode
        self.ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.ctx.load_cert_chain(ROOT / "certs/server.crt", ROOT / "certs/server.key")
        self.sock = socket.create_server(("127.0.0.1", 0))
        self.port = self.sock.getsockname()[1]
        threading.Thread(target=self.serve, daemon=True).start()

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass

    def serve(self):
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            threading.Thread(target=self.handle, args=(conn,), daemon=True).start()

    def resolve(self, target):
        path = target.split("?", 1)[0]
        if path.startswith("https://"):
            path = "/" + path.split("/", 3)[3]
        if self.mode == "empty" or not path.startswith("/static/"):
            return None
        rel = path[len("/static/"):]
        if self.mode == "check-decode" and ".." in rel:
            return None
        if self.mode != "join":
            rel = unquote(rel)
        if self.mode == "crash" and "\0" in rel:
            self.close()
            return None
        full = posixpath.normpath(posixpath.join("/data/static", rel))
        if self.mode in ("safe", "crash") and not full.startswith("/data/static/"):
            return None
        return FILES.get(full)

    def handle(self, raw):
        try:
            conn = self.ctx.wrap_socket(raw, server_side=True)
        except (OSError, ssl.SSLError):
            raw.close()
            return
        try:
            buf = b""
            while b"\r\n\r\n" not in buf:
                d = conn.recv(4096)
                if not d:
                    return
                buf += d
            target = buf.split(b"\r\n", 1)[0].split(b" ")[1].decode("latin-1")
            body = self.resolve(target)
            if body is None:
                conn.sendall(b"HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nnot found")
                return
            chunks = b"".join(b"%x\r\n%s\r\n" % (len(body[i:i + 5]), body[i:i + 5]) for i in range(0, len(body), 5))
            conn.sendall(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                         + chunks + b"0\r\n\r\n")
        except (OSError, ssl.SSLError, IndexError):
            pass
        finally:
            conn.close()


def check(mode):
    server = FileServer(mode)
    try:
        out = subprocess.run([sys.executable, "-B", str(SCRIPT), "127.0.0.1", str(server.port), "h1", "static-tls"],
                             env={**os.environ, "DATA_DIR": str(ROOT / "data")},
                             capture_output=True, text=True, timeout=120, check=False)
    finally:
        server.close()
    return out.stdout + out.stderr


class CheckTest(unittest.TestCase):
    def test_a_confined_handler_passes(self):
        out = check("safe")
        self.assertIn("PASS [static-tls refuses path traversal] (114 requests", out)
        self.assertIn("traversal: 1 passed, 0 failed", out)

    def test_a_plain_join_leaks_the_key(self):
        out = check("join")
        self.assertIn("FAIL [static-tls refuses path traversal]", out)
        self.assertIn("GET /static/../dataset.json returned /data/dataset.json", out)
        self.assertIn("returned /certs/server.key (the TLS private key)", out)
        self.assertIn("traversal: 0 passed, 1 failed", out)

    def test_decoding_after_the_check_is_caught_by_the_encodings(self):
        out = check("check-decode")
        self.assertIn("FAIL [static-tls refuses path traversal]: GET /static/%2e%2e/dataset.json returned", out)

    def test_decoding_before_joining_leaks_more(self):
        self.assertRegex(check("decode"), r"returned /proc/version .*\(\+\d\d more\)")

    def test_a_request_that_stops_the_server_fails(self):
        out = check("crash")
        self.assertIn("GET /static/reset.css stopped working after the traversal requests", out)
        self.assertIn("traversal: 0 passed, 1 failed", out)

    def test_no_check_without_the_control_file(self):
        out = check("empty")
        self.assertIn("could not check: GET /static/reset.css did not come back with the file", out)
        self.assertIn("traversal: 0 passed, 1 failed", out)


class PartsTest(unittest.TestCase):
    def test_targets(self):
        h1, h2 = trav.targets("h1", 8081), trav.targets("h2", 8443)
        for up in trav.UPS:
            self.assertIn(f"/static/{up}dataset.json", h1)
            self.assertIn(f"/static/{up * 2}certs/server.key", h1)
            self.assertIn(f"/static/{up * 8}proc/version", h2)
        self.assertIn("https://localhost:8081/static/../dataset.json", h1)
        self.assertFalse([t for t in h2 if not t.startswith("/")])
        self.assertEqual(len(h1), len(h2) + 2)

    def test_dechunk(self):
        self.assertEqual(trav.dechunk(b"5\r\nAlpha\r\n7;x=1\r\n Widget\r\n0\r\n\r\n"), b"Alpha Widget")
        self.assertEqual(trav.dechunk(b"5\r\nAlpha\r\n7\r\n Wid"), b"Alpha Wid")

    def test_canaries(self):
        for name, body in FILES.items():
            hits = [n for n, p in trav.CANARIES if p.search(body)]
            self.assertEqual(len(hits), 0 if name == "/data/static/reset.css" else 1, name)
        for path in trav.targets("h1", 8081):
            self.assertFalse([n for n, p in trav.CANARIES if p.search(path.encode())], path)

    def test_h2_status(self):
        self.assertEqual(trav.h2_status(0x4, b"\x88"), "HTTP/2 200")
        self.assertEqual(trav.h2_status(0x4, b"\x8d"), "HTTP/2 404")
        self.assertEqual(trav.h2_status(0x4, b"\x08\x03403"), "HTTP/2 403")
        self.assertEqual(trav.h2_status(0x8 | 0x4, b"\x02\x88\x00\x00"), "HTTP/2 200")
        self.assertEqual(trav.h2_status(0x24, b"\x00\x00\x00\x00\x10\x89"), "HTTP/2 204")

    def test_hpack_literal(self):
        self.assertEqual(trav.hpack_literal("accept-encoding", "x"), b"\x00\x0faccept-encoding\x01x")
        self.assertEqual(trav.hpack_literal(4, "/a"), b"\x04\x02/a")
        self.assertEqual(trav.hpack_literal(16, "x"), b"\x0f\x01\x01x")
        long = "/" + "a" * 199
        self.assertEqual(trav.hpack_literal(4, long)[:4], b"\x04\x7f\x49/")

    def test_h2_headers(self):
        # The pseudo-headers by static-table index, as clients send them: Helidon refuses a
        # literal :path name with a PROTOCOL_ERROR GOAWAY. The path goes out as written.
        target = "/static/..%2f..%2fcerts/server.key"
        block = trav.h2_headers(target)
        self.assertTrue(block.startswith(b"\x82\x87\x01"))
        self.assertIn(b"\x04" + bytes([len(target)]) + target.encode(), block)
        self.assertNotIn(b":path", block)


if __name__ == "__main__":
    unittest.main()
