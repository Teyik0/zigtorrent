# Native downloads followed by seeding

Native Engine downloads can opt into continued seeding on the same handle after all
selected data is complete and disk flush succeeds. The default remains download-only.
This option accepts complete v1, v2 and consistent hybrid catalogues, including multi-file
torrents. Static partial selections now use verified availability; see
[partial seeding, current verification and limits](native-partial-seeding.md).
Mutable selection together with automatic seeding is still explicitly rejected.

```ts
import { create_engine } from "@zigtorrent/sdk";

const opened = await create_engine();
if (opened.error) throw opened.error;
const engine = opened.data;
const started = await engine.start({
    magnet,
    output_path,
    seed_after_download: {
        listen_address: "127.0.0.1:0",
        peer_timeout_ms: 30_000,
        tracker_timeout_ms: 3000,
    },
});
if (started.error) throw started.error;
const handle = started.data;
```

Complete v2 or hybrid metainfo can instead use the direct peer route:

```ts
const direct = await engine.start_v2({
    torrent,
    peer_address,
    output_path,
    seed_after_download: {},
});
if (direct.error) throw direct.error;
```

The listener defaults to `127.0.0.1:0`. Applications must select another literal address
explicitly for access beyond loopback. IPv6 literals use brackets and a port. Peer and
tracker timeouts are independently bounded to 1–60000 ms. TLS trust and explicit DHT
bootstrap are inherited from the download options; mismatched address families are rejected.
No public bootstrap, automatic NAT mapping or browser transport is added by this option.
For `start_v2`, top-level `tls_root_der` and `dht_bootstrap` configure the automatic seeder;
supplying either without `seed_after_download` fails with `InvalidSeedOptions`.

## Completion and lifetime

The native worker joins download peers, flushes storage and publishes an atomic completion
latch before starting its seed listener. Snapshots project `state: "complete"` once that
latch is set, while the internally running worker remains cancellable. Once the listener
is ready, snapshots show `phase: "seeding"`, `mode: "seed"` and `listening: true`.
Completion means durable download completion; it does not promise that a listener is
already bound. Applications must check listening before exposing its bound address.
Later fatal errors take priority and produce a failed snapshot even after download completion.

The same metadata, file handles and verified-read API remain available. Source storage is
neither closed/reopened nor republished during the transition. Received, written, verified
and uploaded payload counters are retained. Two peer connections per slot can upload through
the existing bounded seeder; the two native transfer slots remain the session limit.
Last-block upload does not stop seeding. Call pause, remove or close to stop it.

Pause cancels and joins the seed worker and closes networking while retaining the source
storage. Resume after completion revalidates lengths and hashes using those existing handles,
then starts seeding without metadata discovery, download peers or file reopening. It preserves
the handle and counters. Renaming the source path therefore does not force a reopen.
Corrupt retained data fails revalidation before a new listener is opened. Remove and engine
close join workers and release retained storage. Removal does not delete downloaded files.

## Network continuity and admission

Outgoing download connections close at completion. A distinct TCP listener is opened for
seeding; preserving the original TCP connection or port is not promised. For trackers queried
by download discovery, `completed` and `stopped` finish before seed `started`. Explicit-peer
discovery can finish without querying a fallback tracker; no false download registration or
completed event is invented in that case. Initial peer identity and tracker key
are preserved, and the new bound port is announced explicitly. A resume after pause creates
a fresh identity and tracker session. Tracker URLs come from the original bounded magnet
parameters because recovered raw info has no announce list. Duplicate URLs are coalesced.

Seed announces use `left: 0`, preserve real received payload as `downloaded` and continue the
upload counter. Manual seed sessions retain their historical downloaded-zero behavior.
Counters remain u64 through the native ABI and bigint in the SDK. Tracker errors retain their
separate diagnostics; no second completed announce is manufactured by the seeder.
Uploaded piece payload includes virtual padding served to a hybrid SHA1 peer. It excludes
headers, metadata and Merkle proofs; it need not equal filesystem bytes or one payload copy.

| Entry route | Tracker and DHT namespace during seeding |
| --- | --- |
| v1 BTIH | Original SHA1 |
| v2/hybrid direct metainfo | First 20 bytes of SHA256 |
| BTMH or dual magnet | First 20 bytes of SHA256 |
| BTIH resolving hybrid metadata | Original SHA1 |

Hybrid seeders accept SHA1 and SHA256 connections on that listener. This does not imply
simultaneous discovery or announcements in both namespaces. The original route selects one.
BTIH hybrids retain their existing v1 file-index mapping, including padding entries;
BTMH uses actual v2 file indices. Full and static partial selections are accepted.
Malformed indices still fail with `InvalidFileIndex` before data or output creation.
The listener advertises the copied verified bitmap and serves the complete catalogue;
its tracker remaining count covers the global torrent rather than the selected target.
Known private torrents still forbid DHT. A bind failure reports `AddressInUse` without discarding
the completed files. The existing standalone seed and v2 APIs remain available separately.

## Separate memory budgets and ABI

Two automatic-seeding workspaces are reserved at Engine initialization, one per slot. Each
has a flat aligned buffer large enough for either seed implementation and an explicit kind.
They are separate from download workspaces: overlaying those would invalidate catalogue,
hash-layer and multi-file storage pointers. Preparation changes the kind without copying
megabytes through a worker's 256 KiB stack; a real thread regression verifies that bound.
No extra runtime allocation, peer capacity or worker pool is introduced by the transition.

| Component | Fixed structural budget on macOS aarch64 |
| --- | --- |
| Engine before this option | 19835264 bytes |
| Engine at the automatic-seeding checkpoint | 27438656 bytes |
| Engine at the v1 large-piece checkpoint | 28326656 bytes |
| Engine at the native v2/hybrid large-piece checkpoint | 28526848 bytes |
| Current Engine including streaming and partial-seeding availability | 31324864 bytes |
| Shared seed workspaces at the automatic-seeding checkpoint | 2 × 3801608 bytes |
| Current maximum seed-server payload per automatic-seeding slot | 4592736 bytes, plus kind/alignment |
| Other added fields and alignment at the original checkpoint | 176 bytes across the two slots |
| Current v1 seed peer workspace | 1360768 bytes; included in its seed workspace |
| Current v2/hybrid seed peer workspace | 1622912 bytes; included in4592736-byte server |

The automatic-seeding checkpoint increased reservation by 7,603,392 bytes even
when the option was unused. Native v1 large-piece state subsequently added
888,000 bytes to Engine. At its checkpoint, the v2/hybrid extension added another
200,192 bytes: each shared seed scratch grew by 100,096 bytes because its two
larger v2 peer workspaces exceeded the startup-node overlay. The v1 seed service
then reserved 3,800,576 bytes. The later TLS algorithm checkpoint records Engine
29,764,800, shared seed scratch 3,901,448 and v1 seed service 3,800,320 bytes.
These differences are structure sizes, without an RSS or performance conclusion.
Native v1/v2/hybrid seeding opens at most four retained Stage files/256MiB of
temporary payload across two slots. V1 download can use six/384MiB; v2/hybrid
download uses two/128MiB. These are alternative mode bounds and exclude transient
directory handles, filesystem metadata, page cache and final data. Native pieces
are capped at64MiB on macOS/Linux; browser transfers and old portable helpers
stay1MiB. Source/metainfo/layer capacities remain1MiB.
See [native large pieces](native-large-pieces.md). These are
`@sizeOf` measurements, not RSS, allocation tracing or a performance improvement. Bindings
retain eight bridge slots and the previous result bound. The request bound grows by 136 bytes
to 1069512; this adds 1088 input bytes across the eight slots. JS command,
snapshot and application allocations remain separate, as do OS transport resources.

ZTE1 operation 16 adds a 64-byte header and normalizes to the existing start operation.
Offsets 40/44 carry bootstrap/root lengths, 48 listener length, 52/56 seed peer/tracker timeout;
60 is reserved and must be zero. The payload is URI, output path, bootstrap, DER root,
listener literal. This v1 request still fits the earlier input bound because its URI is at
most 65536 bytes. Prior operation encodings remain unchanged.
Operation 17 adds a 72-byte header for direct v2/hybrid automatic seeding and normalizes to
operation 15. Offsets 48/52/56 carry listener length and seed timeouts, 60/64 bootstrap/root
lengths, while 44 and 68 remain zero. Payload order is metainfo, output path, data peer,
listener, bootstrap and DER root. Selection uses the existing u64 mask. Legacy operations
15 and 16 retain their prior layouts. Code301 is retained for the resolver's explicit
complete-selection policy, while302 reports bind errors;
code 300 remains reserved for ABI compatibility with the earlier v1-only checkpoint.

## Verification scope

```sh
zig build sdk
node sdk/tests/auto_seed_network.ts node --addon=./zig-out/lib/zigtorrent.node
bun sdk/tests/auto_seed_network.ts bun --addon=./zig-out/lib/zigtorrent.node
node sdk/tests/auto_seed_tracker_network.ts node --addon=./zig-out/lib/zigtorrent.node
bun sdk/tests/auto_seed_tracker_network.ts bun --addon=./zig-out/lib/zigtorrent.node
zig build test-sdk -j1
```

`sdk/tests/auto_seed_network.ts` uses an independent TCP metadata/data source and real Node
and Bun addons. It checks two simultaneous automatic seed slots, two clients with BEP9 and
uploads, live reads, offline pause/resume, retained counters, removal while clients are open
and shutdown. Unsupported format/selection requests are checked before output creation.
`sdk/tests/auto_seed_tracker_network.ts` separately covers tracker lifecycle and counters.
Its eight cases cover UDP/HTTP crossed with pause/close under both runtimes, including a
held completed-announce acknowledgement and a real 40001-byte upload. Pre-transition upload
is zero in that fixture; nonzero post-upload counters are checked at pause and stop.
Core tests also exercise source renaming, bind failure and corruption before resumed listening.
`sdk/tests/v2_auto_seed_network.ts` adds six real positive routes and six partial-selection
refusals under each runtime: direct pure v2, direct hybrid, pure/hybrid BTMH, dual and BTIH
hybrid. It removes the origin before upload, exercises both hash identities, virtual padding,
two held clients, leaf/intermediate proofs, reads and offline resume. Negative metadata-only
peers observe no layer request or output creation.
The new transition's real tracker fixtures cover UDP and HTTP. TLS/DHT option composition
and counter encoding are checked separately; these fixtures do not prove the combined
automatic-seed path with HTTPS, DHT or WAN/NAT configurations.

Recorded final verification: fmt/build pass; Debug graph 17/17 steps reexecutes 750 main-module
and 319 process integration tests, with unchanged auxiliary steps cached. ReleaseSafe units
reexecute 772 tests. The combined graph passes 51/51 steps: 125 Bun tests, six Node tests,
28 native runner/runtime combinations and 28 browser/reference scenarios. The new fast
`test-sdk-unit` target independently passes 125 Bun and six Node tests without network fixtures.
Typecheck covers 360 SDK-project files and 69 files in the isolated consumer project;
lint checks 148 files. Final native request fuzzing completes 5080 runs, 39 unique cases
and 280/24159 instrumented
points without a crash. These points describe the whole native test binary, not module
line coverage. Evidence includes `/tmp/zt-v2-auto-seed-sdk-final-clean.log`,
`/tmp/zt-v2-auto-seed-debug-verified.log`, `/tmp/zt-v2-auto-seed-safe-verified.log` and
`/tmp/zt-v2-auto-seed-fuzz-verified.log`. The current I/O structural audit reports
the later29764800-byte Engine reservation
with 64 task acquisitions/releases, peak 16 and zero held/denied in its fixed TCP scenario;
it does not trace allocations in automatic-seeding or TLS transfers.

The option does not supply automatic seeding for browser transfers or partial catalogues.
It does not implement simultaneous hybrid swarm discovery, uTP, native WebRTC, complete DHT routing, dynamic file
selection, Tofu migration or final equal-condition performance comparisons. Bun currently
uses the externally owned Node-API compatibility path; actual Bun FFI restoration remains
outside this change. No full replacement readiness or throughput gain is claimed.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
