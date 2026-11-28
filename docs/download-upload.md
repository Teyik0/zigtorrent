# Upload while downloading

The native v1 swarm can now send verified blocks to its connected TCP peers while
other pieces are still downloading. CLI get/magnet and the native SDK start path
share this implementation. This adds working bidirectional data exchange to the
partial [BEP 3 implementation](https://www.bittorrent.org/beps/bep_0003.html);
it is not a full choking-policy or swarm interoperability claim.

## Network behavior

The two existing data connections are bidirectional. When a peer becomes
interested it is unchoked; not-interested returns it to choked state. At most two
upload recipients are therefore active per transfer, sharing the same connections
and deadlines as downloading. Upload activity does not extend a stalled download's
deadline. There is no additional incoming listener or upload worker in this change.
Private torrents reuse their existing admitted connections; full private-tracker
source/provenance policy remains incomplete. Automatic download-to-seed transition remains unfinished: successful completion
still joins these peers and syncs storage before publishing complete.

Initial bitfields include revalidated resumed pieces. After a successful full
piece write and scheduler commit, HAVE messages propagate to every connected
worker, not just the source of that piece. Each worker sends at most eight new
HAVE messages per loop, keeping a private sent bitmap. Unverified bytes and partial
pieces are never advertised or served. The last piece may complete and close the
data session rather than extending its lifetime for seeding.

Incoming requests are validated against piece index, block offset and the 16 KiB
wire limit. A valid upload request still needs interested/unchoked state and a
verified piece bitmap entry. An unavailable request fails that peer with
UploadPieceUnavailable without sending the requested bytes. Another healthy peer
may continue. Requests received while choked or not interested do not upload.
Cancel does not remove any download reservation; upload replies are synchronous
and there is no pending application upload queue. A cancel cannot retract a
response already written to the transport.

## Storage, ownership and integrity

Download assembly and upload use separate memory. The shared cache retains its
1 MiB buffer and adds a 147,968-byte Stage workspace plus bounded Stage state.
Native v1 pieces above 1 MiB use an authenticated anonymous disk cache, capped at
64 MiB on macOS/Linux. Native v2/hybrid pieces now also support64MiB with a
single download Stage and streaming upload/proof scans; browser transfers and
legacy portable helper admissions remain1MiB. The cache is
shared by both workers under a dedicated mutex. The verified bitmap is
checked under the scheduler mutex, which is released before acquiring the upload
mutex. Disk reads/hashing never hold the scheduler lock. The cache is reset before
each swarm attempt and remains independent of concurrent Engine.read scratch.

A cache miss reads the complete requested piece, verifies its expected SHA-1 and
only then marks the cache valid. A short read, file I/O error or hash mismatch
invalidates the attempted load. UploadIntegrityMismatch identifies local source
corruption separately from HashMismatch on incoming peer data. Local integrity
and storage errors remain fatal to the transfer and prevent complete, including
when observed during final worker joins. Network/protocol errors remain isolated
to their peer.

Large-piece cache hits reread only the requested stage blocks, check their
SHA256 checksums captured by the authenticated full-piece scan, and copy from
those same checked bytes. The stage descriptor closes at transfer cleanup.
Small-piece cache hits serve the retained original, already verified bytes. They do not reread
a file modified externally after that load; correct cached bytes remain correct
for the torrent hash. A later cache miss detects changed disk contents. This is
not a guarantee against arbitrary concurrent external file modification.

Before releasing the upload mutex, the requested block is copied into the worker's
own 16 KiB buffer. Encoding and socket writes then use that private block and a
separate frame buffer. Another worker cannot overwrite bytes waiting to be sent,
and a slow recipient does not hold the shared cache lock over network I/O. Both
workers may still wait for a bounded cache load on disk; arbitrary OS stalls have
no wall-clock guarantee.

## Counters, trackers and ABI

Existing ZTS5 fields now expose download-mode uploaded_bytes and active_connections
as well as seed-mode values. Uploaded counts only fully sent piece payloads,
excluding metainfo, protocol frames and partial failed writes. Active connections
count handshaken data peers, at most two; metadata-only connections are not included.
Download mode retains listening=false, bound_address=null and connections_accepted=0.
Peer_errors counts retryable data-peer failures, including connection/protocol
errors and unavailable-piece requests; local fatal errors and cancellation do
not count as peer failures. All fields remain independent atomic observations.

Pause/remove/close joins workers before returning, retaining successful upload
counts and reporting zero active connections. Resume starts a new execution and
resets these counters. Saturated counters produce explicit errors rather than
wrapping. A fully sent block followed by counter exhaustion can fail the execution;
no partial block is counted as a full one.

UDP download tracker announces now read the same uploaded payload counter for
periodic and final events. Downloaded still counts newly verified writes, while
left includes revalidated resumed pieces. Completed remains conditional on final
sync and newly written pieces; the tracker upload counter does not redefine disk
completion. Typed error codes 131/132 append UploadPieceUnavailable and
UploadIntegrityMismatch. SDK methods, request sizes, result layouts and native
backend interfaces are unchanged. Older snapshot formats still decode normally.

## Fixed budgets and verification

Measured by zig build audit-io -j1 on macOS aarch64 / Zig 0.17.0:

| Resource | Bound |
| --- | --- |
| Concurrent data/upload peers per transfer | 2, same sockets/workers |
| Upload cache, shared per attempt | 1,196,680 bytes including metadata |
| Private upload payload per peer | 16,384 bytes |
| Per-peer outgoing frame | 16,397 bytes |
| Per-peer workspace | 1,606,816 bytes |
| Swarm workspace | 4,515,864 bytes |
| Magnet workspace per Engine slot | 10,087,376 bytes |
| Entire Engine structure | 29,764,800 bytes |
| New HAVE messages per worker loop | At most 8 |
| Pending upload application requests | One being processed per peer, no stored queue |

Current per-slot staging permits three anonymous descriptors and up to 192 MiB
of temporary payload: two download workers plus the shared upload cache. Across
two slots this is six descriptors/384 MiB, separate from final files and RAM.
See [large pieces](native-large-pieces.md) for platform and interruption limits.

At the upload milestone, Engine reservation grew by 2,195,520 bytes over outgoing
PEX, or 1,097,760 per swarm. Current totals also include the later rarity inventory. This is a stated memory-capacity increase, not an RSS measurement.
The existing 16 prewarmed workers, requested 16 × 262,144-byte stacks, 32 × 4096-byte
task pool and ABI/bridge payload capacities do not grow. JS heaps, browser resources
and kernel buffers remain separate. No performance improvement is claimed.

Six independent process scenarios check upload before completion, IPv4/IPv6,
resume before new data, HAVE and upload across two peers, unavailable pieces with
no response, and local corruption after HAVE with no invalid PIECE or complete.
Actual Bun/Node runners test an uploaded 16 KiB block before complete, private
transfer, typed unavailable/integrity errors, two peers aggregating 32 KiB and two
simultaneous slots, followed by pause/socket cleanup. Scripted local peers are not
a third-party or public-swarm interoperability result.

Cache tests cover copied-output persistence, eviction, cache hits after external
writes, unverified cache-hit refusal, truncation, cancellation, resource failures,
large/hostile requests and a piece crossing files including an empty file. Reproduce
the separate bounded fuzz target with zig build test-download-upload -j1 --fuzz=10000.
The tracker unit contract checks an upload count beyond 2^53 without truncation.

Remaining work includes an inbound download peer service, persistent seeding after
completion, adaptive/reciprocal choking and optimistic unchokes, fast extensions,
endgame, full file selection, v2/hybrid, WebRTC/uTP and browser storage.
Full Tofu migration and comparative benchmarks remain pending. Bun FFI, backend
dispatch, backend-specific tests and node_async.zig remain owned by the external
SDK author; current Bun runner validation uses the shared Node-API implementation.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
