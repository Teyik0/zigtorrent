# Native live super-seed control

Status: implemented in the working native core/ABI/SDK, with focused interop
passing on the996-file routing snapshot. Complete native23/23 passes2460 tests
with one skip, and I/O audit passes. Full SDK qualification passes171/171 steps on the same frozen source. The80-file local package passes40/40 default-import consumer groups. Production
Tofu and performance remain unqualified.

## API and behavior

Native Bun/Node Engine exposes `super_seeding(handle)` and
`set_super_seeding(handle, enabled)`, returning `Result<boolean>`. The getter
reports requested mode. A standalone seed can also use the existing
`start_seed({ super_seeding: true, ... })` option. Dynamic/automatic downloads
must have `seed_after_download` configured; super-seeding does not create an
unconfigured listener. Enabling requires nonempty, globally verified storage,
including ignored pieces. Selected completion alone is insufficient. Premature
activation returns `SuperSeedingRequiresComplete` or a not-ready error.

An effective configured-mode change retires peer connections while preserving
the handle, listener, verified data and readers. Outgoing contacts are requeued
after their transport closes. Same configured values retain their revision.
The first explicit configuration establishes a revision for a previously
unmanaged low-level mode. Requested mode survives pause/resume. During dynamic
rehash, super-seeding waits for globally verified availability; partial uploads
continue under ordinary authenticated availability. One-piece torrents use
normal seeding even when super-seeding is requested.

Dynamic incoming uploads use a separate fixed128-contact inbox. It does not
compete for the downloader's discovery notification ownership. Engine peer
injection goes to that upload inbox for fully verified dynamic downloads with
an incoming listener; unfinished downloads retain their discovery inbox. Both
contact sets and the mode revision survive resume. Connections observe the
shared dynamic mode and retire when effective availability changes.

The implementation adds fixed storage, atomic mode reads, a bounded revision
and a mutex, and bounded bitfield/inbox scans. It introduces no production
dependency or allocation in the control/update/offer paths. This structural
inspection is not a whole-process allocation trace or a performance benchmark.

ABI operations43/44 use a separate strict16-byte `ZTSM` response. Existing
`ZTS6` snapshots are unchanged. Reserved request fields and nonboolean values
are rejected. SDK methods validate handles, sessions and response identity.
The new codec tests are included in the official `test-sdk-unit` graph.

## Current evidence

`verification/super-seed-live/routing-source-manifest.json` and
`routing-sources.tar.gz` pin996 files with verified readback. The routing build
passes format, default build,53 focused native tests and `test-sdk-unit`13/13:
255 Bun tests and eight Node tests. Its CLI/addon/WASM are pinned before interop.

`routed-matrix-result.json` passes all six runtime/source-kind groups:36 actual
cases covering standalone, completed dynamic and completed automatic seeds,
v1/v2/hybrid, TCP/uTP, Bun/Node. Each case starts with two independent empty
libtorrent C++ receivers, observes normal full availability, changes mode while
upload credit is zero, verifies both outgoing hidden connections are restored,
then requires exact contents in both downloads and peer exchange in both
directions. Dynamic/automatic cases reject activation before download completion,
then preserve mode, handle, data and payload timestamps through offline resume.
No deadline was increased and no forced process close counts as completion.

The routing snapshot corrects a genuine first dynamic failure: no outgoing
source connection was established because the incoming listener lacked an
upload inbox and did not consult dynamic mode. All original failures remain.
A separate automatic-fixture failure was an overstrict expectation that resume
must immediately return running; a completed auto-seed may already report
complete. Its corrected fixture still requires listening, exact reads, metadata
identity, mode persistence and unchanged payload timestamps.

A deterministic listener-admission regression fails before rejecting dynamic
downloads without a configured incoming listener and passes after. TCP/uTP
native regressions verify connection retirement and listener/data preservation.
Availability tests cover empty, boundary, maximum and oversized bitfields and
prove selection is not a substitute for globally verified data.

The first build recipe ran SDK tests before creating native/WASM artifacts; its
failure remains. A later capture-prefix collision also remains failed; the
unchanged routing source uses unique pinned prefixes for successful checks.

## Global qualification boundary

The older withdrawal snapshot separately passes native23/23 (2453 passes/one
skip) and audit, but its full SDK terminates FAILED:168/171, one Bun paced uTP
seed group with client ConnectionReset. Exact inputs, complete logs and unchanged
artifacts are retained. The same old binary passes the unchanged group alone
and eight additional diagnostic paced-only repetitions; these do not establish
a cause or convert the original failure into a pass. The original helper removed
its failed payload directory; diagnostic copies now preserve theirs.

The latest routing complete native23/23 passes2460 tests/one skip and its audit
passes; full SDK passes171/171 steps. Sources and terminal gate hashes
are independently checked in routing-native-integrity.json. The1114-file
checkpoints-artifacts archive has independent member/status readback verification
and preserves failed captures, partial/complete fixtures and available red-test
executables. Its SHA256 is
`de3803fedcad3887c826909cf1b747c49025653cd34166cfa252ed12aeb0ab23`.
The original archive excluded active SDK logs. Its terminal supplement now contains
all native/audit/SDK/controller logs and statuses with independently verified
member hashes; see routing-terminal-integrity.json. Supplement SHA256:
`7add9402790d6b08ace2e04f22b3bf85b4dcd973e75aeb71045eb5c998277bf4`.
The996 source files, source archive, verifier/reference inputs and all emitted
runtime hashes were rechecked after completion. Both full-SDK paced uTP groups
pass here; the older withdrawal failure remains failed.
The older proof-fallback SDK171/171 does not cover this live control. Tofu's
production adapter remains libtorrent on the last read-only inspection. Browser
and native WebRTC integration, other product APIs, final reconnect stress and
standalone native/C++ performance remain global gates.

## Local package consumption

`/tmp/zt-live-super-seed-sdk` contains80 files, with the routing addon SHA256
`100304e36b98fece159458ff37f026ac200cdfae7efe9e2282a3d588d97a6b62`.
All40 consumer groups pass through the public `@zigtorrent/sdk` package name under
Bun/Node with no explicit native_path. These cover smoke, v1/v2/family fallbacks,
creation/C++ transfer, configured capacity, immutable file mapping, outgoing
seeding, standalone mesh/witness/single-piece/admission/withdrawn-wire behavior
and live standalone/dynamic/automatic mode control. The live groups repeat the
36 two-C++-peer cases through the packaged factory rather than source imports.
All80 installed file hashes and archive members,40 complete terminal captures,
verifier/reference inputs and996 frozen sources have independent readback checks.
See verification/super-seed-live/independent-package-integrity.json.
Package archive SHA256:
`9514cbdb7489ccd04f94f937706f2e6c0c94c42d0a90dd9e50b52b21346f3bd8`.

This package deliberately reflects the qualified996-file routing source. It does
not include the later LSD packet/socket/policy work or establish production Tofu
migration, final reconnect stress or performance comparisons. The older failed
withdrawal SDK checkpoint remains failed.

## Renewed package pause/reconnect sample

The public-name80-file package now also passes16 exact64MiB v1 transfers with
128 zero-hold pause/resume cycles: eight rounds of eight cycles in both Bun and
Node. The original archived C++ source executable is restored byte-for-byte
(SHA256040e5f5df9efee713825828651e95d3f6c6e0634de3cbc70be464efd53093201);
its libtorrent library matches the archived hash. The same original control
harness changes only factory loading and retention/reporting, without increasing
its operation deadlines. All16 source stderr logs contain no duplicate-peer-ID
message; the SDK completes every cycle and every full payload hash. These samples
are separate from the prior128-cycle checkpoint and do not prove all races gone.

Both workspaces and every source/output are retained. Per-runtime fixture
archives have full readback and retained-file hash checks, including after
lossless compression performed once each runtime exits. The sealed archive also
contains harness, reference inputs, logs, package and source archive. See
verification/super-seed-live/reconnect/independent-integrity.json and
independent-sealed-integrity.json. Any recorded timings/RSS remain unqualified
functional diagnostics. No new native-vs-C++ performance comparison or production
Tofu validation is established.
