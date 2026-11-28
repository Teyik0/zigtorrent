# I/O budget of the native CLI

The latest structural checkpoint is [incoming v2/hybrid PEX](native-v2-pex-plan.md),
recorded in `verification/2026-11-03-v2-incoming-pex-io-audit.json` and the current
`io-runtime-audit.json`. Earlier measurements below remain historical evidence.

## 2026-11-11 Engine runtime resize

`src/io/runtime.zig` now uses `workers_max = 96` and `worker_stack_bytes = 1 MiB`.
`src/io/pool.zig` now has `slots_max = 128` task slots of 4 KiB, tracked by a `[2]u64`
occupancy mask, so the pool reserves 512 KiB. The cap fits 5 transfer slots × (8 default peers
+ swarm control tasks + 2 WebRTC discovery slots), plus the DHT, LSD, NAT-PMP, TCP/uTP
listener, SSL and I2P services, with headroom up to `peers_max = 32` on one or two torrents.
Native WebRTC (ICE/DTLS/SCTP setup) overflows the old 256 KiB stack, which is why stacks
are 1 MiB. Requested stacks total 96 MiB of reserved virtual address space. Only touched pages
become resident, and all threads are created once in `Runtime.init`. `@sizeOf(Engine)` was
measured at 204,004,160 bytes before the uTP ingress and the WebRTC discovery slots were
added. It is now 220,909,056 bytes (≈211 MiB, one startup allocation): the ingress takes
1,663,880 bytes and the 10 WebRTC discovery slots take 15,240,752 bytes. Most of it is the 5 slot workspaces (≈24 MiB `swarm.Workspace` each)
and is not resident until a transfer touches it. On an 8 GB machine, 5 slots stay
reasonable. No allocation happens after startup.

The incoming PEX audit reserves 31,459,776 bytes for Engine, 64 bytes above the
v2/hybrid persistence checkpoint. V2 download and magnet workspaces are
1,850,424 and 9,380,504 bytes, each 5120 bytes larger; the 5124-byte candidate
pool partly occupies existing padding. Parser nodes are borrowed from existing
typed startup buffers. Both binding bridges remain 19,716,864 bytes each;
24 workers, 32 task slots and 6,291,456 requested stack bytes are unchanged.
The audit observes 64 balanced post-startup acquisitions/releases, peak 24
including startup, zero held and zero denied. It does not measure two complete
downloads concurrently, process RSS, JS heaps or browser-internal allocations.

Verified on macOS aarch64, Zig 0.17.0. This document covers the paths
currently used by the CLI. It does not prove that the entire process, the kernel,
future bindings, or a browser perform no allocation after startup.

The earlier native
v1/v2/hybrid uTP checkpoint reserved31,130,432bytes for Engine,
4,058,968bytes for v1 seeding and4,584,280bytes for v2 seeding. The UDP dispatcher
reserves198,872bytes, including two pending SYNs separate from two accepted
endpoints and two closing records. Connection304bytes and Stream472bytes are
unchanged by the opt-in passive-FIN policy: the new flags fit existing padding.
The fresh Debug TCP32 audit still reports64balanced pool acquisitions/releases,
peak16held and zero outstanding/denied. See [native v2 uTP](native-v2-utp.md).
The subsequent [IPv6 uTP](native-ipv6-utp.md) audit repeats these exact sizes and
counters without additional buffers or connection capacity. These measurements
do not establish whole-process allocation freedom or RSS.

At the earlier TLS Ed25519/ECDSA/RSA and fixed optional DHT listener checkpoint,
Engine reserved
29,764,800 bytes and each
separate shared seed scratch 3,901,448 bytes. The v1 seed service reserves
3,800,320 bytes because its startup-node overlay still dominates; the v2 service
reserves 3,901,440 bytes because two 1,622,912-byte peer workspaces dominate that
overlay. Native ABI input is bounded to 1,069,512 bytes; the eight bridge
input/output arrays total 18,780,448 bytes. The milestone-specific numbers below
describe earlier layouts. See [large pieces](native-large-pieces.md) and
[automatic seeding](native-auto-seeding.md).

The v1 transfer workspace remains 1,231,736 bytes, swarm 4,515,864,
per-download peer 1,606,816, upload cache 1,196,680, magnet 10,087,376 and seed peer
1,360,768. Stage workspace is 147,968 bytes, its value 112. The native proof tree
is 262,144 bytes. V2 download workspace now reserves1,754,928bytes and complete
v2 magnet9,285,008bytes, each241,984bytes above the earlier TCP layout for the
caller-owned uTP workspace shared across separate phases. Hybrid hydration
remains3,668,128bytes. Native v1/v2/hybrid pieces support
64 MiB on macOS/Linux; browser transfers and legacy portable helper admissions
stay at 1 MiB. Metadata/source/layer buffers remain bounded to 1 MiB.

Native v1 pieces up to 64 MiB use at most six anonymous Stage descriptors and
384 MiB of temporary payload across two download slots. V2/hybrid download uses
one Stage per slot, at most two files and 128 MiB. Both versions permit four
Stage descriptors and 256 MiB across two seeding slots. These are lazy descriptor
and logical payload bounds, not filesystem reservations or RSS. Filesystem
metadata, page cache, final files and ordinary descriptors are separate.
Creating one Stage temporarily opens two directory handles in addition to its
file; they close before Stage.open returns. The six/two/four limits count retained
Stage file descriptors, not the process-wide or transient descriptor peak.

The audit still measures 32 fixed TCP exchanges, not automatic-seeding/TLS/Stage
allocation tracing or browser memory: 64 task acquisitions/releases, peak 16,
zero held or denied. The fresh TLS checkpoint records 1,536 fewer Engine bytes,
512 fewer v1 magnet bytes and 256 fewer bytes per shared seed scratch. These are
structure-size comparisons, without an RSS or performance conclusion. The chain
workspace is 1,408 bytes, TLS client workspace 315,624, connection 704, HTTP
tracker 503,592, download tracker 515,240 and seed tracker 521,232. Separate
size-probe measurements are Stage 147,968/value 112, hybrid hydration 3,668,128
and native proof tree 262,144; browser download 4,326,464/seed 4,285,448 are
unchanged. These probe values are not additional fields or allocation traces in
the fixed TCP audit JSON.

## What was allocating

The toolchain's local code, in `std/Io/Threaded.zig`, reserves the Future and
Group.Task objects via the backend's allocator (`Future.create`, `Group.Task.create`,
`concurrent`, `groupConcurrent`). Workers are created on demand with
`std.Thread.spawn`. `batchAwaitConcurrent` may also request an allocation for
a large pollfd list; the current operations have a single element.
The process launch, mapping, and environment paths have other
needs and are not part of the capabilities promised by this runtime.

Using init.io without configuration therefore did not satisfy the expected
preallocation. This limitation was flagged in tracking; it was not a guarantee
acquired simply by using fixed arrays in the engine.

## Change delivered

The CLI now owns `io_runtime.Runtime`, initialized in place before its
operations. Its allocator is `io_pool.Pool`: 32 contiguous slots of 4096 bytes,
aligned to 64 bytes. It calls no underlying allocator. A std call to
alloc reserves an existing slot, and free makes its index reusable: this is not
a new system allocation. Resize/remap are refused. A request
that is too large, too aligned, saturated, or exceeding the bounded number of atomic
attempts fails; the backend notably surfaces ConcurrencyUnavailable for tasks.

The sixteen workers are started simultaneously during initialization, with a
requested stack of 256 KiB each. Their async and concurrent limits are set to
sixteen; the std worker pool is permanent until deinit. A barrier verifies
that all have started. A second check waits for them to be idle, because
Group.await may return before its Task objects are destroyed. This startup
wait is bounded to 1000 checks spaced one millisecond apart, with
WorkersNotIdle if the backend does not become ready. The random generator of the main
thread is also initialized before the commands.

Runtime must stay at the same address between init and deinit; it contains internal
references to its pool. Quiesce must only be called when
the caller no longer submits tasks. The code depends on the mutex/busy_count
fields exposed by the Zig 0.17.0 backend; a toolchain update requires a new
verification, and the numbers are not transposed to other platforms.

## Reproducible measurement

```
zig build audit-io
zig build audit-io -Doptimize=ReleaseSafe
```

The artifact runs 32 local TCP connections/accepts and exchanges with the same
delay and message adapters as the engine. It then waits for worker
idleness. The preserved Debug result is [io-runtime-audit.json](io-runtime-audit.json).
Earlier ReleaseSafe measurements preceded the direct POSIX connect change; the
current saved result is Debug. Structure sizes and counters must be remeasured
for each backend/version.

- Reserved pool: 131,072 bytes; 32 slots of 4096 bytes.
- Entire Runtime structure, pool included: 132,032 bytes.
- Current transfer workspace including storage and native v1 Stage state: 1,231,736 bytes.
- Requested worker stacks: 16 × 262,144 bytes, i.e. 4 MiB, excluding guards/TLS.
- Reservations/releases after initialization: 64 / 64 for the 32 exchanges with the bounded direct POSIX connect path.
- Slot high-water mark, initialization included: 16; largest request: 128 bytes.
- Slots still occupied at the end: 0; requests refused by the pool: 0.

These figures are neither RSS nor a throughput/CPU/latency benchmark. They do not include
the main stack, the metadata allocated at startup by the CLI's arena,
UDP buffers, code pages, sockets and kernel buffers, guards/TLS, or
the system cost of threads. No performance gain is claimed.

## Remaining verifications and limits

Unit tests cover pool capacity/alignment/reuse, refusal of growth, warm-up and
worker saturation without enlargement. Current verification results, including
real-process integration and SDK suites, are recorded in [progress](progress.md).

The pool controls the memory requested from this allocator, not all internal allocations
or possible system calls of the standard library. The workers are
warmed up, but an exhaustive system measurement of mappings and reservation calls
after startup remains to be done. The metadata arena is used at startup and
the current commands no longer rely on it during their transfers; its actual
resident budget remains to be measured separately. Kernel resources have their own
limits and errors. The later native SDK engine reserves 18,537,280 bytes for
its Engine structure, including this runtime and two transfer slots and a 1 MiB verified-read scratch; each magnet
workspace is 8,528,128 bytes. `audit-io` prints both sizes, the included 2088-byte storage table and 8352-byte Live state per slot, and the separate 1,278,044-byte engine binding result buffer. See
[the native SDK audit](native-sdk-engine.md) for the C/Node/Bun boundary and
lifecycle tests. JS allocations and browser WebRTC remain separate budgets;
neither these structure sizes nor the pool audit bound process RSS.

## V2 discovery checkpoint (31 October 2026)

The current Debug audit records Engine19834304bytes, v1 magnet workspace9159888,
complete v2 magnet workspace8632912, v2 resolver6381816 (including BEP9
workspace4227144) and v2 data workspace1102832. The v2 driver adds bounded DNS,
tracker-lifecycle and DHT state while still fitting the existing slot union.
The runtime/pool/worker reservations and 32-exchange audit counters remain as
above:64acquisitions,64releases,0occupied/denied. These structural reservations
replace earlier Engine/workspace snapshots for this checkpoint; they are not a
peak-memory measurement or a whole-process allocation audit.

The subsequent pure-v2 seeder adds3801600byte server state (including two
1212680byte peer workspaces) inside the existing union; Engine remains19834304.
The audit now prints v2_seed_workspace_bytes and v2_seed_peer_workspace_bytes.
Read-only upload rehashes each requested piece rather than retaining a second
unbounded cache; no CPU/throughput advantage follows from the structural budget.

The hybrid checkpoint retains just a40byte descriptor plus bounded optional
catalogue/identity state: Engine19834368bytes (+64), slot union9159888 unchanged.
Data, resolver, discovery and seeder workspaces retain their previous sizes.
SHA1 virtual padding uses a4096byte local block with bounded iterations.
The saved audit retains32exchanges/64acquires/64releases/0occupied/0denied.
This accounts for structure reservations, not RSS or comparative performance.

Hybrid SHA1-handshake support adds only fixed local connection/handshake state.
The current audit still measures Engine19834368bytes and all previous workspace,
worker/task-pool sizes, with32exchanges/64acquires/64releases/0occupied/0denied.
The first failed connection closes before a possible second opens; fallback does
not duplicate storage or allocate another data workspace. The independent Node
relay is a test fixture with its own JS/kernel allocations, not part of core
memory or comparative-performance measurements.


BTIH-only hybrid bootstrap reuses the legacy transfer union: hydration requires
3257504bytes/alignment8 against3587872available bytes/alignment8. The additional
phase tag grows the magnet workspace to9159896bytes. Each slot retains a232byte
catalogue/address/tracker-mask cache; Live grows to8536bytes for one published
format/catalogue. The current complete Engine reservation is19835264bytes.
Catalogue publication uses release/acquire and is idempotent. Pause joins the
worker before reset/reuse; hydration and legacy transfer never use the union
simultaneously. No runtime heap or extra task-pool capacity is introduced.
The audit still records32exchanges,64acquires/releases,0occupied and0denied.
These measurements exclude bindings/JS/kernel/browser allocations and do not
establish a throughput or RSS improvement. See hybrid-torrents.md for limits.

Native seeder lower-hash generation adds a4104byte local per-response tree cache
(128SHA256slots plus the cache tag) and retains the544byte upper reducer. These
use bounded worker stacks; Engine19835264, v2seeder3801600 and peer1212680byte
reservations are unchanged. At most256whole pieces are read per valid response,
up to256MiB at the1MiB piece cap, with another hash pass by the proof builder.
The current piece buffer is borrowed, never duplicated or retained between
responses. Quota64/peer, two active clients and deadline checks before/after each
piece keep existing bounds. This is not constant-time service or measured faster
performance. The saved I/O pool audit is still64acquires/releases,0occupied/denied.

V2 upload during downloading reuses the existing outgoing18037byte frame after
its13byte piece header, leaving the unfinished1MiB receive buffer untouched.
The verified scanner has one local16384byte block and4104byte flat tree plus
bounded digest/control state. Streamed hash providers also use the existing local
proof cache; parents/root/padding/count are verified before returning a response.
No new persistent workspace, heap allocation, thread or upload queue is added.
The audit still reports Engine19835264, v2download1102832, seeder3801600 and
runtime64acquires/releases,0occupied/denied. Fixed worker stacks are reserved
separately; these local-object sizes are not a measured maximum compiled stack
frame or RSS. JS/bindings/browser/kernel memory remains a separate budget.
Block service is capped at64costly reads per connection and scans at most64blocks
per piece; hash service keeps its distinct64request/512hash limits. Repeated scans
repeat disk/hash work, and no throughput/CPU/memory advantage is claimed.


Initial v2 file selection reuses the64bit Live file mask and verified bitmap,
with no fake verified bits or new wanted bitmap. The omit file-table mode retains
all packed offsets but never opens unselected entries; bounded preflight catches
crossing omitted ranges before IO. The mask/legacy-origin flag fits the existing
16byte Files record. One nullable v1 index per v2 File and the legacy list count
preserve BTIH/dual select-only semantics including padding. The parser still
supports its existing4096file bound; native selection remains64files/indices.
Engine19835264, union9159896, Live8536 and hybrid cache232bytes remain unchanged.
Resolver grows512bytes to6382328, v2 driver8633424; hybrid hydration3258016bytes
still fits its3587872byte overlay. Pool audit64acquires/releases,0occupied/denied
is unchanged. SDK command length/header remains unchanged; it uses a checked flag
and reserved8bytes for the mask. JS index conversion is bounded to64values and
revalidates input after getters; JS/BigInt/GC and kernel/browser memory are
separate budgets. Extra validation work has no measured performance advantage.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
# Dynamic v1 selection and direct Bun FFI checkpoint

The November2 dynamic-selection build reserves31,263,424bytes for `Engine`,
compared with31,130,432at the prior IPv6 checkpoint: an increase of132,992bytes
(about0.43%). This is a measured reservation regression, including the new fixed
per-piece priority tables and policy state; it is present even when dynamic
selection is disabled. `swarm.Workspace` is4,581,664bytes and `files.Workspace`
is2,352bytes. The common file workspace also raises several v2/seed reservations
by264bytes. The previous JSON is retained in
`verification/2026-11-02-native-ipv6-io-audit.json`; current measurements are in
`io-runtime-audit.json`.

Bun FFI and Node-API each reserve a separate18,913,856-byte bridge, including
eight fixed request/result slots and a fixed task pool. Each bridge's payload
arrays total18,780,448bytes; its requested worker stack is a separate256KiB.
The native engine binding result buffer and inspector storage remain additional
reservations. These structure sizes are not a whole-process RSS total, and
JavaScript/JIT/GC/runtime/browser memory is outside this native accounting.

The unchanged32-exchange TCP audit again records64pool acquisitions and64releases,
peak16leases, no denied allocation and no lease left outstanding. This measures
fixed task-pool usage for that workload, not exhaustive dynamic-transfer or
system-heap tracing. Separate actor tests verify copied submissions, eight-slot
saturation, retained result leases and no additional actor-pool calls after
prewarming. No throughput, CPU or peak-RSS advantage is claimed.

# Dynamic v2/hybrid selection checkpoint

The November2 v2/hybrid build reserves31,263,552bytes for `Engine`, compared
with31,263,424at the preceding tracker checkpoint: a measured reservation
increase of128bytes. The v2 download workspace grows by73,728bytes to1,828,920,
and the v2 magnet workspace by the same amount to9,359,000. Those tables fit
inside an already larger Engine overlay; their workspace delta is not an
additional147,456bytes on top of the measured Engine total.

Bun FFI and Node-API bridge reservations remain18,913,856bytes each; the tracker
service remains152bytes. The32-exchange TCP pool workload again records64leases
acquired and released, peak16including startup, no denial and no outstanding
lease. This is not a peak measurement for every dynamic-transfer configuration.

The exact prior JSON is retained in
`verification/2026-11-02-tracker-selection-io-audit.json`, and the new measurement
in`verification/2026-11-02-v2-dynamic-io-audit.json` and`io-runtime-audit.json`.
Separate stdout capture preserves the complete JSON independently of build
summary output. These are native structure/pool measurements, not process RSS,
JS/browser memory or a throughput/CPU advantage.

# Independent stream reservations checkpoint

The new measured `Engine` reservation is31,308,480bytes, an increase of44,928
from the v2 dynamic-selection checkpoint. This is a reservation regression,
including controllers and fixed workspaces, rather than a performance gain.
The v1 swarm and v2 download workspaces each add16,384bytes for the required
and anticipation masks; their new sizes are4,598,048 and1,845,304bytes.
The Engine total already accounts for its workspace overlays: do not sum those
workspace deltas on top of that total.

Each Controller is6,352bytes, including a6,080-byte stream control. Its16-entry
reservation pool is1,408bytes and its64-entry fence pool is4,616bytes. The
coordinator's stream plan is1,488bytes; each rebuild uses a bounded24,576-byte
stage inside the already reserved256KiB worker stack. Stack frames are not
additional heap allocations. The scheduler is136bytes. Limits and sizes are
included in the machine-readable audit.

Bun FFI and Node-API bridge reservations remain18,913,856bytes each. The same
32-exchange audit records64balanced task-pool leases, peak16including startup,
zero denied leases and zero outstanding leases. It does not measure the peak
of a full mixed download, upload, discovery and streaming workload. JS snapshots,
caller-retained read buffers, runtime GC/JIT and browser internals remain outside
the native structure accounting.

The prior measurement is preserved in
`verification/2026-11-02-v2-dynamic-io-audit.json`; this checkpoint is in
`verification/2026-11-02-stream-reservations-io-audit.json` and
`io-runtime-audit.json`.

# Static partial-seeding availability

The partial-seeding build reserves31,324,864bytes for `Engine`, up16,384bytes
from the streaming-reservation checkpoint. Each startup-owned seeder workspace
adds an8,192-byte verified bitmap, outside the metadata/peer scratch overlay.
The v1 seeder workspace is4,067,424bytes and the v2/hybrid workspace4,592,736bytes.
The maximum automatic-seeding workspace is already part of each Engine slot;
do not add those component sizes again to the measured Engine total.

Bun FFI and Node-API bridges remain18,913,856bytes each. The fixed32-exchange
I/O workload again has64balanced leases, peak16including startup, none denied
and none outstanding. This does not establish a full-workload RSS bound or a
memory/performance advantage. SDK-owned JS results and transport/kernel buffers
remain separately accounted limitations.

The exact measurements are retained in
`verification/2026-11-02-partial-seeding-io-audit.json`; the previous snapshot is
`verification/2026-11-02-stream-reservations-io-audit.json`.



# Dynamic incoming seeding: 3 November 2026

These are macOS arm64 structure sizes, compared with the pinned static partial-seeding
checkpoint. Component workspaces and the two managers are already included in Engine;
do not add them again to its total.

| Budget | Static partial | Dynamic incoming | Delta |
| --- | ---: | ---: | ---: |
| Engine | 31,324,864 B | 31,457,664 B | +132,800 B |
| v1 seeder workspace | 4,067,424 B | 4,132,976 B | +65,552 B |
| v2/hybrid seeder workspace | 4,592,736 B | 4,658,288 B | +65,552 B |
| v1 peer workspace | 1,360,768 B | 1,393,544 B | +32,776 B |
| v2/hybrid peer workspace | 1,622,912 B | 1,655,688 B | +32,776 B |
| Requested worker stacks | 4,194,304 B | 6,291,456 B | +2,097,152 B |
| Bun FFI bridge | 18,913,856 B | 18,913,856 B | 0 B |
| Node-API bridge | 18,913,856 B | 18,913,856 B | 0 B |

Each persistent manager is 800 bytes; each incremental receive state is 128 bytes.
Incoming peers retain separate 32,774-byte receive buffers so partial frames survive
outgoing HAVE writes. The monitor allows two outgoing plus two incoming connections
per dynamic transfer; static seeders retain two incoming peers. This does not enlarge
the uTP endpoint, pending-SYN or tombstone limits. A scan runs at most once per 25 ms,
with at most 63 grouped and one targeted HAVE per turn.

The runtime prewarms 24 workers with requested 256 KiB stacks. Its fixed pool remains
32 slots of 4,096 bytes (131,072 bytes total). The 32-exchange TCP audit reports 64 acquires
and 64 releases after startup, peak 24 including startup, zero denied and zero held.
These are bounded-pool leases, not evidence about every allocator in every workload.

Bindings remain separately budgeted; JS result objects and caller-retained buffers
remain outside the Zig core budget. Native transport buffers are included in their
component workspaces; kernel socket buffers, runtime/JIT/GC behavior and browser
transport internals are not a controlled Engine RSS bound. The eight extra requested
stacks and measured structure growth are regressions in reserved memory. No throughput,
CPU, latency or time-to-play gain is claimed from these structural measurements.


## Mutable listener DHT publication: 3 November 2026

The subsequent publication checkpoint measures Engine31,457,856bytes, an increase
of192bytes. Each Manager is880bytes instead of800; the DHT monitor adds two internal
atomic32 fields. Existing seeder/DHT workspaces, bridges, workers24, pool32 and
requested stacks6,291,456bytes are unchanged. The direct-v2 scratch publisher is
removed in favor of the Manager-owned publisher borrowing Prepared.workspace.dht.

The 32-exchange audit again has64acquires/releases, peak24including startup,
zeroheld and zerodenied. A separate model holds22tasks, occupies the two spare
workers, checks rejection, releases and retries; this is not a measured two-download
peak. The POSIX call-site budget22/24 excludes unmeasured transient overlap and
other-platform margins. See [the exact contract](native-dynamic-seeding-dht.md) and
[measurement JSON](verification/2026-11-03-dynamic-seeding-dht-io-audit.json).
No RSS, throughput or latency improvement is claimed.


## Global availability: 3 November 2026

Engine remains31,457,856bytes, with no new permanent field in Engine or ABI State.
The caller supplies at most8192bitmap bytes inside the existing State.output;
ZTA1maximum is8240bytes. Snapshot is48bytes as a temporary native value. Both
bridges remain18,913,856bytes each. Workers24, task slots32, requested stacks
6,291,456bytes and existing native transport reservations are unchanged.

The fresh32-exchange audit reports64balanced leases, peak24including startup,
zero outstanding and zero denied. JS copies the result into caller-owned memory
before release; retained JS buffers and GC/runtime behavior are separate budgets.
See [exact fields](verification/2026-11-03-global-availability-io-audit.json) and
[contract](native-global-availability.md). No RSS/performance gain is claimed.
