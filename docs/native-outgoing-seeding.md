# Outgoing seed connections: targeted qualification in progress

This work is not qualified. It is later than both the qualified file-remapping
checkpoint and the inspector/CLI checkpoint whose full SDK failed.
No Tofu source or production engine was modified.

The real Tofu `NativeTorrent.addPeer` sends connectPeer independently of transfer
mode (`Tofu/src/api/modules/torrents/native.ts`). Previously Engine.connect_peer
rejected every seed-mode request with InvalidEngineOperation. The current
prototype dispatches seed mode using seed_transport, without reading uninitialized
download/v2 options, and retains the running-state and uTP endpoint validation.

The shared seed server now accepts an outgoing-address work item, consumes the
existing128-contact inbox by revision, and wakes its Select through a coalesced
notification. It keeps the original two peer workspaces and accept worker. No
polling loop, new worker, production dependency or runtime allocation was added.
An accepted incoming connection can be retained in one bounded pending slot while
both peer workspaces are busy. It is closed during cleanup, before reuse. Manual
attempts use connected counters, not incoming accepted counters. V1 and v2 use
TCP/uTP dialers; hybrid outgoing handshakes initiate the v2 namespace. V2 PEX uses
the actual remote dial endpoint and outgoing flag. Seed peer failures now include
connection refusal and address-family/address-unavailable errors. Storage errors
are not converted to peer success.

Evidence in `verification/seed-outgoing`:

- Existing inbox/server foundation:15 focused passes, including import roots.
- One new coalescing/revision-delivery test and one v1 outgoing TCP/uTP test
  produced17 focused passes. Its16 repetitions per transport complete32 native
  start/upload/stop cases, with a concurrent incoming peer and exact3-byte
  uploads on both connections. This one intermediate pass does not qualify the
  current source or prove the race resolved; its source was not independently
  frozen before the next edit. Its binary and complete logs are preserved.
- The first run times out180s. Its original source, binary, logs and sampled
  stacks are archived. The test waits in fixture Future.cancel while the seed
  server remains in Select.await and its accept worker waits in accept.
- Adding an explicit checkCancel at the dispatch-loop boundary yields an initial
  pass, then the32-cycle pass above. A subsequent build with a finite-limit
  regression times out90s during the repeated test, before the finite-limit
  test runs. Therefore cancellation remains intermittent. The second timeout
  is failed/incomplete evidence, not an observation timeout to restart blindly.
- A narrow existing v2 incoming compatibility selection passes, including
  hybrid namespaces, IPv6 uTP, retained listeners and dynamic HAVE/read paths.
  This does not test outgoing v2/hybrid peers.
- An incoming-only libtorrent C++ downloader compiles after copying the missing
  phases.hpp dependency. The original missing-header compile failure remains.
  Both outgoing transports and DHT/LSD/PEX are disabled in the downloader; it
  prints a listener and requires verified download/flush. Its compiled source
  closure and binary are archived. It has not yet run in interoperability tests.
  The future driver must also verify that its generated metainfo has no tracker
  or webseed routes, to exclude alternate data sources.
- The current five modified native source files, failed-test executable,
  earlier successful executables, C++ reference closure and binary have a
  verified archive/readback. Zig formatting passes. No full build/native/SDK
  success is claimed for this prototype.

Next requirements are to isolate and correct the cancellation race, prove
bounded queued/incoming cleanup and finite limits, then run actual Engine/SDK
v1/v2/hybrid outgoing TCP/uTP interoperability under Bun/Node, pause/resume and
IPv4/IPv6 against the incoming-only C++ client. Global checks, resource audit,
package consumption and production Tofu validation follow on an immutable source.
Hybrid v1-only outbound fallback, simultaneous dual-swarm, automatic seed peer
refresh/recycling, broader catalogue capacity and other required APIs remain open.


## Later cancellation diagnosis and readiness correction

The earlier timeouts above remain failures. A minimal server without BitTorrent
traffic reproduced the cancellation hang. Instrumented task creation recorded
`groupConcurrent` consuming the cancellation while allocating a new task through
the test SafeAllocator stack capture. The production correction blocks cancellation
only during task creation, restores protection before continuing, commits the
connection ownership, then checks cancellation at the dispatch-loop boundary.
Diagnostic sources, executables and relevant installed Zig standard-library sources
are pinned in `verification/seed-outgoing/cancel-diagnosis.tar.gz` and its manifest.
The final production path contains none of the tracing helpers.

The protected path passes19 focused tests, including1000 minimal completion/cancel
races,32 mixed incoming/outgoing TCP/uTP cycles, finite connection limits and inbox
revision delivery. Adding the readiness regression yields20 focused passes.
These bounded regressions do not prove the original SDK duplicate peer-id/EndOfStream
race universally resolved.

The separate inspector/CLI frozen source reaches native2423 passes/one skip and
passes its audit, but its full SDK terminates FAILED at152/167 steps. The failing
Bun v2 seeding test observes listening while progress is still verifying. The later
source publishes the seeding phase before listener readiness, and Engine snapshots
read the listener publication before progress. A deterministic gated writer test
fails with the old ordering (`expected .seeding, found .verifying`) and passes after
the correction. Existing SDK phase assertions are unchanged.

The later source also forwards the live peer inbox through automatic v1/v2 seeding.
A new real SDK driver covers24 cases per runtime: v1/v2/hybrid, TCP/uTP, IPv4/IPv6,
standalone seeds and offline-rehashed automatic seeds, plus pause/resume and cleanup.
The incoming-only C++ reference is mandatory; generated metainfo is checked to
exclude tracker and webseed routes. Running this driver against the older qualified
addon fails with InvalidEngineOperation, as expected for the missing seed operation.
This is a genuine pre-change failure, not successful interoperability evidence.

The immutable ready source at `/tmp/zt-seed-outgoing-ready-snapshot` has991 files;
`ready-source-manifest.json` and `ready-sources.tar.gz` were independently readback
checked. Its format and build pass. Its outgoing SDK/C++ run is in progress; no
runtime result, full native/SDK, package, production Tofu or benchmark qualification
is claimed for that source yet. Earlier prototype descriptions above are historical.


The ready frozen source now passes the actual outgoing SDK/C++ gate13/13 steps:
24 cases under Bun and24 under Node, all exact transfers, with archived fixture
readback and byte-identical installed/test addons. The original unchanged v2
seeding scenario also passes separately under both runtimes; the I/O audit passes.
The first full-native attempt fails from NoSpaceLeft during compilation and fixture
creation (102/408 passed,8 failed,298 crashed); its complete terminal failure is
preserved. An inactive derived test executable was removed only after verifying
its exact existing archive member;17 other inactive emitted test executables were
archived/readback checked and compressed byte-for-byte, recovering1908752384 bytes.
A native retry uses the unchanged source and a separate log prefix after this disk
recovery. No full-native/full-SDK/package or production result is claimed yet.
See verification/seed-outgoing/ready-targeted-result.json and gate statuses.


After disk recovery, the unchanged ready frozen source passes the complete native
23/23-step graph:2413 executed passes/one skip, with five other test groups cached.
Do not interpret the lower executed count as the total suite inventory. Its native
status, source-integrity check and original failed attempt remain separate in
verification/seed-outgoing. The full SDK qualification is now launched with all
five explicit reference options; its terminal verdict is still pending. No newer
package, production Tofu or benchmark qualification is claimed.


The ready full SDK is not green: its still-active graph has reported a Node
outgoing V2SdkDeadline in v1/uTP/automatic/IPv4 and a Bun generic hybrid IPv6
HashRequestRejected. Node per-case fixtures/logs have a verified failure archive.
The original generic helper removed its failed fixture during cleanup; its frozen
source and full raw error remain, and a diagnostic copy now retains failed fixtures
and records both source/download snapshots. No package gate can pass from these
results. A separate working super-seed implementation has targeted controller,
v1 TCP/uTP and v2/hybrid hidden-piece tests, an optional seed flag and codec tests,
but is unqualified and suspended for this diagnosis. See native-super-seeding.md.


## Qualification update: proof fallback and super-seed candidate

The ready991 full SDK run terminated **FAILED:160/169 steps, three failures**.
It is not still running. The failures were Node outgoing seed V2SdkDeadline,
Bun generic hybrid IPv6 HashRequestRejected and an obsolete live-peer test which
still expected seed peer admission to fail. Original statuses and raw logs remain.
The isolated outgoing diagnostic reproduced a libtorrent fixture admission race:
its listener was advertised before the torrent accepted peers. Waiting for actual
torrent readiness in a separate frozen C++ reference gives24 exact cases under
Node and24 under Bun with the same old addon. Corrected live-peer expectations
pass separately under both runtimes. These probes do not establish universal
pause/reconnect race freedom.

The original generic error did not reproduce in five Bun and five Node diagnostic
matrices. A controlled same-port TCP proof rejection/uTP proof source then exposed
a missing phase-local fallback: the old implementation fails with HashRequestRejected.
The correction retries only that rejection in the authenticated layer acquisition
phase when transport is automatic; explicit TCP and invalid alternate proofs retain
their errors. Sixteen native targeted tests and20 SDK cases under Bun/Node pass.
The original failure's precise peer topology was not retained; this controlled
regression is not proof that every cause of the original error is resolved.

The newer994-file proof-fallback snapshot also includes super-seed uploaded-piece
tracking, preventing a wait on an offer the recipient already owned before any
upload. Its format/build pass, but the first global native qualification fails
from compilation NoSpaceLeft (19/23 steps;457 passes/one skip); it is retained as
failure. Compression of56 archived/readback-verified inactive build artifacts
preserves bytes/path/mode/mtime and recovers observed free space from502185984 to
4223000576 bytes. Known old and candidate addons each reopen/close successfully
under Bun and Node. A distinct recovery run now validates the unchanged frozen
source and pinned references before native/audit/full-SDK gates. It has no terminal
success yet. See verification/hash-reject-transport for source manifests, archives,
original/recovery statuses and complete logs. A separate real two-libtorrent-peer
super-seed mesh is being tested. No new package, Tofu, benchmark or full-goal
completion is established by these targeted results.


## Terminal checkpoint results: native and SDK

The earlier proof-fallback frozen source completes native23/23,2374 executed
passes/one skip plus cached groups, I/O audit and full SDK171/171. Its source,
source archive, runner/reference hashes, complete terminal logs and three emitted
artifacts are independently verified in
verification/hash-reject-transport/independent-recovered-integrity.json. The
original NoSpaceLeft attempt remains failed. SDK elapsed time is2061.365s; this
functional run is not a quiet performance benchmark.

The newer super-seed redistribute snapshot separately passes format, default
build, SDK build,23 focused tests, complete native23/23 (2446 passes/one skip) and
I/O audit. Its source and archived/installed artifacts are independently verified
in verification/super-seeding/independent-redistribute-native-integrity.json.
Full SDK171/171 does not include these later controller changes. Exact emitted
artifacts and retained complete/partial C++ outputs across four checkpoints are
archived with590 files and verified readback; failed interop statuses stay failed.

The latest C++ fixture corrects an overstrict preowned-peer assertion: empty peers
still require actual exchange in both directions, while partially preowned peers
may validly exchange in one direction. Both downloads must start with the expected
availability and finish with exact full contents. A failed old assertion where
both clients had completed is independently byte-compared against the same-format
successful exact case; its original status remains FAILED. Genuine three-of-four-
piece deadlines are separate and still open. With unchanged30s limits/default
choke settings, the new matrix passes12/12 under Bun and11/12 under Node; Node
v2/uTP/preowned still times out. The overall super-seed interop gate is not green.

Bounded memory-only traces reproduce the deadline and show the final HAVE send
returns, then an eventual normal peer EOF without uploading that final piece.
They do not establish the timing or reason of the peer closing. A read-only
one-second stack sample and a C++5s peer snapshot are retained; in one failed
case the incomplete C++ peer has no remaining connections at5s. Disconnect-alert
capture is the next diagnostic. These instrumented overlays are separate from
production and are not full native/SDK or performance qualifications. No reserved
uTP connection file, Tofu source, measured benchmark result, publication or deploy
was changed. Live super-seed control, prepared-update admission and automatic
seeding integration remain open, alongside the original broader goal requirements.
