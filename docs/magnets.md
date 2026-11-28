# Magnet links and current native resolution

The bounded parser follows the [BEP 9 URI fields](https://www.bittorrent.org/beps/bep_0009.html).
The [WebTorrent magnet-uri implementation](https://github.com/webtorrent/magnet-uri)
was also inspected for compatibility context; no implementation was copied and no
dependency was introduced. This milestone does not claim complete magnet or BEP 9
support.

## Use

```
zig build
zig-out/bin/zigtorrent magnet 'magnet:?xt=urn:btih:<40-hex-or-32-base32-hash>&x.pe=127.0.0.1:6881' new-file
zig-out/bin/zigtorrent magnet-resume 'magnet:?xt=urn:btih:<hash>&x.pe=127.0.0.1:6881' existing-file
zig build test-magnet
zig build test-magnet-network
```

The peer must provide BEP 9 metadata and v1 TCP data. ZigTorrent seed now serves
verified metadata; use a connection limit of 2 for the current two-connection
magnet workflow:

```
zig-out/bin/zigtorrent seed data.torrent 127.0.0.1:6881 source-file 30000 2
```

The resolver connects once for
metadata, closes that connection, then opens a data connection, keeping the same
peer ID throughout all attempts. Connection reuse and fewer round trips remain
future work; no performance advantage is claimed.

The display name is not used as a filesystem path. The output path comes from the
caller. Metadata is checked against the magnet hash, admitted through the complete
v1 schema/path/piece validation, then downloaded into an exclusively-created file.
Trackerless metainfo is accepted with an empty announce span. The raw info parser
borrows verified bytes directly, without wrapping/copying a .torrent container.

The downloader tries the metadata donor first, then other supplied peers. A peer
failure keeps verified disk pieces for the next peer. Resource/storage failures
and cancellation propagate without retry. Resume requires an existing file, does
not truncate it, rehashes its pieces and requests only missing/corrupt ones. An
already-complete file is synced without a data connection. Success is printed only
after file sync; this is not a claim of transactional writes on disk failure.

## Parsing and admission

The parser recognizes case-insensitive magnet schemes, hex/base32 v1 hashes,
SHA-256 tagged multihashes and hybrid exact topics. Equivalent repeated topics are
allowed; conflicting hashes fail. All parameters, including unknown ones, remain
in a flat caller-provided array. Unescaped keys/values borrow the original URI;
percent-escaped fields use caller storage. Raw plus signs become spaces only in
the display name; encoded literal plus signs remain plus signs. Invalid escapes,
NUL, invalid UTF-8, absent/unsupported exact topics and capacity exhaustion fail
explicitly. Query fragments are excluded from parameter parsing.

Recognizing a v2/hybrid magnet does not enable its transfer: native admission
returns UnsupportedFormat. The resolver accepts literal or ASCII/punycode hostname
x.pe endpoints, rejects port zero and deduplicates resulting IP addresses. It also
queries bounded UDP tr URLs, retaining their path/query in URLData. Default native
name resolution uses localhost, /etc/hosts and /etc/resolv.conf; a DNS ip:port may
be supplied as the final CLI argument after timeout-ms. Unsupported HTTPS/WS(S)
trackers are skipped when usable sources exist; with no usable source admission
fails explicitly. Explicit-bootstrap read-only DHT is now available through
magnet-dht/magnet-dht-resume and the SDK dht_bootstrap option; see
[DHT lookup](dht-lookup.md). Webseed/exact-source fetching remains absent.
See [tracker/DNS discovery](tracker-discovery.md) for budgets and platform limits.
Initial file selection via so now filters wanted pieces and preserves excluded
paths, with verified boundary bytes retained in a sidecar. See
[file selection](file-selection.md) for syntax, resume and limits.
Multi-file v1 transfer and native SDK engine operations are implemented with a
fixed 64-file table. Browser engine operations remain absent.

## Budgets and evidence

URI at most 65,536 bytes and 256 parameters; at most 65,536 decoded bytes supplied
by the caller. At most 64 peer endpoints, 16 UDP tracker URLs and 64 unique discovered IP addresses. The CLI preallocates
those buffers, the metadata workspace (1 MiB bytes, 64 receipt markers, 65,536
nodes, bounded frame), 4096 file records, 16,384 path spans and the existing
single-file transfer workspace before networking. No new allocator use occurs
after setup. Parsed spans require the source and decoded buffers to remain alive.

Metadata resolution has one TCP connection and one metadata request active at
a time. The data phase uses up to two peers with eight pending block requests
each; see [request pipeline](request-pipeline.md). TCP supplies transport
flow/congestion control. A single absolute network deadline spans metadata and
data attempts, with a shorter per-peer cap. Metadata retains its 4096-frame work
budget. There is no peer/request queue that grows with incoming traffic. Core
storage is separate from the existing bounded I/O task pool and OS socket buffers;
no claim is made to bound kernel allocations or JS/browser memory.

Fourteen scripted-peer TCP tests cover hex/lowercase base32, percent-escaped peers,
deduplication, metadata failover, data failover retaining verified pieces, partial
and complete resume, missing/existing output protection, corrupted metadata,
semantic admission after a valid hash, v2 info rejection and unsupported source/
selection requirements. Unit tests exercise conflicting/unsupported hashes,
escapes, borrowed spans, hybrid/v2 identification, parser and peer capacities.
The bounded URI fuzz completed 5188 runs. These tests are not third-party-client
interoperability certification or a comparative benchmark.


## Native metadata serving

`peer/metadata_service.zig` verifies the whole info dictionary's SHA-1 and canonical
Bencode before construction. Its borrowed source must stay alive and immutable.
`Torrent.info` and the checked `info_bytes` accessor preserve the raw info span
without reparsing a synthetic container. The seeder checks the complete data file
before listening, as before, and verifies each uncached data piece before sending.

The service advertises local ID 1. Replies use each peer's advertised remote ID;
updates/disabling are handled independently on each connection. Unknown metadata
message kinds/extension IDs are ignored within resource bounds. Requests without
a response mapping fail explicitly. Out-of-range requests receive matching reject
messages. Per connection, at most four times the metadata block count are admitted
as response-generating requests; afterward all requests get reject. The counter
saturates at zero, and output-capacity failures do not consume it.

The metadata output buffer is separate from each verified data-piece cache. The
seeder serves up to two peers concurrently with private negotiated IDs and quotas.
Finite CLI sessions retain their default one total connection and global deadline;
persistent SDK sessions isolate peer faults and keep accepting until canceled.
See [concurrent seeding](concurrent-seeding.md) for current behavior and tests.

Each peer reserves a 1 MiB cache, 32,774-byte frame, two 8192-byte bitfields,
2048 Bencode nodes and 16,640-byte metadata output. Current native v1 seeding
also includes a147,968-byte Stage workspace per peer and bounded optional Stage
state for authenticated anonymous caches of pieces up to64MiB on macOS/Linux.
Four active seed peers across both Engine slots permit at most four retained
Stage descriptors/256MiB of temporary payload, excluding final data, page cache
and transient directory handles. Native v2/hybrid now also supports64MiB pieces,
with a1,622,912-byte peer workspace and the same seeding Stage file bound. Browser
transfers and legacy portable helper admissions remain1MiB.
The 65,536 startup validation
nodes share an aligned region with both active peer workspaces after initialization.
Constructors retain byte slices into pinned metainfo, not startup node references.
serve_with_workspace accepts preallocated caller storage; serve uses bounded
main-thread stack storage. The I/O pool and OS socket memory have separate budgets.


The absolute deadline is checked before every incoming frame, including when
socket input stays continuously ready. This bounds the active window without a
fixed lifetime frame quota that would cap legitimate long transfers. Metadata's
small per-connection response quota remains separate from data traffic. The
increased workspace storage is not described as a measured performance gain.

Thirteen real TCP tests cover exact bytes, multi-block/tail handling, per-peer IDs
and updates, reject/quota behavior, shared-cache integrity, unknown message kinds,
missing negotiation, sequential identity/state reset, connection capacity, deadline under continuous ready-message flood, and
both download and resume by magnet between two Zig processes. The pure service
has four tests including a bounded 32-message fuzz stream; 5309 fuzz runs passed.
No WebRTC or third-party interoperability claim follows from these local tests.

Plain HTTP trackers were subsequently implemented for native discovery and
download/seeding lifecycle; see [HTTP tracker capabilities](http-trackers.md).
