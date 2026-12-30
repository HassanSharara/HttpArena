"""Exercise the instrumented server with varied HTTP and TLS requests for PGO."""

import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import random
import ssl
import subprocess
import sys
import time


def prepare_fixtures():
    data = Path("/data")
    certs = Path("/certs")
    data.mkdir(exist_ok=True)
    certs.mkdir(exist_ok=True)
    categories = ("electronics", "home", "sports", "books", "clothing")
    dataset = [
        {
            "id": i + 1,
            "name": f"Training item {i + 1} of {categories[i % len(categories)]}",
            "category": categories[i % len(categories)],
            "price": 20 + (i * 37) % 500,
            "quantity": 1 + i % 20,
            "active": i % 3 != 0,
            "tags": ["sale", categories[i % len(categories)], f"tag-{i % 7}"],
            "rating": {"score": 1 + i % 50, "count": 20 + i * 3},
        }
        for i in range(100)
    ]
    (data / "dataset.json").write_text(json.dumps(dataset))
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
         "-noenc", "-days", "1", "-subj", "/CN=localhost", "-keyout", str(certs / "server.key"),
         "-out", str(certs / "server.crt")],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def request(conn, method, path, body=None, headers=None, chunked=False):
    conn.request(method, path, body=body, headers=headers or {}, encode_chunked=chunked)
    response = conn.getresponse()
    data = response.read()
    if response.status != 200:
        raise RuntimeError(f"{method} {path}: HTTP {response.status}")
    return data


def train_worker(worker):
    rng = random.Random(worker)
    context = ssl.create_default_context(cafile="/certs/server.crt")
    plain = http.client.HTTPConnection("127.0.0.1", 8080, timeout=10)
    secure = http.client.HTTPSConnection("localhost", 8081, context=context, timeout=10)
    try:
        for i in range(1600):
            a, b = rng.randrange(1000), rng.randrange(1000)
            query = f"/baseline11?a={a}&b={b}"
            count = rng.choice((1, 5, 10, 15, 25, 40, 50))
            json_path = f"/json/{count}?m={rng.randrange(1, 10)}"
            kind = i % 16
            if kind in (0, 1, 2):
                request(plain, "GET", query)
            elif kind == 3:
                request(plain, "POST", query, str(rng.randrange(1000)).encode())
            elif kind == 4:
                request(plain, "POST", query, [str(rng.randrange(1000)).encode()], chunked=True)
            elif kind == 5:
                request(plain, "GET", query, headers={"Connection": "close"})
            elif kind in (6, 7, 8):
                request(plain, "GET", json_path, headers={"Accept-Encoding": "gzip, br"})
            elif kind in (9, 10):
                request(secure, "GET", json_path)
            elif kind in (11, 12, 13):
                document = {"id": rng.randrange(100000000, 1000000000), "items": [
                    {"name": f"item-{j}", "values": [j, rng.random(), True, None, [a, b]]}
                    for j in range(rng.randrange(30, 300))
                ]}
                request(plain, "POST", f"/json?k={rng.randrange(1000)}", json.dumps(document).encode(),
                        {"Content-Type": "application/json"})
            elif kind == 14:
                request(secure, "POST", "/echo", rng.randbytes(10240), {"Content-Type": "application/octet-stream"})
            else:
                request(plain, "GET", "/delay/10")
    finally:
        plain.close()
        secure.close()


def main():
    prepare_fixtures()
    server = subprocess.Popen([sys.argv[1]])
    try:
        for _ in range(100):
            if server.poll() is not None:
                raise RuntimeError("Instrumented server exited during startup")
            try:
                with contextlib.closing(http.client.HTTPConnection("127.0.0.1", 8080, timeout=1)) as conn:
                    request(conn, "GET", "/baseline11?a=1&b=2")
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise RuntimeError("Instrumented server did not start")
        with concurrent.futures.ThreadPoolExecutor(max_workers=min(16, os.cpu_count() or 1)) as executor:
            list(executor.map(train_worker, range(min(16, os.cpu_count() or 1))))
    finally:
        if server.poll() is None:
            server.terminate()
        try:
            if server.wait(timeout=30) != 0:
                raise RuntimeError("Instrumented server did not shut down cleanly")
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()
            raise


if __name__ == "__main__":
    main()
