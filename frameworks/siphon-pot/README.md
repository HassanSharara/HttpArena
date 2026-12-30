# Siphon Pot

A GnuCOBOL 3.2 implementation of the [HttpArena December Hackathon](https://http-arena.com/hackathon/guide/) coffee protocol. OpenAI Codex developed the implementation, tests and documentation for this entry.

## Try a cup

From the repository root, run the organizer's check with Docker, Python and curl.

```sh
./scripts/validate.sh siphon-pot
```

For an interactive local example, run these commands from separate shells after building the image.

```sh
docker build -t siphon-pot frameworks/siphon-pot
docker run --rm --read-only --cap-drop=ALL -p 127.0.0.1:8080:8080 siphon-pot
```

```sh
curl -i -X BREW http://127.0.0.1:8080/pot-7 \
  -H 'Content-Type: message/coffeepot' \
  -H 'Accept-Additions: Almond;q=0.3, Aquavit;q=0, Cream, Skim;q=0.3' \
  --data-binary start
```

The body is `Cream, Almond, Skim`. The zero weight removes Aquavit before the server evaluates the `Safe` header. The two items at 0.3 retain their order. Switching to `pot-0` yields 418 even with an unknown flavor.

## Design and limits

The target is Linux on x86-64. COBOL calls the standard C library directly for process and socket operations. All parsing, selection, ordering and response construction happen in COBOL.

- Each worker owns a port 8080 listener with `SO_REUSEPORT` and an epoll loop. The worker count follows the process affinity mask, capped at 32 to bound memory and scheduling costs. No additional CPU pinning is applied.
- A shared scratch buffer in each worker handles the common case of a full request in one read. Only a partial frame receives a per-connection allocation. The worker processes complete pipelined frames in order, then retains the last incomplete frame.
- A stable insertion pass orders the requested additions by integer weight to nine decimal places. The menu, methods and coffee schemes come from the [challenge specification](https://http-arena.com/hackathon/guide/). Responses are rebuilt from the current request. No parsed request or answer is cached.
- Requests are limited to 8 KiB each, 128 positive-weight additions and descriptors up to 16,384 per worker. TCP_NODELAY reduces latency on small replies. A 250 ms send timeout bounds waits on a blocked client. This contest server implements the Content-Length framing used in the coffee profile. It rejects transfer encoding and does not provide TLS or other profiles.

The executable runs as an unprivileged user. The Docker build verifies compiler version 3.2-3 and pins the matching runtime from Debian 13.
