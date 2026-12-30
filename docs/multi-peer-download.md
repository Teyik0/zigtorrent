# Bounded concurrent native download

## Update: N data peers with a shared block picker

The v1 swarm now runs `Options.peers_max` concurrent data peers per torrent
(default 8, hard cap `swarm.peers_capacity = 255`). The single-owner lease plus
helper mailbox model was replaced by `torrent/block_picker.zig`: up to 255
piece slots (scheduler leases) hold per-block states shared by all workers under
the swarm mutex, partial pieces are preferred, new pieces still come from the
scheduler (streams, priorities, observed rarest-first), and endgame duplicates
blocks with cancels sent when another peer writes the block. Smart ban tracks one
contributor per block. Remote `reqq` caps the request queue.

| Resource | Bound |
| --- | --- |
| Data peers per torrent | `peers_max` (1..255, default 8) |
| uTP transport workspaces per torrent | 8, or one per peer with the engine (5,526,992 bytes each) |
| In-memory piece region | 8 MiB; with the engine 512 KiB per peer, at least 64 MiB |
| Piece slots | as many pieces as fit the region, up to 32; up to 255 with the engine |
| Staged slots for pieces above half of the region | 2 |
| Peer workspace | 555,064 bytes, committed only where used |
| Shared transfer workspace | 94,463,312 bytes, committed only where used |

### v2 and hybrid

`v2_download` now uses the same model through `session/v2_swarm.zig`: up to
`Options.peers_max` workers (default 8, cap 255, at most 8 over uTP without the engine),
one shared `block_picker` with per-file block counts, endgame with cancels, remote
`reqq`, Fast negotiation, choker and peer classes on both directions. The primary
worker keeps the earlier candidate, budget and transport-fallback rules; helpers
take queued candidates (direct, live inbox, PEX, discovery). Pieces are verified
against the piece layer (and SHA-1 for hybrid). A failed piece with one
contributor bans it at once; a mixed piece records SHA-256 leaves and asks a v2 peer
for base-layer hashes, checks them against the piece layer and bans only the
contributors of mismatched 16 KiB blocks.

Piece order: deadlines (`piece_deadlines`, stream required/urgent masks, live
window) before priority, partial pieces and rarest; `sequential` replaces rarity
with index order. Endgame adds at most one duplicate request per block,
and only for blocks of a peer whose queue ends late or that went silent. The same
`piece_deadlines` and `sequential` options exist on `swarm.Options`. Each v2 peer
keeps at most `peer_pieces_max` pieces in flight (default: every slot) and
`max_out_request_queue` requests (default 2000, further capped by `reqq`, or by 500 when
a peer announces none). The depth starts at 32 and follows the measured round trip, as on
v1. Each answer renews the deadline of the requests the peer can serve within ten timeouts
at its measured rate, so a peer that slows to a trickle times out. A peer less
than 5 ms away queues at most 128 blocks and opens no new piece while 5 MiB of pieces are held.

Up to three on-demand helpers hash 16 blocks at a time while a piece is still
arriving. In a pure v2 torrent a hashed chunk is written to the file at once and leaves
memory; several chunks can be written at the same time. One chunk per piece always waits for
the Merkle root, and the piece counts, is announced and is served only once that root matches.
Until then its place in the file can hold unverified bytes. Resume data lists only the blocks
already in the file. A hybrid piece stays in memory until its root and its SHA-1 match. Pieces
are kept in memory up to half of the
piece region (32 MiB pieces with the default engine) and use an anonymous stage file
beyond that. In pieces above 1 MiB a mixed failure strikes every contributor instead of
asking for leaf hashes.

| v2 resource | Bound |
| --- | --- |
| v2 workspace | 92,923,520 bytes, committed only where used |
| v2 peer workspace | 408,736 bytes per peer |
| v2 shared picker/arena workspace | 44,926,496 bytes, committed only where used |
| uTP transports | 8, or one per peer with the engine, 5,526,992 bytes each |
| Pending smart-ban hash queries | 4 |

The sections below describe the earlier two-worker milestone.

The get CLI, magnet/magnet-resume CLI and native SDK download path now use two
concurrent TCP data workers per torrent. Direct fetch/resume keep their existing
single-peer contract. There are two Engine slots, so at most four data workers
run across SDK downloads. This is a working bounded downloader, not a complete
swarm engine or a Tofu readiness claim.

## Ownership and integrity

Each worker owns one preallocated piece buffer, availability bitmap, eight pending
requests, assembler, receive cursor and separate receive/transmit buffers. A flat
scheduler grants one exclusive piece lease per worker. It considers the peer's
availability, the current file-range priority window and a circular normal scan.
Leased or verified pieces are excluded. Native selection now follows streaming
priority and observed rarest-first; see [rarest-first](rarest-first.md). Endgame
duplicate requests remain absent.

Only the owning worker assembles and hashes its piece. After successful SHA-1
verification it writes the complete piece positionally into single/multi-file
storage. A short mutex section then commits its bitmap bit and publishes verified
streaming state and counters. No network or disk I/O runs under that mutex.
Concurrent writes target disjoint piece ranges, including file-boundary splits.
The initial resume scan runs once before workers start; every initial bitfield
is copied under the same mutex before being sent.

A peer failure releases its uncommitted lease. A connected healthy worker can
claim it even if it has already finished its other pieces. Idle workers poll
at most every 25 ms and retain partial frames across poll deadlines, so they do
not need a remote keepalive to observe released work. The receive frame and
transmit frame are distinct; sending cannot overwrite a partially read frame.
Each worker now pipelines at most eight 16 KiB block requests within its current
piece. See [request pipeline](request-pipeline.md) for choke, expiry and bounds.

The peer timeout applies to handshake, active piece and unproductive idle
phases, clipped to the global network deadline. A worker waiting for a known
piece leased by another worker retains its connection until that global deadline.
When it claims the released piece it gets a new piece budget, still globally
clipped. This prevents identical connection-start deadlines from discarding the
healthy worker just when another worker fails. A very short total deadline can
still expire before failover finishes.

All data completion cancels and joins remaining workers before disk sync.
A fatal storage/resource error is retained independently of successful worker
results and checked again after final join. No complete state is published
until every file sync succeeds. A deterministic orchestration test injects
NoSpaceLeft during final cancellation to verify that a late fatal cannot be
masked by another worker completing.

## Resource budget and backpressure

Recorded on macOS aarch64 / Zig 0.17.0:

| Resource | Bound |
| --- | --- |
| Data connections per torrent | 2 |
| Engine torrents | 2 |
| In-memory piece scratch per worker | 1 MiB |
| Stage workspace per worker, already included | 147,968 bytes; native v1 pieces up to64MiB |
| Anonymous Stage files across both download slots, including upload caches | At most6 / 384MiB temporary payload, macOS/Linux |
| Peer workspace including scratch/bitmaps/frames | 1,606,816 bytes |
| Shared transfer workspace, both peers/storage/bitmap | 4,515,864 bytes |
| Magnet workspace including metadata/discovery | 10,087,376 bytes per slot |
| Entire Engine including both slots/runtime/read scratch | 29,764,800 bytes |
| Prewarmed I/O workers | 16 requested stacks of 262,144 bytes |
| I/O task pool | 32 fixed 4096-byte slots = 131,072 bytes |

The Engine structure includes 896 bytes added by the request pipeline and
20,224 bytes added by the download tracker lifecycle relative to earlier milestones;
requested core stacks grew from 2 MiB to 4 MiB. The Node bridge's separate task
pool also now reserves 131,072 bytes. These are deliberate capacity costs, not
RSS measurements. No throughput, CPU or latency gain is claimed.

Task completion can be queued slightly before the underlying I/O thread finishes
its epilogue. Replacement worker admission therefore handles temporary task
pressure by waiting in 1 ms cancellable increments, inside the global deadline.
TCP deadline operations reserve their timer before starting connect/accept;
if the second task cannot be reserved, the timer is canceled before a bounded
retry. No partial connection is opened just because deadline capacity was missing.
A fault test rejects two consecutive stream reservations, then verifies one
actual connection and no extra accepted connection. There is no heap fallback
or unbounded command queue. Low-level pool/task saturation remains explicit;
retries that exhaust the operation budget return Timeout.

## Evidence and limits

Eight independent Zig process scenarios verify complementary availability with a
request barrier, a healthy peer finishing without waiting for a silent handshake,
corruption and lease reuse, committed-piece preservation after truncation, a
stalled data owner, hostile frame lengths, disconnects, and frame fragmentation
with 60 ms gaps across the 25 ms polls. Disk contents and request observations
are checked. The fragmentation-specific TCP_NODELAY fixture is skipped on Windows;
this run executed it on macOS. The scheduler has seven tests and bounded fuzzing.

Actual Bun/Node SDK runners also start both native slots, synchronize four failed
initial data handshakes, replace three rejecting candidates and finish from two
complementary peers. They check both files, counters and verified read results.
Two legacy assertions about which peer downloaded which piece were changed to
order-independent coverage. A new deterministic truncation scenario separately
proves that already committed data is not redownloaded.

Metadata resolution remains sequential. Literal explicit endpoints are batched
and tracker replies supply candidate batches; discovery of later named sources
is still lazy. Incoming PEX now replenishes bounded candidates during public data transfer;
see [peer exchange](peer-exchange.md). No periodic tracker/DHT peer replenishment,
DHT server/routing, seeder PEX,
automatic download-to-seed transition, endgame,
v2/hybrid, uTP or WebRTC is delivered by this milestone. Seeding now serves up to two peers
concurrently; see [concurrent seeding](concurrent-seeding.md). The current Bun adapter and its
FFI restoration are owned by the external SDK author. No third-party interoperability or
benchmark result is claimed. See the BEP matrix for the remaining full-project requirements.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
