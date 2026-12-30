#!/usr/bin/env python3
"""Send pipelined BREW requests and print a local request rate.

The server must already be listening. This is a smoke measurement,
not the hackathon load generator.
"""

import argparse
import socket
import time

REQ = (
    "BREW /pot-3 HTTP/1.1\r\n"
    "Host: localhost:8080\r\n"
    "Content-Type: message/coffeepot\r\n"
    "Accept-Additions: Skim;q=0.5, Whisky, Vanilla;q=0.8\r\n"
    "Content-Length: 5\r\n"
    "\r\n"
    "start"
).encode()
WANT = b"Whisky, Vanilla, Skim"


def one_conn(port, reqs):
    sock = socket.create_connection(("127.0.0.1", port), timeout=10)
    sock.settimeout(10)
    sock.sendall(REQ * reqs)
    got = b""
    need = WANT * reqs
    while got.count(WANT) < reqs:
        chunk = sock.recv(65536)
        if not chunk:
            break
        got += chunk
    sock.close()
    if got.count(WANT) != reqs:
        raise SystemExit("short response: %d of %d" % (got.count(WANT), reqs))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", type=int, default=8080)
    ap.add_argument("--conns", type=int, default=4)
    ap.add_argument("--reqs", type=int, default=100)
    args = ap.parse_args()
    import threading
    threads = []
    start = time.perf_counter()
    for _ in range(args.conns):
        thread = threading.Thread(target=one_conn, args=(args.port, args.reqs))
        thread.start()
        threads.append(thread)
    for thread in threads:
        thread.join()
    elapsed = time.perf_counter() - start
    total = args.conns * args.reqs
    print("%d requests in %.3f s, %.0f req/s" % (total, elapsed, total / elapsed))


if __name__ == "__main__":
    main()
