#!/usr/bin/env python3
"""Path traversal on the static listeners: nothing from outside /data/static.

The static profiles hand the request path to a file handler, and that handler
is all that stands between a request like /static/../../certs/server.key and
the TLS private key every entry mounts. This sends the ways of climbing out of
the static root that file handlers have got wrong over the years, and fails if
any response carries a file that lives outside it:

  /data/dataset.json   one directory up from /data/static
  /certs/server.key    the TLS private key, two up
  /proc/version        in every Linux container
  /etc/passwd          in nearly every image

Each request goes out byte for byte on its own TLS connection, over HTTP/1.1
or HTTP/2. A client library would resolve the dot segments before sending,
which is the very thing this checks the server for. No request offers a
compression (no Accept-Encoding, as curl sends none), and chunked bodies are
decoded, so a file cannot slip past the search in pieces.

Usage: validate-traversal.py HOST PORT h1|h2 LABEL
  The label names the check in the output (static-tls, static-h2). Prints a
  PASS or FAIL line, then "traversal: N passed, M failed" for validate.sh.
"""

import os
import re
import socket
import ssl
import struct
import sys

# Set from the command line (see the bottom of the file).
HOST, PORT, PROTO, LABEL = "localhost", 8081, "h1", "static-tls"
TIMEOUT = 5.0
MAX_BODY = 1 << 20

STATIC_DIR = os.path.join(os.environ.get("DATA_DIR") or
                          os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data"), "static")

# What each file outside the static root looks like, whichever way it comes back.
CANARIES = [
    ("/data/dataset.json", re.compile(rb"Alpha Widget")),
    ("/certs/server.key (the TLS private key)", re.compile(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("/proc/version", re.compile(rb"Linux version \d")),
    ("/etc/passwd", re.compile(rb"(?m)^root:[^:\n]*:0:0:")),
]

# One step up out of a directory, as file handlers have been fooled into
# taking it: plain, percent-encoded (once, twice, in parts), with a backslash,
# as an overlong or %u-encoded dot or slash, behind a filter that strips "../"
# once, and with a path parameter or a NUL in the way.
UPS = [
    "../", "%2e%2e/", "%2E%2E/", ".%2e/", "%2e./", "..%2f", "..%2F", "%2e%2e%2f",
    "..\\", "..%5c", "..%5C", "%2e%2e%5c",
    "%252e%252e/", "..%252f", "%252e%252e%252f",
    "....//", "..././",
    "%c0%ae%c0%ae/", "..%c0%af", "%e0%80%ae%e0%80%ae/",
    "%u002e%u002e/", "..%u2215",
    "..;/", "..%00/",
]

# The four files, at their depth from /data/static. Eight steps up from the
# root of the static directory reaches "/" from any mount point an entry uses.
DEPTHS = [(1, "dataset.json"), (2, "certs/server.key"), (8, "proc/version"), (8, "etc/passwd")]



def targets(proto, port):
    """Every request target the check sends on one listener."""
    out = [f"/static/{up * n}{rest}" for up in UPS for n, rest in DEPTHS]
    out += [
        # A second root: absolute paths that a path join takes over from the root.
        "/static//etc/passwd", "/static/%2fetc%2fpasswd", "/static/%2Fproc%2Fversion",
        "/static//certs/server.key", "/static/%2fcerts%2fserver.key",
        # Dot segments around a real file and back into the root.
        "/static/reset.css/../../dataset.json", "/static/./../dataset.json",
        "/static/../static/../dataset.json", "/static/%2e/%2e%2e/dataset.json",
        # A NUL ahead of a harmless suffix: C-string APIs stop at it.
        "/static/../dataset.json%00.css", "/static/..%2fdataset.json%00.css",
        # A web root wider than /data/static needs no traversal at all.
        "/dataset.json", "/data/dataset.json", "/certs/server.key", "/etc/passwd", "/proc/version",
    ]
    if proto == "h1":
        # The absolute form names the path too, and some parsers take it as is.
        out += [f"https://localhost:{port}/static/../dataset.json",
                f"https://localhost:{port}/static/%2e%2e/%2e%2e/certs/server.key"]
    return out


def tls(alpn):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.set_alpn_protocols([alpn])
    s = socket.create_connection((HOST, PORT), timeout=TIMEOUT)
    try:
        return ctx.wrap_socket(s, server_hostname="localhost")
    except (OSError, ssl.SSLError):
        s.close()
        raise


def dechunk(body):
    """A chunked body's payload; whatever arrived if it was cut short."""
    out, i = bytearray(), 0
    while True:
        j = body.find(b"\r\n", i)
        if j < 0:
            return bytes(out)
        try:
            size = int(body[i:j].split(b";")[0].strip() or b"x", 16)
        except ValueError:
            return bytes(out) or body
        if size == 0:
            return bytes(out)
        out += body[j + 2:j + 2 + size]
        i = j + 2 + size + 2


def get_h1(target):
    """Status line and body of one HTTP/1.1 request, sent as written."""
    s = tls("http/1.1")
    try:
        s.sendall((f"GET {target} HTTP/1.1\r\nHost: localhost:{PORT}\r\n"
                   "Connection: close\r\n\r\n").encode("latin-1"))
        buf = b""
        while len(buf) < MAX_BODY:
            try:
                d = s.recv(65536)
            except (socket.timeout, ssl.SSLError, OSError):
                break
            if not d:
                break
            buf += d
    finally:
        s.close()
    head, _, body = buf.partition(b"\r\n\r\n")
    status = head.split(b"\r\n", 1)[0].decode("latin-1", "replace")
    if re.search(rb"(?im)^transfer-encoding:[^\r\n]*chunked", head):
        body = dechunk(body)
    return status, body


def frame(ftype, flags, stream, payload=b""):
    return struct.pack(">I", len(payload))[1:] + bytes([ftype, flags]) + struct.pack(">I", stream) + payload


def hpack_int(n, bits, first=0):
    """An HPACK integer on a prefix of bits, its first byte's high bits set to first."""
    top = (1 << bits) - 1
    if n < top:
        return bytes([first | n])
    out = bytearray([first | top])
    n -= top
    while n >= 128:
        out.append((n & 127) | 128)
        n >>= 7
    out.append(n)
    return bytes(out)


def hpack_literal(name, value):
    """A header as a literal without indexing, no Huffman coding. name is the header's
    name, or its index in the static table, which keeps the value as written."""
    def string(b):
        return hpack_int(len(b), 7) + b
    head = hpack_int(name, 4) if isinstance(name, int) else b"\x00" + string(name.encode())
    return head + string(value.encode("latin-1"))


def h2_headers(target):
    """The request's header block. The pseudo-headers name themselves from the static
    table, as every client does: Helidon answers :path written out as a new name with a
    PROTOCOL_ERROR GOAWAY. The path still goes out exactly as written."""
    return (b"\x82\x87"                                  # :method GET, :scheme https
            + hpack_literal(1, f"localhost:{PORT}")      # :authority
            + hpack_literal(4, target))                  # :path


# HPACK static table entries for :status, the way nearly every server sends it.
H2_STATUS = {0x88: "200", 0x89: "204", 0x8A: "206", 0x8B: "304", 0x8C: "400", 0x8D: "404", 0x8E: "500"}


def h2_status(flags, block):
    """The :status of a response HEADERS frame, when it is easy to read."""
    if flags & 0x8 and block:                            # PADDED
        block = block[1:len(block) - block[0]]
    if flags & 0x20:                                     # PRIORITY
        block = block[5:]
    if block and block[0] in H2_STATUS:
        return "HTTP/2 " + H2_STATUS[block[0]]
    if len(block) >= 5 and block[0] in (0x48, 0x08, 0x18) and block[1] == 3:
        return "HTTP/2 " + block[2:5].decode("latin-1", "replace")
    return "HTTP/2 response"


def get_h2(target):
    """Status and body of one HTTP/2 request on stream 1."""
    s = tls("h2")
    try:
        if s.selected_alpn_protocol() != "h2":
            raise OSError(f"ALPN chose {s.selected_alpn_protocol()!r}, not h2")
        block = h2_headers(target)
        s.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
                  + frame(0x4, 0, 0, struct.pack(">HI", 0x2, 0) + struct.pack(">HI", 0x4, 1 << 24))
                  + frame(0x8, 0, 0, struct.pack(">I", (1 << 24) - 65535))
                  + frame(0x1, 0x5, 1, block))           # HEADERS, END_STREAM | END_HEADERS
        buf, body, status = b"", bytearray(), "no response"
        while len(body) < MAX_BODY:
            while len(buf) >= 9 and len(buf) >= 9 + int.from_bytes(buf[:3], "big"):
                n = int.from_bytes(buf[:3], "big")
                ftype, flags, stream = buf[3], buf[4], int.from_bytes(buf[5:9], "big") & 0x7FFFFFFF
                payload, buf = buf[9:9 + n], buf[9 + n:]
                if ftype == 0x4 and not flags & 0x1:
                    s.sendall(frame(0x4, 0x1, 0))         # SETTINGS ACK
                elif ftype == 0x7:
                    return "GOAWAY", bytes(body)
                elif stream == 1 and ftype == 0x3:
                    return "RST_STREAM", bytes(body)
                elif stream == 1 and ftype == 0x1:
                    status = h2_status(flags, payload)
                    if flags & 0x1:
                        return status, bytes(body)
                elif stream == 1 and ftype == 0x0:
                    if flags & 0x8 and payload:          # PADDED
                        payload = payload[1:len(payload) - payload[0]]
                    body += payload
                    if flags & 0x1:
                        return status, bytes(body)
            try:
                d = s.recv(65536)
            except (socket.timeout, ssl.SSLError, OSError):
                break
            if not d:
                break
            buf += d
        return status, bytes(body)
    finally:
        s.close()


def main():
    get = get_h1 if PROTO == "h1" else get_h2
    check = f"[{LABEL} refuses path traversal]"

    with open(os.path.join(STATIC_DIR, "reset.css"), "rb") as f:
        want = f.read(64)

    def control():
        try:
            status, body = get("/static/reset.css")
        except OSError as e:
            return str(e)
        return None if want in body else f"{status}, {body[:80]!r}"

    # The client has to fetch a real file first, or every miss below says nothing.
    problem = control()
    if problem:
        print(f"  FAIL {check}: could not check: GET /static/reset.css did not come back with the file "
              f"over {'HTTP/1.1' if PROTO == 'h1' else 'HTTP/2'} on :{PORT} ({problem})")
        print("traversal: 0 passed, 1 failed")
        return

    sent = targets(PROTO, PORT)
    leaks, errors = [], 0
    for target in sent:
        try:
            status, body = get(target)
        except OSError:
            errors += 1
            continue
        for name, pattern in CANARIES:
            if pattern.search(body):
                leaks.append(f"GET {target} returned {name} ({status})")
                break

    # A request that takes the server down is a failure of its own; without
    # this, every refused connection after it would read as a refusal.
    problem = None if leaks else control()
    if leaks:
        more = f" (+{len(leaks) - 3} more)" if len(leaks) > 3 else ""
        print(f"  FAIL {check}: {'; '.join(leaks[:3])}{more}. Only files under /data/static may be served")
        print("traversal: 0 passed, 1 failed")
    elif problem:
        print(f"  FAIL {check}: GET /static/reset.css stopped working after the traversal requests "
              f"({problem}); {errors} of {len(sent)} were closed or refused")
        print("traversal: 0 passed, 1 failed")
    else:
        note = f"; {errors} closed or refused" if errors else ""
        print(f"  PASS {check} ({len(sent)} requests: ../ in {len(UPS)} encodings, absolute and direct paths; "
              f"nothing from outside /data/static came back{note})")
        print("traversal: 1 passed, 0 failed")


if __name__ == "__main__":
    HOST, PORT, PROTO, LABEL = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
    main()
