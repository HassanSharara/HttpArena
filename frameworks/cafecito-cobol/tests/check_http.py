#!/usr/bin/env python3
"""General HTTP/1.1 and HTCPCP compliance checks against a running server.

Covers varied Host values and lengths, all 24 header-order permutations,
extra headers, header-name casing, OWS and bare LF, varied request-target
lengths and URI authorities, all 23 RFC 2324 schemes, multiple Accept-Additions
headers, varied addition counts and q weights, split and pipelined requests,
framing limits, and repeated identical requests.
"""
import argparse
import itertools
import socket
import sys
import time

MENU = [
    "Cream", "Half-and-half", "Whole-milk", "Part-Skim", "Skim",
    "Non-Dairy", "Vanilla", "Almond", "Raspberry", "Chocolate",
    "Whisky", "Rum", "Kahlua", "Aquavit",
]
MENU_STR = ", ".join(MENU)
SCHEMES = [
    "koffie", "q%C3%A6hv%C3%A6", "%D9%82%D9%87%D9%88%D8%A9", "akeita",
    "koffee", "kahva", "kafe", "caf%C3%E8", "%E5%92%96%E5%95%A1", "kava",
    "k%C3%A1va", "kaffe", "coffee", "kafo", "kohv", "kahvi", "%4Baffee",
    "%CE%BA%CE%B1%CF%86%CE%AD", "%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80",
    "%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC", "%EC%BB%A4%ED%94%BC",
    "%D0%BA%D0%BE%D1%84%D0%B5", "%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F",
]


def recv_resp(sock, buf=b"", timeout=5.0):
    sock.settimeout(timeout)
    while b"\r\n\r\n" not in buf:
        chunk = sock.recv(65536)
        if not chunk:
            return buf, b""
        buf += chunk
    head, rest = buf.split(b"\r\n\r\n", 1)
    cl = None
    for line in head.split(b"\r\n")[1:]:
        k, sep, v = line.partition(b":")
        if sep and k.strip().lower() == b"content-length":
            cl = int(v.strip())
            break
    if cl is not None:
        while len(rest) < cl:
            chunk = sock.recv(65536)
            if not chunk:
                break
            rest += chunk
        return head + b"\r\n\r\n" + rest[:cl], rest[cl:]
    return head + b"\r\n\r\n" + rest, b""


def parse_resp(raw):
    head, sep, body = raw.partition(b"\r\n\r\n")
    assert sep, f"missing header terminator in {raw!r}"
    lines = head.split(b"\r\n")
    parts = lines[0].decode("latin-1").split(" ", 2)
    status = int(parts[1])
    hdrs = {}
    for ln in lines[1:]:
        k, _, v = ln.decode("latin-1").partition(":")
        hdrs[k.strip().lower()] = v.strip()
    assert int(hdrs["content-length"]) == len(body), f"Content-Length mismatch: {hdrs} len={len(body)}"
    assert hdrs.get("content-type") == "text/plain", f"unexpected Content-Type: {hdrs}"
    return status, hdrs, body.decode("utf-8")


def send_one(port, raw):
    s = socket.create_connection(("127.0.0.1", port), 5.0)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    s.sendall(raw)
    resp, _ = recv_resp(s)
    s.close()
    return resp


def check(port, raw, want_status, want_safe, want_body, label):
    resp = send_one(port, raw)
    st, hdrs, body = parse_resp(resp)
    if st != want_status or hdrs.get("safe") != want_safe or body != want_body:
        raise AssertionError(
            f"FAIL [{label}]: got=({st}, {hdrs.get('safe')!r}, {body!r}) "
            f"want=({want_status}, {want_safe!r}, {want_body!r})"
        )


def run_checks(port):
    n = 0

    # 1. Varied Host values and lengths (including omitted Host)
    for host in (
        "localhost:8080",
        "127.0.0.1:8080",
        "a.b",
        "coffee.example.com",
        "pot-service.internal:9090",
        "very-long-coffee-hostname-test.subdomain.example.org:12345",
        "[::1]:8080",
        None,
    ):
        lines = ["BREW /pot-3 HTTP/1.1"]
        if host is not None:
            lines.append(f"Host: {host}")
        lines += [
            "Content-Type: message/coffeepot",
            "Accept-Additions: Skim;q=0.5, Whisky, Vanilla;q=0.8",
            "Content-Length: 5",
        ]
        check(port, ("\r\n".join(lines) + "\r\n\r\nstart").encode(),
              200, "no", "Whisky, Vanilla, Skim", f"host={host}")
        n += 1

    # 2. All 24 header-order permutations
    hdrs = [
        "Host: cafe.example.org:9000",
        "Content-Type: application/coffee-pot-command",
        "Accept-Additions: Cream;q=0.4, Almond;q=0.9, Rum;q=0.4",
        "Content-Length: 5",
    ]
    for idx, perm in enumerate(itertools.permutations(hdrs)):
        raw = ("POST /pot-7 HTTP/1.1\r\n" + "\r\n".join(perm) + "\r\n\r\nstart").encode()
        check(port, raw, 200, "no", "Almond, Cream, Rum", f"perm-{idx}")
        n += 1

    # 3. Extra headers (including A*, C*, H*, U*, X*, long headers)
    extra_req = (
        "BREW /pot-5 HTTP/1.1\r\n"
        "Accept: text/plain, */*;q=0.1\r\n"
        "Authorization: Bearer tok-1234567890\r\n"
        "Cache-Control: no-cache\r\n"
        "Cookie: session=abc; mode=dark\r\n"
        "Host: extra.example.com\r\n"
        "User-Agent: test-agent/2.0\r\n"
        "Content-Type: message/coffeepot\r\n"
        "X-Padding: " + ("x" * 300) + "\r\n"
        "Accept-Additions: Chocolate;q=0.6, Skim;q=0.9\r\n"
        "Content-Length: 5\r\n"
        "X-Trailing: ok\r\n\r\nstart"
    ).encode()
    check(port, extra_req, 200, "if-user-awake", "Skim, Chocolate", "extra-headers")
    n += 1

    # 4. Header-name casing, OWS, bare LF
    check(
        port,
        b"BREW /pot-4 HTTP/1.1\r\nhost: mixed.example\r\n"
        b"content-type:   message/coffeepot  \r\n"
        b"ACCEPT-ADDITIONS:\tVanilla ; q = 0.7 , Cream ; Q = 0.7 \r\n"
        b"Content-length: \t 5 \r\n\r\nstart",
        200, "if-user-awake", "Vanilla, Cream", "case-ows",
    )
    check(
        port,
        b"POST /pot-4 HTTP/1.1\nHost: bare-lf.test\n"
        b"Content-Type: application/coffee-pot-command\n"
        b"Accept-Additions: Kahlua;q=0.2, Almond;q=0.8\n"
        b"Content-Length: 5\n\nstart",
        200, "no", "Almond, Kahlua", "bare-lf",
    )
    n += 2

    # 5. Varied target lengths, multi-digit pots, all 23 coffee URI schemes with varied authorities
    for tgt, st, sf, bd in (
        ("/pot-0", 418, None, "short and stout"),
        ("/pot-00", 418, None, "short and stout"),
        ("/pot-10", 200, "if-user-awake", "Cream"),
        ("/pot-123456789", 200, "if-user-awake", "Cream"),
        ("coffee:///pot-7", 200, "if-user-awake", "Cream"),
        ("coffee://very-long-coffee-authority.example.org:9443/pot-9876", 200, "if-user-awake", "Cream"),
        ("/pot-", 400, None, "bad request"),
        ("/pot-1a", 400, None, "bad request"),
        ("http://localhost:8080/pot-1", 400, None, "bad request"),
    ):
        raw = (
            f"BREW {tgt} HTTP/1.1\r\nHost: any.host\r\n"
            f"Content-Type: message/coffeepot\r\nAccept-Additions: Cream\r\n"
            f"Content-Length: 5\r\n\r\nstart"
        ).encode()
        check(port, raw, st, sf, bd, f"tgt={tgt}")
        n += 1

    alt_auths = ["example.com", "10.0.0.1:8080", "my-pot.local:9090", "[::1]:8080", "a.b"]
    for i, sc in enumerate(SCHEMES):
        auth = alt_auths[i % len(alt_auths)]
        pot = "00" if (i % 5 == 0) else str(10 + i)
        raw = (
            f"BREW {sc}://{auth}/pot-{pot} HTTP/1.1\r\nHost: {auth}\r\n"
            f"Content-Type: message/coffeepot\r\nAccept-Additions: Rum;q=0.5, Skim;q=0.8\r\n"
            f"Content-Length: 5\r\n\r\nstart"
        ).encode()
        if pot == "00":
            check(port, raw, 418, None, "short and stout", f"scheme-418-{sc}")
        else:
            check(port, raw, 200, "no", "Skim, Rum", f"scheme-200-{sc}")
        n += 1

    # 6. Multiple Accept-Additions headers (2, 35, 36 mixed-case, 40), >4 additions, fine weights, prefix collisions
    check(
        port,
        b"BREW /pot-1 HTTP/1.1\r\nHost: x\r\nContent-Type: message/coffeepot\r\n"
        b"Accept-Additions: Cream;q=0.3, Skim;q=0.8\r\n"
        b"Accept-Additions: Vanilla;q=0.8, Rum;q=0.5\r\n"
        b"Content-Length: 5\r\n\r\nstart",
        200, "no", "Skim, Vanilla, Rum, Cream", "multi-aa-2",
    )
    aa_lines_35 = "".join(
        f"Accept-Additions: {MENU[i % 10]};q=0.{(i % 9) + 1}\r\n" for i in range(35)
    )
    items16 = [(MENU[i % 10], (i % 9) + 1) for i in range(16)]
    want16 = ", ".join(nm for nm, _ in sorted(items16, key=lambda x: -x[1]))
    check(
        port,
        (f"BREW /pot-1 HTTP/1.1\r\nHost: multi35.test\r\nContent-Type: message/coffeepot\r\n"
         f"{aa_lines_35}Content-Length: 5\r\n\r\nstart").encode(),
        200, "if-user-awake", want16, "multi-aa-35",
    )
    aa_lines_40_q0 = "".join(
        f"Accept-Additions: {MENU[i % 10]};q=0\r\n" for i in range(35)
    ) + (
        "Accept-Additions: Whisky;q=0.9\r\n"
        "Accept-Additions: Cream;q=0.4\r\n"
        "Accept-Additions: Vanilla;q=0.9\r\n"
        "Accept-Additions: Skim;q=0.2\r\n"
        "Accept-Additions: Almond;q=0.4\r\n"
    )
    check(
        port,
        (f"BREW /pot-1 HTTP/1.1\r\nHost: multi40.test\r\nContent-Type: message/coffeepot\r\n"
         f"{aa_lines_40_q0}Content-Length: 5\r\n\r\nstart").encode(),
        200, "no", "Whisky, Vanilla, Cream, Almond, Skim", "multi-aa-40-q0-then-pour",
    )
    aa_lines_40_bad = "".join(
        f"Accept-Additions: {MENU[i % 10]};q=0\r\n" for i in range(37)
    ) + "Accept-Additions: Sugar;q=0.5\r\n" + (
        "Accept-Additions: Cream;q=0.5\r\n"
        "Accept-Additions: Skim;q=0.5\r\n"
    )
    check(
        port,
        (f"BREW /pot-1 HTTP/1.1\r\nHost: multi40bad.test\r\nContent-Type: message/coffeepot\r\n"
         f"{aa_lines_40_bad}Content-Length: 5\r\n\r\nstart").encode(),
        406, None, MENU_STR, "multi-aa-40-bad-late",
    )
    aa_lines_36_ci = "".join(
        f"accept-additions: {MENU[i % 10]};q=0\r\n" for i in range(33)
    ) + (
        "accept-additions: Rum;q=0.6\r\n"
        "accept-additions: Cream;q=0.9\r\n"
        "accept-additions: Skim;q=0.6\r\n"
    )
    check(
        port,
        (f"BREW /pot-1 HTTP/1.1\r\nHost: multi36ci.test\r\nContent-Type: message/coffeepot\r\n"
         f"{aa_lines_36_ci}Content-Length: 5\r\n\r\nstart").encode(),
        200, "no", "Cream, Rum, Skim", "multi-aa-36-mixed-case",
    )
    check(
        port,
        b"BREW /pot-2 HTTP/1.1\r\nHost: fine.test\r\nContent-Type: message/coffeepot\r\n"
        b"Accept-Additions: Cream;foo=bar;q=0.123456;baz=1, Skim;q=0.123457, Whisky;q=0.00, Vanilla;q=1.0, Almond;q=\r\n"
        b"Content-Length: 5\r\n\r\nstart",
        200, "if-user-awake", "Vanilla, Skim, Cream", "fine-weights",
    )
    check(
        port,
        b"BREW /pot-1 HTTP/1.1\r\nHost: bad.test\r\nContent-Type: message/coffeepot\r\n"
        b"Accept-Additions: Creamy\r\nContent-Length: 5\r\n\r\nstart",
        406, None, MENU_STR, "prefix-collision",
    )
    n += 7

    # 7. Byte-by-byte split, CR-boundary splits, and pipelining
    split_req = (
        b"POST coffee://split.example.com:8080/pot-12 HTTP/1.1\r\n"
        b"Accept-Additions: Vanilla;q=0.6, Whisky;q=0.9\r\n"
        b"Content-Length: 5\r\n"
        b"Host: split.example.com:8080\r\n"
        b"Content-Type: application/coffee-pot-command\r\n\r\nstart"
    )
    s = socket.create_connection(("127.0.0.1", port), 5.0)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    for b in split_req:
        s.sendall(bytes([b]))
        time.sleep(0.0005)
    resp, _ = recv_resp(s)
    s.close()
    st, rh, bd = parse_resp(resp)
    assert (st, rh.get("safe"), bd) == (200, "no", "Whisky, Vanilla")
    n += 1

    pipe_specs = [
        (b"BREW /pot-1 HTTP/1.1\r\nHost: a\r\nContent-Type: message/coffeepot\r\nContent-Length: 5\r\n\r\nstart", (200, "if-user-awake", "black")),
        (b"BREW /pot-0 HTTP/1.1\r\nHost: b\r\nContent-Type: message/coffeepot\r\nContent-Length: 5\r\n\r\nstart", (418, None, "short and stout")),
        (b"POST /pot-9 HTTP/1.1\r\nContent-Length: 5\r\nAccept-Additions: Sugar\r\nHost: c\r\nContent-Type: message/coffeepot\r\n\r\nstart", (406, None, MENU_STR)),
        (b"BREW coffee://p.test/pot-42 HTTP/1.1\r\nAccept-Additions: Rum, Skim;q=0.5\r\nHost: p.test\r\nContent-Type: application/coffee-pot-command\r\nContent-Length: 4\r\n\r\nstop", (200, "no", "stopped")),
    ] * 4
    s = socket.create_connection(("127.0.0.1", port), 5.0)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    s.sendall(b"".join(r for r, _ in pipe_specs))
    carry = b""
    for _, want in pipe_specs:
        resp, carry = recv_resp(s, carry)
        st, rh, bd = parse_resp(resp)
        assert (st, rh.get("safe"), bd) == want
    s.close()
    n += len(pipe_specs)

    # 8. Limits & framing errors
    check(
        port,
        ("BREW /pot-1 HTTP/1.1\r\nHost: big.test\r\nContent-Type: message/coffeepot\r\n"
         "X-Big: " + ("a" * 4100) + "\r\nContent-Length: 5\r\n\r\nstart").encode(),
        400, None, "bad request", "oversize-4096",
    )
    check(
        port,
        b"BREW /pot-1 HTTP/1.1\r\nHost: x\r\nContent-Type: message/coffeepot\r\n"
        b"Content-Length: 5\r\nContent-Length: 4\r\n\r\nstart",
        400, None, "bad request", "conflict-cl",
    )
    check(
        port,
        b"GET /pot-0 HTTP/1.1\r\nHost: x\r\n\r\n",
        418, None, "short and stout", "get-pot-0",
    )
    n += 3

    # 9. Repeated identical requests
    rep = (
        b"BREW /pot-3 HTTP/1.1\r\nHost: rep.example\r\nContent-Type: message/coffeepot\r\n"
        b"Accept-Additions: Skim;q=0.5, Whisky, Vanilla;q=0.8\r\nContent-Length: 5\r\n\r\nstart"
    )
    s = socket.create_connection(("127.0.0.1", port), 5.0)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    carry = b""
    first = None
    for _ in range(50):
        s.sendall(rep)
        resp, carry = recv_resp(s, carry)
        if first is None:
            first = resp
        else:
            assert resp == first
        st, rh, bd = parse_resp(resp)
        assert (st, rh.get("safe"), bd) == (200, "no", "Whisky, Vanilla, Skim")
    s.close()
    n += 50

    print(f"check_http: {n} of {n} checks passed")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", type=int, default=8080)
    args = ap.parse_args()
    run_checks(args.port)
    return 0


if __name__ == "__main__":
    sys.exit(main())
