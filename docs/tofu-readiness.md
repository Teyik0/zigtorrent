# Tofu replacement gates

Status: incomplete. Passing a checkpoint does not make the complete engine a
replacement for Tofu. This index separates current evidence from the requirements
that remain. It must be checked against the current sources and actual product
routes before closing the global goal.

## Required behavior and evidence

| Gate | Current evidence | Evidence required to close |
| --- | --- | --- |
| Native pause/reconnect | Bounded TCP half-close/drain and buffered-control fix. The later [sealed rate/public-chain checkpoint](native-public-chain-sdk.md) passes native23/23 and SDK103/103, then a separate128-cycle immediate-resume campaign across16 exact64MiB C++ transfers under Bun/Node. Original duplicate-peer-id/EndOfStream failures and earlier campaigns remain separate in [the investigation](native-sdk-reconnect.md). A later [idle-test cancellation diagnosis](native-idle-seed-cancellation.md) preserves an upstream debug-allocator cancellation reproducer and restores infinite-listener tests on the production runtime:400 repeated cases and native23/23 pass. | Repeat relevant stress after the final browser/WebRTC/product integration, including cancellation, metadata/data connections and exact revalidation. These samples do not prove every intermittent race eliminated. |
| Live discovery and lifecycle | Manual download peer admission and tracker/DHT publisher reannounce; automatic contacts pass60 exact focused cases. Frozen SDK97/97 passes in [rediscovery](native-rediscovery.md). Later [managed waiting](native-persistent-discovery.md) passes24 native/two C++ focused transfers; native21/21 and SDK99/99 now pass. | Integrate and validate managed waiting in Tofu; validate the [read-only DHT refresh](native-readonly-dht-refresh.md) in Tofu. Outgoing seed connections now pass48 dedicated SDK/C++ cases on a later frozen source; complete global/package qualification remains pending (see [outgoing seeding](native-outgoing-seeding.md)). Its isolated native21/21 and SDK101/101 qualification now pass. Explicit exhaustion/removal behavior under the actual product workload. |
| Metadata, storage and streaming | Authenticated v1/v2/hybrid import/export, deferred storage admission, reservations/fences and revalidation. Tofu's separate stream milestone reports70 assertions on the older incoming-PEX package. | Production file routes and cancellation use the SDK, with multiple readers, selection changes, pause/resume, remove/close and offline repair validated in Tofu. |
| Tofu control contract | SDK Engine has download peer injection, reannounce and global/local download/upload limits. The [rate/public-chain package](native-public-chain-sdk.md) passes SDK103/103 and real Bun/Node v1/v2/hybrid TCP/uTP rate scenarios. Its72 files, default package consumption and renewed reconnect stress are qualified for that frozen native source. The earlier unqualified preview and64MiB Timeout remain archived. | Validate rate controls in production Tofu, validate the qualified native creation and immutable file remapping routes in the product, validate the newer live-super-seed control (frozen SDK171/171 and36 C++ mode cases), then implement and test required proxy, LSD and port-mapping calls. Preserve their semantics or obtain an explicit product decision to remove a surface. Missing APIs are audit findings, not all reproduced network failures. |
| Peer and swarm behavior | Incoming v2 PEX and explicit TCP/uTP paths have independent regression/interoperability evidence. [Outgoing v2 PEX](native-v2-outgoing-pex.md) now passes16 real three-process cases and separate minute-cadence drop tests; [Direct v2 auto transport](native-v2-transport-fallback.md) passes native23/23 (2318 tests/one skip), SDK111/111 and package-name Bun/Node stalled-TCP/C++ IPv4/IPv6 transfer/offline checks in the75-file `/tmp/zt-v2-auto-transport-sdk` checkpoint. [Generic start auto](native-generic-transport-fallback.md) now passes frozen958 native23/23 (2332 passes/one skip), audit and SDK auto17/17; its full SDK graph passes113/113 and the75-file `/tmp/zt-generic-auto-sdk` package passes8/8 consumer groups. Later [family discovery fallback](native-family-fallback.md) passes native23/23 (2339 passes/one skip), audit and targeted SDK auto/family17/17 each on960; its complete SDK passes119/119. The subsequent [imported-data checkpoint](native-family-data-fallback.md) passes native/targeted SDK but its full graph fails102/135 with two magnet_drip Timeouts; the source and failures are retained. The combined [dynamic data correction](native-dynamic-family-fallback.md) passes64 focused native tests, Bun/Node v2 SDK and eight independent C++ late-prefix cases, with the full frozen graph pending. Broader live/PEX/WAN family coverage remains open. Its outgoing-PEX frozen native graph passes23/23 (2302 tests/five skips), the complete SDK retry passes107/107, and a75-file local package is sealed at `/tmp/zt-v2-pex-sdk`. The later TCP-listen-port-over-uTP overlay has separate native and targeted SDK evidence. The [listen-port prerequisite](native-v2-pex-listen-port.md) adds validated TCP port negotiation; its qualification is tracked separately. | [Useful outgoing v2 PEX](native-v2-outgoing-pex-plan.md), automatic transport/family fallback and simultaneous hybrid dual-swarm participation as required by replacement. Do not infer them from a listen-port field, incoming PEX or sequential v1/v2 tests. |
| Private v2 start contract | Generic imported private-v2 admission intentionally rejects unauthorized `x.pe`, DHT, foreign trackers or metainfo with no tracker. A [real authorized-tracker audit](native-private-tracker-admission.md) verifies the allowed path; direct `start_v2` is a separate explicit route. | Validate the actual private-torrent Tofu flow while preserving source isolation. A rejection of an injected peer is not evidence that the generic private API is absent. |
| Capacity | Default two native slots, with qualified frozen978 startup admission1..5; occupied until remove; two data peers, bounded additional incoming peers,16 reservations/64 fences per torrent. [Measured budgets](native-sdk-engine.md) name the frozen source. | Capacity/admission that handles actual Tofu concurrency and long-lived torrents, with bounded peer recycling and explicit overload results. Never hide the limits behind a libtorrent fallback. |
| TLS trust | [Default runtime-bundled roots](native-default-tls-trust.md) are in the frozen75-file macOS aarch64 package: native23/23, SDK103/103, package-name Bun/Node consumption and exact public HTTPS/private-override rejection. The256KiB/256-root store retains16KiB per certificate. The later [admission cache](native-tls-anchor-validation-cache.md) is included with outgoing PEX in the75-file `/tmp/zt-v2-pex-sdk` checkpoint, whose complete SDK retry passes107/107. Its Node public HTTPS check initially fails HttpInvalidResponse, then passes unchanged on retry; that intermittence is retained. | Validate HTTPS/WSS and explicit trust configuration in production Tofu. P-521, OS/user trust policy and broader path-building remain open; the public final-event Timeout remains observable. Neither the bundled-root package nor the cache proves production Tofu/WSS integration or whole WebPKI equivalence. |
| Browser and native WebRTC | Separate work owns browser persistence/verified reads and native ICE/DTLS/SCTP. [SCTP sender](native-sctp-send.md) describes exact512KiB each way with Chromium and bounded loss/reorder recovery. | Browser factory parity for the actual Tofu contract; complete native signaling, DataChannel negotiation and BitTorrent transfer through Tofu's real WebRTC test. Diagnostic SCTP traffic does not satisfy this gate. |
| Production Tofu integration | Neighbor docs/zig-migration.md still identifies production NativeClient/service/stats/network/creation paths using libtorrent. This thread owns core/SDK; that thread owns Tofu. | Product tests exercise the replacement engine on production paths, including persistence and restart, without delegating unsupported operations to libtorrent. Validate the dedicated WebRTC work before declaring completion. |
| Runtime/resource rules | Fixed structures/startup reservations and I/O pool audit:64 balanced acquisitions/releases, peak24, zero denial/in-use in the rediscovery checkpoint. | Final format/build/test gates, meaningful malformed-input/resource/cancellation cases, source review and transfer-level evidence for bounded memory/no production allocations after startup. Structure/pool audits are not whole-process heap traces. |
| Native/reference performance | Incoming-PEX refresh:50/51 qualified cases,264 samples;1GiB blocked by disk. C++ libtorrent is standalone in its measured native path. | Updated comparable final native/C++ artifacts, validated outputs and repeated CPU/RSS/latency/throughput samples, with quiet and contended runs separate. Keep source/binary/log/hash provenance and report blocked/failed cases. No Bun/Tofu in the measured C++ path. |

The uTP optimization thread owns connection.zig and bench/utp/run.ts. Its quiet
comparisons and stress/fuzz evidence must be reviewed separately; this index does
not promote preliminary measurements under contention into qualified results.

## Version boundaries and sources

The frozen automatic-discovery candidate has native21/21 passing steps with1950
executed passes, one host-alias skip and three cached groups. Its SDK graph
passes97/97. /tmp/zt-rediscovery-sdk has70 archived files and is qualified for this
native checkpoint; default Bun/Node loading and native control smoke checks pass. Later HTTP minimum hints also pass native21/21 and SDK97/97 on their separate
822-file snapshot. Later managed waiting passes native21/21 and SDK99/99, plus eight additional imported-magnet cases. These
results do not qualify subsequent shared SCTP edits.

The initial benchmark evidence, refresh and uTP work remain separate from these
functional checkpoints. The [refresh report](../bench/suite/results/2026-11-03-refresh/REPORT.md)
records its own artifact and disk boundaries. The [upstream report](../bench/upstream/README.md)
records119/119 C++ CTest executables passing and77/104 Zig admission agreements
with27 documented differences. The C++ test result is not Zig equivalence.

The neighbor's docs/zig-migration.md and
docs/verification/zig-migration-reference.json are the product contract references.
Current Engine methods are in sdk/src/types.ts; native slot/admission rules are
in src/session/engine.zig. Keep those sources authoritative when this index ages.

A read-only refresh of the Tofu contract is pinned in
verification/tofu-contract-current/reference.json. Its production dependency still
uses the incoming-PEX checkpoint; current live peers, reannounce, rates and family
fixes are not thereby integrated. Queue disabled/force-start behavior is distinct
from the configured five-active limit. Preserve product queue stop-before-start
ordering, durable logical torrents and paused/completed metadata when designing
bounded active workspaces. No capacity change or product validation is claimed.


Native v1 file/directory creation now has Engine.create_torrent on Bun/Node.
The [creation delivery](native-creation-sdk.md) passes the dedicated15-step SDK
gate,239 unit tests and six exact C++ transfer cases across the two runtimes.
Frozen976 native passes2399 tests/one skip with format/build/audit and complete
SDK163/163. The77-file /tmp/zt-creation-sdk package passes18/18 Bun/Node consumer
groups, including independent C++ creation transfers. This does not
validate production Tofu creation, lift the64-file/native metadata bounds or
add v2/hybrid/browser creation. The existing CLI remains a separate file path.

The [configured-capacity candidate](native-configured-capacity.md) adds startup
admission1..5, keeping default2 and reserving a five-slot static bound. Its focused
five-seed/ten-TCP-peer test passes; complete qualification and actual SDK/C++
capacity tests are queued on a separate978 snapshot. Paused slot retention,
durable product catalogues and the wider mixed workload remain open. This does
not close the capacity gate or qualify a production migration.

The [file-remapping admission](native-file-remap-admission.md) is connected through
core, ABI42 and SDK starts/seeds. Its19-step dedicated SDK gate and12 mapped
TCP C++ transfer directions pass under Bun/Node, including ignored verified reads,
selection, pause/resume, input reuse, metadata equality and offline zero writes.
The worker-stack crash and earlier helper/fixture failures remain archived.
Full frozen qualification is queued separately from qualified978 (native2402
passes/one skip and SDK165/165). Product translation must use immutable paths:
C++ padding indices and save-root prefixes do not match SDK payload indices.
The standalone Inspector remains v1-only; generic v2/hybrid pre-admission
inspection is a real remaining SDK/product gap, despite Engine.metadata support.
No production Tofu or mapped uTP/final performance completion is claimed.


Latest native/SDK qualification updates are checkpoint-specific:

- Immutable file remapping through Engine/ABI42/SDK passes frozen985 native2420
  with one skip, audit and full SDK167/167. The78-file /tmp/zt-file-paths-sdk
  package passes22/22 default Bun/Node groups, independently hash/readback checked.
  See native-file-remap-admission.md; product rename journals, mapped uTP and
  production Tofu acceptance remain open.
- Standalone native Inspector v2/hybrid and shared filesystem CLI/SDK creation
  pass the later source full native2423/one skip and real Bun/Node creation
  gates with exact CLI/SDK bytes plus C++ transfers. Audit passes after an
  explicit disk-margin stop; full SDK recovery remains live. See
  native-inspector-v2.md and native-cli-creation.md. No later package claim yet.
- Outgoing seed peer admission is now a later working prototype, not a missing
  opcode only. An intermittent cancellation hang remains reproduced, so this
  API is not qualified and the current worktree is not a production replacement.
  See native-outgoing-seeding.md. No new performance benchmark or global goal
  completion is established by these checkpoints.


The inspector/CLI full SDK recovery has now terminated FAILED (152/167 steps),
with complete logs and exit1, not a live or passing run. Bun v2 seeding observes
listening=true while the phase remains verifying. Later source corrects publication
ordering; its deterministic regression fails on the old ordering and passes after
correction. The later outgoing seed source also fixes a reproduced task-creation
cancellation loss (1000 focused races) and forwards manual peer injection through
automatic seeding. The ready991 source archive is readback verified; format/build
pass and its dedicated outgoing SDK/C++ run is in progress. No full SDK/package or
product/benchmark success follows yet. See native-outgoing-seeding.md and the
separate immutable gate logs in verification/seed-outgoing.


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


The unchanged994-file recovery now passes the native23/23-step graph:2374 executed
passes/one skip, with six other groups cached (not a complete suite inventory).
The I/O audit also passes. Full SDK is running with the five pinned references;
its result is pending. The separate first C++ two-peer super-seed mesh fails in
v1/TCP/empty: one peer completes and the other lacks one piece. An unchanged-addon
repeat at the default30s peer timeout, with1s libtorrent choke intervals, still
fails. These are real failed interop attempts, not passing super-seed qualification.
Their sources, logs and fixture paths remain in verification/super-seeding; the
cause is under diagnosis. Narrow wire/controller passes do not close that issue.


Super-seed follow-up: real C++ mesh now exposes a final-offer deadlock and an
intermittent v2/uTP/preowned failure. The current controller releases completed
assignments, accepts cross-peer evidence without a redundant self-HAVE, retains
witnessed propagation after disconnect, and suppresses duplicate HAVE publication.
Each new regression fails before its change;21 focused tests now pass. The latest
publish snapshot passes format, default build and SDK build, with full two-runtime
mesh matrices running. Earlier candidates pass seven cases then fail the eighth;
an isolated unchanged-addon pass does not resolve that matrix failure. See
native-super-seeding.md and immutable verification/super-seeding logs/archives.
The older proof-fallback full SDK remains a separate active qualification; no
current full-goal, product, package or benchmark completion is claimed.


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


## Super-seed withdrawal checkpoint

The earlier three-of-four-piece C++ mesh stall is now traced to libtorrent
explicitly disconnecting the native source as an uninteresting upload-only peer.
Accumulated HAVE messages exposed a complete seed. A directional BEP54 withdrawal
preserves a hidden advertisement; its outstanding/future data requests are dropped
before upload-credit admission, including a wrapped512-request queue and zero rate.
The current994-file withdrawal snapshot passes format/default build/SDK build and36
focused tests,24 C++ matrix cases,12 repeated uTP cases, four single-piece normal
fallback cases and two valid imported-empty typed rejections under Bun/Node.
Prepared super-seed updates reject partial replacement before mutation; error373
is append-only. See native-super-seeding.md and withdrawal-result.json.
These gates do not include the complete new-source native/SDK graphs, live mode
switching, automatic completed-download superseeding, packaging or product routes.
The older proof-fallback SDK171/171 and redistribute native2446 are separate.
Tofu was re-read only: its production adapter still loads tofu-libtorrent.node.
No benchmark was collected and no global completion is claimed.


The withdrawal frozen source now also passes complete native23/23 with2453
executed passes/one skip, I/O audit and SDK declaration/type checks. The source
readback and complete terminal-log hashes are in
verification/super-seeding/withdrawal-native-integrity.json. Twelve valid direct
TCP wire cases (v1/v2/hybrid, immediate/zero-rate queued, Bun/Node) prove that
withdrawn requests remain silent while the next valid request succeeds on the
same connection. The unchanged older admission addon fails the same valid wire
driver by sending the withdrawn piece; its failure remains recorded. Test helper
extraction was separately replayed successfully with unchanged production inputs.
The full SDK graph is running on the frozen source, not yet qualified. The first
global launch stopped at its disk guard before tests; exact archived inactive
functional CLI copies were compressed without changing content, then a separate
recovered launch passed native/audit. No new package or product/performance claim.


The withdrawal full SDK has now terminated FAILED:168/171 steps, one failed
Bun utp_seed_network paced-relay group, with client ConnectionReset. Its full
terminal logs/status and unchanged994 sources, verifiers and runtime artifacts
are checked in withdrawal-sdk-failed-integrity.json. This is not still running
or globally qualified. The original helper deletes its failed payload directory
in finally; that missing original fixture is explicitly recorded. An unchanged
isolated run is separate diagnostic evidence, not a conversion of this failure.
The newer live-mode prototype independently passes35 focused native tests,
SDK unit13/13 (255 Bun tests and eight Node tests), format/build and12 independent
C++ outgoing mode-change cases across both runtimes, v1/v2/hybrid and TCP/uTP.
That prototype still lacks complete global qualification; no new package or
production Tofu/performance completion is established. Its contract inspection
also exposed an enabling check for dynamic downloads without a configured seed
listener; a regression fails before tightening that check and passes after.


## Live super-seed routing checkpoint

Native core/ABI/SDK now expose requested-mode query/set, nonempty globally
verified admission, peer retirement/redial and pause/resume persistence. A
separate fixed dynamic upload inbox avoids competing with downloader discovery.
Dynamic rehash defers active superseeding until global verification completes.
The996-file routing source passes53 focused native tests, format/default build,
SDK unit13/13 (255 Bun/eight Node tests),36 two-C++-peer mode cases across
standalone/dynamic/automatic, v1/v2/hybrid, TCP/uTP and Bun/Node, then complete
native23/23 (2460 passes/one skip) and I/O audit. Full SDK is running separately.
All36 cases require exact C++ outputs; completed-download cases reject premature
activation and preserve handle/mode/payload timestamps through offline resume.
The earlier dynamic failure and automatic-fixture immediate-resume-state error
remain recorded; the1114-file archive has independent readback verification.
See native-super-seed-live.md and verification/super-seed-live.
The prior withdrawal full SDK remains FAILED168/171 on Bun's paced uTP case.
Its isolated original group and eight diagnostic repetitions pass unchanged
artifacts, without proving a causal resolution. No new package, production Tofu,
performance improvement or global goal completion is claimed.


Native LSD is a confirmed Tofu call-contract gap. The initial bounded BEP14
packet codec now has seven tests reached through the root module, with no
allocation or recursion. Its997-file source snapshot and queued format/build/
full-native checks are distinct from the996-file live-mode SDK run. Multicast
sockets, service scheduling, private/proxy/interface policy, Engine/SDK routing,
independent C++ LSD transfers and production Tofu remain unimplemented/unqualified.
See native-lsd-plan.md; a packet parser is not a complete discovery service.


The latest native LSD transport checkpoint has997 packet and998 socket source
archives with distinct verdicts: the packet full-native counter test failed;
the998 retry passes2472/one skip and audit after preserving a NoSpaceLeft failure.
Real IPv4/IPv6 loopback multicast and C++ packet exchange pass. This closes no
Engine/SDK service or product gate: interface enumeration, scheduling, private/
proxy admission, peer routing and actual LSD-driven transfers remain absent.
See native-lsd-plan.md and its independent transport integrity record.


The newer live-super-seed80-file package at /tmp/zt-live-super-seed-sdk passes40/40
public-name Bun/Node consumer groups, including36 live standalone/dynamic/auto
C++ cases through default package loading. Independent package/source/verifier
readback is in verification/super-seed-live/independent-package-integrity.json.
This package excludes subsequent LSD work. It makes native superseed control
available for product integration; production Tofu remains a separate open gate.


The qualified996-source80-file package also passes a renewed independent sample:
16 exact64MiB C++ transfers,128 immediate pause/resume cycles across Bun/Node,
no duplicate-peer-ID source message and no observed SDK EndOfStream. Retained
workspaces, source logs and readback archives are separate from the old128-cycle
checkpoint. It does not close the final stress gate after remaining integration.
The separate999-source LSD policy passes native2484/one skip and audit with real
packet interop, but still has no Engine/SDK service or product route.


## LSD contract update

The newer1006-source Engine/SDK supplies lsd_start(), lsd_snapshot() and lsd_stop().
Automatic interface selection is captured at Engine startup on macOS; Linux uses
explicit interfaces pending its enumeration backend. The55-test focused gate and
Bun/Node memberships/private/loopback-binding/restart checks pass, as do exact
LSD-only native/native and independent C++ transfers. The focused archive and its
independent integrity report are linked in native-lsd-plan.md. The full native and
SDK graph is still being qualified. Its preceding1004-source SDK fails162/171 on
Node family fallback/uTP/PEX; isolated same-binary diagnostic success does not
repair that failed graph.

Tofu still needs to connect its lsd boolean and proxy/bind restrictions to this
service lifecycle, choose the real listener bind address and validate its product
routes. A loopback-only listener is intentionally excluded from LAN announcements;
automatic startup does not change its bind or silently expose a listener. Neither
this API nor packet/payload interop establishes production migration.


## Shared incoming session port: reproduced replacement gap

The read-only Tofu binding.cc configures one main libtorrent session listener on
listenPort (both wildcard families unless explicitly bound), then adds torrents
to that session. The native SDK currently opens listeners per seed Slot. A real
public-factory probe creates two different v1 torrents and starts both in the
same Engine on the first torrent's chosen loopback TCP endpoint: the first listens,
the second fails AddressInUse. This is now a reproduced contract gap, not only an
API-name audit. Its18-member source/runtime/Tofu-reference/fixture archive verifies
SHA256 f96145cbda14ec81214dff9a8c6d06c89a86cdc5dca401af02cf587c4ca4a0d0;
see verification/shared-session-listener/proof.json. The diagnostic exits2 and
remains failed; it is not part of the passing current native graph.

Preserving Tofu's configured port requires one Engine-owned incoming listener
and bounded routing by validated v1/truncated-v2/hybrid handshake identity, with
correct privacy, per-torrent quotas, pause/remove lifetime and port publication.
TCP/uTP and family behavior need separate proofs. Merely binding multiple sockets
to the same port, assigning different hidden ports, or exposing per-slot NAT
mappings does not establish the required routing and configured-session behavior.
This must be resolved before claiming complete port-setting/NAT integration.
