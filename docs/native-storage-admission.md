# Native metadata and storage admission

Status: implemented with passing full native, full SDK and frozen-package loading
checks. This is a core/SDK delivery, not a production Tofu engine migration.

## API and lifecycle

start({..., defer_storage: true}) and start_v2({..., defer_storage: true}) resolve
and authenticate metadata without opening the download storage. metadata() and
export_torrent() remain available. availability() reports storage_ready=false,
zero verified bytes and zero bits; the existing transfer state remains running.
The worker waits for admit_storage(handle). The grant is idempotent for that job.
Defaults preserve existing immediate storage behavior. This option is not a seed
source admission API. Seed handles reject admit_storage with InvalidEngineOperation.

A caller such as Tofu must validate metadata paths and conflicts before granting
permission. Denial uses remove() or close(), which cancel and join the waiting
worker. Pause joins the wait; resume preserves both a pending requirement and an
already granted permission. A new job reusing the slot receives its own gate.
The permission is not serialized into exported metainfo or trusted across processes.

Metadata resolution, tracker/DHT activity and a configured incoming listener can
operate before admission; this is a filesystem barrier, not network isolation.
The metadata/storage buffers and private-discovery policies retain existing limits.
An output path is still required and validated at start. Remapping/rename and wider
native capacity remain separate unfinished contracts. No Tofu file was changed here.

The gate uses a fixed inline Io.Event and the current worker. Its absolute deadline
is inherited from the transfer; admission does not renew it. Time is checked after
wake before any file open. Cancellation is checked before and after waits. Spurious
timed-wait returns do not become early Timeout: the worker rechecks cancellation,
permission and the actual deadline. An initial implementation misreported a pause
as Timeout; the preserved RED and corrected wait loop cover that defect. No Zig
standard-library or dependency patch is used.

V1 gates before files.open. Both static and controlled v2 paths gate before
storage.open_native, covering direct v2, BTMH, hybrid and imported metadata paths.
Metadata import identity/layer validation still precedes worker/network/filesystem
effects. No allocator, queue, worker or production dependency is added. The current audit reports Engine 31,459,776 bytes, Live stream state 8,552 bytes
and 19,716,864 bytes reserved per native bridge. Compared with the recorded
pre-admission audit, Live grows by 8 bytes; Engine and bridge sizes are unchanged
because the enclosing layout retains its padding. Its 32 TCP exchanges balance
64 task-slot acquisitions/releases after startup with zero slots left and zero
denials. This audits the fixed I/O pool; it is not a heap trace of every transfer.

## Wire compatibility

Native operation 32 admits a handle through the existing 40-byte ZTE1 header; all
payload lengths, flags and timeout fields are zero. Operation 30 export and 31 import
are unchanged. Bit 16 adds deferred storage to all download-start header variants:
legacy/HTTP-DHT/TLS, auto-seed, direct v2, v2 auto-seed and imported metadata. V1
bit 8 remains invalid outside the imported envelope; old unsupported bits still fail.
Existing clients sending zero defer flags retain their original behavior. An older
binary rejects the new flag explicitly; there is no fallback to immediate storage.

## Verification and limits

The targeted native graph passes 13 tests including 4 import tests: gate metadata and
absolute deadline, cached v1 static/dynamic rehash, pending pause/resume, duplicate
grant, v2 static/dynamic removal before output, expiry and strict binary controls.
ABI matrices check every supported flag combination and truncated payload headers.
The SDK codec graph passes 43 tests/598 assertions. Type checking passes 456 source and
71 consumer files; whole-SDK lint passes 244 files at the recorded snapshot.

The real network target zig build test-storage-admission-sdk passes 14/14 steps:
12 Bun and 12 Node cases over TCP/uTP and v1/v2/hybrid, static/dynamic. V1 static uses
imported metadata; v1 dynamic uses a magnet plus automatic seeding. V2 static uses
a BTMH magnet; v2 dynamic uses direct metainfo plus automatic seeding. Hybrid static
uses direct metainfo; hybrid dynamic uses imported BTMH metadata plus auto-seeding.
Each holds metadata-only mode 100 ms twice, checks no output directory or data-block
requests, pauses/resumes before permission, exports owned metadata, grants twice,
then compares every file and the global verified bitmap/counts after completion.
The peers are the existing independent JS fixtures and Zig uTP sources, not an
independent libtorrent campaign for this new API. No browser or native WebRTC result
is inferred. Tracker URLs are removed from this full-selection fixture because
its shared tracker intentionally rejects completed events for partial-download tests;
those existing assertions and production tracker behavior remain unchanged.

The same new SDK runner fails against the earlier frozen addon with
InvalidEngineRequest before download. Raw RED/GREEN and intermediate compiler,
type/lint, fixture and cancellation failures are retained. The old 128-immediate-
resume stress remains separate evidence for TCP cleanup. No throughput, memory-
usage advantage, WAN result or full replacement is claimed. Broader current-source
native/SDK checks must finish before this milestone is qualified for a new package.

The first broad native pass after this change found an obsolete ABI test that used
operation 32 as an unknown opcode. It is now a supported operation. The negative
test uses 33, while the new admission-control tests validate 32 and its reserved
fields. This failed broad run is retained separately from subsequent checks.

The corrected full native graph passes 21/21 steps: 1,870 tests pass and one
host-alias test is skipped. Format and build pass. The full SDK graph then starts
sequentially; it is not yet counted as passing. The qualified native CLI and the
source snapshot are archived with verified hashes in verification/storage-admission/.

Concurrent uTP benchmark progress instrumentation changed build.zig, tcp.zig and
utp_download.zig after the successful native graph compiled its binaries. The
original source archive matches the native qualification; these subsequent source
deltas are archived separately and are included in the SDK compilation. The native
success is not presented as qualification of those later additions.

## Qualified delivery checkpoint

The sequential full SDK graph finishes successfully: 91/91 steps. This includes
the 24 admission network cases and the existing selection/resume tests. The earlier
SDK ENOSPC failures and initial ABI failure remain separate retained runs. Type
checking and lint results above precede the concurrent benchmark instrumentation,
which changed no SDK TypeScript source at this checkpoint.

The native-only frozen SDK is available at /tmp/zt-storage-admission-sdk and is
archived as verification/storage-admission/frozen-sdk.tar.gz with per-file hashes
in frozen-sdk.json. Both Bun and Node load the package through default native
paths, reach the new admission opcode and close successfully. Browser/WebRTC
engine work and a production Tofu migration are not delivered by this archive.
No new benchmark was run here. Full native and SDK source versions differ only
by the recorded concurrent instrumentation delta; they are not merged into one
fictitious source qualification. Remaining global goal criteria stay active.
