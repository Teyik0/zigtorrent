# Receiving piece withdrawals

The public native v1 swarm downloader advertises lt_donthave with local extension
ID 3. This implements the receiver path of [BEP 54](https://www.bittorrent.org/beps/bep_0054.html),
whose official status remains Draft. No sender implementation or full BEP 54
compliance is claimed. No implementation source was copied.

## Negotiation and input validation

The local BEP 10 mapping is lt_donthave=3, ut_pex=2, ut_metadata=0 during public
data transfer. Extension mappings are directional: the remote peer can send a
withdrawal using our ID 3 even if it never advertises its own receive mapping.
Its advertised ID, if any, describes the opposite direction. The shared extension
codec preserves additive updates, disabling and collision checks for all three
known names. Canonical encoding places lt_donthave before ut_metadata and ut_pex.

A withdrawal payload must contain exactly four bytes: one unsigned big-endian
piece index below the torrent's piece count. Invalid lengths and indices are
retryable peer failures; the offending connection closes while another candidate
can continue. Unknown extension IDs retain their existing ignore behavior.

## Availability, requests and leases

Under the scheduler mutex, the inventory clears only the sender's piece bit,
decrements its rarity count and owned/shared summaries, and advances generation.
Repeated withdrawals for an already absent piece are idempotent. Generation
exhaustion and invalid internal counter state fail before mutation. The peer's
private availability bitmap then clears the same bit.

Fast Extension is not negotiated by this downloader. Consequently pending block
requests for the withdrawn piece are silently cancelled, as required by the
non-Fast receiver rule. Requests for other pieces and choke/interest state are
preserved. An active assembler for this piece is discarded and its exclusive
lease released; another peer may claim it on its next poll. Blocks arriving late
without a matching pending request are ignored. No partial bytes from that
assembler are written. A subsequent HAVE may restore availability.

Previously verified local data remains valid and available for upload. The local
verified bitmap and completion count do not change on a remote withdrawal.
Streaming priority still precedes rarest-first for later claims. Inventory
generation and unfinished-lease release invalidate cached rarity proofs.

## Bounds and validation

No queue, buffer, pool or connection limit increases. Withdrawal processing scans
at most the eight pending requests of the sending worker; inventory changes are
constant-time. The four-byte input is borrowed from the bounded wire receiver.
Extension.State uses its existing struct padding for the additional identifier;
structural memory audits must be consulted independently of process RSS.

Unit tests cover additive/remapped/disabled identifiers, canonical encoding,
collisions, transactional rollback, selective cancellation, late responses,
HAVE recovery, rarity summaries and generation exhaustion. The existing bounded
inventory model fuzzer now includes withdrawal transitions. Extension fuzzing
now round-trips generated three-extension handshakes as well as hostile bytes.

Seven independent process cases exercise real IPv4 and IPv6 TCP connections,
no remote mapping, a different remote ID, active withdrawal after a first block,
a late block, sibling retry, malformed lengths and an out-of-range index.
Synchronization uses bounded protocol acknowledgements and events, without
sleep-based scheduling. These scenarios run through zig build test. The shared
Bun/Node SDK fixture additionally confirms withdrawal acknowledgement before
unchoking the primary peer and checks the resulting exact piece order.
It changes no binding or dispatch file.

## Remaining limits

The extension is advertised only by the public concurrent data downloader.
Private torrents retain their current extension-disabled policy. Direct fetch,
metadata resolution and the persistent seeder do not advertise this receiver.
There is no outgoing withdrawal, local piece eviction, Fast reject-request
handling, browser network path or complete Tofu replacement. No network
performance improvement is inferred from the withdrawal tests.
