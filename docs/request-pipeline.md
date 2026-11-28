# Bounded data request pipeline

The native direct TCP and two-peer swarm download paths now issue up to eight
outstanding block requests per peer, within one exclusively owned piece. This
implements a bounded subset of the pipelining behavior described in
[BEP 3](https://www.bittorrent.org/beps/bep_0003.html); it is not a claim of full
protocol compliance or measured performance improvement.

`src/peer/request_window.zig` chooses missing blocks that are not already pending.
It fills caller-provided request storage without allocation. `Channel.send_requests`
encodes the complete batch before writing it: eight 17-byte request frames fit in
136 bytes. Short output storage fails before any network write. Partial socket
writes remain possible and are handled normally.

The peer state accepts only exact pending piece/offset/length tuples. The assembler
retains blocks received in any order and hashes the entire piece before writing.
Duplicate or unsolicited blocks do not replace previously accepted bytes. A choke
clears pending requests, while already received blocks remain assembled; after
unchoke only missing blocks are requested. A late response matching a reissued
request still goes through the normal full-piece integrity check.

Before filling a window, expiry of any pending request returns Timeout rather
than issuing replacements on that connection. The caller closes the connection;
the swarm releases its uncommitted piece lease for another worker. The swarm also
has a bounded per-piece deadline and global network deadline. Request expiry is
checked when filling the window, not a separate timer for each pending block.

## Bounds and memory

| Resource | Limit |
| --- | --- |
| Pending requests per data peer | 8 |
| Requested block payload per peer | At most 128 KiB |
| Concurrent native download peers | 2 per torrent, 4 across both Engine slots |
| Outstanding data requests across Engine download slots | At most 32 |
| Local temporary request batch | 8 fixed request values |
| Engine structure increase from serial-request two-peer version | 896 bytes |

The fixed pending arrays grow inside existing preallocated workspaces. No new
worker, heap allocation, piece cache or task-pool slot is introduced. These bounds
do not control kernel buffers, remote peers or JavaScript runtime allocations.
With current TLS, automatic seeding and native v1 large-piece state, the audit records
Engine29,764,800 bytes and per-peer workspace1,606,816 bytes on
macOS aarch64 / Zig 0.17.0. They are structure sizes, not RSS measurements.

## Verification and remaining limits

Virtual-clock tests check full and partial expiration without a ninth request or
retransmission; unit tests cover eight-slot saturation, short final blocks,
reverse responses, duplicates, choke and caller capacity. Real-process tests run
both CLI fetch and get against an independent TCP peer that sends no data until
it receives eight unique requests. It returns them in reverse order, sends an
altered duplicate, exercises choke/late-block recovery and a seven-byte final
block, and checks that final hash corruption writes no unverified piece.

The common SDK fixture exercises a greater-than-eight-block piece on the native
Bun/Node paths. The existing stalled-peer fixture consumes its complete initial
window without answering and still checks timeout, lease reuse and exact output.
Partial-frame EOF and reset both retain the TruncatedFrame diagnostic.

There is no adaptive window, rarest-first, endgame duplication, BEP 6 fast extension,
BEP 10 reqq negotiation, uTP or WebRTC congestion control. BEP 9 metadata retrieval
still uses one outstanding request. Seeding now serves up to two peers with independent caches and metadata state.
Comparative throughput, CPU, latency and memory benchmarks remain outstanding.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
