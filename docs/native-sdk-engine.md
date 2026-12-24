# Bounded native SDK engine

The native SDK downloads and seeds v1/v2/hybrid torrents using bounded TCP/uTP
transports, including magnets and mutable file/range selection. Discovery,
capacity and platform limitations are recorded in the capability matrix. It is not ready to
replace Tofu's complete engine. WASM has a separate, narrower
[direct browser v1 download API](browser-download.md).

## API and artifacts

Build with `zig build sdk -j1`. The unified package is `sdk/`, named
`@zigtorrent/sdk`. `sdk/native/zigtorrent.node` and
`zig-out/lib/zigtorrent.node` contain both the C ABI and the
Node-API exports shared by Node and Bun. The Node bundle is `sdk/dist/node.js`; Bun uses
`sdk/src/bun/index.ts`. No native networking dependency was added.

All public SDK calls return `{ data, error }` with mutually exclusive success and
failure types. All engine factories and methods return `Promise<Result<T, E>>`.
Inspector methods remain synchronous. Error objects expose typed
codes, diagnostic messages and original causes; unrecognized failures use `NativeFailure`.

`create_engine({ native_path? })` selects direct Bun FFI under Bun and Node-API
under Node. Both expose the same typed asynchronous methods.
Explicit factories are `create_bun_engine` and `create_native_engine`.

| Operation | Behavior |
| --- | --- |
| `start({ magnet, torrent?, output_path, resume_existing?, timeout_ms?, peer_timeout_ms?, source_timeout_ms?, dht_bootstrap?, transport? })` | Copies bounded configuration into a free native slot and starts a worker. Optional imported metadata accepts v1/v2/hybrid after identity/layer validation; see [metadata persistence](native-v2-metadata-persistence.md). Returns `Result<number, StartError>`; admission errors appear in `error`. Network and disk failures appear in snapshots. |
| `admit_storage(handle)` | Grants storage access after authenticated metadata when start/start_v2 uses `defer_storage: true`. Pending permission survives pause/resume; removal cancels it. See [storage admission](native-storage-admission.md). |
| `reannounce(handle)` | Queues a coalesced tracker/DHT publisher refresh; observe network counters/errors. Requires an active tracker or DHT publisher. See [manual reannounce](native-tracker-reannounce.md) for discovery limitations. |
| `connect_peer(handle, address)` | Queues a numeric endpoint for active download metadata/data workers; retained across pause/resume. Seed initiation and peer recycling remain separate. See [live download peers](native-live-peers.md). |
| `start_seed({ torrent, source_path, listen_address?, peer_timeout_ms?, connections_limit?, transport?, announce_trackers?, tracker_timeout_ms?, dht_bootstrap?, dht_timeout_ms? })` | Verifies and serves a complete v1/v2/hybrid source; persistent by default, at most two connected peers. See [native seeding](native-seeding.md). |
| `start_v2({ torrent, peer_address, output_path, timeout_ms?, resume_existing?, transport? })` | Copies complete v2/hybrid metainfo into one of the same two native slots; downloads from a literal peer, checks Merkle roots before writing and completes after disk flush. Supports pause/resume/remove/close. See [v2 download](v2-download.md). |
| `snapshot(handle)` | Returns an immutable snapshot with state, phase, piece count, bigint byte counters and an optional error name. A finished worker is joined before its final state is exposed. |
| `availability(handle)` | Returns the global verified bitmap and counters from one owned copy, separate from selected progress; native-only, no implicit flush. See [scope and evidence](native-global-availability.md). |
| `metadata(handle)` | Deeply frozen metadata; v1 may return MetadataNotReady, while v2 returns its owned catalogue immediately with meta_version:2 and full SHA256. See [v2 metadata](sdk-v2-metadata.md). |
| `export_torrent(handle)` | Returns caller-owned authenticated v1/v2/hybrid metainfo for persistence, retaining raw info, complete required layers and known tracker tiers. See [contract and verification](native-v2-metadata-persistence.md). |
| `prioritize(handle, range)` | Replaces one file-range piece window with 16 MiB lookahead within the current selection. Use `reserve_range` for independent readers or ignored files. |
| `reserve_range(handle, range)` / `reservation_snapshot(handle, token)` | Admits or observes one of16 independent expiring reservations without changing persistent file priorities; [exact contract and tested scope](native-stream-reservations.md). |
| `release_range(handle, token)` | Idempotently releases only that reader and recycles its flush tickets. |
| `request_read_fence(handle, token)` / `read_fence(handle, ticket)` | Issues and observes one of64 bounded per-reader physical-flush tickets. A ticket arriving during a flush requires a later flush. |
| `read_reserved(handle, { reservation, fence, offset_bytes, length_bytes })` | Returns at most64KiB of authenticated JS-owned bytes within the required range after its own ticket is ready, including ignored files. |
| `set_file_priorities(handle, priorities, { first_last? }?)` | Accepts one bounded full-vector update for an opt-in dynamic download; returns its requested generation. V1/v2/hybrid native paths are verified under Bun/Node on macOS; see the platform matrix. |
| `file_policy(handle)` | Returns immutable requested/applied/completed generations, priorities, selected counters and the latest storage-transaction report. |
| `read(handle, range)` | Returns up to 64 KiB of verified v1/v2 file bytes in JS-owned memory, rehashing touched pieces. |
| `pause(handle)` | Cancels and joins a running transfer; completed/failed transfers keep their terminal result. Verified data remains on disk. |
| `resume(handle)` | Restarts a paused transfer, reuses authenticated cached metadata when available and rehashes existing pieces. The execution deadline and written counter restart; completion follows flush. |
| `remove(handle)` | Cancels if necessary, joins and releases the slot. Does not delete files. |
| `dht_start({ listen_address, bootstrap?, cache_directory? })` | Starts one optional incoming listener, returns readiness and a frozen status. Transfer slots remain independent. See [native DHT](native-dht-listener.md). |
| `dht_snapshot()` | Published listener state with20bigint traffic counters, at most one second old, and immediate phase/error state. |
| `dht_stop()` | Gracefully stops/joins the listener and flushes its cache when replay allows; per-transfer outbound tasks remain separate. |
| `close()` | Cancels/joins transfers, stops/joins DHT/cache, shuts down workers and returns any cache error after cleanup. Idempotent in the SDK. |

Download tracker diagnostics use the existing immutable `snapshot.tracker` fields.
The UDP lifecycle runs during metadata and data retrieval, then attempts completed
after successful flush and stopped during cleanup. Tracker failures remain separate
from transfer failures; see [download trackers](download-trackers.md).

An engine has two slots and one owner per loaded native image. A second owner
receives `EngineAlreadyOpen`. Completed, failed and paused slots remain occupied
until removed. Saturation returns `TransferCapacityExceeded`, with no implicit
queue. A monotonically increasing handle prevents stale access; exhaustion
returns `GenerationExhausted` rather than wrapping. The command ABI also checks a
session identifier across close/reopen. Direct Zig callers must serialize
control calls and keep Engine at its initialization address; the native ABI
enforces serialization with a lease and immediate `EngineBusy` on contention.

Transfers and engine commands run off the JavaScript thread. Bun uses the direct
C ABI through bun:ffi; Node uses Node-API and bounded thread-safe completion
notifications. Each backend owns eight fixed native request/result slots,
reserving one slot for close. Ordinary saturation returns QueueFull. Bun borrows
completed response bytes only while decoding them into JS-owned values, before
releasing the native slot. See [backend ownership and shutdown](sdk-native-backends.md).

Pause/remove/close can wait on native cancellation, disk operations and socket
cleanup while JavaScript remains available. Close follows accepted requests and
rejects new calls immediately; repeated closes await the same shutdown. Automatic
Node-API environment cleanup cancels the control worker and releases its engine.
No wall-clock guarantee holds under arbitrary OS stalls. Explicit close remains
the normal application shutdown contract.

The ZTS6 snapshot header retains independent tracker diagnostics and adds DHT
lookup/ACK/failure counters, phase and typed error, plus independent received payload bytes. See [DHT seeding](dht-seeding.md).
It also retains the numeric transfer failure status. See [seeder trackers](seed-trackers.md). Codes are explicit in
`src/bindings/errors.zig`, and the SDK code catalogue is generated from it. A failed
snapshot has a non-null structured error; other states have no error. Expected
native statuses are retained without method-specific filtering.

See [concurrent download](multi-peer-download.md) for leases, peer failure
recovery, per-phase timeouts, completion/flush ordering and memory costs.

## Progress and disk semantics

The later shared API adds optional `keep_discovering: true` to start/start_v2.
It admits source-less public magnets or waits after peer exhaustion until the
execution deadline, permitting late connect_peer. It defaults false, preserves
pause/resume cancellation semantics and passes complete native/SDK99-step qualification;
see [managed discovery](native-persistent-discovery.md). The qualified HTTP and
automatic-discovery packages predate this flag.

`verified_bytes` includes SHA-1-revalidated v1 pieces or Merkle-revalidated v2 pieces. `written_bytes`
counts validated piece bytes successfully written during the current execution,
excluding existing pieces and excluding protocol overhead. These are not network
traffic or throughput measurements. Progress fields are independent atomic
observations; polling is not an event log. Final `state: complete` is published
only after successful file sync and worker resource cleanup. A flush error or
cancellation cannot produce that state.

The worker records whether opening the output succeeded. A pause during metadata
resolution does not implicitly authorize resuming a preexisting file. The default
uses exclusive creation; explicit `resume_existing: true`, or a previous successful
open in that transfer, permits reopening and revalidation. File locking protects
cooperating writers; it does not prevent arbitrary external modification. Tests
modify a paused file and verify that its damaged piece is requested again.

## Budgets and boundary

Measured structure sizes on Zig 0.17.0, macOS aarch64 via `zig build audit-io -j1`.
These are the frozen automatic-peer-discovery candidate's space-retry-io-audit
results; its complete SDK graph passes97/97. Later shared HTTP/SCTP changes
are not included in this measurement.

| Resource | Bound |
| --- | --- |
| Entire Engine structure, including both slots and I/O runtime | 31,554,432 bytes |
| Certificate-chain workspace, included through TLS | 1,408 bytes |
| TLS client workspace / connection state | 315,624 / 704 bytes |
| HTTP tracker / seed tracker workspace | 503,592 / 521,232 bytes |
| Magnet workspace within each slot | 10,190,704 bytes |
| Global optional DHT listener reservation, already included even when disabled | Additional271552 bytes, including173040-byte service Workspace and98072-byte cache; control/options/alignment account for the rest |
| DHT lookup workspace, already included per slot | 114,488 bytes, 64 nodes/64 peers/three active queries |
| Download tracker workspace, already included per slot | 763,280 bytes, at most 64 shared UDP/HTTP records |
| Shared transfer workspace within each magnet workspace | 4,619,056 bytes, two data peers |
| Observed availability inventory, already included | 81,952 bytes, two peer bitmaps and bounded per-piece counts |
| PEX candidate pool, already included in transfer storage | 5124 bytes, 128 records/64 PEX/16 per source |
| Extension parser per data peer, already included | 98,304 bytes, 2048 nodes |
| Upload cache shared by both peers, already included | 1,196,680 bytes |
| Per-peer workspace within transfer storage | 1,617,320 bytes, including a reserved252488-byte uTP workspace, bounded large-piece staging state/eight requests and a 16 KiB upload block |
| Storage table, already included in each magnet workspace | 2352 bytes, 64 files maximum |
| I/O runtime, already included in Engine | 132,032 bytes |
| I/O task storage, already included in runtime | 32 slots of 4096 bytes |
| Prewarmed worker stacks, separate from Engine | 24 requested stacks of 262,144 bytes |
| Input per slot | 65,536-byte magnet or 1 MiB seed metainfo in reused workspace; 4096-byte UTF-8 path |
| Imported document | Envelope at most1,083,545bytes; complete native v2 bundle at most1MiB and a separately bounded16-URL catalogue |
| One command | At most 1,169,889 bytes, including bounded metainfo/path/addresses/TLS trust root |
| Live metadata/bitmap/priority state, included per slot | 13,720 bytes, including the128-record peer inbox |
| Native read-piece scratch, included in Engine | 1,048,576 bytes |
| ABI output storage, separate from Engine | 1,278,044 bytes, reused under a lease |
| Payload storage per Bun FFI or Node-API bridge, separate from Engine/ABI | 8 × (1,169,889 + 1,278,044) = 19,583,464 bytes, plus slot metadata and runtime/pool |
| Control runtime per backend | One requested 262,144-byte worker stack and a separate 131,072-byte task pool |

Native v1/v2/hybrid pieces up to64MiB use anonymous staging files on macOS/Linux.
Browser transfers and legacy portable helper admissions remain limited to1MiB.
The v2 data workspace reserves 1,860,928 bytes, including 147,968 bytes for Stage
and 262,144 bytes for the caller-owned proof tree. A native v2 seed peer reserves
1,655,688 bytes; its server4,679,296 bytes.
The v1 magnet member still determines the10,190,704-byte shared slot union. Each Stage workspace reserves 147,968
bytes and its value 112 bytes. Two download workers and one shared upload cache
per slot permit six Stage descriptors/384 MiB of temporary payload across two
download slots. V2/hybrid download uses one Stage per slot, at most two retained
Stage descriptors/128MiB; upload/proof scans reuse existing storage and scratch.
Two seeding clients per slot, for either version, permit four Stage descriptors/256 MiB
across two seed slots. These are alternative mode bounds, not additive reservations;
files open lazily and close on failure/cancellation/session cleanup. They exclude
filesystem metadata, page cache, final files and ordinary storage/network descriptors.
A Stage creation also temporarily opens two directory handles; both close before
return. The six/four counts describe retained Stage files, not all process descriptors.
See [native large pieces](native-large-pieces.md).

Both slot workspaces are reserved at initialization/static storage. A worker
never creates a new large workspace on its 256 KiB stack. Future joins precede
slot reuse. I/O tasks reuse the existing fixed pool, with no allocator fallback.
These structure sizes do not include inspector globals, binary/code pages,
kernel sockets/buffers, thread guards/TLS, or JS/Node allocations, and are not RSS.

The C ABI carries little-endian `ZTE1` requests and current `ZTS6` snapshots. It validates
magic, operation, flags, lengths, session and handle. Each failed command clears
the previous result. Leases are never reused after counter exhaustion. The C ABI
supports locked direct result views. Node-API copies its bounded response into a
JS Buffer; Bun FFI borrows its completed slot during decoding.
JS command buffers and immutable result objects are allocated by JS and have a
separate budget. Shared/detached source rejection also applies at that boundary.
Browser transport allocations remain outside the core's control.

## Verification and remaining scope

`zig build test-sdk -j1` includes actual Bun and Node processes connected to a
local scripted TCP peer. It verifies successful transfer, timers while the peer
stalls, progress after the first piece, pause/socket cleanup, resume requesting
only missing pieces, rehash after disk corruption, output exclusivity, pause
before creation, already-complete resume, stale handles, two-slot saturation and
close with pending transfers. Core tests verify flush failure/cancellation and
pool release. The synthetic peer is not a third-party interoperability test.

The engine uses the bounded discovery path: direct literal/DNS x.pe peers and
UDP tracker URLs and explicit-bootstrap DHT lookup. Native seeds can also
publish their TCP endpoint through [periodic DHT announcements](dht-seeding.md). Actual Bun/Node SDK runners
verify DHT- and tracker-backed downloads,
parallel lifecycles and pause/resume alongside the CLI tracker/DNS tests. Each
execution has a configurable u32-millisecond network deadline, followed by a shared
1000 ms tracker cleanup budget. Download started/periodic/completed/stopped and
seed started/periodic/stopped are implemented; see [download tracker limits](download-trackers.md)
and [seeder tracker limits](seed-trackers.md).
Short per-peer/source/tracker/DHT limits remain independent; direct v2 connect and handshake
share a three-second deadline. See [native transfer deadlines](native-transfer-timeouts.md).

Multi-file download/resume now uses the explicit output directory, with up to 64
files and validated confined child paths. See [multi-file storage](multi-file-storage.md)
for cross-file mapping, descriptors, interruption and filesystem limitations.

Resolved metadata, range priority with 16 MiB lookahead and verified reads during
transfer are now available. Pause/completion retain storage until resume,
remove or close. See [native streaming](native-streaming.md) for exact ownership,
synchronous I/O, whole-piece rehashing and the working Bun ReadableStream example.

Incoming ut_pex now adds bounded TCP candidates during verified public v1 data
transfers, immediately starting a free worker. Private torrents and metadata
acquisition do not negotiate PEX. See [peer exchange](peer-exchange.md) for
admission limits, endpoint scope, outgoing added/dropped publication, dropped
handling and error codes 124–130.

Public v2/hybrid data transfers now admit incoming PEX and fall back to its
bounded candidates after the initial peer fails. The 52-case Bun/Node process
matrix covers TCP/uTP fresh downloads, repairs and privacy/mapping rejection.
V2 still has one active outgoing data peer and does not publish useful outgoing
PEX. See [the exact scope](native-v2-pex-plan.md); metadata-phase PEX is absent.

Native downloads now also serve verified blocks on their existing data
connections. snapshot.uploaded_bytes, active_connections and peer_errors apply
to download mode; listener accepts remain zero. See [upload while downloading](download-upload.md)
for HAVE broadcast, cache ownership, errors and fixed-memory growth.

Outside the active streaming window, new piece leases now use observed
rarest-first selection. Window order and existing leases retain priority;
HAVE/disconnect updates affect future choices. Incoming public data
[DontHave withdrawals](dont-have.md) also remove availability and release an
affected unfinished lease; late unrequested blocks are ignored.
See [rarest-first](rarest-first.md)
for the two-peer scope, proof invalidation and measured selection costs.

Initial file selection now works through the magnet so parameter, including
sidecar-backed verified reads and resume. A completed selection can retain missing
torrent pieces; see [file selection](file-selection.md) for counters and limits.

Native pure-v2 btmh and hybrid dual/BTIH-only magnets use the existing start() API
with bounded literal/DNS/tracker/explicit-bootstrap DHT discovery, BEP9, verified
layers, cached pause/resume and verified ranges; see
[direct v2 magnets](v2-magnets.md).

Pure-v2 and consistent hybrid seeding use start_seed with two clients per slot,
verified read-only storage and bounded tracker/DHT publication. Hybrid metadata
exposes both identities; BTIH-only bootstrap retains SHA1 discovery and accepts
authenticated BEP52 metadata handshake upgrades. See [hybrids](hybrid-torrents.md).

Native export_torrent and v1/v2/hybrid start(torrent) support authenticated metadata
persistence and new-process disk rehash; see [evidence and limits](native-v2-metadata-persistence.md).
Remaining gaps include useful outgoing v2 PEX,
simultaneous dual-swarm scheduling/announcements, native WebRTC and full Tofu
integration. There is no native event-history ring; the current Tofu100ms polling
contract can derive events from snapshots. HTTPS uses explicit trust roots;
public Web PKI is not provided. Browser download/storage adapters and native uTP
exist with their own narrower platform contracts. The current capability inventory
is [the matrix](bep-matrix.md). Resume rehashes disk rather than trusting a persisted
torrent verification bitmap. No performance comparison or Tofu readiness signal is
claimed; Tofu files are not modified here.

Native HTTP tracker discovery and download/seeding lifecycle are now available
through existing magnet tr URLs and seed metainfo. See
[HTTP trackers](http-trackers.md) for exact protocol bounds and restricted HTTPS trust.

Plain HTTP trackers were subsequently implemented for native discovery and
download/seeding lifecycle; see [HTTP tracker capabilities](http-trackers.md).


Pure-v2 and hybrid downloads now also announce their verified resume bitmap and
new HAVEs, and serve verified blocks/leaf proofs on the existing outbound peer.
The current receive buffer stays intact through a bounded16KiB streaming disk
scan. Native snapshot.uploaded_bytes includes actual data/padding, excluding
control traffic; API/envelope types are unchanged. Exact bounds, protocol modes
and the remaining v2 transfer limitations are in
[v2 download uploads](v2-download-upload.md).

Complete native v1/v2/hybrid downloads can now opt into
[seeding on the same handle after flush](native-auto-seeding.md), preserving storage and
counters through offline pause/resume. This is separate from the v2 upload path above.


StartV2Options.selected_files now accepts a bounded readonly list of real file
indices. Explicit [] selects no data; omitted keeps all files. Native v2/hybrid
magnets also accept so with documented v1-vs-v2 index namespaces. Snapshot totals
are selected while metadata stays complete; FileNotSelected protects excluded
reads/priorities, and resume retains the mask. New commands reuse the48byte header
with a checked selection flag and lossless64bit mask; see
[v2 initial selection](v2-file-selection.md). Opt-in dynamic priorities use the
same generation API as v1 and are now under
[v2/hybrid verification](native-v2-dynamic-selection.md).

The separate native `fetch-utp`, `resume-utp` and `seed-utp` commands now provide
bounded IPv4 v1 uTP interoperability. The [v1 magnet SDK](native-utp-download.md)
now propagates an explicit transport choice through metadata, Engine and swarm.
TCP remains default; no automatic fallback or incoming uTP SDK listener is implied.
See [uTP](utp.md) for CLI scope and congestion limitations.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).


The latest Engine size includes two preallocated uTP workspaces per transfer,
with TCP default or explicit v1 uTP in TypeScript. Their total cost
is967936 bytes across both slots. The [native Zig swarm](utp-swarm.md) can select
uTP explicitly; the [v1 magnet SDK path](native-utp-download.md) now propagates
the same choice through authenticated metadata and data. Incoming uTP SDK seeding
and v2/hybrid uTP data remain separate unfinished steps.


For the subsequent native v2/hybrid transport and separate bounded SYN queue,
see [native v2 uTP](native-v2-utp.md). Earlier checkpoint counts are historical.

Mutable downloads now accept incoming seeding alongside file priorities and streaming
reservations. The same handle retains download mode and its prebound port across
pause/resume; see [the verified contract and limitations](native-dynamic-seeding.md).

Mutable listeners now publish through an explicit DHT bootstrap; publication retains
node ID and actual bound port across selection epochs and pause/resume. See
[DHT behavior, privacy caveat and verification](native-dynamic-seeding-dht.md).
V1 resume_existing still needs metadata discovery after a new process starts;
there is no public v1 metadata export/import yet.

The native global bitmap is now exposed by availability(handle). Tofu can derive its
existing polled piece notifications from successive copies; no event-history ring
is required for that adapter. See [geometry, ownership and flush boundaries](native-global-availability.md).


## Global and per-torrent payload rate controls

The new native SDK methods are rate_limits(handle?) and
set_rate_limits(limits, handle?). Omitting the handle selects the global scope;
an explicit handle must be a live native transfer. Both fields are required:
download_limit_bytes_s and upload_limit_bytes_s, each an integer from-1 through
2147483647. -1 is unlimited,0 blocks payload and positive values are bytes per
second. The fixed controller admits both global and local credit, with a bounded
one-second burst or16KiB minimum block credit. Protocol, metadata and hash-proof
traffic stays available under payload zero. This does not promise per-peer
fairness, whole-process allocation freedom or arbitrary peer queue capacity.

For local configuration before payload starts, start with defer_storage:true,
wait for metadata, call set_rate_limits with the transfer handle, then call
admit_storage. Configuration survives pause/resume; removal followed by reuse
starts the new torrent with unlimited local limits. Global configuration belongs
to the Engine lifetime and must be reapplied after Engine recreation.

## Per-torrent connection and upload slot limits

torrent_limits(handle), set_max_connections(handle, value) and
set_max_uploads(handle, value) follow libtorrent's torrent_handle methods. Each
returns the stored pair { max_connections, max_uploads }; -1 is unlimited, and a
value below -1 fails with InvalidPeerLimit. max_uploads caps the unchoke slots of
the running download or seed at its next choke round (0 unchokes nobody).
max_connections applies live: download workers above the limit disconnect and are
not restarted, and a seed admits no new peer above it. A running download can be
raised live up to the connection count it started with; a positive value also
becomes the peer count of the next start (bounded by download_peers_max). Both
values are saved in resume data and survive pause and resume (native operations
122 and 123, result tag ZTN1).

The payload-limited upload queue holds512 request tuples per peer and announces
reqq to extended peers. Overflow is explicit; cancellation spends no credit,
queued data is authenticated before sending and existing task stacks own the
fixed storage. This integration has targeted native tests and twelve frozen
Bun/Node scenarios passing, plus twelve supplementary positive-pacing cases.
The final complete native/audit/SDK checkpoint and package sealing are still
pending; follow native-transfer-rates.md and verification/transfer-rates-upload
for exact artifacts and retained failures. Earlier sealed SDK packages do not
gain these methods retroactively.
