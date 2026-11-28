# Bounded concurrent native seeding

CLI seed/seed-trackers and native SDK start_seed now serve at most two peers
simultaneously per torrent. Both Engine slots can seed, for four active application
connections across the Engine. The existing total connections_limit remains
independent: 1 through 128 ends after that many admissions, while persistent SDK
zero keeps serving until cancellation. The finite CLI default remains one total
connection, with its original global deadline.

## Admission, isolation and shutdown

`session/seed_server.zig` coordinates one pending accept and two peer workers with
an Io.Select completion buffer of three elements. It starts an accept only when
a peer slot and total quota are available. The listener requests a kernel backlog of one;
when both application slots are occupied, another TCP connection waits for a
free slot. The operating system controls the actual backlog and socket memory;
no third application workspace or growing request queue is created.

Each admitted stream gets a fixed peer index and deadline, plus its own piece
cache, wire frame, availability bitmaps, metadata parser and output buffer. The
verified source storage, metainfo bytes and execution identity are shared read-only.
Reads use positional I/O. The metadata template is copied into each connection,
including independent negotiated IDs and response quotas, consistent with
[BEP 9](https://www.bittorrent.org/beps/bep_0009.html) and
[BEP 10](https://www.bittorrent.org/beps/bep_0010.html).

Persistent mode isolates protocol/disconnect/peer-timeout errors and reuses the
released slot. The other peer keeps serving. Source hash/length mismatches, disk
errors, resource failures and exhausted counters remain fatal to the service.
Finite CLI peer-failure policy remains unchanged. Each persistent connection has
an absolute 1–60,000 ms duration budget, not a sliding idle timeout. It does not
provide arbitrarily long-lived peer connections yet.

Pause/remove/close and finite completion cancel and join every peer and pending
accept before source storage or workspaces are reused. A stream returned during
accept cancellation is closed too. Workers retain fatal failures independently
of their queued completion, so an error occurring during final cancellation
cannot be hidden by another peer succeeding. Tracker shutdown follows those
joins and therefore sees the last fully sent data-block counter.

Monitor admission uses bounded atomic updates, including rollback on exhausted
accepted counters. Active decrements are atomic. Upload/error totals use a short
uncancelable Io.Mutex section containing only overflow checks and counter stores;
there is no I/O under that mutex. An initial bounded-CAS implementation failed
the two-producer stress test with CounterContention and was replaced. The final
stress checks all 20,000 updates without losing an increment. Snapshot counters
remain observations, not a transaction or event history.

## Memory phases and bounds

The startup Bencode nodes are needed to validate metainfo and tracker lists only.
Those constructors retain byte slices into pinned metainfo, not node references.
After validation, the same aligned byte region holds both peer workspaces. An
explicit startup/peers phase guards internal typed access. Engine input parsing
uses begin_startup before launching the service. No union projection or large
copy is placed on a 256 KiB worker stack.

| Resource | macOS aarch64 / Zig 0.17.0 bound |
| --- | --- |
| Active peers per seed / across both Engine slots | 2 / 4 |
| Pending accept / completion elements per seed | 1 / 3 |
| Per-peer workspace | 1,360,768 bytes |
| Small-piece cache per peer | 1 MiB |
| Large v1 piece Stage per peer, included in workspace | 147,968 bytes plus bounded Stage state |
| Anonymous stage descriptors / temporary payload across both seed slots | At most 4 / 256 MiB, macOS/Linux |
| Wire frame per peer | 32,774 bytes, preserving the wire codec extension limit |
| Metadata parser per peer | 2048 nodes, covering the 4096-byte handshake limit |
| Metadata output per peer | 16,640 bytes |
| Shared startup/peer scratch | max(65,536 nodes, two peer workspaces) |
| Entire seed service workspace, including later DHT announcer | 3,800,320 bytes |
| Entire Engine structure | 29,764,800 bytes |
| Existing core workers / task pool | 16 workers, 32 × 4096-byte slots |

The seed workspace previously reserved 4,278,408 bytes. The new shared-phase
layout reduces this structure by 1,114,368 bytes while supporting two peers.
The concurrency change did not enlarge Engine reservation at its milestone.
The current Engine structure, including later TLS, automatic seeding and native
v1 large-piece state, reserves 29,764,800 bytes. The current seed service reserves
3,800,320 bytes because its startup parser overlay still dominates. These are measured structure capacities, not RSS, allocation
traces or throughput/CPU/latency benchmark results. JS heaps, bindings and kernel
sockets remain separate budgets.

## Evidence and remaining scope

Four independent real-process Zig cases hold both connections open while checking
metadata IDs 7/9 and independent quotas, a third connection waiting then reusing
a slot, 64 exact pipelined responses from alternating piece caches, and a fatal
source corruption after the other peer has already returned a valid block. A
separate deterministic test injects a fatal during final cancellation after one
worker succeeds. A dense 4095-byte handshake exercises the full per-peer parser.

Actual Bun and Node SDK runners check a silent first peer while the second
progresses, independent metadata state, exact aggregate upload bytes, a third
waiting peer, hostile-peer isolation, pause with two active clients, and both
Engine slots simultaneously serving four clients. The common snapshot decoder
now accepts two active connections and rejects three. Existing IPv4/IPv6 seed
scenarios remain in the global suite; the new concurrent fixtures run on IPv4.

The download path now also serves verified blocks on its connected data peers;
see [upload while downloading](download-upload.md). Automatic download-to-seed transition,
partial-source seeding, endgame, seeder PEX, v2/hybrid, uTP, WebRTC or
browser seeding remain unfinished. Full Tofu migration and comparative benchmarks remain pending.
Bun FFI and backend dispatch remain owned by the external SDK author; current
Bun tests use the shared Node-API bridge and do not prove FFI restoration.

Explicit-bootstrap DHT seeding publication is now available; see [DHT seeding](dht-seeding.md).

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
