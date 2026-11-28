# Native uTP multiplexer endpoint capacity

`net/utp/multiplexer.zig` no longer hard-codes four endpoints per UDP socket. The
endpoint table, SYN queue, closing records, shared datagram pool and lookup index
all live in a `Region` that the multiplexer binds at `start`. The region is fixed
when the multiplexer starts. Routing, admission, release and stop never allocate.

## Capacity and memory

`Capacity` holds four bounds, which `Capacity.validate` checks. Invalid values
return `error.InvalidUtpMuxCapacity`. A region with mismatched slice lengths returns
`error.InvalidUtpMuxRegion` before any socket state changes.

| Field | Range | Meaning |
| --- | --- | --- |
| `endpoints` | 1..512 | Concurrent connections, both accepted and dialed |
| `pending` | 1..64 | Unaccepted SYNs; excess SYNs count `full` and are dropped |
| `tombstones` | 1..64 | Closing records that answer a FIN after an endpoint is released |
| `datagrams` | 64..32768 | Shared receive pool; each endpoint can hold at most 64 |

Memory comes from one of three sources:

- `Storage(capacity)` is an inline, comptime-sized block.
- `HeapStorage.init(allocator, capacity)` allocates once at startup.
- The caller can pass its own slices as a `Region`.

`Capacity.region_bytes()` reports the exact size of a region.

These sizes were measured on macOS arm64 with Zig 0.17.0:

| Item | Bytes |
| --- | --- |
| Endpoint record, including its free-stack slot and two lookup slots | 1590 |
| Pool datagram, including its link | 1504 |
| Pending SYN | 1552 |
| Tombstone | 80 |
| `capacity_embedded` (4 / 2 / 2 / 256), the default when no region is given | 394648 |
| `capacity_session` (32 / 16 / 16 / 1024) | 1617088 |
| 512 endpoints, 64 pending, 64 tombstones, 16384 datagrams | 25560064 |
| `Multiplexer` value, including its embedded storage | 395600 |
| `utp_ingress.Service` (inline session region and four bridges) | 4941352 |
| `utp_seed.Workspace` (inline 32-endpoint region) | 6213184 |

Before this change, each endpoint owned its own ring of 64 datagrams, about 96 KiB
per endpoint. The receive queues now draw from one shared pool. The 64-packet limit
per endpoint still applies (`queue_full`). When the pool is empty, the incoming
datagram is dropped and `pool_full` is incremented. uTP retransmission recovers
either drop. The embedded default keeps the old capacity of 4 endpoints with 256
datagrams, so a multiplexer created per transfer is the same size as before.

## Lookup

Established endpoints are indexed by (remote IP and port, receive connection ID).
The index is an open-addressing table whose length is a power of two, at least
twice the endpoint count. It uses linear probing, backward-shift deletion and a
Wyhash seed drawn per start from `io.random`. A data, state, FIN or RESET packet
needs one table probe sequence. A SYN, and the collision check before a dial,
probe four candidate IDs (id-1 through id+2) instead of scanning every endpoint.
Admission keeps keys unique: endpoint and tombstone IDs cannot overlap for the
same address. Because of this, a packet that misses the table falls through to
the bounded tombstone scan and then counts as `unknown`. Free endpoints come from a
LIFO index stack. Handles and tokens now use `u16` indices. Snapshot counts are
`u16`/`u32` and include `endpoints_capacity` and `pool_full`.

## Users

- `session/utp_ingress.zig` is the Engine listener. It is also the shared
  multiplexer for the swarm and for hole punching.
  - By default it binds an inline `capacity_session` region (32 endpoints).
  - `Config.multiplexer_region` accepts a larger startup region, up to 512 endpoints.
  - `Config.bridges` accepts a caller-owned `[]Bridge` for more concurrent
    inbound TCP relays. Without it there are four inline bridges, 732112 bytes each.
  - The ingress snapshot reports `endpoints_capacity` and `bridges_capacity`.
- `session/utp_seed.zig` binds a 32-endpoint region inside its workspace, which
  covers the largest peer arena (`peers_capacity_max`).
- `session/utp_download.zig` dials with its own socket and does not use the
  multiplexer.

## Tests

`zig build test-utp-multiplexer` runs 79 tests. All pass. The new cases:

- Capacity and region validation, plus a failed start that leaves no socket or task
  behind.
- Session capacity exhaustion:
  - The 33rd dial returns `UtpMuxFull`.
  - 16 SYNs queue and the 17th counts `full`.
  - No established endpoint is evicted.
  - After a release, the oldest SYN is accepted.
- A crossed SYN against a full table:
  - The SYN queues and does not steal the outgoing dial.
  - Overlapping IDs are rejected as ambiguous.
  - Early data for the queued SYN counts `unknown`.
  - The new connection routes only after another endpoint is released.
- 20000 hostile datagrams with unknown IDs or truncated headers against 32 live
  endpoints, 16 of them sharing one address:
  - Every hostile datagram is dropped and nothing is queued.
  - Every live endpoint still routes byte-exact.
  - The test repeats after random releases, with lookup consistency checked after
    each deletion.
- 32 real uTP streams on one session multiplexer, each echoing 12 KiB byte-exact
  while a separate socket floods random non-SYN datagrams. The test requires zero
  failures, 32 accepted connections, `unknown > 0`, and zero active endpoints and
  queued datagrams at the end.

## Fuzz gate (2026-11-12, Zig 0.17.0, macOS arm64)

Every target ran `python3 bench/utp/fuzz.py TARGET --iterations 20K --output
bench/utp/results/2026-11-12-mux-endpoints/TARGET` against the final source. Each
run produced a JSON verdict and a complete single iteration report, left its inputs
unchanged, and logged no worker failures.

The new `multiplexer` target (`zig build fuzz-utp-multiplexer`) alternates between
the embedded capacity and a pressure capacity (8 endpoints, 64 datagrams). Each
input applies 96 mutations: ingest, accept, release, dequeue, clear, retire, FIN and
outgoing reservations. After every mutation it checks:

- each live endpoint's lookup entry matches its record;
- the free stack and pool accounting are consistent;
- no IDs overlap on the same address.

| Target | Executions | Verdict |
| --- | --- | --- |
| packet | 20069 | passed |
| congestion | 20061 | passed |
| path-mtu | 20019 | passed |
| connection | 21549 | passed |
| flow-control | 23283 | passed |
| batching | 21048 | passed |
| duplex | 24088 | passed |
| multiplexer | 20978 | passed |

Before the final source, the multiplexer target found two harness bugs, and Zig
exited 0 both times. The harness built ACK and FIN identifiers on the assumption
that every endpoint was incoming. The new outgoing-reservation action exposed this.
Both were test-harness errors, not routing errors.

## Not done

- The Engine still binds the default 32-endpoint inline region. It does not yet
  pass a larger region or bridge slice.
- No measurements of public-network throughput or fairness were taken at hundreds
  of connections.
