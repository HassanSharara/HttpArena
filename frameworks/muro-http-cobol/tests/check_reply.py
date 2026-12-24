#!/usr/bin/env python3
"""Call the emitted REPLY program and compare it to the hackathon oracle."""

import importlib.util
import os
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DRV = ROOT / "build" / "reply-drv"


def oracle_path():
    env = os.environ.get("HTCPCP_ORACLE")
    if env:
        return Path(env)
    candidates = [
        Path("/tmp/httparena-scratch/htcpcp.py"),
        ROOT.parent / "httparena-local" / "HttpArena" / "scripts" / "hackathon" / "htcpcp.py",
    ]
    for path in candidates:
        if path.is_file():
            return path
    sys.exit("set HTCPCP_ORACLE to scripts/hackathon/htcpcp.py")


def load_oracle():
    spec = importlib.util.spec_from_file_location("htcpcp", oracle_path())
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def parse_response(raw):
    head, _, body = raw.partition(b"\r\n\r\n")
    lines = head.split(b"\r\n")
    parts = lines[0].decode("latin-1").split(" ", 2)
    if len(parts) < 2 or not parts[0].startswith("HTTP/1.") or not parts[1].isdigit():
        raise ValueError("not a status line: %r" % lines[0])
    headers = {}
    for line in lines[1:]:
        k, _, v = line.decode("latin-1").partition(":")
        headers[k.strip().lower()] = v.strip()
    if "content-length" in headers:
        n = int(headers["content-length"])
        if len(body) != n:
            raise ValueError("content-length %d but body is %d" % (n, len(body)))
    return int(parts[1]), headers, body.decode("utf-8", "replace")


def main():
    ht = load_oracle()
    checks = ht.fixed_checks(False) + ht.random_checks(400, 20261220)
    proc = subprocess.Popen(
        [str(DRV)], stdin=subprocess.PIPE, stdout=subprocess.PIPE
    )
    failed = 0
    try:
        for name, raw, want in checks:
            proc.stdin.write(struct.pack(">I", len(raw)) + raw)
            proc.stdin.flush()
            nbuf = proc.stdout.read(4)
            if len(nbuf) < 4:
                raise RuntimeError("%s: driver closed stdout" % name)
            n = struct.unpack(">I", nbuf)[0]
            resp = proc.stdout.read(n)
            if len(resp) != n:
                raise RuntimeError("%s: short response" % name)
            try:
                got = parse_response(resp)
            except Exception as exc:
                why = "malformed: %s; bytes %r" % (exc, resp[:200])
            else:
                why = ht.verdict(got, want)
            if why:
                failed += 1
                print("[FAIL] %s: %s" % (name, why))
                print("       request: %r" % raw)
                print("       response: %r" % resp[:400])
                if failed >= 12:
                    break
            elif not name.startswith("random"):
                print("[PASS] %s" % name)
        proc.stdin.write(struct.pack(">I", 0))
        proc.stdin.close()
        proc.wait(timeout=10)
    finally:
        if proc.poll() is None:
            proc.kill()
    print("reply: %d of %d checks passed" % (len(checks) - failed, len(checks)))
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
