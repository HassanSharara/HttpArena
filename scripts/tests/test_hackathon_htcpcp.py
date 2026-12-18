"""scripts/hackathon/htcpcp.py: the answers, gcannon's templates, and the checks an entry must pass."""

import io
import re
import socket
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "hackathon"))

import htcpcp as h  # noqa: E402


class Pot:
    """An HTCPCP server on a free port, keep-alive, answering with htcpcp.answer();
    broken(target, body, additions) may change an answer."""

    def __init__(self, broken=None):
        self.broken = broken
        self.srv = socket.socket()
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("127.0.0.1", 0))
        self.srv.listen(16)
        self.port = self.srv.getsockname()[1]
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self):
        while True:
            try:
                conn, _ = self.srv.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(conn,), daemon=True).start()

    def _serve(self, conn):
        buf = b""
        with conn:
            while True:
                while b"\r\n\r\n" not in buf:
                    chunk = conn.recv(65536)
                    if not chunk:
                        return
                    buf += chunk
                head, buf = buf.split(b"\r\n\r\n", 1)
                lines = head.decode("latin-1").split("\r\n")
                _, target, _ = lines[0].split(" ")
                hdr = {k.strip().lower(): v.strip() for k, _, v in (l.partition(":") for l in lines[1:])}
                n = int(hdr.get("content-length", "0"))
                while len(buf) < n:
                    buf += conn.recv(65536)
                body, buf = buf[:n].decode(), buf[n:]
                status, safe, text = h.answer(target, body, hdr.get("accept-additions"))
                if self.broken:
                    status, safe, text = self.broken(status, safe, text)
                out = "HTTP/1.1 %d X\r\nContent-Type: text/plain\r\n" % status
                if safe:
                    out += "Safe: %s\r\n" % safe
                out += "Content-Length: %d\r\n\r\n%s" % (len(text.encode()), text)
                conn.sendall(out.encode())

    def close(self):
        self.srv.close()


class AnswerTests(unittest.TestCase):
    def test_the_pages_example(self):
        self.assertEqual(h.answer("/pot-3", "start", "Skim;q=0.5, Whisky, Vanilla;q=0.8"),
                         (200, "no", "Whisky, Vanilla, Skim"))

    def test_the_rules(self):
        self.assertEqual(h.answer("/pot-0", "start", "Ketchup"), (418, None, "short and stout"))
        self.assertEqual(h.answer("/pot-1", "start", "Sugar"), (406, None, ", ".join(h.MENU)))
        self.assertEqual(h.answer("/pot-1", "start", None), (200, "if-user-awake", "black"))
        self.assertEqual(h.answer("/pot-1", "stop", "Rum"), (200, "no", "stopped"))
        self.assertEqual(h.answer("/pot-1", "start", "Whisky;q=0, Cream ; q=0.3 ,Almond"),
                         (200, "if-user-awake", "Almond, Cream"))
        self.assertEqual(h.answer("%4Baffee://localhost:8080/pot-2", "start", "Rum;q=0.5, Cream;q=0.5"),
                         (200, "no", "Rum, Cream"))

    def test_the_guide_and_the_script_agree(self):
        # the guide (site/data/hackathon-guide.md) writes out the 23 schemes, a line each, and the
        # menu, the body of every 406, as text blocks
        md = (ROOT / "site" / "data" / "hackathon-guide.md").read_text(encoding="utf-8")
        blocks = [b.split("\n") for b in re.findall(r"```text\n(.*?)\n```", md, re.S)]
        self.assertIn(h.SCHEMES, blocks)
        self.assertIn([", ".join(h.MENU)], blocks)


class TemplateTests(unittest.TestCase):
    def test_a_quarter_answer_4xx_and_every_one_is_a_request(self):
        with tempfile.TemporaryDirectory() as d:
            share = h.write_requests(d, 2026, 256)
            files = sorted(Path(d).glob("*.raw"))
            self.assertEqual(share, 0.25)
            self.assertEqual(len(files), 256)
            for f in files:
                raw = f.read_bytes().decode()
                head, body = raw.split("\r\n\r\n", 1)
                method, target, version = head.split("\r\n")[0].split(" ")
                self.assertIn(method, ("BREW", "POST"))
                self.assertEqual(version, "HTTP/1.1")
                self.assertIn(body, ("start", "stop"))
                self.assertIn("Content-Length: %d\r\n" % len(body), head + "\r\n")
            # the same seed writes the same templates
            first = [f.read_bytes() for f in files]
            h.write_requests(d, 2026, 256)
            self.assertEqual(first, [f.read_bytes() for f in sorted(Path(d).glob("*.raw"))])

    def test_a_template_answers_as_its_kind(self):
        import random
        rnd = random.Random(7)
        for kind, status in (("teapot", 418), ("off-menu", 406), ("coffee", 200)):
            for _ in range(50):
                raw = h.template(rnd, kind).decode()
                head, body = raw.split("\r\n\r\n", 1)
                target = head.split(" ")[1].replace("{RAND:1:9}", "5")
                adds = next((l.split(": ", 1)[1] for l in head.split("\r\n") if l.startswith("Accept-Additions")), None)
                if adds:
                    adds = adds.replace("{RAND:0:9}", "3")
                self.assertEqual(h.answer(target, body, adds)[0], status, raw)


class ValidateTests(unittest.TestCase):
    def check(self, broken=None):
        pot = Pot(broken)
        try:
            with redirect_stdout(io.StringIO()) as out:
                ok = h.validate(pot.port, quick=False, seed=1)
            return ok, out.getvalue()
        finally:
            pot.close()

    def test_a_pot_by_the_rules_passes(self):
        ok, out = self.check()
        self.assertTrue(ok, out)

    def test_a_pot_that_ignores_q_fails(self):
        def unsorted(status, safe, text):
            return status, safe, ", ".join(sorted(text.split(", "))) if status == 200 else text
        ok, out = self.check(unsorted)
        self.assertFalse(ok)
        self.assertIn("[FAIL] BREW: additions by q", out)

    def test_a_pot_that_is_never_a_teapot_fails(self):
        ok, out = self.check(lambda s, safe, t: (200, "if-user-awake", "black") if s == 418 else (s, safe, t))
        self.assertFalse(ok)
        self.assertIn("[FAIL] 418: pot-0 is a teapot", out)


if __name__ == "__main__":
    unittest.main()
