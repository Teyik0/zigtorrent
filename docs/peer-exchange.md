# Bounded native peer exchange

This document records the v1 PEX milestone. Its measured resource table is
historical; current budgets are maintained in [the SDK contract](native-sdk-engine.md).
The incoming v2/hybrid extension is tracked separately in
[the v2 PEX plan](native-v2-pex-plan.md).

The native v1 downloader now receives ut_pex announcements and schedules their
TCP endpoints during an active data transfer. This implements part of
[BEP 11](https://www.bittorrent.org/beps/bep_0011.html), using the directional
extension IDs from [BEP 10](https://www.bittorrent.org/beps/bep_0010.html).
The public data phase also publishes established outbound connections with
batched added/dropped updates. Seeder exchange and metadata-phase PEX remain
absent; full BEP 11 compliance is not claimed.

## Working behavior

No SDK option or request-format change is required. CLI get and magnet downloads,
and the native SDK start path, use the shared swarm implementation. Existing
explicit peers, trackers and optional DHT still bootstrap the first connection.
PEX cannot discover a swarm from an infohash alone.

Only the data phase of a verified public torrent advertises ut_pex, with local
receive ID 2 and ut_metadata disabled. Metadata acquisition does not advertise
PEX: a bare magnet cannot reveal whether the torrent is private. Known-private
data transfers do not advertise extension support or accept PEX. A forced
extended message without negotiated support fails that peer with UnexpectedExtension.
These guards do not establish complete private-tracker provenance or full
[BEP 27](https://www.bittorrent.org/beps/bep_0027.html) compliance.

The remote peer may advertise a different PEX ID; received messages must still
use our local ID 2. Mapping updates are additive, allow disabling and swaps, and
reject collisions with retained known extensions transactionally. Data handshake
support is independent of metadata exchange, including when the remote advertises
ut_metadata but not PEX. The existing bitfield/data request path remains active.

A new queued address wakes the transfer manager immediately. If one of its two
worker slots is free, it connects while the announcing peer remains connected.
If both are occupied, the candidate waits for a slot. Piece hashing, range
priority, resume revalidation, disk writes and sync-before-complete retain their
existing contracts. PEX does not authorize unverified bytes to reach storage.

## Outgoing connection publication

Two fixed live records track only TCP connections whose classic handshake has
succeeded with the expected infohash. A queued, connecting, refused, bad-hash or
incomplete-handshake endpoint is never published. The registry entry is cleared
after the worker closes its socket. Each recipient sees only the other live
endpoint, excluding its own canonical address as well as its worker slot.
Contacts are advertised with reachable/outgoing flag 0x10. Seed, encryption,
uTP and holepunch capabilities are not inferred or advertised.

Outgoing messages use the remote peer's current nonzero ut_pex ID. A peer that
has not negotiated PEX receives none. The first useful delta can be sent as soon
as another eligible connection exists. Later updates are limited to one per
60,000 ms, measured from successful write completion. Each recipient owns an
independent copied snapshot and timer; ID remapping or disabling does not reset
that timer. When PEX is reenabled, the next eligible update reconciles its last
advertised set with current connections.

The publisher computes endpoint differences, batches additions with drops and
elides transient reconnects of the same endpoint. An endpoint is never added
and dropped in one message, and unchanged/empty diffs produce no packet.
Disconnecting the final other contact produces a drop-only update when due.
The prepared payload uses caller storage. State and timer are committed only
after the complete network write succeeds; a failed write does not consume its
update. The write still obeys the connection/global deadline.

Private torrents never enter the live publication registry. A local endpoint is
not sent to a public recipient. IPv4-mapped IPv6 endpoints are canonicalized to
IPv4 before eligibility and privacy checks; other invalid/nonencodable endpoints
are omitted from publication without failing an otherwise usable data connection.
Mapped variants of the recipient's address are excluded as self endpoints.
Incoming compact messages retain their stricter rejection of mapped IPv6 values.

The current native download execution deadline remains at most 60 seconds.
Consequently long-lived minute-boundary drops and replacements are validated
with the real publisher state machine under a virtual clock, not claimed as a
multi-minute public-network result. Real process tests hold two peers connected
until both observe their first publication, then verify exact transferred data.
No recent-disconnected-contact exemption or persistent publication history is
implemented; closing the recipient connection ends its publication state.

## Validation, admission and backpressure

The codec validates the complete borrowed message before admission. It accepts
IPv4 added/dropped (six-byte contacts), IPv6 added6/dropped6 (18-byte contacts)
and optional per-address flag strings. Unknown dictionary fields are ignored;
at least one contact-list field must be present. Empty lists are valid. Bad
lengths/types/flags, duplicate endpoints and add/drop conflicts reject the whole
message. Reserved flag bits are preserved without claiming their capabilities.
The first message allows up to 64 added and 64 dropped contacts across both
families; later messages allow 50 of each. The initial bound of 64 is local
resource policy, not a protocol-wide initial limit.

A peer may submit at most one accepted PEX message per 60,000 ms, including empty
updates. Invalid messages and excessive frequency fail that peer; other healthy
workers may continue. A source can contribute at most 16 new lifetime candidates;
the whole pool allows at most 64 PEX candidates and 128 candidates including
initial sources per swarm attempt. Capacity errors reject an entire update,
without partial scheduling. Global pool exhaustion is an explicit fatal
TooManyPexPeers; per-source quota errors are isolated to that source connection.

Initial explicit/tracker endpoints retain exact endpoint deduplication. Among
PEX candidates, alternative ports on an already recorded IP do not consume more
slots. A repeat of an already known endpoint is a no-op. Indices and attempt
history are never recycled within the attempt, even after a drop or failed
connection. Later discovery batches can start a new bounded swarm attempt;
all attempts still share the execution's outer deadline.

A dropped entry can retire only a queued candidate introduced by that announcing
source. It cannot delete another source's candidate, revoke an initial endpoint
or disconnect an active peer. The next candidate always refers to a stable flat
record. This is an admission queue, not a persistent swarm routing database.

Unspecified/multicast/broadcast and IPv4-mapped IPv6 endpoints are rejected.
Additionally a public source cannot introduce loopback, private, shared-address
or link-local destinations. Local sources can still introduce local addresses.
The rule applies across address families, including exact IPv6 loopback handling.
A forbidden destination rolls back the update. This follows the security policy
also present in [libtorrent's PEX implementation](https://github.com/arvidn/libtorrent/blob/RC_2_0/src/ut_pex.cpp),
without importing or translating its source code. This is not a complete network
sandbox, subnet diversity policy or implementation of BEP 40 canonical priority.

## Resource budget

Measured by zig build audit-io -j1 on macOS aarch64 / Zig 0.17.0:

| Resource | Bound |
| --- | --- |
| Candidate records / active data connections | 128 / 2 per attempt |
| PEX candidates / new candidates per source | 64 / 16 lifetime |
| Candidate pool | 5124 bytes |
| PEX payload | 4096 bytes |
| Extension parser per peer | 2048 nodes, 98,304 bytes |
| Per-peer data workspace | 1,606,816 bytes |
| Swarm workspace | 4,515,864 bytes |
| Magnet workspace per Engine slot | 10,087,376 bytes |
| Entire Engine structure | 29,764,800 bytes |
| Completion queue | Two worker results plus one coalesced discovery notice |
| Live publication snapshot | 80 bytes, two contacts in the transfer control stack |
| Per-peer publisher state | 96 bytes in each worker stack |
| Outgoing PEX payload scratch | 256 bytes per active publish call |

At the incoming PEX milestone, Engine reservation increased by 403,456 bytes
over DHT seeding; the current totals also include download upload storage.
Outgoing publication itself does not grow Engine or peer workspaces. The current
totals above include the later [upload-while-downloading cache](download-upload.md). Its fixed state
and payload scratch use the existing preallocated worker stacks. There is no
additional worker or per-PEX I/O task. Candidate mutation and piece
leases share a short mutex. Notifications coalesce while pending; their queue
has room for both worker completions during cancellation. No peer-owned borrowed
slice survives its receive-buffer reuse: only validated endpoint/flag values are
copied into the pool. All arrays are reserved before transfer work; no heap fallback,
recursive traversal or unbounded connection queue is introduced.

The existing core worker count, requested stacks, task pool, ABI result capacity
and async bridge request/result budgets remain unchanged. These structure sizes
exclude JS heaps, binding metadata, kernel buffers and runtime internals; they
are neither RSS nor proof of a measured performance improvement.

## ABI, tests and remaining scope

The SDK keeps the same methods, ZTE1 request formats and ZTS5 snapshots. Appended
error codes 124–130 are PexNotNegotiated, PexInvalidMessage, PexRateLimited,
PexSourceCapacityExceeded, PexInvalidHandshake, TooManyPexPeers and
PexForbiddenAddress. Numeric codes already assigned are unchanged. Peer-side
codec/parser failures normalize to PexInvalidMessage; codec unit tests retain
specific parse diagnostics. Existing SDK result/error ownership is preserved.

Eight independent Zig process scenarios cover immediate replacement through
IPv4/IPv6, malformed flags, missing negotiation, frequency, atomic source quota
and private transfer/forced-extension behavior. Reserved target listeners prove
that rejected messages do not initiate a connection. Actual Bun/Node runners
add metadata-to-PEX-to-data transfer with exact bytes and final complete state,
a typed failure with no target connection, private transfer and two active PEX
downloads followed by pause and closure of four sockets. These are scripted local
peers, not third-party or public-swarm interoperability results.

Codec and admission tests cover truncation, exhaustion, combined family limits,
flags, transactional drops, source ownership, address scope and hostile state
sequences. Reproduce separate fuzz targets with zig build test-pex-codec -j1
--fuzz=10000 and zig build test-pex-candidates -j1 --fuzz=10000. A deterministic
queue test fills one coalesced notice and both worker completions before draining.
Legacy SDK fixtures now distinguish data extension negotiation from metadata
negotiation rather than inferring the phase from one classic handshake bit.

Six additional outgoing process scenarios check IPv4/IPv6, peer-specific IDs
9/17, true listening endpoints, flag 0x10, exact complementary-piece transfers,
bad-hash/stalled-handshake exclusion, disabled PEX and private transfers.
Bun/Node fixtures hold the provider's response until the relay observes the
outgoing PEX message, then release data or pause both native slots. Virtual-clock
tests cover the minute boundary, drop-only updates, replacements, failed writes,
clock errors and delayed-write commit time. Separate targets test-pex-encode and
test-pex-publish expose their bounded seeded fuzzing campaigns.

Not delivered here: seeder PEX, PEX during
metadata acquisition, a persistent peer database, BEP 40, uTP/encryption/holepunch
transports implied by flags, or complete private-torrent policy. These omissions
describe this v1 milestone; later v2, persistent seeding and browser work has its
own entries in [the current matrix](bep-matrix.md). Full Tofu replacement remains open.
The external SDK author has finished and the user has released ownership of
Bun FFI, dispatch and node_async.zig to this thread. Current Bun tests select the
direct FFI backend; Node tests select Node-API. The earlier v1 PEX proof used
Node-API under both runtimes.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
