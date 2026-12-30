#!/usr/bin/env python3
"""Simulate the HttpArena HTCPCP workload over many keep-alive connections.

Drives concurrent keep-alive HTTP/1.1 connections at pipeline depth 1,
sending a fixed number of requests per connection (default 25) before
reconnecting and advancing to the next template, matching gcannon's
htcpcp profile (-p 1 -r 25 -c 4096 over 256 templates).

Templates are read from --raw-dir (produced by `htcpcp.py requests`),
with {RAND:lo:hi} placeholders filled per request from --seed.
"""

import argparse
import errno
import multiprocessing as mp
import os
import random
import re
import resource
import selectors
import socket
import sys
import time
from pathlib import Path

RAND_RE = re.compile(rb"\{RAND:(\d+):(\d+)\}")


def load_templates(raw_dir):
    paths = sorted(Path(raw_dir).glob("*.raw"))
    if not paths:
        raise SystemExit("no .raw templates found in %s" % raw_dir)
    compiled = []
    for p in paths:
        data = p.read_bytes()
        parts = []
        pos = 0
        for m in RAND_RE.finditer(data):
            parts.append(data[pos:m.start()])
            parts.append((int(m.group(1)), int(m.group(2))))
            pos = m.end()
        parts.append(data[pos:])
        compiled.append(parts)
    return compiled


def materialize(parts, rnd):
    if len(parts) == 1:
        return parts[0]
    out = []
    for item in parts:
        if isinstance(item, bytes):
            out.append(item)
        else:
            lo, hi = item
            out.append(str(rnd.randint(lo, hi)).encode("ascii"))
    return b"".join(out)


def parse_one_response(buf):
    """Return (status_code, total_bytes) if buf holds a complete response, else None."""
    end = buf.find(b"\r\n\r\n")
    if end < 0:
        return None
    head = buf[:end]
    sp1 = head.find(b" ")
    if sp1 < 0 or sp1 + 4 > len(head):
        return -1, end + 4
    try:
        code = int(head[sp1 + 1:sp1 + 4])
    except ValueError:
        return -1, end + 4
    clen = 0
    for line in head.split(b"\r\n")[1:]:
        if line[:15].lower() == b"content-length:":
            try:
                clen = int(line[15:].strip())
            except ValueError:
                return -1, end + 4
            break
    total = end + 4 + clen
    if len(buf) < total:
        return None
    return code, total


class ConnState:
    __slots__ = ("sock", "tpl_idx", "req_done", "phase", "wbuf", "woff", "rbuf", "t_send")

    def __init__(self, sock, tpl_idx):
        self.sock = sock
        self.tpl_idx = tpl_idx
        self.req_done = 0
        self.phase = 0  # 0=connecting, 1=writing, 2=reading
        self.wbuf = b""
        self.woff = 0
        self.rbuf = bytearray()
        self.t_send = 0.0


def worker_main(wid, host, port, n_conns, req_per_conn, duration, templates, seed, out_q):
    try:
        soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        want = max(soft, n_conns + 1024)
        if hard != resource.RLIM_INFINITY:
            want = min(want, hard)
        if want > soft:
            resource.setrlimit(resource.RLIMIT_NOFILE, (want, hard))
    except Exception:
        pass

    rnd = random.Random(seed + wid * 1000003)
    n_tpl = len(templates)
    sel = selectors.DefaultSelector()
    next_tpl = wid % n_tpl

    stats = {
        "2xx": 0,
        "3xx": 0,
        "4xx": 0,
        "5xx": 0,
        "err": 0,
        "reconnects": 0,
        "lat_us": [],
    }
    addr = (host, port)

    def open_conn(tpl_idx):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setblocking(False)
        try:
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass
        st = ConnState(s, tpl_idx)
        err = s.connect_ex(addr)
        if err == 0:
            prepare_send(st)
            sel.register(s, selectors.EVENT_WRITE, st)
        elif err in (errno.EINPROGRESS, errno.EWOULDBLOCK, errno.EAGAIN):
            st.phase = 0
            sel.register(s, selectors.EVENT_WRITE, st)
        else:
            s.close()
            stats["err"] += 1
            return None
        return st

    def prepare_send(st):
        st.wbuf = materialize(templates[st.tpl_idx], rnd)
        st.woff = 0
        st.phase = 1
        st.t_send = time.perf_counter()

    def reconnect(st, count_reconnect=True):
        nonlocal next_tpl
        try:
            sel.unregister(st.sock)
        except Exception:
            pass
        try:
            st.sock.close()
        except Exception:
            pass
        if count_reconnect:
            stats["reconnects"] += 1
        tpl = next_tpl
        next_tpl = (next_tpl + 1) % n_tpl
        return open_conn(tpl)

    # Stagger initial connection burst gently so listen backlog stays clean.
    live = []
    for i in range(n_conns):
        tpl = next_tpl
        next_tpl = (next_tpl + 1) % n_tpl
        st = open_conn(tpl)
        if st is not None:
            live.append(st)

    t_start = time.perf_counter()
    t_end = t_start + duration
    sample_mask = 63  # sample 1 in 64 latencies to keep overhead low
    req_counter = 0

    while True:
        now = time.perf_counter()
        if now >= t_end:
            break
        events = sel.select(timeout=min(0.05, t_end - now))
        for key, mask in events:
            st = key.data
            sock = st.sock
            if st.phase == 0:
                err = sock.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR)
                if err != 0:
                    stats["err"] += 1
                    reconnect(st, count_reconnect=True)
                    continue
                prepare_send(st)
                # Fall through to attempt immediate write
            if st.phase == 1 and (mask & selectors.EVENT_WRITE):
                try:
                    n = sock.send(st.wbuf[st.woff:])
                except BlockingIOError:
                    continue
                except OSError:
                    stats["err"] += 1
                    reconnect(st, count_reconnect=True)
                    continue
                if n <= 0:
                    stats["err"] += 1
                    reconnect(st, count_reconnect=True)
                    continue
                st.woff += n
                if st.woff >= len(st.wbuf):
                    st.phase = 2
                    sel.modify(sock, selectors.EVENT_READ, st)
            elif st.phase == 2 and (mask & selectors.EVENT_READ):
                try:
                    chunk = sock.recv(4096)
                except BlockingIOError:
                    continue
                except OSError:
                    stats["err"] += 1
                    reconnect(st, count_reconnect=True)
                    continue
                if not chunk:
                    stats["err"] += 1
                    reconnect(st, count_reconnect=True)
                    continue
                st.rbuf.extend(chunk)
                parsed = parse_one_response(st.rbuf)
                if parsed is None:
                    continue
                code, total = parsed
                del st.rbuf[:total]
                if 200 <= code < 300:
                    stats["2xx"] += 1
                elif 300 <= code < 400:
                    stats["3xx"] += 1
                elif 400 <= code < 500:
                    stats["4xx"] += 1
                elif 500 <= code < 600:
                    stats["5xx"] += 1
                else:
                    stats["err"] += 1
                req_counter += 1
                if (req_counter & sample_mask) == 0:
                    stats["lat_us"].append((time.perf_counter() - st.t_send) * 1e6)
                st.req_done += 1
                if st.req_done >= req_per_conn:
                    reconnect(st, count_reconnect=True)
                else:
                    prepare_send(st)
                    # Try immediate write to save one event loop turn
                    try:
                        n = sock.send(st.wbuf)
                        if n == len(st.wbuf):
                            st.woff = n
                            st.phase = 2
                        elif n > 0:
                            st.woff = n
                            sel.modify(sock, selectors.EVENT_WRITE, st)
                        else:
                            sel.modify(sock, selectors.EVENT_WRITE, st)
                    except BlockingIOError:
                        sel.modify(sock, selectors.EVENT_WRITE, st)
                    except OSError:
                        stats["err"] += 1
                        reconnect(st, count_reconnect=True)

    elapsed = time.perf_counter() - t_start
    for key in list(sel.get_map().values()):
        try:
            key.fileobj.close()
        except Exception:
            pass
    sel.close()
    stats["elapsed"] = elapsed
    out_q.put(stats)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8080)
    ap.add_argument("--raw-dir", required=True, help="Directory with NNNN.raw templates")
    ap.add_argument("-c", "--conns", type=int, default=4096)
    ap.add_argument("-r", "--req-per-conn", type=int, default=25)
    ap.add_argument("-d", "--duration", type=float, default=10.0)
    ap.add_argument("-w", "--workers", type=int, default=min(8, os.cpu_count() or 4))
    ap.add_argument("--seed", type=int, default=2026)
    ap.add_argument("--tolerance", type=float, default=0.03)
    args = ap.parse_args()

    templates = load_templates(args.raw_dir)
    n_workers = max(1, min(args.workers, args.conns))
    base_c, rem_c = divmod(args.conns, n_workers)

    out_q = mp.Queue()
    procs = []
    t0 = time.perf_counter()
    for wid in range(n_workers):
        wc = base_c + (1 if wid < rem_c else 0)
        p = mp.Process(
            target=worker_main,
            args=(wid, args.host, args.port, wc, args.req_per_conn, args.duration, templates, args.seed, out_q),
        )
        p.start()
        procs.append(p)

    results = [out_q.get() for _ in procs]
    for p in procs:
        p.join()
    wall = time.perf_counter() - t0

    c2 = sum(r["2xx"] for r in results)
    c3 = sum(r["3xx"] for r in results)
    c4 = sum(r["4xx"] for r in results)
    c5 = sum(r["5xx"] for r in results)
    cerr = sum(r["err"] for r in results)
    reconn = sum(r["reconnects"] for r in results)
    lats = []
    for r in results:
        lats.extend(r["lat_us"])
    lats.sort()
    ok = c2 + c4
    dur = max(r["elapsed"] for r in results) if results else wall
    rps = ok / dur if dur > 0 else 0.0
    share_4xx = (c4 / ok) if ok > 0 else 0.0

    p50 = lats[int(len(lats) * 0.50)] if lats else 0.0
    p99 = lats[int(len(lats) * 0.99)] if lats else 0.0
    print(
        "conns=%d req/conn=%d workers=%d templates=%d dur=%.2fs"
        % (args.conns, args.req_per_conn, n_workers, len(templates), dur)
    )
    print(
        "throughput=%.0f req/s (2xx=%d 4xx=%d [%.1f%%] 5xx=%d err=%d reconnects=%d)"
        % (rps, c2, c4, share_4xx * 100.0, c5, cerr, reconn)
    )
    print("latency p50=%.1fus p99=%.1fus (samples=%d)" % (p50, p99, len(lats)))

    if ok == 0 or abs(share_4xx - 0.25) > args.tolerance:
        print(
            "FAIL: 4xx share %.4f outside 0.25 +/- %.2f" % (share_4xx, args.tolerance),
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
