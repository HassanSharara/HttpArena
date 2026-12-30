#!/usr/bin/env python3
"""Varied RFC 2324 HTCPCP traffic generator for compiler PGO training.

Exercises diverse Host values, header orders, extra headers, header-name
casing, all 23 coffee URI schemes with varied authorities, single- and
multi-digit pot numbers, varied addition counts and weight formats, pipelined
requests, HTTP/1.0, and error responses.
"""
import os
import random
import signal
import socket
import subprocess
import sys
import time

MENU = [
    "Cream", "Half-and-half", "Whole-milk", "Part-Skim", "Skim",
    "Non-Dairy", "Vanilla", "Almond", "Raspberry", "Chocolate",
    "Whisky", "Rum", "Kahlua", "Aquavit",
]
OFF_MENU = ["Sugar", "Honey", "Cinnamon", "Oat-milk", "Ketchup", "Maple"]
SCHEMES = [
    "koffie", "q%C3%A6hv%C3%A6", "%D9%82%D9%87%D9%88%D8%A9", "akeita",
    "koffee", "kahva", "kafe", "caf%C3%E8", "%E5%92%96%E5%95%A1", "kava",
    "k%C3%A1va", "kaffe", "coffee", "kafo", "kohv", "kahvi", "%4Baffee",
    "%CE%BA%CE%B1%CF%86%CE%AD", "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80",
    "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC", "%EC%BB%A4%ED%94%BC",
    "%D0%BA%D0%BE%D1%84%D0%B5", "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F",
]
HOSTS = [
    "localhost:8080",
    "127.0.0.1:8080",
    "coffee.example.com",
    "pot-service.internal:9090",
    "cafe.test",
    "a.b",
    "very-long-coffee-pot-hostname.example.org:8080",
    "[::1]:8080",
]
EXTRA_HEADERS = [
    ("User-Agent", "htcpcp-client/1.0"),
    ("Accept", "text/plain, */*;q=0.1"),
    ("Cache-Control", "no-cache"),
    ("X-Request-Id", "req-0042"),
    ("Accept-Language", "en-US"),
    ("Connection", "keep-alive"),
]
CTYPES = ["message/coffeepot", "application/coffee-pot-command"]
POTS = ["0", "00", "1", "2", "3", "7", "9", "10", "42", "123", "9999"]


def format_weight(rng):
    choice = rng.randrange(8)
    if choice == 0:
        return None
    if choice in (1, 2, 3):
        return f"0.{rng.randint(0, 9)}"
    if choice == 4:
        return f"0.{rng.randint(0, 99):02d}"
    if choice == 5:
        return "1"
    if choice == 6:
        return "0"
    return f"0.{rng.randint(0, 999):03d}"


def build_additions(rng, off_menu):
    count = rng.randint(0, 6)
    names = rng.sample(MENU, min(count, len(MENU)))
    if off_menu:
        names.insert(rng.randint(0, len(names)), rng.choice(OFF_MENU))
    items = []
    for name in names:
        w = format_weight(rng)
        if w is None:
            items.append(name)
        else:
            sep = rng.choice([";q=", "; q=", " ;q=", " ; q="])
            items.append(name + sep + w)
    return rng.choice([", ", ",", " , "]).join(items)


def build_requests():
    rng = random.Random(202612)
    reqs = []
    for i in range(192):
        method = "POST" if (i % 3 == 0) else "BREW"
        is_teapot = (i % 8 == 0)
        is_off_menu = (i % 8 == 1)
        pot = rng.choice(["0", "00"]) if is_teapot else rng.choice(POTS[2:])
        host = HOSTS[i % len(HOSTS)]
        if i % 3 == 0:
            scheme = SCHEMES[i % len(SCHEMES)]
            uri_host = HOSTS[(i + 2) % len(HOSTS)]
            target = f"{scheme}://{uri_host}/pot-{pot}"
        else:
            target = f"/pot-{pot}"
        ct = CTYPES[i % 2]
        body = b"stop" if (i % 6 == 0) else b"start"

        # Vary header names (canonical vs occasional lowercase/mixed case)
        h_host = "host" if (i % 19 == 0) else "Host"
        h_ct = "content-type" if (i % 17 == 0) else "Content-Type"
        h_cl = "content-length" if (i % 23 == 0) else "Content-Length"
        h_aa = "accept-additions" if (i % 13 == 0) else "Accept-Additions"

        headers = [
            f"{h_host}: {host}",
            f"{h_ct}: {ct}",
            f"{h_cl}: {len(body)}",
        ]
        if is_off_menu or (i % 5 != 0):
            aa = build_additions(rng, is_off_menu)
            if aa or (i % 7 == 0):
                headers.append(f"{h_aa}: {aa}")
        # Add 0..2 varied extra headers on half the requests
        if i % 2 == 0:
            for k, v in rng.sample(EXTRA_HEADERS, rng.randint(1, 2)):
                headers.append(f"{k}: {v}")
        # Shuffle header order on every request
        rng.shuffle(headers)

        raw = (
            f"{method} {target} HTTP/1.1\r\n"
            + "\r\n".join(headers)
            + "\r\n\r\n"
        ).encode() + body
        reqs.append(raw)
    return reqs


def recv_resp(s, buf=b""):
    while b"\r\n\r\n" not in buf:
        c = s.recv(65536)
        if not c:
            return buf, b""
        buf += c
    head, rest = buf.split(b"\r\n\r\n", 1)
    cl = 0
    for ln in head.split(b"\r\n")[1:]:
        if ln.lower().startswith(b"content-length:"):
            cl = int(ln.split(b":", 1)[1].strip())
    while len(rest) < cl:
        c = s.recv(65536)
        if not c:
            break
        rest += c
    return head + b"\r\n\r\n" + rest[:cl], rest[cl:]


def main():
    cmd = sys.argv[1:]
    if not cmd:
        sys.exit("usage: pgo_train.py <server cmd...>")
    env = os.environ.copy()
    env["WORKERS"] = "1"
    proc = subprocess.Popen(
        cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    try:
        for _ in range(100):
            try:
                s = socket.create_connection(("127.0.0.1", 8080), 0.2)
                s.close()
                break
            except OSError:
                time.sleep(0.05)
        reqs = build_requests()
        conn_lens = [5, 11, 17, 23, 31, 40]
        idx = 0
        # Send ~4800 varied keep-alive requests across varied connection lengths
        for round_i in range(220):
            n_req = conn_lens[round_i % len(conn_lens)]
            s = socket.create_connection(("127.0.0.1", 8080), 5.0)
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            carry = b""
            for _ in range(n_req):
                s.sendall(reqs[idx % len(reqs)])
                _, carry = recv_resp(s, carry)
                idx += 1
            s.close()
        # Exercise pipelined requests
        s = socket.create_connection(("127.0.0.1", 8080), 5.0)
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        pipe_batch = b"".join(reqs[:8])
        s.sendall(pipe_batch)
        carry = b""
        for _ in range(8):
            _, carry = recv_resp(s, carry)
        s.close()
        # Exercise non-BREW/POST methods, HTTP/1.0, multiple Accept-Additions, bad requests
        for raw in (
            b"GET /pot-1 HTTP/1.1\r\nHost: example.com\r\n\r\n",
            b"WHEN /pot-1 HTTP/1.1\r\nContent-Type: message/coffeepot\r\nHost: cafe.test\r\nContent-Length: 4\r\n\r\nstop",
            b"BREW /pot-1 HTTP/1.0\r\nContent-Type: message/coffeepot\r\nContent-Length: 5\r\n\r\nstart",
            b"BREW /pot-2 HTTP/1.1\r\nAccept-Additions: Cream;q=0.4\r\nHost: other.host\r\nAccept-Additions: Whisky;q=0.8\r\nContent-Type: message/coffeepot\r\nContent-Length: 5\r\n\r\nstart",
            b"BREW /not-a-pot HTTP/1.1\r\nHost: example.com\r\nContent-Type: message/coffeepot\r\nContent-Length: 5\r\n\r\nstart",
        ):
            s = socket.create_connection(("127.0.0.1", 8080), 5.0)
            s.sendall(raw)
            recv_resp(s)
            s.close()
    finally:
        for attempt in range(5):
            if proc.poll() is not None:
                break
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except OSError:
                break
            if attempt >= 1:
                try:
                    w = socket.create_connection(("127.0.0.1", 8080), 0.1)
                    w.close()
                except OSError:
                    pass
            try:
                proc.wait(timeout=1.0)
                break
            except subprocess.TimeoutExpired:
                pass
        if proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass
            proc.wait(timeout=5)
        for _ in range(40):
            try:
                s = socket.create_connection(("127.0.0.1", 8080), 0.05)
                s.close()
                time.sleep(0.05)
            except OSError:
                break


if __name__ == "__main__":
    main()
