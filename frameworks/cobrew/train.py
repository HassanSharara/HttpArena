"""Build-only traffic generator for GCC profile-guided optimization."""
import os
import random
import socket
import subprocess
import time

rng = random.Random(17382)
items = ("Cream Half-and-half Whole-milk Part-Skim Skim Non-Dairy Vanilla Almond "
         "Raspberry Chocolate Whisky Rum Kahlua Aquavit").split()


def request():
    pot = rng.randrange(14)
    prefix = rng.choice(["", "", "coffee://espresso:8080", "kafe://a", ""])
    target = f"{prefix}/pot-{pot}"
    body = rng.choice(["start", "start", "stop"])
    names = rng.sample(items, rng.randint(0, 8))
    if rng.random() < .15:
        names.append("Salt")
    parts = [name + rng.choice(["", ";q=0", " ;q=1", f"; q=0.{rng.randrange(100)}"])
             for name in names]
    media = rng.choice(["message/coffeepot", "application/coffee-pot-command"])
    lines = ["Host: cafe.test", f"Content-Length: {len(body)}", f"Content-Type: {media}"]
    if parts:
        lines.append("Accept-Additions: " + ", ".join(parts))
    if rng.random() < .2:
        lines.append("X-Example: afternoon")
    rng.shuffle(lines)
    if rng.random() < .2:
        lines = [line.split(":", 1)[0].lower() + ":" + line.split(":", 1)[1]
                 for line in lines]
    method = rng.choice(["BREW", "POST"])
    return "\r\n".join([f"{method} {target} HTTP/1.1", *lines, "", body]).encode()


# One training worker ensures one profile writer. The runtime image has
# no training client and uses the CPU set supplied by the container.
os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
server = subprocess.Popen(["./cobrew"])
try:
    for _ in range(100):
        if server.poll() is not None:
            raise RuntimeError("Training server exited during startup")
        try:
            socket.create_connection(("127.0.0.1", 8080), timeout=1).close()
            break
        except ConnectionRefusedError:
            time.sleep(.05)
    else:
        raise RuntimeError("Training server did not start")
    for _ in range(160):
        with socket.create_connection(("127.0.0.1", 8080), timeout=5) as client:
            count = rng.randint(1, 48)
            client.sendall(b"".join(request() for _ in range(count)))
            client.shutdown(socket.SHUT_WR)
            data = bytearray()
            while chunk := client.recv(16384):
                data.extend(chunk)
            if data.count(b"HTTP/1.1 ") != count:
                raise RuntimeError("Incomplete training pipeline")
finally:
    server.terminate()
    server.wait(timeout=5)
