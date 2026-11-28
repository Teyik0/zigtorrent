# Native v2 magnets and bounded discovery

The existing SDK `start({ magnet, output_path, ... })` now accepts pure-v2 `btmh`
magnets with literal or DNS TCP peers, UDP/HTTP trackers, restricted HTTPS
trackers with explicit trust, and optional explicit-bootstrap DHT discovery.
The CLI uses that same Engine path:

```sh
zig build sdk -j1
zig-out/bin/zigtorrent magnet-v2 'magnet:?xt=urn:btmh:1220FULL_SHA256_HEX&x.pe=127.0.0.1:6881' output-directory 30000
zig-out/bin/zigtorrent magnet-v2-resume 'magnet:?xt=urn:btmh:1220FULL_SHA256_HEX&x.pe=127.0.0.1:6881' output-directory 30000
bun sdk/examples/download.ts 'magnet:?xt=urn:btmh:1220FULL_SHA256_HEX&x.pe=127.0.0.1:6881' output-directory
```

The existing asynchronous Promise<Result<T>> interface, handles, two-slot capacity,
metadata(), read(), prioritize(), pause/resume/remove/close remain the API. V1 and
complete-metainfo start_v2 retain their existing admission and transfer paths.
The browser/WASM target remains an inspector and Bun still uses the externally
owned Node-API bridge until its FFI restoration; no FFI performance is inferred.

## Verified pipeline

The resolver fetches the raw info through BEP9, verifies its complete32byte SHA256,
parses the pure-v2 tree and plans external layers. The planner sorts/deduplicates
roots in flat records, checks wrapper/hash capacity, and rejects inconsistent
shared-root lengths. The resolver also accounts for the outer dictionary's extra
Bencode nodes and nesting before requesting layers. No missing hashes are treated
as trusted or silently synthesized into metadata.

For each required layer, the client sends one hash request at a time, in aligned
power-of-two batches up to512hashes. It requests sufficient sibling proof to reach
the file root and validates every request field against the exact pending request,
including the root. Merkle/padding verification precedes copying actual hashes to
the layer buffer. Invalid, refused, unsolicited or mismatched responses fail.
8192frames bound the exchange; hash requests do not require an unchoke. A plan with
no external layers opens no hash connection.

The builder then emits a canonical complete .torrent into separate caller memory,
preserving the exact raw info bytes, and verifies its SHA256/layers again. A final
strict parse supplies the existing v2 downloader. It writes only verified pieces,
retains the existing eight-block pipeline and completes after disk sync. Depending
on required work, a fresh transfer uses metadata, hash and data connections in
sequence; none remain active after completion. The actual complete metainfo and
file catalogue stay owned by the slot for later reads.

## Bounds, timeouts and lifecycle

| Resource | Bound / measured reservation |
| --- | --- |
| Unique peer addresses / tracker URLs | 64 /16, deduplicated |
| Resolver addresses / configured DNS servers | 16 /3 |
| URI / raw info / completed metainfo | 65536bytes /1MiB /1MiB |
| Files / paths / Bencode nodes | 64 /4096 /65536 |
| Layer descriptors / layer bytes | 64 /1MiB |
| Hash frame / pending requests | 18037bytes /1 |
| Metadata frames / hash frames | 4096 /8192 |
| Native piece size / piece count | 16KiB..64MiB on macOS/Linux /65536 |
| Resolver workspace | 6382328bytes, preallocated |
| Included BEP9 workspace | 4227144bytes |
| Data workspace | 1512944bytes, preallocated |
| Complete v2 magnet workspace | 9043024bytes, preallocated |
| Engine including two slots/runtime and automatic seeding | 29764800 bytes |

Resolver, discovery, lifecycle, DHT and data workspaces fit the existing slot
union (whose current v1 member is10087376bytes). The bounded cache/source state changes
the complete Engine reservation. Requested worker stacks and task pool remain
unchanged. These are structural budgets, not RSS or allocation tracing, and do not
bound JS/browser/kernel internals. The current [I/O audit](io-runtime-audit.json)
prints all three v2 workspace sizes separately. Source, raw-info, layer and
hydrated-metainfo buffers stay1MiB. Browser transfers and legacy portable helper
admissions stay1MiB per piece. V2/hybrid downloads retain one anonymous Stage
per slot: at most two retained Stage descriptors/128MiB of temporary payload
across two slots, excluding transient directory handles, page cache and final files.

A single absolute execution deadline covers metadata, hashes and data. Each
resolution candidate is limited by source_timeout_ms and the remaining global
budget. Data peer_timeout_ms is an idle read/write/connect bound refreshed per
actual operation, always capped by that absolute deadline; it is not a total
file-download limit. The direct complete-metainfo path defaults to its previous
global-only behavior. Disk/kernel calls retain their documented preemption limits.

The worker publishes the catalogue with release/acquire ordering only after full
resolution. Earlier metadata/read/prioritize calls return MetadataNotReady. Pause
joins the worker; after successful resolution, resume uses the cached catalogue
without BEP9 or layer requests, then revalidates disk. Storage is closed/reset only
after the previous worker joins. Fresh process resume must resolve again: there
is no persistent v2 metadata/session cache on disk yet. Completion errors retain
the native cause; the direct Zig completion(handle) method avoids string parsing
when the CLI reports a failure.

## Actual scope and evidence

Resolution tries explicit peers, then configured trackers, then optional DHT.
DNS resolution shares the bounded native resolver. Tracker and DHT discovery use
the first20bytes of SHA256, while metadata authentication always checks all32bytes.
One peer identity is shared by tracker, metadata, layer and data exchanges for a
worker lifetime; resuming starts a new identity. Queried trackers run the existing
started/periodic/completed/stopped lifecycle and payload counters. Completion is
announced only after data files sync. Cached resume replays previously queried
trackers without requesting metadata/layers again. Configured trackers after a
successful explicit source are not necessarily contacted.

DHT remains a read-only bounded lookup through an explicit bootstrap, without a
routing server or publication for v2. A private flag authenticated in metadata
rejects a DHT-configured transfer before layer/data requests. If discovering the
metadata itself required DHT, the flag was not known before that lookup. There is
no complete BEP27 source-provenance or tracker-switching implementation; this
policy must not be described as full private-torrent compliance.

The chosen source supplies data; data-peer failure does not yet switch to another
source while live readers retain storage. HTTPS requires the restricted TLS1.3
Ed25519 profile and an explicit DER root through the SDK/native options; the CLI
magnet commands have no trust-root argument. No OS trust-store fallback exists.
The CLI accepts an optional literal DHT bootstrap after timeout. Consistent hybrid dual magnets now use this v2 route with both identifiers and
piece hashes checked; btih-only hybrid metadata/layer bootstrap now works through the legacy driver
with SHA1 discovery and retained authenticated catalogue; simultaneous dual-swarm
announcements remain absent.
Once hydrated, hybrid data may retry an initial v2 handshake with SHA1. Initial so selection now works through [file selection](v2-file-selection.md);
dynamic selection, PEX, multiple v2 data peers and browser transfers remain open. Complete pure-v2
metainfo supports [native seeding](v2-seeding.md); complete downloads can now opt into
[same-handle automatic seeding](native-auto-seeding.md). No full BEP52/BEP9 or complete Tofu
replacement claim is made.

Independent process tests cover fallback, fresh transfer, repair-only resume,
corrupt/mismatched/refused proofs with no output creation and a deadline shared
across delayed metadata and hashes. Bun and Node tests exercise the same start()
route, exact files/catalogue/counters, gated verified live reads and range priority, pause after resolution with a fourth data-only
connection proving cache reuse, corrupt proof failures and idle timeout. A fragmenting
peer sends a frame over more than100ms while delivering data every20ms; this passes
with a100ms peer timeout, whereas a silent peer fails before the5second global limit.
Native unit/fuzz tests cover pagination beyond512hashes, padding, buffer aliasing,
source ownership, capacity, stale handles, node/depth limits and layer-plan mutation.
See [native reference interoperability](interoperability-v2.md) for actual libtorrent
CLI/SDK evidence; this is not a speed/CPU/RSS comparison.

New independent CLI fixtures cover localhost, tracker-only UDP/HTTP and
bootstrap-only DHT. Bun/Node discovery fixtures additionally check tracker fallback,
stable peer identity/key/port, the exact20byte discovery hash, read-only DHT,
verified streaming, payload counters, cached pause/resume, and explicit-private
rejection before any layer/data/DHT request. They validate exact files before
acknowledging completed. The HTTPS fixture additionally verifies the full v2 lifecycle and rejects an
incorrect root before HTTP, peer requests or storage creation, under Bun and
Node. It uses an IP SAN and the restricted TLS1.3/AES128GCM/X25519/Ed25519
profile; UDP/HTTP fixtures exercise localhost DNS separately.

See [hybrid validation and transport limits](hybrid-torrents.md) for the subsequent
dual-hash extension, virtual padding and extended SDK metadata.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
