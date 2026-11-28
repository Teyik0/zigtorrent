# Native large pieces

This milestone preserves a concrete Tofu input contract: torrent creation accepts
4 MiB pieces and reuse admits pieces up to 64 MiB. Inspection previously accepted
these torrents while native transfer, resume, reads and seeding were limited to
1 MiB. The native execution limit is now 64 MiB on macOS and Linux for v1, v2
and hybrids. The first sections describe the frozen v1 milestone; the later v2
extension is detailed below. Browser execution and legacy portable geometry/proof
helpers retain their separate 1 MiB limits. This is not a complete Tofu replacement
or a performance claim.

The verification host for this checkpoint is macOS aarch64 with Zig 0.17.0.
The Linux implementation is present but has not been executed on a Linux host
at this checkpoint; platform support and executed platform coverage are distinct.

## Download and integrity

`storage/piece_stage.zig` owns a bounded anonymous temporary file and caller-supplied
147968-byte workspace. Each download worker receives at most eight outstanding
16 KiB requests. A 64 MiB piece has at most 4096 blocks. Out-of-order blocks are
written positionally; conflicting duplicates, invalid lengths and invalid indices
have explicit errors. Whole-piece SHA1 verification precedes destination writes,
verified-bit publication, HAVE and progress accounting.

During verification, the workspace records SHA256 for every captured block. Commit
rechecks those hashes before copying the same scratch bytes to destination storage.
Temporary-file modification after whole-piece authentication therefore cannot
silently replace committed bytes. These checks do not make a multi-file commit
atomic: an interrupted commit can leave an authenticated prefix, while the piece
remains unverified. Resume rehashes destination data and downloads incomplete pieces.

`session/staged_download.zig` shares bounded request scheduling between direct TCP,
the explicit CLI uTP path and native swarm downloads. All pieces in a torrent with
geometry above 1 MiB take this path, including its short last piece. This avoids
passing that geometry through the smaller portable download machine.

The global deadline, peer inactivity deadline, useful-progress deadline and oldest
pending request remain distinct. New accepted blocks refresh useful progress;
control messages, duplicate blocks and partial frames do not. Useful and request
budgets have a 3000 ms floor, while configured short peer inactivity remains exact.

## Resume, reads and uploads

Resume hashes existing pieces incrementally with 16 KiB scratch, including crossing
file boundaries. It does not need a whole-piece RAM buffer or a Stage file.
Incomplete anonymous stages are discarded on pause, cancellation and process exit;
partial-block persistence is not provided. Completed final pieces are retained and
revalidated on resume.

`storage/verified_piece.zig` hashes a complete source piece while capturing a requested
range from the same reads. Native `read()` still returns at most 64 KiB and rehashes
every touched piece on every call, including bytes in another file sharing that
piece. This detects changes outside the requested range. It also means that repeated
small reads of a large piece repeat disk and hash work; no speed improvement is claimed.

Seeders and the shared download-upload cache load large pieces into their private
authenticated Stage, then serve bounded blocks from it. A cached snapshot may remain
valid after the original source changes; it must never serve the changed unauthenticated
bytes. Cache misses reload and authenticate the source. Stage handles close when their
worker or serving connection ends.

## Platform and resource boundaries

The implementation uses an exclusive private temporary directory and file, unlinks
the file immediately, then removes the empty directory. Only its open descriptor
retains the file. Unsupported platforms reject large geometry with
`StagePlatformUnsupported`; no named-file fallback is silently selected. Temporary
space follows `/tmp`, independently of the selected destination filesystem.

Per Engine, two slots with two download workers and one shared upload cache each
permit at most six Stage descriptors and 384 MiB of staged file data. Persistent
seeding permits two clients per slot, hence four Stage descriptors and 256 MiB.
Automatic seeding starts after the download stages close. Native `read()` adds no
Stage descriptor. These are per-Engine application bounds, not filesystem reservation,
RSS, page-cache or process-wide limits. Each additional Engine multiplies them.
Disk-full and I/O errors propagate; admission does not reserve future disk capacity.
Each Stage creation also uses two temporary directory handles, closed before open
returns. The retained Stage-file limits above exclude these transient handles and
ordinary source, destination, network and runtime descriptors.

The 1 MiB fast-path RAM buffers remain. Stage adds fixed scratch and hash tables,
not a 64 MiB heap buffer per worker. Binding request/result buffers and JS-owned
results have separate budgets. Browser-internal memory is outside these guarantees.
See the current [I/O audit](io-memory-audit.md) for measured structure capacities.

## Verification status

Targeted native Debug and ReleaseSafe runs pass 29 cases, including real TCP
4 MiB plus a 32769-byte final piece, bounded 64 MiB staging, corruption, streamed
resume verification, truncation, deadlines and request backpressure. Stage tests
also inject partial writes and commit failure without filling the host disk.
The full Node and Bun large-piece runners pass seven cases each: exact 4/16/64 MiB,
corruption, pause/resume, multi-file streaming and selected-file download. Exact cases
compare every payload byte using bounded chunks. The corrupt case checks zero verified
and written counters and scans the entire admitted destination for untouched zero bytes.
Pause/resume repeats BEP9 but requests only the 32769-byte tail, never the verified
first piece. Streaming also mutates another file sharing the first piece, observes
`HashMismatch` from `Engine.read()`, restores the byte and reads successfully again.
The 4/64 MiB cases additionally test native seeding, large-to-small cache transitions,
source mutation and exact upload counters.

The frozen v1 Debug checkpoint passes 17/17 build steps and 1173/1173 tests, including
328 process integrations. ReleaseSafe unit verification passes 9/9 steps and
843/843 tests. Formatting and CLI build pass. The combined SDK/browser graph passes
57/57 steps: 128 Bun and six Node unit tests, 34 native runtime/runner combinations,
and 28 browser/reference scenarios. Its frozen checkpoint is recorded separately
in [progress](progress.md).

A subsequent bounded Stage lifecycle fuzz test uses a real anonymous file of at
most three blocks and an independent reception model. It covers reordered blocks,
duplicates/conflicts, reset, admissions, ranges, refusal before authentication,
wrong hashes and mutation after authentication. Its isolated suite passes 13/13
tests in Debug and ReleaseSafe. A campaign completes 10383 executions and 246 unique
cases without failure. The 400/9915 instrumented points reported for its isolated
binary are not Stage line coverage.

Reproduce the focused suites with `zig build test-piece-stage test-verified-piece
test-staged-download -j1` and `zig build test-large-piece-network -j1`.
The latter builds the SDK artifacts and executes the same real-peer scenarios under
Node and Bun. Bun currently uses the externally owned Node-API route; these results
do not validate the pending Bun FFI backend.

## Native v2 and hybrid extension

Native download, resume, read, seeding and lower-proof paths now accept power-of-two
geometry from 16 KiB through 64 MiB. Admission was opened together across native
layout/selection, storage, magnets/layer bundles, Engine and metadata ABI/TypeScript
decoding. Existing source, raw info, completed metainfo and layer-byte buffers stay
limited to 1 MiB. Native file count remains 64 and wire piece count 65536. Browser
download/seed and the old portable layout/proof helpers retain 1 MiB admission.

`storage/v2_piece.zig` authenticates data with streaming Merkle computation and,
for hybrids, SHA1 including virtual padding. A one-piece file uses its actual tree
height; a tail in a multi-piece file still reaches the full piece-layer height.
The helper captures ranges from the same authenticated reads and optionally fills
at most 4096 caller-owned leaf hashes. Wrong data yields HashMismatch; malformed
catalogue layers remain a distinct admission error. Hybrid padding is never stored
as a user file or added to verified/written real-byte counters.

The native v2 download workspace adds Stage and a 262144-byte proof workspace.
Large geometry always takes the staged path, including small final pieces. Resume
and Engine reads hash incrementally with 16 KiB scratch. Uploads during download
also use authenticated streaming capture, preserving the active Stage and receive
buffers. Their 64 upload/hash-request quotas remain in force.

Seeding connections keep a private authenticated Stage shared by data and proofs.
Cache misses revalidate the original file; hits may retain an earlier authenticated
snapshot after the original changes. Returning its recorded leaf hashes is safe
because they were authenticated before readiness. Reading actual staged bytes still
checks their block hashes, so Stage bitrot fails rather than supplying corrupt data.
Payload and hash outputs are not sent until authentication succeeds.

The proof tree has 8192 flat nodes, or 262144 bytes, supplied by the caller instead
of placed on a 256 KiB worker stack. Responses retain the 512-base-hash limit and
64-request connection quota. Some intermediate requests can scan up to 256 pieces;
memory is fixed and every source chunk checks cancellation/deadline, but this is
not a constant-I/O or speed guarantee. Seeder Stage reuse avoids reloading the
same authenticated source for each leaf page on that connection.

The old fixed 8388608-frame budget would reject newly admissible 200 GiB torrents
before completion. Each native transfer now adds the number of actual selected
16 KiB data blocks to that control allowance. The validated structural maximum is
276824064 frames, fitting u32, with no queue growth. Virtual hybrid padding is not
part of the requested data budget. Useful/global deadlines still reject control
traffic that supplies no useful data. Tests validate the 200 GiB and maximum
budgets synthetically without creating enormous files.

The current macOS structure audit after TLS expansion and fixed DHT listener reservation reports Engine
29764800 bytes, v2 download
1512944, v2 magnet 9043024, v2 seeder 3901440, peer 1622912 and automatic-seed
scratch 3901448. V1 swarm/slot storage remains dominant in the shared slot union.
V2/hybrid download retains at most one Stage per slot: two files and 128 MiB total
for two slots. Seeding still permits four Stage files and 256 MiB. These logical
capacities exclude transient directory handles, final data, page cache and RSS.

26 Node/Bun download/capture cases and 12 seeding/proof cases pass with complete
metainfo and SHA256-prefix wire identity. Declared geometry is 4/16/64 MiB; the
first fixture file is shorter by 49152 bytes, its next file is 32769 bytes and an
empty file follows. Tests compare all real bytes, metadata and counters, reject
wrong hybrid SHA1 despite valid SHA256, reject corrupt data without commit, resume
only missing data, and detect mutations outside a returned read range.
Seeder checks include paginated/nonzero/intermediate proofs, unknown roots, cache
transitions, corruption without a partial response and exact upload counters.

The seed fixture uses a three-second absolute connection budget at 4/16 MiB and
an explicit ten-second profile at 64 MiB. An initial
combined 64 MiB sequence reached EOF at 3016 ms after starting its final corruption
scan at 2404 ms: the server correctly stopped on deadline before it could report
HashMismatch. Separate proof/cache/corruption connections removed that combined
sequence, but the complete cohort still exposed only 70–140 ms of margin in some
64 MiB phases. Measured data/cache and corruption phases take 2.6–2.9 s locally.
Only the functional 64 MiB test profile was increased; production timeout policy,
integrity checks and the a→c→a cache-eviction sequence are unchanged.

Separate libtorrent 2.1.2.0 checks pass 14 scenarios with multi-piece 4/64 MiB
datasets: downloads in both directions, pure/hybrid BTMH and hybrid BTIH magnets.
An observer records actual BEP9 and piece-layer BEP52 request/response messages.
It does not claim lower-leaf proofs against that client. Four additional forced
SHA1 cases compare every hybrid byte and prove SHA256 handshake refusal before
data fallback and exact SHA1 handshakes during native seeding. The reference's
15/20-second lifetimes and native reference seed's 15-second peer budget are explicit.
See [reference interoperability](interoperability-v2.md).

Focused runners are wired into `zig build test-large-v2-network -j1` and the main
SDK graph. Global verification passes 1197 Debug tests, 867 ReleaseSafe unit tests
and the 61/61-step SDK/browser graph: 129 Bun, six Node unit tests, 38 native
runtime/runner combinations and 28 browser/reference scenarios. The 18 optional
libtorrent cases are separate from those graph counts. Exact logs, hashes and the
initial failed timing cohort are recorded in [progress](progress.md).

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
