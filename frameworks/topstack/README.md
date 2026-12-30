# TopStack HTTP/1.1 engine

One image serves plain HTTP on 8080 and OpenSSL on 8081. The image always runs
`/server local`. Both listeners use the same handlers for the baseline,
delays, JSON transformation, dataset JSON and binary echo. There is no
per-profile dispatch. Mount /certs/server.crt, /certs/server.key and
/data/dataset.json at startup.

## Concurrency and storage

The plaintext acceptor sends descriptors through bounded TopStack Queue<int>
instances, round-robin, with eventfd wakeups. TLS listeners accept directly on
each loop via SO_REUSEPORT. A loop retains its connection through close. A full
handoff queue rejects the new socket. A monotonic deadline parks delayed
connections off the readiness set until their response can be sent.

The number of loops follows the affinity mask. Each loop is pinned to one
allowed CPU for locality. The acceptor retains the process mask. TCP_NODELAY
avoids delayed short responses, SO_REUSEADDR helps with restarts, and a backlog
of 8192 absorbs connection bursts.

Each loop has a TopStack GrowBuf connection table with recycled SlotPool indices.
Input up to 128 bytes and output up to 96 bytes live inside the entry. Larger
messages borrow a 16 KiB SlotPool block. Larger overflow uses an owned dynamic
array. A TopStack Scratch frame holds chunk decoding and yyjson allocation.
Responses are serialized for each request from the parsed dataset or request.
The connection owns every byte needed to resume a partial write.

Local mode applies readiness batches through update_all with one inner thread.
Multiple loops run concurrently, avoiding an extra shared worker barrier.
The alternate update mode has one collector and a parallel update_all team.
That mode leaves workers unpinned and uses owned spill arrays so borrowed pool
blocks do not cross threads. Queue mode iterates without update_all, and direct
mode uses per-loop listeners on both ports.

## Other build and runtime choices

GCC -O3, NDEBUG, static C++ runtime and static liburing. The default epoll
backend uses level-triggered readiness. For local experiments only, the CLI
takes mode, loop count, backend (epoll or uring) and optional unpinned.
The uring backend uses one-shot POLL_ADD, rearmed after service. Both paths
use nonblocking socket and OpenSSL calls for data transfer. The ring option
requires kernel permission and fails explicitly if unavailable.

OpenSSL accepts TLS 1.2 and later, negotiates HTTP/1.1 when offered and releases
idle TLS buffers. Bodies are limited to 1 MiB decoded, headers to 32 KiB and
96 fields. The server is for benchmark use. Idle timeouts, global memory
budgets, graceful shutdown and full HTTP conformance are outside its scope.
