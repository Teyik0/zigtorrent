2026-11-07 next Engine Webseed evidence prepared, SOURCE ONLY: the new
webseed_engine_test.zig exercises imported v1/v2/hybrid through Engine.start,
and direct v2/hybrid through start_v2, with no peer source, exact Engine reads,
progress and handle removal. Separate fixture identity checks precede transfer
behavior. It reuses the existing literal-wire HTTP Server after its owner
explicitly exported the type/run method. Root test reachability is added.
Formatting passes; no compiler/fixture was launched below the reserve floor.
The1042-file snapshot and its34-test pass exclude these later test/visibility
changes. Inputs are recorded in engine-e2e-source-only.json.

2026-11-07 Webseed suite now passes34 tests on the immutable1042-file snapshot
(23 behavioral and11 import sentinels, overlapping earlier admission tests).
This executes real HTTP crossing-file v1 and v2/hybrid integrity, peerless
schedulers, corruption fallback, cached magnet forwarding and the policy commit
gate. It does not execute full Engine.start transfers, public SDK Webseed API,
independent successful HTTPS/proxy or full build/native/SDK qualification.
Source hashes remain unchanged; readback archive SHA256:
5c593f07bced00f71d66278a35a9ffc7fd8d9e8e37cc0fc5d460de85425a6ad5.
The earlier low-reserve refusal remains NOT_STARTED, not a failed test. Compiler
lane is closed again with reserve below2GiB; RTC still needs a fresh explicit
assignment and its stricter4GiB starting margin.

2026-11-07 resumed-goal qualification: the1042-file integration snapshot passes
its focused Engine Webseed admission root,15 tests (four behavioral plus eleven
import sentinels). Source hashes remain unchanged. Admission verifies peerless
v2 only with explicit sources, input alias/size rejection, owned URLs/staging,
ban persistence and conflicting endpoint rejection. It does not execute the
HTTP schedulers, complete Engine transfer paths or full build/SDK graph.
Readback-verified source/binary/log archive SHA256:
e096a9dcec88d61f6d8922ddb11e512eb673ac35411ce797bcb87523d444280e.
The subsequent Webseed network-suite command was NOT STARTED: admission saw
2,079,465,472 bytes, below its2GiB threshold. RTC likewise returned its granted
slot without compiling when its stricter4GiB admission failed. Neither refusal
is a test failure or success. No compiler/test lane remains active.

2026-11-07 TCP SDK capture is terminal: exit124, external3600s limit including
its manual resource suspension; source hashes remain unchanged. The earlier
Bun generic-fallback exit1 remains a distinct observed test failure. Remaining
work is not converted into passing steps. Separate instrumented consumers with
the same retained addon pass60 Bun and60 Node cases (three full sequences each,
8s observation bound unchanged); this does not prove the original race fixed.
Readback-verified replay/failure/source/addon archive SHA256:
8a3472561622da995d2c587722c093a453f37ce19bc56f44c82dbd0fc44e06ef.
Core's first exclusive lane is terminal and released; no worker/compiler slot
starts automatically while reserve is below2GiB. The1042-file integrated
candidate remains formatted but uncompiled. No full SDK/Tofu qualification.

2026-11-07 focused verification completed in the core exclusive lane while
SDK scheduling remained suspended: TLS adopt_stream closure regression passes
8 tests (one behavioral plus seven import sentinels) on a distinct immutable
TCP-baseline-plus-TLS snapshot. DHT ABI passes15 (seven behavioral/eight import
sentinels) and SDK DHT codecs pass7 on the separate1023-file snapshot. Source
hashes remain unchanged. Both source/binary/log archives were readback verified.
This does not qualify HTTPS proxy transfer, the new network addon or full SDK,
and is not a fuzz campaign or performance measurement. Small compiler lane is
closed again; heavy SDK scheduling still requires a stable4GiB reserve.

2026-11-07 current worktree formatting now passes after the MSE/UPnP and
Proxy/Holepunch owner corrections. Capture:
verification/tcp-listener-restart/current-worktree-format-after-proxy-fix-status.json.
This is formatting only, not compilation or an immutable integrated checkpoint.

The suspended SDK aggregate already contains a failed step before SIGSTOP:
Bun generic_transport_fallback.ts exited1 with V2UtpDeadline after its8s
observation window (active connection, peer error, no useful bytes). Aggregate
capture remains live but no fixtures run while maker is stopped. The failed
step is separately recorded in sdk-known-failed-step.json. No timeout assertion
was relaxed and no frozen fixture changed. The working fixture now records leaf
case labels and both sender/receiver snapshots for the next reproduction.

2026-11-07 source follow-up: native Engine Webseed admission now forwards
explicit URL/numeric-endpoint sources through v1, v2 and hybrid paths, including
direct-v2 webseed-only operation and dedicated TLS trust without post-seeding.
The prior temporary v2 rejection is removed in source. These changes and their
new validation tests are NOT compiled/executed and enable no public SDK flag.
See native-webseed-engine.md and the source-only hash record in
verification/tcp-listener-restart/webseed-engine-source-only.json.
SDK scheduling remains suspended between completed fixtures due to disk reserve;
its capture process is live and no full SDK verdict is available.

2026-11-07 update: TCP restart native qualification passes23/23 steps,
2576 tests/one skip, and I/O audit passes. The full SDK graph is still running.
Its source remains immutable and excludes current worker changes. The completed
shared-download checkpoint/package proof is now sealed with366 readback-verified
members, SHA256e0a6df889ee607c2916506c0d424e1728589fdc93bee179b8e7538c2016d0b29.
It retains prior failures and does not qualify the current worktree.

Source-only Engine Webseed v1 admission now accepts explicit URL/numeric-endpoint
pairs, copies the catalogue and owns staging through removal/Engine close. It
requires imported torrent metadata and currently rejects v2 rather than ignoring
sources. The scheduler/forwarding handoff is returned but uncompiled. No SDK
Webseed API or capability is enabled. Source DHT options are separately frozen
for the next focused qualification; later fixture strengthening in the worktree
is not included in that first DHT snapshot.

After reserve dropped below2GiB, no new compiler was launched. Fifteen owned
regenerable compiler objects were journaled/hashed and reclaimed with no active
compiler/open file, and five inactive functional cache images were archived,
readback verified and transparently compressed with identical bytes/mode/mtime.
No benchmark artifacts or source/evidence were removed. Reserve remains below
the4GiB threshold for starting another heavy job; workers retain source-only lanes.

2026-11-07 restart: maintenance evidence is retained in
`docs/evidence/maintenance-20261107/cache-cleanup.json`. Core owns the first
exclusive compiler lane; workers currently edit sources only. No performance
collection is running or authorized in this lane.

TCP restart qualification uses the immutable 1020-file source
`/tmp/zt-tcp-listener-restart-20261107`, consisting only of the frozen NAT-service
baseline plus the exclusive TCP-listener correction. Source archive SHA256:
24368397bfe62cc184489b55de117b55c998afa219bf8939a721a13c8567f190.
Format and build pass; native, audit and SDK qualification are not yet terminal.
The snapshot excludes current Fast, Webseed, DHT, RTC and P0 worker deltas.
See `docs/verification/tcp-listener-restart/restart-source-manifest.json`.

The earlier shared-download checkpoint passed the full SDK graph175/175 and its
82-file installed package passed46/46 default-factory groups. The original failed
LSD driver attempt and mixed-source qualification remain failed and retained.
Subsequent NAT-service global qualification failed: shared TCP immediate raw
rebind AddressInUse, a zero-byte cached executable InvalidExe, and a concurrent
uTP integration timeout. Those failures remain separate from the new TCP run.
The native NAT-PMP service has34 focused passes but no Engine/SDK activation.

Current source-only DHT ABI/SDK changes expose read-only mode, explicit resolver
public bootstrap with a1..1000ms DNS deadline, and explicitly configured public
address. They are not yet compiled or qualified. Webseed owns a temporary
source-only swarm scheduler window; core retains Engine/ABI/SDK admission.
Static-seed Fast integration is reported by its owner, with independent
libtorrent/full SDK validation open; dynamic/swarm/magnet/superseed/RTC remain off.

The NAT-PMP boot-clock foundation now passes26 focused tests (19 behavioral,
seven import sentinels). The identical suspension regression fails when only the
production clock selection is changed back to awake. Both binaries and source/
log/specification/toolchain evidence are sealed in65 readback-verified members,
SHA2568d49b7c5f98890a8ddc5ca2b82db982e1da0d0c8b927921c5bfa02b51f921588.
The older25-test awake-clock verifier was stopped while queued, before any global
check. The1017-file boot source is immutable and its global checks are queued
behind the shared-download SDK/package jobs. Engine/SDK API, gateway discovery,
renewal service, publication and actual Tofu/real-router validation remain open.

NAT-PMP now has a native wire codec, serialized bounded UDP client and lease/
epoch foundation, without an Engine/SDK API or enabled product setting. Twenty-five
focused tests pass (18 behavioral, seven import sentinels), including loopback
loss/retry, wrong source port, malformed flood, refusal, cancellation and expiry.
The1017-file source is frozen independently. Required global native checks are
queued after the shared-download installed-package matrix. No real router was
configured; gateway discovery, renewal worker, publication and Tofu remain open.
See [NAT-PMP integration plan](native-natpmp-plan.md).

The shared-download immutable source separately passes format/build, native23/23
(2533 executed passes/one skip, plus cached groups), I/O audit and76 exact C++
downloads. Its complete SDK graph is still running; the46-group installed-default
package matrix waits for its success.

The replacement immutable shared-download style snapshot passes format/build
and the expanded independent C++ gate:38 exact downloads under Bun and38 under
Node. Cases include cached automatic/dynamic v1/v2/hybrid jobs with zero rehash
writes, shared endpoint, pause/resume, retired identities and another live owner.
Full native collection is running; audit/full SDK follow. The46-group default
installed-package matrix is queued strictly after a successful full qualification.
The earlier mixed-source attempt remains invalidated, with its failed status,
source/verifier changes and explicitly interrupted native capture preserved.

The public shared-TCP SDK checkpoint is now fully qualified: format/build,
native23/23 (2542 passes/one skip), I/O audit and SDK175/175. Its328-member
readback-verified archive SHA256 is
55cc281500ec498e3f8b63fdb03dad8084d9f584120648443c62b418f8b6fdb7.
It excludes the later shared-download manager changes and default-package/Tofu
consumption. The first shared-download global attempt is invalidated: its frozen
source was accidentally changed after format/build started. Its76 passing C++
downloads remain diagnostics only; native collection was explicitly interrupted.
A fresh immutable style snapshot will repeat every required gate.

Shared-download TCP routing is implemented in a separate frozen1013-file source.
Twenty-four focused native tests pass, including v1/v2 manager epochs, failed-worker
admission rollback, duplicate-owner isolation, and cached automatic/dynamic v2 and
hybrid seeding alongside another torrent on one actual endpoint. Source typecheck
passes. The extended Bun/Node/C++ test covers cached v1/v2/hybrid modes but has not
yet run; full qualification is queued behind the preceding SDK graph. This does
not implement downloading payloads from incoming peers, shared uTP/DHT, dual-family
binding or production Tofu. Initial compile/readiness failures are retained.
See [shared-download qualification](native-shared-download-tcp.md).

The1013 public shared-TCP SDK source now passes format/build, full native23/23
(2542 passes/one skip), I/O audit and the explicit Bun/Node/C++ interoperability
build gate. Its full SDK graph is running with the shared-C++ reference enabled.
The28-download standalone interop archive and all prior failed attempts remain
separate. Default installed-package consumption and product Tofu are not qualified.

The1013 public shared-TCP SDK source now passes17 focused native tests,5 codec/
facade tests and source/public-declaration type checks. Bun and Node public factories
with explicit addon paths pass28 exact independent C++ downloads (v1/v2/hybrid,
concurrent owners, pause/resume/remove/reuse). Its243-member readback-verified proof
retains the first C++ synthetic-padding fsync failure. Full native/audit/SDK
qualification is running after a separately preserved space-guard stop.
See [API, ABI, evidence and remaining gates](native-shared-tcp-sdk.md).

The preceding1009 native-only listener snapshot separately passes format/build,
native2535/one skip, audit and SDK173/173, with unchanged source/reference hashes.
It excludes the newer SDK commands/fatal propagation. Installed default-package
consumption, shared download/uTP/family routing and production Tofu remain open.

Current1009 source implements Engine.listen_tcp/listen_tcp_snapshot/listen_tcp_stop
for native standalone TCP seeds. Thirteen focused tests pass: distinct v1 owners
on one real endpoint, pause/resume/remove/reuse isolation, pure v2 and both hybrid
identities, corrupt-source rejection, slow-prefix expiry, stale admission epochs,
and five owners with ten active peers within the warmed runtime. Frozen format/
build pass; native/audit/full SDK qualification is running in
verification/shared-session-listener/engine-tcp. The public SDK does not expose
this listener yet; shared download/uTP/dual-family routing and Tofu remain open.

The preceding1008 handoff SDK graph is terminal FAILED80/173 steps, nine failed
network commands. Its51-member source/runtime/log archive readback verifies
7c3e821feba341987f4efbcf1ea4f4c9ba456d930df6f2d0f462fc0ac4ab4e21.
All nine commands then pass isolated on unchanged binaries, with no sleep events
observed in those samples. Their45-member diagnostic archive independently verifies
f01d90f09373cf0e9c9af19981b67db035da060bce680f02e65923e510f4b806.
The original failure stays failed; no causal pause/uTP race repair is claimed.

The1008 TCP handoff remains native-qualified (23/23,2529 passes/one skip,
format/build/audit). Its full SDK pass is currently FAILED in multiple network
commands, with the remaining graph still running. Retained power logs show a
Clamshell Sleep at11:06:10 and subsequent sleep/dark-wake cycles during that run;
this does not reclassify the failures or prove their cause. Terminal source/runtime/
log sealing is queued, followed by one separate isolated diagnostic per failed
command using the same frozen binaries and explicit sleep/environment records.
No global SDK success or causal race fix is claimed. Shared Engine dispatch and
production Tofu remain unimplemented.

The1008 incoming TCP handoff source now reaches the existing v1/v2/hybrid seed
handlers through a two-entry generation-checked queue. Eighteen targeted tests
pass, including borrowed-callback retirement, full active-capacity cancellation,
verified partial payloads and hybrid identity handling. Frozen format/build, native
23/23 (2529 passes/one skip) and I/O audit pass; complete SDK qualification is
running in verification/shared-session-listener/handoff/qualified. Engine shared-port dispatch remains unimplemented: the retained
AddressInUse product probe remains red. No Tofu migration or performance claim.

The preceding1007 Channel prefix source independently passes format/build,
native23/23 (2523 passes/one skip) and audit, with40 archived members and verified
readback SHA25656c5abd4fd42d30d4d89e54a139c24b236ce17df0d38fb1fe94dd766b5c995d7.
The initial disk-space guard stop remains archived. It excludes the later TCP
handoff and has no full SDK rerun; the earlier1006 LSD SDK173/173 stays separate.

The1007 incoming-prefix/routes prerequisite passes format/build, native23/23
(2521 passes/one skip) and I/O audit on frozen sources. The register is not yet
connected to shared TCP/uTP acceptance; AddressInUse remains a failed product
requirement. The earlier1006 LSD source independently passes SDK173/173. These
versioned gates do not establish production Tofu migration or a uTP race repair.

Qualified1006 LSD fixture checkpoint: SDK173/173, native23/23, I/O audit,
format/build; frozen sources and references unchanged. Prior failures remain
preserved, with no causal uTP repair claim. Later shared-listener prerequisites
(prefix decoder and five-owner routing registry) pass targeted tests and are
under separate1007-source native validation. Shared-port AddressInUse remains
unresolved and Tofu production is still outside the passing checkpoint.

Current1006 fixture-native source passes format/build, native23/23 (2443 executed
passes/one skip plus cached groups) and I/O audit. Its complete SDK graph is
running. Targeted LSD55 and Bun/Node/C++ proofs remain separately archived.
A distinct public-SDK probe reproduces AddressInUse for two seed torrents on
Tofu's configured shared session port. Shared incoming routing is now an explicit
replacement gate; no product/NAT completion is claimed. See tofu-readiness.md.

Latest LSD qualification: the corrected1006-source fixture snapshot passes
format, SDK build,55 focused root tests and Bun/Node actual memberships plus
native/C++ transfers. Complete validation resumes with about7GiB free after
abandoned compiler tmp objects are reclaimed. The prior NoSpaceLeft compilation,
shared-unicast fixture failure, absent cached test and SDK162/171 Timeout remain
failed evidence. Eight same-binary Node diagnostic rounds pass32 cases without a
causal repair. See [current scope and archived proofs](native-lsd-plan.md).

Current working LSD addition: the1006-file automatic-interface source passes55
focused root tests and Bun/Node actual memberships, listener-bind/private exclusion,
restart and explicit native/C++ transfers. Global compilation is space-gated.
The prior1004 explicit-interface source passes native23/23 and audit but fails
SDK162/171 on Node family fallback/uTP/dynamic PEX with Timeout. Its earlier unit
upload-quota failure remains retained. No new globally qualified LSD package or
Tofu production migration is claimed. See [LSD evidence and limits](native-lsd-plan.md).

# Progress Tracking

Current service work: the1004-file [LSD Engine/SDK snapshot](native-lsd-plan.md)
passes format/build,21 targeted native tests and Bun/Node LSD-only exact payload
transfers with independent libtorrent in both directions. Full qualification is
pending. After selective cache repair, the complete root-unit run fails2040/2041
on v1/uTP upload quota release. Eight same-binary isolated repetitions pass; no
causal repair is claimed. The original InvalidExe and subsequent cache failures
remain archived. Automatic interfaces and Tofu default LSD settings remain open.

Previous qualified native checkpoint: the999-file [LSD policy/transport source](native-lsd-plan.md)
passes format/build, focused31 Debug/19 ReleaseSafe, full native23/23
(2484 passes/one skip) and I/O audit. Real IPv4/IPv6 loopback multicast,
private/contact policy and bidirectional C++ packet exchange pass; Engine/SDK
LSD service remains absent. Its prior
NoSpaceLeft and outgoing-counter test failure remain archived separately.
The earlier996-file [live super-seed source](native-super-seed-live.md) passes
SDK171/171 and36 actual C++ mode cases. Its80-file default package now passes40/40 Bun/Node consumer groups,
including live control through the public package factory. Tofu production, remaining
APIs, WebRTC/browser, final reconnect stress and performance gates stay open.
The sections below retain historical checkpoint reports; their old running
statuses must not override these current results and linked evidence.

The [cross-transport TCP port overlay](native-v2-pex-cross-transport-port.md)
passes native23/23 (2307 passes/five skips), audit and86 focused SDK cases on949
frozen files with a finite port-test fixture. The initial native teardown hang,
its executable and stacks remain failed evidence. A separate
[authorized private-tracker audit](native-private-tracker-admission.md) corrects
the earlier overbroad private-API gap: its allowed path passes in Bun/Node while
four unauthorized source configurations remain rejected before networking.

The948-file outgoing-PEX full SDK graph first fails105/107 on Node's hybrid64MiB
uTP case during a collection that crosses a host sleep interval. Same-binary
focused64MiB retries pass; no causal resolution is claimed. A protected full
retry is active. No new qualified package or production Tofu migration is claimed.

[Outgoing native v2 PEX](native-v2-outgoing-pex.md) now publishes established
contacts across the downloader/incoming service. Sixteen three-process Bun/Node
cases pass, including useful TCP/uTP v2/hybrid forwarding with zero data supplied
by the relay and private exclusion. Wire mapping/remap/zero and hybrid isolation
pass; separate idle drops arrive after the minute boundary. A948-file frozen
native/full-SDK qualification is running. Its initial preparation failure from a
missing old IPv6 C++ reference is retained; only the pinned IPv4 reference is
used. Global success, updated package and production Tofu integration are not
yet claimed.

The [v2 TCP listen-port prerequisite](native-v2-pex-listen-port.md) is qualified
on944 frozen files: native23/23,2295 passes/five skips, I/O audit and56 PEX SDK
cases. Positive TCP cases retrieve an exact block from the advertised listener.
The first SDK/lint/fixture failures remain archived. Useful outgoing v2 contact
lists remain open under the [completion gates](native-v2-outgoing-pex-plan.md);
no full SDK graph, new benchmark or Tofu production migration is claimed.

The [default-TLS checkpoint](native-default-tls-trust.md) is now frozen-qualified:
SDK103/103, native23/23, source hashes unchanged. Its75-file local macOS aarch64
package at `/tmp/zt-native-default-tls-sdk` passes package-name/default-factory
consumption, lifecycle and exact public HTTPS transfer/private-override tests in
Bun and Node. The first60/103 SDK run remains failed and archived separately.
The older rate/public-chain package is preserved.

A later [bounded admission cache](native-tls-anchor-validation-cache.md) passes
native23/23 (2292 passes/five skips),2068 bounded fuzz executions,120 large-bundle
TLS cases and four certificate-rotation rejection cases. That worktree includes
independent concurrent uTP changes; neither is in the default-TLS package above.
The cache does not resolve the observed public final-event Timeout, and its full
SDK graph has not been rerun.

Native SDK [default bundled TLS trust](native-default-tls-trust.md) is implemented:
rootless public HTTPS plus exact40001-byte transfers and private-override rejection
pass under Bun/Node. Native23/23 passes2283 tests/five skips;234 SDK unit tests and
120 private TLS cases pass. The Node public run retains a best-effort final-event
Timeout. P-521 remains open; the later frozen SDK/package qualification is above.

The later [bounded TLS store](native-tls-store-capacity.md) accepts256KiB/256
anchors while retaining16KiB per certificate. Final shared native23/23 passes
2280 tests/five skips;231 SDK unit tests,120 large-bundle Bun/Node TLS cases and
both eight-scenario v2 discovery commands pass. Real native public HTTPS works
with all150 archived Node roots and rejects the bundle without ISRG roots.
Default loading, P-521 and full SDK/package qualification remain open.

Later [configured-anchor admission](native-trusted-anchor-admission.md) passes
native23/23 (2279 passes/five skips) and120 focused Bun/Node TLS cases.
It separates configured keys/constraints from untrusted peer signatures and
admits the archived150 Node roots; Bun's P-521 root remains unsupported.
Default loading and full SDK qualification remain open; root storage is enlarged
by the later capacity overlay above.

Earlier sealed native SDK checkpoint: [rate controls and public-chain fixes](native-public-chain-sdk.md),
native23/23 with2210 passes/one skip and SDK103/103. Its72-file package also
passes default Bun/Node consumption and a separate128-cycle final-package
reconnect stress. The older [buffered peer controls](native-buffered-control.md)
package remains archived separately. The [Tofu replacement gates](tofu-readiness.md)
track the incomplete global objective.

Later worktree-only [TLS multiple-anchor support](native-tls-multiple-anchors.md)
passes native23/23 (2272 passes/five skips) and120 focused Bun/Node TLS cases.
Its global SDK qualification/default public loading remain open; the sealed
package above is unchanged. A separately reproduced crash-fixture race is fixed
without relaxing partial-file/resume assertions, with ten repeat passes.

A new [native/C++1GiB controlled-load cohort](../bench/suite/results/2026-11-04-public-chain-steady/REPORT.md)
passes on the restored rate/public-chain source: standalone native clients,
independent C++ source capped128MiB/s, one warmup and three measured trials per
engine, exact outputs and stable windows. Source/binary hashes and logs are
archived. It does not qualify all earlier benchmark cases or maximum throughput.

Earlier targeted evidence: the rate preview passes a separate128-cycle Bun/Node
pause/reconnect campaign while its full SDK graph remains red after a v2
Timeout. The later qualified checkpoint does not erase that failure or establish
its cause. See [rate validation](native-transfer-rates.md). The
[public TLS investigation](native-public-tls-trust.md) now corrects empty subject
and noncritical certificatePolicies handling: the captured Let’s Encrypt chain
passes native offline verification, with hostile identity/signature cases covered.
A native probe subsequently completes real TLS1.3/HTTP200 with an explicit trusted
root and rejects an unrelated anchor; default public trust loading remains open.
Default trust loading, production HTTPS/WSS and later integrated-artifact qualification remain
separate gates. The first new shared run exhausts disk and is not a success;
the later serial run passes23/23 steps,2257 tests and five skips, with final
format and default build checks passing too.

The checkpoint archives preserve the verified native SDK with incoming v2/hybrid
PEX and independent direct-source fallback, alongside prior metadata persistence
and fresh-process repair. Useful outgoing v2 PEX, native WebRTC and full browser
Engine parity remain unfinished. Full Tofu replacement remains unfinished.

## Status verified as of 30 October 2026

The project is not yet a complete download engine. No replacement for Tofu
has been shipped. The pre-existing local files (including tracker and benchmarks) are
preserved; no commit or release has been made.

The foundation contains bounded Bencode, v1 metadata, and an IPv4 tracker codec.
The new module `src/peer/handshake.zig` encodes and validates the 68 bytes of the BEP 3
handshake, preserves the reserved bits without attributing capacity to them, checks the
expected hash and optionally the peer ID. Subsequent bytes are left to
the caller. It opens no connection and advertises no extension.

Codec memory: borrowed input, output supplied by the caller (68 bytes),
no allocator, no internal queue, bounded work independent of the size of
subsequent messages. Insufficient output fails before any write. Partial
input returns `UnexpectedEof`: the adapter will need to keep at most 68 bytes
to retry, then process the rest of the stream separately.

## Milestone verification

- `zig fmt --check build.zig src`: passes.
- `zig build`: passes.
- `zig build test --summary all`: 53 tests pass.
- Handshake cases: exact encoding, reserved bits, subsequent message, all truncated prefixes,
  all insufficient capacities, incorrect protocol and identities,
  bounded fuzz test integrated into `std.testing.fuzz`.
- `zig build test -fincremental --summary all`: the installed compiler fails with
  `TODO(MachO2): load archive`, ABRT signal, for both test executables.
  The option stays disabled; the ordinary Zig cache stays active.
- No throughput or performance gain results are claimed.

## Order of the next milestones

1. Bounded peer-wire messages, fragmentation/coalescing, bitfields and range
   validation against the metadata; deterministic simulation without network.
2. Bounded piece integrity, storage and resume; v1 transfer and seeding
   between two local processes, then interoperability with a frozen reference.
3. TCP network session, full HTTP/UDP announce cycle and explicit saturation.
4. Magnets, extended metadata, DHT/PEX and the private torrent policy.
5. v2/hybrid torrents, Merkle layers and independent verification.
6. Shared ABI, Node-API bindings without a third-party package, WASM and TypeScript SDK.
7. DataChannel/WebSocket browser adapter, WebTorrent signalling,
   backpressure driven by bufferedAmount and message limits.
8. Integration of the Tofu contract actually present, range streaming, shutdown,
   resume and end-to-end tests; reproducible comparable benchmarks.

The BEP matrix separately tracks features outside this initial order.
This order does not exclude experimental or historical proposals.

## Boundaries and decisions still open

The Zig core will not be able to dictate Node's, JS's or the browser's internal
allocations. Their budgets will have to be measured and described separately. The browser
provides WebRTC; WASM alone provides neither TCP/UDP sockets nor DataChannel.

Full native WebRTC remains to be implemented without dependencies: ICE/STUN/TURN,
DTLS, SCTP and congestion control require dedicated validation.
No third-party WebRTC library is implicitly allowed. Before delivery,
choose between an audited Zig implementation and an explicitly absent native
capability; do not advertise native interoperability before real tests.

The "Yuku" reference remains precisely unidentified. No pattern is attributed to it.
The TigerBeetle research and code serve as references, not as a
promise of already-acquired determinism or safety.

Short campaign executed: `zig build test --fuzz=1000`, success; the Zig report
selects Bencode, 5,194 runs and 16 unique paths. This result does not cover
a campaign dedicated to the handshake. Its fuzz test is run in ordinary test
mode; a dedicated campaign still needs to be added to the build graph.

A dedicated step `zig build test-peer-wire --fuzz=1000` is now available.
Latest run after adding mutations of valid handshakes: success,
1,016 runs, 12 unique paths. This short campaign does not replace prolonged
fuzzing. The three mandatory checks pass again after this change,
with 53 tests passing.

## v1 messages milestone

`src/peer/message.zig`, exported in `src/root.zig`, provides the codecs for v1 messages
(keepalive, choke, unchoke, interested, not interested, have, bitfield, request,
piece, cancel). Reference: [BEP 3](https://www.bittorrent.org/beps/bep_0003.html).
The piece scheme is validated; indices, starts and lengths are checked
without additions that could overflow. Requests and blocks are limited to 16 KiB.
The bitfield must be exactly the right length with its unused bits set to zero.
Unimplemented extensions produce an explicit error.

The decoder consumes a single message and leaves subsequent ones to the caller.
Decoded blocks and bitfields borrow the source. Encode buffers must
be distinct from the borrowed data. The `Receiver` uses only the supplied buffer,
keeps fragments, and returns the number of bytes consumed. After a complete
message, `MessagePending` requires processing then `release()` before the buffer is
reused; the slices become invalid on that reuse.
A fatal error condemns the receiver, even after `release()`; the session must
close the peer. No queue or internal allocation is added.

Receive budget: capacity chosen at startup by the caller, at least
`max(16397, 5 + ceil(piece_count / 8))` bytes to accept all v1 messages
of the torrent. A smaller capacity is allowed but causes `BufferTooSmall`
on a too-large message, at its four-byte prefix. The length check
per type happens as soon as the identifier is received. The choke/interest states,
the bitfield ordering, and the block/request association remain for the session to manage.

Final checks of this milestone: formatting, build and tests pass; 63 tests
in total. Ten new tests cover all messages, each truncated prefix,
each insufficient output capacity, two concatenated messages, every fragmentation
point, byte-by-byte reception of a 16 KiB block, hostile ranges,
invalid padding and extreme u32 layouts. The fragmentation test revealed and then
allowed fixing an incorrect subtraction when resuming a fragment.

`zig build test-peer-message --fuzz=10000`: success, 10,097 runs and 62 paths
in the latest campaign with fragment reassembly. Overall coverage
reported by Zig: 134/9834 (1.36%, runtime included); no full coverage
nor proof of absence of defects is claimed.

No network transfer, storage or Tofu replacement has shipped yet.
The next step will associate these messages with peer states and bounded requests,
then verify and reassemble pieces before any final write.

## v1 piece integrity and assembly milestone

`src/torrent/piece.zig` is exported in the public module. `info()` selects the hash and
effective length of a piece from the metadata, including the truncated last
piece. It explicitly rejects inconsistent metadata and piece sizes above u32,
the current limit of our assembler with u32 offsets.
`verify()` requires exactly the expected length and checks the SHA-1.

`Assembler` uses a buffer of the piece size and a boolean array supplied by the caller,
with one element per 16 KiB block. It performs no allocation.
For a piece of P bytes, the additional budget is
`P + ceil(P / 16384) * @sizeOf(bool)` bytes plus the fixed state of the structure.
The number of concurrent pieces will remain bounded by the future session pool.

Requests produced use aligned 16 KiB blocks and a last, possibly shorter, block.
This choice concerns our requests, not a general alignment rule of the protocol.
The assembler rejects a response not matching these canonical blocks; the session
will also need to check that it matches a request actually sent to the peer.
The wire codec already accepts valid unaligned ranges to handle incoming
seeding requests.

Blocks may arrive out of order. An identical duplicate has no effect;
a contradictory duplicate is rejected without overwriting already-received bytes.
The hash is verified when the last block arrives; a failure resets all flags
to zero and forces re-downloading. `verified_bytes()` gives data only after
success. The buffer and flags remain owned by the caller: they must
stay valid, exclusive and distinct from the input blocks while in use.
A validated piece can no longer receive blocks; its persistence/announcement is
not yet implemented and will have to precede slot reuse.

Eight new tests cover the known SHA-1 vector of "abc", exact length,
corruption and retry, insufficient capacities without mutation, duplicates,
contradictory or non-conforming blocks, actually parsed metadata and limits.
A deterministic exchange encodes/decodes requests and responses, fragments the
messages (1, 7, 97 or 16397 bytes), transmits three blocks in reverse order,
then compares the verified piece byte by byte. It does not yet simulate the
choke/interest states, delays, losses or the disk.

Verification: `zig fmt --check build.zig src`, `zig build` and `zig build test`
pass; 71 tests in total. `zig build test-piece --fuzz=2000` passes with 2,018
runs, 18 unique paths; the fuzz varies sizes, order, duplicates and corruption.
No full compliance nor network performance is inferred from these results.
The next milestone remains the bounded session, requests in flight and peer
states before TCP transfer and real storage.

## Peer states and requests in flight milestone

`src/peer/state.zig`, exported by the module, holds the peer's availability bits,
the choke/interest states and a fixed array of requests. Initially both
sides are choked and not interested. The bitfield is accepted only as the first
meaningful message; keepalives do not change this order. have/bitfield updates
are validated before mutation, even if the caller directly builds a Message
union instead of using the decoder.

`start_request` checks local interest, remote availability, unchoke, range,
duplicates and capacity. It stores an explicit deadline with controlled addition.
`RequestsFull` allocates nothing and overwrites no request. The driver will have to
reserve the slot then admit the request into its bounded network queue, and remove
the slot with `remove_request` if that admission fails. Local flags will have to
track messages admitted in that same queue. The component performs no I/O.

Receiving a block emits a `block` event only if index, start and length exactly
match a request in flight. Otherwise `ignored_block` forbids its implicit
passage to the assembler; late blocks after expiry, cancellation
or choke can legitimately arrive and do not by themselves constitute a disconnect.
A choke releases all requests of that peer for rescheduling. `expire` takes
a monotonic time in milliseconds supplied by the driver, rejects going backwards,
and releases slots at the exact deadline. The driver must call it before
processing the inputs of a tick. Allowed upload requests and cancellations are
returned as events; their bounded queue and the disk service remain to be done.

Budget per peer: `ceil(piece_count / 8)` bytes of availability and
`request_capacity * @sizeOf(?Pending)` bytes for requests, plus the fixed state.
Both buffers are supplied, distinct and exclusive; no allocation, pointer
to another peer or dynamic queue. Scans are bounded by request_capacity.
The global pool of connections/torrents and the multi-peer scheduler remain absent.

Seven additional tests cover initial states, bitfield order and padding,
availability, zero/saturated capacity, duplicates, cancellation, unwanted or
wrong-length blocks, exact expiry, clock and overflow, as well as upload
requests per interest/choke. One test ties block filtering to a piece really
validated by SHA-1. A fuzz runs 64 transitions per scenario and checks the absence
of duplicate requests, range validity and the choke/availability invariants.

`zig build test-peer-state --fuzz=5000`: success, 5,253 runs, 253 paths.
Mandatory checks pass with 78 tests in total. This component
is not yet a network session; neither a tit-for-tat scheduler, storage,
nor TCP/WebRTC transport is claimed. The next milestone must connect these
components to bounded queues and to a real transfer, keeping these checks.

## Real TCP download milestone

The following command is implemented:

```
zig build
zig-out/bin/zigtorrent fetch file.torrent 127.0.0.1:6881 new-file [timeout-ms]
```

The summary without a subcommand remains available. `src/net/tcp.zig` uses the
handshake, messages, peer state and assembly components. It opens a TCP connection to an
explicit literal IP address, announces its interest, waits for availability and unchoke,
requests the blocks, verifies the SHA-1 of each piece then writes positionally.
The peer_id is random. No extension is advertised. The file is created with
exclusive=true; paths suggested by the metadata are never used
to choose the destination. The final sync precedes the return and the success summary.

Current bounds: one file, one peer, one request in flight, piece of at most 1 MiB,
at most 65,536 pieces. The fixed buffers include a 1 MiB piece, 64 booleans,
an 8 KiB bitfield and a 16,397-byte frame, plus the states and the handshake.
They are set up before connecting. The transport does not use a growing network buffer.
Throughput is not optimized: no comparative measurement has been performed.

Network read/write operations share an absolute deadline (30 seconds
by default), so that a silent peer, or one sending messages without progress, cannot
prolong the download indefinitely. This deadline is a ceiling of the
prototype transfer, not a timeout renewed at each block. Connection,
truncation, hash, saturation and disk errors bubble up to the CLI. An error leaves the
partial file in place; the pieces already written were verified, but the file is neither
marked complete nor usable for automatic resumption. A new call does not overwrite it.
Corruption ends this driver instead of choosing another peer, still absent.

Identified and reproduced limitation of the installed Zig: `IpAddress.connect` with timeout
panics in `std/Io/Threaded.zig` (`TODO implement netConnectIpPosix with timeout`).
This option is therefore not called. Connection establishment remains subject to the
system delay; only the subsequent network work currently benefits from the application
delay. A backend or a cancellable connection will have to close this gap. Disk delays are not
implemented. The internal resources/allocations of the std.Io backend and the kernel are
separate from the core's buffers and are not yet measured nor guaranteed preallocated.

`python3 tests/tcp_smoke.py` uses only the Python standard library as
an independent test peer, without production dependencies or BitTorrent libraries.
Six tests pass: fragmented TCP transfer of 40,001 bytes and exact comparison,
SHA-1 corruption (HashMismatch), wrong infohash, connection truncation,
silent handshake stopped by Timeout, and pre-existing file preserved. The negative
cases check the expected error, not only the exit code. One initial
failure came from a 21-byte test peer_id; it was fixed to 20 bytes before
reporting the results. One Zig test covers the channel, concatenation and truncation.
These tests do not yet constitute interoperability with WebTorrent/libtorrent.

Checks: formatting, build and the Zig suite pass, 79 tests. The next milestone
remains real TCP seeding, then generalizing the deadlines, the queues and the sessions.
Network trackers, resume, multi-file, multi-peer, SDK, WASM and Tofu integration
remain to be implemented. The full goal has not been reached.

## Real TCP seeding milestone

```
zig build
zig-out/bin/zigtorrent seed file.torrent 127.0.0.1:6881 source-file [timeout-ms]
zig-out/bin/zigtorrent fetch file.torrent 127.0.0.1:6881 new-file [timeout-ms]
zig build test-tcp
```

`src/session/seed.zig` opens the source file read-only, checks its exact size,
verifies all pieces with their SHA-1, then opens the listener. The CLI displays
`listening: IP:port` after this verification; port 0 lets the system choose
an available port. This signal is used by the tests, without a waiting loop.
The advertised bitfield has padding bits set to zero. After receiving interested,
the peer is unchoked and allowed requests are served one at a time. Valid
unaligned ranges are supported, with blocks of at most 16 KiB.

Fixed application memory: buffer of a 1 MiB piece, one 16,397-byte frame,
two 8 KiB bitfields (local/remote), fixed states and no download slot.
The cache holds at most one piece. Each load of another piece re-reads and
verifies its content before any send; a later modification of the file cannot
silently send invalid data. A piece already in the cache
remains a verified copy until it is replaced. The re-read and SHA-1 cost
when alternating pieces has not yet been benchmarked.

The seeder processes one connection and terminates when it closes cleanly. Coalesced
requests stay in the bounded transport/kernel buffers, without a growing application
queue. The disk service and the sends are synchronous; cancel cannot
withdraw a response already sent. The absolute network deadline starts after accept
(30 seconds by default). The accept wait has no application deadline yet, any
more than connect does in the downloader; disk I/O remains without a timeout. No
durable multi-peer seeding, choke algorithm, shared cache or resume yet.
The internal std.Io/OS allocations remain to be audited separately from the core.

The channel now distinguishes EndOfStream before a new frame from TruncatedFrame
for an interrupted frame. The seeder terminates normally only in the first case;
protocol, integrity and network errors bubble up. The truncation test
of the downloader now checks TruncatedFrame.

`zig build test-tcp` compiles the binary then runs the real tests with independent Python
peers (standard library only, not a production dependency).
It also accepts builds with a custom prefix since it uses the build
artifact directly. The seven seeding tests and the six downloader tests pass.
The new batch covers unaligned and pipelined requests, the exact transfer of
40,001 bytes from Zig to Zig, hostile range, truncated frame, modification of the file
after the initial verification, silent peer, and rejection before listening of a file of
the wrong length or corrupted. The sources are never modified by the seeder.

Formatting, build and the Zig suite pass: 80 tests. No performance gain nor
WebTorrent/libtorrent interoperability is claimed. The next priorities
remain cancellable and bounded network sessions, storage/resume, then
real trackers and interoperability with frozen references.

## Resume after interruption milestone

```
zig-out/bin/zigtorrent resume file.torrent IP:port existing-file [timeout-ms]
zig build test-tcp
```

`src/storage/resume.zig` revalidates each complete piece from the file with its SHA-1.
The scan writes nothing and uses no allocation. Its buffer is the piece already
preallocated by the downloader, with an additional fixed bitfield of at most 8 KiB.
Correct pieces are announced in the initial bitfield and are not requested.
Missing, incomplete or corrupted pieces follow the usual download and
verification before writing. Fully valid output terminates after
sync without connecting to the peer, even if the remote address is unavailable.

The resume command exclusively opens an existing file read/write,
without creating or truncating it. A file longer than the torrent's data is
rejected before network, without deleting its tail. Fetch keeps exclusive creation.
Both modes use a non-blocking exclusive lock to exclude cooperating writers;
a process ignoring advisory locks can still modify the
file. The initial scan and the writes do not constitute a snapshot against
that kind of external modification. No state file is introduced: a resume
trusts neither timestamps nor a persisted bitfield. The network deadline starts after
the scan, whose cost is bounded by the number of pieces and their configured capacity.
Disk I/O itself still lacks an application deadline.

One Zig test checks the revalidation and the absence of writes during the scan, corrupted/truncated
pieces, insufficient capacity and a too-long file. Eight real tests
check the indices actually requested, inode preservation, the exact
result, a complete file without network, the absence of implicit creation, too-long
data preserved and the refusal of a POSIX lock held by another writer.
The interruption test waits for a have proving the return of the write of the first
piece, confirms the process is still alive, kills it, then resumes the same
file. Only the second piece is requested and the final result is exact.

This test covers a process death within the same started system, not a power
loss: only the final sync guarantees the flush explicitly requested by
the driver. After data loss on disk, the same scan must refuse any incomplete
piece or one with an incorrect hash, but machine/disk failure scenarios remain
to be simulated. There is still no versioned multi-file resume journal.

The mandatory checks pass: formatting, build and 81 Zig tests.
`zig build test-tcp` passes with 21 TCP tests (6 downloader, 7 seeder, 8 resume).
The lock test uses fcntl from the standard library and was verified on
macOS; its Windows portability is not claimed. No performance gain
nor full compliance is inferred from these results.

Additional validation: `zig build test-tcp -Doptimize=ReleaseSafe --summary all`
also passes with the 21 TCP tests. No test time difference
is presented as a benchmark or an engine performance gain.

## UDP tracker codecs milestone

`src/tracker/udp.zig`, exported by the public module, provides the connect, announce
IPv4/IPv6 and scrape requests and responses. Reference:
[official BEP 15](https://www.bittorrent.org/beps/bep_0015.html), version
`023256c7581a4bed356e47caf8632be2834211bd` consulted on 30 October 2026.

Integers are explicitly encoded big endian. Announces carry the
counters, events none/completed/started/stopped, key, num_want and port. A
response must match the expected transaction and action. A tracker
error is a failure variant whose text borrows the source packet. The choice of
IPv4/IPv6 format must come from the transport, not from the packet content.

Outputs are buffers supplied by the caller. A connect request occupies
16 bytes, an announce 98 bytes, and a scrape is limited to 74 hashes (1496 bytes).
Responses fill fixed arrays of Peer or Scrape. All addresses
and ports of a list are validated before writing its first element: an error
leaves no partially published list. A zero port is rejected; a zero
interval is kept as the received value, without claiming to have a
re-announce policy yet. Tracker messages cause no allocation.

The connect and scrape responses accept extra bytes after the expected
fields. For announce, the lists must be a multiple of the address
stride (6 or 18 bytes); extensions adding an uninterpretable remainder are not
supported and return InvalidPeers. BEP 41 remains unimplemented. No
claim of compatibility with all future extensions is made.

Seven tests verify the independent binary connect vector, offsets/counters/event
and signed num_want, IPv4 and IPv6, truncations, output sizes, errors/transactions,
scrape order, a count of zero or above the ceiling, hostile parameters and the absence
of partial mutation of the peers. The fuzz varies arbitrary packets and
structured families/actions within 128 bytes, with bounded outputs.

Mandatory checks pass: formatting, build and 88 Zig tests.
`zig build test-tracker-udp --fuzz=10000` passes: 10,091 runs, 91 paths.
These codecs are not a network client: UDP socket, remote source,
retransmissions, connection ID expiry and the announce cycle remain to be wired up.
BEP 15 is therefore not declared compliant. The existing TCP tests were not
re-run for this isolated module; their execution paths have not changed.

## Real UDP network discovery milestone

```
zig build
zig-out/bin/zigtorrent discover file.torrent 127.0.0.1:6969 6881 [timeout-ms]
zig build test-tracker-network
```

`src/tracker/udp_client.zig` opens a UDP IPv4 or IPv6 socket, obtains the connection
ID then announces the torrent and returns the peers in the supplied array. The CLI
uses a 4096-byte packet and 128 peer slots; the fixed request occupies
98 bytes. The failure variant borrows the packet buffer. No application
allocation, growing queue or hidden packet retention is added; the
internal std.Io and kernel resources remain separate and not guaranteed preallocated.

The source IP/port, the transaction and the action are checked. Packets from
another source, stale transactions and too-short headers are ignored
without renewing the deadline. A truncated packet or a list exceeding the capacities
fails explicitly. Each exchange has a ceiling of 128 packets, including ignored
packets, to bound the processing of a hostile stream. Transaction
identifiers are random and distinct between connect and announce; the key is
random for that operation.

Retransmissions follow the BEP 15 delays (15 * 2^n seconds, n capped at 8),
with a configurable overall deadline of 1 to 60000 ms which can stop the cycle
before all its attempts. This limit does not represent an implementation of long-lived
tracker sessions. The connection ID is used only during this operation, whose
total duration never exceeds its one-minute client window; it is neither cached
nor used after the deadline. Renewing the connection ID and
coordinating the key for durable dual-stack announces remain to be done.

The command sends an event none with downloaded/uploaded at zero and left equal
to the torrent size. The listen-port is supplied explicitly: discover does not
open a TCP listener and must not be confused with a full session. The
metadata URIs/DNS, the multi-tracker choice/failover, started/completed/stopped,
re-announces per interval, network scrape and the hook-up to fetch remain absent.
Tracker errors are returned by the library; the CLI surfaces
TrackerFailure without displaying their text. BEP 15 remains partially implemented.

Two Zig tests cover the retry schedule and invalid options rejected
before socket creation. Ten network tests with an independent Python tracker
verify the binary fields, real IPv4 and IPv6, forged source, stale transaction,
short message, tracker error, invalid port, capacity, oversized datagram,
packet budget, timeout and loss of the first connect. The last case waits for
the real retransmission at fifteen seconds and checks request and endpoint unchanged.
All passed on this machine, no IPv6 skip. This is not yet a test
against a public tracker or WebTorrent/libtorrent.

Formatting, build and 90 Zig tests pass. `zig build test-tracker-network` passes
with 10 tests. The matrix is updated without claiming full compliance
or a throughput/CPU gain. The next steps remain the discovery/transfer hook-up
and the durable session cycle, with connection deadlines and bounded global pools.

Non-regression: `zig build test-tcp --summary all` passes again with the 21 TCP tests
(downloader, seeder and resume) after adding the discover command.

## TCP deadlines and cancellation milestone

`src/net/tcp_deadline.zig` provides connect/accept with a deadline without using the unimplemented
`IpAddress.ConnectOptions.timeout` option of the installed Zig. The adapter
launches the standard operation with timeout none and a separate timer via std.Io.Select.
The first completion is handled; the remaining tasks are cancelled and awaited.
The queue holds two preallocated elements, sufficient to retrieve both
results, even during a race between acquisition and expiry.

Cleanup calls cancel and retrieves all completions: a socket acquired
late is closed, instead of being lost with a discarded result. A socket
returned after the deadline is also closed before Timeout. A cancellation by
the caller propagates while still awaiting cleanup. The deadline must be finite;
none is refused. This implementation relies on effective cancellation of the
system calls of the std.Io backend; it was verified on macOS, not on all backends.

The downloader uses the same absolute deadline for connecting then for exchanges. The
seeder now starts its deadline after file verification and opening
the listener, before accept; waiting without a client is therefore bounded, and the
remaining time serves the exchanges of that connection. The historical limits of connect
and accept described above are replaced by this adapter for these drivers.
Disk I/O remains without a timeout, and the seeder remains limited to one connection.

Application memory: two completions and the fixed select state per operation,
without a dynamic container in the adapter. The tasks and internal resources of
the std.Io backend may allocate; that audit and their preallocation are still
not complete. Zero allocation after initialization is therefore not yet claimed
for the whole transport, nor a global budget of all sessions.

Four Zig tests cover accept expiry without a client and listener reuse,
cancellation of a blocked task, an already-passed deadline and timeout none,
observable close by EOF of a socket surrendered during cleanup, and cancellation
by the caller of an accept. The blocking tested for the generic race is a controlled
task; a blocked kernel TCP connection was not reproduced via network injection
in this milestone. Successful connections are exercised by the real transfers.
An additional seeding test checks Timeout without any client and the later
closure of the listener. A type error in that Python test (port as string instead
of integer for connect_ex) was fixed before final validation.

Formatting, build, 94 Zig tests and 22 TCP tests pass. The dedicated step is
`zig build test-tcp-deadline`; the dedicated tests are also verified in
ReleaseSafe. No performance gain is inferred from adding cancellation.
UDP discovery is unchanged and its long tests were not re-run.

## Download through a UDP tracker milestone

```
zig-out/bin/zigtorrent get file.torrent tracker-IP:port new-file [timeout-ms]
zig build test-tcp
```

`src/session/download.zig` creates the output file once in exclusive mode with a lock,
obtains up to 128 peers from an explicit UDP tracker and tries them in order.
IP/port duplicates are ignored. A connection refusal, a protocol error,
a disconnection, a timeout or an incorrect hash allow failover; storage
or resource errors are not absorbed by a subsequent attempt.
If all fail, the last error is returned (NoPeers for an empty list).

The TCP driver now exposes Workspace and fetch_with_file for an already
open file and supplied memory. A single Workspace is preallocated for all
attempts; the descriptor and the lock stay the same. Before each peer,
the pieces on disk are revalidated and only the missing ones are requested.
The pieces verified and written by the previous peer are therefore preserved. After
exhausting the peers, a final revalidation recognizes a complete file even
if the last have notification failed after the data was written. Repeated
scans have an unbudgeted disk cost; they are not an optimization.

The peer_id is generated once and stays identical between the UDP announce
and all the TCP handshakes. A real TCP listener is opened on an ephemeral port and that port
is announced, with the kernel backlog limited to one. Explicit limitation: this driver does not
yet handle incoming connections during its outgoing downloads; it is not
a finished bidirectional multi-peer session. The listener is closed on exit.
Announces remain one-off with event none: completed/stopped, re-announces
and durable inbound servicing are still to be wired up, with no full compliance claimed.

Discovery and attempts are limited by a global network budget of
30 seconds by default (at most one minute in this driver) and three seconds per
peer by default. TCP attempts receive an absolute deadline set before
their scan, so that the budget is not renewed on a failover. Disk I/O remains
without an application deadline. The capacities remain one file, one outgoing connection,
one request in flight, a piece of at most 1 MiB and 65,536 pieces. The internal
allocations of the I/O backend are not yet guaranteed preallocated.

Nine real tests check the exact transfer of 40,001 bytes from a UDP discovery,
tracker/TCP identity consistency, failover after a wrong infohash, corruption and
connection refusal, preservation of pieces after a cutoff, removal of duplicates,
empty list, pre-existing file preserved before discovery and a deadline on a silent
peer. The requests observed after the cutoff concern only the missing piece.
One Zig test classifies peer errors and local errors that must not be masked.

Formatting, build and 95 Zig tests pass. `zig build test-tcp` passes with 31 real
tests (6 downloader, 8 seeder, 8 resume, 9 discovery+transfer). The tracker's URI/DNS
in the metadata, get resume on a pre-existing file, simultaneous
sessions and the durable discovery cycle remain to be implemented. No performance
gain nor interoperability with reference engines is claimed.

`zig build test-tcp -Doptimize=ReleaseSafe --summary all` also passes with the
31 real tests. The ten isolated UDP tests were not re-run in this milestone:
the codec and the UDP client are unchanged, while the new tests cover
their hook-up to the transfer. The ReleaseSafe configuration was not compared as a
benchmark to Debug; no gain is announced.

## I/O pool and runtime preheating milestone

The audit confirmed Future/Group.Task reservations and on-demand worker
creations in std.Io.Threaded. The CLI now uses its own runtime with a
fixed pool of 16 slots (64 KiB) and eight preheated workers, stacks requested at
256 KiB each. Task reservations reuse these slots; no growth
or delegation to a system allocator is possible through this pool. Saturation
bubbles up explicitly. This property does not prove an absence of allocation in
all other paths of the process or in the kernel.

`zig build audit-io` performs 32 TCP exchanges with the engine's adapters and
produces a JSON of counters and sizes. The result is recorded in
`docs/io-runtime-audit.json`; context, separate budgets, toolchain sources and
limits detailed in `docs/io-memory-audit.md`. Debug and ReleaseSafe gave
the same counters: 128 acquisitions/releases after startup, peak of 8 slots
(initialization included), largest request 128 bytes, zero slots remaining and
zero pool refusals. This does not measure RSS nor a performance gain.

A synchronization point is handled explicitly: Group.await returns before
the final destruction of Task; the preheating therefore also checks the backend's
inactivity before delivering the runtime. Awaiting this transition is bounded.

Checks: formatting and build pass, 98 Zig tests, 31 TCP tests and 10 UDP
tests pass with the fixed runtime. The 31 TCP tests also pass in ReleaseSafe.
Three new tests cover reuse, alignment and saturation. The
Node/JS/browser budgets, the exhaustive system audit and the other platforms remain to
be addressed; the full mission remains active and unfinished.


## Native/WASM inspection ABI and SDK milestone

`zig build sdk` produces a Node-API 8 addon and a WASM module from the same
parser and the same ZT01 ABI. The TypeScript/JS SDK really inspects v1 torrents,
including multi-file paths and bigint lengths; it does not yet provide
the embedded network engine, magnets, v2/hybrid or Tofu integration.
The capabilities and budgets are described in `sdk/README.md`, with a Node example
doing bounded file reading. The artifacts are not published.

The native binding copies an unshared entry of at most 1 MiB into a static
memory, protects its global workspace with a non-blocking lock, and returns
a Buffer copy. Shared/detached buffers and incorrect types are
rejected. Workers can receive EngineBusy; no unbounded queueing is
added. The raw ABI invalidates its output after an error. WASM memory is initially
and maximally 16 MiB; the module imports no host function. Node/JS
allocations, results retained by the caller and the GC are not controlled by
the core. No browser network adapter is provided yet.

Verification: 99 Zig tests pass, including the new ABI test. `zig build test-sdk`
passes with 16 Bun tests and 2 Node tests, also with a ReleaseSafe addon. They compare
the native/WASM results, check the exact hash, bigints, paths and offsets,
truncations, capacity, v2 explicitly refused, SharedArrayBuffer/detachment and
persistence of the results. One Node test performs 2000 calls from four workers
and requires coherent results or EngineBusy. Strict typecheck passed using the
TypeScript 7.0.2 already installed in Tofu, with no new dependency; this compiler is not
yet part of a reproducible standalone release toolchain.

The SDK test also led to fixing its relative artifact paths under Node.
The SDK targets now use the installation LazyPaths of Zig 0.17, not
the old removed build methods. Bun compiles the JS files but does not
replace the type test. No real browser or native platform other than
macOS aarch64 is presented as verified.

## Requested restructuring of the sources

The modules have been distributed among peer, tracker, torrent, storage, session, io,
net and bindings. The main/root/wasm entries and the Bencode codec remain at the
root. The public API of root.zig is preserved. All imports, build targets,
documentation paths and the changelog have been adjusted; the tests stay near the code.
The details are in `docs/source-layout.md`. No pattern is attributed to Yuku,
whose precise reference remains unknown.

After moving: build and the Zig suite pass (99 tests), the six targeted test
targets pass, as well as the 31 transfer tests and the 10 UDP tests. A peer-message
fuzz of 1078 runs passes from the new paths. The SDK tests
stay green natively and in WASM; network behaviors were not changed
by the reorganization. The full mission remains active.

The `sdk/examples/inspect.ts` example was run with a valid torrent: name,
infohash, serialized bigints and the single file match the expected data.

## Extended messages and per-peer negotiation milestone

`src/peer/message.zig` now encodes/decodes the wire message 20 with its
extension identifier on one byte and a borrowed payload. The payload size
is limited to 32 KiB. The fragment receiver shares this limit; smaller buffers
supplied by the caller continue to reject too-large frames.
The v1 data block limits remain unchanged. `src/peer/handshake.zig`
identifies the reserved support bit, without enabling it implicitly.

`src/peer/extension.zig` provides the negotiation of the ut_metadata mapping and
metadata_size within a Bencode handshake bounded to 4096 bytes. Official references:
[BEP 10](https://www.bittorrent.org/beps/bep_0010.html) and the context of
[BEP 9](https://www.bittorrent.org/beps/bep_0009.html).
Updates are additive for recognized fields, a zero identifier
disables support, and unknown fields are ignored. Identifiers are
peer-local: no remote identifier is assumed global. Duplicate active
identifiers within an update, collisions with a recognized extension,
wrongly-typed fields and invalid sizes fail without modifying the initial state.
The 1 MiB metadata capacity is an admission limit of the project, not a limit
imposed by BEP 9. The module does not keep a registry of unknown extensions.

The peer state requires an explicit extensions_enabled flag before delivering an
extended message to the caller. This delivery is separate from the ordering of v1
messages and does not occupy the initial bitfield slot. The caller will have to
apply the negotiation and dispatch the known extension using supplied scratch buffers.
The current TCP drivers do not enable the bit and do not advertise any ut_metadata
service they do not yet provide. An unnegotiated extended message is a peer error;
the downloader with tracker can fail over to the next one.

Memory: numeric state per peer, a local array of 256 markers to check
IDs, Bencode nodes supplied by the caller, a depth-bounded parser stack.
No allocation or recursion added. Raw messages borrow the buffer and
must be consumed before its reuse; the negotiation State keeps no
borrow of that buffer. The existing native reserves are not silently
enlarged for extensions they do not enable.

Seven additional Zig tests cover exact encoding, updates and disabling,
peer independence, hostile collisions/sizes/types without partial mutation,
truncations and capacities, maximum borrowed payload, the reserved bit and the
negotiation guard. The negotiation fuzz passes with 5071 runs; the updated wire fuzz
passes with 1072 runs. A new TCP test confirms the failover after receiving
an unnegotiated extension before downloading from another peer.

Checks: formatting, build and 106 Zig tests pass; the 32 TCP tests pass.
The negotiation is not yet wired into the drivers, and the BEP 9
metadata exchange is not shipped. Magnets and full BEP 10 compliance therefore remain unattained.
The next milestone is the verified receipt/reconstruction of the info dictionary,
then its resolution via magnet and the corresponding serving while seeding.

SDK non-regression: `zig build test-sdk` passes again with 16 Bun tests and 2 Node tests.
The long UDP tests are not re-run: their codecs and their client are unchanged.


## BEP 9 codec and verification foundation

`src/peer/metadata.zig` implements request/data/reject messages with bounded
Bencode headers and borrowed binary tails. `bencode.parse_prefix` parses one
canonical value without treating a following binary payload as trailing Bencode.
The existing strict parser retains its complete-input validation.

The caller supplies metadata storage (at most 1 MiB), receipt state and scratch
nodes. Blocks are 16,384 bytes except the final block. Assembly permits reordered
blocks and identical duplicates, rejects conflicting duplicates and inconsistent
sizes, and exposes no result until SHA-1 matches the requested infohash and the
bytes parse as a canonical dictionary. Failures reset assembly. Six metadata tests
and one prefix-parser test cover bounds, hostile fields, truncation, capacities,
reordering, duplicate conflicts and hash/canonicality failures. Metadata fuzzing
completed 5079 runs. This is a foundation only: TCP dispatch, magnets and metadata
serving are not connected yet. The matrix marks BEP 9 partial accordingly.

## Unified Bun-first SDK boundary

The package now provides explicit `./bun`, `./node` and `./wasm` entries and a
`create_inspector` factory selecting Bun FFI before Node-API. The same shared image
exports Node-API and a C ABI with ownership tokens. Bun reads input through paired
`buffer`/`buffer_length` arguments and views ZT01 through `toArrayBuffer`. The
workspace remains locked through JS decoding; a finally block releases ownership
even when decoding throws. No intermediate output Buffer is copied under Bun.
Input still copies into fixed Zig storage; returned JS values allocate normally.
Zero-length inputs never produce a pointer to an empty JS buffer.

A single atomic owner covers Bun, Node and workers. Contention is `EngineBusy`,
without a queue. Stale ownership tokens cannot release newer calls, and errors
invalidate previous native output. Tokens never wrap: after 4,294,967,294
acquisitions the image refuses more calls until process restart. Native images
remain loaded for the process lifetime. Other budgets and the experimental Bun
FFI status are documented in `sdk/README.md`.

`zig build sdk` bundles all three entries and includes both artifacts under
`sdk/dist/native/`, making the package independent of the caller's working
directory. `zig build test-sdk` passes 30 Bun tests and 3 Node tests, in Debug and
ReleaseSafe: shared battery for FFI/Node/WASM, exact ZT01 byte parity, bigint,
multifile offsets, truncated/oversized input, v2 rejection, shared/detached buffers,
result lifetime, reentrancy/finally release, stale tokens and workers. The package
root is tested under both runtimes; the Bun test disables Node inspection to
verify FFI priority. Strict TypeScript checking with the existing Tofu compiler
7.0.2 passes. No third-party dependency or local performance claim was added.

## Tofu coordination and readiness gate

The user assigned all Tofu migration, comparative benchmarks and eventual
libtorrent removal to the separate Tofu thread
`bfdeee13-7979-4cdf-b050-8f97700605db`. Do not modify Tofu in parallel. Its current
engine remains the reference until equal-condition measurements are available.
The current readiness assessment and SDK artifact/API details were sent through
`t3_thread_send` on 30 October 2026. This is not a ready-for-integration signal.

Send a new message to that thread when the SDK can actually replace its engine,
with API, package/artifact paths, tested capabilities and exact limitations.
Admission requires magnets/metadata, downloading/seeding, file/range selection
and streaming priorities with 16 MiB anticipation, reading during transfer,
persistence/resume, pause/resume/removal, required discovery/transports,
counters/events, clean shutdown and completion only after disk flush. Missing
capabilities must be discussed explicitly. This SDK currently only inspects v1
metadata; there is no reliable completion date for the remaining engine work.

Verification of this boundary: required formatting, standard build and default
Zig tests pass; the complete root suite has 112 tests, plus the CLI test and
three native ABI tests (116 total). The build now propagates the selected
optimization mode to the shared Zig module too, so ReleaseSafe checks compile
that module in ReleaseSafe rather than silently retaining Debug.

An explicit `zig build -fincremental` was attempted on this Zig 0.17/macOS toolchain.
The compiler's Mach-O linker aborted with `TODO(MachO2): load archive`. Standard
cached builds pass afterward. Incremental mode is therefore not enabled by default;
this toolchain limitation remains visible rather than being reported as a passing
check. No network smoke test was required for this inspection-boundary change.


## Verified metadata retrieval over TCP

The core and CLI now retrieve BEP 9 metadata from an explicit TCP peer:

```
zig-out/bin/zigtorrent metadata <40-hex-info-hash> <ip:port> <new-info-file> [timeout-ms]
zig build test-metadata-network
```

The output is the raw info dictionary, not a complete .torrent container. It is
SHA-1 checked against the supplied hash and validated as canonical Bencode with a
dictionary root. A later torrent admission step must still validate the semantic
schema and supported torrent version before downloading file data. No magnet URI
parser, discovery of metadata peers or engine SDK operation is implied here.

`src/session/metadata.zig` reuses the existing TCP channel; its raw-frame method
allows the metadata phase to consume bounded availability/control messages before
the torrent layout is known. Availability is discarded in this phase. Extension
IDs remain directional: the local advertised ID is 1, outgoing requests/rejects
use the peer's current advertised ID. Additive handshake updates are accepted;
disabling metadata, inconsistent size, unsolicited data, reject and hash failures
abort the retrieval. Requests for our incomplete metadata receive a reject.
Unknown extension IDs/types are ignored within the same frame/time budgets.

Core workspace is allocated once at CLI startup: at most 1 MiB info bytes, 64
receipt markers, 65,536 Bencode nodes and a 32,774-byte frame. Parser depth remains
64, the extension handshake is bounded to 4096 bytes, and metadata headers to 256.
There is one TCP connection and one metadata request in flight, no retry queue,
a maximum of 4096 received frames and one absolute deadline across connection,
handshake, reads and writes. No new production allocator use is added after
workspace setup. The existing warmed I/O pool remains the transport task budget;
system/socket allocations are outside this core-storage claim.

The output file is created exclusively after verification, written and synced
before success is printed. Existing files are preserved. A disk write/sync error
is returned; there is no claim of transactional output on a disk failure.

Seventeen real TCP tests cover multi-block fragmented messages, different local
and remote IDs, mapping changes with a request in flight, pre-verification serving
rejection, explicit reject/disable, global deadline, frame flood, oversized and
truncated frames, size capacity/agreement, unsolicited blocks, wrong peer hash,
corruption, canonicality despite a matching hash and existing output protection.
Two deterministic transcript tests cover the outgoing messages and frame budget;
a third test fuzzes bounded transcripts using a single startup workspace. These
are local scripted-peer tests, not interoperability certification with a released
third-party client.

The SDK tests now additionally exercise all explicit package entries and the
root factory's WASM override: 31 Bun and 3 Node tests pass. Binary parity includes
single-file, multi-file and bigint metadata. The 32 previous TCP tests still pass.
The SDK remains metadata inspection only, and the Tofu integration gate remains
closed. No throughput/CPU/memory improvement is claimed.


Final verification of these milestones: required format/build/default Zig checks
pass (119 tests); ReleaseSafe passes the same 119 tests, the 17 metadata network
tests and 31 Bun/3 Node SDK tests. Bounded session-transcript fuzzing completed
10,304 runs; the separate bounded header fuzz completed 5067 runs. No failure was
found. These counts describe executions, not protocol coverage percentages.

An isolated TypeScript consumer without Bun/Node ambient declarations initially
failed because exports pointed to implementation sources. Public `.d.ts` entries
and shared `types.ts` now isolate the public contract. Both an external temporary
consumer and the permanent `sdk/typecheck/` fixture pass. A static declaration
parity check compares factory/module signatures with their implementations.
Both strict TypeScript projects pass with compiler 7.0.2. No Tofu file was modified.


## Native v1 magnet resolution and resume

The previous goal turn delivered verified Bun/Node/WASM boundaries and native
BEP 9 retrieval; it was progress, not a wait or a completion of the full mission.
This milestone now connects magnet input to actual single-file downloading:

```
zig-out/bin/zigtorrent magnet '<magnet-uri-with-x.pe>' <new-output-file> [timeout-ms]
zig-out/bin/zigtorrent magnet-resume '<magnet-uri-with-x.pe>' <existing-output-file> [timeout-ms]
zig build test-magnet
zig build test-magnet-network
```

`src/torrent/magnet.zig` parses at most 65,536 URI bytes and 256 flat parameters,
borrowing raw spans and decoding escapes into caller memory. Hex/base32 btih,
SHA-256 btmh and hybrid identity are distinguished. Equivalent topics are allowed,
conflicting identities rejected. No unknown parameter is silently discarded.
The independent bounded URI fuzz completed 5188 runs.

`src/torrent/metainfo.zig` now admits trackerless .torrent containers and raw info
dictionaries through the same schema/path/piece validation. Verified BEP 9 bytes
therefore need no synthetic container or second metadata copy. An absent announce
becomes an empty span; explicitly malformed/empty announce fields remain rejected.
The SDK's shared test battery now covers trackerless inspection in all backends
(34 Bun tests plus 3 Node tests).

`src/session/magnet.zig` admits at most 64 unique literal x.pe addresses, retrieves
and verifies metadata with fallback, validates the v1 schema, and then uses the
existing peer-download/resume loop. That loop now accepts bounded native IP
addresses directly, shared by UDP discovery and magnet resolution. The metadata
donor is tried first for data, and a single peer ID/network deadline spans all
attempts. Each peer attempt is capped by both the remaining global network budget and
the configured per-peer cap. The CLI allocates parser, metadata, file/path and transfer
workspaces before networking. There is no allocation added inside the session.

Fourteen scripted-peer TCP tests cover encoded peers/base32/deduplication,
metadata failover, data fallback preserving verified pieces, partial and complete
resume, missing/existing-file protection, invalid metadata hash, semantic
validation despite a matching hash, v2 info masquerading under btih, and explicit
unsupported source/selection errors. The existing 32 transfer tests and 17
metadata TCP tests pass after the shared fallback-loop change. Unit tests cover
URI/parser/peer capacities, conflicting topics and hostile encodings. One new
negative schema test initially expected MissingField; the existing validation
correctly returns InvalidFileMode for a dictionary with neither length nor files.
The test expectation was corrected without weakening validation.

Limitations remain explicit: no DHT/tracker magnet discovery, hostname x.pe,
webseed/exact-source fetching, file selection/priority, multi-file/v2/hybrid
transfer or SDK engine operation. A so request fails before network/file output.
The parser recognizing btmh/hybrid is not transfer support. The current seeder
still lacks metadata serving, so it cannot yet supply this magnet workflow to
another ZigTorrent process. Two sequential connections are used for metadata and
data; no latency/performance gain is claimed. See `docs/magnets.md` for API budgets,
examples and exact behavior.

Verification encountered one transient 5-second subprocess guard expiration on
an unsupported hostname case while multiple Zig compilations ran concurrently.
The exact binary rejects that case correctly in isolation, and the isolated
14-test suite passes. The same suite passes with ReleaseSafe too. The process
inspection showed concurrent compilers; this is consistent with load but does
not prove a worker-initialization cause. The failure is recorded rather than
counted as success. Further compilation is limited with -j1 to reduce pressure.
The production network deadline and test assertions were not relaxed.

Required formatting, standard build and the complete default Zig suite pass
(127 tests). Strict TypeScript implementation/declaration parity and the isolated
consumer fixture pass. Tofu remains untouched and the integration-ready gate
remains closed. The next native gap is verified BEP 9 serving, then broader
peer discovery and the shared engine lifecycle/events/streaming API.


ReleaseSafe also passes the final 127-test Zig suite. The 14 magnet TCP tests and
34 Bun/3 Node SDK tests pass with that mode. The explicit Yuku repository/URL was
requested through the non-blocking input tool; its identity remains unconfirmed,
and no design pattern is attributed to it while other engine work continues.


## Verified metadata seeding and Yuku identification

The previous goal turn was progress: bounded magnet parsing and real v1 download/
resume were delivered. This turn adds `src/peer/metadata_service.zig` and wires it
into the native seeder. A service can only be constructed after a full SHA-1 check
and canonical Bencode dictionary validation. Its source is a borrowed immutable
snapshot. Torrent now retains the raw info span with a checked accessor, so serving
requires no synthetic container or metadata copy at initialization.

Local/remote extension IDs remain separate. The seeder advertises ID 1 and raw
metadata_size only to peers negotiating BEP 10. The remote map is reset on each
connection, supports additive changes/disable, and determines reply IDs. Invalid
piece indices get matching rejects. At most four times the block count are
admitted for replies per connection; later requests get reject, with a saturating
counter and no queue. Output exhaustion fails without consuming the quota.

The metadata output buffer is distinct from the piece cache, preventing an
interleaved metadata response from overwriting verified cached file data.
`seed.serve_with_workspace` accepts caller-preallocated storage; the convenience
`serve` uses a bounded workspace on the stack. The workspace now includes a
65,536-node parse scratch and 16,640-byte metadata output in addition to the
existing data/bitfield buffers, so static storage increases. This is disclosed as
a feature cost, not a measured memory/performance improvement.

The seed CLI accepts an optional connections-limit (1 to 128, default 1). One
listener/workspace is reused sequentially, one peer ID remains stable across the
window, and a single absolute deadline spans accept/handshake/read/write. Use
`seed <torrent> <ip:port> <source> <timeout-ms> 2` for the current magnet workflow's
metadata and data connections. Serving remains single-connection-at-a-time and
aborts on a peer error; this is not the persistent multi-peer engine lifecycle.
The absolute deadline is checked before every frame so continuously ready input
cannot keep the connection alive indefinitely. A temporary total-frame quota was
removed before this milestone was finalized, preserving legitimate long data
transfers within the configured active window.

Four pure service tests cover constructor integrity/canonicality, directional IDs,
updates/disable, block/tail boundaries, out-of-range rejection, quota and output
capacity, plus bounded fuzz streams (5309 runs). Thirteen new TCP tests cover
exact metadata bytes, multi-block info, mapping changes/reset, rejects/quota,
cache isolation, unknown metadata kind, missing negotiation, stable identity,
connection admission, a continuous ready-message flood deadline and both magnet
download and resume between two native ZigTorrent processes. Existing 32 TCP,
17 metadata-client and 14 scripted magnet tests pass. No third-party/WebRTC
interoperability certification is inferred from these tests.

Yuku was identified after the user's clarification as the TypeScript parser in
[yuku-toolchain/yuku](https://github.com/yuku-toolchain/yuku), inspected at commit
118ea7f75b6bf850ea4f64ff8a97353cf425e5e3. Actual AST, parser, traversal, transfer and
Node-API sources were read. The indexed flat layout is relevant; arena growth,
allocation-on-pool-miss and recursive traversal with an allocating deep fallback
are not copied into this project. The pinned license is MIT. No Yuku code or
dependency was imported. See `docs/yuku-architecture-audit.md` for precise sources
and distinctions; earlier unknown-reference notes are historical.

A parallel user-authorized SDK restructuring occurred in the separate progress/
SDK thread during this milestone. Its new source/test/type folders, direct TS
Bun exports, generated Node artifacts and quality-tool changes were preserved.
One SDK build failed while src was being moved; rerunning after the new layout
settled passes 35 Bun and 3 Node tests. Both strict TypeScript projects pass at
`sdk/tsconfig.json` and `sdk/tests/typecheck/tsconfig.json`. Current native artifacts
are in sdk/native/ and zig-out/lib/, not the previous sdk/dist/native location.
No Tofu file was modified. The SDK still exposes inspection only, so no readiness
signal has been sent to the Tofu migration thread.

An earlier ReleaseSafe run compiled the temporary frame-quota implementation
while a new deadline-flood test was added. That binary reported PeerFrameLimit,
as expected for its earlier source, rather than the final Timeout behavior.
The final sources are verified again without modifying Zig/test code during the
build. No passing result is claimed for that stale binary/test combination.


Final checks for the seeding milestone: required formatting and standard build
pass. The default Zig suite passes 131 tests; the ReleaseSafe suite also passes
131 tests. The final deadline-checking CLI passes all 13 metadata-seed network
tests in Debug and ReleaseSafe. The SDK in its new layout passes 35 Bun and 3 Node
tests, and both strict TypeScript projects pass. Service fuzzing completed 5309
runs. The 32 existing transfer, 17 metadata-client and 14 magnet TCP tests remain
green. No additional benchmark, real-browser or released third-party client test
was performed, and no throughput/CPU/peak-memory gain is announced.

The next gap is magnet discovery beyond explicit x.pe peers, followed by the
shared engine's lifecycle/events and file/range streaming APIs. Tofu migration,
comparative benchmarks and final libtorrent removal remain assigned to the Tofu
thread once the integration gate is genuinely met.


## Magnet UDP tracker discovery and bounded native DNS

The previous goal turn delivered verified metadata serving and the two-process
magnet path, so it was progress. This turn removes the requirement that a v1
magnet provide an explicit literal x.pe peer. `session/discovery.zig` now supplies
bounded batches from literal/DNS x.pe endpoints and alternative UDP tr URLs.
Metadata failures move to a new source; after data failure, new sources continue
using intact metadata and already-verified disk pieces. One peer ID, tracker key
and global deadline span the session, with per-operation and per-peer limits.

`net/endpoint.zig` validates borrowed host/port spans. `tracker/url.zig` preserves
path/query bytes and rejects malformed URLs/ports before networking. The optional
BEP 41 URLData sender chunks up to 1024 bytes into <=255-byte options and keeps
Draft status explicit. Empty data preserves legacy 98-byte requests. A boundary
test found that inferred u8 length arithmetic overflowed at 255; explicit usize
lengths fixed it, and every length through 1024 now passes. A first set of three
fallback fixtures also accidentally assigned no peer to the successful second
tracker; correcting the fixture routing made the intended actual transfer checks
pass. Neither failure was hidden as a successful check.

A native DNS agent implemented only `net/dns.zig` and `net/dns_client.zig`. The
codec uses indexed/flat records and iterative compressed-name/CNAME traversal.
The UDP client checks provenance, fresh random transaction IDs and exact question,
shares time between A/AAAA, supports cancellation, and loads bounded hosts/resolver
files. Discovery uses localhost first, then /etc/hosts and /etc/resolv.conf, unless
an explicit DNS server override is supplied. No libc resolver or runtime allocator
was introduced. Zig 0.17's macOS Threaded.netLookup path is unimplemented without
libc, which is why it was not used. Source input and operation-clock extremes are
validated explicitly. /etc/hosts helpers were also kept independently callable.

Before metadata is known, the tracker announce's nonzero left=1 is an incomplete
placeholder rather than a real byte counter. After a data failure, subsequent
queries use exact remaining bytes from revalidated disk pieces. Completion still
requires file sync; no completed event is emitted by this one-shot discovery path.
An expired UDP operation does not issue a premature extra retry during the final
rounded millisecond. Normal 15-second retransmission timing is still tested.

New limits: 64 peer endpoints, 16 supported UDP tracker URLs, 64 unique candidate
IP addresses, 16 DNS answers, 128 DNS records, 8 aliases, 32 compression pointers,
64 DNS packets and three query attempts. Packets are <=4096 bytes; system text
configuration is <=16 KiB with three resolvers. Existing core/metadata/transfer
buffers, binding/JS budgets and the fixed I/O task pool remain distinct. Up to two
family listeners and one active outbound socket are used; incoming peer service
on the advertised ports is still absent and is explicitly documented.

Validation: required format/build/default Zig checks pass (155 tests). ReleaseSafe
passes the same 155 tests and all 15 new discovery integration tests. The existing
32 TCP transfers, 17 metadata-client, 13 metadata-seeder and 14 direct-magnet tests
pass. The 10 UDP network tests pass, including real retransmission timing. DNS
has 18 direct tests and 5143 fuzz runs; URL fuzzing completed 5022 runs. Native
IPv4 and IPv6 UDP/TCP paths, DNS tracker/peer hostnames, localhost, URLData query
preservation/chunking, deduplication, source fallback, exact verified-left counters,
no-output on failure/deadline and saturation are covered. The tests use local
scripted DNS/trackers/peers, not public trackers.

SDK non-regression: 35 Bun and three Node tests pass with the current source-first
Bun exports and generated Node artifacts. `bun run --cwd sdk check` passes both
strict type projects. The parallel SDK/quality work is preserved, with no Tofu
modification. No benchmark gain or third-party interoperability certification is
claimed. See `docs/tracker-discovery.md` and the updated BEP/feature matrix.

Still absent: DNS TCP fallback, DNSSEC/DoH/mDNS, search/scoped macOS resolver
policy and a DNS cache; HTTP(S)/WS(S) tracker clients, DHT/PEX/local discovery,
tracker tiers and durable announce lifecycle; v2/hybrid/multi-file transfer and
selection/streaming; the shared SDK engine lifecycle/events. The full goal and
Tofu integration gate remain active and unmet. The next priority is exposing a
real bounded engine through the native SDK rather than another inspection-only
surface, while keeping the pure protocol core reusable by WASM adapters.

## Native SDK downloads and transfer lifecycle

The native SDK now executes real v1 magnet downloads on prewarmed Zig workers.
`session/engine.zig` owns two fixed slots and their complete metadata/discovery/
transfer workspaces. `session/progress.zig` publishes bounded atomic observations.
`bindings/engine.zig` exposes serialized binary commands with leases, session
identifiers, stale-handle rejection and cleared output after errors. The same
native image exposes direct Bun FFI symbols and Node-API `engine_command`.

The unified SDK adds `create_engine`, automatic Bun-first dispatch, explicit
runtime factories and typed `start`, `snapshot`, `pause`, `resume`, `remove` and
`close`. Control commands are synchronous and can wait for OS cancellation or
disk cleanup; the actual download runs outside the JS thread. Result snapshots
are immutable, bigint counters survive subsequent calls, and Bun decodes a native
memory view while holding the command lease. Node copies the small response.
The WASM target still provides metadata inspection only.

Pause cancels and joins the active worker before any slot is reset. Resume
renegotiates metadata and hashes existing disk pieces; it retains the handle but
starts a new execution deadline and written counter. A remembered successful
output open distinguishes a paused transfer's file from a file created by
someone else during metadata resolution. Default exclusive creation continues to
protect the latter. Remove leaves disk content intact. Final completion follows
successful file sync and worker cleanup, not receipt of the last network block.
Progress distinguishes revalidated bytes from newly validated/written bytes.

The TCP verified bitfield is now updated immediately after successful piece
writing, before sending Have. Progress counters are optional in existing Zig
callers. The snapshot reads verified bytes before total bytes to preserve their
publication relationship during the metadata-to-data transition. Independent
in-flight fields are observations, not a transactionally coherent event log.

Validation on Zig 0.17.0 / macOS aarch64 / Bun 1.4.4 / Node 24.4.0:

- `zig fmt --check build.zig src`, `zig build -j1` and default tests pass.
- 165 Zig tests pass in Debug and ReleaseSafe, including startup/teardown,
  saturation, generation exhaustion, stale handles and failed/canceled flushes.
- 45 Bun tests and four actual Node tests pass in Debug and ReleaseSafe, plus
  network lifecycle runners in both runtimes. A local scripted TCP peer verifies
  JS timers during a blocked native transfer, pause after one piece, resume
  without redownloading it, repair after paused-file corruption, completed-file
  resume, exclusive creation, pause before output creation, saturation and socket
  cleanup on close. A malformed handshake in the initial test peer caused a
  test failure; correcting its peer ID from 21 to 20 bytes resolved that failure.
- Existing 32 TCP, 14 direct-magnet and 15 tracker/DNS magnet scenarios pass.
- `zig build test-native-abi -j1 --fuzz=10000` completed 10,074 structured/raw
  request-decoder runs without failure. This is decoder fuzzing, not full engine
  state-machine/network fuzz coverage.
- Both strict SDK type projects pass. Targeted SDK Biome checks passed.

`audit-io` now reports Engine at 11,387,968 bytes and each magnet workspace at
5,519,256 bytes. The Engine total includes both slots and the 66,496-byte runtime;
eight requested 256 KiB worker stacks are separate. Its task pool still reports
zero denied allocations and zero occupied slots after the audit. These are
reserved structure/pool figures, not RSS or performance measurements; JS objects,
inspector globals, binding overhead, kernel resources and thread guards/TLS are
separate. See `native-sdk-engine.md` for the exact API and limitations.

Tofu remains untouched and no integration-ready notification was sent. Still
missing: SDK seeding and resolved metadata access, multi-file/v2/hybrid transfer,
selection/range priorities/streaming with 16 MiB anticipation, event history and
wire counters, persistent swarm/tracker lifecycle, DHT/PEX, HTTP(S)/WS(S), uTP,
WebRTC and browser download/storage adapters, automatic runtime teardown hooks,
full interoperability and comparative benchmarks. This milestone does not meet
the Tofu replacement gate; the full goal remains active.

## Shared v1 multi-file download, resume and seeding

`storage/files.zig` now provides a bounded contiguous torrent byte space over a
flat table of up to 64 open files. Positional read/write operations preserve
metainfo file order, skip empty files and split crossing pieces over the correct
files. The parser retains `Torrent.multi_file`, including one-entry files lists.
An explicit output path denotes the root directory itself for multi-file data;
the advisory torrent name is not automatically appended.

TCP download, magnet resolution/transfer, UDP-discovered downloads, resume and
CLI seeding use the shared Storage implementation. Bun FFI and Node-API inherit
real multi-file magnet download/resume with the existing typed Engine API. The
single-file scan retains its existing size check to skip reads beyond EOF.
The old single-handle Zig transfer/scan functions remain adapters.

All paths, spans, depth, total lengths and file collisions are checked before
filesystem changes. Multi-file components reject traversal, separators, control
characters, ambiguous trailing characters, duplicate/prefix and ASCII case
collisions. Directory traversal is iterative and anchored to directory handles,
without following child symlinks. Existing regular-file kind and hard-link count
are checked before and after opening; writes reject hard links. All descriptors
and file offsets live in caller-preallocated storage, with no runtime heap or
descriptor-cache fallback. Limits: 64 files, 64 path components, 255 bytes per
component and 4096 bytes per metadata path. The metadata inspector's 4096-file
limit is separate; native transfer returns TooManyFiles above its smaller bound.

Resume creates missing child files without truncation and rehashes whole pieces
across boundaries. A short read stops at the truncated file instead of shifting
later files into the missing bytes. Seeding checks exact source lengths and all
piece hashes before listening. Completion follows successful sync of every data
file. A second-file sync failure/cancellation cannot produce completed state.
The output ownership flag is set immediately after root creation, allowing pause
during the next directory open to resume its partially-created root safely.
Partial opening errors close acquired handles and leave output for recovery.

Validation on the existing macOS aarch64 toolchain:

- Default Zig suite: 175 tests. ReleaseSafe passes the same 175 tests.
- Nine storage tests include crossing ranges, empty/missing files, truncated
  reads, bounds, path aliases/symlinks and an injected Canceled immediately after
  root creation. TCP tests inject a failed/canceled second-file flush.
- `zig build test-storage -j1 --fuzz=10000`: 10,066 bounded layout-validation
  runs without failure. This fuzzing covers metadata/span admission, not arbitrary
  filesystem or network failure schedules.
- Fourteen new real CLI scenarios cover multi-file fetch/resume, cross-file
  seeding ranges, Zig-to-Zig transfers, forced process interruption, complete
  resume without a peer, one-entry multi-file layouts, 64 empty files, missing
  files, corruption, existing outputs, hostile paths/symlinks and explicit limits.
- Actual Bun and Node SDK runners verify crossing-piece pause/resume, requesting
  only the missing piece, repair after paused-file corruption, final bytes,
  zero-length files and bigint counters. The existing 45 Bun/four Node tests
  and single-file SDK network runners pass, in Debug and ReleaseSafe.
- Existing 32 TCP, 14 direct-magnet, 15 tracker/DNS-magnet and 13 metadata-seeding
  scenarios pass. Strict SDK type projects and targeted runner formatting pass.

`audit-io` now reports transfer workspace 1,083,016 bytes, magnet workspace
5,520,816 bytes and Engine 11,391,104 bytes, including two transfer slots and
the existing runtime. Each included storage table is 1560 bytes. Pool counters
remain zero denied requests/zero occupied slots after the audit; this is not an
RSS measurement or a comparative performance result.

See `multi-file-storage.md` for exact semantics and constraints. Data-file flush
does not establish machine-crash durability of new directory entries; directory
fsync is not implemented. Hostile concurrent local renames/object replacement,
complete Unicode/platform filename compatibility and other native platforms are
not certified. SDK seeding/resolved metadata access, selection/range streaming,
v2/hybrids, DHT/PEX, other trackers/transports, browser networking, events and
comparative benchmarks remain outstanding. Tofu is untouched; no readiness
notification has been sent and the complete goal remains active.

## Native metadata, verified live reads and priority windows

The SDK now exposes working `metadata`, `prioritize` and `read` methods through
both Bun FFI and Node-API. Resolved info bytes are converted into the same ZT01
metadata records using a caller-owned output buffer; the inspector's byte format
is unchanged and its output globals are not shared with Engine encoding. ZTM1
wraps source/records and file mode, while ZTR1 wraps owned read data and range
identity. Truncated, oversized and malformed packets have explicit errors.

`session/stream.zig` publishes the immutable torrent header/file table with
release/acquire synchronization, plus a fixed atomic verified bitmap and one
atomic priority window. `torrent/picker.zig` uses bounded monotonic cursors to
request unverified priority pieces before the normal remaining torrent. Each
priority range is file-relative with 16 MiB anticipation clipped to that file;
whole-piece rounding can include an adjacent file. New priority replaces the
previous one at the next piece boundary. It does not interrupt an outstanding
block or exclude the other files from downloading.

The worker publishes the verified bit only after complete piece validation and
successful scattered writing. Valid-bitfield slices are published, not the
uninitialized tail of the preallocated workspace. Engine reads first check all
intersecting pieces, then read and SHA-1-verify each full piece in a separate
1 MiB scratch before returning 1–65536 file bytes. Failed/corrupt later data
invalidates the entire response. Bun decodes while holding the lease and copies
byte results to JS ownership; metadata is deeply frozen. Node copies its bounded
response. JS byte chunks remain mutable without modifying native storage and
survive later calls.

Storage lifetime now follows Engine ownership: pause, completion and post-open
failure retain bounded descriptors/file locks for reads. Resume joins, closes,
resets publication/priority and reopens/revalidates; remove/close join and release
all descriptors. Workers do not take the control lease. This avoids a close/read
race without adding an unbounded reader queue. Native Zig metadata results are
borrowed until resume/remove/close/reuse; JS values remain independent.

Validation on Zig 0.17.0/macOS aarch64 with Bun 1.4.4/Node 24.4.0:

- Required format/build checks pass; default suite has 185 Zig tests, passing
  Debug and ReleaseSafe. New tests cover picker replacement/order/bounds,
  lookahead clipping, atomic verified publication/reset, file-range bounds,
  caller-owned metadata encoding and extended request packets.
- 51 Bun tests and four actual Node tests pass. Existing single-file/multi-file
  SDK network scenarios and the new streaming scenarios pass in both runtimes,
  in Debug and ReleaseSafe.
- The scripted peer blocks piece 0, prioritizes piece 4, then verifies live reads
  while piece 1 remains blocked. Tests verify frozen metadata, independently
  owned read data, wrong ranges, not-ready data, reading while paused/complete,
  hash failure after changing another file in the same piece, resume repair
  without fetching piece 4 again and stale handles.
- `sdk/examples/stream.ts` executes against that peer as a Bun subprocess and
  produces byte-identical selected-file stdout. An initial example race was
  corrected: priority updates may meet an already-completed worker; the example
  accepts TransferNotRunning only after confirming complete, then reads normally.
- Separate fuzz reports: 10,012 piece-picker runs and 10,008 file-range runs via
  `test-stream --fuzz=10000`, plus 10,041 extended ABI decoder runs. These are
  bounded structural/state tests, not full network/scheduler failure simulation.
- Existing 32 TCP, 14 direct-magnet, 15 tracker/DNS-magnet, 13 metadata-seeding
  and 14 multi-file CLI scenarios pass. Both SDK type projects pass; targeted
  SDK formatting and Zig function/line bounds were checked.

Current audit sizes: Engine 12,456,384 bytes, including the one 1,048,576-byte
verified-read scratch and 8344-byte Live state per slot. Magnet workspace remains
5,520,816 bytes; storage tables remain 1560 bytes. Engine binding response storage
is a separate 1,278,044 bytes, reused across calls; polling clears only its
56-byte snapshot header. Worker stacks/inspector globals, JS metadata and owned
chunks, runtime buffers and kernel resources are separate. JS application
retention is not bounded by this SDK. These figures are not RSS or a comparative
performance benchmark; repeated whole-piece read hashing has not been benchmarked.

See `native-streaming.md` and the updated matrix/API docs. File exclusion and
multiple priorities, SDK seeding, events/wire counters, durable swarm/reannounce
lifecycle, v2/hybrids, DHT/PEX, HTTP(S)/WS(S), uTP/WebRTC, browser download/storage
adapters and comparative benchmarks remain incomplete. Tofu HTTP/range playback
has not been integrated here; Tofu is untouched and the full replacement-ready
notification gate remains unmet. The full goal stays active.


## Persistent SDK seeding and asynchronous Bun FFI restoration

The shared native Engine now starts verified v1 seeding through start_seed, with
single/multi-file sources, literal IPv4/IPv6 listeners, bounded per-client
deadlines and persistent sequential connections. Pause/resume/remove/close own
and release the listener/client/source explicitly. Snapshots expose listener,
accepted/active/error counters and fully sent payload bytes. No automatic
tracker announce, simultaneous seed peers or download-to-seed transition is
claimed. See [native seeding](native-seeding.md).

The external SDK migration to Promise<Result<T>> was retained. Its Node-API
bridge remains owned by its author. Bun's temporary Node-API delegation was
replaced with direct FFI again: synchronous inspection and one Bun Worker for
engine commands. The same eight-request admission bound reserves one place for
close. A Worker holds the Zig lease across a native-pointer handoff; JS decodes
the external ArrayBuffer immediately, then acknowledges release. Metadata,
snapshots and read chunks never retain that native view. The request is cloned
once into the Worker, not claimed zero-copy across that boundary. Error strings
are read with CString while the lease remains held. Native inputs use Bun's
buffer/buffer_length pair; empty inspector input takes the null-free empty ABI.

Tests now prove that automatic and compiled Bun factories bypass Node-API,
that Node/Bun share C ABI ownership, that ordinary queue saturation preserves
close admission, that decode failure releases the lease, and that failed Node
initialization does not shut down a C ABI-owned engine. Actual SDK runners test
download, multi-file repair/resume, streaming/16 MiB lookahead, seeding, BEP 9,
large metainfo, IPv6 and the stream/seed examples. Debug and ReleaseSafe both pass
69 Bun tests, six actual Node tests and all eight runtime/network runner
combinations. Required formatting, standard build and global Zig tests pass;
the global Zig tests also pass in ReleaseSafe, with the current integration
and deterministic simulation targets included by the build graph.

Lint was restored as ultracite check. Biome uses the repository VCS root with
ignore-file lookup disabled; generated directories remain excluded. The native
Bun checker and both strict TypeScript configurations pass. Native artifacts
are written to a temporary inode and renamed: rewriting a loaded Mach-O image
in place had produced macOS SIGKILL despite a valid on-disk code signature.
The source and compiled Bun backend both open/close successfully after the fix.

The current I/O audit records Engine 12,456,832 bytes, ABI output 1,278,044 bytes,
and no denied/leaked task slots across 32 exchanges. These are structure/pool
measurements, not RSS or comparative benchmarks. The Node bridge separately
reserves 18,647,136 payload bytes plus slot/runtime metadata, a 65,536-byte pool
and one requested 256 KiB control stack. Bun's queue/request clone, Worker/JIT/GC
and decoded JS objects have a separate runtime budget, outside the core's
allocator guarantee. The combined native image still includes Node bridge static
storage even when Bun only calls FFI.

Bun FFI has no native environment cleanup hook. Explicit close is required
before terminating its JS owner; fatal Worker/runtime termination is not
recoverable by this adapter yet. Bun upstream documents FFI as experimental.
No production certification, performance gain, complete BEP compliance, browser
networking or Tofu readiness signal is claimed. Tofu remains owned by its
migration thread. The parallel integration migration owns tests/, CI and its
build targets; no changes were made to those reserved files here. All future
core process scenarios use tests/integration Zig rather than Python.


## Seeder UDP registration, tracker tiers and ZTS4 diagnostics

The previous Bun FFI section records a verified historical milestone. Subsequent
external SDK edits removed its Worker/FFI files, restored Node-API delegation
under Bun and replaced the corresponding tests. The current tree therefore does
not satisfy the requested Bun FFI backend. Coordination was requested here; this
turn preserves the external Node bridge and does not claim that wrapper tests
prove FFI behavior. Atomic native-artifact replacement and native Bun typechecking
remain present. Tofu is still untouched and the full replacement gate is unmet.

The Zig seeder now runs an actual UDP tracker lifecycle concurrently with its
listener/client: started, regular interval announcements and bounded stopped
cleanup. Already-complete sources never send completed. The same peer ID is used
for TCP and tracker announces, with a stable key, UDP source port and connection
ID cache lasting strictly less than 60 seconds. Source verification precedes
listener/registration. Source counters report left=0, downloaded=0 and completed
payload bytes sent in the current execution.

A bounded BEP 12 catalogue has 16 URLs/16 tiers, borrowed URL spans, announce-list
priority, bounded in-tier shuffle, stable success promotion and sequential
fallback. The metainfo parser now ignores legacy announce when announce-list is
present. Unsupported transports are explicit tracker failures; HTTP(S)/WS(S)
networking is not implemented. Tracker errors do not stop direct seeding and are
published through immutable SDK snapshot.tracker. Failed rounds back off 15s to
3840s; interval zero becomes one second. A pure virtual-clock schedule and fuzz
exercise overflow, hostile intervals, capped retries and recovery.

SDK start_seed now defaults announce_trackers to true, with explicit false to
disable the catalogue/network and tracker_timeout_ms defaulting to 3000. The
existing finite seed CLI is unchanged; seed-trackers is the new opt-in CLI.
Pause/remove/close, finite completion and timeout cancel/join the announce task.
All stopped attempts share 1000 ms, with confirmed registrations first. Review
caught a lost-started-response gap: the task now tracks potentially sent starts
separately and attempts stopped even if registration was not confirmed. Explicit
tracker rejection does not become a registration. The six real Zig integration
cases verify IPv4, IPv6, periodic service with exact upload counts, idle timeout,
tier failover, lost-started cleanup/reconnect and explicit CLI diagnostics for
unsupported schemes. They live in tests/integration;
no Python was added and CI/integration build ownership was preserved.

ZTS4 adds a 136-byte header and independent tracker phase/counters/numeric error,
followed by at most 128 bytes each of transfer/tracker diagnostic text. Legacy
snapshot decoding remains supported. Seed request offset20 is tracker timeout
(0 retains the 3000ms default), offset24 bit0 enables announcements, all other
bits remain invalid. The SDK explicitly sets this flag; legacy zero-flag callers
retain their previous no-announce behavior. Shared/detached/source-size and queue
bounds are unchanged. Stable error codes were appended and regenerated.

Current SDK Debug and ReleaseSafe verification passes 69 Bun tests, six Node tests
and all eight network runners, including real default announcements, disabled
mode, typed unsupported-scheme errors and pause cleanup. These currently use the
Node-API transport under both runtimes. Native ABI request fuzz completed 10,115
runs; the new lifecycle fuzz target completed 20,117 runs in its recorded report.
Required formatting/build/global tests and the parallel integration scenarios
pass. ReleaseSafe integration and dedicated lifecycle verification also pass for
all six lifecycle/CLI scenarios and worker exhaustion. The packet/peer scratch
was then shared sequentially between DNS and UDP instead of duplicated; the
final Debug global/SDK, ReleaseSafe lifecycle/integration and ReleaseSafe SDK
reruns pass. Lint and both strict Bun checker configurations also pass.

The updated audit records Engine 12,462,144 bytes, seed service workspace
4,278,280 bytes and its included tracker workspace 16,616 bytes. Each seed adds
one concurrent task using the existing prewarmed pool and at most 16 UDP sockets.
The task closes sockets on all graceful exits. The 32-exchange audit still has
128 acquisitions/releases, zero occupied/denied slots. Its structure/pool audit
is not an end-to-end allocation trace, peak RSS or comparative benchmark. Binding,
JS, worker stack/TLS and kernel budgets remain separate.

Known limitations include first matching-family DNS address retained per session,
no DNS address rotation/refresh, no dual-family listener, best-effort stop under
loss/abrupt termination, no download reannounce cycle, no third-party tracker
interop measurement, and no complete BEP 12/15 compliance declaration. See
[seeder trackers](seed-trackers.md) and the updated BEP/feature matrix. DHT/PEX,
v2/hybrid, uTP/WebRTC, browser engine, full Tofu integration and performance
comparisons remain required work; the goal remains active.


## Two-peer native downloads with bounded shared ownership

The get/magnet/magnet-resume/native SDK path now runs two data connections per
torrent through session/swarm.zig. Direct fetch/resume retain their existing
single-peer contract. The two native slots can run these downloads concurrently.
The flat scheduler leases distinct pieces by peer availability and current
priority window, then uses circular normal scans. Each worker owns its piece,
receiver, request, availability and separate Rx/Tx frames. Resume scans precede
workers; initial bitfields are copied under the scheduler mutex before sending.
Hash verification and positional writes precede bitmap/counter publication.
Network/disk I/O never occurs under the scheduler mutex.

Failure releases a lease without publishing it. A healthy connected worker polls
with retained partial-frame state and can reclaim released work without a remote
keepalive. Peer budgets apply to handshake, active piece and idle phases inside
the shared global deadline; waiting for a known leased piece uses that global
budget. This fixes the identical connection-deadline failure where the healthy
worker expired just as a stalled owner released its piece. The old sixty-second
global cap remains, and there is still one outstanding block per worker.

All completion cancels/joins workers before file sync. Fatal storage/resource
errors are retained separately and checked after join, so successful worker
completion cannot hide a late fatal. A deterministic test injects NoSpaceLeft
specifically during final cancellation and verifies failure, not success. Review
also caught peer-controlled frame length causing BufferTooSmall to look fatal:
that Receiver.feed error is now mapped contextually to MessageTooLarge. BrokenPipe
and ConnectionAborted are classified as peer failures while actual internal
capacity/storage/resource errors remain distinct.

The runtime now prewarms 16 workers and reserves 32 fixed I/O task slots. A queued
completion can precede its underlying thread's final epilogue, so transient
replacement admission uses 1ms cancellable backpressure within the global budget.
TCP deadline races reserve the timer first, before starting connect/accept. If
the second reservation fails, cleanup cancels the timer before retrying. A fault
test rejects two stream reservations, then verifies exactly one real connection
and no extra accepted sockets. No heap fallback or unbounded job queue was added.

Eight independent Zig process tests cover complementary peers behind a request
barrier, silent handshake cancellation, corruption, deterministic preservation of
committed pieces after truncation, stalled data-owner recovery, hostile prefix,
disconnect and delayed fragmented frames. Fragment gaps are 60ms across 25ms polls
with TCP_NODELAY; this fixture executes on macOS and skips Windows explicitly.
Two old order-dependent peer-mask assertions now check combined coverage; the
new deterministic preservation test retains the stronger no-redownload proof.
The scheduler has seven direct tests, Debug/ReleaseSafe verification and 10,105
independent fuzz runs. The standard test-stream fuzz target now includes it.

The actual Bun/Node SDK runners now synchronize four rejecting initial data
handshakes across both native slots, replace three failed candidates and finish
from two complementary peers. Both file outputs, exact progress counters and
owned verified reads are checked. Existing pause/resume, repair, streaming,
seeding and tracker tests remain active. SDK APIs and Node async bridge are
unchanged. The user clarified that the external SDK author also owns Bun FFI,
its dispatch and backend-specific tests; these files were left untouched here.
One earlier combined SDK run timed out in a backend ownership test at five
seconds; isolated rerun and subsequent full Debug/ReleaseSafe suites pass. The
cause was not reproduced and no timeout threshold or backend code was changed.

The audit records Engine 14,750,912 bytes, magnet workspace 6,635,056 bytes,
shared transfer workspace 2,197,256 bytes and per-peer workspace 1,093,752 bytes.
It reports 16 stacks requested at 262,144 bytes each, a 131,072-byte task pool,
128 acquisitions/releases across 32 exchanges, peak 16 occupied slots including
warmup, and zero remaining/denied slots. ReleaseSafe prints identical sizes and
counters. This is a structural/pool audit, not an exhaustive allocation trace,
RSS or a performance benchmark. Core structure cost rose 2,288,768 bytes from
the previous seeder milestone; requested core stacks rose 2MiB to4MiB. The Node
bridge's separate task pool also grew to131,072 bytes. These resource regressions
are published without claiming a throughput/CPU/latency gain.

See [concurrent download](multi-peer-download.md), updated API/budget documents
and BEP matrix. Metadata resolution and later named-source discovery remain lazy,
with no continuous swarm replenishment. Rarest-first, endgame, pipelining, upload
during download, download-to-seed transition, durable download announces, DHT/PEX,
v2/hybrid, uTP/WebRTC, browser engine, full Tofu integration and comparative
benchmarks remain required. Tofu and its retained benchmark reference are
untouched. The full goal remains active.


Final verification for this milestone: required formatting, standard build and
global Zig tests pass. ReleaseSafe unit/integration tests and the full SDK suites
pass; the SDK reports 69 Bun tests, six actual Node tests and all eight network
runner combinations, including synchronized two-torrent replacement churn.
Lint, both strict native Bun checker projects and function/line bounds pass.
The standard test-stream fuzz reports 20,118 runs across peer/piece scheduling
and 10,008 range runs. All eight new process scenarios pass in Debug/ReleaseSafe.
No Tofu file, backend-specific SDK dispatch/FFI file or CI file was changed here.

## Bounded eight-block data pipeline

The direct fetch/resume and native two-peer download paths now reserve up to eight
16 KiB requests per peer within its current piece. The common flat request-window
helper avoids already received and already pending blocks, uses caller storage,
and batches request frames before writing. Choke clears pending requests while
preserving assembled blocks; unsolicited late/duplicate responses are ignored.
An expired request window returns Timeout before admitting replacement requests
on that connection. Virtual-clock tests cover full and partial expiration.
Metadata retrieval remains sequential with one outstanding request.

Six independent real-process scenarios cover fetch/get with eight-request
barriers, reverse block order, an altered unsolicited duplicate, choke/unchoke
recovery, a seven-byte tail and final hash corruption. The latter leaves the
unverified piece unwritten and reports HashMismatch. The common SDK runner adds
an eleven-block piece, refuses a ninth outstanding request, and validates exact
counters, disk contents after completion and owned verified reads under actual
Bun and Node.

Initial global verification exposed two effects of the new pipeline. The old
stalled-peer fixture expected no second request; it now consumes and validates
its two distinct initial requests without responding, then requires timeout,
connection closure and lease recovery. A truncated peer with unread pipelined
requests can cause TCP reset rather than EOF. Partial-frame close/reset now
preserves TruncatedFrame, while closure before any frame bytes and unrelated
storage/resource errors retain their original diagnostics. These were corrected
before the final checks, not dismissed as pre-existing failures.

Final checks pass: zig fmt --check build.zig src, standard build, all Zig tests
including 139 integration scenarios, and the full SDK suite. Zig and SDK tests
also pass in ReleaseSafe. SDK checks report 69 Bun tests, six actual Node tests
and all eight native network runner combinations. Both native Bun checker
projects and Ultracite pass. The peer-state/window fuzz target reports 25,534
request-window runs, including 387 unique runs. New/changed functions and code
lines satisfy the 70-line/100-column limits.

The Debug and ReleaseSafe audit agree: Engine 14,751,808 bytes, magnet workspace
6,635,504 bytes, shared transfer workspace 2,197,704 bytes and per-peer workspace
1,093,976 bytes. The pipeline adds 896 Engine bytes relative to the initial
two-peer version. Worker count, requested stacks and 131,072-byte task pool are
unchanged. The audit still reports 128 balanced acquisitions/releases across
32 exchanges, peak 16 slots, zero occupied at the end and zero denied. These are
structure/pool measurements, not RSS or comparative performance results.

See [request pipeline](request-pipeline.md) and the updated BEP matrix. No adaptive
window, endgame, rarest-first, concurrent seeding, download-to-seed transition,
download tracker lifecycle, DHT/PEX, v2/hybrid, uTP/WebRTC, browser engine or full
Tofu replacement is claimed. No throughput/CPU/latency improvement is claimed
without comparative benchmarks. The full goal remains active.

The user clarified that the external SDK author owns Bun FFI too, including
sdk/src/bun/, SDK dispatch and backend-specific tests. These files and
node_async.zig were not changed by this milestone. The currently tested Bun entry
still uses the shared Node-API bridge; direct Bun FFI restoration remains with
that author. Tofu and CI were not modified here.

## Download UDP tracker lifecycle

CLI get and magnet/magnet-resume and native Engine magnet downloads now retain
up to 16 attempted UDP tracker sessions and refresh them during metadata and
data retrieval. The new download_lifecycle module reuses udp_client.Session,
the bounded tracker schedule and atomic diagnostics. Each session retains its
source port, key, identity and connection ID, with the existing one-minute TTL.
Started is followed by periodic announces using current verified/newly written
counts. The periodic task is joined before discovery mutates tracker records.
Known metadata enters verifying before storage opens, so subsequent reports no
longer use the unknown-size left=1 placeholder.

Completion announces require the existing post-sync completed phase, all bytes
verified and newly written bytes in the execution. Empty/already-complete resume
never announces completed. Pause/remove/failure/timeout/close attempt stopped;
all final events share a global one-second network budget, then every socket is
closed. Tracker diagnostics are now available for downloads through the unchanged
ZTS4 snapshot.tracker fields and remain separate from the transfer result.

Review found and fixed two lifecycle errors before final validation: periodic
announcements must also run during slow BEP 9 resolution, and a lost started
response must remain uncertain after a later explicit rejection. A new real UDP
unit scenario drops started, rejects a second started and still observes stopped.
The first global run also exposed an unnecessary cleanup connect after an initial
UDP connection handshake timeout. udp_client.Session now distinguishes a connect
attempt from an actual announce attempt; the existing no-premature-retry CLI
scenario passes again without weakening its expectations. The same uncertainty
and attempted-announce corrections apply to the seeder's existing announcer.

Eight new independent Zig process cases verify the initial and periodic event
sequence, barriers before metadata and before data, exact identity/key/source
port/connection reuse, completed only after exact disk contents, final hash
failure, disconnect, already complete resume, a lost stopped response and
periodic rejection followed by reconnect with a new connection ID. The common
SDK runner checks normal, pause/resume and two simultaneous tracker-backed
downloads in actual Bun and Node processes. It verifies exact event sequences,
byte counters and immutable tracker diagnostics. No production backend or ABI
shape was changed.

The standard build, required formatting and Debug global tests pass: 392/392,
including 147 process integration scenarios. The full Debug and ReleaseSafe SDK
suites pass: 69 Bun tests, six actual Node tests and eight network runner
combinations. Both strict Bun checker projects and Ultracite pass. Code changes
meet the 70-line function and 100-column limits. Final ReleaseSafe Zig validation
is recorded below after the last metadata-phase adjustment.

Debug and ReleaseSafe audits agree: Engine 14,772,032 bytes, magnet workspace
6,645,616 bytes and download tracker workspace 10,112 bytes per slot. Engine
structure cost rises 20,224 bytes from the eight-request pipeline milestone.
The shared client's attempted-announce field grows the seed tracker workspace
from 16,616 to 16,744 bytes. The 16 requested 256 KiB worker stacks and 32-slot
131,072-byte core task pool are unchanged. The TCP pool audit still reports 128
balanced acquisitions/releases over 32 exchanges, peak 16 slots, zero remaining and
zero denied. This audit is not an exhaustive allocation trace or tracker-heavy
load benchmark; no RSS/CPU/throughput/latency gain is claimed.

See [download trackers](download-trackers.md), updated native API budgets and BEP
matrix. Periodic replies currently request zero peers and do not replenish the
running peer set. Later source discovery remains lazy and suspends the periodic
task while it mutates records. Exchanges are sequential, so a slow tracker can
delay another one. Download BEP 12 tiers, HTTP(S)/WS(S), network scrape, DHT/PEX,
v2/hybrid, uTP/WebRTC, file exclusion, concurrent uploading/seeding and automatic
download-to-seed remain incomplete. Execution still has a 60-second network cap,
plus bounded cleanup; it is not yet a persistent Tofu engine. Browser transport,
Tofu replacement and fair comparative benchmarks remain outstanding.

Bun FFI, SDK dispatch, backend-specific tests and node_async.zig remain owned by
the external SDK author and were not changed here. Current Bun wrapper tests use
the shared Node-API bridge and do not validate the missing FFI restoration. Tofu,
CI and the Python-to-Zig migration documentation were not modified. The full
goal remains active.

Final verification after the metadata-phase adjustment passes in both Debug and
ReleaseSafe: 392/392 Zig tests, including all 147 integration scenarios and the
deterministic simulation tests. Required formatting and standard build also pass.
No scenario or timeout expectation was weakened to hide the initial failure.

## Concurrent bounded native seeding

The CLI and native SDK seeder now admit at most two active peers per torrent.
The existing total connections_limit remains distinct: finite CLI defaults to
one total connection, accepts up to 128 when requested, and retains its global
network deadline. Persistent SDK zero keeps serving until canceled. At most four
active seed clients run across both Engine slots. The manager uses one pending
accept, two indexed peer workers and three completion elements; additional peers
wait in the requested kernel backlog until an application slot becomes free.

Each peer has a private cache, frame, bitmaps, parser, metadata output and copied
BEP9 negotiated state/quota. Source storage and pinned metainfo remain read-only
shared inputs. Persistent peer errors are isolated; source integrity, disk,
resource and counter errors remain fatal. Cancellation closes pending accepted
streams, joins all peers and retains a fatal produced during final cancellation,
so another peer's success cannot mask it. Tracker cleanup follows peer joins.

The initial 64-CAS counter loop failed the real two-producer stress with
CounterContention. Upload/error totals now use a short uncancelable Io.Mutex
section without I/O; all 20,000 stress increments are retained. Atomic admission
and active decrements retain capacity and overflow checks/rollback. The common
SDK decoder accepts active_connections = 2 and rejects 3, without any ABI shape,
backend or async bridge change.

The final workspace reuses startup validation nodes for both peer workspaces
after constructors finish. Tracker catalogues and metadata services borrow
pinned source bytes, not startup nodes. Explicit startup/peers phases guard
internal typed access. Engine.start_seed now enters startup before parsing input;
an initial build caught its old direct nodes-field reference, which was corrected
before final validation. No test expectation was relaxed to conceal that failure.
The full 32 KiB wire extension capacity is preserved per peer. A dense 4095-byte
extension handshake verifies the 2048-node per-peer parser bound.

Four new real-process Zig tests verify simultaneous metadata IDs 7/9 and quotas,
a third peer waiting then reusing a slot, 64 exact pipelined blocks with separate
piece caches, and fatal corruption after another connection succeeds. A separate
deterministic test injects NoSpaceLeft during final cancellation. Actual Bun and
Node SDK runners verify a silent first client while another progresses, private
metadata state, exact aggregate uploads, third-peer backpressure, hostile-peer
isolation, pause with two active clients, and two slots serving four clients.
The old seeding, metadata, multi-file and tracker scenarios remain in the suite.

Debug formatting/build/global tests and all SDK runners pass on the final memory
layout. ReleaseSafe global Zig tests report 399/399, including 151 real-process
integration scenarios. SDK lint and both strict native Bun checker projects pass.
Final ReleaseSafe SDK/audit results are recorded below when the running command
completes. Changed functions and code lines satisfy 70 lines/100 columns.

The Debug audit records peer workspace 1,212,680 bytes, seed service workspace
3,164,040 bytes and Engine 14,772,032 bytes. Shared-phase storage reduces the seed
workspace by 1,114,368 bytes from its prior 4,278,408-byte layout. The larger magnet
workspace still determines Engine reservation, so the Engine structure size is
unchanged. Core worker count 16 and 32-slot 131,072-byte task pool are unchanged.
These are structural measurements, not RSS or comparative CPU/latency/throughput
results. The audit's task counters come from 32 TCP exchanges, not a full seeder
load/allocation trace. Bindings, JS and OS resources retain separate budgets.

See [concurrent seeding](concurrent-seeding.md), updated native/SDK documentation
and BEP matrix. Connection deadlines remain absolute duration limits, not idle
or sliding timeouts. Upload while downloading, partial-source seeding, automatic
download-to-seed, DHT/PEX, full file selection, v2/hybrid, uTP/WebRTC and browser
engine remain incomplete. Tofu and its retained benchmark reference are untouched;
full replacement and comparative benchmarks remain pending. Bun FFI, SDK dispatch,
backend-specific tests and node_async.zig remain with the external SDK author.
No CI or migration documentation was changed. The full goal remains active.

Final ReleaseSafe SDK and audit checks also pass. Both modes run all eight SDK
network combinations, 69 Bun tests and six actual Node tests successfully.
ReleaseSafe reports the same structure sizes and balanced TCP pool counters as
Debug, with zero slots remaining and zero denied. All 399 Zig tests are verified
on the final source; the standard cached Debug run reuses the successful unit
results from test-unit and reruns all 151 integration cases.

## Native read-only iterative DHT discovery

The core now performs KRPC get_peers lookup through an explicit bootstrap, with
flat 64-node/64-peer pools, XOR candidate selection, three simultaneous queries
and a 256-packet/error budget. The socket family is fixed per lookup; IPv4/IPv6,
nodes/nodes6 and mixed compact peer values are decoded in bounded caller buffers.
Every query advertises Draft BEP 43 ro=1 and the desired family. Incoming queries
are ignored; no write/announce requests are sent. Replies must match active
source, transaction, expected 20-byte identity and deadline before affecting state.
Duplicates, self IDs, unsafe endpoints, hostile bodies and late replies are
handled without growing queues. Capacity exhaustion remains explicit and fatal
to that search rather than silently truncating a result.

CLI dht-peers, magnet-dht and magnet-dht-resume are executable, not only codec
entry points. The common SDK DownloadOptions.dht_bootstrap string reaches the
same Engine path through op 11/header 48; without that option legacy header 40 and
all old operations remain unchanged. Native decoding normalizes the extended
request to start and retains the bootstrap by value. The packet/socket lifecycle
ends before metadata/data retrieval; pause/resume creates a fresh lookup. No
public bootstrap host is hardcoded or contacted by default. Both native slots
can independently resolve hash-only magnets and transfer data.

The parser now retains binary info.private and includes it in the unchanged raw
infohash calculation. A DHT-configured execution rejects verified private
metadata before output creation or a data connection. It cannot know that flag
from a bare magnet before metadata; an initial query/metadata connection may
precede discovery of privacy. Full BEP 27 private-tracker provenance/failover policy
is not established. Appended numeric errors expose invalid bootstrap, privacy,
node/peer capacity and receive-budget failures without renumbering old codes.

Initial unit verification caught the old assertion that opcode 11 was unknown;
it now tests unknown opcode 12 and independently validates the extended request.
Review also found that lookup could consume the entire download deadline after
finding peers, leaving no time for metadata/data. Source.next_dht_batch now caps
the whole lookup at operation_time's source deadline, inside the global deadline.
A real SDK regression supplies a peer plus three controlled silent nodes and
proves completion with source_timeout_ms = 100 and timeout_ms = 2000. The SDK encoder
also captures the validated resume flag once: a changing getter cannot turn an
initial false into implicit overwrite permission after validation.

Ten independent Zig process cases verify three active referrals before the first
response, silent/bad-ID/malformed nodes, wrong source/transaction, IPv6, hash-only
metadata plus exact download, sparse/complete resume, private rejection, timeout
and 65-node/65-peer exhaustion. The latter reserve all endpoints and prove zero
requests/connections to them, plus no output on failure. Actual Bun and Node
SDK runners add two-hop discovery, pause/resume, two concurrent slots, typed
NoPeers/private errors and the independent source-budget regression. The raw
hash is still verified for metadata and every data piece before disk writes.

Required formatting, standard build and all 422 Zig tests pass in Debug and
ReleaseSafe, including 161 integration scenarios. Full SDK suites pass in both
modes: 72 Bun tests, six actual Node tests and all eight network combinations.
The fourteen common engine-codec tests include legacy/new request vectors and
hostile getters. Both strict native Bun checker projects and Ultracite pass.
The DHT codec fuzz run reports 20,117 executions; the separately filtered candidate
scheduler fuzz reports 10,004, alongside fixed virtual-clock boundary cases. New
production functions and code lines respect the 70-line/100-column limits. The
new test-dht and test-dht-candidates build targets make these checks reproducible
without running the full process integration suite.

Debug and ReleaseSafe structural audits agree: DHT workspace 114,488 bytes,
magnet workspace 6,760,104 bytes per slot and entire Engine 15,001,088 bytes.
The new workspace/bootstrap configuration adds 229,056 Engine bytes. Requested
core workers 16, stacks 16 × 262,144 bytes and 32 × 4096-byte task pool are unchanged.
One lookup multiplexes its three requests in one event loop; there is no worker
per DHT query. Existing TCP pool audit counters remain balanced 128/128 over 32
exchanges, peak 16 slots, zero retained/denied. This is not a DHT load/allocation
trace, RSS or comparative performance measurement; no speedup is claimed.

See [DHT lookup](dht-lookup.md), the updated API/budget documents and BEP matrix.
BEP 5 is partial; BEP 32/43 retain their official Draft status. There is no K-bucket
maintenance, query server, token persistence, announce_peer, ping/find_node,
seeding registration, public bootstrap automation, BEP 42 secure IDs or peer-wire
PORT discovery. Existing endpoint/tracker sources are still lazy and periodic
tracker replies do not replenish the active peer set. Full private policy,
file selection, upload during download, download-to-seed transition, v2/hybrid,
uTP/WebRTC, browser engine and full Tofu migration remain unfinished.

Bun FFI, backend dispatch and node_async.zig remain owned by the external SDK
author. Their files were not changed; current Bun tests use the shared Node-API
bridge. No Tofu or CI files, retained benchmark references or migration documents
were modified. No full readiness signal or comparative benchmark claim is made.
The full goal remains active.

## Native DHT seed publication and independent ZTS5 diagnostics

The seeder now runs a bounded BEP 5 announce_peer client alongside TCP service
and optional UDP trackers. It uses an explicit literal bootstrap, one stable
UDP socket and one random ID per execution. Each round obtains fresh per-node
tokens, selects the eight closest responding contacts and sends at most three
announcements concurrently. The advertised port is the real bound TCP port,
with no implied_port substitution. Source/transaction/identity/deadline checks
precede ACK counters. Rejected or silent announcements remain independent
DHT diagnostics and do not end TCP serving. Default success renewal is 900 s,
a local policy, with failed-round backoff of 15–3840 s. Shutdown cancels local
I/O; DHT provides no stopped/unregister operation. Draft BEP 43 ro=1 concerns
query service and routing admission; it does not forbid outgoing announce_peer.

Known private metainfo is rejected before any seed listener/query, and source
integrity is checked before publication. The previous magnet limitation remains:
privacy cannot be learned from a bare infohash before fetching metadata. No full
BEP 27 compliance or public-network/third-party interoperability is claimed.
The CLI adds seed-dht without changing existing seed/seed-trackers commands.
SDK seed options add dht_bootstrap and dht_timeout_ms, and all native snapshots
have an immutable independent dht object. Downloads report lookup attempts;
seeds additionally report validated ACKs. Counter observations are independent.

Legacy seed op10/header48 is preserved. DHT seed op12/header56 carries an explicit
bootstrap length and timeout, then torrent/path/listen/bootstrap bytes. Native
normalizes to start_seed. ZTS5/header164 retains all ZTS4 offsets and appends DHT
enabled/lookups/announces/failures/error/phase/text length at 136–160. Transfer,
tracker and DHT error texts follow independently, each bounded to 128 bytes.
SDK decoding preserves legacy ZTS1–4. DhtAnnounceRejected appends numeric code123.
The maximum request grows from 1,052,848 to 1,052,984 bytes; eight bridge inputs
add 1088 bytes, making total request/result payload reservation 18,648,224 bytes.
No backend-specific Bun/Node code or dispatch was changed here.

Independent process fixtures add six scenarios: IPv4 and IPv6 publication,
opaque tokens, true TCP port, two simultaneous clients serving BEP9 and exact
data, false source/transaction/ID ACKs, explicit rejection, and private/corrupt
sources with no publication. All six pass in Debug and ReleaseSafe, IPv6 without
skip. Native binary-contract tests cover every truncated op12 prefix, bootstrap
bounds and separated ZTS5 error payloads/reset. Deterministic scheduling and
fuzzing cover closest-eight admission, three-active cap and expiry; the new
separate test-dht-announcements target reports 10,014 fuzz executions. Periodic
renewal tests change tokens while preserving the UDP socket and test cancellation
during lookup. An initial renewal test raced ACK processing; waiting for the
bounded observed ACK count fixed the fixture without weakening production.

The global Zig graph passes Debug and ReleaseSafe; ReleaseSafe reports 440 tests:
257 root, 1 metadata ABI, 13 engine ABI, 167 process integration and 2 simulation.
Five new SDK codec cases were initially absent from the explicit test-sdk list;
the build now includes dht_codec.test.ts. SDK common suites report 77 passing
Bun tests and six actual Node tests, plus eight network runner combinations.
The strict native checker passes 264 and 67 files and Ultracite passes. A final
combined DHT/tracker fixture exposed a test-only comparison against cleared
bound_address after pause; it now compares retained DHT/tracker ports instead.
Final stable reruns of test-sdk pass in Debug and ReleaseSafe (20/20 build
steps each): 77 Bun tests, six Node tests and eight network combinations,
including simultaneous DHT/tracker publication with four TCP clients. Tracker
started/stopped, exact upload counters, matching TCP ports and absence of a DHT
stopped packet are checked. No production change was needed for that fixture.

Debug/ReleaseSafe structure audits agree: DHT announcer 131,264 bytes and seed
service 3,295,304 bytes; Engine 15,001,216 bytes (+128), because the larger magnet
workspace still dominates the shared slot. The unchanged 16 prewarmed workers,
requested 16 × 262,144-byte stacks and 32 × 4096-byte task pool remain separate
from bindings/JS/kernel resources. The existing TCP-only pool audit balances
128 acquires/releases across 32 exchanges, peak 16, zero retained/denied. This
is not a DHT allocation trace, RSS or comparative performance result.

See [DHT seeding](dht-seeding.md) for exact API, ABI, bounds and limitations.
No query server, K-buckets, routing persistence, automatic bootstrap or BEP42
is delivered. File exclusion, upload during download, download-to-seed, v2/hybrid,
PEX, HTTP(S)/WS(S), uTP/WebRTC, browser engine and full Tofu replacement remain
unfinished. Bun FFI, backend dispatch and node_async.zig remain owned by the
external SDK author. No Tofu or CI edits, readiness signal, publication or
comparative benchmark claim is made. The full goal remains active.

## Incoming PEX discovery during verified public data transfer

The native concurrent downloader now negotiates ut_pex after verified public v1
metadata, decodes bounded BEP 11 IPv4/IPv6 contacts and immediately wakes a free
worker when a new endpoint is admitted. Eight independent CLI process scenarios
prove discovery while the relay stays connected, directional IDs, malformed
flags, missing negotiation, frequency limits, atomic source saturation and
private-torrent transfer/forced-extension behavior. Debug and ReleaseSafe both
execute IPv6 without a skip. Data still requires verified piece hashes and final
file sync. Existing explicit/tracker/DHT bootstrap and metadata acquisition
remain separate; PEX is not advertised before learning the private flag.

The codec borrows its source, validates the whole message, bounds initial
added/dropped totals at 64 each and later totals at 50 each, enforces flags and
rejects duplicate/conflicting contacts. Unknown/reserved flags are preserved
without enabling their transports. The flat candidate pool has 128 stable
indices, at most 64 PEX candidates and 16 introduced by one source. No index is
recycled during the swarm attempt. Queued drops belong to their introducing
source; active and initially supplied endpoints cannot be revoked by another
peer. Alternative ports on a recorded PEX IP do not add more slots. One accepted
message per minute is enforced per connection, including empty updates.

New candidates wake the existing two-worker manager through one coalesced
notification, without creating another task. A three-element completion queue
reserves room for that notice and both worker results during cancellation.
A deterministic test fills all three entries before draining them. Piece leases,
local fatal-error capture during final join and flush ordering remain intact.
Oversized/invalid peer payloads and source quotas are isolated as peer failures;
global candidate exhaustion remains an explicit fatal TooManyPexPeers.

A read-only review found that valid compact contacts from public peers could
otherwise target loopback/LAN endpoints. The implemented contextual policy now
rejects newly introduced local IPv4/IPv6 destinations from nonlocal sources,
including cross-family cases, and rolls back the whole update. Local sources
retain LAN discovery and preexisting trusted endpoints remain unchanged.
Tests cover private/shared/link-local/site-local/ULA/loopback ranges and adjacent
prefixes, including exact IPv6 loopback classification. No source code was copied
from libtorrent; its official PEX implementation was consulted as a security
reference. This policy is not a complete network sandbox or BEP 40 implementation.

SDK Bun/Node fixtures exercise metadata-to-PEX-to-download, exact final bytes,
typed PexInvalidMessage with no target connection, private transfer, and two
simultaneous PEX downloads followed by pause with four sockets closed. Legacy
fixtures had used the classic extension bit as a metadata-phase classifier;
they now inspect our ut_metadata=0 data handshake, preserving the original
metadata gating, identity, streaming and tracker assertions. Backend/dispatch,
index.test.ts, engine.test.ts and node_async.zig remain untouched. Error codes
124–130 append PEX diagnostics; request formats, result layouts and buffer
capacities are unchanged. No new public SDK option is needed.

The required format/build/test graph passes in Debug and ReleaseSafe. Each mode
reports 468 tests: 277 root, 1 metadata ABI, 13 engine ABI, 175 real-process
integration and 2 deterministic simulation. Codec fuzz reports 10,121 runs;
initial candidate fuzz reports 10,050 and the post-security-filter rerun 10,008.
Separate test-pex-codec and test-pex-candidates targets reproduce the campaigns.
The native Bun checker passes 266 and 67 files; Ultracite checks 54 files. Full
SDK Debug passes 77 Bun tests, six actual Node tests and all eight network runner
combinations. The final stable ReleaseSafe SDK run also passes 20/20 build steps,
77 Bun tests, six Node tests and all eight network runner combinations.

Debug and ReleaseSafe structure audits match byte for byte: candidate pool 5124,
per-peer extension parser 98,304, per-peer workspace 1,192,280, swarm 2,399,440,
magnet 6,961,840 and entire Engine 15,404,672 bytes. This increases Engine reservation
by 403,456 bytes; workers/stacks/task pool and ABI/bridge payload budgets do not
increase. The audit formatter was split into bounded calls because Zig's writer
accepts at most 32 format arguments. Existing TCP-only pool audit remains balanced
128/128 across 32 exchanges, peak 16 and zero retained/denied. These are fixed
structure/pool observations, not RSS, a PEX allocation trace or comparative
performance results.

See [incoming peer exchange](peer-exchange.md), the updated BEP/feature matrix
and current memory tables. BEP11 remains partial: no outgoing PEX updates, seeder
exchange, metadata-phase PEX, persistent database, subnet selection/BEP40 or
transport support inferred from flags. Full private policy, file exclusion,
upload during download/download-to-seed, v2/hybrid, HTTP(S)/WS(S), uTP/WebRTC,
browser engine and full Tofu replacement remain unfinished. No Tofu/CI edits,
readiness signal, dependency addition, publication or speedup claim was made.
The full goal remains active.

## Outgoing PEX from established public download connections

Public native data transfers now publish live outbound BitTorrent endpoints to
negotiated PEX recipients. Two copied registry slots are marked only after the
classic handshake validates the expected infohash and are cleared after socket
close. Queued, refused, stalled-handshake and wrong-infohash contacts never reach
the publication set. A recipient never receives its own canonical endpoint.
Flags advertise only 0x10 (outgoing/reachable); no seed/uTP/encryption/holepunch
claim is inferred. Known private torrents do not enter this registry.

The new pure src/peer/pex_publish.zig state machine owns a copied last-advertised
set and timer per connection. It calculates endpoint additions/drops, elides
transient reconnects/reordered slots and produces no unchanged packet. The first
useful delta may be immediate; subsequent messages wait at least 60,000 ms after
successful write completion. Drops work without new additions. Updates use the
remote peer's current ut_pex ID and disabling/remapping does not reset the timer.
Prepared bytes borrow caller output; Prepared.sent returns a new state only after
successful I/O, preserving retries when encoding or network writes fail.

The codec now includes bounded canonical IPv4/IPv6 serialization, preserving
opaque flags, validating all endpoints and checking duplicate/conflicting lists
before writing. No allocator or new transport task is involved. Outgoing work
uses the existing worker loop and connection/global deadlines. A compile-time
invariant ties publication slots to the two data workers.

Review found two concrete issues and both were corrected before final checks.
First, committing preparation time before a slow network write could permit a
burst shortly after completion. The publisher now stamps write completion;
a virtual 15-second write tests that its next message waits until 75 seconds.
Second, an otherwise usable mapped/unspecified transport endpoint could fail PEX
encoding and unnecessarily abort the download. Publication now canonicalizes
IPv4-mapped IPv6 to IPv4 and omits other nonencodable endpoints without failing
their data connection. The local/public filter runs after normalization; duplicate
canonical recipient endpoints are excluded. Registry tests cover mapped LAN
privacy, mapped self-exclusion and invalid-endpoint omission. No other concrete
finding remained in the targeted review.

Six new independent process cases exercise IPv4/IPv6, remote IDs 9/17, true TCP
listening endpoints and exact complementary-piece completion, plus bad/stalled
handshake exclusion, disabled PEX and private transfers. Both modes run IPv6
without a skip. The Bun/Node SDK fixture keeps its provider connected and retains
its data response until the relay receives the outgoing PEX on ID 9, with exact
port/flag. Both simultaneous pause cases wait for this announcement before
verifying closure. Existing malformed/private scenarios remain active.

The publisher has virtual-clock minute boundaries, replacements, drop-only
updates, output exhaustion, clock errors and send-failure/noncommit cases.
Encoder fuzz reports 10,086 executions; final publisher fuzz reports 10,063 with
write delays and uncommitted sends. Dedicated test-pex-encode and test-pex-publish
build targets expose those campaigns; new modules remain reached by the global
root tests. Formatting and the 70-line/100-column limits pass.

The full Debug graph passes 488 tests: 291 root, 1 metadata ABI, 13 engine ABI,
181 independent process integration and 2 deterministic simulation. Full SDK
Debug and ReleaseSafe pass 20/20 steps each, 77 Bun tests, six actual Node tests and
all eight network runner combinations. The native Bun checker passes 266 and 67
files, and Ultracite checks 54 files. The final whole ReleaseSafe Zig graph also passes 488/488 tests, with the same
291 root, 1 metadata ABI, 13 engine ABI, 181 process and 2 simulation split.

Debug/ReleaseSafe audit JSON agrees byte for byte: Engine 15,404,672, magnet 6,961,840,
swarm 2,399,440 and per-peer workspace 1,192,280 bytes remain unchanged. New copied
publication state is 96 bytes per active worker and the shared live snapshot 80
bytes, plus 256 bytes of temporary output per publish call, within existing
preallocated stacks. Core workers 16, requested stacks 16 × 262,144 and task pool
32 × 4096 remain unchanged. The TCP-only audit balances 128 acquires/releases over 32
exchanges, peak 16, zero retained/denied. No PEX heap trace, RSS, throughput, CPU
or latency improvement is inferred from these structural measurements.

The native execution limit remains 60 seconds, so periodic minute-boundary drops
are tested under virtual time; no multi-minute public-swarm result is claimed.
Seeder PEX, metadata-phase PEX, recent-disconnected exemption, persistent peer
history/BEP 40 and full BEP 11 compliance remain absent. Upload during download,
file exclusion, v2/hybrid, browser engine/WebRTC and full Tofu replacement remain
open. SDK methods, ZTE1/ZTS5 layouts, capacities and error-code assignments are
unchanged. Bun FFI/dispatch/backend tests/node_async.zig, Tofu and CI were not
modified. No dependency, publication, readiness signal or speedup claim was added.
See [peer exchange](peer-exchange.md) and the updated BEP matrix/source layout.
The full project goal remains active.

## Verified upload on active download connections

The shared native v1 swarm now serves verified blocks while downloading other
pieces on its existing two outgoing data connections. Interested peers are
unchoked within that fixed connection bound; not-interested peers are choked.
Every worker learns newly committed pieces through HAVE, at most eight messages
per loop. Resumed SHA-1-revalidated pieces are available immediately. Unverified
or partially assembled pieces never enter upload responses. Download completion
still closes/joins peers and flushes storage; this is not persistent seeding or
an additional incoming listener.

The new session/upload.zig module uses one shared fixed 1 MiB piece cache. A
separate mutex covers cache loading/hash verification and block copy, leaving
the scheduler lock free during disk I/O and both locks free during socket writes.
Each worker owns a 16 KiB upload block and a 16,397-byte outgoing frame, distinct
from its current download assembler. A cache miss invalidates metadata before
reading/verifying the whole piece. Cache hits retain already verified original
bytes even if a file is subsequently modified externally; no altered bytes are
served. Another miss detects corruption as fatal UploadIntegrityMismatch.
Unavailable-piece requests are isolated UploadPieceUnavailable errors. Local
short reads, integrity/resource errors and cancellation retain their existing
fatal/cleanup distinctions; cancel cannot retract a completed synchronous reply.

Download snapshots now expose successful uploaded payload bytes, handshaken active
data peers and retryable peer failures in the existing ZTS5 fields. Listener and
bound address remain absent and accepted connections remain zero in download
mode. The monitor adds an outgoing connected path without inflating listener
accept counts. Pause joins workers and retains counters; resume resets them.
UDP download tracker lifecycle reads the same atomic uploaded counter, including
periodic/completed/stopped options; a contract test retains an exact count above
2^53. No SDK method, request/result layout, queue capacity or backend was changed.
Error codes 131/132 append the two upload errors without renumbering existing ones.

Six independent process cases pass Debug/ReleaseSafe, including real IPv6:
upload before full download, resume before any new piece, HAVE and block transfer
across peers, unavailable piece without response, and post-HAVE disk corruption
without invalid data or complete. Bun and Node fixtures add successful/private
uploads, typed missing/integrity failures, two peers aggregating 32 KiB with active 2,
and two simultaneous slots followed by pause/socket closure. The common codec
checks bigint counters, immutable snapshots and download-specific listener bounds.
Cache tests cover output ownership across eviction, missing/cache-hit guards,
truncation, hostile requests, cancellation/resources and cross-file/empty-file
mapping. The bounded test-download-upload fuzz target reports 10,008 executions.
A read-only integration review found no concrete remaining defect in the lock,
bitmap, cache, monitor and final-failure ordering paths.

The first full Debug and ReleaseSafe runs each passed 500/501: one older stalled-
peer fixture rejected every byte before EOF and therefore rejected the new valid
HAVE for a sibling's verified piece. Its bounded frame reader now permits exactly
one HAVE1 and then EOF, still rejecting other/duplicate frames and preserving
all original timeout, connected-peer and exact-transfer assertions. The targeted
stalled-lease test passes. Final whole test graphs pass in both modes: root 298,
metadata ABI 1, engine ABI 13, process integration 187 and simulation 2, total 501.
The final graphs reuse unchanged successful unit/simulation cache entries while
rerunning all 187 process scenarios. The SDK Debug graph passes 20/20 steps with
78 Bun tests, 6 Node tests and 8 network runner combinations. Final ReleaseSafe SDK also passes 20/20 build steps, 78 Bun tests, 6 Node tests
and all 8 network runner combinations. Checker 267+67 and
Ultracite 55 files pass; new production functions preserve 70/100 and no comments.

Debug and ReleaseSafe structural audits match: Engine 17,600,192 bytes,
magnet 8,059,600, swarm 3,497,200 and per-peer 1,216,864. The shared upload cache is
1,048,592 bytes including metadata; the per-worker upload block is 16,384. Engine
reservation increases by 2,195,520 bytes, or 1,097,760 per swarm, explicitly reported
as memory-capacity growth. Core workers 16, requested stacks 16 × 262,144, task pool
32 × 4096 and ABI/bridge payload budgets are unchanged. Existing TCP-only audit
balances 128 acquires/releases over 32 exchanges, peak 16 and zero retained/denied.
This is not a download/upload allocation trace, RSS or performance comparison;
no throughput/CPU/latency improvement is claimed.

See [upload while downloading](download-upload.md), updated BEP/feature matrix,
API/counter descriptions and current memory tables. Inbound download peer service,
persistent download-to-seed, adaptive/reciprocal choking, fast extensions,
rarest-first/endgame, file selection, v2/hybrid, uTP/WebRTC/browser networking and
full Tofu replacement remain open. Bun FFI/dispatch/backend-specific tests and
node_async.zig remain owned by the external SDK author. Tofu, CI, retained
benchmark references, dependencies and publication were not modified. No readiness
signal is made; the full project goal remains active.


## Observed rarest-first with bounded availability

Native swarm selection now uses a copied two-peer availability inventory with
65,536 counters, generation and constant-time uniformity summaries. Streaming
priority remains sequential before background rarest-first; unfinished leases
remain exclusive. HAVE, bitfield and peer removal update counts under the same
mutex as selection. The optimized observed path invalidates its minimum proof
on generation changes and unfinished lease release. Arbitrary raw vectors keep
the strict validating API. Model and fuzz tests check equivalence and rollback.

Four independent CLI cases cover IPv4/IPv6 order, HAVE changes and hostile padding.
Shared Bun/Node network fixtures cover streaming priority and verified resume.
Final retained Debug and ReleaseSafe logs each report 525 Zig tests: 318 root,
1 metadata ABI, 13 engine ABI, 191 process integration and 2 simulation. SDK
graphs pass 20/20 steps in both modes, with 78 Bun tests, 6 Node tests and eight
network runner combinations. Type checking covers 268+67 files; lint covers 56.
Inventory fuzz reports 11,931 executions, observed selection 10,250 and strict
selection 10,202. These are the retained milestone results, not later runs.

The first strict rarest implementation caused a severe selection-cost regression.
The benchmark retains its source, hashes and results; the observed path removes
repeated scans for uniform inventories and caches proven minima for static mixed
inventories. The current three-way benchmark preserves identical observed/strict
ordering checksums. It measures selection and commit only, excluding networking,
I/O, mutexes and inventory updates. No transfer throughput or process CPU gain is
claimed. See bench/rarest/README.md and docs/rarest-first.md for limitations.

Engine reservation rises by 163,904 bytes to 17,764,096. Each inventory uses
81,952 bytes; Scheduler is 72 bytes on the transfer stack. Runtime, stacks,
ABI and bridge payload budgets remain unchanged. Structural audit outputs match
between Debug and ReleaseSafe; they do not measure RSS or all allocations.

Endgame, excluded files, v2/hybrids, full DHT routing, WebRTC/browser transfer and
Tofu replacement remain open. External Bun FFI/dispatch/backend tests and
node_async.zig ownership is preserved. No Tofu or CI files were changed by this
milestone, and no SDK replacement readiness signal is made.


## Incoming lt_donthave in the public swarm downloader

Public concurrent native downloads now advertise BEP 54 receiver ID 3 alongside
PEX ID 2 and disabled metadata ID 0. The official proposal remains Draft. Remote
receive mappings are independent of our ID: a sender need not advertise its own
DontHave support. Exact four-byte indices are checked before any availability
mutation; malformed length/index is isolated as a retryable peer failure.

The inventory clears the sender's bit, updates rarity/generation/owned/shared
summaries transactionally and releases an affected unfinished lease under the
scheduler mutex. Peer state silently cancels only matching pending requests
because Fast Extension is not negotiated. The worker drops the partial assembler;
late blocks without a pending request are ignored. Other work and choke/interest
state remain intact. Duplicate withdrawals are idempotent and HAVE restores
availability. Local verified pieces, counters and flush ordering are unchanged.

Five new unit cases cover negotiation/encoding, targeted cancellation and
transactional inventory changes. Inventory fuzz now includes withdrawal, and the
negotiation fuzzer now checks actual generated three-extension handshakes rather
than a stale randomly sized prefix. Bounded fuzz reports 11,350 inventory runs
and 10,146 negotiation runs without failure. Seven independent Zig process cases
pass in both Debug and ReleaseSafe, including real IPv6, no remote mapping,
remapped remote IDs, active withdrawal with a late block and sibling retry,
short/long payloads and an invalid index. A shared SDK network case confirms
withdrawal before unchoking and exact order [0, 2, 3, 1] under actual Bun and Node.

A read-only review found no concrete defect in inventory/lease ordering or late
block handling. Whole Debug tests pass 537/537: root 323, metadata ABI 1, engine
ABI 13, real integration 198 and simulation 2. Targeted format/function checks
pass 70/100, and full SDK lint passes 56 files with type checking 268+67.

The structural I/O audit matches the retained JSON byte-for-byte: Engine
17,764,096 bytes, availability 81,952 per swarm, scheduler 72. No buffer, queue,
worker, ABI or bridge budget changed. This is not an RSS/allocation trace or a
network performance claim. See docs/dont-have.md and the updated BEP 54 row.

Only the public concurrent data downloader advertises this receiver. Emission,
Fast handling, private/direct/metadata/seeder advertisement and browser transfer
remain absent. File exclusion, endgame, v2/hybrids and the remaining full-engine
requirements still prevent Tofu replacement readiness. Bun FFI, dispatch, backend
tests, node_async.zig, Tofu and CI ownership remain untouched by this milestone.

Final ReleaseSafe verification also passes 537/537 with the same distribution.
Build and format checks pass. The full ReleaseSafe SDK graph passes 20/20 steps,
78 Bun tests, 6 Node tests and all eight network runner combinations, including
the added withdrawal case. The Debug SDK graph passed before the extra shared
fixture case; that final case was then run directly in both Bun and Node against
the Debug addon. No binding or backend-specific test file was edited.


## Initial select-only files with verified boundary storage

Native v1 magnets now parse BEP 53 so indices/inclusive ranges and union repeated
so parameters. Indices, syntax, fixed 64-file capacity and verified metadata are
validated before output creation. A caller-owned 8192-byte piece mask contains
all pieces overlapping selected nonempty files. Sequential/strict/observed
scheduling filter this mask, retain exclusive leases and compare selected target
count to selected verified count; excluded bits are never fabricated.

Selected storage opens only selected paths. Excluded crossing-piece fragments
are held at absolute positions in .zigtorrent.parts, with a 32-byte ZTP1/infohash/
total-length header, confined paths, exclusive lock and writable-hardlink guards.
Header/length identity is checked on resume before selected children are opened.
Full selection keeps the legacy layout; empty selected files require no data
connection. Selected files and sidecar sync before success, once per owned handle,
including error/cancellation propagation. Missing/corrupt boundary bytes rehash
and refetch safely. Existing excluded paths remain untouched.

Live file reads and priorities now reject exclusions with appended numeric
FileNotSelected=133, propagated by the generated shared SDK error catalogue.
The native command/result layout and external Bun/Node bindings/dispatch were not
edited. CLI magnet/magnet-resume and existing SDK start magnet field activate
the feature. The shared Bun/Node multi-file runner verifies actual selection,
pause/restart, partial completion counters, selected read ownership, excluded-file
errors, preserved excluded bytes, complete selected resume without data requests,
and sidecar corruption repair.

Thirteen independent process scenarios pass targeted Debug/ReleaseSafe: aligned
and crossing layouts, empty/full selection, resume, corrupt selected/sidecar,
excluded existing paths, syntax/bounds/collision rejection, tracker partial state
without completed, and forced kill/reap followed by only the missing-piece request.
Storage targeted tests pass 19/19, including sidecar flush failure/cancellation.
Selection/scheduler targeted graphs pass 17/17 in both modes. Retained fuzz reports
10,138 selected-scheduler runs, 20,154 cumulative overlap-model runs, and a separate
10,058 hostile-URI campaign. Separate URI target prevents the build runner's
one-fuzzer-per-artifact selection from silently omitting that campaign.

Read-only reviews found no concrete defect in selection/lease/verification or
storage integration. Whole Debug graph reports 572/572 tests and 17/17 steps,
with 345 root, 1 ABI, 13 ABI, 211 process and 2 simulation executions; one unchanged
unit run reuses the prior successful cache entry. Full ReleaseSafe SDK graph
passes 20/20 steps, 78 Bun tests, 6 Node tests and eight network runner combinations
including selected multi-file cases. Debug SDK graph passed before the final
shared selected-case addition; the latter passed directly under Bun and Node
against the Debug addon. Type checking 268+67 and lint 56 pass.

Both structural audits match exactly: Engine 17,781,568 bytes (+17,472), swarm
3,587,872, magnet 8,150,272, storage table 2088, Live 8352 and Scheduler 88 stack
bytes. ABI/JS bridge, network buffers, workers, request and connection limits
are unchanged. The prior rarest microbenchmark remains attributed to its pinned
pre-selection scheduler; no performance claim is made for the new mask branch.
An older agent compile reported ENOSPC; current inspections found available disk
space and subsequent targeted/build/SDK checks did not reproduce that failure.

Selection is initial-only, with no dynamic merge of already-added torrents,
selected progress fields or partial-layout persistent seeding. Resume verifies
only wanted data, so tracker left remains conservative for unverified other data.
Full BEP 53, Tofu replacement, v2/hybrids, endgame and browser/WebRTC remain open.
No Tofu/CI, backend-owned source/tests, dependencies, commits or publication were
modified by this milestone. See docs/file-selection.md and updated matrix.

Final ReleaseSafe whole graph passes 573/573 tests and 17/17 steps: root 345,
two one-test unit targets, native ABI 13, real integration 211 and simulation 2.
Debug executes 572 and reuses the unchanged one-test target successfully from
cache. Both complete graphs, builds, format, type checking and lint are green;
all milestone-owned shell jobs have terminated. Full project goal remains active.


## Native bounded HTTP tracker discovery and lifecycle

Native v1 magnet downloads now admit plaintext HTTP trackers in their existing
16-entry discovery catalogue, alongside UDP. Literal IPv4/IPv6 and bounded DNS
resolution feed a new fixed-buffer TCP client. Origin-form GET preserves Host,
path and nonreserved authentication query parameters, percent-encodes exact
infohash/peer-ID bytes and prints full-width counters. Existing reserved protocol
query names are rejected after one percent decode before connection, avoiding
ambiguous duplicate parameters. HTTPS is explicitly unsupported, without downgrade.

The iterative framing decoder handles Content-Length, chunked and EOF-delimited
HTTP/1.0/1.1 status200 bodies. It rejects ambiguous TE/CL and duplicate CL, invalid
fields/extensions, unsupported content encoding, truncation and oversized output.
Bounds are URL2048, target1024, request8192, input4096, headers8192/128fields,
chunkline1024, trailers8192, decodedbody65536, totalwire1048576, nodes2048 and
peers128. The normalized Bencode decoder supports compact IPv4/peers6 and
dictionary literal peers with borrowed failure reasons. Hostile body/schema/
capacity failures map to retryable HTTP errors, not local allocator failures.

Download lifecycle records share admission/scheduling/backoff and diagnostics
across UDP/HTTP. HTTP retains resolved endpoint/URL/identity/key/advertisedport
and opens one closed TCP connection per announce. An ambiguous started attempt
remains eligible for best-effort stopped, including lost responses/partial writes;
registration is not falsely claimed. Completion still requires actual full
verified torrent bytes and flush plus newly written data. Partial selections keep
nonzero trackerleft and omit completed. Seed tier scheduling now also announces
HTTP started/periodic/stopped using actual listen port and uploaded payload count.
Existing aggregate1000ms cleanup and pinned-address policy are preserved.

Ten independent process fixtures pass targeted Debug/ReleaseSafe, including real
IPv6, byte-fragmented chunking, close framing, status/truncatedCL/TE+CL fallback,
partial selection, lost started and a real periodic seed announce. Unit coverage
checks u64 values beyond2^53, URL injection/reserved keys, truncation prefixes,
all framing budgets and HTTP record lifetimes. Lifecycle/seeding targeted tests
pass16/16 bothmodes; client-related targets pass27/27 with imported tests. Final
URL/framing/response fuzz campaigns report10102/13842/10124 runs without failure.

The shared SDK network fixture uses an HTTP tracker with a native seed on the
other Engine slot, then metadata/data transfer and exact started/completed/stopped
counters. Its final extension also announces HTTP from the seed itself and checks
started/stopped, zero left/downloaded and exact40001 uploadedbytes. Both actual
Bun and Node runners pass that extended fixture. Error codes134–140 append seven
HTTP failures without renumbering earlier codes; only the shared generated TS
error catalogue changes, not backend-owned adapters or their tests.

Whole Debug and ReleaseSafe graphs after the reserved-query fix each report
606/606 executions,17/17 steps: root368, oneunit1, ABI14, integration221 and
simulation2, plus an unchanged one-test cached unit target. All builds and
format/function70/100 checks pass. The independent text checker initially counted
JSON string braces as function braces in the audit; the indentation-aware check
correctly confirms the function limits. SDK graphs pass20/20,78Bun,6Node and eight
network runner combinations; final seed-announce fixture additionally passed
directly in bothruntimes. Checker269+67 and lint57 pass.

Debug/ReleaseSafe structure audits match byte-for-byte: Engine18537280
(+755712), magnet8528128, seedservice3484696, seedtracker205608, downloadtracker
199616, eachHTTPscratch187968. Separate discovery/lifecycle scratch is explicit.
Workers/pools, stacks, data-peer buffers, ABI outputs/requests and JS bridge
queues are unchanged. The TCP-only pool audit still balances128acquires/releases,
peak16 and zeroheld/denied; it is not an HTTP allocation trace or RSS benchmark.
No throughput/CPU/latency gain is claimed. See docs/http-trackers.md and matrix.

TLS/HTTPS, redirects, proxies, compression, tracker-ID persistence, interim
responses, scrape, periodic DNS refresh and download announce-list tiers remain
open. Browser WebRTC/HTTP, full DHT routing, v2/hybrids, endgame, dynamic file
selection and full Tofu replacement remain open. Tofu, CI, external Bun FFI/
dispatch/backendtests/node_async ownership, dependencies and publication remain
untouched. Full project goal remains active.

Final Debug SDK graph after the seed HTTP fixture extension also passes20/20
steps with78Bun/6Node and all8network runner combinations. Full lint57 passes.
The official current BEP7 text was rechecked: historical ipv4/ipv6 override
parameters are discouraged and intentionally not sent; full interface/source
binding and multihomed announcements remain unsupported. All milestone jobs are
terminal and no project completion/readiness claim is made.


## Restricted certificate-chain validation before HTTPS (2026-10-31)

The installed Zig0.17 TLS/Certificate sources were inspected before enabling
HTTPS. The standard verifier checks signature, issuer and date, while the read
TLS chain path lacks the intermediate CA/path-length policy now implemented here.
The standard DER reader assumes validated offsets. A generated real-signature
unit case proves that signature/date checks alone pass a forged path using a
non-CA issuer; our policy rejects it. This is local source/test evidence, not a
claim of a reproduced network TLS vulnerability. Installed source hashes and
MIT license provenance are in docs/certificate-validation.md; no TLS source was
copied, patched or imported as an external dependency.

Independent crypto/der.zig and certificate.zig validate bounded, canonical definite
DER and a restricted v3 Ed25519 profile. Certificate schemas, algorithms, names,
dates, BC/KU/EKU/SAN and extension quotas are checked before standard Ed25519
primitives are used. Critical unknown extensions and unsupported policy/name
constraints fail closed. Root crypto/chain.zig verifies real strict signatures,
canonical prime-subgroup keys, actual authorization of every CA, purpose, time,
path length, explicit anchor trust and ordered/unique certificate paths. Leaf
KU cannot combine server signing with keyCertSign. Server identity matches only
DNS/IP SAN, no CN fallback or Unicode conversion, with complete SAN validation
including entries after a successful candidate.

The new offline verify-chain CLI takes a hostname, explicit Unix time, DER root,
leaf and ordered intermediate files. It is a working caller of the shared verifier,
not a transport stub. Thirteen independent CLI cases pass Debug/ReleaseSafe, with
valid/direct paths, hostname/date/CA/pathlen/purpose/signature/trust failures,
critical extension, truncated input,16385-byte rejection and missing SAN. Signed
fixtures are generated deterministically entirely in Zig, without OpenSSL or a
new build/test dependency. CLI/stdout contracts for existing commands are retained.

Targeted chain tests pass12/12; DER/parser standalone13/13 and identity9/9 pass
in Debug/ReleaseSafe. Final hostile fuzz reports DER10168, certificate10433,
identity10311 and chain10022. During coordination a parser KU/CA cross-field
change was briefly written and then removed: parser stays extraction/profile,
while Chain enforces CA authorization and leaf signing purpose. A transient
usize/u32 test-span compile error was fixed before final verification.

Whole Debug and ReleaseSafe graphs each pass647/647 executions and17/17 steps:
root396, oneunit1, nativeABI14, process234 and simulation2, with an unchanged
one-test unit target cached. SDK Debug graph passes20/20,78Bun tests,6Node tests
and eight network runner combinations. Builds, global fmt and new-function70/100
checks pass. The core/binding memory budgets match the previous HTTP milestone;
new Chain Workspace is1664bytes on recordedmacOSaarch64, borrowing chain/root byte
pools. CLI raw inputs reserve9×16385 bytes before spans/workspace. Debug/ReleaseSafe
audits match and retain balanced128TCP task acquisitions/releases. These are
structure sizes, not certificate/TLS allocation traces or performance gains.

HTTPS remains rejected. There is no ClientHello/record encryption, peer
CertificateVerify/Finished or TLS closure in this milestone. RSA/ECDSA, general
root bundles, revocation/OCSP, full name/policy constraints and alternate path
search remain absent. The next dependency is a handshake/record state machine
that invokes this policy with trusted current time; the goal remains the full
BitTorrent/SDK/browser/Tofu outcome. No Tofu, CI, external Bun/Node backend-owned
files, dependencies, commits or publication changed. No readiness signal is made.


## Restricted TLS1.3 native connection and independent HTTPS probe

Work interrupted by a T3 server restart was resumed from authoritative files.
The cancelled crypto/handshake/interop tasks were explicitly resumed and their
new results collected; old missing handles were not treated as live jobs.

New tls/crypto.zig, record.zig and handshake.zig implement the restricted TLS1.3
key schedule, AES128GCM records and bounded message codec. RFC8448 intermediate
secrets, key/IV, Finished HMAC and ciphertext vectors match exactly. The profile
offers1301/X25519/Ed25519 and optional http/1.1 ALPN, omits IP SNI, rejects HRR,
downgrades and unsupported negotiation. Certificate-entry extensions not offered
by the client are refused. Handshake assembly is fixed132096 bytes and8certs.

The native Connection now performs real TCP handshake/transcript processing,
checks the restricted chain against a real wall clock and explicit roots,
verifies CertificateVerify and Finished before sending application data, and
changes to application traffic epochs correctly. Per-key AES usage is capped
conservatively at2^24 records; receive traffic is capped8192 records/4MiB.
Authenticated close_notify is required for clean EOF. Tickets are validated and
discarded; KeyUpdates are bounded, with receive-epoch/exhaustion unit coverage.
Requested KeyUpdate-response interoperability still needs an independent case.

CLI tls-get URL root.der timeout returns only a complete authenticated HTTP body.
Buffers are preallocated before DNS/network; no allocator is passed to the
Connection. It handles fixed, chunked and EOF-delimited HTTP through the existing
bounded HTTP decoder, with best-effort authenticated shutdown. Engine/SDK tracker
paths are deliberately not yet connected to this transport.

The independent Node standard TLS server validates our client with thirteen
actual-process scenarios: normal/fragmented/chunked/EOF responses, invalid
hostname/trust/expiry/nonCA, raw close/plaintext, TLS1.2/cipher mismatch and
truncation without close_notify. Debug/ReleaseSafe14/14 targeted pass including
the harness root. The initial real network campaign aborted because the new
net_write used an empty data vector; it was corrected to a nonempty vector and
all signals remain test failures. Additional compile API mismatches in timestamp
and signature-slice types were fixed before successful validation.

Crypto/record targeted graphs pass20/20 both modes, handshake9/9; record fuzz
10060 and handshake fuzz10043 execute without failure. Final whole Debug and
ReleaseSafe graphs each pass682/682 executions and17/17 steps: root418, unit1,
ABI14, integration247 and simulation2, plus one unchanged cached unit target.
Builds, fmt and function70/100 checks pass. The first SDK graph had a five-second
owner-close timeout followed by EngineAlreadyOpen failures; the isolated rerun
passes20/20 steps,78Bun/6Node and all8network runner combinations. The cause of
that transient SDK failure is not established and no backend-owned code/tests
were changed. Type checking270+67 and lint58 pass.

Debug/ReleaseSafe structural audits match: offline TLS Workspace315880 bytes,
Connection704; existing chain Workspace1664 is included. Record seal/open use
fixed stack scratch16385/16624 bytes. Engine18537280 and ABI/JS bridge/pool/worker
budgets remain unchanged because this probe is not embedded in native transfers.
No allocation trace, TLS throughput/CPU/latency gain or browser memory guarantee
is claimed. See docs/tls-client.md for profile and exact remaining limits.

Remaining: tracker/Engine/SDK TLS trust configuration and integration, system
trust stores, RSA/ECDSA chains, revocation/policy/name constraints, general TLS
features and security audit. HTTPS tracker admission remains unsupported, not
silently downgraded. Full BitTorrent/v2/WebRTC/Tofu goal remains active; Tofu, CI,
external bindings/dispatch/backendtests, dependencies and publication untouched.

## Explicit-trust HTTPS tracker and CLI milestone, 31 October 2026

The native tracker transport now accepts HTTPS with one explicit DER root, copied
into a fixed 16384-byte buffer owned by each transfer. Download and seed options
in the shared TypeScript API expose tls_root_der. Extended ABI operations13/14
normalize into existing start/seed operations; old payloads remain unchanged and
the external Bun dispatch/FFI and Node async bridge files were not edited.
TLS/certificate failures receive stable appended numeric codes. No HTTP request
is sent before chain/hostname/CertificateVerify/Finished authentication succeeds.

Discovery, periodic download/seed announcements, completed-after-flush and stopped
all retain the same trust. TLS failure permits another explicitly configured
tracker without automatic HTTP downgrade. CLI magnet-tls, magnet-tls-resume and
seed-tls load bounded DER before networking and preserve legacy command contracts.
The standalone tls-get now shares the scheme-aware URL parser.

Actual SDK Node and Bun network runners transfer40001 bytes via an independently
implemented HTTPS tracker and the native seeder, verify metadata/content/counters,
and mutate the original JS root after start to prove the native copy lifetime.
Wrong root/hostname/absent trust cause no HTTP request or output file. A separate
fallback case reaches a second valid HTTPS tracker after the first fails identity
validation. The second fixture's explicit tracker failure is retained. Five new
Zig integration cases exercise CLI trust errors, real download, verified resume
and seed upload accounting. An already verified resume emits no false completed.

Verification at this checkpoint: SDK graph20/20 passed,82Bun/6Node tests and all
8network runner combinations; subsequent fallback runners also passNode/Bun.
Type checks274+67 and lint62 pass. Debug full graph17/17 passed with252integration
cases. The first ReleaseSafe graph had one DHT two-client seed scenario failure
without diagnostic output (696/697pass). Isolated ReleaseSafe integration rerun
passes252/252; cause is unproven and no claim of fixing that transient is made.
Further DHT/endgame work is running after this checkpoint, so its final graph
must be recorded separately rather than inferred from these results.

Structural macOS/aarch64 audit: Engine19833600, HTTPworkspace503848,
magnet9159888, downloadtracker515496, seedtracker521488, seedservice3800576 bytes.
TLSWorkspace315880 and Connection704; per-transfer root16384. ABI input bound
1069376, result1278044; bridge8slots reserve18779360 input/output bytes, excluding
metadata/runtime. Pool131072 and16requested256KiBworkerstacks remain unchanged.
The TCP-only audit still observes128acquire/release,peak16,zeroheld/denied; it is
not a TLS allocation trace or RSS/performance result. No speedup is claimed.

HTTPS remains restricted to TLS1.3/AES128GCM/X25519/Ed25519-v3 chains. General
public Web PKI, OS trust stores, RSA/ECDSA, revocation and browser HTTP are not
implemented. Full v2/hybrid, WebRTC/WASM engine and Tofu readiness remain absent.
See docs/tls-client.md and the updated BEP matrix for the current capability gate.

## BEP42 receive/storage enforcement, 31 October 2026

The pure bounded identity module now generates/checks the21-bit CRC32C prefix,
retains caller entropy and ignores ports. Its five official IPv4 vectors,
independent IPv6 CRC reference, mutations, exemption boundaries and deterministic
10000-input corpus pass. It is reachable from root and test-dht-identity.

The actual lookup response handler checks identity after source/transaction/
expected-ID/deadline validation. Noncompliant public responses keep peer/contact
referrals but cannot provide a storage token or a successful candidate. Existing
announcement jobs therefore exclude them. Local IPv4 ranges and an explicitly
documented IPv6 local policy preserve local interoperability. Tests use real
handler calls for public IPv4/IPv6, token invalidation, known-ID guards and locals.
DHT target passes28/28 Debug andReleaseSafe; identity8/8 standalone. This does not
provide external-IP discovery/consensus or change random outgoing session IDs.
Full BEP42/DHT compliance and Internet interoperability are not claimed.

## Endgame, strict v2 foundations and final checkpoint, 31 October 2026

Native two-peer piece endgame now duplicates only when at most two wanted pieces
remain and no ordinary unleased work is available to that peer. A commit mutex
ensures one verified storage write/publication; losing copies cancel pending
requests and ignore late blocks. Cleanup is bounded by25ms and the global
deadline. Review found a stale losing lease could prevent claiming another piece
when completion was not global; this was fixed and has a two-piece regression
test. No extra peer, queue or piece-buffer capacity was introduced.

The three new independent process scenarios pass for stalled/cancel, response
race and corrupt duplicate. The existing stalled fixture now accepts and checks
exact CANCEL requests and does not require the old timeout behavior. Another
initial full run saw a partial-peer fixture error; it did not reproduce in the
other full run or final runs. It retains strict errors, with added diagnostic
context rather than accepting arbitrary resets. DHT seed tests previously held a
UDP port and assumed it reserved the TCP port. They now let the actual TCP bind
choose port0 and validate the announced bound port, with readiness diagnostics.
This removes a real fixture race; it does not prove the cause of every earlier
DHT failure. Both initial failures and successful reruns remain recorded above.

The v2 Merkle module computes real streaming SHA256 roots, per-piece roots and
validates authenticated piece layers using a2192-byte fixed builder. Independent
Node roots, multiple piece sizes, short-block/zero-padding and hostile inputs are
tested. The standalone pure-v2 parser uses caller arrays and iterative file-tree
traversal, validates exact infohashes/layers/alignment/paths and explicit limits.
It rejects hybrids and future versions, and does not silently accept unsupported
file attributes. Sixteen parser tests include independent hash fixtures and10000
hostile deterministic mutations. Root imports and focused build targets reach
both modules. Engine/SDK v2 transfer is still unsupported, not implied by these
working primitives. See docs/v2-integrity.md.

Final build/format pass. Whole Debug andReleaseSafe graphs each pass744/744
executed tests and17/17steps: root470,unit1,ABI16,integration255,simulation2 plus
one unchanged cached unit target. The final SDK graph passes20/20steps,82Bun and
6Node tests and all8network runner combinations. Type checks274+67 and lint62 pass.
The structural audit remains Engine19833600,swarm3587872,scheduler88 bytes, with
zero retained/denied TCP task-pool slots; this does not measure TLS allocations,
RSS or browser internals. No throughput/CPU/memory/latency gain is claimed.

Remaining endgame limits: storage writes are now serialized and could regress
throughput; tracker downloaded still counts verified writes rather than raw
payload including duplicates/corrupt blocks. Separate receive/waste accounting
and equal-condition benchmarks are needed. See docs/endgame.md. Full goal remains
active: v2/hybrid wire/storage/resolution, reliable DHT external identity/routing,
dynamic file selection/priorities, persistent download-to-seed, additional
transports/WebRTC/WASM engine, complete Tofu gate and measured reference comparison
are not delivered. The external Bun FFI/dispatch/async author and Tofu owner remain
separate; no readiness notification, publication or destructive operation occurred.


Focused real fuzzer campaigns also pass (not only deterministic test corpora):
endgame10100 executions, Merkle10055, v2metainfo10176, DHTidentity10022; the combined
focused graph passes12/12steps,50/50tests. These small campaigns do not prove
exhaustive state/protocol coverage. The Bun download example now accepts an
optional DER path with a16385-byte read cap; TypeScript checks cover it. No
standalone example execution is claimed separately from the actual SDK network
fixture coverage.


## Received payload accounting, 31 October 2026

Tracker downloaded accounting is now independent from verified disk writes.
The shared native monitor owns an additional atomic64-bit received_bytes counter,
updated under its existing bounded counter mutex. The swarm counts each complete
piece frame before peer acceptance, so duplicates, corrupt complete blocks and
late cancelled blocks are included even when they do not produce a disk write.
Control/metadata messages and headers are excluded. Truncated/incomplete frames
are not included; this is decoded data-payload accounting, not raw socket traffic.

Both magnet sessions and get/tracker-download sessions supply this counter to
tracker lifecycle options. Low-level Service callers that omit it retain the
legacy written-byte fallback. Tracker left/completed still derive from verified
and flushed data, never the receive counter. The public SDK snapshot/ABI has not
been extended with this new counter yet; no backend-owned adapter was edited.
Unit tests cover duplicate payload/control exclusion, overflow without mutation,
reset, and a tracker receive total65543 differing from verified writes7. Existing
actual Node/Bun network fixtures still pass (SDK20/20steps,82Bun+6Node tests).

Structural Engine capacity is now19833664 bytes; swarm and runtime pool bounds
are unchanged. docs/io-runtime-audit.json records the new size and zero retained
or denied TCP pool slots. This does not establish an RSS/performance result.

Accounting verification also exposed two test expectations: get's corrupted first
piece now correctly reports32768 received bytes while retaining full left and no
completed event, replacing the former zero downloaded expectation. Separately,
the HTTPS CLI helper published tracker.events by truncating then writing it; a
reader observed the transient empty file. The helper now writes a temporary file
and atomically renames it, without weakening the reader assertion. Initial failed
logs remain /tmp/zt-received-final.log and /tmp/zt-rx-tests.log. Debug andReleaseSafe
unit graphs pass489/489; format/build and SDK checks/lint pass. Final integration
rechecks are recorded separately after both fixture corrections.
The final integration rerun after both fixture fixes passes255/255 (5/5steps),
log /tmp/zt-rx-integration-final.log. SDK type checks274+67 and lint62 also pass.
All started command handles were collected; no claim of a new full ReleaseSafe
network run is made (ReleaseSafe verification in this checkpoint is unit-only).

## Public SDK received-byte snapshots, 31 October 2026

The native snapshot ABI now emits ZTS6 with a172-byte header. The received64-bit
counter occupies164..172; transfer/tracker/DHT error strings follow the header.
Existing diagnostic field offsets remain unchanged. The monitor snapshot captures
the atomic receive total, and shared SDK decode_snapshot exposes received_bytes
as bigint. Historical ZTS1–ZTS5 snapshots return null for unavailable receive
accounting rather than fabricating zero. Older JavaScript SDK versions cannot
read ZTS6: native/JS artifacts must be rebuilt together. Queue/input/result maximum
reservations do not grow, because metadata remains the largest output message.

Native ABI tests preserve9007199254740993 exactly alongside three independent
errors. SDK tests also cover maximum unsigned64-bit count, immutable lifetime,
all truncated headers, trailing bytes and old-format null behavior. The actual
HTTP/HTTPS transfer fixture asserts received_bytes40001 in Bun and Node. Both
protected backend adapters remain untouched; common codec/types/declarations are
updated together. SDK graph20/20 passes,84Bun+6Node and all8network runners;
additional focused codec run7/7 passes after the maximum-value assertion. Type
checks274+67 and lint62 pass. ReleaseSafe unit graph489/489 passes; complete
Debug graph result is collected below. No new full ReleaseSafe network run or
performance improvement is claimed for this snapshot-only change.
Final Debug graph passes746/746 executed tests and17/17steps, including255 real
integration cases and2simulation cases. Format/build and70/100 checks pass. All
command handles from this checkpoint are terminal and collected. Full project
and Tofu readiness remain incomplete; next work is actual v2 transfer wiring.


## Actual direct v2 transfer and resume, 31 October 2026

The next path is executable network/storage code, not only parser interfaces.
New torrent/v2_layout.zig maps wire pieces across file-alignment gaps into packed
physical storage offsets and verifies mapped pieces against their authenticated
SHA256 roots/layers. New storage/v2.zig reuses existing path/lock/link guards via
a private lengths/path-only v1 storage view, not fake v1 metainfo. Borrowed v2
source/tables must come from the strict parser and remain immutable throughout.

New session/v2_download.zig performs pure-v2 TCP handshake using the truncated
SHA256 infohash, pipelines8 requests, matches each block exactly, verifies Merkle
before write and syncs before success. Resume rehashes existing pieces, repairs
only missing/corrupt ones and skips networking when all data is valid. CLI
fetch-v2/resume-v2 consume complete metainfo plus a literal peer and rootless
output directory. CLI startup allocations are fixed; the transfer has no allocator.
Source1MiB,CLI64files/4096pathspans/65536nodes, piece16KiB..1MiB,65536pieces,
8pending and8388608frames cap work/resources with a shared1..60000ms deadline.

Sixteen independent Zig process cases use a Node standard crypto/TCP fixture,
covering multifile alignment, one-byte nonfinal pieces, empty files, eight pending
requests before responses, wrong hash, unrequested/truncated/oversized data,
corruption before writing, explicit reject16/hash-reject23, choking, deadlines,
invalid layers and resource limits, plus granular repair and offline complete
resume. New test-v2-network isolates these real-process cases and always reruns
when requested; it passes17/17 including its unnamed root in Debug andReleaseSafe.

A separate optional C++ test reference seeds through installed libtorrent2.1.2
with frozen loopback/TCP settings. Both32KiB/72770payloadbytes and128KiB/171074
payloadbytes download correctly and compare exactly; both resume offline. Native
upload counters exclude virtual padding. Versions, hashes and reproduction are
in docs/interoperability-v2.md. No libtorrent production dependency, installation,
vendored implementation, benchmark or gain claim was introduced.

Review/fuzz: layout hostile-table campaign10044 runs and hash-request rejection
campaign10012 runs pass, along with bounded seeded corpora. The receive/reject
profile closes unsolicited blocks, preserves choke pending state until explicit
response/reject, sends no availability and rejects incoming data/hash service.
This is intentionally partial: no proof service/HAVE, v2 seeding, magnet metadata,
discovery, multi-peer scheduler, dynamic selection, streaming or shared SDK mode.
No full BEP52/Tofu readiness is inferred from direct interoperability.

Final Debug full graph17/17 passes775/775 executed tests (root485,unit1,ABI16,
integration271,simulation2, plus an unchanged cached unit). SDK20/20 passes,
84Bun/6Node and eight network runners; checks275+67,lint63,fmt/build and70/100 pass.
The first whole ReleaseSafe run had772/773 pass: the old partial-peer fixture
reported ConnectionResetByPeer after sending its complete three canonical data
blocks. The fixture now tolerates that read reset only after all three were sent;
premature resets and write failures remain errors. This matches legitimate v1
endgame closure without weakening byte-exact output checks. The corrected full
ReleaseSafe integration rerun passes270/270, and later targeted v2 group17/17
covers the added empty-file case. Latest fuzz unit body also passesSafe targeted;
no claim of a fresh entire ReleaseSafe graph after these test-only changes is made.

Structural audit: v2downloadWorkspace1101192bytes, including v2storage3112bytes.
NativeEngine19833664 and existing pool/worker reservations remain unchanged since
this new CLI workspace is not embedded in Engine slots. AuditTCP task-slot counts
are unchanged and do not trace v2 allocation/RSS or browser internals. All owned
process handles were collected; no source or build cache was deleted. Disk now
has about2.1GiB free, with local .zig-cache about41GiB; future compile work must
account for that pressure without deleting shared source or reference evidence.

Remaining full goal: integrate this path into native Engine/SDK lifecycle,
metadata and verified live reads, then v2 discovery/proofs/seeding and hybrids;
complete DHT identity/routing, streaming selection, persistent seeding, additional
transports, Bun FFI ownership, browser WASM/WebRTC and the external Tofu gate.
The goal stays active. See docs/v2-download.md for exact current capabilities.

## Native pure-v2 Engine/SDK lifecycle and interrupted TCP connect

The shared Engine now accepts `start_v2` with complete metainfo, a literal TCP
peer, output directory, deadline and explicit resume flag. It copies input/path
into one of its two fixed slots before returning. Pause/resume/remove/close,
progress, received payload and corrupt-peer counters are connected to the actual
v2 downloader. Resume verifies disk before network; completion follows disk sync.
The native command is ZTE1 opcode15; JS/native artifacts must be built together.
The SDK example is `sdk/examples/download_v2.ts`. Inspector/v1 admission is unchanged.

Independent Node peers now exercise Bun and Node downloads, source mutation after
start, offline resume, corrupt input with zero writes, pause/reconnect, saturation,
stale handles and close during transfer. A close fixture initially raced before
its socket existed; it now waits for an observed active connection. That harness
fix exposed a production Zig stdlib connect cancellation race: retry after EINTR
could report EISCONN and panic. macOS/Linux now use bounded nonblocking connect,
poll at most25ms, cancellation/deadline checkpoints, SO_ERROR and explicit EISCONN
success, restoring a blocking CLOEXEC socket (macOS SO_NOSIGPIPE). Other platforms
retain the previous I/O path. No compiler or standard-library source was modified.

TCP tests15/15 pass: real backlog saturation, timeout, pending-connect cancellation,
fd cleanup, flags and repeated IPv4/IPv6 connect/cancel. Both Linux architectures
compile; Linux runtime was not exercised. After this fix the full Debug graph
passes17/17 steps and787/787 executed tests; SDK22/22 steps pass (86Bun,6Node plus
10 actual network runners). Required Zig format/build pass. Type checks279+67 and
lint67 pass. A later strict resume-flag codec test also passes3/3 targeted tests.
No full ReleaseSafe graph is inferred from earlier unit-only Safe verification.

The Engine is19834048bytes (+384); v2 storage fits the existing workspace union.
This is structure accounting, not RSS or a proof about kernel/JS allocations.

Disk exhaustion interrupted one full test run (empty log, exit1), so it was rerun
successfully after cache-only recovery. Cold compiled-artifact directories were
archived with per-file SHA256 verification; manifests are under
`.zig-cache/cold_archive/`. Emergency recovery additionally removed139 regenerable
intermediate .o files older6h (539049984 allocated bytes); those objects were not
archived. A temporary failed duplicate-output hardlink attempt was repaired:
`sdk/native/zigtorrent.node` is again an independent regular copy, SHA256-checked
against `zig-out/lib/zigtorrent.node`. No source or reference evidence was removed.
Archive savings were595951616 plus3676176384bytes; about7GiB became available.

The complete replacement goal remains active. This checkpoint adds working v2
lifecycle, not v2 discovery/seeding/hybrids, browser WebRTC, restored Bun FFI or
Tofu readiness. The next bounded milestone is verified live v2 reads and priority.

## Pure-v2 verified live reads and file-range priority

Engine read/prioritize now accept v2 slots. New session/v2_stream.zig maps
file-local byte ranges to aligned v2 piece indices, validates bounds and checks
an atomic verified bitmap before disk access. Every touched piece is reread and
Merkle-verified using the existing Engine scratch before returning JS-owned data.
A modification outside the requested subrange is still detected by whole-piece
rehashing. Missing pieces return RangeNotReady; metadata() remains UnsupportedFormat
for v2 rather than creating a fictitious SHA-1 metadata record.

The optional v2 live hook retains the secure storage handle through pause and
completion. The owning control path joins before close/reset on resume, removal
and Engine shutdown, matching the existing v1 lifecycle. Verification is published
only after successful write or resume verification. The priority window covers
one range plus at most16MiB beyond it, clamped to that file. Scheduling changes
between pieces; the current piece is completed before window work, then ordinary
missing pieces continue. This is not file exclusion or multiple priority classes.
The new pointer fits existing structure padding: measured Engine remains19834048
bytes, storage/scratch/task reservations unchanged. Latest audit32exchanges leaves
no occupied slots or denied tasks, and records64slot acquisitions/releases with
the direct POSIX connect path; this is not an allocation trace or benchmark.

Independent SDK fixture gates real TCP responses: retain first-piece blocks,
change priority, finish that piece, observe the later prioritized piece before
ordinary work, read it while another piece remains blocked, reject missing/invalid
ranges, alter disk bytes and require HashMismatch, restore and finish byte-exactly.
The initial harness incorrectly expected a priority change to preempt the current
piece; it was corrected to test the actual documented piece-boundary behavior.
Bun and Node both pass, including a later replay after fixture helper formatting.
The fixture now has SHA256
98615c83ff560efa14e42104279edf8d871a9399b1eef1c244e1391bffcf0ba9;
the earlier frozen libtorrent interop record was not rerun or rewritten as a new
SDK/native-reference measurement.

Core Debug and ReleaseSafe unit graphs each pass518/518 executed tests. Required
fmt/build and full Debug graph17/17 pass:273/273 integration/simulation tests
reexecuted, unit steps cached from the successful unit verification. SDK22/22
passes87Bun/6Node tests and10actual network runners. Type checks279+67 and lint67
pass after extracting one fixture helper and formatting its new assertions.
No full ReleaseSafe integration rerun or Linux runtime result is claimed here.

The first `test-stream --fuzz=10000` campaign reached the older v1 range/scheduler
fuzz entries, not the transitive v2 module: filtered Zig test discovery did not
analyze its otherwise unrelated Engine caller. V2 tests were already reached in
the unfiltered root graph, but this filtered path needed explicit wiring. Root now
exports/imports v2_stream directly and build exposes `test-v2-stream`; the focused
v2 campaign is verified separately below rather than attributing v1 runs to v2.

The focused v2 fuzz campaign first completed10009runs but retained no interesting
cases. Its empty Smith input produced an invalid zero-length request immediately.
The structured length branch now generates at least one byte while retaining a
separate arbitrary-u64 branch for hostile lengths. A fresh focused campaign then
completed10015runs with7distinct retained cases. These are range/scheduler checks,
not a claim of complete network/storage fuzz coverage.

The explicit v2 root import was then verified with a full Debug graph17/17,
791/791 executed tests (500root,17ABI,1unit,271integration,2simulation; another
unchanged unit step cached). After improving only the fuzz input generator, a
fresh ReleaseSafe unit graph again passes518/518. The final Debug graph is
recorded after that last test-only change. Current native SDK verification remains
22/22 steps,87Bun/6Node plus10network runners. No SDK backend or Tofu ownership
boundary was changed. Disk free space is now approximately1.9GiB, so the earlier
cache recovery is not a continuing guarantee of ample compile space.

Final collection after the fuzz-generator change: required format/build succeed,
full Debug graph17/17 succeeds with791/791 executed tests; ReleaseSafe unit
9/9 succeeds with518/518. SDK22/22 and TS/lint remain successful. All parent and
native-agent process handles have been collected. No Tofu readiness notification,
publication or commit was made; the complete goal remains active. Next concrete
SDK gap: expose real v2 metadata/file catalogue with the full SHA256 identifier,
without pretending it is the v1 ZT01 record, before v2 magnet/discovery/seeding.

## Native v2 metadata catalogue and typed SDK

The next functional gap is closed: Engine.metadata_v2 now returns the immutable,
slot-owned pure-v2 catalogue immediately after start_v2. SDK metadata(handle)
uses the existing operation7, dispatching v1 ZTM1/ZT01 unchanged or the distinct
ZTM2/ZT02 profile. V2 responses contain full32byte SHA256, explicit meta_version2
and info_hash_algorithm sha256, private flag, file lengths/packed offsets, aligned
wire piece starts/counts and roots (null for empty files). Existing v1 result
shapes and its inspector remain unchanged. No fake SHA1 identifier or v1 info
structure was introduced, and no browser engine support is implied.

The new native serializer uses caller/existing output memory only. Caps remain
64files,4096path spans,65536pieces,1MiBsource/pieces. Its records cap35408bytes
and whole response1084008bytes fit the existing1278044byte result reservation;
no extra global buffer, core allocation or Engine storage was added. Native/JS
path validation caps each file at4096bytes including separators and the aggregate
path component byte sum at262144, preventing forged span amplification. New
ResolvedTorrentMetadata discriminates v2 while preserving old v1 shapes; a public
package typecheck narrows the union to roots/private/wire indices. Lengths remain
bigint; impossible >2^53 catalogues are explicitly rejected under the64GiB upper
bound from piece count/size, not falsely reported as supported huge v2 torrents.

Independent Node crypto peers now publish the exact full infohash and roots,
including a separate private torrent. Actual Bun and Node SDK runners check
metadata immediately after admission, source mutation after start, empty/nested
files, root/hash identity, deep immutability, metadata persistence across later
calls/removal/offline resume, and the already implemented live reads/priorities.
Decoder tests cover every truncation, spans/counts/flags, roots, packed offsets,
unsafe UTF8/paths, detached/shared buffers, excessive u64 lengths and file/global
JS path-expansion bounds. Native codec adds fixed1000hostile cases plus a separate
focused campaign: test-v2-metadata-abi --fuzz=10000 reports10012runs,12retained cases.

Native Debug full graph17/17 passes799/799 executed tests:507root,18ABI,1unit,
271integration and2simulation (one unrelated unit step cached). Native unit Debug
and ReleaseSafe each pass526/526. SDK22/22 passes91Bun/6Node plus10network runners;
type checks281+67 and lint69 pass. Format/build and whitespace checks pass.
The Bun download_v2 example now displays the actual SHA256 catalogue; its real
process execution with byte-exact output is checked by the Bun network runner.
The fixture source SHA256 is45a165f88c6d8002c61c1241a36568b09b49a030b2df5186f8fd7c82ed4a467a;
this extends fixtures after the frozen native-reference interop and is not a new
libtorrent interop run or throughput/CPU/RSS measurement.

Compile space reached447MiB during verification. To continue safely,12old compiled
cache directories (minimum4h old, active process hash paths excluded) were archived
losslessly with SHA256/mode/symlink verification before replacing originals by
archives. Manifest .zig-cache/cold_archive/manifest-metadata-1793458536244569000.json
retains restore paths and per-file hashes; extraction into .zig-cache/o restores
them. Net allocated space saved1202728960bytes, leaving about1.5GiB. This turn
removed no source, reference evidence or unarchived intermediate objects. This
cache recovery is separate from the earlier recorded emergency .o pruning.

Remaining full goal still includes v2 magnet/BEP9 metadata and piece-layer/proof
acquisition, discovery, seeding/hybrids, full DHT and transports/browser/WebRTC,
the externally owned Bun FFI restoration and complete external Tofu integration
with frozen fair benchmarks. No publication, commit, Tofu edit or readiness signal.
See sdk-v2-metadata.md for the exact ABI, API and remaining limitations.

## V2 BEP9 acquisition and bounded Merkle hash network service

Official BEP9/BEP52 and libtorrentv2.0.11 hash exchange sources were inspected.
The shared BEP9 assembler/session now accepts full SHA256 through init_v2,
fetch_v2 and exchange_v2, keeping v1 contracts. Only the handshake is truncated;
the final12hashbytes are verified too. parse_info shares the strict v2 schema/file
parser but borrows the raw dictionary and explicitly leaves external layers
absent. Layout validation rejects absent required layers before data transfer.
New metadata-v2 CLI performs a real direct peer exchange, validates schema, creates
exclusively, writes raw info and syncs. This is not yet a hydrated v2 magnet.

New peer/hash.zig implements21/22/23, exact lengths/counts, file-tree bounds,
expected root, sibling proof reduction and padding. Requests can span the u32
endpoint2^32 using u64 arithmetic. Generated hashes remain bounded512, but syntax
is separate so requests1024/up to2^31 hashes can receive fixed53byte rejections.
BEP52's512 advice is not misrepresented as a MUST. Copying payload before header
publication supports overlapping/inplace output without alias UB. Fixed verifier
scratch is10hashes/320bytes, service subtree scratch17hashes/544bytes.

New hash_service responds from authenticated complete-metainfo piece layers,
including nonzero ranges, zero padding and ancestor siblings. The downloader
serves these requests even while choked, rejects unknown/unsupported/out-of-tree
requests, and caps all hash requests (including refusals) at64 per connection.
The65th fails TooManyPackets. Leaf service exists only when piece layer equals
leaf layer (16KiB pieces); no file data upload or availability is advertised.
The old unused reject-only helper and its two isolated tests were replaced by
shared codec/service coverage, rather than retaining dead production code.

Independent Node fixtures now verify exact proof/hash bytes, oversized rejection,
unknown root, quota, metadata full-hash/tail corruption, refusal, stalls, invalid
schema and no overwrite. First flood case returned the expected native quota error
but peer cleanup timed out while unrelated data replies were also queued. The
flood fixture now withholds piece data, isolating the quota and graceful peer
cleanup; its observed64rejections and native TooManyPackets both pass. An oversize
red test initially failed before the syntax/resource split was implemented; it
passes afterward. The focused network target now explicitly includes both v2
transfer and metadata groups, avoiding a filtered discovery omission.

Final required format/build succeed. Debug graph17/17 passes821/821 executed tests:
523root,18ABI,1unit,277integration,2simulation (one unrelated cached unit). Safe unit
9/9 passes542/542. Focused v2 real network5/5 passes23/23. Shared SDK22/22 passes
91Bun/6Node and10network runners, including actual Bun/Node proof replies while
payload received/uploaded counters remain exact. Test-only catalogue helper was
split to retain70line functions; types281+67 and lint69 pass after that split.
The final hash-wire Debug/Safe groups each pass12/12; focused final fuzz10012runs
passes (earlier pre-overlap/syntax campaign10011 recorded separately by agent).
No complete ReleaseSafe integration graph or new native-reference interop run
is inferred from these checks. FixtureSHA256 now
cd8ebf0767bf323a1a8b6302e63c8b59f957aa09d1e2fd9b5ab93f48ce92fa8f.

Audit measures v2 transferWorkspace1102832bytes (+1640outputframe), Engine19834048
unchanged, same pool/worker reservations and no task-slot leak/refusal. These are
structure/task-slot measurements, not RSS/allocation tracing or speed claims.
Compile space fell below1GiB;14old inactive cache directories were archived with
verified hashes/modes/symlinks before original removal. Manifest is
.zig-cache/cold_archive/manifest-metadata-1793459481590915000.json, saved1211928576
allocated bytes; about900MiB remain after final builds. No source/reference or
unarchived object was removed this turn. All parent/child process handles collected.

Remaining goal: outgoing network hash acquisition, layer hydration and v2 magnet
transfer/discovery, full leaf service/seeding/hybrids, DHT/remaining transports,
externally owned Bun FFI, browser/WASM/WebRTC and external Tofu migration with
frozen equal-condition benchmarks. No Tofu edit/readiness signal, publication,
commit, complete BEP compliance or performance gain is claimed. The goal stays
active. Exact sources/API/bounds are in v2-hash-exchange.md.

Final style audit additionally found five parent-owned lines above100columns in
hash_service/v2_download. They were wrapped without behavior changes. Required
fmt/build/full Debug graph were rerun afterward:17/17,821/821 pass again. SDK
22/22 was rebuilt/retested after the wrapping too. ReleaseSafe542/542 precedes
only this whitespace change; no new full Safe integration claim. All final
handles collected; free disk space is now about531MiB, lower than the earlier
900MiB snapshot because the final Debug/SDK artifacts were rebuilt.

## Direct pure-v2 magnets in the shared Engine, CLI and SDK

New session/v2_layers.zig acquires authenticated piece-layer hashes from a TCP
peer, one request at a time, in aligned power-of-two batches up to512. Every
response must match the exact pending root/base/index/length/proof tuple; root
and padding verification precede commit. The8192frame quota, deadline, capacities
and alias guards remain explicit. Empty plans do not open a hash connection.
Transcript tests include513hash pagination, padded last page, corruption, wrong
identity, rejection, control flood and no publication of unverified bytes.

New torrent/v2_bundle.zig plans unique sorted roots in64flat descriptors, bounds
hash/output bytes, rechecks info SHA256 and Merkle layers, then serializes a
canonical complete .torrent preserving raw info bytes. Hostile plans, conflicting
shared-root lengths, output/input aliasing and capacity limits fail. The resolver
composes verified BEP9, planning, layer acquisition, encoding and strict full parse
using preallocated buffers. It additionally checks wrapper node/depth capacity
before layer I/O. Its first unit expectation forgot Bencode's null sentinel:
required capacity is5nodes for the small raw dictionary plus wrapper, not4;
the expectation was corrected without weakening the guard.

Engine.start now accepts pure-v2 btmh magnets with up to16deduplicated literal x.pe
sources. Resolution fallback uses per-source and absolute global budgets. Metadata
publication uses release/acquire only after the complete torrent is reconstructed;
early metadata/read/priority calls return MetadataNotReady. A real resolved cache
survives pause/resume. Hybrid/so/DHT/TLS routes and DNS endpoints remain explicit
unsupported inputs; tr parameters are retained but not contacted for this direct
profile. Data stays on the selected resolver peer: no unsafe worker-side storage
close/reopen fallback while control readers may access live storage was added.

The existing SDK start() API needs no new operation or backend dispatch. Actual
Bun/Node runners prove fresh magnets, source fallback, exact files/catalogue/data
counters, pause after resolution followed by a fourth DATA-only connection (no
extra metadata/layer queries), corrupt-proof failure with no output and proper idle
behavior. TCP Network now optionally refreshes an idle deadline per read/write
operation, capped by the absolute execution deadline; connect and raw hash writes
use the same bound. Complete-metainfo transfers default to their previous global
behavior. A peer sends fragments every20ms across a frame lasting over100ms and
completes under100ms peer timeout; a silent peer fails well before its5s global
budget. A deterministic clock test separately proves the global deadline cannot
be extended by idle refresh. New error codes were appended, not renumbered.

New magnet-v2/magnet-v2-resume CLI commands use that same Engine.start path and
native completion(handle) error propagation. CLI Engine storage is explicitly
initialized before init; the initial real-process run happened to pass before
this startup-initialization omission was spotted and fixed. Existing CLI contracts
are unchanged. Four new Zig integration tests cover resolution fallback, repair
resume, proof corruption/mismatch/rejection before output and a deadline shared
across delayed metadata+hashes. All core integration additions remain Zig.

Targeted network+resolver passes32/32 (27process-group including unnamedroot,
5resolver). Full Debug graph17/17 passes845/845 executed tests:543root,18ABI,1unit,
281integration,2simulation plus unrelated cached unit. Safe unit9/9 passes562/562
before final whitespace-only wrapping. Required fmt/build and full Debug graph
were rerun after initialization/style fixes and again pass845/845. SDK22/22 passes
91Bun/6Node plus10real network runners with the new scenarios. Types281+67,lint69
pass. Bundle Debug/Safe8/8 and final fuzz10009runs pass; last campaign added no new
retained cases after a previous9case corpus. Layers Debug/Safe12/12 and final fuzz
10025runs/25retained pass. Child handles were collected before final checks.

Optional native-reference interop was executed, not inferred from our own fixture:
CLI and SDK Node-API under Bun both resolve a magnet against frozen libtorrent2.1.2
and compare all bytes at32KiB/72770payload and128KiB/171074payload. Reference totals
145540/342148 equal both clients' data bytes. Both stop/exit cleanly; ordinary EOF
logs are retained. No source was copied or production dependency installed. New
hashes/commands/local evidence are in interoperability-v2.md. This is not a speed,
CPU, RSS, latency or Tofu comparison and does not validate Bun FFI restoration.

The measured Engine is19835200bytes (+1152 source/cache descriptors). Resolver
6381816 includes the4227144-byte BEP9 workspace; data workspace1102832. Both fit
the existing9159888-byte slot union. Audit records32exchanges,64task-slot
acquisitions/releases,0occupied/denied; stacks/pool unchanged. These structural
budgets do not trace all process/JS/kernel allocations or report RSS/gains.
The audit tool now emits resolver and BEP9 workspace sizes explicitly.

To make sustained builds possible without deleting source/reference evidence,
old inactive compilation directories were archived losslessly with per-file hash,
mode and symlink checks before original removal. This turn's manifests are
.zig-cache/cold_archive/manifest-metadata-1793460280803390000.json (15archives,
1207808000bytes net saved) and manifest-metadata-1793461077435220000.json (62archives,
4047069184bytes). The latter is a larger batch to reduce repeated disk pressure.
Extraction into .zig-cache/o restores contents; no unarchived objects were pruned.
About2.5GiB remain after current builds. These are generated caches, not sources.

Remaining goal: v2 DNS/tracker/DHT/PEX discovery, data-peer recovery/multi-peer
scheduling, file selection, persistent metadata/session cache, full leaf service,
seeding/hybrids, broader DHT/transports, externally owned Bun FFI, browser/WebRTC
and external Tofu migration with fair frozen benchmarks. No readiness signal,
Tofu edit, publication, commit, full compliance or performance gain is claimed.
See v2-magnets.md for exact current API, limits, privacy and lifecycle scope.

Follow-up verification added gated live reads/priority after a btmh resolution,
not only after complete-metainfo start_v2; Bun and Node both pass that scenario.
The expanded SDK run exposed a preexisting v1 tracker fixture race: snapshot
announces was3 rather than4 because the peer released data on RECEIPT of its
periodic request, before the native response had been acknowledged/counted.
The fixture now waits for native announces>=2 before releasing data, and again
on the resumed session. It retains the exact four-count and event assertions;
production tracker semantics were not changed or the check relaxed. Final SDK
rerun passes22/22, with types281+67 and lint69. The previous failed run is recorded
in /tmp/zt-v2-magnet-sdk-live.log; synchronized success is
/tmp/zt-v2-magnet-sdk-synchronized.log. Focused Zig network also reran27/27 after
the fixture extension. The final fixture SHA256 is
2014410180e81c95d6d31475542444a3713ed05dc298b8fea7788a4163d77151.
Both native-reference cases were replayed against this fixture and still match,
with CLI/addon hashes unchanged. Local interop JSON files now record that version.
All remaining process handles collected; complete goal remains active.

## Pure-v2 DNS, tracker lifecycle and optional DHT discovery

The shared discovery module now has an explicit v2 admission path rather than
silently weakening v1 parsing. session/v2_magnet.zig connects it to full-SHA256
BEP9 resolution, authenticated layers and the existing v2 downloader. Literal/DNS
peers, sixteen UDP/HTTP/restricted-HTTPS trackers and optional explicit-bootstrap
read-only DHT use the truncated20byte hash only for discovery. All metadata is
still authenticated against the complete32bytes. Engine.start owns URI/path/root
inputs; the native SDK API remains unchanged. CLI magnet-v2/resume optionally
accept a DHT bootstrap after timeout; HTTPS trust is configurable in SDK/native
options, not those CLI arguments.

Metadata/layer/data handshakes share the worker's tracker identity. Tracker
started/periodic/completed/stopped and counters work through the existing bounded
service; completion follows file sync. Cached resume replays previously queried
trackers without metadata/hash network requests, retaining the chosen data peer.
Tracker task cancellation/join precedes mutation of its source records. Explicit
source success may bypass configured trackers; this is not full tier policy.
Private authenticated info with DHT configured fails before layer/data requests.
If metadata itself came via DHT, privacy was unknown before that discovery; full
BEP27 source provenance/tracker switching is still absent. No v2 data-peer fallback,
multi-peer downloading, PEX, persistent seeding or hybrids are claimed.

New independent CLI scenarios cover localhost, tracker-only UDP/HTTP and
bootstrap-only DHT. SDK discovery fixtures in actual Bun and Node cover those
paths plus bad-source fallback, HTTPS, wrong trust, periodic/complete/stop,
cached pause/resume and private rejection. They check SHA256prefix20, stable
identity/key/port, exact counters and files before acknowledging completed.
HTTPS uses an IP SAN, explicit DER trust and the documented TLS1.3 restricted
profile; no public PKI/OS trust support is inferred.

Verification:
- Required fmt/build pass; benchmark source formatting also passes.
- Full Debug test graph17/17 passes857/857: root551, ABI18, CLIunit1,
  integration285, simulation2; other unit target cached.
- ReleaseSafe unit graph9/9 passes570/570.
- Focused v2 real-network graph5/5 passes31/31.
- SDK final graph24/24 passes91Bun/6Node tests and12network runner combinations.
- SDK native typecheck284files plus67type fixtures; lint72files passes.
- The Engine/driver focused28tests also pass Debug/ReleaseSafe.
- Frozen libtorrent2.1.2.0 reference: CLI and SDK repeat both72770/171074byte
  exact-file pure-v2 magnet transfers, correct counters/metadata and clean stop.
  These use explicit peers; discovery evidence is from the independent fixtures.

Debug audit: v2 driver8632912bytes, resolver6381816 including BEP9workspace4227144,
data1102832, Engine19834304; v1 magnet workspace9159888 remains the slot union
maximum. Pool/runtime/workers unchanged;32exchanges yield64acquires/releases,
0occupied/denied. Structural budgets do not prove RSS or JS/browser allocations.
See io-runtime-audit.json, v2-magnets.md and interoperability-v2.md.

Local logs: /tmp/zt-v2-discovery-{test,safe,sdk-final}.log;
/tmp/zt-v2-discovery-audit.json; /tmp/zt-v2-discovery-interop{,-pipeline}.log.
No gain/completion/Tofu readiness claim, no Tofu or protected external SDK edits,
no publishing or commits. The external Bun FFI restoration remains pending.
Existing cache archival recovered1170538496allocated bytes through16verified
lossless archives; manifest-metadata-1793464080162699000.json remains under
.zig-cache/cold_archive for restoration. No source/user data was removed.

## Pure-v2 seeding in shared Engine, CLI and SDK

New session/v2_seed.zig serves complete pure-v2 metainfo with the existing bounded
seed_server controller. Initial length/Merkle verification precedes listening;
every block reauthenticates its complete touched piece from read-only storage.
Short nonfinal file pieces reject alignment-gap requests. BEP9 serving now has a
shared full-SHA256 constructor with the existing quota/protocol state. Hash21
requests receive supported piece-layer/proof22 responses or reject23, bounded to
64requests per peer. Arbitrary lower16KiB-leaf layers remain unsupported; this is
not full BEP52 conformity. Readonly mutation/truncation cannot emit partial bad
payload. Source corruption is fatal; hostile peers are isolated for persistent
service.

Engine.start_seed retains its public options and chooses a validated v1/v2 path;
hybrid/version/private+DHT/capacity errors remain explicit. The v2 source,
catalogue/path/root live outside server scratch. metadata/read, pause/restart,
remove/close and two native slots retain the ownership contract. Resume only
reads download-only options for download mode; seeding initializes none of those.
Two clients per seeder reuse fixed records. CLI seed-v2/seed-v2-trackers are new,
without changing existing CLI commands. The existing SDK seed.ts example now
also serves pure-v2 input. Browser inspection gains no network engine.

UDP/HTTP/restricted-HTTPS and DHT announcements reuse the existing native tasks
with truncated20byte SHA256. Independent fixtures verify identity/key/port,
145540uploaded bytes per transport, started/periodic/stopped without completed,
DHT token/read-only/announce transactions, private+DHT pre-admission rejection,
and wrong-root tracker isolation with no HTTP while direct seeding stays alive.
Tracker stop remains bounded best effort; general PKI, full DHT routing and full
private source-provenance remain open.

Verification at this checkpoint:
- Required fmt/build pass; full Debug test graph17/17 passes871/871: root562,
  ABI18, CLIunit1, integration288, simulation2, other unit target cached.
- Final Debug and ReleaseSafe unit graphs9/9 pass581/581 each.
- Focused real v2 network graph5/5 passes34/34, including three new Zig seeding
  process tests (complete info, hash-only metadata/layers/data, corrupt source).
- Server-specific tests9/9 Debug and Safe (six own plus three imports);
  Engine/ABI targeted31/31 Debug and Safe, including actual v1 regression serving.
- SDK graph26/26 passes91Bun/6Node tests and14actual network runner combinations,
  including a Node client independent from Zig under each runtime. New seeding
  scenarios cover2clients/2slots, exact metadata/hash/data, quotas/malformed
  requests, disk mutation/truncation, cached live ownership, pause and active close.
- SDK native typecheck287files plus67type fixtures; lint75files pass.
- BEP9 serving fuzz exercises both SHA1/SHA256 constructors and negotiated input
  streams:10349runs/310retained cases. This is not exhaustive fuzz coverage.
- libtorrent2.1.2.0 hash-only clients actually retrieve metadata/hashes/data from
  CLI and SDK seeders for72770/171074byte datasets. All real files compare equal,
  uploaded counters match, reference/server processes and native SDK close join.
  Checked-in tests/reference/v2_seed_interop.ts reproduces these optional checks;
  no production dependency or exception was added. Initial optional C++ compile
  lacked pkg-config flags; the documented corrected command passes.

Debug audit: v2server3801600bytes including two1212680byte client workspaces;
Engine19834304 and slot union9159888 remain unchanged. Runtime32exchanges still
show64acquires/releases,0occupied/denied. These are structural reservations, not
RSS or whole-process allocation proof. Rehashing every upload may cost throughput
and CPU; no comparative gain is claimed. Initial disk verification precedes the
CLI network-serving deadline, with fixed bounds/cancellation rather than a new
hard disk syscall deadline.

Current evidence: /tmp/zt-v2-seeding-{test-final,unit-final,safe-final,sdk-final}.log,
/tmp/zt-v2-seeding-metadata-fuzz-final.log, /tmp/zt-v2-seeding-audit.json,
/tmp/zt-v2-seeding-interop-final.log. The final full graph after style-only
integration-test wrapping passes17/17steps,288/288executed integration tests,
with unit/simulation targets cached, in /tmp/zt-v2-seeding-verified.log. Exact artifact hashes
and reference configuration are in interoperability-v2.md; complete API/bounds
and limitations in v2-seeding.md. Matrix and SDK README updated. No Tofu/CI or
externally owned SDK dispatch/BunFFI/Nodeasync edits, publishing or commits.
Remaining full goal: hybrid support, lower hash layers, v2 uploading during
transfer/recovery/multi-peer, browser/WebRTC/native WebRTC, BunFFI external work,
Tofu validation and reproducible comparative performance measurements.

## Consistent hybrids through the native v2 engine path

New torrent/hybrid.zig validates both descriptions without allocation: matching
file names/order/lengths/alignment, exact SHA1 hash count, padding fills and safe
optional padding paths without real-file/prefix collisions. Single/empty files,
optional final/pathless padding, unsupported attributes and8192v1-entry cap are
tested. Torrent.hybrid retains SHA1 of the exact raw info, pieces span and v1
logical length; future versions retain explicit rejection.

Engine.start_v2/start_seed and their CLI accept consistent hybrid metainfo.
start() accepts dual magnets via v2, authenticating both identifiers before layers
and rechecking cached identity before tracker/DHT replay. An artificial btih of
pure-v2 info is refused. V2 layout now verifies SHA256 and SHA1, including virtual
zeros, before writing, serving, resuming or reading a piece. Wrong SHA1 with good
Merkle data fails before write/listen; no downgrade to one hash occurs.

SDK metadata adds correlated hybrid:true/info_hash_v1/v1_length_bytes fields;
pure-v2 shape stays unchanged. ZTM2 contains old ZT02/80byte or hybridZT03/108byte
headers, max35436bytes. Source/public types and immutable ownership are tested.
New stable errors InvalidHybrid241/HybridMismatch242 append without renumbering.
Actual SDK tests exposed missing code mapping (NativeFailure/HybridMismatch
message); adding registry entries fixed it. A temporary numbering gap was caught
by generation before the final build and corrected.

Independent Node peers under Bun/Node and four Zig CLI tests exercise complete
info, dual magnet, offline complete resume, exact catalogue/data, wrong btih
before layers, invalid layouts before output, wrong SHA1 before write/listen,
and real seeding. Frozen libtorrent testing exposed InvalidBlockRange on hybrid
padding requests. The server now bounds these to the declared v1 extent and
serves generated zeros after dual piece authentication, including padding-only
requests and optional final padding. No physical .pad file is used. A dedicated
Node client checks one real byte plus32767zeros and its SHA1; source unchanged.
Pure-v2 gap requests still fail. A native unit checks padded final-piece bounds.

Real libtorrent2.1.2.0 checks pass both ways through the v2 transport:72770real
bytes and105537logical v1 bytes. CLI/SDK download72770received/verified bytes and
expose both identities; the reference uploads145540total. Reference hash-only
clients retrieve hybrid metadata and download from CLI/SDK seeders, receiving
89153wire bytes each (72770real +16383virtual zeros). Uploaded counters count
wire payload. All files match and processes/SDK shutdown join. Pure-v272770 and
171074byte reverse-seeding regressions also pass with current artifacts. A
separate reference harness initially expected the pure-v2 directory name; using
the hybrid advisory name corrected it. Failures remain in probe logs, not pass
counts. Reproduction/configuration/hashes: interoperability-v2.md.

Final verification:
- Required fmt/build pass; full Debug graph17/17 passes891/891: root578, ABI18,
  CLIunit1, integration292, simulation2; other unit target cached.
- ReleaseSafe unit graph9/9 passes597/597.
- Focused v2 network5/5 passes38/38, including four hybrid CLI cases.
- Engine/resolver/discovery43/43 Debug/Safe; parser31/31 Debug/Safe; SDK metadata
  codec6/6; metadata ABI9/9; final v2 seed10/10 focused tests.
- SDK28/28 passes93Bun/6Node tests and16actual network runner combinations.
- Native TS checker292files plus67type fixtures and lint80files pass.
- Hybrid fuzz10201runs/201retained plus10000deterministic mutation cases and the
  existing v2 corpus. This is not exhaustive compliance or security proof.

Audit: Engine19834368bytes (+64 bounded catalogue/identity state), slot union
9159888 and data/resolver/discovery/seeder buffers unchanged. SHA1 padding uses
4096local bytes. Runtime32exchanges/64acquires/64releases/0occupied/0denied remains.
These are structural budgets, not RSS or JS/system/browser allocation traces.
No speed/CPU/latency gain is claimed; dual hashing and padding traffic need fair
measurement. Evidence: /tmp/zt-hybrid-{test-verified,safe-verified,sdk-verified}.log,
/tmp/zt-hybrid-fuzz.log, /tmp/zt-hybrid-audit.json,
/tmp/zt-hybrid-interop-verified.log and /tmp/zt-hybrid-pure-interop-verified.log.

Matrix/SDK README/metadata and v2 capability pages now link hybrid-torrents.md.
Hybrids currently use v2 only: btih-only hybrid magnets, v1 handshakes/swarm
lookup and dual-swarm sharing remain open. Full goal still includes lower hash
layers, v2 selection/recovery/multi-peer/upload, browser/native WebRTC, external
BunFFI, Tofu validation and reproducible comparative performance. No Tofu/CI or
externally owned dispatch/Bun/node_async edits, publishing or commits.

Disk exhaustion interrupted only this progress append, after successful tests.
Verified lossless cold generated-cache archival recovered1249648640bytes in13
archives (manifest-metadata-1793466164794120000.json) and1159860224bytes in16
archives (manifest-metadata-1793466619346699000.json). Later emergency archival
prepared and verified one cache archive in bounded RAM before replacing only its
generated original, recovering43220992bytes; manifest1793467242731510000 remains
under .zig-cache/cold_archive. No source or user data was removed. Subsequent
archive recovery details are recorded below; all archives remain restorable.
Recovery completed:16additional verified archives saved1266008064allocated bytes
under manifest-metadata-1793467250050080000.json. Available filesystem space at
completion was4.2GiB; the progress append succeeded. Emergency archive exact
manifest is manifest-metadata-1793467242731510000.json. No processes remain.

## Hybrid SHA1 peer handshakes and bounded data fallback

Hybrid seeders now wait for an incoming handshake, accept only the declared SHA1
or truncated SHA256, and echo that same identifier. Both raw-info hashes are
verified before listening. Channel.accept_handshake and the explicit alternate
codec preserve existing strict exchange/decode behavior. Unknown hashes produce
no response; wrong peer/protocol/truncated input remains rejected. Shared
metadata/data service, padding, two-client controller and read-only storage work
for simultaneous v1/v2 peers. The optional BEP52 in-connection upgrade is not
advertised or performed: even an upgrade-suggesting SHA1 peer stays SHA1.

The data downloader for a complete hybrid catalogue now makes at most two
connection/handshake attempts: first truncated SHA256, then SHA1 only after an
eligible establishment failure. The first stream closes before the second opens;
identity/address/storage/absolute deadline stay unchanged. Pure-v2 never tries
SHA1. There is no re-open of storage or fallback after accepted handshake/data,
SHA1/Merkle/proof or disk error. Each transferred real piece still verifies both
hashes; padding is not requested by Zig. An initial failed handshake contributes
to existing connection/peer-error counters. Public SDK calls/options are unchanged.

Actual Node peers under Bun/Node prove a strict-v1 server rejects SHA256 then
accepts SHA1 with the same peer ID, exact data and no-network complete resume.
Wrong SHA1 with correct v2 data still fails before writes. A mixed incoming
v1/v2 pair occupies two slots, serves metadata under both identities and transfers
178307wire bytes (105537v1 +72770v2). Upgrade-suggesting SHA1 remains SHA1, adding
105537wire bytes; hostile v1 ranges are isolated. Native tests add plain-v1,
silent/unknown-hash peers, descriptor-SHA1 rejection and clean persistent cancel.
Two additional CLI cases cover fallback and bad SHA1/zero-length destination.

The optional reference adds download-hybrid-v1 using only SHA1 at bootstrap.
Actual libtorrent2.1.2.0 clients download from CLI/SDK seeders with exact files and
89153wire bytes. In reverse a checked-in bounded relay rejects SHA256 and forwards
only SHA1 unchanged to libtorrent: for CLI+SDK it records2accepted SHA1,
2refused others,4attempts. Both clients complete72770verified/received real bytes
with both catalogue identities, reference upload totals145540 and clean teardown.
The relay is a functional fixture, not production transport or performance setup.
Reference logs now freeze imported hybrid generator, per-file dataset lengths/
SHA256 and raw-info SHA1 as well as binaries/sources. Pure-v2 and hybrid-v2
reference regressions pass with the same final artifacts. Exact source/config/
artifact identities and commands are in interoperability-v2.md.

Verification:
- Required fmt/build pass. Final Debug graph17/17 passes902/902: root587,
  ABI18, CLIunit1, integration294, simulation2; other unit target cached.
- ReleaseSafe unit graph9/9 passes606/606; final test-only fuzz alias wrapping
  leaves production behavior unchanged.
- Focused v2 network5/5 passes40/40. Native incoming handshake/seeder15/15 and
  outgoing/Engine/resolver43/43 pass both Debug and Safe, including real TCP.
- SDK28/28 passes93Bun/6Node tests and16network runner combinations; dedicated
  hybrid-v1 and pure-v2 regression runners pass independently under both runtimes.
- Native TS checker293files plus67type fixtures; lint81files pass.
- Handshake fuzz now chooses primary/alternate/disabled-alternate construction
  and hostile mutation. Initial campaign10051runs/51unique; final after a
  test-only short-name alias10019runs/0unique,69coverage points reported.
  These reports do not establish exhaustive coverage or formal safety.

Audit unchanged: Engine19834368bytes, union9159888, v2data1102832,
resolver6381816, driver8632912, seeder3801600; runtime32exchanges gives
64acquires/releases and0occupied/denied. No new runtime heap, workspace, thread or
persistent queue is introduced. Fixed local connection/handshake state reuses
reserved stacks. JS/kernel/browser allocations and RSS remain separate; extra
failed-handshake cost and padding traffic have no measured speed advantage.

Current evidence: /tmp/zt-hybrid-v1-{test-final,safe-verified,sdk-final}.log,
/tmp/zt-hybrid-v1-{network,fuzz-final}.log, /tmp/zt-hybrid-v1-audit.json,
/tmp/zt-hybrid-v1-interop-final.log, /tmp/zt-hybrid-v1-v2-interop-final.log and
/tmp/zt-hybrid-v1-pure-interop-final.log. Matrix/SDK and hybrid/v2 capability docs
now distinguish file format from negotiated wire identity. Trackers/DHT still
use the v2 namespace; automatic v1 announcements/discovery, btih-only hybrid
metadata/layer bootstrap, dual-swarm scheduling and upgrade remain open. A v1-only
peer cannot supply arbitrary missing v2 layers, so no trusted layers are invented.
Lower hashes, broader v2 scheduling/selection/recovery/upload, browser/native
WebRTC, external BunFFI, Tofu validation and fair benchmarks remain in the full
goal. No Tofu/CI or external dispatch/Bun/node_async edits, publishing or commits.

Verified cold-cache archival saved1211564032allocated bytes in16restorable
archives under .zig-cache/cold_archive/manifest-metadata-1793468427705552000.json.
Only generated originals were replaced after hash/mode/link verification; source
and user data are unchanged. All launched processes and native agents finished.

## BTIH-only hybrid resolution, verified metadata upgrade and cache

The legacy magnet driver now recognizes a genuine hybrid after authenticating
BEP9 with the requested SHA1, hydrates its v2 piece layers and uses the existing
verified v2 data path. The complete catalogue is published only after full
SHA256, hybrid file/order/padding and layer validation. Every real piece retains
both hash checks. A pure-v2 dictionary under artificial BTIH is rejected;
explicit hybrid so selection returns SelectedFilesUnsupported before layer/output
IO. Existing partial-v2 CLI errors remain UnsupportedFormat. Plain v1 contracts
and data paths remain tested.

The BTIH route retains SHA1 discovery through UDP/HTTP/restricted HTTPS and
explicit-bootstrap DHT; the btmh/dual route keeps truncated SHA256. Identity,
tracker key/listen port, global deadline and lifecycle remain shared across
metadata/layer/data phases. Hydration can try another discovered peer when a
metadata source lacks layers, but does not replay failed data after opening
storage. Private+DHT policy still blocks layer/data/DHT IO. No simultaneous
dual-swarm scheduling or v1 seeding announcements are claimed.

A per-slot cache retains the fully verified catalogue/address/tracker mask.
Pause joins the worker; resume checks both identities before replay and uses the
known real-byte left total instead of the pre-metadata sentinel. It avoids another
BEP9 exchange. Live now publishes catalogue and format with release/acquire once,
without concurrent worker mutation of the Engine driver flag. Gated SDK tests poll
MetadataNotReady while layers are held, then prioritize/read/pause/resume the
same retained catalogue. Pure-v1 and pure-v2 publication remain covered.

Real libtorrent first exposed an InfoHashMismatch in SDK BTIH bootstrap: a peer
answered SHA1 with truncated SHA256. A bounded unchanged-byte relay captured the
actual identities. The metadata initiator now advertises the official BEP52
upgrade bit only when enabled by magnet resolution. An alternate response is
accepted only after BEP9 SHA1 verification, typed hybrid markers and matching
SHA256 prefix. Default metadata.fetch, fetch_v2 and public Channel exchange
remain strict. The remote need not repeat the upgrade bit, as the specification
only requires it from the initiator. Corrupt raw info still fails SHA1 before the
alternate prefix is considered. No trust is placed in a newly observed hash alone.

Independent Bun/Node peers cover correct/malformed upgrade, unchanged SHA1 echo,
wrong BTIH, wrong SHA1 piece, missing layers, source fallback, publication gating,
verified range access, cache, all tracker transports, DHT and private rejection.
The malformed prefix is rejected after one authenticated BEP9 exchange and before
layers/data/output. Five new Zig CLI integration cases cover BTIH transfer,
Zig seed to BTIH, incorrect metadata identity, unavailable layers and selection.
Actual libtorrent2.1.2.0 direct CLI/SDK BTIH downloads match all files and both
identifiers, with72770received/verified bytes. Pure-v2/hybrid-v2/hybrid-v1 reference
regressions pass using the same final artifacts; no relay is used by the direct
BTIH run. Frozen artifacts, dataset and commands are in interoperability-v2.md.

Bounds: hybrid hydration3257504bytes/alignment8 reuses the3587872byte legacy
transfer buffer/alignment8 with explicit phase checks. Magnet workspace9159896,
Live8536, cache232/slot and total Engine19835264bytes are measured; other v2
resolver/data/seeder sizes and runtime reservations are unchanged. Metadata source
size is bounded before hashing, including cache replay. No runtime heap is added.
Audit32exchanges/64acquires/64releases/0occupied/0denied is saved in
io-runtime-audit.json. These are structural reservations, not RSS or browser/JS
allocation control, and establish no performance gain.

Final verification:
- fmt and default build pass. Full Debug graph17/17 passes923/923: root603,
  native ABI18, CLIunit1, integration299, simulation2; other unit target cached.
- ReleaseSafe unit graph9/9 passes622/622. Focused metadata upgrade7/7 and
  metadata/upgrade regressions20/20 pass Debug and Safe, including real TCP,
  missing extensions, wrong hashes, no response/deadline and cancellation.
- SDK28/28 passes93Bun/6Node plus16actual network runner combinations. Dedicated
  new hybrid Bun/Node runs pass before the final full SDK graph as well.
- TS native checker296files plus67type fixtures and lint84files pass.
- Hydration fuzz10125runs/125retained cases,606reported coverage points; an
  additional10000deterministic mutations passed. This is bounded evidence, not
  exhaustive coverage or a formal safety claim.

Initial failures are retained: a test used the wrong hostile-fixture magnet URI
(fixed), a partial-v2 legacy CLI error changed unexpectedly (compatibility guard
restored), ReleaseSafe compilation once failed NoSpaceLeft (final rerun passed),
and real libtorrent handshake upgrade exposed the production defect above.
Cold generated-cache originals were losslessly archived only after SHA256/mode/
link verification. Restorable manifests1793470362064039000(saved1257439232bytes),
1793470833929140000(saved1106829312) and1793470953352033000(saved1019916288) are
under .zig-cache/cold_archive; source/user data are unchanged.

Evidence: /tmp/zt-btih-{test,safe,sdk}-final.log,
/tmp/zt-btih-{types,lint}-final.log, /tmp/zt-btih-hydrate-fuzz.log,
/tmp/zt-btih-audit.json and /tmp/zt-btih-interop-{final,upgrade}.log.
All launched processes and native agents have been collected. No Tofu/CI or
external Bun/dispatch/node_async files changed here; no publishing or commits.
The full goal remains open: lower hash service, broader v2 scheduling/selection/
recovery/upload, dual swarm announcements, native/browser WebRTC and signaling,
external Bun FFI restoration, Tofu validation and equal-condition benchmarks.
No complete engine replacement/readiness or measured speed advantage is claimed.

## Seeder BEP52 leaf/intermediate hash service

The native v2/hybrid seeder now serves all valid hash-tree layers, rather than
only the metadata piece layer. peer/hash_service.respond_with_reader borrows a
verified whole-piece reader; Source maps file/local indices to confined packed
disk storage, reauthenticates SHA256 and hybrid SHA1, and checks the session
deadline before/after each read. A flat local tree yields leaves/intermediate
nodes; complete metadata supplies upper siblings. Files shorter than a piece
use their actual tree height, short blocks hash only real bytes and missing
leaves use zero hashes. No physical hybrid padding enters the v2 tree.

Metadata-only respond remains available for downloads: upper layers and known
padding can be answered without data, unavailable lower nodes receive reject23.
Only HashUnavailable becomes a protocol rejection. Bad root/range/over-cap syntax
is handled explicitly; corruption, disk errors, cancellation and deadline errors
propagate. Complete response generation precedes the network write, preventing
partial proofs after disk failure. Corrupted disk stops seeding, while peer
syntax/quota failures remain isolated. Identical roots/geometry select one file;
conflicting geometry is rejected. No permissive new ABI or SDK option was added.

Bounds: cache4104bytes (128hash slots plus tag), upper reducer544bytes,
512base hashes/50wire proof layers/18037response bytes, at most256piece reads or
256MiB per response at the1MiB cap. The reader and service perform separate
bounded hash passes. Metadata folding/validation each examines at most65536roots.
The existing64request quota, two active peers and session/deadline rules remain.
There is no new Engine/peer workspace or heap allocation. Audit reservations are
unchanged: Engine19835264, seeder3801600, peer1212680bytes; runtime32exchanges,
64acquires/releases,0occupied/denied. Structural budgets exclude JS/bindings/
kernel/browser allocations and do not establish better CPU/throughput/RSS.

Eight module tests cover32file/piece size combinations and every valid base and
aligned range against an independently built flat tree, proof omission, tail
padding, short files, same-piece cache64leaves/1read, padding0reads, absent/
corrupt/truncated/failed readers, duplicate roots, hostile fields and capacities.
The focused target reaches11/11 including imports in Debug and ReleaseSafe.
A real Source reader test covers local/global mapping, mutation and deadline.

New independent Node clients compare exact received hash lists and reconstruct
the root from the received bytes. CLI/SDK exercise pure-v2/hybrid, every layer,
nonzero index, padded tail, up to512hashes on an8MiB+1dataset, unknown roots,
invalid syntax and quota64. A mandatory-rule regression serves a16KiB data chunk
then immediately supplies its leaf proof on that same connection; upload count
is16384 while hash-only responses count0. With two SDK clients, mutation after
listening sends no proof, stops listening, closes both and ends HashMismatch.
Four new Zig integration scenarios prove valid proofs and post-listen corruption
in pure-v2/hybrid. No Python tests or Tofu/CI changes were introduced.

Final validation:
- Required fmt/build pass. Full Debug graph17/17 passes934/934: root610,
  nativeABI18, CLIunit1, integration303, simulation2; another unit target cached.
- ReleaseSafe unit graph9/9 passes629/629. Focused v2 network graph5/5 passes49/49
  with a newly compiled ReleaseSafe CLI/harness, including all four new scenarios.
- SDK30/30 steps pass93Bun/6Node tests plus18network runner combinations. Final
  dedicated proof runners, including after-piece, pass under both runtimes against
  final rebuilt native artifacts. Type checker298files plus67fixtures, lint86 pass.
- Hash-service fuzz10014runs/14retained cases,250reported coverage points passes;
  no exhaustive coverage or formal safety claim is made.
- All four frozen libtorrent2.1.2.0 modes pass on the final same CLI/addon artifacts.
  The new Node tree checker proves leaf behavior; libtorrent transfer regression
  alone does not establish that specific coverage. Dataset/artifact hashes and
  commands remain in interoperability-v2.md.

Evidence: /tmp/zt-lower-{test,safe,sdk}-final.log,
/tmp/zt-hash-network-safe.log, /tmp/zt-lower-{types,lint}.log,
/tmp/zt-lower-fuzz.log, /tmp/zt-lower-audit.json,
/tmp/zt-lower-{pure,btih,v1,v2,bun,node}-final.log. All handles and native agents
are complete. Verified cold-cache archival saved1026617344 and980873216allocated
bytes under restorable manifests1793471254675811000 and1793471370935917000.
Only generated cache originals were replaced after verification; source/user
files were not removed. No publishing, commits or external SDK-owner edits.

The full goal stays active: v2 data upload while downloading and corresponding
lower-node availability, broader scheduling/selection/recovery, automatic
seeding transitions, simultaneous dual-swarm announcements, native/browser
WebRTC/signaling, external Bun FFI restoration, Tofu integration and reproducible
fair benchmarks remain. This milestone closes seeder leaf proofs only and does
not claim complete BEP52 conformance or readiness to replace all of Tofu.

## Verified bidirectional v2 downloads without another piece buffer

Native v2 and hybrid downloads now share verified data and lower Merkle proofs
on their existing outbound TCP connection. They send an MSB-first resume bitfield
as their first message and HAVE only after complete integrity validation and a
successful write. A failed hybrid SHA1 emits no HAVE/write even with correct
SHA256. Remote interest/choke controls upload independently of download state.
The accepted handshake mode survives SHA256-to-SHA1 fallback: v2 refusals use16,
legacy SHA1 without Fast negotiation uses choke/ignore. No unsupported Fast
extension is advertised. Data reception retains strict real-file bounds; upload
request/cancel validation separately permits declared hybrid virtual padding.

The new storage/v2_verified.zig scanner reads one piece in16KiB chunks, captures
the outgoing requested bytes during that scan and builds a128hash flat tree.
It validates the complete root and hybrid SHA1 including virtual zeros, then
returns the capture without rereading. Failed IO/integrity/deadline/cancellation
invalidates capture/hash/tree outputs. Public layout helpers centralize the
expected piece root and logical upload extent, also reused by the seeder.
Small file height, partial blocks and actual vs virtual data remain distinct.
The existing1MiB piece buffer can retain unfinished download blocks throughout.

The generic hash service additionally accepts streamed leaf callbacks and checks
returned real count, zero padding and reconstructed root. Transfer checks its
verified bitmap before requesting a scan, so unavailable data yields23 before
IO while known metadata upper nodes remain usable. Leaf hashes immediately after
a served chunk are tested on the same connection. No opaque new SDK command,
ABI schema, public metadata shape or JS backend edit was needed. Native uploaded
counters include actual data and virtual zeros, excluding controls/hash proofs.

Bounds remain explicit: one synchronous uploaded frame at a time,64costly block
reads per connection, then protocol-specific refusals while our download keeps
running. Hash requests retain a separate64request/512hash limit. The scanner
uses16384local bytes,4104byte Tree and fixed digest state; each scan reads at most
64blocks for a1MiB piece and checks deadline/cancel between IO and verification.
It cannot preempt a filesystem call blocked in the kernel. Outgoing bytes use the
existing18037byte frame after its13byte header, with manual encoding avoiding
alias-copy assumptions. There is no new heap, persistent upload queue, worker
or Engine workspace. Audit still measures Engine19835264, v2download1102832,
v2seeder3801600bytes and32exchanges/64acquires/releases/0occupied/0denied.
Fixed worker stacks and JS/bindings/browser/kernel allocations remain separate;
repeated full-piece scans can cost CPU/IO and imply no performance advantage.

Tests exercise18file/piece size combinations, capture across16KiB boundaries,
packed file gaps, short roots, SHA1 padding and mismatch, copied-output stability,
mutation/truncation, reopen/resume and hostile inputs/deadlines. Scan8/8 and
layout8/8 pass Debug and ReleaseSafe. Transfer+Engine targeted46/46 pass both
modes; parent hash-provider tests additionally cover incorrect leaf count,
padding, root, missing data and cancellation, with12/12 focused tests passing.
A fuzz campaign mutates byte-vs-leaf providers and hostile requests:
10030runs/17retained cases,309reported coverage points, without exhaustive or
formal-safety claims.

Independent Node peers test fresh/resumed pure-v2/hybrid transfers. They insert a
block of the next piece before requesting a verified upload, then prove the final
files remain exact. They check initial bitfield/HAVE ordering, data and leaf proof
responses, unverified refusals, request overflow, interest/choke/cancel, file gaps/
padding, mutation after HAVE and incorrect SHA1 with valid SHA256. Uploaded counts
are16384pure/32768hybrid, received105538fresh/72770resumed, verified105538.
Additional quota scenarios send64successful one-byte uploads, check exact65th
and66th rejections across a renewed interest, then finish download with upload64.
Seven new Zig CLI subprocess tests cover fresh/resume/corrupt pure/hybrid and
bad hybrid SHA1 through the same independent peer. No Python tests were added.

The initial parent CLI harness left a piped stdin attached after successful reap,
causing std.Child.kill's internal invariant to fail. Explicit stdin closure in
its teardown fixed all seven cases; no production behavior was weakened. Initial
focused transfer tests also exposed old fixtures with undefined torrent state and
an interested-first assumption; those were updated to enforce the new bitfield/
HAVE contract and reject choked requests before touching unavailable metadata.
The first full SDK graph exposed a real race in btih_metadata_only fixture
shutdown: native hydration could reconnect before Node processed metadata EOF.
The listener now closes before sending the BEP9 body, retaining the original
one-connection cap and forcing deterministic missing-source fallback. Three Node
and one Bun repetition pass, without increasing the cap or changing production.

The new quota-only fixture initially waited for an unchoke after renewed interest.
That expectation was wrong: an exhausted peer intentionally remains choked. The
fixture now sends NI/I/another request in order without expecting an unchoke,
then proves reject16 and successful continued download. Both runtime repetitions
pass9upload scenarios each; no production quota was relaxed. The interim SDK
quota graph failure is retained in /tmp/zt-v2-upload-sdk-quota-final.log; a final
full rerun follows that test correction.

Zig verification is complete on the final source: required fmt/build pass;
Debug graph17/17 passes953/953 (root622, nativeABI18, CLIunit1, integration310,
simulation2; another unit target cached). ReleaseSafe unit9/9 passes641/641.
ReleaseSafe CLI/harness v2 network5/5 passes56/56, including all seven new cases.
Final root testing was rerun after a formatting-only provider refactor and still
passes953/953. Evidence: /tmp/zt-v2-upload-test-verified.log,
/tmp/zt-v2-upload-safe-final.log, /tmp/zt-v2-upload-network-safe.log,
/tmp/zt-v2-upload-cli-verified.log and /tmp/zt-v2-upload-artifacts-verified.log.

The four frozen libtorrent2.1.2.0 modes (pure-v2, hybrid-v2, hybrid-v1 and BTIH-only)
pass against the final same CLI/addon artifacts. New upload behavior is proved by
independent overlap/counter/proof peers, not inferred from reference downloads.
Artifact/dataset references remain in interoperability-v2.md. Native checker302
files plus67type fixtures and lint90 pass. No dependency, Tofu/CI or external
Bun/dispatch/node_async changes, publishing or commits were made here.

Cold generated-cache originals were losslessly archived only after content/mode/
link verification. Restorable manifests1793472178429017000(saved1269854208bytes)
and1793472643234394000(saved1222590464bytes) remain under .zig-cache/cold_archive.
No source/user data was removed. All native agents completed their assigned work.

The full objective remains active. Persistent automatic download-to-seed
transition, broader v2 swarm scheduling/recovery/PEX and dynamic selection,
simultaneous dual-swarm discovery, native/browser WebRTC/signaling, external Bun
FFI restoration, complete Tofu migration and fair reproducible final benchmarks
remain open. No full BEP52 support or readiness to replace all Tofu is claimed.

Final SDK quota graph32/32 passes93Bun/6Node tests plus20real network runner
combinations, including all9bidirectional scenarios per runtime and the corrected
BTIH fallback race. Evidence: /tmp/zt-v2-upload-sdk-final-checked.log;
/tmp/zt-v2-upload-{types,lint}-final.log preserve final static checks. All launched
parent/agent handles are collected; no test/reference subprocess remains.

## Initial v2/hybrid file selection with preserved magnet index namespaces

Native v2 and hybrid transfers now support fixed initial selection through
SDK StartV2Options.selected_files and magnet so. Only chosen paths are opened,
created, scanned, synced or closed. Full catalogue offsets remain intact without
a sidecar because v2 pieces belong to individual files. A preflight rejects reads
or writes crossing an omitted range before partial mutation or use of an unopened
handle. V1 keeps its default sidecar behavior for crossing pieces, and every
metadata path/collision is still validated before output IO. Excluded existing
symlinks are not probed; malformed excluded paths are rejected as metadata.

The pure selection plan validates bounded geometry/sums/root spans without
requiring missing external layers. Resolver validates selection after raw-info
authentication and private policy, before layer/output IO, and publishes selected
known totals for lifecycle left while hydrating. Complete metadata/layers remain
authenticated and the catalogue stays full. Progress totals/piece_count are
selected, verified bits remain only true pieces, and scheduler/resume/completion
filter the mask rather than setting fake bits for omitted pieces. Empty selection
or only-empty files performs storage sync without a data connection. Range read/
priority rejects FileNotSelected and retains the16MiB same-file lookahead. Cache
replay/resume retains the mask, source namespace and selected known left.

A standards/source check caught an index ambiguity before release: SDK indices
are real catalogue files but BTIH hybrid BEP53 indices include v1 padding entries.
The parser now retains a nullable original v1 index per v2 File plus total legacy
entry count. Source selection carries a v1-origin flag (still16byte Files record).
BTIH/dual links map through the original list, including valid padding-only
selection as no real files; BTMH-only links use canonical real-file order, an
explicit v2 extension beyond the BTIH-only BEP53 text. Direct SDK selection stays
real catalogue indices. A native query using installed libtorrent2.1.2.0 confirms
0a/1padding/2c/3empty. Actual CLI/SDK BTIH and dual so2 transfers from libtorrent
retrieve40001c bytes only, with full metadata and a/empty/sidecar absent. V1/URI
indices remain0..63; later real hybrid files may require explicit SDK selection.
Existing-torrent merge/dynamic selection are explicitly not implemented yet.

The48byte ZTE1 operation15 command stays the same length. Resume uses flagbit0,
explicit selection flagbit1, reserved16..24 hold a checked losslessu64 mask.
Absent selection retains zero reserved bytes and old byte layout; unknown flags
or masked bytes without their flag are rejected. SDK getters are captured in a
bounded64index loop, duplicates are idempotent and bit63 is exact; source bytes
are revalidated after hostile option/index getters. Detached/shared/oversized
source rules remain intact. Existing numeric errors and metadata envelopes are
unchanged; older native backends reject the new flag rather than selecting all.

Proof service now filters available selected providers without skipping duplicate
root geometry validation. Transfer can use another selected verified copy of the
same root/length/piece count when the first file is omitted or incomplete. It
never reads an omitted copy, still validates count/padding/root and scanner SHA1,
and does not announce fake verified data. A real filesystem unit proves an absent
first copy and verified second copy work while the receive buffer stays intact.
Independent gated Node peers additionally request an excluded upload and require
exact reject16 before allowing the selected download to finish.

Bounds: no new heap, wanted bitmap, persistent queue, worker or Engine reservation.
Engine19835264, union9159896, Live8536 and hybrid cache232bytes remain unchanged.
Retained legacy indices grow the resolver512bytes to6382328, v2 driver8633424;
hybrid hydration3258016/alignment8 fits the3587872/alignment8 overlay. Native
files64/pieces65536/piece16KiB..1MiB/source1MiB/path4096spans limits remain. Parser
file capacity4096 is preserved. I/O pool audit still records32exchanges,
64acquires/releases and0occupied/denied. These are structural budgets, not RSS or
JS/browser/kernel allocation control; extra selection/preflight work has no
measured performance advantage.

Verification:
- Required fmt/build pass; Debug graph17/17 passes984/984: root643, ABI19,
  CLIunit1, integration319, simulation2; another unit target cached.
- ReleaseSafe unit9/9 passes663/663. ReleaseSafe CLI/harness v2 network5/5 passes
  65/65, including9new selection scenarios. Targeted Engine/session tests68/68,
  selection mapping18/18 and storage/selection baseline32/32 pass Debug/Safe.
- SDK34/34 steps pass95Bun/6Node unit tests and22network runner combinations.
  New fixtures cover all routes/namespaces, direct masks, empty/padding-only,
  full metadata ownership, excluded errors/paths, real wire indices/HAVEs,
  offline/partial/cached pause/resume and tracker selected left40001. Existing
  hybrid so0 negative became a strict successful selected-a test.
- Native TS checker308files plus67type fixtures, lint96files pass. Focused codec
  tests check backward flags, empty/duplicate/bit63 masks and hostile getters.
- Selection fuzz10032runs/32retained cases,120reported coverage points, including
  malformed geometry/origins/maps. No exhaustive/formal-safety claim is made.
- Frozen libtorrent2.1.2.0 all-file pure-v2/hybrid-v2/hybrid-v1/BTIH regressions
  pass, plus actual BTIH and dual selected transfers. The standalone native index
  query and its sources/artifact hashes are recorded in interoperability-v2.md.

Interim issues are retained rather than hidden: one parser test expected3legacy
entries while its fixture includes an empty fourth entry (assertion fixed);
old SDK fixture peer.requests was a count3, not a request-index list (strict count
assertion corrected, new peers independently check every index); a full SDK run
started during an unfinished excluded-upload probe saw an intermediate missing
counter serialized as null (final frozen fixture initialized counter0 and both
runtimes require1). The final full SDK rerun passes. Root has no lint script;
actual SDK check/lint were run in sdk. Codec formatting/rules were corrected in
owned files only; no broad formatter touched protected external SDK sources.

Evidence: /tmp/zt-v2-selection-test-final.log,
/tmp/zt-v2-selection-{safe-final,network-safe,sdk-checked}.log,
/tmp/zt-v2-selection-{types,lint}-final.log,
/tmp/zt-v2-selection-fuzz.log, /tmp/zt-v2-selection-audit-final.json,
/tmp/zt-v2-selection-reference.json and
/tmp/zt-v2-selection-{selected,selected-dual,pure,btih,v1,v2}-interop.log.
All processes/agents are collected. Restorable verified generated-cache archives
saved1263144960/1259991040/1155047424allocated bytes under manifests
1793473754216929000/1793474326236791000/1793474523963706000 in
.zig-cache/cold_archive. Source/user data was not removed, no publishing/commits
were made, and Tofu/CI plus external Bun/dispatch/node_async ownership is preserved.

The full goal remains active: dynamic selection/priority classes and existing-
torrent merge, broader v2 swarm recovery/PEX/scheduling, automatic persistent
seeding transition, simultaneous dual-swarm announcements, native/browser
WebRTC/signaling, restored external Bun FFI, complete Tofu integration and fair
reproducible final benchmarks remain. No full BEP52/BEP53 or Tofu readiness claim.


## Portable v1 browser download over real WebRTC

The browser target now downloads complete v1 metainfo over an application-negotiated,
reliable ordered RTCDataChannel. This is executable transfer code, not an inspector stub.
`peer/download_machine.zig` shares bounded request/assembly logic with the explicit native
TCP download path. `session/browser_download.zig` owns portable framing, handshake,
integrity, counters, deadlines and acknowledged output/store/flush actions. The browser
adapter supplies only clock, DataChannel and asynchronous caller storage. Native swarm/v2
orchestration is not claimed to have been replaced by this portable machine.

One WASM instance admits one torrent/peer, source1MiB,64files,4096path components,
65536pieces,1MiBpiece and8pending requests. Parser nodes and transfer buffers reuse startup
scratch. WASM remains exactly16MiB initial=max, without imports or heap growth. Browser
Workspace4228096bytes +Session312 +ABI arrays99928 =4328336 component bytes on wasm32,
excluding small globals/padding and separate inspector globals. JS ingress is bounded to
262144payload bytes/32chunks; outgoing bufferedAmount submission high262144/low65536;
one store operation and64pump turns. Browser/JS/storage internals remain separate budgets.

The adapter copies source/peer identity before async compilation, decodes metadata into
owned frozen JS values and borrows verified Zig piece memory until the write Promise
settles. Cancellation does not overwrite that borrow. Final success requires flush ACK.
Review fixed EOF during final write/HAVE and preserved catalogue totals after failure.
Shared byte validation now invokes captured TypedArray intrinsics rather than overrideable
own buffer/length/subarray properties;6hostile tests pass. Consumers that subsequently
reread overrideable properties outside this browser path were not broadly refactored here.
Three queue tests cover byte/count saturation, ring reuse, partial consumption, invalid
payloads/detachment and state preservation after rejection. Error codes243–254 append
browser failures without renumbering existing ABI values.

`zig build sdk` now emits sdk/dist/browser.js and ./wasm has a browser conditional export.
The public declarations and isolated no-runtime-types consumer compile. Native dispatch,
external Bun FFI/Nodeasync files, Tofu and CI ownership remain untouched. Direct browser
create_wasm_download is intentionally distinct from native create_engine.

Final checks:

- fmt and native build pass; Debug17/17steps,1011/1011tests.
- ReleaseSafe unit9/9steps,690/690tests.
- SDK34/34steps,104Bun/6Node tests plus22native network runner combinations.
- Typecheck321files +68isolated consumer fixtures; lint109files.
- Actual browser target12/12steps: transport/memory probe then13download/error scenarios,
  Helium0.20.2.1/Chromium156.0.8078.73, independent local RTC peer,99019payload bytes,
  four files/four pieces. Includes write/flush gates, failures with original cause identity,
  corruption, oversized frame, timeout, cancellation with borrowed/committed bytes,
  final-write EOF and early close. WASM grow(1) rejects with memory unchanged.
- Native shared machine fuzz15320runs,610/22260instrumented points; browser framing/state
  fuzz10020runs,449/22039points,13retained corpus files. No crashes. These percentages
  describe instrumented native test binaries, not module line coverage. Browser core also
  has a deterministic10000mutation corpus.

See browser-download.md for executable API, ownership, limits, test commands, target-specific
budgets and reference SHA256 values. Local evidence: /tmp/zt-browser-eof-{native,test,safe}.log,
/tmp/zt-browser-sdk-complete.log, /tmp/zt-browser-real-final.log,
/tmp/zt-browser-{check,lint}-complete.log, /tmp/zt-browser-machine-fuzz.log.
All owned processes/agents were collected. Verified restorable generated-cache archives
saved1259900928/1244520448/980787200allocated bytes under cold_archive manifests
1793475984116626000/1793477011561360000/1793477555907285000; no source/user data removed.
No publishing or commits. No comparative performance gain claimed.

The complete goal remains active. Browser magnets, signaling/discovery, seeding, v2/hybrid,
resume/selection/prioritized reads, native WebRTC/uTP, broader v2 swarm behavior, automatic
seeding transitions, external Bun FFI restoration, Tofu readiness and final fair benchmarks
are still outstanding. Independent RTC transfer is not full WebTorrent interoperability.


## WebTorrent signaling and historical client interoperability

The browser SDK now has create_webtorrent_download with complete v1 metainfo, explicit
WS/WSS tracker URL, caller storage and an optional bounded ICE server list. The Zig
tracker/json+websocket modules implement strict flat JSON parsing, binary identities,
announce/status encoding and matching SDP replies, without allocation or recursion.
The WASM signal workspace and JS wrapper are actually used by the transport, not stubs.
Browser APIs provide WebSocket/ICE/DTLS/SCTP; protocol JSON stays in Zig. A matching
private flag export rejects private metainfo before PC/WS creation until authenticated
tracker authorization can be preserved. Browser v2/hybrid/magnets are not implied.

The factory installs the data driver before signaling, shares its existing fixed16MiB
WASM instance and creates exactly one PC/WS/DC. One outgoing offer, no reconnect/new-peer
rounds. Tracker updates continue during download/storage; completed then stopped are
submitted only after flushACK. Loss of WS beforeRTCready is fatal; loss afterward leaves
data transfer active with independent frozen tracker_error diagnostics. Cleanup always
runs even when a lifecycle announce fails. No hidden public STUN/TURN endpoint is used.

Independent real browser8cases pass against official bittorrent-tracker11.2.3 pinned at
33fbbc5b9d529650884b1a836dbe1948b56d66a4, with sourceSHA checks and an isolated Node server.
Hostile injections are separate from that official reference proof. Tests count native
constructor resources and retain original storage failure causes. Existing13direct RTC
scenarios still pass, including final-write EOF, cancellation and flush gating.

The actual historical Tofu reference, official WebTorrent3.0.21, now seeds99019exact bytes
through the same tracker into our SDK in Helium. The package's standalone ESM bundle and
MIT license were verified/extracted to/tmp only, without installation/scripts/projectdeps.
The reference's generated v1 infohash is ecb0556d96887b2e85536d591530b7bbcaed7d13, four pieces
of32768bytes with a short tail. The test holds flush, observes a real periodic update,
then verifies explicit completed/stopped with exact SDK counters afterACK. WebTorrent's
payload Wire.uploaded99019 differs from its torrent wire counter99194; both are published
separately. Reference destroy and SDK close2x close both clients'2PC/2WS and the createdDC.

Final production verification for this milestone:

- fmt/native build pass; Debug17/17steps,1025/1025tests.
- ReleaseSafe unit9/9steps,704/704tests.
- Combined SDK+browser+official tracker+official client graph41/41steps:108Bun/6Node tests,
  22native network runner combinations,13directRTC+8tracker+1referenceclient scenarios.
- Typecheck333files+68isolated consumer fixtures; lint121files.
- JSON fuzz10316runs/154of21943instrumented points, tracker reply fuzz10283runs/173of22449,
  no crashes; these points belong to whole native test binaries, not line coverage.
- Native CLI/addon symbol inspection finds no browser/signal exports; the new WASM-only
  workspaces are not silently added to their runtime module footprint. WASM remains16MiB.

See webtorrent-signaling.md for exact API, schemas, platform limits, all pinned SHA values,
commands and reference/license provenance. Current evidence:
/tmp/zt-webtorrent-private-{native,debug,safe}.log,
/tmp/zt-webtorrent-final-sdk-all.log, /tmp/zt-webtorrent-final-{typecheck,lint}.log,
/tmp/zt-webtorrent-fuzz-first.log. Verified restorable generated-cache archives saved
1231294464/1251860480allocated bytes under manifests1793478654413323000 and
1793479265601102000. No source/user data removed, no publishing/commits, no Tofu/CI or
externally owned Bun/dispatch/node_async changes. All verification process handles are
collected; the next read-only BEP9 design study starts after this milestone.

The complete goal stays active: browser magnets/BEP9, seeding/v2/resume/selection/streaming,
repeated peer discovery and incoming-offer service, private browser tracker authorization,
native WebRTC/uTP, broader native v2 swarm behavior, automatic seeding transitions,
external Bun FFI restoration, Tofu readiness and final fair benchmark comparisons remain.
This establishes the tested v1 path, not complete WebTorrent/BEP compliance or a speed gain.

## Browser BTIH magnets and authenticated BEP9 storage preparation

The WASM path now resolves strict BTIH magnets on its existing WebRTC connection.
peer/metadata_machine uses one pending request, fixed buffers, negotiated extension IDs,
SHA1 authentication and canonical validation before publishing metadata. The browser
factory waits for application create_storage after authentication, before file requests.
AbortSignal cancels even while that callback is pending; its late result only releases
state and cannot restart a transfer. Embedded tr/dn are informational; the caller selects
one explicit tracker. Unsupported source/selection/v2/hybrid parameters fail explicitly.

Tracker announces omit left while payload size is unknown rather than claiming a seed
or inventing a count. Authenticated totals then replace it. Actual WebTorrent3.0.21
supplies metadata and99019 payload bytes in one connection; an independent abort-during-
preparation case proves no file data starts. The complete-metainfo reference still passes.

Recorded checkpoint: Debug1047/1047, ReleaseSafe units726/726, combined SDK43/43steps,
112Bun/6Node tests and22native runner combinations,13directRTC+8tracker+1client+2magnet
cases. Typecheck336+68fixtures and lint124files pass. Actual metadata/browser/tracker
fuzz campaigns5070/5107/5126executions finish without crashes; their instrumented points
are whole-test-binary observations, not module line coverage. Exact API, memory limits,
reference identities, artifact hashes and commands are in browser-magnets.md.

This checkpoint predates the browser-seeding changes below. It does not claim browser
v2, resume, prioritized streaming, native transport parity, Bun FFI restoration or Tofu
readiness. The externally owned integration, dispatch and async binding files remain
untouched; the full goal stays active.

## Browser seeding through a WebTorrent WebSocket tracker

The separate create_webtorrent_seed API now verifies a complete public v1 source before
opening its tracker. The application supplies asynchronous positional reads into one
borrowed piece buffer. Every startup piece and each cache miss is SHA1-checked before
payload is exposed. The Zig engine serves BEP9 and file blocks on the same connection;
the JS adapter only supplies browser networking, scheduling and storage. Registration
waits for a real tracker reply. Seeds announce left0/downloaded0 and never completed.

Actual historical WebTorrent3.0.21 downloads the99019-byte four-file fixture, including
metadata, through official bittorrent-tracker11.2.3. Four real cases pass: complete
transfer, corrupted startup data before network creation, corruption on a cold read
after initial verification, and cancellation during a pending read. Eight source reads
are observed for the successful case: four initial checks plus four cold upload reads.
No payload leaves in the corruption/cancel cases. This is correctness evidence, not a
throughput benchmark or full WebTorrent parity.

An independent review reproduced a real EOF defect: queued JS bytes were cleared before
Zig saw them during a suspended read. The fix drains them through bounded end_feed framing
without touching pending read/output memory or restarting requests. A two-byte truncated
frame now returns TruncatedFrame. Complete queued frames permit clean peer EOF; late ACKs
only release the borrow. Permanent real-WASM tests and seeded read/output fuzz cover this.
WebTorrent's user-initiated SCTP abort cause12 is treated as EOF, still with framing
validation; other transport errors remain failures. Deferred first bitfield is accepted
only after actual BEP9 exchange, before inventory/data traffic, with duplicate rejection.

Completed verification before the final test-only fuzz replay additions: fmt/build,
Debug1069/1069 and ReleaseSafe units748/748. The final combined graph45/45steps passes:
120Bun/6Node tests,22native network runner combinations,13directRTC+8tracker+1historical
client+2magnet+4seed cases. Final typecheck351+69consumer fixtures and lint139files pass.
Seed fuzz9981runs/49unique,1032of23420instrumented points; responder5169/169unique,
300of23161points,6/6steps28/28tests, no crashes. Counts describe native test binaries,
not source-line coverage. Deterministic EOF replay additions are also tested separately.

WASM remains fixed16MiB with no imports and rejects memory.grow(1). Seeding workspace is
4285448bytes, WASM32 Session408, binding byte arrays99928, subtotal4385784 excluding
padding/globals and the other linked workspaces. JS queues, objects and browser transport
memory are separate; browser-internal allocation is not controlled. One peer total, one
verified-piece cache, one tracker, a60-second maximum session and public v1-only admission
are deliberate current bounds, not final production capacity. No automatic download-to-
seed transition, resume, browser selection or v2 support is implied.

Artifact SHA256: zig-out/lib/zigtorrent.wasm
936e6a5b0baa6e3fe3706d3eb5aea688d2b1e801d9cf259118ef5cd33e91e032;
sdk/dist/browser.js
300c2e4da2165aabc554aae3bf485bcfe443d6500c0515a36162a44b0915f261.
Evidence: /tmp/zt-browser-seed-{sdk-all,fuzz-final,check-final,lint-final}.log;
previous full Debug/Safe: /tmp/zt-browser-seed-{debug-full,safe-full}.log. Final full
reruns after the test-only replay change are recorded below when collected.

The total goal remains active. External Bun FFI restoration and Tofu integration stay
with their owners; Tofu is not declared ready, libtorrent is not removed here. No
publication, commits, dependency additions or source/data deletions. A verified restorable
generated-cache archive recovered1293766656allocated bytes under manifest
1793485184454105000; original source/user data were not involved.

Final full Debug rerun after the deterministic EOF fuzz replay additions also passes
17/17steps,1069/1069tests; evidence /tmp/zt-browser-seed-debug-final.log. No production
change separates this run from the successful combined real-browser graph.
Final ReleaseSafe unit rerun also passes9/9steps,748/748tests after those replay additions;
evidence /tmp/zt-browser-seed-safe-final.log. All parent verification handles are collected.
The read-only native study identifies automatic download-to-seeding as the next gap:
current complete downloads retain verified read access but stop their swarm workers.
Transition must preserve backing storage/catalogue lifetimes across workspace reuse and
must keep done strictly after flush. No unsafe start_seed shortcut has been introduced.

## Native v1 automatic seeding after flush

Engine.Start and SDK DownloadOptions now accept opt-in seed_after_download. Complete v1
transfers retain the same handle, catalogue, file descriptors and payload counters after
successful flush. The worker stays cancellable while public state becomes complete;
phase/mode identify active seeding separately. Two concurrent clients per slot reuse the
existing verified seeder. Offline resume revalidates retained storage without metadata
resolution, reopening files or resetting counters. Renamed-source, corrupted-source and
bind-failure cases are covered. v2/hybrid and partial-selection requests fail explicitly;
a full explicit so selection is admitted.

Download tracker futures are joined before completed/stopped and seed started. The first
handoff preserves peer_id/key but binds a separate port and announces it. The original
magnet supplies tracker URLs: raw info contains no announce list. Seed UDP/HTTP options
retain actual received payload instead of resetting downloaded to zero. Pause stops this
network session; resume uses a new identity and retains data/counters. Manual seed APIs
keep their old downloaded-zero behavior.

Real Node and Bun fixtures pass two simultaneous slots, BEP9, two upload clients, verified
reads, origin removal, offline pause/resume and shutdown with open clients. Eight separate
tracker cases cover UDP/HTTP crossed with pause/close under both runtimes, a held completed
ACK, exact40001-byte upload, identity/key/port and stopped counters. Initial upload is zero
in this fixture; no nonzero pre-handoff upload proof is claimed. An initial test fixture
incorrectly supplied x.pe while waiting for a fallback tracker refresh: both runners failed
without that tracker yet being consulted. Tracker-only discovery fixes the test setup;
production was not changed to suppress the assertion. The final full graph passes.

Final verification: fmt/build; Debug17/17steps1079/1079tests; ReleaseSafe units9/9steps758/758.
Combined SDK/browser graph49/49steps:123Bun/6Node tests,26native runner combinations and
28browser/reference cases. Typecheck357files+69isolated fixtures and lint145files pass.
ABI fuzz5055runs/19unique,227of23882instrumented native-test-binary points, no crashes.
Static review finds no further demonstrated lifetime/publication/stop/reuse defect.
Every parent verification handle and all delivery/review child processes are collected.

Engine measured27436544bytes, up7601280 from19835264: two distinct3800576-byte seed
workspaces plus128bytes of fields/alignment. This fixed reservation regression is explicit,
even for an Engine not using the option. It is not RSS or allocation tracing, and no speed
improvement is claimed. Request/result/bridge budgets stay unchanged. See native-auto-seeding.md
for the API, exact op16 header, admission, lifecycle, tests and remaining TLS/DHT combo gaps.

Final artifact SHA256:
- Node addon97d29b0dd19b0081b301e91d7f90768fd7bf6fe92a644c2795a1c06fb2a01ca7
- WASMf11e98ac6c242ad33cfe21a3257b6f78e74bb41e77e4a55d0f4bbc7c38d5d030
- browser bundle044c0dd5de21ba6212210fa42bd908c3f644dc39690169a3beed2f422688a74f

Evidence /tmp/zt-auto-seed-debug-final.log, safe-final.log, sdk-verified.log,
check-verified.log, lint-verified.log and abi-fuzz-final.log share the zt-auto-seed prefix.
Verified restorable generated-cache manifests1793485852450694000 and1793486238203557000
recover1203085312/1296351232allocated bytes; source/user data are untouched.
No publication, commit, Tofu/CI edit or externally owned Bun/dispatch/node_async edit.

The full goal remains active. The next read-only study confirms v2 auto-seeding can reuse
one tagged v1/v2 scratch reservation with only2064additional bytes across both slots, while
keeping all catalogue/layer/storage memory outside it. It must preserve the actual discovery
namespace and join discovery/tracker futures before handoff. No v2 automatic-seed support
is declared at this checkpoint. External Bun FFI, Tofu migration and final fair benchmarks
remain pending, alongside the exact protocol/platform limitations in the matrix.

## Native automatic seeding for v2 and hybrids, 1 November 2026

The same opt-in option now covers direct pure-v2/hybrid metainfo and btmh, dual and
BTIH-resolved hybrid magnets. It retains verified catalogue, layers and open storage,
serves metadata/data/hash proofs after flush, and resumes offline on the same handle.
Real Node and Bun runners each pass six positive routes plus six partial-selection
refusals before layer retrieval or output. SHA1 peers receive authenticated virtual
padding; SHA256 peers obtain leaf/intermediate/post-chunk proofs. Two held clients,
verified SDK reads, pause/remove/close and preserved nonzero upload counters pass.

The discovery namespace remains route-specific: SHA256 prefix for direct/btmh/dual,
original SHA1 for BTIH hybrid. Accepting both handshakes does not mean announcing both
swarms. Tracker futures are canceled/joined before their stop/reset and seed handoff.
The new shared auto_seed_v2 helper keeps these rules explicit across source drivers.
Private/DHT and full-selection guards precede relevant I/O, including cached paths.

A real worker test found that assigning a giant tagged union copied a3.8MiB temporary
through a256KiB stack and caused Bus error. The replacement uses flat aligned bytes plus
an explicit kind: prepare changes only the discriminator and returns a bounded view.
A regression on an actual requested256KiB thread stack passes; this is stronger evidence
than tests on the larger main-thread stack. The shared reservation is3801608bytes/slot.
Engine is27438656bytes,2112more than the prior v1-only checkpoint; its existing download
union9159896bytes and all borrowed catalogue/layer/storage backing memory remain intact.

Direct v2 auto options include explicit TLS/DHT configuration, rejected without auto.
Operation17 uses a72-byte header; old15/16 layouts remain unchanged. Request capacity
rises136bytes to1069512, adding1088bytes across eight bridge input buffers. Result bound
is unchanged. The SDK obtains actual typed-array lengths from captured intrinsics and
copies directly into its command, preserving validation's old void-return contract and
rejecting detached/shared inputs after caller getters. No intermediate metainfo clone is
introduced. A legacy seed codec test incorrectly equated its old maximum packet size
with the now larger global maximum; it now separately verifies the unchanged1069376-byte
legacy packet and that it fits the new capacity.

Verification is green: fmt/build; Debug graph17/17 reexecutes750main-module+319process
integration tests, with unchanged auxiliary tests cached; ReleaseSafe9/9 reexecutes772
unit/ABI tests. Cache summaries count executed tests, so their aggregate is not directly
comparable to earlier uncached totals. Final SDK/browser graph51/51:125Bun/6Node tests,
28native runner/runtime combinations and28browser/reference scenarios. New test-sdk-unit
passes12/12steps,125Bun+6Node without network fixtures. Typecheck360SDK-project files and
69consumer-project files, lint148files, all pass. ABI fuzz5080runs/39unique reaches
280of24159instrumented whole-native-binary points, with no crash. Static review finds no
further demonstrated lifetime/namespace/publication/stop/input defect.

Fresh full builds initially failed with NoSpaceLeft. Verified lossless archives of only
cold generated caches restored a4.7GiB working margin; the subsequent checks ran in series.
Reserve manifests1793487909688499000/1793487915867542000/1793487922439928000/
1793487929784860000 saved1299456000/1266794496/1118392320/1115316224allocated bytes.
No source/user data removed. The current I/O audit JSON was regenerated from a successful
actual audit run:64task acquires/releases, peak16, zero held/denied, in its fixed TCP-only
scenario. It does not trace auto-seeding/TLS allocations or assert control of host memory.

Final artifact SHA256:
- Node addonf7b3d6e09980b3a425de5fa25e32f9866d351033eba39269ff1b6508d15a85fb
- WASMf11e98ac6c242ad33cfe21a3257b6f78e74bb41e77e4a55d0f4bbc7c38d5d030
- browser bundle14fdeef27d1977b8fa74429f8ff19bb2f8f50f1ba677fc4f95bdbb18e48fe373

Evidence /tmp/zt-v2-auto-seed-debug-verified.log, safe-verified.log, fuzz-verified.log,
sdk-final-clean.log, sdk-unit-fast.log, check-verified.log and lint-verified.log share
that prefix. All delivery/review child jobs and parent verification handles are collected.
See native-auto-seeding.md and the updated matrix for exact admission/platform/test limits.
Tofu, CI, external Bun/dispatch/node_async, publication and dependencies are untouched.

The total goal remains active. A following read-only study identifies the native global
60-second transfer ceiling as the next practical gap. The proposed bounded extension is
u32 milliseconds for only the overall deadline, retaining short per-peer/source/tracker/
DHT limits, safe cancellation and legacy CLI limits. It is not declared implemented here.
Native uTP/WebRTC, complete DHT routing, dynamic file selection, browser v2/automatic
seeding/resume/priority parity, external Bun FFI restoration, Tofu migration and final fair
benchmarks remain outstanding; no full replacement readiness or performance gain claimed.


## Long native download deadlines, 1 November 2026

Native overall timeout_ms now accepts1..4294967295ms across v1/v2/hybrid and their
automatic-seeding download phase. Default30000ms and the short peer/source/tracker/DHT/
seed/browser budgets remain unchanged. CLI admission contracts retain their prior limits.
The pure transfer_deadline module uses checked addition and wide subtraction/minimum;
no ABI layout, Engine reservation or request capacity changes. Direct v2 connect and
handshake share one absolute3000ms deadline, including fragmented trickle input.
Network inactivity afterward is separate from useful-data progress: keepalive/control
traffic can still prolong v2 transfers until their overall deadline; request expiration
and broader peer replacement remain gaps. See native-transfer-timeouts.md.

Real Node and Bun runners each pass five maximum-budget scenarios: exact v1/v2 bytes,
quick pause/close against a held source, and a valid silent v2 peer that receives the
68-byte handshake then fails with Timeout in3003/3005ms. These are functional checks,
not performance benchmarks. SDK unit coverage verifies exact long-budget encoding in
all four layouts while retaining short-operation rejection.

Final verification: fmt/build; Debug17/17steps,1100/1100executed tests; ReleaseSafe9/9,
779/779executed tests. Pure deadline fuzz100002runs/2unique,41of9269instrumented points,
4/4tests, no crash. SDK-only unit graph12/12steps,128Bun/6Node. Combined native/browser/
WebTorrent graph53/53steps,30native runtime/runner combinations and28browser/reference
scenarios. Typecheck363SDK-project+69consumer-project files; lint151files, all pass.
Evidence: /tmp/zt-long-timeout-debug-final.log, safe-final.log, fuzz-final.log,
sdk-unit-first.log, sdk-final-awake.log, check-verified.log and lint-verified.log.

The first full SDK runs found clock-domain timing failures: macOS repeatedly entered
Maintenance Sleep while Date.now continued but Zig .awake did not. A simultaneous clock
sample measured7.014seconds elapsed against0.297seconds awake. Eight focused Node
repetitions and both affected Bun runners passed under process-scoped caffeinate -is.
Native network runners now form two bounded dependency chains, one per runtime.
No deadline assertions were widened. The first awake full graph then exposed a separate
fixture race: listening preceded asynchronous tracker delivery. The tracker test now
waits for the actual observed seed announcement before asserting identity/counters.
The subsequent full53/53graph passes; no persistent host power settings were changed.

Artifact SHA256 at this checkpoint:
- Node addon cea79730bcf2d3cb6b3d78867efe4974485467a58ceaec2a3642bb2cd3be892c
- WASM f11e98ac6c242ad33cfe21a3257b6f78e74bb41e77e4a55d0f4bbc7c38d5d030
- Browser bundle14fdeef27d1977b8fa74429f8ff19bb2f8f50f1ba677fc4f95bdbb18e48fe373

No full Tofu replacement readiness or speed gain claimed. All verification jobs were
collected. The next native transport milestone is independent bounded uTP over UDP,
with official BEP29/libutp references and an installed libtorrent2.1.2 uTP-only oracle.
No new production dependency, Tofu, CI or externally owned SDK file was changed here.

## Bounded native uTP download and seeding, 1 November 2026

The new net/utp feature folder implements the packet codec, reliable client/passive
connection, delay/loss congestion controller and native UDP stream adapter. Explicit
fetch-utp/resume-utp/seed-utp commands transfer real full-v1 single/multi-file data through
the existing authenticated piece/storage handlers. The read-only seeder also reuses BEP9.
CLI metadata parsing and allocations happen at startup; session deadlines1..60000ms are
anchored before storage verification and checked after sync, including complete resume.

The independent installed libtorrent2.1.2/runtime2.1.2.0 fixture disables both directions
of TCP and confirms actual incoming uTP sockets. Seven real external cases pass:40001
exact bytes in each direction, partial/complete resume, unavailable endpoint, dropped DATA
plus duplicate delivery, and malformed/wrong-ID/spoofed packets. Seven default CLI tests
also pass, including corrupt source refusal before listening and a real Zig-to-Zig transfer
after three malformed SYNs. The reference downloader waits for cache_flushed before success.
No Python, production dependency, installation, Tofu or CI change was introduced.

Actual tests found and fixed a half-close race: the downloader closed UDP immediately after
its own FIN was acknowledged, before the server could send its FIN. The adapter now waits
for both directions and flushes the final ACK before closing. Other targeted regressions
cover invalid cumulative ACK/SACK freeing unsent data, repeated identical SACK fast-resend,
lost SYN-ACK with early passive data, zero/small remote window with lost update, out-of-order
FIN and sequence wrap. The pure machine has20tests, including a300000-byte deterministic
loss/duplication/reordering simulation. Its final transition fuzz executes10825runs with
769unique cases,328of9462instrumented points, no crash. Packet-focused fuzz separately
executes10072runs/72unique without failure. Coverage denominators refer to whole isolated
test binaries, not complete protocol-state coverage.

Measured native fixed sizes: Connection workspace240480bytes plus state288bytes; combined
240768bytes, below256KiB. Stream workspace241984 plus value392; complete download workspace
1325752, seed workspace1456752. Existing Engine27438656 is unchanged. These are type sizes,
not RSS, allocation tracing, kernel buffering or measured worker-stack limits. Caller startup
metadata/catalogue allocations are separate. See utp.md for capacities, ownership and APIs.

Final verification on frozen sources: fmt/build; Debug17/17steps,1128/1128executed tests,
including778main-module and326process integration; ReleaseSafe9/9,800/800executed unit/ABI
tests. Dedicated uTP graph8/8steps,14/14network/CLI tests. Combined SDK/browser/WebTorrent
graph53/53steps passes128Bun/6Node tests,30native runtime/runner combinations and28browser
reference scenarios. uTP changed no TypeScript production source; the preceding
363+69file check and151file lint passed before the following milestone added its fixtures. No performance gain or full Tofu readiness is claimed.

Evidence: /tmp/zt-utp-build-verified.log, debug-verified.log, safe-verified.log,
network-verified.log, sdk-verified.log, machine-fuzz-final.log and size.log share this prefix.
All uTP delivery/review jobs and verification processes are collected at this checkpoint.
Two verified cold-cache archive manifests1793514377328711000 and1793515078182912000 saved
1276637184 and1362243584allocated bytes, removing only generated originals after hash/mode
verification with restorable archives retained. No source/user data removed.

Artifact SHA256:
- Node addon bb688b2d8f11190296954ded296a8e2b8753a10cb31e8fc311484c584116f663
- WASM f11e98ac6c242ad33cfe21a3257b6f78e74bb41e77e4a55d0f4bbc7c38d5d030
- Browser bundle14fdeef27d1977b8fa74429f8ff19bb2f8f50f1ba677fc4f95bdbb18e48fe373
- Connection source a8838537bdeeb743bc470c9e7ca4a34cfc45ff4fc003029dc4073aa00f041eb8
- Congestion source fcd0dfaaef2338000c1ee83838882c58c4e7250e45bbd6d0f2200b23da40fef3
- Independent reference source d472f923a1d8ac6167940dfc4b78b42123b1f5afb4a03988bf36768a00dd7dcd

BEP29 remains partial: fixed1200-byte payload, minimum one-packet congestion window with
no fractional-window pacing, no PMTU discovery/advanced clock-drift compensation/idle
keepalive/TIME_WAIT linger. Native Engine/SDK/magnets/discovery still use TCP. No IPv6,
v2/hybrid or concurrent native uTP demultiplexer yet; no native WebRTC. The matrix and
utp.md state these limits explicitly. A stale BEP5 sentence denying all BEP42 enforcement
was also corrected to agree with the existing partial response-identity validation.

The full goal remains active. The following milestone studies v2 useful-progress and
pending-request deadlines: keepalive/control bytes currently can extend a transfer until
its global deadline. Read-only preparation has begun; no such fix is declared here.


## V2 useful progress and request expiry, 1 November 2026

Native v2 downloads now separately enforce global, useful-progress and individual pending
request deadlines. The active absolute I/O deadline is their minimum, retained through
fragmented frame prefix/body reads. Only a complete requested block accepted by the
receiver renews useful progress. Keepalive/HAVE/choke, uploads and hash service do not.
Expired requests produce terminal Timeout rather than an immediate reissue loop. Complete
PIECE payload still counts as received before age/association acceptance; verified/written
progress remains separate and requires piece integrity. Null peer timeout preserves the
legacy low-level/CLI global behavior and does not expire the historical pending entries.

The first focused Node run reproduced the old keepalive stall: maximum global budget,
HAVE/keepalive every 100 ms, no native failure before the fixture's 10-second guard. The
fix passes four real cases per runtime: keepalive and trickled PIECE stall, oldest request
retained despite a second block arriving, and useful requested data taking more than three
seconds overall. Final full-run samples fail the first three at 3002–3006 ms; the old-block
case counts 16384 received bytes but zero verified/written. Positive transfer is exactly
105538 bytes in 6421/6422 ms. These are deadline checks, not throughput measurements.

Global SDK validation caught a real regression in the initial fix: existing magnet_drip
uses inactivity 100 ms while delivering a 16KiB block in 2048-byte fragments every 20 ms.
Making 100 ms also the complete-block budget broke that valid contract under both Bun and
Node. The correction keeps configured idle/handshake timing exactly, and uses a separate
useful/request minimum: max(3000, peer_timeout_ms), bounded by the fixed global deadline.
The existing scenario and its settings remain unchanged. Five deterministic native tests
now cover independent pending expiry, controls, null behavior, wide arithmetic and this
short-idle/longer-block distinction. No new public option or ABI layout is introduced.

The only added production state is 16 native bytes in the stack-local Transfer; Engine,
Workspace and all bindings capacities remain unchanged. Changes are confined to
session/v2_download.zig, two new independent SDK fixtures, their build registration and
documentation. The focused test-v2-progress-network target executes only the two runtimes'
new cases after building the SDK, without the full network chain.

Final frozen checks pass: fmt/build; Debug 17/17 steps and 1133/1133 executed tests
(783 main module, 326 process integrations, unchanged auxiliaries); ReleaseSafe 9/9 and
805/805 executed tests. Focused v2 tests pass 25/25 Debug and Safe. Combined SDK/browser/
WebTorrent graph passes 55/55: 128 Bun/6 Node unit tests, 32 native runner/runtime pairs,
and 28 browser/reference scenarios. Typecheck 365 SDK +69 consumer files and lint 153
files pass. The failed initial SDK graph (19/44 steps, two failures plus dependent skips)
is retained at /tmp/zt-progress-sdk-verified.log; no failure is classified as pre-existing.

Final evidence: /tmp/zt-progress-{build,debug,safe,sdk}-final.log;
/tmp/zt-progress-deadline-red.log and /tmp/zt-progress-regression-{sdk,bun,node,network}.log.
All current verification jobs and delivery/review agent jobs are collected. Losslessly
verified cold-cache manifests1793516283762427000 and1793516826444591000 saved1259048960
and1210163200 allocated bytes respectively; archives are retained and no source was removed.

SHA256 at this checkpoint:
- Native addon: 0a4782a8978e1121969bb63406a9e85b12b5792d1325e29dd20499a52aba618c
- WASM: f11e98ac6c242ad33cfe21a3257b6f78e74bb41e77e4a55d0f4bbc7c38d5d030
- Browser bundle: 14fdeef27d1977b8fa74429f8ff19bb2f8f50f1ba677fc4f95bdbb18e48fe373
- V2 source: 2ec74c55bed14e2800b1301d5334bb3a97795fe519e58fde2cf35828581e41c1

Official BEP repository HEAD was rechecked with git ls-remote and remains the matrix's
pinned 7b7b41f46d57ff1d1cb1e24ed6e9bacfbf958c06. The corpus contains 56 published numbered
documents plus reserved13, with index omissions and deferred proposals explicitly listed.
No full protocol, Tofu replacement readiness or performance gain is claimed.

The full goal remains active. Next prepared work addresses uTP final-ACK loss and
fractional-window pacing. An independent unregistered utp_close test currently reproduces
lost final ACK: exact 40001 bytes but three retransmitted server FINs and no peer closure
within three seconds. Its relay, children and directory are collected; the test will enter
the default suite with its fix. No linger or fractional pacing fix is declared implemented
at this checkpoint. Tofu, CI and externally owned Bun/Node-async SDK files remain untouched.

## uTP close grace and fractional-window pacing, 1 November 2026

The UDP stream now retains its socket and existing buffers for a fixed grace of at most
1.5 seconds after both FIN directions complete. The original global deadline caps it;
packets never extend it. Send and receive deadlines both include this cap, and cancellation
is checked every turn. Timeout or peer reset after .closed ends this optional grace;
pre-close errors remain errors. File flush precedes grace, so CLI exit deliberately can
wait another1.5seconds. No general TIME_WAIT or arbitrarily late ACK recovery is claimed.

An independent relay first reproduced the lost-final-ACK failure: exact40001bytes, three
server FINs, one deliberately discarded client STATE, then no server exit within3seconds.
The fixed test sees two FINs/two STATEs and clean exit, with the same single ACK discarded.
Another case replays FIN every20ms;71replays were reacknowledged without extending the fixed
end. Native tests separately prove cancellation interrupts grace and a100ms remaining
budget does not turn into1.5seconds. Default CLI integration now has9cases, including these
2newcases. Diagnostic relay statistics are printed only after join on failure, avoiding a
misleading Zig0.17 stderr warning on successful tests.

The controller now supports a10-byte delay/fast-loss window below its1200-byte packet size;
RTO recovery still restores one packet. A Q32 credit bucket is bounded to one packet,
refilled at window/RTT and charged only after actual send. All reliable packet sizes share
credit in the fractional regime; normal windows retain their prior admission behavior.
Credit settles under the old rate before RTT/window changes. ACK/STATE remain unpaced.
The initial last-packet interval design failed a concrete1200→1→1200byte counterexample:
a small packet erased the preceding large packet's debt. The shared bucket fixes this,
and constant/mixed-size virtual tests check the burst-plus-average payload bound.

Review also found that persist probes bypassed that credit. They now bypass only distant
receive-window credit, after at least15seconds and only when congestion credit permits.
At window10/RTT1s, tests prove1200bytes per120seconds rather than a forced15second cadence.
SYN and STATE stay free of this gate. Congestion counts payload, not UDP/IP overhead; PMTU,
advanced clock-drift correction and WAN fairness validation remain absent.

Missing feedback0 and legacy INT_MAX no longer invent a zero delay baseline. RTT remains
valid; measured nonzero offsets, including3_000_000_000us, produce no fictitious queue.
Timestamp0 also produces an absent reply. The earlier loss/reorder simulator delivered
normal packets at exactly0us while held packets alone supplied positive samples, biasing
its history after this correction. It accepted246000/300000bytes in its fixed10000cycles.
Giving deliveries a minimum1us restored all300000 without widening cycles/assertions.
A separate9600-byte zero-delay/zero-feedback stream plus FIN remains reliable with a
constant2400-byte window and no invented baseline; that edge was preserved explicitly.

The final pure binary passes32/32Debug and Safe. Final fuzz10466runs/408unique reaches
341of9489instrumented points without crash (/tmp/zt-utp-paced-probe-fuzz-final.log).
Fixed connection reservation is240480+304=240784bytes,16more than before, still below
256KiB. Stream is408bytes plus241984workspace; download1325752 and seed1456752 workspaces
are unchanged. Engine remains27438656bytes. These are type sizes, not RSS or kernel memory.

Full frozen verification passes: fmt/build; Debug17/17steps,1149/1149executed tests,
including797main-module and328process integrations; Safe9/9,819/819executed tests.
Independent uTP graph8/8,16/16cases (7libtorrent,9CLI) passes. Combined SDK/browser graph
55/55passes128Bun/6Nodeunits,32native runtime/script pairs and28browser/reference cases.
The unchanged TypeScript fixtures retain their successful365+69file check and153file lint.
Evidence: /tmp/zt-utp-paced-{build,debug,safe,network,sdk}-final.log and paced-size.log.
All uTP verification, delivery and review processes are collected at this checkpoint.

SHA256:
- Native addon e8b1f120950cb8c02ffa0b5ed08ae5c8b63e76911fc32ab9233c3f2bf1793b9e
- WASM f11e98ac6c242ad33cfe21a3257b6f78e74bb41e77e4a55d0f4bbc7c38d5d030
- Browser bundle14fdeef27d1977b8fa74429f8ff19bb2f8f50f1ba677fc4f95bdbb18e48fe373
- Connection34a1cdcc9e1e860743baea7853e7db556011ee26597655ab1df855baddc23605
- Congestion35a7993315a386fde9f176c385c4af938fa1e467d69fd2f3ddd580f778cd2e38

No fair-comparison performance gain, full BEP29 compliance or Tofu replacement readiness
is claimed. Native uTP remains an explicit IPv4 v1 CLI path; Engine/SDK/discovery still
select TCP. Tofu, CI and externally owned SDK runtime files were not modified.

Read-only follow-up confirms two remaining practical issues. A public-API repro shows
three receive-window updates can falsely count as duplicate loss ACKs when a second intact
DATA is merely delayed; libutp's related behavior and the BEP wording are distinguished,
so this is not labelled a proved conformance violation. More significantly, Tofu creation
allows4MiBpieces and reuse accepts up to64MiB, while native execution/resume/read/seed
currently cap at1MiB despite inspection accepting more. The next work will preserve these
actual usages through bounded streaming verification/staging, rather than multiplying
whole-piece RAM buffers. No large-piece support is declared at this checkpoint.

### Native v1 large-piece checkpoint — November 1, 2026

The Tofu usage gap above is now closed for native v1 on the executed macOS aarch64
host: download, resume, verified reads and seeding accept geometry up to64MiB.
Linux has the same implementation but has not been executed at this checkpoint.
V2/hybrid and browser execution still retain their independent1MiB admissions.
This is a concrete v1 capability, not full Tofu replacement readiness.

`storage/piece_stage.zig` provides anonymous-file staging with147968bytes of fixed
caller workspace, at most4096blocks and eight16KiB pending network requests.
Whole-piece authentication precedes destination copy and availability publication.
Per-block SHA256 checks authenticate the same scratch bytes during commit and cache
reads. Files close on worker/connection exit; no64MiB heap buffer is introduced.
`storage/verified_piece.zig` captures read ranges while hashing the same reads,
detecting corruption elsewhere in a shared piece without a second unverified read.
`session/staged_download.zig` shares request/deadline rules across direct TCP/uTP
and swarm, including the short final piece of large-geometry torrents.
Resume now streams SHA1 through16KiB scratch. Upload and seed caches use Stage for
large pieces and invalidate their small cache index before overwriting its scratch.
All existing pointer-free catalogue, selection and metadata limits remain bounded.

Targeted native29/29 Debug and29/29 Safe runs pass real TCP4MiB+32769-byte tail,
64MiB staged transfer, corruption, streamed resume/truncation and pending-request
expiry/backpressure. Stage additionally covers partial writeNoSpaceLeft and partial
commit failure using injected I/O, without exhausting host storage. Read tests cover
same-scan capture, cross-file changes, bounded error clearing and a256KiB worker stack.
An old upload test's oversized input was corrected from1MiB+1 to64MiB+1; its previous
threshold represented the old execution policy, not the new admission contract.

Seven actual-peer SDK cases run under both Node and Bun: exact4/16/64MiB, corruption,
pause/resume, multi-file streaming and selected-file download. Every exact payload
byte is compared using16KiB chunks. Corruption producesHashMismatch with0verified
and0written, and every admitted destination byte is scanned for unchanged zeros.
Pause/resume repeatsBEP9 as before, but requests only the32769-byte missing tail,
with zero requests for the committed first piece. Streaming reads16bytes from filea,
mutates another file in the same4MiB piece, observesHashMismatch, then restores the
byte and reads successfully. Native seeding4/64MiB tests large→small→large cache
transitions, source corruption and exact uploaded counters. Fixture queues remain≤8
and actual response inversions are asserted. An EPIPE from flushing a closed fixture
socket, a wrong assumption about repeatBEP9 and a racing stats-file truncation were
fixed in the fixture; none is hidden as a pre-existing production failure.

The SDK build graph includes this runner under `test-sdk` and the focused
`test-large-piece-network` target. Stage, verified reads and staged transfers have
focused build targets and remain reachable by the normal root test graph.
New error values303..310 were appended without renumbering prior ABI errors and
TypeScript error tables were regenerated. Externally owned Bun dispatch/FFI and
Node async bridge files were not modified; these Bun tests still exercise Node-API.

Frozen v1 verification before the next v2 helper/fuzz work:
- fmt andCLI build4/4steps pass.
- GlobalDebug17/17steps,1173/1173tests:821root,328process integrations,21ABI,
  one executable and two simulations; benchmark tests remain cached.
- ReleaseSafeunit9/9steps,843/843tests:821root,21ABI and one executable.
- CombinedSDK/browser57/57steps pass128Bun and6Node unit tests,34native
  runtime/runner combinations and28browser/reference scenarios. The new runner
  supplies14large-piece cases inside those two added combinations.
- TypeScript370SDK+69consumer files and lint for the five new fixture files pass.

Evidence: /tmp/zt-large-{build,debug,safe,sdk}-final.log,
/tmp/zt-large-network-{node,bun}-final.log,
/tmp/zt-large-corrupt-disk-{node,bun}.log,
/tmp/zt-large-v1-{debug,safe}.log and /tmp/zt-native-large-pieces-{audit,sizes}.*.
All these verification processes are collected. The later Stage lifecycle fuzz
campaign and v2 streaming-helper work are separate follow-ups, not silently included
in the frozen v1 counts above.

Structure measurements from one `audit-io` run: Engine28326656bytes (+888000),
magnet9603920,swarm4031896,download-peer1364832,upload-cache1196680,
seed-peer1360768; seed-service3800576 and automatic-seed scratch3801608 are unchanged
because their existing overlays still dominate. Explicit uTP CLI download/seed
workspaces are1473720/1604840. Two download slots retain at most six Stage files
with384MiB logical staged data; two seeding slots retain at most four/256MiB.
Creation transiently uses two additional directory handles per Stage. These limits
exclude destination files, filesystem metadata/page cache, ordinary descriptors,
kernel memory and JS/bindings. They are neither reserved disk space nor RSS.
The fixed TCP I/O audit still records64acquires/releases,peak16,zeroheld/denied;
it is not a complete large-transfer allocation trace. Current budget tables and
io-runtime-audit.json were updated without rewriting historical checkpoints.

ArtifactSHA256 at the frozen SDK checkpoint:
- Native addon4e2fc18569fe0bb5e9a9ee637efb52cf9502522f913892f19b6dc1b6552e9a8f
- WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea
- Browser bundle65d965f1563b1decb5412bbb015899628ebee39b2c1d212be4cf6292c4fadc45
- uTP connection9d96162c5010e47d7f7dffd111add8195e8dc6a8df9569945bc731a4e29b0d9b

The uTP hash includes the follow-up duplicate-window-ACK correction: window changes
do not count as identical loss acknowledgements, and only actual ACK progress resets
timeout rounds. Its isolated 34/34 Debug/Safe tests pass, preserving true triple-duplicate
and SACK recovery; the full root suites above include it.

Limitations: Stage needs macOS/Linux and writable/tmp space; incomplete anonymous
stages are discarded on interruption. Multi-file commit is not atomic, but incomplete
pieces remain unverified and are rehashed on resume. Native read() rehashes every
touched large piece on every call, so repeated small reads repeat disk/hash work.
Correctness-run elapsed times are not fair benchmarks or a performance improvement.
Native uTP is still an explicit IPv4 v1 CLI path, not the SDK/discovery transport.
PublicPKI, completeDHT, nativeWebRTC, pending externalBunFFI, full Tofu migration and
equal-condition performance measurements remain outstanding. No readiness notification
has been sent; libtorrent remains the migration thread's reference. See native-large-pieces.md.

The subsequent bounded Stage lifecycle fuzz addition is also frozen: its isolated
suite passes 13/13 tests each in Debug and ReleaseSafe, and a 10383-execution campaign
finds no failure (246 unique cases). It reaches 400/9915 instrumented points in its
isolated binary; that is not module line coverage. The model tracks at most three
blocks through twelve actions, including refusal before readiness, conflicting
duplicates, wrong expected hashes and modification after authentication.
Logs: /tmp/zt-piece-stage-fuzz-{debug,safe,campaign}.log. Command:
`zig build test -j1 --fuzz=10000` from /tmp/zt-piece-stage-tests.
Stage SHA256: dc8e969e6885d835e557f0ffcfdbf698bd94f6d4ca754c8c324d43048b1bc643.
No production defect was found by this campaign; all processes are collected.

### Native v2/hybrid large-piece foundation — November 1, 2026

The common authentication foundation is implemented and isolated tests pass 14/14
in Debug and ReleaseSafe. `storage/v2_piece.zig` constructs Stage expectations from
the authenticated catalogue, scans real data in 16 KiB chunks, validates Merkle and
hybrid SHA1 together, captures at most 64 KiB from the same reads, and optionally
returns at most 4096 leaf hashes to caller storage. Hybrid SHA1 padding is virtual.
Single-piece files use their actual tree height; tails in multi-piece files retain
the piece-layer height. Tests cover real 4/64 MiB files, short tails, wrong hashes,
truncation, cancellation, elapsed I/O, bounded clearing and an actual 256 KiB stack.
The explicit `v2_layout.*_native` helpers permit geometry up to 64 MiB; existing
portable helpers retain 1 MiB. SDK/runtime admission remains 1 MiB while download,
resume, reads, seeding and lower-proof service are being connected.
Logs: /tmp/zt-v2-piece-{debug,safe}.log. SHA256:
- v2_layout 0bfa55e492a077c9e946a74efd88ee960fe2ed8a82b40ada4e0b5cb0766dfe54
- v2_piece 0ab79c58c7620d7dc2b933a6c69a13533e773704683edd4be84e440242333ccc

An independent new TCP fixture passes pure-v2 and hybrid 4 MiB smoke transfers,
reconstructing Merkle roots independently and verifying hybrid virtual padding.
The current frozen SDK returns the expected PieceTooLarge on both routes, proving
the admission gap rather than falsely labelling the new fixture a supported SDK
transfer. Logs: /tmp/zt-large-v2-smoke-first.log and
/tmp/zt-large-v2-red-{pure,hybrid}.log. Fixture lint and TypeScript 375+69 pass.
Parent driver, native selection and native storage preparation passes 46 targeted
Debug tests (/tmp/zt-v2-native-driver-debug.log); large runtime transfer is not yet
included in that result. Root test discovery and `test-v2-piece` now include the
new helper. Remaining connections are in progress, with old admissions retained.

Generated cold Zig cache metadata was losslessly archived again to preserve build
headroom. Eleven archives reclaim 1245200384 bytes, each verified before removing
its generated original. Manifest:
.zig-cache/cold_archive/manifest-metadata-1793525185753166000.json.
Log: /tmp/zt-v2-large-cache-reserve.log. No source or user data was removed.

### Native v2/hybrid large-piece execution — November 1, 2026

Native admission is now opened coherently through64MiB in Engine, download,
selection, storage, layer/bundle hydration, seeding and metadata ABI/TypeScript.
Public runtime entry points use explicit native helpers; legacy portable layout,
selection/storage and proof APIs keep their old1MiB contracts. Browser transfer
still has its separate1MiB limit. The runtime platform guard runs before output
creation or listening; Linux code is present but remains unexecuted on a Linux host.

Downloads receive real blocks into Stage, authenticate Merkle and hybrid SHA1,
then commit before verified bits, written counters and HAVE. Geometry above1MiB
uses that path even for its short final piece. Resume and live reads use16KiB
streaming scratch; capture returns only the bytes authenticated in that same scan.
The native proof service uses8192 flat caller-owned nodes,262144bytes, while the
legacy small proof cache remains on its old bounded path. There is no262KiB local
worker-stack allocation. Native verified upload scans also preserve the active
download Stage and receive buffers. Seeder data/proofs share their private Stage:
cache hits retain authenticated snapshots, misses revalidate the original, and
staged-byte mutation fails its per-block checksum before output.

The old8388608-frame ceiling would prevent newly admissible200GiB transfers.
`packet_limit` now adds ceil(real selected file bytes/16KiB), per file, to that
control allowance. Plan validation precedes shifts/counting and conversion to u32
is checked. The structural maximum is276824064 frames, not an unbounded queue;
virtual hybrid padding is not requested data. Pure tests cover200GiB and the
maximum without creating huge files. Useful/global deadlines and upload/hash quotas
remain independent. Code review found no overlapping Stage/receive/proof buffers
or publication before authentication/commit.

Native targeted suites pass14/14 common-authentication,22/22 proof/wrapper and
23/23 seeder tests in both Debug and ReleaseSafe. Real4/64MiB files, multi-piece
tails, hybrid virtual padding, hostile data/ranges, source/Stage
mutation, wrong SHA1, cancellation, partial I/O, duplicates/availability, proof
pagination and actual256KiB worker stacks are covered. Source handles close on
TCP EOF, error and cancellation/join. Parent driver/selection/storage subset
passes47/47Debug with two fuzz seeds. Existing CLI argument contracts are retained.

Full native verification passes fmt and CLI build4/4; Debug17/17steps,
1197/1197tests (845root,328process integrations,21ABI,one executable,two
simulations), and ReleaseSafeunit9/9steps,867/867tests. The benchmark test binary
is cached in both graphs. Logs: /tmp/zt-large-v2-{build,debug,safe}-final.log.

Twenty-six SDK download/capture cases pass under Node/Bun: full-metainfo
pure-v2/hybrid4/16/64MiB, corrupt data, wrong hybrid SHA1 with valid SHA256,
pause/resume of only missing data, metadata dual identity and live range checks.
All real data bytes are compared in16KiB chunks. Twelve seeding/proof cases also
pass both runtimes and all three sizes: pages/nonzero/intermediate hashes,
unknown roots, large/small cache eviction, source corruption without a partial
header/proof and exact uploaded counters. These fixture files do not themselves
claim magnet or SHA1-wire coverage. Source input/path/layer capacities stay fixed.

The full SDK/browser cohort initially fails59/61steps only in Bun hybrid64MiB
seeding, receiving EOF in its a→c→a data-cache sequence. Earlier isolated runs had
passed, but the absolute3s connection budget left almost no execution margin:
measured Node64MiB hybrid data2862ms and corruption2927ms, Bun2690/2688ms.
The earlier combined corruption diagnostic also recorded poison at2404ms and
deadline EOF at3016ms, with peer_errors1 and no integrity error. These are real
test outcomes, not labelled pre-existing failures or a production corruption bug.
The functional fixture now explicitly uses10s only for64MiB seed/client waits;
4/16MiB stay3s. Production timeout policy is unchanged. Integrity, cache transitions,
strict HashMismatch, no partial output and exact counters remain required.
The corrected profile passes12/12 with all resources collected. Logs:
/tmp/zt-large-v2-sdk-final.log (initial failed cohort),
/tmp/zt-large-v2-seed-profile-{node,bun}-hybrid64.log and
/tmp/zt-large-v2-seed-profile-{node,bun}-final.log.
The complete cohort is being rerun into /tmp/zt-large-v2-sdk-verified.log before
any new all-green graph claim.

Independent libtorrent2.1.2.0 interoperability passes14/14 through the new bounded
sdk/tests/large_v2_interop.ts. At4/64MiB, complete native SDK downloads and SDK
seeding to hash-only libtorrent clients compare every byte; additional btmh
pure/hybrid and BTIH-hybrid magnets do the same. The multi-piece dataset has
a=piece+32769bytes,c=32769bytes and an empty file, with an authenticated two-root
piece layer. Real byte totals are4259842 and67174402. Hybrid reference requests
also transmit16383 authenticated virtual-zero bytes; upload counters include them.

A bounded TCP observer proves BEP9request/response1/1 and BEP52hash21/22request/
response1/1 on reverse transfers. Observed requests are base_layer8 or12,index0,
length2,proof_layers0: these are piece-layer hashes, not lower-leaf proofs.
Initial single-piece-file reference runs had zero21/22 messages and are not
reinterpreted as proof coverage. The independent SDK client covers lower pages.
Reference TCP-only configuration disables DHT/LSD/UPnP/NAT-PMP/uTP/PEX/encryption;
its seed/download lifetimes remain20/15s, native reference seeding uses15s per peer.
All reference/SDK processes are bounded and collected. No fair performance gain
or public-network/congestion claim follows from these correctness checks.

The old /tmp/zt-v2-libtorrent binary was pure-only and did not match the current
C++ source. The unchanged source was compiled to a distinct new reference path,
preserving the old binary and recording the actual artifacts used:
- Native addon6da47e32db7f6206c9415eaa5a5b4a9c31c1cecbe7dfe26a6f6832432763c41d
- Node bundle18bedf9af614728afe71e242e7b15aa1a11a92e2f91b62617763e6a09b506ddb
- Reference6818c264a1ba2218e9262414a77466b59ab1f8c140f0d20a875a0093e3a13541
- C++ source d97a73938dbd47876c838a1acfe8d8d799e9771f3ac77a83fcf0a4d630af1200
- Interop script e214c122136aae890205d6b68d13874f0a99d241e7518f2339e4288740f03c0e

Command: `caffeinate -is node sdk/tests/large_v2_interop.ts` with compatible
/tmp/zt-large-v2-libtorrent. It snapshots addon/bundle/reference for the cohort,
so concurrent parent builds cannot silently change its loaded artifacts.
Evidence: /tmp/zt-large-v2-interop-final.log. Node24.4.0 is the JS runtime.
No C++ source or production dependency was added by this checkpoint.

The latest fixed-capacity audit measures Engine28526848bytes (+200192),
v2download1512944(+410112),v2magnet9043536,seeder3901696,seed-peer1622912,
automatic-seed scratch3901704 and hybrid hydration3668128. V1magnet9603920
continues to dominate the shared slot union. Browser download/seed workspaces
remain4326464/4285448 with fixed16MiB WASM. A two-slot v2/hybrid download uses at
most two Stage files/128MiB; v1 download remains six/384MiB and seeding four/256MiB.
These are retained file/logical payload bounds, not reserved disk, RSS, page cache
or process-wide descriptor limits. Audit still measures32fixed TCP exchanges,
64acquires/releases,peak16,zeroheld/denied, not a full large-transfer allocation trace.
Logs: /tmp/zt-native-large-v2-audit.{json,log},sizes.log; current budget docs updated.

No Tofu/CI or externally owned Bun dispatch/Node async bridge file was modified.
Bun still uses Node-API in this tree, not the pending external FFI backend.
Incomplete Stage persistence, dynamic selection, native SDK uTP, full DHT/publicPKI,
native WebRTC, Tofu migration and final fair performance measurements remain
separate limitations/work. No replacement-ready notification has been sent.

The corrected full SDK/browser cohort is now collected and GREEN: 61/61 steps,
129 Bun and six Node unit tests, 38 native runtime/runner combinations and
28 browser/reference cases. Log: /tmp/zt-large-v2-sdk-verified.log. The initial
59/61 timing failure remains preserved in /tmp/zt-large-v2-sdk-final.log.
The final source/test profile uses3s at4/16MiB and10s at64MiB, with no production
timeout change. No native suite was repeated for this test-only profile correction.
Artifact SHA256 remains native6da47e32db7f6206c9415eaa5a5b4a9c31c1cecbe7dfe26a6f6832432763c41d,
WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea,
browser65d965f1563b1decb5412bbb015899628ebee39b2c1d212be4cf6292c4fadc45.

Four additional large hybrid SHA1 wire cases also pass:4/64MiB native download
and seeding. The capture rejects exactly the68-byte SHA256 handshake before any
upstream data, then observes the declared SHA1 in both handshake directions with
the same peer ID. Full metainfo data transfer uses262/4102 PIECE messages, not
merely a BTIH metadata bootstrap. The reverse strict-v1 reference observes SHA1,
BEP9request/response1/1 and zero BEP52 requests. All4259842/67174402real bytes
compare exactly; hybrid upload includes16383virtual-zero bytes. SHA1 identifiers:
484d8cb0e1087d05c17f063ba4965230443082a9 and
75894df2e923d4dcfe7e00ff491f1e275e8485d8.
Command: `node sdk/tests/large_v2_interop.ts --direction=wire-v1`.
Logs: /tmp/zt-large-v2-interop-wire-v1-{4,64}.log. The script extension's SHA256 is
809d2c349e26c2ae95acd852679de80e55b810b03bfb773c39b2acbf08af15a6;
its default14-case list remains unchanged. Prior14-case and new4-case results
use the same pinned addon/bundle/reference/source identities. Lint/type checks
pass; all children, sockets and directories are collected. See interoperability-v2.md.

### Next foundation: bounded native signature verification

The subsequent standalone crypto/signature.zig module implements Ed25519,
ECDSA P256/SHA256 and P384/SHA384, and RSA PKCS1/PSS-RSAE with SHA256/384/512.
Keys/message/signature borrow caller bytes; message capacity is16KiB, RSA modulus
is exactly2048/3072/4096bits, exponent is canonical odd3..u32max and signature
length must match the modulus. ECDSA SEC1 and DER/scalars are checked before
standard-library verification. PSS MGF1/hash/salt match the declared TLS profile.
No allocator or recursive traversal is introduced. This is verification code,
not a new certificate trust policy or a claim of public-PKI support.

Eight isolated Debug and Safe tests pass, including a real256KiB worker.
Twenty-one independent Node-generated signatures are also verified by OpenSSL4.1.0;
37 vector artifacts are identified by a manifest. The isolated fuzz completes
10058executions/58unique, covering Ed/P256/P384/RSA2048PKCS1SHA256/PSSSHA512
mutations, key sizes, points, exponent bounds and algorithm mismatch. RSA3072/4096
and other SHA2 combinations are deterministic-vector/worker coverage, not fuzz
coverage. Instrumentation reaches881/10714points (8.22% of that isolated binary,
not module line coverage). All processes are collected.

Root now exports the module and `test-signature` reaches its tests:3/3steps and
10/10Debug tests pass. This is a separate foundation added after the frozen
large-piece global counts above; it is not silently included in1197/867.
Logs: /tmp/zt-signature-{debug,safe,openssl,fuzz}.log and
/tmp/zt-signature-root-debug.log. SourceSHA256:
2591a57178bd7d3090313c1cc64a41b7de2a519a5bd8cc2c45700c142c8b56eb.
The TLS client/certificate/chain still use the previous Ed25519-only profile until
explicit wiring and interop validation. The standard trust Bundle allocator is
not reused. System PEM trust, policy constraints and root rejection diagnostics
remain distinct work; no unsupported constraint is silently ignored.

### TLS explicit-trust RSA/ECDSA authentication

The subsequent certificate/chain/TLS milestone replaces the earlier Ed25519-only
checkpoint above. Generic signature verification now has11 algorithm/hash pairs:
Ed25519, P256/P384 ECDSA with SHA256/384, and RSA PKCS1/PSS-RSAE SHA256/384/512.
The RSA modulus is exactly2048/3072/4096bits. Certificate ECDSA hash choice is
independent of signer curve; TLS CertificateVerify retains strict curve-bound
schemes. X509 RSA-PSS/SPKI-PSS remain unsupported and are explicitly rejected.

ClientHello separates signature_algorithms (Ed25519, curve-bound ECDSA and
PSS-RSAE CertificateVerify) from signature_algorithms_cert (Ed25519, ECDSA and
PKCS1 certificate signatures). Cipher/key exchange remain TLS1.3,
AES128GCM/SHA256 and X25519. Certificate and signature bytes borrow bounded,
pinned buffers. Chain validity, SAN identity, CA/KU/EKU/path limits and unsupported
constraint rejection remain intact. Explicit DER trust is still mandatory;
there is no automatic system-root fallback, policy bypass or plaintext downgrade.

Isolated certificate17/17, chain18/18 and signature9/9 tests pass Debug and Safe;
the signature profile tests include both ECDSA crosshash combinations.
The root TLS codec/client target passes14/14 Debug including the split extensions,
framing, key/scheme mismatch and borrowed CertificateVerify signature.
Logs: /tmp/zt-{certificate,chain,signature}-profile-{debug,safe}.log
(chain logs actually /tmp/zt-chain-key-{debug,safe}.log), and
/tmp/zt-tls-profile-codec-debug.log. The initial codec compile error was a
pointer-to-pointer message argument and was corrected before execution;
/tmp/zt-tls-profile-codec-debug-first.log preserves it.

Twelve frozen, independent certificate profiles include mixed key chains and
both ECDSA crosshashes. Node/OpenSSL positive and tampered-CertificateVerify
smokes pass12+12 profiles. Actual SDK tests pass120/120 (60Node+60Bun): each profile
has valid40001-byte download, wrong root, wrong SAN, corrupt X509 signature and
corrupt CertificateVerify. Successful lifecycle is started/completed/stopped,
with exact data/counters and completed after file verification. Negative tests
require zero HTTP requests and absent output. The CV relay flips one signature
bit using only the test server keylog, re-authenticates the record, and requires
CertificateSignatureInvalid155, not FinishedInvalid/EOF. The different-private-key
fixture is refused by OpenSSL at server construction; this is not claimed as a
network SDK wrong-key proof. Legacy Ed25519 engine_network passes Node and Bun.
Logs: /tmp/zt-tls-profile-sdk-{node,bun}-all.log,
/tmp/zt-tls-profile-cv-smoke-all.log and
/tmp/zt-tls-profile-legacy-ed-{node,bun}.log. Fixture manifest SHA256:
3357836df0846fc605f606fca3e525f049a29665b88167ce5af41c150b7162de.
Its155 files regenerate byte-for-byte with fixed public test keys, dates and
serials; no production secret or dependency is included. Lint/types pass for
these fixtures. The new test-tls-profile-network target runs both runtimes and
test-sdk includes the same runners. Fresh full graph validation is in progress.

Expanded certificate-parser fuzz completes10792executions/792unique,
875/12492instrumented points (7.00% of isolated binary, not module line coverage),
without a finding. It selects36 profile certificates plus bounded mutations;
the measured12.123s window includes compile and fuzz, not fuzz alone.
Log: /tmp/zt-certificate-profile-fuzz.log. All campaign processes collected.
Current production SHA256 identities:
signature e27cb0b45aff7f6f7d82d01c4eb7deacb4d160577be887cd050cc847d2c9d388;
certificate e74feef52b76e74513dd8dc536dc87e12fc91eadbcf3cdf4264bde92fe82907f;
chain04b38e59d8b7f7514d80ea7eca58d0f8a8b6fe44de739dcf325e7f82cd32d4e7;
handshake c5b770d4d5ccc51135bf5795d2eee022d65097b12ff96bd729c9c5548438e802;
client28e44193c031f092363c6d506ff2351a9c6e6c661d879c47b4b53612bc2ec275.

Generated-cache reserve was recovered losslessly before this milestone:
manifest-metadata-1793529343268122000.json records12 verified cold archives,
1306144768bytes saved. Log /tmp/zt-signature-cache-reserve.log. Sources and reference
binaries were not removed. No Tofu/CI or externally owned SDK dispatch/async
files changed. Bun remains on the external author's Node-API path; these results
do not validate the pending Bun FFI backend or claim replacement readiness.

The RSA/ECDSA milestone's first required native graph is GREEN:17/17steps,
1224/1224tests (872root,328real-process,21ABI,1CLI,2simulation).
Log /tmp/zt-tls-profile-debug-final.log. After correcting the CLI's stale Ed-only
profile label, required fmt/build pass again (4/4), then test passes17/17,
329/329executed with unchanged unit/simulation results cached. Four manual CLI
checks assert exact P256/P384/RSA/Ed25519 profile text and count, preserving the
old Ed25519 contract. Logs /tmp/zt-tls-profile-{build,debug}-cli-final.log.
ReleaseSafe test-unit passes9/9steps,894/894tests (872root+21ABI+1CLI),
/tmp/zt-tls-profile-safe-final.log. Full SDK/browser graph is running next.

Fresh fixed-budget audit passes3/3steps: Engine28525312, chain1408,
TLS315624, Connection704unchanged, HTTP503592, v1magnet9603408,
v2magnet9043024, v1seed3800320, v2seed3901440. Separate size probe records
auto-seed scratch3901448; hybrid hydration3668128, Stage147968/112,
nativeproof262144 and browser4326464/4285448 remain unchanged.
Logs /tmp/zt-tls-profile-audit.{json,log}, /tmp/zt-tls-profile-sizes.log.
The JSON is copied exactly to docs/io-runtime-audit.json and25current budget
pages are updated while preserving historical checkpoints. Audit workload remains
32fixedTCPexchanges,64acquires/releases,peak16,zeroheld/denied, not a trace of
TLS/Stage allocations, RSS, kernel or JavaScript memory.
SDK lint176files and types388+69 pass via bun run lint/check;
logs /tmp/zt-tls-profile-sdk-{lint,check}-final.log.

Another lossless cold generated-cache reserve completed before SDK validation:
manifest-metadata-1793533537686616000.json records6verified archives,
1257635840bytes saved. Log /tmp/zt-tls-profile-cache-reserve.log.

The certificate-parser fuzz campaign above did not record its randomly chosen
Zig runner seed; the log is retained but that exact run cannot be claimed
seed-reproducible. Follow-up campaigns explicitly pass --seed=0.

The full TLS milestone SDK/browser graph is now GREEN:63/63steps,
129Bun+6Node unit tests,40native runtime/runner combinations including120TLS
profile cases, and28browser/reference scenarios. Actual WebTorrent3.0.21 and
tracker11.2.3 references, Helium/Chromium156, unchanged large-piece64MiB profile
and process-scoped caffeinate were used. Log /tmp/zt-tls-profile-sdk-final.log.
Command: zig build test-sdk test-browser-network test-webtorrent-network
 test-webtorrent-client-network test-webtorrent-magnet-network
 test-webtorrent-seed-network -j1
 -Dtracker-reference=/Users/teyik0/Documents/Tofu/node_modules/bittorrent-tracker
 -Dwebtorrent-reference=/private/tmp/zt-webtorrent-reference-zEQlKk/package/dist/webtorrent.min.js
 --summary all.
Tested native addon SHA256:
591e450d5e0d2c0465e7f7bf98a4ab16d332d9cb00e78794e50c1e598fd96d87.
Node bundle18bedf9af614728afe71e242e7b15aa1a11a92e2f91b62617763e6a09b506ddb;
WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea;
browser65d965f1563b1decb5412bbb015899628ebee39b2c1d212be4cf6292c4fadc45.
All parent validation sessions are collected. This artifact was built before
subsequent opt-in PEM CLI work, which is a separate milestone. SDK/Bun continues
to exercise Node-API, not the pending external FFI. No fair performance gain or
Tofu replacement readiness is inferred.

### Explicit PEM trust, separate from system trust

The next bounded module crypto/pem.zig decodes only CERTIFICATE blocks into
caller-owned DER/spans, with no allocation or recursion:2MiBsource,
64certificates,16KiBper certificate and1MiBaggregate decoded. It rejects unexpected
labels, garbage, truncated/noncanonical base64, padding bits and aliases before
mutation. Failed calls erase only their written prefixes. DER remains opaque to
the decoder; the consumer must validate certificates separately.

The new CLI tls-get-pem accepts an explicitly selected bundle, validates every
root with the unchanged X509 parser before network activity, then uses existing
TLS chain/authentication. tls-get retains its DER contract; SDK tls_root_der stays
one DER root. This is executable HTTPS functionality, not a declaration of
system-root support. Unsupported roots are rejected, not silently filtered.
Source/output/spans reserve3146241startup arena bytes in this opt-in CLI path,
separate from TLS/DNS/HTTP workspaces and from Engine/SDK budgets. See pem-trust.md.

Isolated Debug and Safe pass13/13 tests (12PEM+root import), including36independent
PEM/DER pairs, whitespace/order, every truncation, strict padding, capacity and
sentinels/aliases,64/65certificates,16KiB/+1, exact1MiBaggregate and real256KiB
worker. Initial Debug12/13 exposed incorrect classification of trailing garbage
when span capacity was full; marker validation now precedes capacity checks.
The initial raw log was overwritten; its tool-captured transcript is preserved
and explicitly labeled /tmp/zt-pem-debug-initial-failure.transcript.log.
Final logs /tmp/zt-pem-{debug,safe}.log. Fuzz with explicit --seed=0 completes
10101executions/101unique,124/10000instrumented points (1.24% of isolated binary,
not module line coverage). The4.08s window includes compilation and campaign.
Log /tmp/zt-pem-fuzz.log. No finding, all campaign processes collected.
Module SHA25699eaca621fb8f72ada90e049881a9cf4e63097890902ff4bad36e4efac0e2b72.
Focused build target test-pem added and root imports all module tests.
Required fmt and build pass (4/4); fresh global tests and two additional real
CLI PEM scenarios are running. No success inferred before those complete.

PEM CLI validation is GREEN: required fmt/build4/4 and native test17/17steps,
1238/1238tests (884root+330real-process+21ABI+1CLI+2simulation), with explicit
--seed=0. The two added integration scenarios prove authenticated HTTP output
with the valid signing root second in the PEM list, and empty/unsupported-label/
truncated/noncertificate rejection before a connection can succeed. Existing
DER CLI contracts and Ed-profile assertions pass unchanged.
Logs /tmp/zt-pem-build.log and /tmp/zt-pem-debug-global.log. All associated
sessions collected; ReleaseSafe and rebuilt SDK verification follow.

PEM follow-up ReleaseSafe test-unit is also GREEN:9/9steps,906/906tests
(884root+21ABI+1CLI), explicit --seed=0, /tmp/zt-pem-safe-global.log.
Rebuilt SDK unit and focused120-case TLS graph is the final pending regression
check for this CLI/module milestone. Full63/63SDK/browser result above remains
the independently recorded pre-PEM artifact cohort, not silently reattributed.

The rebuilt post-PEM SDK unit+TLS graph is GREEN:15/15steps,129Bun+6Node
unit tests and120/120TLS profile scenarios. Log /tmp/zt-pem-sdk-final.log.
Native addon SHA25605c5095eb670e10de6c35f4c38dc6d0e3a849d85e7a99b2dced884eeb4b0970d.
Node/WASM/browser hashes remain unchanged from the prior63/63cohort. No browser
network suite was repeated for the new CLI-only trust path; unchanged artifacts
retain their prior recorded28-case result. All parent/agent processes are
collected. PEM milestone is complete with actual HTTPS CLI, bounded codec,
Debug/Safe tests, fixed-seed fuzz and exact documented limits. No Tofu/CI edits,
SDK trust-option change, system trust fallback or Bun FFI claim was introduced.

### Incoming DHT service, bounded and executable

Four new modules implement a separate native UDP DHT service: server_store,
server_protocol, server_quota and server. CLI dht-serve binds one explicit literal
address, prints readiness, and serves ping/find_node/get_peers/announce_peer.
Existing Engine/SDK outbound read-only DHT behavior is unchanged. This is not a
routing-table implementation or a full BEP5 declaration. No contacts are invented.

The fixed256-peer store caps each infohash/family at16peers, TTL30min, duplicate
refresh and explicit saturation without live eviction. Tokens are epoch8BE plus
16HMAC-SHA256bytes, bound to observed source IP/family and current/previous5min
epoch, independent of UDP port/hash. Independent Node vectors verify exact HMAC.
Protocol framing echoes1..8byte transactions, returns observed top-level IP,
serves ro/legacyCRC IDs, supports family-specific values/want and implied_port,
and returns202/203/204 errors where a bounded reply fits the network budget.
Malformed envelopes/nonqueries drop. Unknown want flags are ignored; no fallback
family is invented for an explicit unknown-only list. Every reply is≤512bytes and
I/O enforces≤3×request bytes. Partial peer lists rotate so the tail is not hidden
indefinitely by reply limits. No Internet fairness/security audit is inferred.

Global quota64packets/s burst128, source-IP quota16/s burst32,64source slots
reusable after30s idle, integer fractional refill and backward-clock rejection
bound admission. After32received/error turns the I/O loop yields1ms. Fixed input
4097bytes includes one oversize-detection byte. UDP sends are at most100ms within
the global deadline. The final global lifetime is1..u32max milliseconds, default30s,
matching native download arithmetic; the initial provisional60s cap was removed
before final tests. Local deadline/cancellation/FD teardown are explicit. A real
UDP unit test checks exact ping counters, deadline return and warmed I/O pool
acquires/releases with zero retained/denied slots; this is not a whole-process
allocation/RSS trace. See dht-server.md for remaining routing/NAT/SDK limitations.

Store isolated Debug/Safe11/11 and initial protocol52/52 pass (including imported
codec/store tests). Fuzz seed0 checkpoints: store10058runs/58unique,
177/10000points(1.77%); initial protocol10102/102,404/10501(3.85%). Parent then added
parser/state alias guards with a real negative test and peer-response rotation.
Final protocol fuzz reports10068executions,9unique,414/10557points(3.92%); quota
fuzz10011executions,11unique,54/25944points(0.21%). All percentages describe their
instrumented binaries, not module line coverage. No findings; campaign processes
collected. Logs /tmp/zt-dht-{store,protocol}-{debug,safe,fuzz}.log,
/tmp/zt-dht-server-protocol-rotation-fuzz.log and
/tmp/zt-dht-server-quota-fuzz.log. Intermediate alias-only fuzz checkpoint remains
/tmp/zt-dht-server-protocol-final-fuzz.log and is not the final source identity.
Final focused Debug34/34 passes, /tmp/zt-dht-server-rotation-debug.log.
The earlier32/32Safe checkpoint preceded parent alias/rotation/I/O additions;
full current ReleaseSafe verification follows below, never silently reattributed.

Initial real-process target5/5steps passes12/13tests with one explicit macOS skip:
127.0.0.2 cannot bind there, so that cross-IP network case is absent; independent
IP/family HMAC vectors and corrupt-token networking remain active. First local
AddressUnavailable failure is retained in /tmp/zt-dht-server-network-first.log;
corrected /tmp/zt-dht-server-network-verified.log records the skip honestly.
The actual seed-dht→incomingserver→magnet-dht chain verifies all40001bytes on disk;
legacy seed Timeout/announce behavior is preserved. A later maximal-lifetime
scenario starts, pings and immediately kills/reaps without waiting49days.

Required fmt/build now pass (4/4), and the full current native graph is GREEN:
17/17steps,1281/1282tests pass with the same one explicit skip. Logs:
/tmp/zt-dht-server-build-final.log, /tmp/zt-dht-server-debug-global.log.
The first parent build exposed a test helper named address shadowing an argument;
it was renamed test_address before runtime execution, with its compile failure
preserved in /tmp/zt-dht-server-build-first.log. No pre-existing CLI output
contract changed; new CLI summary defines dropped as received minus sent.
Current source SHA256:
server83cdc25d1af42ffb9714b759751c2f3ea3b0c82a9aa66d231472f4d2e4131e6b;
protocol2b7c1d0b46fdd484cb6f265e41afb118571f94c4b7d85badcf3ef00fbc200753;
store09680fbb69d69246e07a5370825e4ef0ba7074bce436826c2c2d432a4e692c20;
quotafd71f6659b1d6ca335f511f42092ce94d80722927c4353c74890d1a0f16f9065.
No Tofu/CI or externally owned Bun dispatch/Node async file changed.

Lossless cold generated-cache reserve before this work:
manifest-metadata-1793535759524210000.json,8archives,1224187904bytes saved;
/tmp/zt-dht-server-cache-reserve.log. All sources/reference artifacts retained.

Current full ReleaseSafe is GREEN:9/9steps,937/937tests
(915root+21ABI+1CLI), /tmp/zt-dht-server-safe-global.log. No skip in unit scope.
Fresh audit-io passes3/3, /tmp/zt-dht-server-audit.{json,log}; its exact JSON is
copied to docs/io-runtime-audit.json. New measured sizes: serverWorkspace38024,
Store16432,protocolWorkspace12800,Quota4152bytes. They are nested, not additive.
Every previously recorded field remains unchanged, including Engine28525312 and
TLS315624. Audit workload still32TCPexchanges/64acquires+releases/peak16,
zeroheld/denied; the new UDP pool test is separate, not silently folded into that
JSON workload. Kernel and whole-process/browser/JS memory remain outside scope.
The rebuilt SDK unit regression graph is the final pending check.

Second lossless cold generated-cache reserve before Safe compilation:
manifest-metadata-1793536660629835000.json,11verified archives,
1248145408bytes saved; /tmp/zt-dht-server-cache-safe-reserve.log.

Rebuilt SDK unit graph is GREEN:12/12steps,129Bun+6Node tests,
/tmp/zt-dht-server-sdk-unit.log. Current addon SHA256:
670f95eff66275583c1aa1b31dc706327d0493f1c63ee892655045642dd6f690.
Node/WASM/browser bundles retain their prior recorded hashes. The new incoming
service is CLI/Zig-only and no existing SDK network path changed; full SDK/browser
network63/63cohort is retained under its earlier pinned addon rather than repeated
or silently attributed to this one. All associated parent/agent jobs are collected.

This incoming-service milestone is complete: executable UDP query handling,
authenticated-by-IP-token publication, actual trackerless metadata/data/flush,
bounded peer/quota/parser state, fixed-seed fuzzing, current Debug/Safe verification,
SDK build/unit regression and exact documented limitations. The project goal is
still active. Persistent routing, automatic bootstrap and public-IP consensus,
native SDK uTP/WebRTC, browser/native parity, pending external Bun FFI, Tofu's
external migration and final equal-condition benchmarks remain separate work.
No ready-for-Tofu notification or performance-advantage claim has been issued.

### Native routing table, reachable bootstrap and real maintenance

The next milestone adds routing_table, routing_session and routing_wire and
connects them to the incoming service. The CLI remains compatible and accepts
one optional literal bootstrap after timeout-ms. No public host is hard-coded;
port/address/family validation precedes binding/readiness. Engine/SDK outbound
DHT interfaces are unchanged. This is still not a full BEP5 or public-NAT claim.

The table reserves161flat buckets/1288node slots and starts with a single bucket,
K8. Iterative splits affect only the bucket containing our ID. Tests fill1263valid
contacts in158buckets, maximum reachable prefix157, rather than claiming161valid
splits. GOOD nodes require a previous correlated response and recent response or
query activity; after15min they become questionable, after two query failures BAD.
Nearest good contacts are XOR ordered. Full good buckets do not evict live nodes;
questionable incumbents are challenged and only failed incumbents can be replaced.
All indices, queues and traversals are bounded, without recursion or heap graphs.

The broker reserves64reusable candidate slots and three active queries, pings
before admission, then find_node for our ID. Referrals are candidates, not trusted
contacts; they retain the current target and are selected by XOR distance.
A round caps referrals64 and terminates cycles; external later rounds can reuse
slots rather than imposing a lifetime64-node limit. Transactions are eight-byte
HMAC-SHA256 values from a checked counter/startup secret; active collisions have
bounded retry. Source/transaction/ID/deadline/family/CRC must match. Two1000ms
attempts cover timeout, send failure and remote protocol error. No duplicate
active request targets one endpoint. Retained indices are checked against current
contact identity before a late failure may mark them bad.

The loop performs real maintenance at most1Hz. Stale buckets use prefix-preserving
random targets, ping then targeted find_node; targets propagate to referrals.
Failure cooldown is15min. Bucket splits during a search are accounted for when
marking refresh. Replies still fit512bytes and3×request bytes, with at least one
stored torrent peer reserved before routing contacts. Parser/state/table aliases
are rejected before mutation; copied query observations are invalidated on drop
or refusal. ro1 observations trigger no admission and do not evict a live route
through an unauthenticated flag. IO resumes the clock after sends/failures instead
of reusing an older timestamp between requests. See dht-routing.md.

Initial Table Debug/Safe11/11 pass, including1263contact saturation and actual
256KiBworker with caller memory. Seed0 fuzz10111runs/111unique,
218/10354points(2.11%),5.08s compile+campaign. Initial compilation only exposed a
forbidden test discard capture, corrected with first log retained. Logs:
/tmp/zt-dht-routing-{debug-first,debug-second,safe,fuzz}.log.
Broker+wire initial72/72Debug/Safe pass, including maintenance, XOR, aliases and
worker; initial Session fuzz10079runs/39unique,497/11011points(4.51%),8.62s,
Wire10112/112,257/10128(2.54%),7.89s. Instrumentation percentages refer to whole
isolated binaries, not module line coverage. Logs /tmp/zt-dht-broker-*.log and
/tmp/zt-dht-routing-wire-fuzz.log. All jobs collected.

Seven new process scenarios initially pass8/8 with import root, proving IPv4/IPv6
three-node referrals, nearest ordering, ro exclusion, rejected forged-source/tx/ID
responses, no admission of dead candidates and bootstrap validation. The actual
40001-byte seed-dht transfer follows referrals from a new B with no stored peer.
The first fixture wrongly expected B to be empty after the seeder had already
announced to all discovered nodes. Publication was moved before starting B,
keeping the strict B-no-values assertion. Two announcements to A/C are correct;
an old expected-one assertion was also corrected. Both failures are preserved in
/tmp/zt-dht-routing-network-{first,verified}.log, final8/8 result in
/tmp/zt-dht-routing-network-verified-final.log. Prior server regression13/14
retains the one explicit macOS127.0.0.2 skip, /tmp/zt-dht-routing-server-regression.log.

Focused parent targets pass74/74Debug, including mixed peer+routing budget and
query-observation/alias guards; /tmp/zt-dht-routing-focused-debug.log. First native
global graph17/17 passes1325/1326 with that same one skip,
/tmp/zt-dht-routing-debug-global.log. This checkpoint still contained a restart
hole discovered by connected-code review, not by those earlier tests: after two
failures a BAD endpoint that changed ID would be challenged forever using its old
ID. It is not presented as the final behavior.

The restart fix lets maintenance of a BAD contact ping without an expected old ID,
still requiring a source/transaction/CRC-validated response. Only then may
conflicting BAD entries be explicitly removed. All conflicts are scanned before
any removal, so one GOOD/questionable conflict protects the whole set. Queries
can queue this challenge when every conflict is BAD but cannot evict by themselves.
Four additional broker cases cover restart, moved ID, live protection and mixed
conflicts; Debug/Safe76/76 pass. Session fuzz now exercises maintenance and changing
IDs:10661executions/620unique,621/11114points(5.59%),6.09s, seed0,
/tmp/zt-dht-broker-restart-{debug,safe,fuzz}.log. Parent callback also tests that
unverified identity/ro flags never evict a live contact and that a BAD conflicting
query queues work while retaining the old entry until a response arrives.

Current code fmt/build4/4 and native17/17 pass1330/1331 with one skip,
/tmp/zt-dht-routing-build-restart-final.log and
/tmp/zt-dht-routing-debug-restart-final.log. Current Safeunit9/9 passes979/979
(957root+21ABI+1CLI), /tmp/zt-dht-routing-safe-final.log. These include the restart
logic; a final added real UDP scenario subsequently proves old ID admitted,
exactly two ignored find_node requests, old route disappearance, then new ID
admitted on the very same socket/port by correlated ping/find_node. Final targeted
network5/5 passes9/9, /tmp/zt-dht-routing-network-restart-final.log. Test IDs default
to the same twenty N bytes as before; shared independent readers were exported,
without changing earlier network encodings. Full test graph with that last
additional scenario is now running, rather than inferred from the targeted run.

Frozen current identities:
Tableac56497b1f5b80aae9ceaa4ecd84c21e89a3c658cd126ec2b41c7613f862baff;
Session12489ce6e69c990f3ecd0620f55b324cc8c90d98b4d1e6fa53404b39c3e14661;
Wire8902911029b72cf9288dd370d86d35ef1a6ead2a4bed433862958d71262a2c3e;
Servere603bfa1949a4480238688fe72fbfc97d5e2e87e0825e5e1f3d1c915cf18c1ff;
Protocolf16544a89c3c62cb78b2a36f5f0e6082ad355278ba9862d1f0ee4ced11ae7835.
No Tofu/CI or external Bun/dispatch/node_async file modified. Goal remains active.

Lossless cold generated-cache reserve before this validation:
manifest-metadata-1793539727488299000.json,10verified archives,
1266962432bytes saved; /tmp/zt-dht-routing-cache-reserve.log. Sources and reference
artifacts retained. No whole-cache removal, system network change or publication.

The final real network routing target now passes5/5steps,9/9tests including the
same-endpoint restart proof; /tmp/zt-dht-routing-network-restart-final.log.
Required current full test graph passes17/17steps. Its last invocation executes
350/351integration tests (one explicit macOS cross-IP skip), with unchanged
957unit,21ABI,1CLI and2simulation results cached from the preceding full run.
Thus the current combined verified scope is1331/1332, not a claim that the last
command freshly executed every cached case. Log /tmp/zt-dht-routing-debug-final.log.
ReleaseSafe current unit scope979/979 is recorded above. Core source has not
changed since those checks. New integration Query.id defaults preserve the old
20N bytes; no unrelated production test contract was relaxed.

Fresh audit-io3/3 passes, /tmp/zt-dht-routing-audit.{json,log}, exact JSON copied
to docs/io-runtime-audit.json. Measured serverWorkspace173040bytes,
protocolWorkspace13280, Table110808, Session10608, routingWorkspace13120.
PeerStore16432 andquota4152 are unchanged; nested components are not additive.
Every other old audit value is unchanged, including Engine28525312 and TLS315624.
The32TCP/64slot-acquire+release/peak16/0held/0denied audit workload is unchanged,
not a benchmark or allocation trace of all routing traffic. UDP/task-pool tests
remain separately scoped. No whole-process/JS/kernel/browser memory claim.

Rebuilt SDK unit graph12/12steps passes129Bun+6Node tests,
/tmp/zt-dht-routing-sdk-unit.log. Current addon SHA256:
91ea63cf04dea890fa8988b9b22a0c8366c11f644fc7c8f1d4e1eab64fe83cbb.
Node bundle18bedf9af614728afe71e242e7b15aa1a11a92e2f91b62617763e6a09b506ddb,
WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea and
browser65d965f1563b1decb5412bbb015899628ebee39b2c1d212be4cf6292c4fadc45
remain unchanged. Full SDK/browser network63/63 remains its earlier artifact
cohort; no repeat or reattribution was justified by this standalone CLI change.

An additional CLI cross-build succeeds4/4 for x86_64-linux-musl, Zig0.17.0,
`zig build -Dtarget=x86_64-linux-musl --prefix /tmp/zt-dht-routing-linux-x86_64 -j1
 --summary all`. Log /tmp/zt-dht-routing-linux-build.log. The ELF64 static Debug
binary SHA256 is2247f558dad87c5706c67a32208b4090941725f5b3d1ea8c8cafa9efff91d2a5.
It was NOT executed on Linux, nor is it a Linux SDK/backend runtime proof. The
separate prefix preserves all macOS zig-out artifacts. No CI file changed.
All parent/agent build/test/fuzz handles are collected; no daemon left running.

Routing milestone complete with verified table, probes, explicit bootstrap,
periodic maintenance, restart protection, actual referrals/data transfer, budgets
and matrix updates. Persistent routing, automatic public bootstrap, external-IP
consensus, Engine/SDK listener integration, remaining transports/browser parity,
external Bun FFI restoration, Tofu migration and final fair benchmarks still
prevent overall completion. The original complete-project goal remains active;
no readiness notification, publication or performance-advantage claim issued.

2026-11-01: resuming after the restart confirms the interrupted HTTPS transport
was already superseded by the later verified TLS/HTTPS milestones above. The next
implemented milestone is optional standalone DHT routing persistence, not another
claim of Engine/SDK or Tofu readiness.

`dht-serve-cache <bind> <cache-directory> [timeout-ms] [bootstrap]` preserves the
old dht-serve contract. ZDR1 stores a local ID and at most1288validated compact
contacts in49008bytes; SHA256 is a corruption check, not authentication. Secrets,
tokens, timestamps and GOOD status are never persisted. Each loaded endpoint is
challenged with a fresh transaction and may legitimately return a new valid ID.
A bounded cursor feeds64candidate slots and three active requests. One optional
Store owns separate input/output buffers and one warmed-pool checkpoint job.
Only currently GOOD contacts are serialized. File sync, atomic replacement and
directory sync happen in the worker, with explicit error propagation and joined
cleanup. The directory is private0700, regular singly-linked cache/lock files are
required, final-component symlinks refused, and an OS advisory lock excludes
cooperating processes. Parent path resolution remains normal OS behavior.

Review found and corrected two integration defects before final verification:
cache/service overlap now fails before any state read/mutation, and periodic or
final checkpoint cannot erase an unprobed tail during incomplete initial replay.
Short runs retain the old file and explicitly report replay pending. Tests cover
all1288hints through repeated64-slot saturation and preserve70real socket hints
across two500ms process restarts. This preservation policy can postpone saving
new routes until initial replay and its queued lookups drain; the caller deadline
still bounds the process run. Cancellation/fatal error do not guarantee a latest
final save; previous completed checkpoints remain the recovery point.

Codec isolated Debug8/8 and ReleaseSafe8/8 include7codec blocks plus wrapper.
Fuzz:10107runs,107unique,199/9299binary instrumentation points2.14%, not
module-line coverage; /tmp/zt-dht-routing-cache-codec-{debug,safe,fuzz}.log.
A rejected --seed CLI attempt did not execute; the rerun used the build runner.
Its effective seed is being checked; testing.random_seed default alone does not
establish the actual build-runner seed.
Temporary source wrapper removed. Store final Debug10/10 and Safe10/10 comprise
7store cases and3root/import tests; /tmp/zt-dht-cache-store-{debug,safe}-final.log.
An initial symlink fixture reused a lock from a preceding case and failed; its
cleanup was corrected, without relaxing production checks. Four injected failures
perform actual file operations at write, file-sync, replace and directory-sync:
old file remains before rename, complete new bytes after rename despite uncertain
crash durability on directory-sync failure, and no temporary names remain.
Asynchronous worker error propagation, GOOD-only snapshots and warmed-pool
balanced acquire/release with0held/0denied are separately verified.

Real-process cache target final5/5steps,8/8tests (7scenarios+root),24s:
/tmp/zt-dht-cache-network-final.log. Covers clean restart without bootstrap, stable
local ID, unresponsive hints never returned, invalid input preserved before bind,
second-process lock refusal, saved remote identity changed after a fresh response,
periodic5s checkpoint then forced kill/reap and restart, and incomplete replay tail
preservation. Every child/socket handle collected. Earlier first target7/7 before
that final tail scenario remains /tmp/zt-dht-cache-network-first.log.

Required fmt passes; final CLI build4/4 passes (cached after the network rebuild),
/tmp/zt-dht-cache-build-final.log. Full Debug test graph is currently running;
ReleaseSafe global unit, SDK unit and updated audit results follow when collected.
Source identities at this point: codec e4db79f47a2bb380d104a9f7eb521a32b0f10633e2ac9661dc2a8f9829c05210;
store c5200e4a9b8518327671b3da9e8cba189e0c5927dc66a8c1692c61f7921cb83c;
server4c280c5eb847ef84a2e8fda85f7e7c72ded743d0b8cd8ed3716ba29cb758d07f;
integration4f1203032c16661432f32a2695a83cba0abb96c8ab9706594f21b1ec092620c3.

Before validation,10cold generated-cache directories were archived and SHA/mode/
symlink verified by the existing lossless helper; manifest-metadata-1793543424168669000.json,
1268088832bytes recovered, /tmp/zt-dht-cache-reserve.log. No source/reference
artifact deletion, publication, Tofu/CI or externally-owned SDK file modification.

Final required Debug graph17/17steps passes1354/1355tests, one explicit macOS
cross-IP skip:973root unit,357/358integration,21ABI,1CLI and2simulation.
/tmp/zt-dht-cache-test-final.log. Root/integration/ABI/CLI/simulation were executed;
one additional unchanged run target was cached. ReleaseSafe unit graph9/9steps
passes995/995 (973root+21ABI+1CLI), /tmp/zt-dht-cache-safe-final.log.
This is unit Safe coverage, not a rerun of all process/SDK scenarios in Safe.

SDK unit graph12/12passes129Bun+6Node, /tmp/zt-dht-cache-sdk-unit.log. This rebuild
retains the externally-owned Bun delegation to Node-API; it is not a Bun FFI
restoration claim. Browser/full SDK network graph remains its previously recorded
artifact cohort. A second codec campaign explicitly uses --seed=0 (equals syntax):
10056additional runs pass; corpus counters10107→20163, unique107→119,
points199→205/9299=2.20%cumulative. The first10107runs remain unknown-seed;
the entire cumulative total must not be attributed to seed0.
/tmp/zt-dht-routing-cache-codec-fuzz-seed0.log; source unchanged, wrapper removed.

Additional crash review found std Atomic creates random temporary names that can
survive forced termination DURING a write; repeated crashes could accumulate
these despite successful normal error cleanup tests. Fixed-name bounded staging
hardening is now in progress before final milestone closure. The preceding
Debug/Safe/SDK results cover the earlier atomic implementation; the changed store
will be reverified, rather than inheriting those results silently.

Fixed staging is now implemented: routing.pending is the sole reserved49KB
preparation name. Startup and pre-truncate opened-FD checks enforce regular file,
single link, bounded length and full/partial ZDR1 prefix (zero length allowed).
It is never decoded/admitted/promoted as routing input, always rewritten from a
new valid snapshot. Malformed or unsafe existing staging is refused intact.
Only the reserved name is reused; unrelated16hex entries are preserved. Legacy
random temporary names from older builds are not automatically removed.
32simulated partial-file restarts prove bounded namespace, alongside malformed,
oversized, symlink/hardlink/directory refusal and the existing four fault phases.
Store fixed-stage isolated Debug13/13 and Safe13/13 pass (10store+3root/import),
/tmp/zt-dht-cache-store-fixed-stage-{debug,safe}.log. Store SHA now
53251e17bfa947e234b1bb81af61fa06fd11ec13bea0f8978e0cf2d63adb6807,
superseding c5200...; API and struct fields unchanged. Source/format checks pass.
CLI rebuilt4/4, /tmp/zt-dht-cache-build-fixed-stage.log. Final full test graph is
running on this new source. No real-process claim of killing precisely in an
active disk syscall is made: partial-stage recovery is the deterministic file
model; the network forced-kill scenario stops after a completed checkpoint.

The final naming pass changed only test generic constructor FaultDisk→fault_disk
for snake_case; final Store SHA is
d127a5168663c7426120a3ec02a7c145f2a629f52fbdd803a9bff32d557fe362.
Global Debug checks rerun on that exact source pass17/17steps,
1357/1358tests (one explicit macOS cross-IP skip):976root units,357/358process
integration,21ABI,1CLI,2simulation; /tmp/zt-dht-cache-test-current.log.
No runtime test failure was suppressed; the existing additional unchanged run
target is cached. Prior fixed-stage graph same1357/1358 scope is retained in
/tmp/zt-dht-cache-test-fixed-stage.log, not mislabeled as the final source hash.
Current global Safe unit graph is running; SDK/audit/current Linux compilation
will follow serially. No production source changes are planned after these checks.

A second verified cold generated-cache reserve before final checks archived14dirs,
1277165568bytes recovered, manifest-metadata-1793544729221200000.json,
/tmp/zt-dht-cache-reserve-final.log. Originals removed only after archive SHA,
mode, symlink and manifest verification; source and reference binaries retained.

All final checks collected on Store d127a516... with no subsequent Zig edits:
- fmt build.zig/src/tests/bench audit passes;
- native `zig build -j1`4/4, /tmp/zt-dht-cache-build-current.log;
- full Debug17/17,1357/1358 with1explicit macOS skip, log above;
- Safe unit9/9,998/998 (976root+21ABI+1CLI),
  /tmp/zt-dht-cache-safe-current.log;
- SDK unit12/12,129Bun+6Node, /tmp/zt-dht-cache-sdk-current.log;
- audit-io3/3, /tmp/zt-dht-cache-audit.{json,log}; exact JSON copied to
  docs/io-runtime-audit.json. Only new field dht_routing_cache_store_bytes=98072;
  every preceding field unchanged, including DHTWorkspace173040 and Engine28525312.
  TCP audit workload still32exchanges/64acquire+release/peak16/0held/0denied,
  not an allocation trace or RSS benchmark of the whole routing service.
  The cache worker's warmed-pool acquisition test is separately scoped.
- Linux x86_64-musl CLI cross-build4/4 with separateprefix
  /tmp/zt-dht-cache-linux-x86_64, /tmp/zt-dht-cache-linux-build.log.
  Linux binary compiled, NOT executed; no Linux cache filesystem/runtime claim.

Current native CLI SHA dfc723a4f57d41e5101203ef02f7f137eb074d6dc18460fd52a770537eaadb57;
Linux CLI50c381ee9edb8f9ac5a6b70c05dc75d0685955b93345d8802f9ae55cbda4084b;
addon4152d29d671de7e7a215f4c781b24e2e3a48980a865e657f6ede65e0211d7847.
Unchanged Nodebundle18bedf9af614728afe71e242e7b15aa1a11a92e2f91b62617763e6a09b506ddb,
WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea,
browser65d965f1563b1decb5412bbb015899628ebee39b2c1d212be4cf6292c4fadc45.
Full SDK/browser network and libtorrent results remain their earlier frozen
artifact cohorts; they are not reattributed to this addon. Bun still delegates
to the external Node-API bridge; no direct Bun FFI claim or Tofu readiness message.

Routing-cache milestone delivered as executable code and tested actual process
recovery, with namespace/durability/partial-replay/platform limits documented in
dht-routing-cache.md and matrix. The complete-project goal remains ACTIVE:
Engine/SDK routing integration, automatic public bootstrap/external-IP consensus,
remaining transports/browser parity, externally-owned FFI, Tofu and fair final
performance comparisons still require work. No complete BEP compliance or
performance superiority claimed. All agent and test/build handles collected;
no background server or uncollected job remains.

Final cache reserve after all builds:15verified cold generated directories,
1209401344bytes recovered, manifest-metadata-1793545251708749000.json,
/tmp/zt-dht-cache-reserve-next.log. Reserve process collected; source/reference
artifacts retained. No source edit or new test execution follows the final checks.

2026-11-01: Engine-owned native DHT listener milestone implemented.
The preceding cache milestone was concrete verified progress. This turn integrates
that core into the native Engine/SDK without editing Tofu/CI or reserved Bun,
root-dispatch, reserved SDK tests or node_async files.

Listener owns fixed Workspace/cache/control, one long-lived Runtime task and an
optional checkpoint task. Server timeout is now optional: existing CLI u32 timeout
contracts remain unchanged; native daemon lifetime is explicit stop/close.
Readiness signals bind success or startup failure, never bootstrap convergence.
Mutex-protected phase/error/binding and immutable snapshots avoid racing struct
reads. Traffic publishes at most1Hz plus forced final state; a full routing scan
cannot be forced by every UI poll/datagram.16warmed workers/32task slots remain
bounded; saturation refuses startup and releases cache ownership. No runtime
heap allocation introduced. A concrete single-family unicast bind is required;
no automatic public bootstrap, wildcard/NAT consensus or browser UDP claim.

Engine.dht_start/dht_snapshot/dht_stop delegate to that owner. Engine.close first
cancels/joins transfer slots, then gracefully stops/joins DHT/cache, then always
tears down Runtime and marks closed before propagating any cache error. The old
void Zig deinit remains a best-effort wrapper. Stored service errors stay visible
until restart. Per-transfer outbound DHT remains explicit and independent; callers
can pass the returned listener address for public transfer lookup/publication.
Stopping the listener does not cancel separate outbound transfer tasks: remove,
pause or Engine.close does. Private transfers are not silently opted in.

ZTE1 operations18/19/20 strictly validate reserved fields, lengths, literal family
and UTF8/NUL cache text. ZTD1 response is248bytes plus at most128error bytes;
20u64traffic counters remain exact bigints in JS. Requests max4391bytes fit the
existing bounded bridge request storage; response376max fits its existing output
buffer. Error codes311..325 append without renumbering existing values. SDK Engine
methods preserve Promise<Result<T>>, session/closed checks and frozen independent
snapshots. Hand-maintained type declarations and explicit ./node named type
exports are synchronized; root Engine signatures also reference these types.
The root dispatch/FFI author ownership is respected: Bun still uses Node-API here.

Core final Debug11/11 and Safe11/11 comprise8listener cases, state, server alias
and wrapper: /tmp/zt-dht-listener-core-{debug,safe}-final.log. Includes realIPv4/6,
readiness, cache flush and failures, cancellation/restart, alias refusal,
16-worker exhaustion and balanced acquisition/release with0held/denied.
Review corrected startup cache/concurrency catch paths to retain failure before
return; otherwise stop could have returned success with a failed status.
Temporary wrappers removed and every native agent session collected.

ABI Debug29/29 and Safe29/29, /tmp/zt-dht-listener-abi-debug-second.log and
/tmp/zt-dht-listener-abi-safe.log. Six codec cases plus2State cases extend prior21;
State covers actualdispatch/session/restart and op6 cache error only after closed.
First Debug27/29 caught an old invalid-op test using newly valid18 (changed21)
and an inferred-u8 error-length sum overflowing248+len (explicitusize fixed).
First failure remains /tmp/zt-dht-listener-abi-debug.log. Explicit seed0 codec fuzz
10035runs/35unique/148of9424binaryinstrumentpoints1.57%, not module-linecoverage,
2/2tests /tmp/zt-dht-listener-abi-fuzz-verified.log. A temporary build-file name
collision was corrected before that run; stale wrapper attempt did not execute
the intended campaign. Final wrappers removed.

SDK codec6/6,334assertions verify all20counters above2^53, truncations, frames,
SAB/detached rejection, immutable/persistent results, IPv4/6, session/closed and
facade phases. Review found an accidentally misplaced phase check on snapshot;
fixed before global verification, with beforestart/afterstop cases added.
Global TS check392source/69declaration-parity files and lint180files pass.
No non-native backend capability is inferred from these unit cases.

Actual Node/Bun listener target12/12steps passes,13s each:
/tmp/zt-dht-listener-network-drain-verified.log. SameEngine two-slot native seed
and magnet download transfer40001exactbytes using only its DHTbootstrap, with
metadata/readback; actualIPv6 ping; active private seed excluded fromDHT and
explicit private bootstrap refused; persistent restart with changed remoteID
re-probed; corrupted routing.bin closes withDhtCacheInvalid then a fresh Engine
works. Final case closes two live seed slots with two incomplete-handshake TCP
clients, observes EOF and a committed cache. Its first added test failed because
clients did not consume the seed handshake, concealing EOF behind unread JS data.
Clients now resume/drain receive buffers; no production shutdown check relaxed.
Failed logs /tmp/zt-dht-listener-network-{final,verified}.log retained; the second
was mistakenly rerun before the intended fixture edit applied. Earlier basic
case-only success remains /tmp/zt-dht-listener-network-first.log.

Required global Debug17/17steps passes1383/1384tests (one explicit macOS cross-IP
skip):994root unit,357/358integration,29ABI,1CLI,2simulation.
/tmp/zt-dht-listener-test-global.log. All these were executed, with one additional
unchanged run target cached. Global Safe unit9/9steps,1024/1024
(994root+29ABI+1CLI), /tmp/zt-dht-listener-safe-global.log. This does not label
process/browser cases as Safe. fmt build.zig/src/tests/bench audit passes;
native build4/4, /tmp/zt-dht-listener-build-final.log, cached after actual rebuild
/tmp/zt-dht-listener-build.log. No subsequent production Zig or SDK edits.

Full native SDK/browser graph65/65steps passes on CURRENT artifacts:
/tmp/zt-dht-listener-sdk-browser-global.log.135Bun+6Node unit tests;42native
runtime/runner combinations including the two new DHT runners and120TLS profile
cases;28actual browser/reference scenarios. Pinned official WebTorrent3.0.21
bundle db4dca98cd135c732eeffdede3cf5f8febd0585a0eba4dc4d1effa1b901f4c3d,
tracker11.2.3 (read-only Tofu node_modules reference) and Helium/Chromium156.
No Tofu edit, libtorrent removal or final benchmark was performed.
Command: caffeinate -is zig build test-sdk test-browser-network
 test-webtorrent-network test-webtorrent-client-network test-webtorrent-magnet-network
 test-webtorrent-seed-network -j1
 -Dtracker-reference=/Users/teyik0/Documents/Tofu/node_modules/bittorrent-tracker
 -Dwebtorrent-reference=/private/tmp/zt-webtorrent-reference-zEQlKk/package/dist/webtorrent.min.js
 --summary all.
Optional large libtorrent peer comparisons remain their earlier artifact cohort,
not reattributed to this addon; no final equal-condition performance gain claimed.

Audit-io3/3 /tmp/zt-dht-listener-audit.{json,log}, JSON exact copied to
io-runtime-audit.json. ONLY Engine total changes:28525312→28796864 (+271552bytes),
including173040service Workspace/98072cache plus control/options/alignment. This
reservation is present even when listening is disabled: a published structural
memory regression/tradeoff for startup-only allocation, NOT measured peak RSS.
All other audit fields unchanged. Existing32TCP/64slotacquire+release/peak16/
0held/0denied workload remains an I/O pool audit, not a tracing benchmark of all
routing traffic. DHT worker pool tests are separately scoped. Bindings buffer
budgets unchanged; JS snapshot allocation and kernel/browser memory are separate.

Linux CLI AND Node-API addon compile7/7 for x86_64-linux-musl, separate prefix
/tmp/zt-dht-listener-linux-x86_64; /tmp/zt-dht-listener-linux-build.log.
Both ELF64 artifacts compiled, NOT executed; Linux SDK/fs/runtime remains
unverified. No cross-build packaging overwrote macOS sdk/native.
Current native CLI SHA2d3e69861d897dff34d56630d640af51922e8e09407c269b2819a0b8b57582ec;
Mac addon58e1a7a0791149316e7bea922118cffd57ef919e5ad6009f1b5cdf9d2c225a4c
matches sdk/native packaged copy;
Nodebundle7d6abc5f7a921fad661e65dfe406fc2e3fe9e83d5f447536e60378d7bfdbc4fc;
browser6c6e8022e5588e4762f80aa3ec2d8daa76ea649a948964ae09d73189d514c08f;
WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea unchanged.
Linux CLIa40beec6ec6e539d3d4fc230b6377ae8852a51af30c3ae0ec5a4da18c55e48bd;
Linux addon9992ccc41ac5a11a99242d4e9763875cfe01a6185d5d4906813026b064de40f2.

Frozen source identities:
Listenerfd6decf5f32befa05face3064bf6783589bea5b9cca9c0c0a2166f6c957b6c28;
Statec4ada9815f9e9abd35b6498957a3ede2d68e7c0e7aa08c1fd7476e632cdaeb7e;
Server17fabf02dbb518606bf45d56df19fb90f9ef69c11411c388621b0c749ef17e60;
Engine3c9823c44a396d3dfed7d06f9ab4fdb15e023665ea2a377908bf53a551b0e811;
ABIcodec0521b519def1720abc11a8984ad0029bebd3bdd921ff88692a669d7c7185d4e5;
ABIenginee345fc95916f25c918589fd72a12e268610799cf3b3fdf5f1c1a062fddd4b902;
errors86fd60d17ed0147876bc56654ab2b19f92c88d189bba89b489a891d79e8b67c5;
SDKcodecc79a0a9e65d584389d7e02c37b16dd6f839c6213b8597e163ff93d6e99276ea6;
SDKengine47e28c4feee762a6f55c33f6ae731b096a94507ed5d2dbd103adb147187ec9cf;
network0c2777e0a5bf5ed6a52e36f1a273491c46469d89dcec1506724ff901c455aedc.

Before checks,7cold generated dirs losslessly archived:1255669760bytes recovered,
manifest-metadata-1793549941314711000.json /tmp/zt-dht-listener-cache-reserve.log.
After checks,10cold generated dirs archived:1227735040bytes recovered,
manifest-metadata-1793550971422445000.json /tmp/zt-dht-listener-cache-reserve-final.log.
Archives verified SHA/mode/symlink+fsynced manifest before generated originals
removed. Source/reference artifacts preserved, handles collected; no daemon left.

The Engine/SDK listener milestone is executable/tested, and matrix/budgets/docs
updated. Complete-project goal remains ACTIVE. Automatic public bootstrap,
external-IP consensus, complete unified lookup ownership, remaining transports,
browser parity, externally-owned direct Bun FFI restoration, Tofu migration and
fair final comparisons still prevent readiness/completion. No notification to
Tofu readiness recipient, publication or broad BEP-compliance claim issued.


## Shared-port concurrent uTP seeding checkpoint

The CLI now accepts seed-utp torrent address source [timeout-ms] [connections-limit].
Default1 preserves the legacy one-peer error contract;0 serves for the bounded
configured duration;1..128 bounds total admitted sessions, at most2 active.
This does not promise every admitted peer completed a download. Native Engine/SDK
still use TCP; uTP magnets, automatic fallback, IPv6, v2/hybrid transport integration
and browser/native parity remain unfinished. No Tofu edits/readiness notification.

New net/utp/multiplexer.zig routes one IPv4 UDP port through2 fixed endpoint slots,
64datagrams/slot,1500bytes/datagram plus initial SYN. Remote address/port and checked
connection IDs isolate traffic; duplicate SYN cannot refresh pending expiry,
overlapping IDs are denied, source/ID mismatch cannot release another slot,
generation wrap is explicit exhaustion. Saturation refuses admission or drops a
whole queued datagram with a counter; it does not acknowledge unprocessed data.
Stop wakes and waits for active accept/read/send operations, joins its dispatcher
and closes the socket. Owners must still join client futures and retain borrowed
storage until handle/stream teardown. Seeder cleanup follows that lifetime.
Stream gains shared-handle mode without changing old direct-client/listener APIs.
No allocation after startup was introduced into these bounded components.

Seeder owns2 private peer/parser/cache/transport workspaces, shared read-only
positional storage/catalogue, one random peer ID, and a bounded completion select.
Verification, transfer and close retain the original global1..60000ms deadline.
Resume source scanning now receives that deadline. Peer protocol/reset/timeouts
are isolated only in multi-peer/duration mode; local storage/integrity/resource
errors remain fatal after joined cleanup. Existing large-piece geometry retained.

Actual verification:
- fmt build.zig/src/tests/bench io_runtime passed.
- zig build -j1:4/4; /tmp/zt-utp-mux-build-final.log.
- full Debug zig build test -j1:17/17steps,1404/1405tests, one existing explicit
  macOS cross-IP skip; root1008, integration364/365, ABI29, CLI1, simulation2.
  /tmp/zt-utp-mux-test-global.log.
- ReleaseSafe test-unit:9/9steps,1038/1038; root1008+ABI29+CLI1.
  /tmp/zt-utp-mux-safe-global.log.
- SDK unit rebuild:12/12steps,135Bun+6Node cases; existing Bun entry still delegates
  Node-API. No direct Bun FFI restoration claim. /tmp/zt-utp-mux-sdk-unit.log.
- new real-process Zig scenarios:6/6 incl root,5scenarios,12s;
  /tmp/zt-utp-concurrent-network-first.log. Same CID65535 through two source ports,
  server ID0 wrap, first DATA gated while second completes;40001bytes and4MiB+123;
  forged-source/ID RESET isolation, capacity/reuse, duration deadline/port reuse,
  interrupted verified32768byte prefix plus7233byte resumed tail.
- frozen multiplexer isolated Debug11/11,Safe11/11; bounded seed0 fuzz10489runs,
  489unique. Binary instrumentation164/9272=1.77% is not module line coverage.
  /tmp/zt-utp-multiplexer-{debug,safe}-frozen.log and -fuzz.log.
  Earlier failed fuzz fixtures were corrected empty-DATA/head initialization;
  no hidden production change or discarded failure claim.
- seeder isolated Debug4/4 and Safe4/4; default error policy, duration expiry and
  invalid limit before source/bind. /tmp/zt-utp-concurrent-seed-{debug,safe}.log.
- optional independent uTP reference/CLI20/20 (9reference+11CLI),8/8steps;
  /tmp/zt-utp-multiplexer-libtorrent-verified.log. Focused paired references rerun
  AFTER final formatting:2/2,5/5steps; /tmp/zt-utp-mux-reference-final.log.
  Existing packet-loss/close cases retained. Both independent libtorrent clients
  are uTP-only and launched before waits; exact bytes and flush verified.

The original libtorrent driver exited immediately after cache_flushed_alert.
Two-client wire traces exposed premature UDP destruction: native FIN retransmitted
without peer ACK. Increasing a diagnostic post-client guard4s→12s failed to fix
this. The guard was restored4s; no native FIN, congestion or timeout shortcut.
Test-only C++ driver now pauses its torrent after flush and keeps session alive
up to5s until peer_disconnected plus all four live uTP gauges zero. These gauges
were verified against official libtorrent v2.1.2 src/session_stats.cpp. Revised
reference explicitly reports utp_drained:true; actual final ACK observed.
Original failures preserved /tmp/zt-utp-multiplexer-libtorrent.log,
-diagnostic.log and /tmp/zt-utp-pair-control-trace.log. Corrected focused trace
/tmp/zt-utp-pair-drain.log. This is a fixture teardown correction, not a native
performance win. No fair benchmark, congestion fairness or public-network claim.

Official references: BEP29 https://www.bittorrent.org/beps/bep_0029.html;
libutp2b364cbb0650bdab64a5de2abb4518f9f228ec44 utp_internal.cpp inspected, no
copied/vendored implementation or runtime dependency. Reference remains existing
libtorrent2.1.2/runtime2.1.2.0, TCP/DHT/LSD/UPnP/NATPMP/encryption/trackers disabled.
Original /tmp/zt-utp-reference preserved SHA
 dbb733d70cf650d46c587ea3764f68409d23f043303ba275938cd9a7cffea6bb;
original source backup /tmp/zt-utp-reference-original.cc SHA
 d472f923a1d8ac6167940dfc4b78b42123b1f5afb4a03988bf36768a00dd7dcd.
New test driver source39ba87ca138dd15976c2bdb9119dab1b422ca360a01f40fa7bee6bbddae20888;
/tmp/zt-utp-reference-drain binary
 eee3b3c2d03116bb339cee0191cb1feb9fee9bd21cbf147160a5070c41aedbb0.

Audit-io passed and docs/io-runtime-audit.json updated; existing fields unchanged.
Connection workspace240480,state304,Stream workspace241984,value440 (+32),
Multiplexer195616,download1473720,seeder3403208 (+1798368). Reservations are exact
Zig type sizes, not peak RSS; Engine remains28796864 because SDK is still TCP.
The32TCP/64balancedpoolacquires/peak16/0held/0denied workload is not a trace of
all uTP I/O. Mux warmed pool/lifetime tests separately passed. Bindings/JS/kernel
buffers and stacks are separate budgets. No final Linux runtime rerun this cohort.

Frozen sources:
Muxfe55e26b3cce957937db1a949cc4d074bc83cbf7f1d101f55fd41f70117d9d12;
Stream19ff5f8db78b2fbbb98f14a2ceb12e52e87fcf047225e0af1ce3bf3e0a783e21;
Seeder802fdff54ae5bca06b1760cbfb8a5a96ae37f10f508ae1a40de0bc32d919b934;
Concurrenttest7b06255b781b27c38466e1b0d4b324107fe1b3e2d323d25477a7817cbbb8e4cf;
Referencecases97e8e058061edfca15f0a84add4bd016f4cedf758d6c30bb108035996be06971;
Relay957b9d7035d1afdadf8ae1928724e652138e089ea211150aa6b38472cefec226.
Native CLI11b9f3004859f4b1050b961e8c62bf4e740318774b484561a560e8d5aa68d7a9;
Mac addon4faff1db1c6b27594b848a4985b6ef9f5acae7d56247dec1a86dea589d1d55e3.
Generated cold cache7dirs losslessly archived1258926080bytes, manifest
1793556358239792000, /tmp/zt-utp-mux-cache-reserve.log. No source/reference deleted.
All children and test processes joined. No commit/publication/Tofu change.
Complete-project goal remains ACTIVE; next step is transport integration into the
existing Engine metadata/swarm/streaming path, preserving its full contracts.

## Native streaming swarm uTP checkpoint

The existing public Zig swarm.transfer now accepts transport=.utp, default.tcp.
This preserves two workers, scheduler/availability/leases, upload cache, request
windows, verified storage, Stage, Live selection/priorities/ranges and progress.
It is not a separate CLI fetch wrapper. Engine/TypeScript and metadata resolution
still select TCP; persistent uTP SDK serving is not implemented. No Tofu change,
readiness notification, complete-project completion or performance claim.

Production changes:
- net/tcp.zig: explicit Transport enum, shared partial read, public exact/raw I/O,
  timeout/idle setters and bounded uTP finish without linger. Checked clock/deadline
  intersection keeps the configured operation bound and connection hard bound.
- net/utp/stream.zig: optional connection_finish_us separates a longer explicit
  lifetime from the initial connect/operation bound. Old CLI defaults and limits
  preserved. read_some returns prefixes/EOF without discarding application data
  when an ACK cannot be sent; prepared datagrams survive operation timeout and are
  flushed before the next connection mutation. Removed redundant tick before poll,
  because tick rejected a prepared send buffer while poll can resume it unchanged.
  Partial-read Timeout is recoverable; poisoned RTO exhaustion is ConnectionTimedOut.
  Exact legacy reads retain Timeout and partial-frame diagnostics.
- session/swarm.zig: one preallocated uTP workspace per worker, stable local
  connection union, common channel partial reads with existing25ms turns. Stage,
  idle, pending-window and cancellation deadlines use common setters. Found and
  fixed stale configured deadline while waiting for another worker's lease.
  CANCEL+FIN cleanup share one absolute25ms bound under cancellation protection;
  completion still follows joined workers and successful final file sync. Best
  effort FIN during cancellation is not a full ACK/drain guarantee.
- PEX publication reports actual connected transport (uTP0x14,TCP0x10). Forced
  uTP accepts initial IPv4 peers independently of flags; PEX-derived peers need
  bit0x04, IPv6 candidates are skipped without sockets or peer-error increments.
  Incoming validation/quotas unchanged; exhausted compatible candidates yieldNoPeers.
  Official flags verified https://www.bittorrent.org/beps/bep_0011.html.
- net/peer_failure.zig: remote uTP reset/closed, invalid handshake and datagram
  exhaustion retryable; partial reset/close retainsTruncatedFrame. Clock/state,
  capacity and local disk/integrity errors remain fatal. Standalone2/2passed.
- session/metadata.zig: deferred handshake now uses common raw channel instead of
  duplicate TCP-only loops. SHA1/SHA256 upgrade authentication retained; new memory
  channel test verifies observed hash and emitted identity. This is preparation,
  not an implemented uTP metadata fetch option.

Six real UDP scenarios in tests/integration/utp_swarm.zig, reached by test,
test-integration and focused test-utp-swarm-network; build-only target covers both
integration roots. Actual tests: complementary peers plus blocked final sync;
corrupt peer lease reclaimed by healthy connected peer; prioritized tail read
while first piece gated, then cancel/join/reopen/revalidate and missing-only resume;
selected file/ranges with no excluded-file storage; Stage4MiB+123bytes via CLI
seeder; injected final NoSpaceLeft never publishescompleted. Controlled peers
encode BitTorrent frames independently. Successful-path peer collection propagates
unexpected protocol/assertion errors; failure-path cleanup still joins work.
These are v1 loopback cases, not a native-v2/WebRTC/SDK-uTP or WAN-fairness proof.
Disk faults are injected through only the Job's real-I/O fileSync vtable entry,
not a physical disk failure.

Initial integration wiring imported zigtorrent into the older independent CLI
suite and hit duplicate ownership of crypto/testing/certificates.zig, before any
new scenario ran: /tmp/zt-utp-swarm-network-first.log. Corrected by a separate
integration root with only zigtorrent+executable options; no production fixture
exports or certificate source changes. First executable run6/6,5/5steps,1s:
/tmp/zt-utp-swarm-network-second.log. Subsequent formatting only; final full graph
and Safe run use the final source hash below.

Verification on frozen sources:
- fmt build.zig/src/tests/bench io_runtime passes, all children/tasks joined.
- zig build -j1:4/4steps, /tmp/zt-utp-swarm-build.log.
- initial test-unit1044/1044 (before seven new primitive tests),
  /tmp/zt-utp-swarm-unit-first.log. Final global Debug19/19steps,
  1423/1424tests, one prior explicit macOS cross-IP skip:
  root1021, ABI29, CLI1, independent process364/365, new swarm6, simulation2.
  /tmp/zt-utp-swarm-global.log.
- ReleaseSafe test-unit AND test-utp-swarm-network14/14steps,1057/1057tests:
  root1021+ABI29+CLI1+realUDP6, /tmp/zt-utp-swarm-safe-global.log.
- isolated primitives Debug19/19+Safe19/19:8oldTCP+2newTCP,3oldStream+5newStream,
  plus temporary wrapper. /tmp/zt-utp-primitives-{debug,safe}-final.log. Wrapper
  removed; all cases reached by final global unit targets. Tests include actual
  UDP renewal beyond the original500ms operation bound under2s hard lifetime,
  retained prepared ACK, exactabc/def prefixes, EOF/truncation/hard deadline,
  terminal-vs-operation timeout, cancellation, checked clock/.none/overflow and
  real TCP partial timeout/renewal. Earlier TCP9/9 smoke also passed.
- SDK unit rebuild12/12steps,135Bun+6Node, /tmp/zt-utp-swarm-sdk-unit.log.
  Current Bun entry delegates Node-API; direct Bun FFI remains externally owned
  regression work. It is not validated by running these Bun wrapper tests.
- Actual SDK TCP network/streaming scripts pass under BOTH Bun and Node:
  /tmp/zt-utp-swarm-sdk-{bun,node}-{engine,streaming}.log. Engine script covers
  real metadata/data, pause/resume, limits, cleanup and discovery/PEX/upload
  helpers; streaming checks priorities/live reads/repair. Four runner invocations,
  not four counted unit tests. No TypeScript API or reserved SDK source edits.
- Existing independent libtorrent2.1.2 uTP-only reference/CLI20/20,8/8steps,
  /tmp/zt-utp-swarm-reference.log;9reference cases+11CLI. Same pinned revised
  drain driver as prior checkpoint, source/binary unchanged. This rerun covers
  common Stream regressions, not a new libtorrent swarm scheduler comparison.
- Linux CLI AND Node-API addon cross-build7/7steps, x86_64-linux-musl,
  /tmp/zt-utp-swarm-linux-build.log, separate prefix/tmp/zt-utp-swarm-linux-x86_64.
  ELF artifacts compiled, NOT executed; no Linux SDK packaging overwrote Mac files.
- Browser network/reference cohort not rerun: browserJS/WASM SHA unchanged; WASM
  inspector/parity tests rerun by SDK unit. No current browser-UDP transport claim.

Audit-io passes. Only five fields change in docs/io-runtime-audit.json:
Engine28796864→29764800 (+967936bytes), magnet9603408→10087376 (+483968),
swarm4031896→4515864 (+483968), peer1364832→1606816 (+241984),
Stream440→456 (+16). Other values unchanged, including241984-byte transport
workspace,195616-byte mux,3403208-byte CLI seed workspace, runtime132032,
32slots/64balancedacquires/peak16/0held/0denied audit. This audit runs32TCP
exchanges, not all uTP traffic allocation tracing. New reservations exist even
while the SDK selects TCP; this is a published structural capacity cost, NOT RSS,
stack usage or performance gain. Bindings/JS, worker stacks and kernel buffers
remain separate. Central and feature budgets updated; DHT checkpoint size retained
explicitly as historical. Fair throughput/CPU/peakRSS/startup/read-latency comparison
remains unfinished.

Frozen sources:
TCP64e7967d3bae8c3b80f90604a2951ef6206b52f697015be99e07e8f5db780faa;
Stream4c84f665ca38b4d18f9b26047c57466a25e3823781365bfab1c61669fd174ab3;
Swarm03195c3f737cf482295a1b2a0032c4fb6a7edd235363599b92a72e61b484ee58;
Metadata228953eabcb68084714665abacddca5e03c5f23a886541943ade68cd73a41b24;
PeerFailurec3d117186eef8795e46ff30d65cc3d89c59137f31570a73b6fdf75dfcf9fa15c;
Integration273b648d39f5788be8a8fb6899fffff88c13212e9923d87626ab2b46f17ae66c.
Native CLI4f4793464fbba6c71e59c67fb372bf265214d3223b5c442a49c92aaf993f37b6;
Mac addon72d3c81cf011b872638af6f62fd48ffaa34ba6d066ffc09324d9cec01c70790b
matches sdk/native copy. Nodebundle7d6abc5f7a921fad661e65dfe406fc2e3fe9e83d5f447536e60378d7bfdbc4fc;
browser6c6e8022e5588e4762f80aa3ec2d8daa76ea649a948964ae09d73189d514c08f;
WASM5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea unchanged.
Linux CLI5846cd6a1dee9966e7507e311974beb8858fdc67e637ef16566ce27a93aa8a47;
Linux addondd1363b16a7735ef6b316e46374dc6a3fec73a471a6d2aa870aa780c7c3d28c1.

Cache pressure handled losslessly:12cold generated directories archived,
1244463104bytes recovered, manifest1793557362237838000,
/tmp/zt-utp-swarm-cache-reserve.log. After checks8more archived,
1291681792bytes recovered, manifest1793559080380882000,
/tmp/zt-utp-swarm-cache-final.log. Archives verified per-file SHA/mode/symlinks
and manifest fsynced before removing generated originals. Sources and independent
references preserved. No commit/publication/Tofu edits or broad compliance claim.

Complete-project goal remains ACTIVE. Next concrete work: propagate transport
through verified metadata/magnet resolution and native Engine/ABI/common typed
SDK, preserving pause/resume/selection/streaming/flush. Prefer reusing one already
reserved swarm transport workspace during metadata phase rather than adding a
second allocation/lifetime or silently falling back to TCP. Explicitly handle
unsupported hybrid/v2 and auto-seeding transport choices until those paths are
implemented. Persistent uTP serving, automatic transport discovery/fallback,
remaining native/browser transport parity, direct Bun FFI restoration owned by
external author, Tofu migration and fair final comparisons remain required.


## Native v1 uTP Engine and typed SDK download checkpoint

Completed before starting persistent incoming uTP seeding. Native Engine,
ZTE1 ABI and the common TypeScript SDK accept `transport: "utp"` for IPv4
v1 magnets; default remains TCP. Metadata authenticates the requested hash,
then reuses the first preallocated swarm transport workspace for data. Selection,
Live reads, immediate pause/resume and verified final-flush ordering are retained.
See [native uTP download](native-utp-download.md) for API, examples and limits.
No reserved Bun backend, dispatch, Node async bridge, Tofu or CI file edited here.
Bun still uses the existing Node-API bridge; no direct Bun FFI speed claim.

Real pause/resume testing exposed endpoint retention after incomplete FIN.
Cleanup now reserves5ms inside its existing25ms budget for a bounded RESET.
Two fixed final-ACK records release fully closed shared-port endpoints immediately,
retain recovery for1.5s, limit replies to64 each, validate address/port/CID/sequence,
and fall back to stream linger if full. CLI shutdown drains these records.

An independent libtorrent2.1.2.0 uTP-only SDK magnet test initially failed:
the unknown-v1 metadata client incorrectly advertised the BEP52 known-v2 bit.
Permission to authenticate a deferred hybrid upgrade is now separate from that
advertisement. Known-v2 metadata sets its bit explicitly. Hash authentication,
including hybrid upgrade negative cases, remains enforced. The corresponding
hybrid fixture was corrected rather than relaxing integrity or raising timeouts.
Both Bun and Node now receive exactly262267bytes from the independent peer.

SDK encoders use intrinsic Uint8Array lengths for source and TLS-root bounds;
spoofed byteLength getters cannot inflate allocation or hide oversize input.
Transport flags preserve existing header sizes and defaults, reject unknown
names/control flags, and retain unsupported uTP v2/hybrid/auto-seed refusals at
this checkpoint. Five error codes were appended without renumbering old codes.

Verification of the frozen download checkpoint:

- Required format/build/default test pass. Final default graph19/19steps,
  1444/1445tests, one explicit skip:1040root,31ABI,1CLI,364/365integration,
  six swarm and two deterministic simulation tests.
- Complete SDK graph60/60steps:144Bun unit tests,6Node unit tests,
  46network runner invocations including controlled and independent uTP under
  each runtime and120TLS profile cases. All pass.
- ReleaseSafe graph29/29steps,1078/1078tests plus four Bun/Node controlled/reference
  SDK runners pass. The later test-only close fuzz extension separately passes
  Debug15/15 and ReleaseSafe15/15; final default graph includes it.
- Explicit bounded close-state fuzz seed0:10445executions,412unique,
  265/30082instrumented binary points. This is not module line coverage.
  Target17/17tests, no discovered failure.
- Existing independent native CLI/reference graph8/8steps,20/20tests passes.
- SDK check and lint pass; intrinsic-buffer targeted suite30/30passes.
- Final Mac install+SDK13/13steps passes. Separate Linux x86_64-musl CLI/addon
  cross-build7/7steps passes; Linux binaries were not executed.

Logs retained in /tmp/zt-utp-sdk-{global-frozen,full-sdk-final,safe-final,
reference-cli-final,build-frozen,linux-build}.log and
/tmp/zt-utp-close-fuzz-seed0-target.log. Earlier failed observations remain:
ABI fixture integer cast, default DHT snapshot timing, hybrid fixture bit
assumption, and the independent peer's rejection of the false v2 advertisement.
The DHT correction changes only a test observation budget to three publication
cycles; no production DHT timing or SDK peer timeout changed.

Audit: Engine29764800bytes remains unchanged. Mux195784bytes and CLI seeder
3403376bytes include the two close records, each168bytes above the previous
reservation. Runtime132032bytes,32x4096buffers, peak16held,64balanced acquisitions
and releases, zero denial or outstanding buffers in the measured TCP32 workload.
This is an allocation/budget audit, not a universal uTP RSS or throughput measure.
Browser network was not rerun in this checkpoint. Its generated JS hash changed
with the error table; WASM remains the same. No performance gain is claimed.

Frozen source SHA256:

```text
4d79f31984422bd7761ca0d9ebdfa8aa64bab28e33d1268bd320c4a191942a75  src/net/utp/multiplexer.zig
6ebb888758aeeef32e2202e00f77781a175eaadecd8d24840d09e9a313af2606  src/net/utp/stream.zig
cb3b1a323507e12e45e54b4621133abb3905e5d8f40f5c5ba87579d2ff3f2507  src/net/tcp.zig
c7b8cbf85bd93770f51d92c1f9984372cd72baf17345b16661058f054363b8c7  src/session/metadata.zig
1590eaeb705903afefbf2fbc1408a961280baa544443b06cb91a8261c15277b9  src/session/magnet.zig
1052079c2d3f6878113a77bf96e3622986c740f1e876daf14f43b39c3d1510f2  src/session/download.zig
04c957adeb1c09e289c739c369a72a40d10435460defeb7ab087865f5db2f0d8  src/session/engine.zig
b17c0abcf1795ce55cfbdd5ba5dbe474cc3d5689237c34484f1b73e65f851eb2  src/session/swarm.zig
4b161b5d89743a1365c66a2afe6d36537110a323c4125ea57eedd82b33e2e6cb  src/session/utp_seed.zig
6e289640dfebaa19d867712048886e6d14fc484f29945cb5f2e42186d7f9af80  src/dht/listener.zig
ac6a0f614ee6c9f21512da2dc0a0c7647e6e42e64c71ffeeafe56ab4e86e873e  src/bindings/engine.zig
f90ef63a9c52eb60509bed973f50943d8d9d8ac7b59ee01515241cd18085f81d  src/bindings/errors.zig
1313cfc35706c81ac3e645472eb99589afc12f1749787de8b9caf36dbff2202a  sdk/src/types.ts
a38f4664dd6abe487fc2a0c27334b2ae2960f9bf897746b1230e831e80c878dd  sdk/src/engine_codec.ts
53cac1e217751cc9df77b1d4615ad1c992b20160f8a7f0b6db5171b009fc0bbc  sdk/src/seed_codec.ts
7420c76490a5701129422b127d366b8a488edd6d28d445757983d1c989e549cc  sdk/src/tls_codec.ts
38ceac78683094ec21a770376cd3ff62abf83716844ab05b0e219622956aa7c0  sdk/src/auto_seed_codec.ts
d054ed44e4fc4be42030410a95baf38be331a1e0b3dd2b2e64ff4af698ae4c31  sdk/src/v2_codec.ts
3e1ead810ad448f221b17fe2d0f79eea66f6ddca58fdf466003eef7e30df6a82  sdk/src/v2_auto_seed_codec.ts
3556cab7983c03f6aba2f753c1d81aa255a310b01b51add31d61800f751ceb70  sdk/tests/utp_codec.test.ts
36ac986deae3cd91bd57500095aaa3b2cede61802cf431287742fca88a403315  sdk/tests/utp_engine_network.ts
cb601ccd5903b0ca7b30291b81ab4b8fafe09821b1fa47dfb9e937176dfb71c3  sdk/tests/hybrid_peer.ts
```

Artifact SHA256:

```text
3673a7c407336f8cb1643d5874781859cd4b7f1d8b742ff3b7bbc1b280a81d8c  zig-out/bin/zigtorrent
d5f075051fd94436ca6e43bc4bf307ffcd5f903c62ae3d6a9a3708960a3f585f  zig-out/lib/zigtorrent.node
d5f075051fd94436ca6e43bc4bf307ffcd5f903c62ae3d6a9a3708960a3f585f  sdk/native/zigtorrent.node
a38912350371a68353708e9e0a7c5dafb971ba3f1d32715cf70ed8452c16154e  sdk/dist/node.js
c8cb8fcaa61839fc262d8b59586f24c66f550ca080c49f5dc6314de9fd00ddf8  sdk/dist/browser.js
5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea  sdk/native/zigtorrent.wasm
323d091574eb25c56f5281a692cb891351fd1881e3fe20160614bc0c5c039bd2  /tmp/zt-utp-sdk-linux-x86_64/bin/zigtorrent
7dcda98831ecea927127ac407ba5a05b38580347f3d2c7951fb6924417db3a6e  /tmp/zt-utp-sdk-linux-x86_64/lib/zigtorrent.node
```

Cache pressure was handled by verified cold-generated-directory archives only:
8/1308655616bytes (manifest1793560539995142000),13/1243131904
(1793561394082442000),16/1158569984 (1793564139689561000),
14/1261797376 (1793564581398150000). Manifests and per-file SHA/mode/symlink
checks precede generated-original removal. Source and reference artifacts remain.

Complete-project goal remains ACTIVE. Next: persistent incoming uTP seeding in
seed/Engine/common SDK, preserving announcements, counters, stop/join ownership,
source verification and automatic download-to-seed transition. Persistent traffic
must renew operation timeouts, while inactivity and finite CLI sessions remain
bounded. V2/hybrid uTP data, automatic transport selection, native WebRTC,
remaining browser parity, direct Bun FFI restoration, Tofu migration and fair
performance comparisons are still required. No Tofu-ready notification sent.


## Native persistent v1 uTP SDK seeding checkpoint

Implemented the real incoming v1 uTP server in seed/seed_server, rather than
wrapping the finite CLI. Engine.StartSeed, the existing ZTE1 seed headers and
SeedOptions accept transporttcp/utp, TCP by default. V1 automatic seeding carries
the same transport through download, final flush, source serving and offline
resume. V2/hybrid uTP remains explicitly rejected; no fallback or reserved
Bun/dispatch/Node-async edit. See [persistent uTP seeding](native-utp-seed.md).

The server shares source validation, metadata service, Live storage, progress,
tracker/DHT announcements and counters with TCP. Two private peers use one UDP
port. Mux and transport buffers join the startup-node/runtime-peer overlay only
after authenticated parsing. Handles are released once, accepted orphan handles
are collected, and client/accept jobs join before dispatcher stop. Normal finite
completion drains bounded closing records; cancellation avoids this linger and
preserves Canceled and late storage errors.

Corrected an existing persistent TCP/v2 behavior too: peer_timeout was a total
connection lifetime. Persistent operations now renew their bounded duration;
finite sessions retain min(peer,global) and a hard lifetime. Accepted uTP streams
without an explicit Channel setter still have a validated default operation bound.
Stage seed reads compute a fresh request deadline, restricted by a finite lifetime
if present. No recursion, runtime allocation, dependency or unbounded queue added.

Native selected tests: Mux/Stream/TCP Debug40/40 and Safe40/40. Seed/v2/auto
wrapper Debug45/45 final passes; Safe34/34 predates the final drain and one timeout
boundary test, so final root Safe verification is required below. Compile failures
were test fixture API/timestamp/optional-field errors, corrected before successful
runs. An immediate TCP port-rebind assertion was invalid because of TIME_WAIT;
UDP port reuse remains asserted. No production timeout was increased.

Real SDK default script succeeds directly under Bun and Node on first run:
corrupt source rejected before listening, two simultaneous subprocess clients
on the same UDP port, pause during gated transfer, resume/remove/close/rebind,
source slots plus Engine DHT coexistence, a measured transfer>1.5seconds with
500ms per-operation timeout followed by idle expiry, automatic seeding after the
original source handle and source file are removed, then another download after
offline resume. Tracker and reused two-node DHT fixtures check exact bound UDP
port, announcement lifecycle and resumed DHT identity. Processes, timers and
sockets are bounded and collected. Logs /tmp/zt-utp-seed-sdk-{bun,node}-first.log.

An additional independent libtorrent2.1.2.0 uTP-only client receives exactly
262267bytes from this persistent server under both runtimes, confirms
utp_drained=true and leaves the server running with correct counters; removal
releases the port. Optional test-utp-seed-sdk-reference is separate from ordinary
SDK tests. The reference C++ source/binary was not changed. Logs
/tmp/zt-utp-seed-sdk-reference-{bun,node}.log. These are interoperability checks,
not throughput/CPU/RSS comparisons or physical disk crash-durability proofs.

Read-only review found one further hostile-JS case: a Proxy has() trap could hide
transport:'utp' from the v2-only guard, silently encoding TCP. The common guard
now reads the value once without trusting property membership. Both v2 and v2
automatic paths have a negative regression test. Transport codec suite11/11,
full SDK typecheck395+69files and lint183files pass on the frozen code.

Measured reservations in docs/io-runtime-audit.json: Engine30073664bytes
(+308864), v1 seed.Workspace4055888 (+255568), auto-seed.Workspace4055896,
Stream472 (+16), Mux195792 (+8), finite CLI seed3403384 (+8). Magnet, swarm and
per-peer download workspaces remain unchanged. This is a declared memory cost,
not a gain. Runtime TCP32 pool audit has64balanced acquisitions/releases,
peak16held,0outstanding/denied. Bindings, JS and browser internal allocations
remain separate. The first combined install/SDK/unit graph22/22steps passes
1086/1086tests. Final required Zig graph19/19steps passes1458/1459tests, retaining
the known macOS127.0.0.2 cross-IP skip:1053root,32ABI,1CLI,364/365process,
6uTPswarm and2simulation. Full SDK and final Safe/build reports follow below.

Frozen production/test/build sources:

```text
ca196e31999cddfe806573112955d10c0a6a949d03269c63c87c45664fbeaabd  build.zig
140e4ae0a06276bc90c3a24dbecb959c59ae9ffe4977f2735196c6a648a15017  src/net/utp/multiplexer.zig
a0c08a19cb6775246b14a56c9f532122624a72b148645a72884bc008f1be7c0b  src/net/utp/stream.zig
4c994752eaeb7b37bb453a291ef938f7177285786db51be89994bd146eca6ee3  src/net/tcp.zig
550dab8edae1bf90619ec00aced10c0d7d80961a530a4a03e72e4e11091b56ba  src/session/seed.zig
36bdd6d1150a7442b0d8a756968c18d268cf10d7d3147dcb00c2d56b3d500a51  src/session/seed_server.zig
1f486f593d68946ab8bc1cd9a3bdbe736d0254384f28eded91628072c2e0c94e  src/session/v2_seed.zig
18edfc6c143267ee0b21b8d1f3786d284db71f4bc3b7b12f9b1f0171eb5c3e57  src/session/engine.zig
5f69a86a1daa2580a67c8f03a334e153e0125686bfbea0e3b30dd85464cb4d84  src/session/magnet.zig
58a10d49c445ac35c72dbf802a7b849d208e03c92212648592a38a10b7126fa9  src/session/staged_download.zig
346977623ffd8dc0a3426eeae7c4dd34fc2d013b7150a5dbcff125d6daec5c75  src/bindings/engine.zig
d1cf80d51e39a212113c180fd1e26c71a4e220fe50ba940b0453b8caf48048ed  sdk/src/engine_codec.ts
9ddf5f592667385652d7c61a3a9a529156913438b3f11a183a80d80d11ae003a  sdk/src/seed_codec.ts
94e0397e931a294c3b0694dc1ec024d680a31880f4396b4fdb2967e14311403a  sdk/src/auto_seed_codec.ts
84cc91644afa746d054f4f19836a3c552b9138897831320200094393caa6aa68  sdk/src/types.ts
15416acc9f823abb07974bb53166c3e976740a4fd5ecb178a0fd7fe5aa88b14a  sdk/types/types.d.ts
d38a091dac2b7df8cad792af36d8ca4d023d9ed90178b840fff15a2c969e7d06  sdk/tests/utp_codec.test.ts
e94743bdb80db34ab9c1d5ed369b39542dd1c0fe1fc67e92ccf2f6166ae3b301  sdk/tests/utp_seed_network.ts
dda79a2c184754dd68aca9918d0963e47c5b526e661d7b191cc6e1c75025392c  sdk/tests/dht_seed.ts
229a37c59fc54ba97632e1636f4785e55a4f0e0cbfd8cb3e9faaec10512afccb  sdk/examples/seed.ts
```

Cache reserve:12cold generated directories archived and verified,1249538048bytes
recovered, manifest1793566061339250000; then16/1117790208bytes,
manifest1793566702939920000. Sources and independent reference artifacts preserved.
No commit/publication/Tofu edits. Goal remains ACTIVE; no complete-engine or
Tofu-ready notice sent. Full regression completion and next concrete gaps follow.

Read-only next-milestone map: native v2/hybrid uTP requires all three successive
connections, not only the data transport: metadata.fetch_v2, v2_layers.fetch and
v2_download. A reserved transport workspace in v2_download can be borrowed during
the earlier phases. Keep its established connection at a stable address when
creating a Channel; passing the union by value would borrow a temporary Stream.
Replace raw-writer helpers in v2_download/v2_layers/v2_seed with Channel.write_all,
and make useful-progress/pending-request deadline updates affect uTP as well as
network. Preserve hybrid SHA256-prefix then SHA1 namespace retry/authentication,
selection, padding/proof checks, Stage and final flush. Known-v2 handshake bits
are currently inconsistent across these paths: verify against official BEP52 and
an independent peer rather than preserving a test assumption as compliance.

For direct v2 ABI opcodes15/17, bit1 is already selected_files: uTP must use bit2
(value4), with mask7 preserving bit0 resume. Magnet starts and standalone seeds
keep their existing bit1 transport. v2 seed can reuse the tested Server/Mux model;
auto_seed_v2 and catalogue-resume paths must propagate transport too. Estimated,
not yet implemented/measured: v2_download.Workspace1754928, v2_magnet9285008,
v2_seed4581200bytes. Main slot still appears dominated by v1 magnet; automatic
seed workspace would grow. Test exact sizes once implemented. Real validation must
include pure/dual/BTIH hybrid UDP-only metadata/layers/data, bad proofs/SHA1/padding,
large Stage/resume/priority/live reads, both seeding namespaces concurrently and
libtorrent2.1.2 with TCP disabled in both directions. This closes one gap only:
automatic transport selection, native WebRTC, remaining browser parity, externally
owned Bun FFI, full Tofu migration and fair comparisons remain outstanding.


Persistent-seeding final verification, frozen sources above, Zig0.17.0,
Bun1.4.4 and Node24.4.0 on macOS ARM64:

- Required format passes, including tests and the audit source. Default Zig graph
  19/19steps,1458/1459tests, the known macOS cross-IP skip only;
  /tmp/zt-utp-seed-global-final.log, collected exit0.
- Full SDK plus both optional independent reference directions65/65steps:
  146Bun unit tests,6Node unit tests,50actual network runner invocations,
  including120TLS profile cases. Ordinary seeding script and both reference
  directions succeed on each runtime. /tmp/zt-utp-seed-full-sdk-final.log exit0.
- ReleaseSafe35/35steps,1092/1092tests:1053root,32ABI,1CLI,6uTPswarm,
  plus eight Bun/Node controlled/reference uTP script invocations;
  /tmp/zt-utp-seed-safe-final.log exit0. This includes the final normal-close
  drain and finite-timeout boundary changes that predated only Debug in the child.
- Existing finite CLI/reference graph8/8steps,20/20tests (9reference+11CLI),
  /tmp/zt-utp-seed-cli-reference-final.log exit0. Nullable persistent lifetimes
  therefore retain the tested finite CLI behavior and independent interoperability.
- Default Mac install+SDK restored13/13steps after Safe; separate Linux
  x86_64-musl CLI+addon cross-build7/7steps succeeds. Linux was not executed.
  /tmp/zt-utp-seed-{build-final,linux-build}.log.
- SDK check395+69files and lint183files pass. Codec11/11 includes the Proxy
  regression. Final20source/test/build hashes all verify unchanged.
- Allocation audit3/3steps; stdout captured separately from build stderr after
  merged output obscured its JSON prefix. Valid /tmp/zt-utp-seed-audit.json is
  recorded as docs/io-runtime-audit.json; no invented measurement from the
  truncated merged log. Browser JS and WASM hashes remain unchanged from the
  preceding checkpoint; browser networking was not rerun here.

Final artifact SHA256 (Mac node addon equals sdk/native copy):

```text
19460563848630f4da463cdb105fcf774405ee0adcb8db1a1c7efd48318e5b3d  zig-out/bin/zigtorrent
a4dae08629f02cfe058d01de73aba06598bba39820c1c038aa108e34561170e4  zig-out/lib/zigtorrent.node
a4dae08629f02cfe058d01de73aba06598bba39820c1c038aa108e34561170e4  sdk/native/zigtorrent.node
d9446b17be50d9be5f9404109ecfaa1b1b6a2db2edf4c659b8089dfbd770da66  sdk/dist/node.js
c8cb8fcaa61839fc262d8b59586f24c66f550ca080c49f5dc6314de9fd00ddf8  sdk/dist/browser.js
5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea  sdk/native/zigtorrent.wasm
3c222c682020654bbd8ec1d07285e3eed00c5ef1c5894e288ff9b6b5ce0a77a7  /tmp/zt-utp-seed-linux-x86_64/bin/zigtorrent
59bb32eaee5810d5ff8aebc83dd46f2dee0edc525bed7e956965b9be8b94d9c0  /tmp/zt-utp-seed-linux-x86_64/lib/zigtorrent.node
```

After verification16additional cold generated directories were losslessly
archived,1113333760bytes recovered, manifest1793567629940992000,
/tmp/zt-utp-seed-cache-final.log. Sources, installed artifacts and independent
reference remain. Every child and exec session was collected. No remaining
failure in the checks above; no publication, commit or Tofu edit.

Remaining limits are substantive: v2/hybrid uTP metadata/layers/data/seeding,
automatic TCP/uTP choice, IPv6 uTP, WAN congestion/fairness measurements, native
WebRTC and WS(S) tracker transport, remaining native/browser parity, dynamic file
selection/persistence gaps in the broader matrix, direct Bun FFI restoration
owned externally, complete Tofu migration/validation and fair final benchmarks.
Maximum simultaneous tracker+DHT announcements and two peers on each of two
uTP services are not exercised by the new fixture; Stage uTP persistent serving
needs its own large-piece network cohort. Existing integrity/flush-failure tests
and core Stage tests do not substitute for those exact cases. No complete BEP29
or complete Tofu replacement compliance claimed. Goal remains ACTIVE, with the
v2/hybrid transport plan above as the next concrete implementation milestone.


## Native v2/hybrid uTP implementation checkpoint — final regression in progress

The previous goal turn delivered verified persistent v1 uTP seeding. This turn
implements actual native v2/hybrid UDP metadata, authenticated Merkle layers,
data and incoming seeding, rather than only exposing options. TCP remains the
default. src/session/v2_download now owns a241984-byte transport workspace,
borrowed during metadata and layers before data starts. Established TCP/uTP
connections stay at stable addresses. Raw hash/data replies use Channel.write_all;
useful-progress/oldest-request deadlines cover both transports. Hybrid SHA256
namespace then SHA1 retry/optional upgrade preserves dual authentication.

metadata.V2Options, v2_resolve and v2_layers accept the supplied transport/workspace
and reject overlapping source/node/hash/frame/output buffers before sockets.
Engine/magnets/hybrid cache, seeding and automatic seeding propagate the choice
through fresh and retained catalogue paths. Pure v2, dual and BTIH hybrid use the
existing typed API. Direct v2 opcodes15/17 use bit2(value4) for uTP: bit1 already
means selected files, bit0 resume. Seed and magnet starts keep their existing
transport bit1. Existing header sizes and default bytes remain unchanged.

New real SDK scripts cover all routes, file selection including empty sets,
verified reads, reopening verified output without a reachable peer, automatic
seeding/offline resume and4/64MiB Stage under Bun/Node. The independent optional
script runs libtorrent2.1.2.0 with TCP disabled in both directions. Each runtime
passes pure btmh, hybrid btmh/dual/btih and two reference-client downloads.
SDK real bytes are72770; reference hybrid wire download89153 includes16383bytes
of virtual padding, with every real file compared exactly. These are not speed
comparisons. New targets test-v2-utp-sdk-network and test-v2-utp-sdk-reference
(-Dutp-reference=PATH) are reviewable and the ordinary network target joins SDK CI
through the existing test-sdk graph. No CI, Tofu, reserved Bun/dispatch/Node-async
or C++ reference modification.

Focused native checks: download Debug29/29+Safe29/29, resolution Debug60/60+
Safe60/60, seeder Debug25/25+Safe25/25. Actual UDP includes metadata corruption,
Merkle layer corruption, fallback/upgraded hashes, leaf replies, renewed deadlines,
concurrent hybrid namespaces, a4MiB Stage and a128-leaf proof fragmented across
several datagrams. First combined install/SDK/unit22/22steps,1099/1099passes.
Transport codec13/13passes, including bigints/empty selection/flag combinations,
Proxy membership and changing getter cases. Typecheck399+69files/lint187pass.

Rapid serial SDK use exposed a real admission defect: two accepted endpoints
could both linger after the two closing records filled; SYNs at0/1seconds were
lost and the next retransmission missed the3second handshake bound. Fixed by a
separate fixed queue of TWO pending SYN records, in addition to TWO accepted
endpoints and TWO final-ACK records. FIFO promotion occurs on available capacity,
without a second SYN. Duplicate SYN does not refresh its3second age; queue/full/
expiry and address/CID collisions stay bounded. No increased timeouts, RTO,
congestion settings, worker count, stack size or tombstone count.

The first admission Debug attempt overflowed a256KiB worker stack because a
value scan copied the approximately192KiB endpoint array; the scan now borrows
pointers instead. Debug19/19+Safe19/19 then pass. True root fuzz target seed0:
10482executions,420unique,309/30794instrumented binary points(1.00%, not module
line coverage),21/21tests, no failure. All child sessions/wrappers collected.
One existing process test assumed a SYN arriving during saturation was dropped.
It now verifies that exact SYN is later admitted without retransmission, resets
that accepted peer and retains the healthy-client, wrong-source/wrong-ID and
recycling checks; quota4 correctly counts this additional accepted connection.
The focused concurrency graph5/5,6/6tests passes. Full default verification
initially1473/1475(1skip,1failed old-contract case), final rerun is pending below.

A post-admission SDK graph initially hit wall-clock harness deadlines across host
suspension. Test log06:34→07:00local and cache job06:34→06:52 were unusually long;
power logs confirm Deep Idle/maintenance sleep and wake at09:00. The same SDK
script passes in an awake quiet run without code or deadline changes; the same
network/reference graph then passes17/17steps, both runtimes, including4/64MiB.
One earlier test wrongly tried resume(handle) after a completed transfer: existing
Engine returns TransferNotPaused. The fixture now removes that handle and starts
with resume_existing=true against a closed peer port, preserving the contract.
Cleanup invalidates removed handles before a potentially failing start so errors
are not masked by InvalidTransferHandle.

Current measured audit on macOS ARM64: Engine31130432, v1 seed4058968,
v2_download1754928, v2_magnet9285008, v2_seed4584280, Mux198872,
finite CLI uTPseed3406464bytes. Mux delta over previous195792 is3080bytes,
not the child's arithmetic estimate3088. Pending storage is3104bytes with old
endpoint fields/alignment removed; capacity2 is included in audit JSON. Engine
increases1056768bytes over the prior30073664 reservation. Runtime/pool, v1 magnet,
swarm and per-download-peer reservations remain unchanged. Binding/JS/browser
allocations remain separate; no throughput/RSS gain claimed. Final global/SDK/
Safe/build and artifact hashes will be appended after completion.

Disk saturation temporarily prevented even log creation. Initial exact-content
cache/archive dedup found no matching originals. Three disposable emitted-cache
copies were verified byte-for-byte against preserved installed Mac CLI/addon/WASM
and removed, freeing107536384bytes; all installed deliverables remain intact.
Then16small cold-generated directories were durably archived with per-file
SHA/mode/symlink verification,84754432bytes recovered, manifest1793607984536947000;
then5larger directories1212731392bytes, manifest1793608043913211000. Earlier
reserve manifests1793568343795990000(16/1108344832) and1793597693700028000
(5/1228128256) remain. Sources and reference artifacts were not removed. This
was routine reversible generated-cache maintenance, not a source cleanup.

Frozen sources/tests/build:

```text
df3390b22337b363dc4373a89810cc9f4c3deb209bdb14fff6b4715627849178  build.zig
484cfaf1cabfde027433e0cae933fc529d90bc7d96a9e18a0265eea68824af76  bench/io_runtime/main.zig
9cc3eb848fc4b033a0e18b0ac7d79137e7e4aecd6a1c1c26f93320021627f445  src/net/utp/multiplexer.zig
d3ebf9c5ef4b8372485ce1f3bfe360c587dd383f15075a7637d2f979ce125d88  src/session/metadata.zig
35bdeff5844cfde6312862627e3490eeb31b7a203015c170a100a2286e46e46d  src/session/v2_download.zig
b2455dad2225084621e78ca3499f5e8e9a57d14dee2167091d1f7bfdbfe23176  src/session/v2_layers.zig
c6b513efe687a1d7fdc8fa6ebe6c361f80be5dc2860e444b9442e8b40bac38a1  src/session/v2_resolve.zig
8f6ea74ea4d0e51533b0a77fb2497fdd39a183df8da6c63e4c1cf0916ec36812  src/session/v2_seed.zig
2c5ece61c4b49878a27f79df81f8ae35df0ed235fd90f4ce16d46c204044aea3  src/session/auto_seed_v2.zig
9b69fe322cb32e7f2a34318ad4b04ec4182906938e95545797f0c92e9d61ad20  src/session/v2_magnet.zig
478b35c0cf802979dad038dc2b05831b23af29dcf8082b59f04d6d3fcc86de0c  src/session/hybrid_magnet.zig
24986bf3a55f5db3e83f6c32d82c729c93def9065524d67aefbbec4b85c16a28  src/session/magnet.zig
9243cd0afd3f33105d370ff2abda6d5279cd3e10cccad24b8eb55880eb7c6c8b  src/session/engine.zig
ed4469cf627cf6c960daa0f82b496353f1a93f016ece77242ef8cbeed6c7f8c8  src/bindings/engine.zig
5e412565e5a7b27ded008178c751bc2cc69415e23493c26e0c349eb3efa76fbb  sdk/src/engine_codec.ts
ac536a6f46c8423904bae9fb6206aab43944c82875cd034131913aa590191c01  sdk/src/v2_codec.ts
778bdb3157ce5d2d00567ae05d33cbb23d4f3cbef7d99a424674d259d789fc64  sdk/src/v2_auto_seed_codec.ts
a1266f341ec07e99a34be1ea2004a7d3ff5af988ad431e062c95b093772eeba3  sdk/src/types.ts
70e92efea5b57d7096e6e56521dce8947025ad6b652f78232af5f0d71a5447bb  sdk/types/types.d.ts
79631f1e1f99cc8ef06d0231fbd929589db2113d2ec11e7300e07c828ddaf46e  sdk/tests/utp_codec.test.ts
f60cf7727d34cc16ab276c4cb49136620219626cf2614c4c2f797acff5edd81b  sdk/tests/utp_engine_network.ts
27d1d7dd71d3449304f61e506d0444f030580de66850af322d2fefa69e194a56  sdk/tests/v2_utp_fixture.ts
8cbd83d15382a22955cca9ef7dece05df8b3a2e4084f2b81cba7e07daf0ff07d  sdk/tests/v2_utp_network.ts
1b45fb4f75d4c77a3b23aef5b4c13f5578bb4b11adb1783761d5fd2e04fcc98e  sdk/tests/v2_utp_large.ts
463fc117daa8174ad86a397a588500d0977d7b8731eb777f5b24758b46f574d6  sdk/tests/v2_utp_reference.ts
85dec70cdc7c4d1f15cf0d9165a7c60a85b376b1bb829a9480fed8435757e228  tests/integration/utp_concurrent.zig
```

Goal remains ACTIVE. Native automatic transport selection, IPv6 uTP, native
WebRTC/WS(S), remaining browser parity, externally owned Bun FFI, Tofu validation
and fair final comparisons remain required. No Tofu-ready notification sent.


Post-checkpoint verification evidence: full default graph initially reached a
single old-contract raw-SYN test failure; after its explicit retained-admission
assertion, focused concurrency6/6passed. A generated-cache dedup temporarily
removed three emitted copies still referenced by Zig's cached-output metadata;
checking cache returned FileNotFound rather than regenerating them. All three
were restored byte-for-byte at their original paths from the preserved installed
CLI/addon/WASM, with SHA256 verification. No installed artifact was missing.
Default graph then passes19/19steps with370/371freshly executed process/swarm
tests (known macOS cross-IP skip). Unit1068+ABI33+CLI1 and simulation2 are cached
from identical verified code; the complete logical cohort is1474/1475, rather
than claiming all were rerun in that invocation.

Full SDK plus three optional reference targets passes72/72steps:148Bun unit
cases,6Node unit cases,56network runner invocations including120TLS profile
cases. The new controlled v2/hybrid scripts and4/64MiB Stage pass on both
runtimes, as do all independent reference directions. Sources remain unchanged.
Logs /tmp/zt-v2-utp-{global-verified-restored,full-sdk-final}.log.

The first combined Safe graph hit NoSpaceLeft while compiling ABI tests and a SDK timeout plus a large-piece reference failure during that run. No timeout or assertion was increased.
Cold-cache reserve was expanded before retry: batches6/1392783360bytes
(manifest1793609673080127000),7/1223327744(1793609681644565000),
8/1306701824(1793609689741540000),9/1253969920(1793609695698161000).
The three current emitted copies were excluded from archival. Safe64MiB pure
and hybrid SDK rerun alone succeeds, /tmp/zt-v2-utp-safe-large-quiet.log.
Safe test-unit then passes9/9steps with33fresh ABI cases; previously successful
identical-code root1068 and CLI1 are cached. Final Safe network cohorts, native
artifact restoration and Linux cross-build follow once completed. This is a
verification-environment/resource incident, not evidence of a proved protocol
failure or a license to hide one; the failed logs remain available.

## 2026-11-02 — Passive uTP closure correction after v2 integration

The remaining Safe large-piece reference failure was reproducible with ample disk
space and a quiet host, so it was investigated as a transport failure. Both
independent clients exited successfully with exact4194427-byte content and a
confirmed uTP drain; the native seeder subsequently timed out waiting for its
own FIN acknowledgement. Packet traces showed a standalone ACK of the client's
FIN preceding the server FIN. Pinned libtorrent2.1.2 utp_stream.cpp#L3179 can
remove a detached socket after its own FIN is acknowledged. This was a native
passive-close race, distinct from the earlier disk-full/host-sleep incidents.

Connection now supports an explicit deferred final-ACK policy. Seeders opt into
Stream.close_on_eof; generic streams retain half-close by default. Only an
application read reaching real EOF requests the closing FIN, and outstanding
application data must be acknowledged first. Non-FIN packets temporarily ACK the
sequence preceding the remote FIN; the native FIN carries the full final ACK.
Ready FIN takes priority over standalone STATE. Prepared datagrams, zero-window
probes, congestion/RTO and timeout limits remain unchanged. No success counter or
FIN acknowledgement is fabricated. All three seeders opt in: finite CLI uTP,
persistent v1 and persistent v2/hybrid.

Focused final validation: Connection38/38 Debug and Safe, Stream15/15 Debug and
Safe. Deterministic tests cover pending data, peer deletion immediately after its
FIN ACK, lost FIN/retry, zero window, prepared datagram immutability and default
versus opt-in half-close. The root connection fuzz target executes21329runs,
1329unique inputs, zero crashes,38/38tests; log
/tmp/zt-utp-close-fuzz-10000.log. The two-client reference target passes three
Safe executions after correction; final log
/tmp/zt-utp-safe-pair-fixed-final.log. Failure diagnostics in Zig integration
remain bounded and print only on error. All child processes and temporary test
wrappers are collected.

Final-source test-unit/install/sdk passes22/22steps,1107/1107tests, including
1073root cases,33ABI cases and1CLI case. Sources are frozen in
/tmp/zt-v2-utp-close-source-sha256.txt. Full default/SDK/reference, Safe network,
audit and artifact verification are in progress; results follow below when
collected. The project goal remains active and no Tofu readiness is declared.

Final Debug default + entire SDK + three optional reference targets passes
90/90steps on the frozen passive-FIN sources. Fresh Zig executions372/373 with
one known macOS cross-IP skip; the1107unit cases are cached from the successful
same-source test-unit run above, yielding1479/1480 logical Zig cases overall.
Do not count the cached unit cohort as fresh in this graph. Bun148unit and
Node6unit cases pass, plus56actual SDK network runner invocations including
120TLS profile cases. Both runtimes pass controlled v2/hybrid uTP4/64MiB and
all twelve new v2/hybrid independent-reference transfers. The v1 SDK outgoing
and persistent incoming independent-reference targets also pass. Log
/tmp/zt-v2-utp-close-global-sdk-final.log. SDK native TypeScript checking passes
399implementation and69consumer files; lint checks187files without changes.

Final Safe unit/install/sdk passes22/22steps,1107/1107tests (1073root,33ABI,
1CLI). Final Safe uTP network graph passes43/43steps,32/32Zig tests and14actual
SDK runners: controlled/reference v1 outgoing and incoming plus v2/hybrid
controlled4/64MiB and reference in Bun and Node. CLI/reference20/20, shared-port
concurrent6/6 and swarm6/6 are included. Logs
/tmp/zt-v2-utp-close-safe-{unit-build,network}-final.log. The independent
large-piece two-peer reference case is green on this final graph as well.

Final Debug audit passes3/3steps, saved as docs/io-runtime-audit.json from
/tmp/zt-v2-utp-close-audit.json (stderr separate). Structure sizes remain exactly
as the pre-FIN admission audit: Engine31130432, Connection304, Stream472,
Mux198872, v1seed4058968, v2seed4584280, v2download1754928, v2magnet9285008.
The new flags occupy existing padding. TCP32 workload still64balanced
acquisitions/releases, peak16held,0outstanding/denied. This does not audit every
uTP/Stage/JS path or establish process RSS/performance gains.

Final Mac format and default `zig build` pass; SDK restored to native Debug
(9/9SDK steps). Linux x86_64-musl install/addon cross-build passes7/7steps
under /tmp/zt-v2-utp-linux-x86_64; Linux artifacts were not executed. The Mac
addon installed and packaged copies match. Browser JS/WASM hashes remain unchanged,
so browser networking was not rerun for this native-only checkpoint.

Final source/test snapshot after passive-FIN correction:

```text
df3390b22337b363dc4373a89810cc9f4c3deb209bdb14fff6b4715627849178  build.zig
484cfaf1cabfde027433e0cae933fc529d90bc7d96a9e18a0265eea68824af76  bench/io_runtime/main.zig
48c5dc9ab7b3e2d6a83c3c8e5e2a9e5b68d1255c3422a79cc84050394443685a  src/net/utp/connection.zig
f41b31f15cafb7ff01d2b54a7ff92c62f71d622377215c5602efe5baa43e44a3  src/net/utp/stream.zig
9cc3eb848fc4b033a0e18b0ac7d79137e7e4aecd6a1c1c26f93320021627f445  src/net/utp/multiplexer.zig
d3ebf9c5ef4b8372485ce1f3bfe360c587dd383f15075a7637d2f979ce125d88  src/session/metadata.zig
35bdeff5844cfde6312862627e3490eeb31b7a203015c170a100a2286e46e46d  src/session/v2_download.zig
b2455dad2225084621e78ca3499f5e8e9a57d14dee2167091d1f7bfdbfe23176  src/session/v2_layers.zig
c6b513efe687a1d7fdc8fa6ebe6c361f80be5dc2860e444b9442e8b40bac38a1  src/session/v2_resolve.zig
4071ef862eda60948c5bf9ad4e91cf6ecd450eb4f83e619590753dd3f8464861  src/session/v2_seed.zig
2c5ece61c4b49878a27f79df81f8ae35df0ed235fd90f4ce16d46c204044aea3  src/session/auto_seed_v2.zig
9b69fe322cb32e7f2a34318ad4b04ec4182906938e95545797f0c92e9d61ad20  src/session/v2_magnet.zig
478b35c0cf802979dad038dc2b05831b23af29dcf8082b59f04d6d3fcc86de0c  src/session/hybrid_magnet.zig
24986bf3a55f5db3e83f6c32d82c729c93def9065524d67aefbbec4b85c16a28  src/session/magnet.zig
9243cd0afd3f33105d370ff2abda6d5279cd3e10cccad24b8eb55880eb7c6c8b  src/session/engine.zig
277c09b24c6ff658fd44cd929c399a0a4f9f26f3be1f3fc84a233a2e768519b4  src/session/seed.zig
819441498976d421120d2fb50c1987edd98ae6eceb491b3bddccd7ce91253912  src/session/utp_seed.zig
ed4469cf627cf6c960daa0f82b496353f1a93f016ece77242ef8cbeed6c7f8c8  src/bindings/engine.zig
5e412565e5a7b27ded008178c751bc2cc69415e23493c26e0c349eb3efa76fbb  sdk/src/engine_codec.ts
ac536a6f46c8423904bae9fb6206aab43944c82875cd034131913aa590191c01  sdk/src/v2_codec.ts
778bdb3157ce5d2d00567ae05d33cbb23d4f3cbef7d99a424674d259d789fc64  sdk/src/v2_auto_seed_codec.ts
a1266f341ec07e99a34be1ea2004a7d3ff5af988ad431e062c95b093772eeba3  sdk/src/types.ts
70e92efea5b57d7096e6e56521dce8947025ad6b652f78232af5f0d71a5447bb  sdk/types/types.d.ts
79631f1e1f99cc8ef06d0231fbd929589db2113d2ec11e7300e07c828ddaf46e  sdk/tests/utp_codec.test.ts
f60cf7727d34cc16ab276c4cb49136620219626cf2614c4c2f797acff5edd81b  sdk/tests/utp_engine_network.ts
27d1d7dd71d3449304f61e506d0444f030580de66850af322d2fefa69e194a56  sdk/tests/v2_utp_fixture.ts
8cbd83d15382a22955cca9ef7dece05df8b3a2e4084f2b81cba7e07daf0ff07d  sdk/tests/v2_utp_network.ts
1b45fb4f75d4c77a3b23aef5b4c13f5578bb4b11adb1783761d5fd2e04fcc98e  sdk/tests/v2_utp_large.ts
463fc117daa8174ad86a397a588500d0977d7b8731eb777f5b24758b46f574d6  sdk/tests/v2_utp_reference.ts
85dec70cdc7c4d1f15cf0d9165a7c60a85b376b1bb829a9480fed8435757e228  tests/integration/utp_concurrent.zig
f1acc1136ed22578d2600af5573234a9381ea704920c4b50a7f0ddbd964e5be2  tests/integration/utp.zig
9958d2e621590cce4305c936b5c45f6815b5cb7b3c4cd84334873339923fe574  tests/integration/utp_relay.zig
```

Final verified artifact snapshot:

```text
9a00b8fa0ad8344c8eccabc635d6af2e6d53d32104564bd37740896e5c88fddb  zig-out/bin/zigtorrent
0236cccf82bf7fa8112c0e2b59f54dd2d13b5d3a18470560dacc4bacb57c544d  zig-out/lib/zigtorrent.node
0236cccf82bf7fa8112c0e2b59f54dd2d13b5d3a18470560dacc4bacb57c544d  sdk/native/zigtorrent.node
6e0aedf9aaf2b7f79217e0b751cdc4f535ccd18d447b372197e8eab509e96ccd  sdk/dist/index.js
e63815a291281413eacd500135c83abafac1eac3f51ee3b20df1fc39b86e1fe3  sdk/dist/node.js
c8cb8fcaa61839fc262d8b59586f24c66f550ca080c49f5dc6314de9fd00ddf8  sdk/dist/browser.js
5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea  sdk/native/zigtorrent.wasm
ce8cab7f3140c2d41ee08437be204bbbf816aa12ac6f0350497692c691e08f25  /tmp/zt-v2-utp-linux-x86_64/bin/zigtorrent
80f4a4cda61d2995b1049f05cbf51dc54442d4e17363f84446b65cafbb813a4f  /tmp/zt-v2-utp-linux-x86_64/lib/zigtorrent.node
```

All final verification processes are collected. Goal remains ACTIVE. Next
implementation milestone exposes the already-tested native transport through CLI
v2/hybrid/magnet/metadata commands, with a terminal --transport=utp|tcp flag
that preserves positional arguments and existing output contracts. Native WebRTC,
automatic transport choice, IPv6 uTP, browser parity, externally owned Bun FFI,
Tofu integration and complete equal-condition benchmarks remain outstanding.
No Tofu readiness notification is warranted yet.

Official BEP repository HEAD rechecked2026-11-02 via git ls-remote remains
7b7b41f46d57ff1d1cb1e24ed6e9bacfbf958c06, matching the full inspected corpus.
The matrix keeps all56numbered documents plus reserved13, including documents25
and37 omitted by the website index; no new protocol completion is inferred.

Before the CLI milestone,16old generated test-temporary directories were
archived with content/mode/symlink verification and durable manifests before
removing their disposable originals, recovering848007168bytes. Manifest
.zig-cache/cold_tmp_archive/manifest-tmp-1793613026636716000.json;
log /tmp/zt-cli-utp-cold-tmp-archive.log. Production sources, reference binaries
and installed artifacts were untouched. This avoids another disk-full compile.

## 2026-11-02 — CLI explicit peer transport

CLI now accepts terminal --transport=utp|tcp after required and optional
positionals on v2 transfer/seed, raw metadata and magnet commands including
DHT/TLS wrappers. TCP remains default; mandatory flag-looking paths are literal.
Global parsing precedes Runtime.init and returns borrowed argv slices. Unknown,
duplicate/nonterminal/bare flags fail InvalidTransportOption; unsupported commands
or contradictory legacy-uTP TCP choice return UnsupportedTransport. No ignored
transport flag. Existing finite seed-v2 count1..128/default1 and timeout1..60000
remain; zero rejected before source access. Metadata uTP workspace241984bytes
is allocated during startup only on that transport; TCP has no added reservation.
Outputs/exclusive raw info/sync and v1/BTIH wrapper formats remain unchanged.
No core/SDK/CI/Tofu production change in this CLI milestone.

Test-main isolated8/8, build4/4 and fmt/style70/100 pass. The first controlled
plus reverse-reference cohort10/10passes. Final expanded cohort12/12,5/5steps
passes after adding explicitTCP and CLI downloads from independent seeders:
pure/hybrid data without physical padding, corrupt resume and completed offline
resume, authenticated raw SHA256/SHA1 metadata, exclusive output, pure/dual/BTIH
magnets, negative options, literal paths, IPv6 pre-output rejection, seedzero,
corrupt source before listen and libtorrent2.1.2.0 in both directions with TCP
disabled. Native→reference downloads confirm uTP drain. Source copy and
comparison use16KiB buffers; subprocesses have bounded deadline/kill/reap.
Optional reference tests skip explicitly without -Dutp-reference.
Logs /tmp/zt-cli-utp-network-{first,final}.log. New module is reached by default
Zig integration and test-utp-v2-cli-network. Full default/Safe/cross-build follow.

Limits retained: wrapper DHT/TLS uTP field propagation has parser and old TCP
coverage, but this cohort adds no combined uTP+networkDHT/HTTPS discovery case.
Pure btmh uses magnet-v2; TLS/DHT wrappers retain old BTIH schemas. New CLI magnet
processes do not persist catalogues, so even complete payloads can require peer
metadata again; direct resume-v2 can finish offline. Preexisting double Runtime
for magnet-v2 means32workers, not only the16included in Engine; no whole-process
memory/throughput claim. See docs/cli-transports.md for exact CLI contracts.

CLI final default Zig graph passes19/19steps,389/390fresh cases with the known
macOS cross-IP skip:8CLI unit,375/376process integration and6swarm tests.
Root1073+ABI33 and simulation2 are cached from the unchanged verified cohort,
yielding1497/1498 logical cases overall; do not claim all were fresh here.
The optional independent CLI cases are executed with the pinned reference path,
not skipped in this run. Log /tmp/zt-cli-utp-global-final.log. Final source
snapshot /tmp/zt-cli-utp-source-sha256.txt verifies byte-for-byte after this run.
Core/SDK sources remain unchanged from their completed full SDK/Safe checkpoint.

Final CLI ReleaseSafe graph passes14/14steps,20/20fresh cases:12network
and8CLI unit tests. Root1073+ABI33 remain cached from identical fully verified
Safe sources. Log /tmp/zt-cli-utp-safe-final.log. Format and default Mac build
pass4/4steps; Linux x86_64-musl CLI/addon cross-build passes7/7steps under
/tmp/zt-cli-utp-linux-x86_64, not executed. No whole-SDK/browser rerun was needed
for CLI-only changes; SDK sources, native addon and browser/WASM fingerprints
remain identical to the completed preceding checkpoint. Source snapshot verified
after all checks. All processes and child agents are collected.

Final CLI source/build/test snapshot:

```text
73074d1b178523a16c52953ced2e749a098c15f9d7fd92ab7ffa11d1b35efe42  build.zig
c3c48552dc739384003da638fc8cf94fce44af674af03e022fc5dd5c519f188a  src/main.zig
5487aa1c6d482de5bfff0ae639b8a83a853c4c12474d87617fc3bdddb74533e4  src/cli/transport.zig
b10991f32a957330270df77a468c023eaa01c8447312b1c07b9baa4c03129fe1  src/cli/v2.zig
16f4ad715c8b3cc8df55fc96add75543ae3b46965f52ef989a8ae790a47c18fb  src/cli/v2_magnet.zig
97a8854ae0bfc10be6b6aba0b75c8eae99100b9e47bcc39ca52a096050c992d0  src/cli/metadata.zig
e8729d109cbf92c9f31ea2f5971728f19566e620cd0ed204c89f048ee40f747e  src/cli/magnet.zig
323ebd304a8980bf30a5a4cddeb59d44e806980f0dba5e61c8898526fd9ed771  src/cli/dht.zig
a29c3dd4fdbe0ef52648f204018542edac0aa8b80083ba13019fee69f2069c0f  tests/integration.zig
f7604ff645dbac8d797795bda915eb543c235608ceccc8348011074ee5f95426  tests/integration/utp_v2_cli.zig
```

Final installed/package/cross-build artifacts:

```text
7c5f2daf4deea48249535099e51cc369ba71beadf473a912fa8516414a4a514b  zig-out/bin/zigtorrent
0236cccf82bf7fa8112c0e2b59f54dd2d13b5d3a18470560dacc4bacb57c544d  zig-out/lib/zigtorrent.node
0236cccf82bf7fa8112c0e2b59f54dd2d13b5d3a18470560dacc4bacb57c544d  sdk/native/zigtorrent.node
6e0aedf9aaf2b7f79217e0b751cdc4f535ccd18d447b372197e8eab509e96ccd  sdk/dist/index.js
e63815a291281413eacd500135c83abafac1eac3f51ee3b20df1fc39b86e1fe3  sdk/dist/node.js
c8cb8fcaa61839fc262d8b59586f24c66f550ca080c49f5dc6314de9fd00ddf8  sdk/dist/browser.js
5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea  sdk/native/zigtorrent.wasm
6d604e6a9ea3e8041a2dbe0834cb070fc7f9ba70c380c501f228e94dc309729c  /tmp/zt-cli-utp-linux-x86_64/bin/zigtorrent
80f4a4cda61d2995b1049f05cbf51dc54442d4e17363f84446b65cafbb813a4f  /tmp/zt-cli-utp-linux-x86_64/lib/zigtorrent.node
```

Current CLI milestone is complete. The full goal remains ACTIVE: IPv6 uTP,
automatic transport choice, v2 multi-peer parity, native WebRTC/WS(S), browser
parity, dynamic selection and other matrix gaps, externally owned Bun FFI,
Tofu validation and final fair benchmarks remain. No Tofu-ready message or
performance claim. A coordination question about current external Bun FFI
ownership is pending; independent engine work can continue meanwhile.

## 2026-11-02 — IPv6 uTP work in progress

The preceding goal turn was concrete progress: v2/hybrid native SDK uTP and CLI
transport exposure shipped with collected Debug/Safe/reference/global evidence.
The next platform gap is IPv6 uTP, currently being implemented without touching
Tofu, CI or externally owned Bun/Node-async SDK files. New common address policy
separates remote-peer validation from listener validation. It supports unscoped
IPv6 unicast, retains explicit scoped/link-local rejection, rejects mappedIPv6
rather than guessing dual-stack identity, and uses one socket family per bind.
No new connection, queue or cache capacities are planned. Verification is pending;
no IPv6 interoperability or platform completion is claimed at this point.

Before compilation,32older generated-cache directories were archived with
SHA/mode/symlink verification and durable manifests, recovering3167514624bytes:
manifest1793614405858043000(16/1630470144) and1793614476093492000(16/1537044480),
under .zig-cache/cold_archive. Protected emitted-copy paths and recent cache
objects were retained. Sources, installed artifacts and reference binaries were
untouched. Logs /tmp/zt-ipv6-cache-reserve{,-second}.log; maintenance handles
collected before any test build. Free space after maintenance approximately4.5GiB.

IPv6 focused transport validation is complete: Debug41/41 and Safe41/41, real
loopback sockets for stream data/FIN, two shared peers with identical CIDs,
tombstone final ACK, wrong-source DATA isolation and IPv6-only wildcard listener
with separate IPv4 bind on the same port. No production field or capacity added.
True root Mux fuzz seed0 executes10653runs/582unique, zero crashes,
24/24tests,3/3steps. Instrumented binary coverage362/30946points(1.17%) is not
module line coverage. Logs /tmp/zt-utp-ipv6-{debug-final,safe-final,fuzz-seed0}.log.
All net wrappers/jobs collected and removed before parent compilation.

Focused sessions/CLI validation: Debug116/116 and Safe116/116, including IPv6
metadata v1/v2/hybrid upgrade and corruption, authenticated layers, two-phase
resolution, pure/hybrid data and proofs, v1/v2 seeding Stage4MiB, idle isolation,
cleanup/rebind and PEX candidate flags. Initial Debug115/116 exposed an invalid
port0 in an alias-buffer test fixture: new prevalidation correctly returned
InvalidPort before InvalidBuffers. Only the fixture changed to a valid port1;
production validation order and alias assertions remain. Logs
/tmp/zt-ipv6-sessions-{debug-verified,safe}.log. All handles collected; wrapper
removed. New native CLI and Bun/Node IPv6 scenarios are frozen for a first parent
run; final reference cases follow only after that diagnostic pass.

The optional reference driver source adds explicit seed6/download6 modes with
IPv6 loopback listen/outgoing interfaces and incoming IPv6 endpoint checks;
IPv4 settings and JSON remain unchanged. Original IPv4 binary remains SHA256
eee3b3c2d03116bb339cee0191cb1feb9fee9bd21cbf147160a5070c41aedbb0;
original source39ba87ca138dd15976c2bdb9119dab1b422ca360a01f40fa7bee6bbddae20888
is preserved at /tmp/zt-utp-reference-ipv4-source-before-ipv6.cc. New driver
/tmp/zt-utp-reference-ipv6 compiles with the same pinned libtorrent2.1.2
(reference reports2.1.2.0), SHA256
f35c4e08a5ac91aa5384b8bb1cd5aac71c5fbb442028b31c10a50c35d6773912;
source62887cddfa87bd4fdc42bec8f7d49194bcbb1320ac5304ef1f9b898cc6545e00.
It links the existing external benchmark/reference libraries, not the production
engine: libtorrent2.1.2/OpenSSL4, libc++ and libSystem. Runtime interoperability
is not yet proven by compilation. Build log /tmp/zt-ipv6-reference-build.log.

Parent first Debug unit/install/sdk passes22/22steps,1130/1130tests:
1089root,8CLI,33ABI. /tmp/zt-ipv6-unit-build-first.log. Production snapshot
207source/config files is frozen in /tmp/zt-ipv6-production-source-sha256.txt
and verified before and after the initial native runs.

Initial CLI IPv6 cohort4/5passed: held-peer fixture expected STATE as the next
packet, but the server had already queued legitimate BitTorrent DATA. The helper
now uses the same single1sdeadline and at most16packets, validates every source,
CID1000,length/truncation, tolerates only DATA before STATE, requires ACK7 and
fails immediately on RESET/FIN. No production behavior/deadline changed. Final
native CLI5/5passes, /tmp/zt-ipv6-cli-second.log.

Initial SDK Bun run passed native transfers/lifecycle/concurrency but its fake
UDP6 tracker expected98bytes exactly. Actual110bytes correctly contain the
98-byte BEP15 body plus BEP41 URLData for /announce (type2,len9,path,terminator0).
The fixture now verifies exact110bytes, connection magic/ID, infohash, positive
port at original offset96 and exact12-byte suffix, without relaxing framing.
Node initially did not run because it depends on successful Bun. After this
fixture correction both Bun/Node native IPv6 scripts pass13/13graph steps,
/tmp/zt-ipv6-sdk-second.log. They cover v1/v2/hybrid routes and authenticated
reads, corrupt repair, IPv6-only wildcard, pause/resume/rebind, auto-seed after
source removal, two real child clients through bounded relays with wrong-source/
ID RESET, and actual UDP6 tracker plus DHT6 peer discovery. Reference6 additions
are still pending; no independent IPv6 claim yet.

Safe parent unit/install/sdk passes22/22steps,1130/1130tests, collected before
reference execution; /tmp/zt-ipv6-safe-unit-build.log. Final test-source snapshot
/tmp/zt-ipv6-test-source-sha256.txt verifies after reference execution. Safe IPv6
CLI7/7 and SDK13/13graph steps pass, including18independent transfers: six CLI
and twelve Bun/Node transfers, v1/v2/hybrid in both directions against the new
IPv6-only reference. Source stats confirm2.1.2.0, incoming uTP and IPv6; reference
downloads confirm flush and utp_drained=true. V1actual40001bytes, pure-v2actual72770,
hybridactual72770. Hybrid reference clients additionally receive16383virtual
padding bytes (89153wire payload); all actual files remain exact, no padding files.
Logs /tmp/zt-ipv6-safe-{cli,sdk}-reference-first.log. The new sequential fallback
case observes a real SYN to a silent UDP6 endpoint, then succeeds via a separate
IPv4 uTP-only seeder with explicit300ms peer limit and bounded32mock packets.
All reference/pipeline handles are collected. Final Safe IPv4 regression and
Debug complete graph are next; no WAN, performance or Tofu readiness claim.

Final IPv6 milestone verification: Safe IPv4 regression passes43/43steps,
32/32Zig tests and14native SDK runners, including4/64MiB Stage and all reference
directions. This uses the new driver in its unchanged IPv4 seed/download modes,
checking backward compatibility. Log /tmp/zt-ipv6-safe-ipv4-regression.log.

After explicit restoration of Debug Mac CLI/SDK (13/13), the complete Debug graph
passes98/98steps,409/410fresh Zig cases with one known macOS cross-IP skip.
It includes default381/382integration,6swarm,2simulation, plus9reference and
11CLI cases; the separate CLI cohort duplicates cases included by default, so
these are executed-cohort counts, not unique-case totals. The1130unit cohort is
cached from the same verified Debug sources. Bun148unit and Node6unit pass,
and the configured native SDK runners include120TLS profile cases plus IPv4 and
IPv6 reference interoperability. The full graph uses the original frozen IPv4
reference binary and the separate new IPv6 reference. Log
/tmp/zt-ipv6-global-sdk-final.log. No browser network suite was rerun: browserJS
and WASM fingerprints are unchanged. No new browser capability is claimed.

Repeated Debug audit3/3confirms all measured sizes unchanged: Engine31130432,
Mux198872, Stream472, uTP workspace241984, v2download1754928, v2seed4584280bytes.
TCP32workload64balanced pool acquires/releases, peak16held,0outstanding/denied.
This is not exhaustive uTP/system/JS allocation tracing or RSS/performance proof.
Saved docs/io-runtime-audit.json from /tmp/zt-ipv6-audit.json, build log separate.
Mac fmt/default build4/4 and SDK9/9pass; Linux x86_64-musl CLI/addon build7/7
passes under /tmp/zt-ipv6-linux-x86_64, not executed. SDK native addon packaged
and installed hashes match. Typecheck401implementation/test and69consumerfiles
passes; lint189files without changes. Final source/config snapshot217files is
docs/verification/2026-11-02-native-ipv6-source.sha256, verified after all checks;
manifestSHA256396e4e5f3386ecaacb96abcd228e70ccb69bc5cb6fecc13038c440dc32a8daaf.

Final artifact snapshot:

```text
7f0da283569a826c2d4dd93ca07b563c73ccb30050bf1fdb4b9f45cf2e26a5b1  zig-out/bin/zigtorrent
4c0a0c093fb1727d4ee5b72ada30439865e634dd1cac3d042fcaec333e30c056  zig-out/lib/zigtorrent.node
4c0a0c093fb1727d4ee5b72ada30439865e634dd1cac3d042fcaec333e30c056  sdk/native/zigtorrent.node
6e0aedf9aaf2b7f79217e0b751cdc4f535ccd18d447b372197e8eab509e96ccd  sdk/dist/index.js
e63815a291281413eacd500135c83abafac1eac3f51ee3b20df1fc39b86e1fe3  sdk/dist/node.js
c8cb8fcaa61839fc262d8b59586f24c66f550ca080c49f5dc6314de9fd00ddf8  sdk/dist/browser.js
5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea  sdk/native/zigtorrent.wasm
0e53cac27fba11cea7c12f4e30a46adee7b30bbdd08a1b219f8d2a519bd236c1  /tmp/zt-ipv6-linux-x86_64/bin/zigtorrent
b8942402704b7c20623d87f00989ddab1a75bd806fc2a4edf9c0a879f125b4a3  /tmp/zt-ipv6-linux-x86_64/lib/zigtorrent.node
```

Reference dynamic-library fingerprints:

```text
3b1d5647399f255ed9857a8f3265d27971ef7c53227cc6b340cb0359c2cb2a26  /opt/homebrew/opt/libtorrent-rasterbar/lib/libtorrent-rasterbar.2.1.dylib
ff53993763e8c0752e6f2242c93cec89b7192ed626b7e2b8c037b55ab5ef1896  /opt/homebrew/opt/openssl@4/lib/libssl.4.dylib
1cb6992587bf12e4ff748cf9b3d5d8bec7f68b801dafbb795c9a446eb31fc7b1  /opt/homebrew/opt/openssl@4/lib/libcrypto.4.dylib
```

All agent and root process handles are collected. Full goal stays ACTIVE.
The read-only audit of actual current Tofu priorities identified the next real
compatibility gap; see docs/dynamic-selection-plan.md. No Tofu file was modified.
Bun FFI/dispatch/node_async ownership remains external, with coordination question
pending. No Tofu-ready notification is sent. Dynamic selection/reservations,
partial seeding correctness, native WebRTC/platform gaps and final fair benchmarks
remain; the matrix retains the other absent/partial features. This is not project
completion. Existing long build() orchestration is still to be decomposed for the
repository function-length rule; current70/100checks cover changed net/session/CLI
and new test functions, not a claim that the entire older build file meets it.
# November2: dynamic native v1 policy and restored direct Bun FFI

The external SDK author explicitly finished and released the previously reserved
Bun/dispatch/async files. Direct Bun FFI is restored, with Node-API retained under
Node and the WASM override retained. The package emits a separate Bun bundle and
the Node bundle imports successfully under actual Node without loading bun:ffi.
See sdk-native-backends.md for ownership, copies, budgets and low-level contracts.

Final source/config snapshot464files:
`verification/2026-11-02-dynamic-v1-bun-source.sha256`, manifest SHA256
3d4f9bd5d23c0728d368eb8820eae9c70348679e31a08fa7e2ea9318360b2d8b.

```text
61db5d35a45d3b1a1dbc5c0aff2f90376be83c4be081fe9fd2a3adaa1e74315a  zig-out/bin/zigtorrent
f7d2b2333b88056f549ba3b713e436d668e081d5b85dccb0e40b19c2cbd547f8  zig-out/lib/zigtorrent.node
f7d2b2333b88056f549ba3b713e436d668e081d5b85dccb0e40b19c2cbd547f8  sdk/native/zigtorrent.node
46c1aff80d1c93d251836efbd4874aa662320d1a7b1b946430f591f5615787df  sdk/dist/index.js
f70e577e5e407bff439cb6766be85221a31ef9c422a72885e0798d0efa673fc9  sdk/dist/node.js
3b2eb4374a7a2a276d1fa44624552019275537bf6f059740d060520795a4f17a  sdk/dist/bun.js
21514127c4b9507def7fb979e604ba324db13c9faaf5ea31cb3f97544439d26f  sdk/dist/browser.js
5fbb11048a5e5d646739c81359a9ff555b52771dc62997e5f0ea6dd383dc08ea  sdk/native/zigtorrent.wasm
52c6fe7309a329a71771e81583711963db2c1af52dcf4d7d679ac2653a037464  /tmp/zt-dynamic-linux-x86_64/bin/zigtorrent
388cfecbd6a8fe79809b38cb91dedbbeec9ff5515f11b023daa70a7c3fa0e391  /tmp/zt-dynamic-linux-x86_64/lib/zigtorrent.node
f35c4e08a5ac91aa5384b8bb1cd5aac71c5fbb442028b31c10a50c35d6773912  /tmp/zt-utp-reference-ipv6
```

Native v1 magnets can opt into dynamic_selection. The implemented Engine/ABI/SDK
path accepts complete64-entry-maximum0..7priority vectors, first/last preference,
requested/applied/completed generations, immutable snapshots and one outstanding
policy transaction. Operations21/22 extend ZTE1 and return ZTP1 policy snapshots.
The default CLI/SDK finite contract is unchanged. Dynamic v2/hybrid and automatic
seeding have explicit unsupported errors, rather than metadata-only facades.

The coordinator stops new leases, joins both workers, authenticates sidecar/staged
data, syncs and publishes routing before restarting peers. It remains cancelably
idle after empty/completed targets. Cached authenticated v1 metadata supports
offline pause/resume; rehash and sync precede renewed completion. A request during
an older flush prevents both its completed generation and completed progress phase.
The first process run caught pending=false/applying=true violating the public
contract; pending now includes applying. The contract/model tests and full process
run pass after that correction. No test assertion or timeout was relaxed.

Collected verification of the final production paths:

- zig fmt --check build.zig src passes; final default build4/4 and SDK build9/9.
- Full Debug zig build test:19/19steps,1563/1568test executions passing,5skipped.
  Root1136, CLI8 and ABI34pass; integration377/382, swarm6 and simulation2pass.
  The counts include ABI tests also present in the root suite, not unique scenarios.
  Four integration skips were optional uTP reference cases. Both dedicated CLI
  targets were then rerun with the pinned reference: v2/hybrid12/12 and IPv6 7/7.
  The remaining historical local skip is the DHT cross-source127.0.0.2 case.
- Full ReleaseSafe native unit graph:9/9steps,1178/1178test executions passing.
- Full SDK graph with pinned IPv4/IPv6 uTP reference:67/67steps,166Bun and6Node
  unit tests passing, all configured native network runners passing. This includes
  the existing120explicit-trust TLS profile cases and independent libtorrent paths.
- New dynamic policy process target:13/13steps, Bun and Node each pass TCP and
  actual uTP. TCP fixture is independent; uTP uses the native seeder plus controlled
  relays. Wire priority, eight requests in flight, TCP reads before completion,
  skip-all/offline activation, sidecar/boundary/empty files, real filesystem failure
  rollback and pause/resume/remove pass. No claim of independent uTP interop from
  this fixture or physical-disk durability follows from those tests.
- Storage reselection113/113Debug/Safe; coordinator52/52Debug/Safe, then6/6each
  after the completed-phase fix; FFI actor7/7each. These targeted counts include
  imports. Actor tests cover copied submissions, queue saturation, retained leases,
  session ownership, foreign raw leases and32startup/abort cycles.
- Three separate fuzz campaigns ran controller10408inputs, table10068 and ABI10083
  with no crashes. Their reported binary-wide coverage is180/30537,140/29968 and
  77/29761points respectively; these ratios are not module coverage or conformance.
- SDK typecheck408implementation/test plus69consumer files and lint196files pass.
- Linux x86_64-musl CLI/addon cross-build7/7passes in /tmp/zt-dynamic-linux-x86_64.
  Linux execution and browser RTC/network regression were not performed in this lot.

The repeated32-exchange audit passes3/3steps:64balanced fixed-pool leases, peak16,
zero outstanding/denied. Engine reservation rises31,130,432→31,263,424bytes,
an explicit132,992-byte regression. Each native bridge separately reserves
18,913,856bytes plus a requested256KiB worker stack. See io-runtime-audit.json and
io-memory-audit.md. These sizes are not RSS, JS/browser accounting or performance
gains. No throughput/CPU/latency advantage is claimed.

Logs are /tmp/zt-dynamic-{test-all,test-sdk-all,safe-unit}.log,
/tmp/zt-file-policy-sdk-second.log and /tmp/zt-policy-{controller,table,abi}-fuzz.log.
Cold disposable cache objects were archived only after content/mode/link verification
and manifest fsync; sources and installed artifacts were not removed. The latest
two manifests end1793622918746075000 and1793625874329072000; earlier ones from this
lot end1793621237472877000 and1793621274157082000. This is reversible cache
maintenance, not source cleanup. CI and Tofu were not modified.

The next audit is recorded in dynamic-selection-plan.md. It found a pre-existing
static v2/hybrid partial-selection tracker bug: selected Progress totals can drive
global completed/left announcements. Correct that projection first, then implement
dynamic v2/hybrid with one joined data worker, retained materialized descriptors,
padding-aware indices and double authentication. Complete admission already retains
all authenticated layers; do not replace it with partially hydrated catalogues.
Independent streaming reservations, selected-only seeding, native WebRTC, remaining
matrix gaps and final equal-condition benchmarks also remain. No Tofu-ready signal,
publication, commit or project-complete claim is made. The full goal stays ACTIVE.

# November2: v2/hybrid tracker selection accounting

Corrected the pre-existing static-selection tracker defect identified in the
previous audit. SDK Progress still describes the selected files, but a separate
Service scope controls global tracker left/completed. V1 keeps its existing
calculation. V2/hybrid metadata tasks use an unknown positive left until a complete
authenticated catalogue is available; data tasks use the global real-byte total,
excluding virtual padding. The scope is configured before replay/start because
the lifecycle worker receives Service by value. Cached replay resets stale
verified progress before rescanning. See tracker-selection.md for the exact
conservative semantics and future dynamic-counter requirement.

Two defects were reproduced against the pinned previous addonf7d2b233… using the
retained emitted library .zig-cache/o/f7073c75171e55db45fbe6421f1aa5f6:

- Partial selection: tracker left40001 instead of105538 before data, followed by
  an incorrect global completed/left0 for a40001-byte target.
- Hydration: an actual BEP52 hash-response22 was held while Progress was verifying
  with total0 and metadata unavailable; a periodic announce incorrectly sent left0.

Both regressions now pass without changing the UI's selected byte totals.
Forty-eight real tracker cases pass under Bun FFI and Node-API: UDP/HTTP, BTMH,
hybrid BTIH and dual magnets; partial cached pause/resume, selected empty file,
full transfer and zero-total torrent. The six blocked-layer cases assert the
actual verifying/total0/unpublished-metadata state before releasing the hashes.
Full-transfer trackers read exact destination files before acknowledging completed.
The fixture uses IPv4 loopback; physical power-loss durability is not established.
Existing v1 partial-selection assertions were already correct and are preserved.

Final source/config snapshot466files is
verification/2026-11-02-tracker-selection-source.sha256, manifest SHA256
c65c78c724a383b05176490f7ebd05536d229ce56a48369790124ebdf55bfc1b.
Final combined host CLI/SDK build13/13 and rebuilt SDK units12/12steps pass.
JavaScript/WASM artifact hashes remain unchanged from the preceding checkpoint.

```text
3056f8af0dc2e5674153e9d92653fa1d37dcff6a2702ec2cfb88570e23da4818  zig-out/bin/zigtorrent
ed3a3367bebb0e3470f03a680e1712dfb5b29df47e15d16f0402520c53c7018d  zig-out/lib/zigtorrent.node
ed3a3367bebb0e3470f03a680e1712dfb5b29df47e15d16f0402520c53c7018d  sdk/native/zigtorrent.node
81052ee1db736e63be06aaf82a8a7b40bb0333d0b0ea01b963a43bc13c189fbe  /tmp/zt-tracker-linux-x86_64/bin/zigtorrent
977e570344db34a1a7140857b3579233e512cf7e9f25769b57219b5ca06e85a9  /tmp/zt-tracker-linux-x86_64/lib/zigtorrent.node
```

Collected verification:

- Final Debug zig build test:19/19steps,1570/1575test executions pass,5skip.
  Root1143, CLI8, ABI34, integration377/382, swarm6 and simulation2 pass; imported
  ABI repetitions are not unique scenarios. Four optional CLI reference cases
  were not enabled in that command; the historical cross-IP host restriction is
  the remaining skip. The full SDK command below does include native references.
- Final ReleaseSafe unit graph9/9steps,1185/1185test executions pass.
- Full SDK graph67/67steps,166Bun/6Node unit tests and all configured native network
  runners pass, with the pinned IPv4/IPv6 uTP reference. This includes the expanded
  selection/announcement cases and the existing120explicit-trust TLS profile cases.
- Accounting/Lifecycle/magnet targeted tests26/26in Debug/Safe; final directed
  arithmetic tests7/7each, plus256seeded cases. The final fuzz campaign adds10008
  executions to the same corpus (10008→20016),6unique inputs and50/29806binary-wide
  points. This is not module coverage or protocol conformance. Eight input modes
  force full completion, partial completion, empty hydration, resume and extremes.
- Lint197files and typecheck409implementation/test plus69consumer files pass.
- Linux x86_64-musl CLI/addon cross-build7/7passes, not executed.
- Repeated I/O audit3/3passes. Engine remains31263424bytes; both bridges remain
  18913856bytes each. The tracker Service value measures152bytes on macOS aarch64.
  The32-exchange fixed-pool workload again has64balanced leases, peak16, no denied
  allocation and nothing outstanding. No RSS/throughput/CPU advantage is claimed.

Logs: /tmp/zt-tracker-test-final.log, /tmp/zt-tracker-safe-unit.log,
/tmp/zt-tracker-sdk-all.log, /tmp/zt-tracker-accounting-final-fuzz.log;
process reproductions and passes are /tmp/zt-v2-selection-{trackers-red,hydration-red,
hydration-green,trackers-bun-green,trackers-node-green}.log.
The previous dynamic-v1 audit JSON is retained in
verification/2026-11-02-dynamic-v1-bun-io-audit.json. Verified reversible cold-cache
archive manifests from this lot end1793627506447528000 and1793630618746787000.

No Tofu or CI file was changed; no commit/publication or full readiness signal was
sent. Browser networking and Linux execution were not rerun. The next implementation
is the actual v2/hybrid dynamic coordinator and omitted-file storage transaction,
with a global verified counter independent of the current selection. Streaming
reservations, selected-only seeding, native WebRTC, the remaining matrix gaps and
final equal-condition performance comparisons remain required. Goal stays ACTIVE.


## November 2: native v2 and hybrid dynamic file selection

The opt-in mutable selection path now works for native pure-v2 and hybrid direct,
BTMH, BTIH-only and dual magnets under both Bun FFI and Node-API. StartV2 uses
flag8 in its existing header; automatic seeding with dynamic selection remains
an explicit admission error. The shared generation API is unchanged. See
[native v2/hybrid dynamic selection](native-v2-dynamic-selection.md).

One worker with eight block requests is cancelled and joined before changing
v2 routes. Materialization authenticates data, syncs and publishes atomically;
errors retain old applied routing and publish invalidations. Excluded files and
verified data remain owned. Resume reopens existing excluded files without
creating missing paths, revalidates data and syncs before completion. BTIH's
initial index translation happens once; SDK vectors use real native file indices.
Global verified counters include retained excluded data, independently of selected
counters. Trackers now activate after explicit-peer metadata resolution, maintain
an existing session while idle, and announce full completion on refresh after
flush. Lost/rejected completed responses can retry; confirmed completion is not
sent again at shutdown. Complete local resume creates no new tracker session.

The 34 process cases comprise24dynamic routes,8legacy/admission checks and2initial
empty targets via tracker-only metadata discovery. They exercise priorities with
eight requests in flight, TCP reads during transfer, retained bitfields/data/Merkle
proofs, filesystem rollback, pause/resume, global tracker left/completed and offline
reuse with zero network attempts. TCP uses an independent JS peer. uTP uses a
persistent SDK seeder and downloader in the same Engine's two slots through a
bounded relay; this is not independent uTP interoperability. The finite CLI
seeder's peer-failure contract is preserved. The BEP9 observer matches the entire
canonical request but does not independently decode the negotiated extension map;
authenticated native metadata resolution also requires the seeder to accept its ID.

Collected checks on macOS arm64, Zig0.17.0/Bun1.4.4/Node24.4.0:

- Full Debug and ReleaseSafe unit graphs:9/9steps,1220/1220executions each
  (root1177,CLI8,ABI35; cached benchmark excluded from those execution counts).
- Full SDK graph:69/69steps,169Bun/6Node unit cases, old/new native network runners
  and120explicit-trust TLS profile cases. Its optional IPv6 reference branch was
  subsequently enabled in the final combined reference graph below.
- Final all-Zig and four SDK reference targets:40/40steps,1609/1610executions;
  integration381/382,swarm6,simulation2. The sole remaining skip is the host's
  inability to bind127.0.0.2, independently reproduced as EADDRNOTAVAIL. Imported
  ABI repetitions and script route combinations are not unique global scenarios.
  Pinned IPv4/IPv6 libtorrent2.1.2.0 references run in uTP-only mode.
- Coordinator seven scenarios and tracker lifecycle18scenarios pass in Debug/Safe,
  including delayed/failed flush, newer requests during flush, invalidations,
  deterministic clock/schedules and lost/rejected completion acknowledgements.
- Instrumented table model:10028runs,28unique,148/30599binary-wide points(0.48%).
  Hostile geometry:10013runs,13unique,127/30376points(0.42%). These percentages are
  not module coverage, protocol compliance or exhaustive validation. The table
  also compares256deterministic byte models.
- Format check, SDK lint199files, typecheck411implementation/test and69consumer
  files pass. Final rebuilt SDK-unit graph12/12passes after a test-only line wrap.
- Default host build4/4 and host SDK/audit12/12pass. Linux x86_64-musl CLI/addon
  cross-build7/7passes, not executed. An initial cross-link/install ran out of disk;
  verified reversible archives of old build cache allowed the retry. Sources and
  existing installed artifacts were not deleted. Native CLI/SDK regression
  behavior is preserved; no Python integration scenarios were introduced.
- Audit3/3: Engine31263552bytes (previous31263424,+128). V2 workspace gains73728
  bytes inside an existing larger overlay. Each native bridge remains18913856.
  The32-exchange TCP audit has64balanced pool leases, peak16, none held/denied.
  [Exact memory budgets](io-memory-audit.md) separate native, bridge, JS and
  transport scope. No throughput, CPU, RSS or browser allocation advantage claimed.

Source/config473files:
`verification/2026-11-02-v2-dynamic-source.sha256`, manifest SHA256
f0f2e2bef76aec83306a35f74516c27cbf11eaf9f0c8b3b923d9f9b20ca93cc9.
Artifact hashes are retained in
`verification/2026-11-02-v2-dynamic-artifacts.json`; browser JS/WASM hashes are
unchanged. Browser RTC was not rerun for these native changes. The memory JSON is
`verification/2026-11-02-v2-dynamic-io-audit.json`.

Reproduce the main checks sequentially to avoid compiler load during timed peers:

```sh
zig fmt --check build.zig src
zig build -j1
zig build test-unit -Doptimize=ReleaseSafe -j1
zig build test-sdk -j1
zig build test-v2-file-policy-table -j1 --fuzz=10000
zig build test-v2-file-policy-hostile -j1 --fuzz=10000
zig build audit-io -j1
zig build test test-utp-sdk-reference test-utp-seed-sdk-reference test-v2-utp-sdk-reference test-utp-ipv6-sdk-network -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1
```

Logs: `/tmp/zt-v2-dynamic-{unit-first,safe-unit,sdk-all,final-reference-checks}.log`,
`/tmp/zt-v2-policy-{table,hostile}-fuzz.log`,
`/tmp/zt-v2-file-policy-{bun-verified-second,node-verified}.log`,
`/tmp/zt-v2-dynamic-linux-cross-second.log`.
All runner/compiler handles are collected. No Tofu files were changed and no
integration-ready notification was sent: independent expiring reservations,
per-reader flush fences, selected-only seeding, native WebRTC, broader browser
parity, complete Tofu migration and final equal-condition benchmarks remain.

## November 2: independent native stream reservations and read flush fences

The native SDK now provides six asynchronous reservation/fence methods through
the common Bun FFI and Node-API command actor. Sixteen independent readers and
64flush tickets per torrent have startup-allocated pools, generation-safe tokens,
explicit saturation and bounded expiry. Required pieces precede16MiB anticipation
and persistent file priorities. Ignored-file reads leave the persistent vector
and its counters unchanged. See [the full contract](native-stream-reservations.md).

Ten native format/runtime/transport scenarios pass: v1 TCP plus pure-v2/hybrid
TCP/uTP, under Bun and Node. Tests prove prefix flush before blocked anticipation,
two independent readers, release, pause revocation, slot recycling, and expiry.
V1 ignored data remains readable from its sidecar while its file is absent.
V2 activates only newly needed files without rescanning retained files for every
stream-only move; persistent file-vector mutations retain strict revalidation.

Two genuine RED tests exposed premature completion before flush and stale ready
tickets after disk invalidation. A dirty serial now gates completion and rejects
late acknowledgements; invalidation cancels tickets without discarding owners.
The network suite also exposed paused snapshot queries incorrectly propagating
`Canceled`, which is corrected. Its first full run found an exact-eight-request
observer too strict across connection replacement; the repaired observer retains
piece-index and exact authenticated-byte checks. The full SDK rerun passes.

Verification:

- Format/default build pass; Debug and ReleaseSafe unit graphs each1313/1313.
- Full SDK73/73,177Bun units and6Node units, including new codec/facade tests.
- Final Zig/SDK-unit/reservation/native-reference graph48/48:381/382 integrations,
  swarm6 and simulation2. The one unavailable127.0.0.2 alias is independently
  confirmed by `EADDRNOTAVAIL`; unit/simulation steps are cached from the same
  verified sources. Frozen libtorrent2.1.2.0 uTP download, seeding and IPv6 pass.
- Pure reservation/fence/plan model targets9/9,46/46 tests; their previously
  collected model fuzz campaigns remain separately attributed to each module.
- Type checks415source/69declaration-check files; SDK lint203files passes.
- Linux x86_64-musl CLI/addon7/7 cross-build, not executed.
- I/O audit3/3: Engine31308480bytes, a44928-byte reservation regression from the
  previous checkpoint. Each bridge remains18913856bytes; no RSS/CPU/throughput
  gain is claimed. Native, stack, bridge and JS scopes remain separate.

Source/config482files:
`verification/2026-11-02-stream-reservations-source.sha256`, manifest SHA256
41082d84a01f5a8d7af701f9f8aa8c74bbb64ff695c860d7ae6dbcdcdfd611a6.
Artifacts and exact memory fields are pinned in
`verification/2026-11-02-stream-reservations-artifacts.json` and
`verification/2026-11-02-stream-reservations-io-audit.json`.

Reproduce with Zig0.17.0, Bun1.4.4 and Node24.4.0 on macOS arm64:

```sh
zig fmt --check build.zig src bench/io_runtime/main.zig
zig build -j1
zig build test-unit -Doptimize=ReleaseSafe -j1
zig build test-sdk -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1
zig build test-stream-reservations test-stream-fences test-stream-plan -j1
zig build audit-io -j1
zig build test test-sdk-unit test-stream-reservations-sdk test-utp-sdk-reference test-utp-seed-sdk-reference test-v2-utp-sdk-reference test-utp-ipv6-sdk-network -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1
zig build node-addon install -Dtarget=x86_64-linux-musl --prefix /tmp/zt-stream-reservations-linux-x86_64 -j1
```

Logs: `/tmp/zt-stream-reservation-{global-debug-sdk,sdk-global-second,unit-safe,final-reference-checks,model-targets}.log`
and `/tmp/zt-stream-reservations-linux-cross.log`. The first log includes the
repaired SDK observer failure; it is not presented as an all-green invocation.
WASM bytes are unchanged, browser JS changes with shared error names, and real
browser RTC was not rerun for this native milestone. No Tofu files were edited
and no integration-ready notification was sent. Incoming partial seeding, native
WebRTC, event history, wider browser parity, final Tofu validation and fair final
benchmarks remain open. Read-only seeding audit confirms that the current outgoing
upload path can be reused, but removing complete-source guards alone would
advertise unavailable data and incorrectly announce `left=0`.

## November 2: static partial incoming seeding

Static selected downloads now continue into incoming seeding on the same handle
through Bun FFI and Node-API. The existing transfer flush remains the gate; retained
storage, sidecar bytes and metadata identity are reused. Each seeder owns a copied
bounded verified bitmap, advertises only available pieces and refuses unavailable
requests before reading disk. V2 authenticated metadata layers remain serviceable;
unavailable leaves are rejected. Full-source defaults and strict invalid-index
admission are preserved. UDP/HTTP seed announcements now retain global missing
real bytes instead of hardcoding zero.

This is real serving, not just interfaces:36new SDK cases pass over TCP/uTP for
v1/v2/hybrid partial and empty selections, repeated uploads, ignored paths and
pause/offline resume. Independent TCP probes check bitfields and bad-request
isolation. Sixteen additional libtorrent2.1.2.0 hash-only client cases retrieve
metadata/data from the SDK after the origin is removed, verify the selected file,
remain globally partial and flush/drain cleanly. Hybrid BTIH/BTMH labels describe
bootstrap identity, not proof of payload-v1-only negotiation. The original native
reference binaries remain unchanged; a separate helper is pinned for this matrix.

TDD produced real failures for the old admission guard, full bitfield, missing-piece
read, omitted-file verification and borrowed bitmap alias. Two final v2 test setups
also failed in the first unit graph (1332/1334): illegal length1 hash request and
missing progress total. The corrected narrow tests pass and the final graphs pass.
The copied bitmap is captured before remote Peer.init can clear shared scratch.
Tracker tests keep selected bytes, whole-piece bytes and transferred payload distinct.

Verification:

- Format/default build pass,4/4 steps.
- Debug/ReleaseSafe units1334/1334 each (module1288, CLI8, nativeABI38).
- Full combined Zig/SDK graph93/93 steps,1723/1724Zigtests; all configured SDK
  scripts including36partial cases pass. SDK units177Bun and6Node pass.
- Final Zig/SDK-unit/partial/reservation/native-reference graph54/54,1723/1724;
  integration381/382, swarm6, simulation2. The sole unavailable127.0.0.2 alias
  independently returnsEADDRNOTAVAIL. The latest Debug run includes the refined
  independent boolean bitmap oracle; previous native reference checks pass too.
- Bitmap model fuzz10048runs/48unique, correctly attributed toseed_availability;
  dedicated target12/12tests (8component cases+4imports). This is not project-wide
  coverage or deterministic network simulation.
- Types419source/69declaration-check files, lint207files pass.
- Linux x86_64-musl CLI/addon cross-build7/7, not executed. Newpartial matrices
  execute IPv4 loopback; existing complete-source IPv6 regressions pass.
- I/O audit3/3: Engine31324864bytes,16384more than the prior reservation
  checkpoint, owing to two fixed8192-byte bitmap payloads. Both native bridges
  remain18913856bytes each. The32-exchange audit retains64balanced leases,
  peak16, no denial/outstanding lease. No RSS/CPU/throughput advantage claimed.

The current488source/config files are pinned in
`verification/2026-11-02-partial-seeding-source.sha256`, manifest SHA256
263952efb07d8cb7bb2fd8474764ca0c05bf19b0b772d93c00ae542b51b4fbeb.
The source content is also preserved in a normalized verified1,345,830-byte archive,
`verification/2026-11-02-partial-seeding-source.tar.gz`, SHA256
7d2e0eb5e64d13cb3f49aa08f826cb9bcb6e42e628050739c44cfeb28f3b83bf.
Artifact and toolchain hashes include the new separate reference helper, its loaded
Homebrew libraries and the Zig/Bun/Node executables. This does not prove native
binary reproducibility across different build paths. Browser JS/WASM bytes are
unchanged; browser RTC was not rerun for these native changes.

Reproduce sequentially with Zig0.17.0, Bun1.4.4, Node24.4.0 on macOS arm64:

```sh
zig fmt --check build.zig src
zig build -j1
zig build test-unit -Doptimize=ReleaseSafe -j1
zig build test test-sdk -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1
zig build test-seed-availability -j1 --fuzz=10000
zig build audit-io -j1
zig build test test-sdk-unit test-partial-seed-sdk test-partial-seed-sdk-reference test-stream-reservations-sdk test-utp-sdk-reference test-utp-seed-sdk-reference test-v2-utp-sdk-reference test-utp-ipv6-sdk-network -Dpartial-seed-reference=/tmp/zt-partial-seed-libtorrent-20261102 -Dutp-reference=/tmp/zt-utp-reference-drain -Dutp-ipv6-reference=/tmp/zt-utp-reference-ipv6 -j1
zig build node-addon install -Dtarget=x86_64-linux-musl --prefix /tmp/zt-partial-seeding-linux-x86_64 -j1
```

Run evidence: `/tmp/zt-partial-seed-{unit-debug-first,global-debug-sdk,unit-safe,final-reference-checks}.log`,
`/tmp/zt-seed-availability-fuzz.log`, `/tmp/zt-partial-reference-{bun,node}-final.log`
and `/tmp/zt-partial-seeding-linux-cross.log`. The initial unit log is a recorded
failure, not an all-green run. All compiler/runner handles are collected.

[The API contract and exact limits](native-partial-seeding.md) distinguish a selected
job's flushed completion from a globally complete torrent. SDK global availability
and event history remain to be exposed. Dynamic selection+auto-seeding remains
rejected until a persistent incoming listener can coexist with the coordinator and
join workers around storage transactions. Standalone start_seed still requires a
complete source. No Tofu files were changed or integration-ready notification sent;
native WebRTC, broader browser Engine parity, actual Tofu integration and fair
final benchmarks remain open. No new production dependency or publication occurred.


## 2026-11-03 — reproducible benchmark and upstream evidence

Added the 47-case [Bun-inspired native/SDK matrix](../bench/suite/README.md). The final unbounded
collection validates 45 cases; a separately hashed 128 MiB/s controlled-load supplement qualifies
the steady case, for 46/47 cases and 255 measured samples. Pause/reconnect remains intermittent
with both SDK runtimes: libtorrent reports duplicate peer-id and the client EndOfStream.

The [official upstream check](../bench/upstream/README.md) passes 119/119 C++ test executables in
the static Release, WebTorrent-OFF configuration. The adapted 104-fixture Zig admission corpus has
77 agreements and 27 explicit differences. A nonempty v2 all-zero pieces-root acceptance was fixed
with a regression test. Baseline Zig verification has 1764 passes/1 host skip, SDK 77/77 build steps.

Concurrent core edits after the benchmark baseline caused a missing dht_scratch build error;
those edits are outside the frozen binary results. The frozen source builds, current tests were
not rerun after the current build failure. WAN, browser perf, private memory and multi-peer scaling
remain separate environments/scope. Raw results, failures, source archives and binary hashes are
retained in bench/suite/results and bench/upstream/results.


## November 3: dynamic incoming seeding

Native v1/v2/hybrid mutable downloads now serve verified pieces while priorities,
range reservations and read fences remain live. The persistent prebound TCP/uTP
listener survives routing epochs and pause/resume; workers join before storage
changes. Incremental receive framing and bounded HAVE updates use separate buffers.
Fatal incoming failures wake idle downloads. Pending cancellation is checked after
interrupted event timeouts, fixing a reproduced direct-v2 pause hang. Cached resume
reannounces trackers using the real listener port and global missing bytes, while
preserving upload/download counters.

The [contract, exact evidence, reproduction commands and limits](native-dynamic-seeding.md)
record 20 SDK cases and 16 independent libtorrent cases, Debug/Safe 1,375 units,
381/382 integration tests with one host-alias skip, 6 swarm and 2 simulation tests.
The full SDK regression graph passes 83/83 before the final pure context extraction;
the final 19-step SDK unit/dynamic/reference graph and required native graphs pass
again afterwards. Targeted receive fuzz adds 10,052 runs/40 unique. Types and lint
pass. Fresh Linux CLI/addon ELF cross-build passes 7/7, without runtime execution.
Disk exhaustion and earlier genuine red/green failures are recorded rather than
presented as successful runs.

Engine reservation grows by 132,800 to 31,457,664 bytes. Native bridges remain
18,913,856 bytes each. Workers grow from 16 to 24 with unchanged 32 task slots;
2 MiB extra requested stacks are separate from Engine memory and are not RSS.
[Source/config manifest](verification/2026-11-03-dynamic-seeding-source.sha256),
[normalized source archive](verification/2026-11-03-dynamic-seeding-source.tar.gz),
[check results](verification/2026-11-03-dynamic-seeding-checks.json), toolchain,
artifacts and audit preserve the checkpoint. No performance gain is claimed.

Next work is listener publication for mutable magnets through the explicit DHT
bootstrap. Native WebRTC, full browser parity, global availability/event history,
external Tofu migration and fair final comparisons remain open. No Tofu file was
modified and no integration-ready message was sent.


## November 3: mutable listener DHT publication

The persistent Manager now owns one publisher using its prepared DHT workspace,
actual listener port and stable node ID. V1/v2/hybrid magnets and directv2 share
this lifecycle; selection/range epochs retain it, pause/error/shutdown join it,
and resume reuses identity/port. The duplicate direct publisher is removed.
Private metadata prevents publication; unresolved-magnet discovery remains a
separate documented privacy caveat. Hybrid discovery retains one namespace.

Required fmt/build pass. Full native19/19 steps,1772/1773 tests (one host-alias
skip); Debug/Safe1383/1383 units each. Full SDK85/85, including26DHT cases,
20mutable incoming cases,36static partial and32independent reference transfers,
passes. Types426+69 and lint214 pass. Native targeted tests cover IPv4/IPv6;
the new SDK matrix remains IPv4. Linux CLI/addon cross-build7/7 has valid ELF
outputs and hashes, without execution. Browser bytes are unchanged; no RTC rerun.

Engine31,457,856bytes (+192), Manager880 (+80); native bridges and worker/pool
limits unchanged. The22-task saturation model is distinguished from a measured
two-transfer workload. Bounded CAS fixes lost monitor increments; deterministic
RED→GREEN proves that a concurrent lookup failure cannot hide publisher Timeout.

The [contract and exact evidence](native-dynamic-seeding-dht.md) link498source/config
files, a normalized verified archive,17artifact hashes and16preserved logs.
V1 metadata persistence and global availability/event adaptation remain next SDK
compatibility gaps. [Native WebRTC implementation plan](native-webrtc-plan.md)
distinguishes the existing TLS/browser code from missing STUN/ICE/DTLS/SCTP.
No Tofu edits, integration-ready notification, production dependency or performance
gain is claimed.


## November 3: global availability

Native availability(handle) now returns a caller-owned global bitmap and bigint
counters derived from the same copy, independently of selected progress. V2 real
file tails exclude virtual padding; pure/hybrid native geometry uses piece_start.
Observation is atomic per byte and does not promise a transactional instant,
a new disk rehash or flush. Existing ZTS6 scopes remain unchanged. Tofu's existing
100ms poll can derive piece changes without a native event-history ring.

Required format/default build pass. Production-native tests execute1786/1787,
one host-alias skip; Debug/Safe1397units each. After final SDK-unit wiring, native
19/19passes again with387/388executed plus cached1397units/2simulation cases.
The final SDK16/16 graph passes187Bun units,6Node units and12real TCP/uTP
v1/v2/hybrid availability cases. Types430+69 and lint218 pass. Fuzz10038runs,
38unique,105/32861linked regions is a bounded v1 bitmap/count model, not whole
engine coverage. Linux CLI/addon7/7 cross-build outputs validated, not executed.

The audit keeps Engine31457856bytes and each bridge18913856bytes unchanged;
no permanent field, worker or large workspace was added. ABI response max8240
and bitmap max8192bytes reuse existing output storage. Snapshot is48bytes temporary.
The [contract and evidence](native-global-availability.md) pin504source/config
files, source archive,17artifact hashes and23logs, including meaningful failures:
old op29 rejection, SDK nonzero reserved timeouts, public declaration mismatch,
and a test-only relative read offset. Native validation was not weakened.

No Tofu files, ready-for-integration notification or production dependencies were
changed. V1 metadata export/import across processes, wider native capacity,
WebRTC, browser Engine parity, actual Tofu validation and fair final benchmarks
remain open; no general performance advantage is claimed.

## November 3: metadata persistence

Native export_torrent returns caller-owned authenticated metainfo. Native
start({magnet,torrent,...}) accepts matching pure-v1 metadata before network or
filesystem effects, keeps raw info and known tracker tiers, and rehashes local
files/sidecars in a new process. V2/hybrid export retains authenticated layers;
generic import and reconstruction of tracker catalogues in hydrated v2 bundles
remain absent. No verified bitmap is trusted across processes.

Required format/default4/4build pass. Debug/Safe1419units each pass. The default
native19/19graph executes1804/1809tests, skipping four unconfigured reference cases
and one unavailable127.0.0.2alias. The configured19/19graph executes381/382integration
cases and six swarm tests, reusing1419units and two simulation cases; only the
alias skip remains. SDK89/89 passes201Bun/6Node units and eight new real-process
persistence cases. Types436+69 and lint224 pass. Final fuzz10053runs/40unique,
114/34535regions, covers a bounded envelope parser, not the whole engine.

Real failures corrected include cached NoPeers before discovery, publication of
metadata before the streaming controller was ready, and a hostile JS byteLength
getter corrupting import offsets. Exact tracker/DHT/streaming/large-piece fixture
expectations now verify that static resume uses cached metadata once. V1/v2/hybrid
deterministic tests permit early reservations but retain pending until processing.
No network timeout or native validation guard was relaxed.

The audit measures Engine31459648bytes (+1792), each bridge19716864bytes (+803008),
24workers/32pool slots unchanged and64balanced post-startup leases with none held.
Both bridges exist in the unified artifact; their reservations are distinct from
JS/GC and transport memory. This is not RSS or a measured two-transfer peak.
Linux cross-build7/7 produces three structurally validated ELF files, not executed.
Browser JS/WASM are unchanged; browser RTC is not rerun for this native feature.

The [contract and evidence](native-metadata-persistence.md) pin512source files,
normalized source archive,19artifacts including all five JS bundles and both CLI
aliases, tool versions, memory audit and91logs including meaningful failures.
Tofu files remain untouched, with no ready notification or publication. Wider
capacity, generic v2/hybrid persistence, v2 data-path PEX, native WebRTC, full
browser Engine parity, actual Tofu integration and fair final benchmarks remain
open. No performance advantage or complete-project declaration is made.

## November 3: v2/hybrid persistence

The same typed start({magnet,torrent,...}) and export_torrent API now handles
complete v2 and hybrid metainfo, without new opcodes. All supplied identities,
hybrid consistency and required layers, including ignored files, are authenticated
before worker/output/network effects. Export retains exact raw info/layers and
known tracker tiers. Bare matching magnets can rehash complete local data without
a peer; missing data uses lazy tracker/DHT discovery with verified bits retained.

SDK91/91 passes201Bun/6Node units and52new real-process cases:32offline restarts,
8TCP data-only tracker/DHT repairs,4activations and8standalone-seed exports/uploads.
Both runtimes cover pure v2 and hybrid BTIH/BTMH/dual over TCP/uTP. Metadata remains
owned after removal/close; source origins are stopped/removed, offline writes stay
zero, and reads/uploads follow successful flush. Power loss is not simulated.
Types440+69 and lint228 pass.

Required format/default4/4build and SDK9/9build pass. The configured native19/19
graph executes1826/1827tests:1437units,381/382integration cases,6swarm and2simulation.
Only127.0.0.2is unavailable. ReleaseSafe1437/1437passes. Two envelope callbacks
report20049aggregate fuzz runs,28unique,335/35543regions(0.94%) with34target tests;
this is bounded structural fuzzing, not whole-engine coverage. Linux7/7cross-build
produces three fully validated ELF extents/aliases, not executed. Browser JS/WASM
are unchanged and browser RTC is not rerun for this native-only milestone.

Review caught real standalone-export corruption that the first broad native graph
had missed: parsing nodes into a download overlay overwrote the seed file table.
Native length3→0 and SDK InvalidMetadata REDs are preserved. Captured raw layer
spans now avoid all workspace writes at export. A later full SDK55/91graph found
retrying the initial peer masking Timeout and premature tracker STARTED on complete
cached resume without a listener. Dedicated native REDs, unchanged SDK assertions
and complete engine/policy preflights verify the fixes; final91/91is green.

Engine31459712bytes grows64over v1 persistence; Live8544 and temporary View424.
Both bridges remain19716864bytes each;24workers/32task slots are unchanged. The
32-exchange audit balances64post-startup leases with peak24and none held/denied.
No RSS, full two-download peak or general performance gain is claimed.

The [contract and evidence](native-v2-metadata-persistence.md) pin516source files,
source archive,19artifacts, tools/audit/ELF checks and83logs including failures.
The provisional pre-overlay-fix source remains separately archived. The older
v1 native package is also preserved under .zig-cache/checkpoints for review.

No Tofu file, ready notification, publication or production dependency was added.
V2 PEX, native WebRTC, wider capacities, full browser Engine parity, automatic
transport/family fallback, hybrid dual-swarm operation, public Web PKI, actual
Tofu migration and final equal-condition benchmarks remain open.

## November 3 incoming v2/hybrid PEX

Incoming public data-phase PEX now works through the native v2/hybrid engine.
The final SDK graph passes 94/94 steps, with 201 Bun units, six Node units and
56 new real-process cases: 52 PEX-only cases and four direct-source regressions.
The 26 PEX-only cases per runtime include fresh/repair across pure BTMH and
hybrid BTMH/BTIH/dual over TCP/uTP, remapping and refusal of zero/wrong/private
announcements. The sole initial relay provides no data and disappears; only
its PEX contact supplies the exact remaining payload. Full metadata is imported
to isolate data-phase discovery; BEP9 PEX and IPv6/third-party PEX are not claimed.

Review found a defect after the first full graph passed: a peer announced by
PEX without uTP support stayed excluded when independent direct discovery later
supplied the same endpoint. The native provider's accepted counter remained zero
in the real RED. A distinct transport_skipped state and direct promotion now
clear stale PEX ownership and reactivate untried skipped/dropped entries, without
retrying an already attempted peer in the same worker epoch. Historical
16-per-source/64-PEX/128-total quotas are not refunded. Unit REDs and four
fresh/repair Bun/Node uTP GREENs cover this correction. The pre-promotion source
and 94/94 result are preserved separately, rather than presented as final proof.

Final native checks pass 21/21 steps and 1843/1844 executed tests, with only the
unavailable 127.0.0.2 alias skipped. They execute 1404 module/8 CLI/42 ABI tests,
381 integration cases, six swarm cases and two deterministic simulations;
the previously checked relay and benchmark measurement tests are cached there.
ReleaseSafe passes 11/11 steps and 1455 executed tests, including the relay test.
Fmt, types 444+69 and lint 232 pass. The targeted fuzz run passes 13 tests, including
nine named helper tests/four import tests, and reports 10,251 runs/251 unique,
432/34,590 linked regions (1.25%). This is not whole-engine coverage.

Engine reserves 31,459,776 bytes, 64 above v2 persistence. V2 download/magnet members
grow 5120 bytes each to 1,850,424/9,380,504; typed 2048-node buffers are reused.
Both bridges remain 19,716,864 bytes each. Workers 24/task slots 32 and requested
stacks 6,291,456 bytes are unchanged. The audit balances 64 post-startup leases,
peak 24 including startup, with zero held/denied. No two-download peak, RSS or
throughput/latency gain is claimed.

Linux 7/7 cross-build outputs have valid full ELF extents but are not executed.
The first success log concealed an empty installed addon during disk exhaustion;
validation rejected it. The empty installation and failed archive attempt are
retained. Bounded, hash/mode-verified archives of inactive derived cache restored
space, followed by successful reinstallation and full ELF validation. Earlier
frozen checkpoints, source and test data were preserved.

The [contract and evidence](native-v2-pex-plan.md) pin 522 source files, 20 artifacts,
tools/ELF/audit records and 63 logs including failures. Source manifest SHA256:
cfefa08a4ebf728f76f954680e6dceecfbc49ef71f4f2f074e033b66f5fc09b1.
The independently preserved package at
.zig-cache/checkpoints/v2-incoming-pex-macos-arm64/sdk contains 58 runtime
source/type/package files and 10 artifact mappings. Independent bare-package
consumers select the Bun or Node conditional export and successfully inspect,
initialize and close the engine. Browser JS/WASM hashes are unchanged; browser
RTC is not rerun for this native-only milestone.

Useful outgoing v2 PEX remains absent: one outgoing data peer cannot provide
another established endpoint to publish. The next design requires a bounded
second control connection with fair fragmented RX/TX, per-recipient diffs and
promotion/close handling. Native WebRTC, full browser Engine parity, complete
private-tracker/DHT policy, wider capacities, automatic transport/family fallback,
hybrid dual-swarm operation, public Web PKI, actual Tofu integration and fair
frozen-reference benchmarks remain open. No Tofu files, integration-ready signal,
publication or production dependency were added.


## Persistent Tofu completion goal: reconnect investigation

The active goal now has explicit [replacement acceptance gates](tofu-completion.md),
checked against current Tofu binding, adapter and real WebRTC test sources. Tofu
remains unmodified and replacement is not complete.

The current-source SDK control run reproduced duplicate peer-id / EndOfStream
under Node on round seven after seven valid transfers; four Bun rounds passed.
Metadata-only TCP sessions previously closed locally without waiting for remote
EOF observation before the same identity's data connection. Bounded send shutdown
and drain now allow reciprocal EOF (25 ms and 64 KiB maximum, existing deadline
preserved), without allocation or masking the original error. Existing uTP cleanup
is retained. The new real-socket regression fails with Timeout against the old
implementation in an isolated source copy and passes with the change (5/5 filtered
including four import tests). Eight Node and eight Bun control rounds then pass
with exact SHA256 checks against the independent libtorrent source. These are
reliability checks under build contention, not updated performance measurements
or proof that all reconnect races are eliminated.

Fmt/default build and SDK build pass; Debug unit graph passes 11/11 steps and
1456/1456 tests. Audit keeps Engine 31,459,776 bytes, bridge 19,716,864 bytes each,
24 workers/32 slots and 64 balanced post-startup acquisitions/releases with none
held/denied. Complete native and SDK graphs were launched separately; their final
status must be read from the retained logs before claiming they pass.

[Evidence directory](verification/goal-reconnect/) preserves original failure,
success reports, old metadata source, current source/archive hashes and executable
archive/hashes. Earlier evidence indexes are unchanged. Best-effort bounded TCP
cleanup cannot guarantee remote application progress under arbitrary delay. Native
WebRTC, browser Engine parity, outgoing v2 PEX, fallback, dual-swarm, public trust,
actual Tofu migration and fair frozen-reference benchmark refresh remain open.


Immediate-resume stress update: the harness now accepts bounded
BENCH_PAUSE_CYCLES (1..8) and BENCH_PAUSE_HOLD_MS (0..1000), preserving defaults.
With four pauses per transfer and zero hold, Node still fails with duplicate
peer-id / EndOfStream after three completed rounds. A temporary experiment using
an independent metadata peer identity also fails after one completed round and
was reverted. Neither experiment establishes the root cause. The TCP half-close
change and its RED/GREEN regression remain as a bounded cleanup improvement,
not a complete reconnect fix. Pause/resume latencies in multi-cycle stress report
the last cycle; these runs are not performance evidence. Investigate data-worker
connection lifecycles and policy epochs next; preserve all failures.

The half-close-only full native graph passes 21/21 steps, 385/390 executed tests
with five skips (unconfigured references and unavailable host alias), with cached
unit tests. The SDK graph is still running; do not claim its success yet.


## Native TCP reconnect: shared data cleanup

The [reconnect investigation](native-sdk-reconnect.md) records a narrower root
cause: traced data handshakes use distinct IDs, while libtorrent can label a
still-associated same-IP connection duplicate-peer-id. Metadata-only half-close
and separate metadata identity were insufficient; the latter was reverted.
Channel.finish_or_abort now finishes bounded TCP sends/drain as well as existing
uTP. V1 data cleanup and v2 transfer/handshake/layer cleanup use that path.
No permanent workspace, worker or allocator is added; drain scratch is1024bytes.

A separately frozen66-file runtime passes8Node+8Bun64MiB transfers with8immediate
pause/resume cycles each,128cycles and16exact SHA256outputs against independent
libtorrent. This is reliability stress, not a performance result. The focused
socket graph passes6tests including4imports. A hybrid fixture rejected the new
legitimate request cancellation before EOF; its updated exact-match cancellation
and EOF test passes5including4imports. SDK types444+69and lint232pass.

Broad validation is still in progress. An earlier graph was contaminated by an
installed-addon rebuild; a removed TCP-only trace panicked on uTP. Its55/88steps
and other failures are archived, never counted green. The later combined graph
found the hybrid fixture failure before its correction; its SDK branch is still
running. A post-fixture native graph runs separately. Read the final logs before
claiming either whole graph passes. No Tofu integration or benchmark refresh is
claimed. Source archives distinguish the frozen runtime build from the later
test-only fixture/helper edits; no other source changed between those snapshots.

The [shared-cleanup evidence](verification/goal-reconnect-shared/) retains raw
stress/failure/trace logs, source/runtime archives and SHA256manifests. A cache
archive attempt failed with ENOSPC without deleting originals; two inactive
diagnostic object directories were then archived individually and hash/mode
verified before reclaiming227386856bytes. Earlier checkpoints remain intact.


## Native reconnect validation and ownership update

The shared TCP cleanup snapshot passes the configured native graph21/21steps,
1856/1857tests with only the unavailable127.0.0.2alias skipped. That graph includes
ten early STUN tests; eleven final u32-span STUN tests pass separately in Debug/
ReleaseSafe. The STUN module and all WASM/browser/native-WebRTC work now belong to
the dedicated thread; the goal thread no longer edits that scope. Handoff sources,
RFC vectors, independent encoding golden value and limits are in native-stun-codec.md.

The broad SDK run remains red:67/88steps, with selection tracker pause failures
(ConnectionRefused) under both runtimes. The selection fixture now validates exact
request cancellations before releasing held responses; Bun passes, Node first
fails again, then a diagnostic rerun passes. That residual intermittent failure
is not declared resolved. Upload-corruption fixtures likewise now validate exact
cancellations; both targeted Bun/Node runs pass with original integrity assertions.
The earlier ENOSPC and contaminated-addon failures remain archived.

All19SDK runner declarations now use an immutable generated zigtorrent.node copy
in the build cache, rather than a shared installed path. Five build helpers receive
that LazyPath explicitly. test-sdk-unit passes13/13steps with201Bun and6Node units.
A first scope-error build is preserved. The new full SDK graph and final native
checks are running in /tmp/zt-reconnect-pinned-{full-sdk,native}.log. Types447+70pass;
three changed native fixture files lint clean. Whole-SDK lint at that instant fails
on four concurrently edited browser-file findings, reported to that scope's owner.

The Tofu owner independently delivered zig-stream.ts and70real Eden assertions on
the earlier incoming-PEX frozen SDK, with static/build checks. Production remains
libtorrent. See ../Tofu/docs/zig-migration.md and its reference hashes. No Tofu file
was modified by this goal thread. Audited SDK gaps include live peer injection,
reannounce, rate limits, super-seeding, remapping/rename, creation, proxy/LSD/NAT
operations, metadata-before-storage admission, and capacity beyond two slots.
These audit gaps are not all reproduced transfer bugs.

The separate refresh report bench/suite/results/2026-11-03-refresh/REPORT.md records
50/51qualified cases and264measures on an independently frozen incoming-PEX
ReleaseFast checkpoint. Its1GiBcase is disk-blocked. No refresh result is attributed
to these cleanup changes; small control passes do not replace reconnect stress.
All bench/suite/results files and earlier checkpoints are preserved.

The goal thread now owns core/SDK only; Tofu and WASM/WebRTC have separate owners.
The full objective stays open pending their work and integrated validation. The
next core integration requirement is an explicit metadata/storage admission gate;
Tofu must validate paths before any download file is opened. No engine switch is
claimed. Pinned-addon evidence is in verification/reconnect-pinned-addon/.


The next pinned native run has three module-test failures at its current live
checkpoint: uTP partial-read ack_due, incomplete-FIN reset_seen and persistent IPv6
seeding uploaded_bytes12expected/9observed. Its integration branch is still live.
These are actual failures, not skips; scheduling sensitivity versus protocol defects
has not been established. Preserve /tmp/zt-reconnect-pinned-native.log and investigate
before calling the final native graph green. The earlier1856-pass graph remains a
separate snapshot and is not substituted for this run.


## 2026-11-03 storage admission and Zig 0.17 checkpoint

The admission wait now constructs the absolute awake-clock timestamp with
Timestamp.fromNanoseconds; fromMilliseconds is not a Zig 0.17 Timestamp API.
Cancellation and the actual deadline are rechecked around timed Event waits.
The new defer_storage/admit_storage core and native SDK contract passes the
focused native tests and 24 real network cases (12 Bun, 12 Node), including
TCP/uTP, v1/v2/hybrid, pause/resume before permission and exact completed files.
See native-storage-admission.md and verification/storage-admission/.

The first broad admission run compiled and ran beyond the old Timestamp failure,
but found an obsolete negative ABI test using newly supported operation 32.
The negative opcode is now 33; all 42 dedicated ABI tests pass. Format and build
pass. The full native graph is still running and its recorded ABI failures remain
failures. A subsequent full native/SDK qualification is still required. The I/O
audit balances 64 post-startup task-slot acquisitions/releases with zero denials.
Engine is 31,459,776 bytes and Live stream state 8,552 bytes in that audit.

Earlier uTP regression evidence is separate: explicit pending ACK setup restores
the stream timeout test; the persistent seed test now waits for sender-counter
publication. The FIN assertions remain unchanged, with diagnostics; 80 targeted
repetitions pass without proving the original intermittent cause eliminated.
The pre-admission synchronized full native snapshot passed 21/21 steps,
1862/1863 tests with one unavailable-host-alias skip. It is not current-source
qualification. Reserved uTP runtime/benchmark files, Tofu, browser/WebRTC and
benchmark result trees were not modified by this admission work.

The corrected admission full native graph now passes 21/21 steps, 1870/1871
tests with the single unavailable-host-alias skip. Format/build pass, and the
full SDK graph has started sequentially. The initial obsolete-ABI failures are
archived separately. See verification/storage-admission/.

The admission full SDK graph now finishes 91/91 steps successfully. The native SDK
package at /tmp/zt-storage-admission-sdk is frozen/archived with per-file and binary
hashes. Default Bun and Node loading, admission dispatch and close pass. The SDK
compilation includes a separately archived concurrent benchmark instrumentation
delta after the earlier native compile; the native 1870-pass result does not
qualify that later delta. No new benchmark or production Tofu migration is claimed.
Storage admission is delivered; the global Tofu replacement goal remains active.


## 2026-11-04 manual tracker control checkpoint

Native/SDK reannounce(handle) is implemented as operation 33, using an inline
Event and the existing tracker workers. Requests coalesce, shorten the normal
interval/backoff with a one-second minimum, preserve deadlines/accounting and
reject inactive trackers/paused/stale handles explicitly. Tracker-focused Zig
checks pass 131 tests; strict ABI passes 42/42; real Bun/Node focused network
graph passes 13/13 steps. A new SDK test caught and fixed missing handle validation
before opcode 33 submission. Codec tests pass 17/17, types 459/71 and lint247.
Full native then full SDK are running sequentially; no global pass yet.

This refresh does not yet connect newly returned tracker peers: the existing
download lifecycle requests zero peers. Live peer injection remains required,
as does the existing HTTP min-interval policy gap. See native-tracker-reannounce.md
for exact scope and evidence. No Tofu, reserved uTP runtime, browser/WebRTC or
benchmark result files were changed by this work.

Reannounce native qualification passes 21/21, 1892/1893 tests with one unavailable
host-alias skip. The later full SDK graph is red, 83/93 steps: metadata persistence
Bun NoSpaceLeft, Node large-piece V2SdkDeadline, Bun hybrid64MiB uTP Timeout, plus
seven dependent unexecuted steps. Last-tail progress had hidden the earlier errors;
the full summary overrides those provisional status updates. All failures are
retained. Same-addon sequential retries are running; no global SDK success or
fully qualified replacement package is claimed. Frozen layout audit isolates
256 extra Engine bytes for reannounce (31544064 vs synthetic baseline31543808).

Same immutable addon retries pass metadata persistence Bun and large v1 Node.
Hybrid64MiB uTP Timeout reproduces twice more with sufficient disk; the full
default four-case sequence fails while64MiB-only passes. The admission addon and
a separate control restoring only old stream.zig both pass four cases. A10s
receiver-only diagnostic also passes, but first data arrives before3s in that
observation, so root cause is still unproven. Deadlines/assertions of the live test
remain unchanged; it now logs source/receiver snapshots on failure. Reserved
connection.zig and benchmark runner remain untouched. No global SDK success is
claimed; continue stream/deadline isolation before qualifying the new package.


## 2026-11-04 default uTP investigation and forced DHT refresh

The default-budget uTP timeout remains intermittent. A reconstructed-source addon
also reproduces it in alternating runs; print diagnostics, error-only atomic
counters and a copied-binary error-tag control do not reproduce it in their
observed repetitions. An unchanged binary copy and the original both later pass
quiet repeats. None proves root cause or a runtime fix. LLDB attach was denied.
Diagnostic sources, binaries, setup failures, logs and hashes are archived under
verification/tracker-reannounce/timeout-investigation/. No reserved uTP file or
benchmark result was modified by this investigation.

The first frozen full SDK replay fails at56/93 due to omitted sdk/examples in
our source archive. The missing inputs are separately archived, then a complete
replay starts. Its result is separate from the original83/93 runtime failures.

The actual Tofu binding forces tracker refresh ignoring min interval and forces
DHT announce. The native command is extended to wake an existing DHT publisher,
including a DHT-only seed. Read-only discovery is explicitly distinguished from
an active publisher. Six monitor tests pass; the new UDP SDK fixture fails with
InvalidTrackerStatus against the previous addon. Format/types pass; frozen
network/global validation follows the complete SDK replay sequentially. The
remaining live-discovery/injection contract is not claimed complete.

The corrected frozen-source full SDK replay completes93/93 successfully, in622s.
Its sources include the explicitly archived examples supplement; the exact addon,
logs/status/load samples and hashes are retained. This is a later successful run,
not a resolution of earlier intermittent timeouts. It predates the DHT extension.
The extension's first compile caught an unreachable error-switch else branch;
that failure is retained and the exhaustive switch is corrected before replay.

DHT extension format/build,153/153 DHT tests and13/13 focused Bun/Node SDK
steps pass on the corrected frozen source. Native global validation is running.
Disk briefly fell below1GiB during concurrent work; only verified archived
diagnostic artifacts and six inactive derived cache directories were reclaimed.
No source/checkpoint/benchmark result was removed. The read-only discovery and
new-peer injection gap remains open.

The first DHT-extension global native run finishes red19/21,1938/1946 tests
(5 skipped,3 failed). The three HTTPS failures are FileNotFound for omitted
sdk/tests/fixtures/root.der in our frozen copy. All six missing SDK fixture
files are now separately archived/hash-verified and copied into that snapshot.
The initial graph remains red; the native retry, I/O audit and full SDK graph
are scheduled sequentially, stopping on any failure. Sources, binary hashes and
logs are in verification/dht-reannounce/. Production Tofu is unchanged.


## 2026-11-04 DHT qualification and live download peer admission

DHT extension full SDK completes93/93. The native retry completes21/21 with
5 skips; the four missing-reference uTP cases are covered by a subsequent
19/19 native supplement with the explicit IPv4/IPv6 C++ drivers. The remaining
skip is the host-alias case. The original19/21 missing-fixture failure remains
archived. The first supplement invocation used incorrect target names and is
also retained. A pipe-captured I/O audit gives valid JSON (the merged regular
stdout/stderr capture had overwritten its prefix): Engine31544064 bytes,
64 balanced post-startup acquisitions/releases, zero remaining/denied slots.
The frozen package /tmp/zt-dht-reannounce-sdk passes default Bun/Node loading,
operations32/33 dispatch and close. It predates live peer injection.

Native/SDK connect_peer(handle,address), operation34, is implemented for download
metadata/data workers. A bounded registry retains contacts across phases and
pause/resume, with borrowed-signal detach and one queued wake.36 native focused
tests and18 SDK codec tests/218 assertions pass. The focused network graph
passes13/13:28 exact native transfers across both runtimes, v1/v2/hybrid, TCP/uTP,
fetched/cached metadata and resume, plus2 independent C++ libtorrent/uTP cases
with exact27-byte payloads. First compile/test-expectation failures are retained.
Full format/build/native/SDK and I/O audit run sequentially on the frozen source.
Seed outgoing connections, persistent empty-source discovery, automatic contact
forwarding, recycling/capacities and other Tofu gaps remain open. No production
Tofu or reserved uTP file/benchmark result was changed. See native-live-peers.md.

Live peer admission full native graph passes21/21,1955/1956 tests with one
unavailable-host-alias skip; both C++ driver options were supplied. Format/build
pass. The fixed I/O audit gives Engine31554432 and Live13720 bytes,64 balanced
task acquisitions/releases, peak24 and zero denial/in-use. Whole SDK95-step
qualification is running. The current shared tree's format check now passes
after the dedicated SCTP work progressed; the native result still qualifies
the frozen source, not all later shared WebRTC/SCTP edits.


## 2026-11-04 automatic contact forwarding checkpoint

Manual injection full SDK finishes95/95. The70-file package at
/tmp/zt-live-peer-sdk is archived and passes default Bun/Node loading, operations
34/33/32 and close. It predates automatic forwarding and remains separate from
current edits. Native qualification remains1955 pass/1 host-alias skip.

Tracker refresh now requests contacts for active registered downloads and forwards
them into the bounded registry. Incoming download DHT publishers forward peers
from fresh token lookups, excluding the exact local listener. A synchronous
pending-refresh path handles the metadata phase before the periodic worker starts;
a worker-active flag prevents stealing its queued requests. Known metadata peers
can be retried while new contacts remain preferred. The previous addon reproduces
Timeout on the new metadata rediscovery scenario. The initial focused graph
passes13/13 with60 exact scenarios across Bun/Node, UDP/HTTP trackers, fetched/
cached v1/v2/hybrid metadata, TCP/uTP and DHT publisher rediscovery.

A subsequent review serializes the shared tracker workspace and returns peer
responses in resolver-owned buffers, preserving existing tracker fallback without
a background/foreground buffer race. Additional native tests cover worker
ownership, expiry, metadata retry, self filtering and response-buffer reuse. The
first native compile caught an untyped byte-array literal in the new test; the
corrected run is ongoing. Initial SDK fixture lint/type failures are retained in
the source correction history; types now pass464/71 files. No production Tofu,
reserved uTP file or benchmark result was modified. Persistent empty-source
discovery, read-only DHT forcing and seed outgoing connections remain open.

The serialized redelivery version passes the repeated60-case focused graph and
full native21/21:1960 pass,1 unavailable-host-alias skip, with C++ references.
The full97-step SDK graph is running. The audit gives Engine31554432, Live13720,
tracker workspace515376 bytes,64 balanced acquisitions/releases, peak24, zero
denials/in-use. A subsequent review finds a mixed-response edge: new contacts
were returned but retries of re-advertised known contacts were discarded. The
new regression reproduces TestMissingRetry; one bounded deferred batch fixes it
and6 filtered tests pass. Its own focused/native/SDK qualification is queued
after the first graph, preserving version boundaries. See native-rediscovery.md.

The first auto-forwarding full SDK graph is red54/97, three failed commands:
engine_network Bun/Node exceed the retained two-request assertion after resume;
manual reannounce Bun returns InvalidTrackerStatus. Retained peers could bypass
v1 tracker registration on resume. The original result is retained, and the
queued follow-up correctly did not start on those failed prerequisites. A fix
uses the existing bounded preparation task concurrently with v1 data/cache
verification, starts the queued monitor phase and forwards newly registered
contacts. The three failing commands now pass (manual13/13, engine Bun, engine
Node). The two-request assertion is unchanged. Full final-* qualification is
running on /tmp/zt-rediscovery-mixed-retry, including the mixed-contact fix.

That final-* candidate passes format/build,47 focused Zig tests and60 exact
rediscovery transfers. Its complete native graph is red18/21:1959 pass,1
host-alias skip and1 crash. The existing preparation-saturation test catches
source access before admission of the bounded preparation task. Announce-phase
activation now lives inside the admitted task. The unchanged regression passes
with all6 filtered/import tests, and the admitted-format/admitted-build checks
pass. Shared-tree format also passes. The replacement admitted-* sequence is
running tracker/rediscovery, native-global, audit and full97-step SDK checks;
neither earlier red graph is converted into success. The crash binary and the
ordered correction are archived. Six inactive derived-cache directories, about
806MB, were archived with SHA256/mode verification before removal as disk space
fell near250MiB. Sources, results, frozen packages and active binaries remain.

The admitted candidate repeats tracker13/13 and all60 exact rediscovery transfers.
Its native graph fails15/21 solely on two NoSpaceLeft compilation errors;
398 pass/1 host-alias skip, no observed test crash. The next space-* capture itself
fails with ENOSPC, leaving no complete command status; its result is unknown.
Both failures remain distinct. Additional inactive derived-cache archives were
SHA256/mode verified before removal, leaving3.8GiB; space-retry-* now repeats the
unchanged frozen native/audit/SDK sequence. No package is released as qualified.

Separately, shared HTTP/HTTPS response handling now retains and validates optional
min interval, and regular download/seed scheduling uses max(interval,min interval).
Forced reannounce keeps the existing one-second local bound and bypasses the hint.
An isolated behavioral RED accepts an invalid negative hint before correction;
49 codec/schedule tests then pass, as does shared format. The existing real HTTP
completion/retry fixture now asserts the returned minimum reaches Service.query's
schedule; this new caller assertion and full build/native/SDK checks are pending.
Its822-file source snapshot is separate from the current SDK qualification.
See native-http-minimum-interval.md. Tofu and reserved uTP files remain untouched.

The automatic-discovery space-retry native graph now passes21/21:1950 executed
passes,1 unavailable-host-alias skip and three cached run-test groups. The full
1517-test root group executes, including the preparation-saturation assertion.
The I/O audit passes with Engine31554432, Live13720, download tracker workspace
515376 bytes,64 balanced acquisitions/releases, peak24 and zero denials/in-use.
The97-step SDK graph is running against addon SHA256 a7b381d6e4bd974cbffb1880c526aa7a189d32b749dc9229aea9d823149045e6.

The70-file native package /tmp/zt-rediscovery-sdk and native CLI/addon are archived.
Package metadata is explicitly qualified:false while the SDK graph is pending.
Default Bun/Node loading, native operations34/33/32 and close pass from that copy.
The budget table now records this frozen audit instead of stale earlier sizes.
The HTTP qualification waits for successful completion of this exact SDK graph;
it will not start when a prerequisite fails or ends without a command status.

The current requirement/evidence index is [Tofu replacement gates](tofu-readiness.md).
It preserves source/version boundaries and lists the remaining native, browser,
product and performance gates without a percentage completion estimate. Frozen
package/archive hashes match all70 files and both archived native artifacts;
the SDK qualification is still pending rather than inferred from this check.

The frozen automatic-discovery SDK graph now finishes97/97,832.03 seconds.
The70-file package /tmp/zt-rediscovery-sdk is qualified for this native checkpoint;
its binary/archive bytes remain unchanged and match their manifests. The earlier
54/97 SDK graph, native saturation crash, disk compilation failures and lost
ENOSPC capture stay archived separately. This is not production Tofu/browser or
performance qualification. The current full requirement index remains open.

After that successful prerequisite, HTTP format-full/build-full and35 focused
caller tests pass, including the real completion/retry fixture asserting its
120-second minimum reaches Service.query's schedule. native-full is running;
audit/sdk-full remain dependent on success. Later shared SCTP work is excluded
from this frozen HTTP snapshot as documented.

HTTP minimum-interval qualification completes: native21/21,1963 pass/one host
skip, pool audit and SDK97/97 (846.14s). /tmp/zt-http-minimum-sdk has70 archived
files and passes default Bun/Node controls/loading/close. Its archive matches all
file hashes; CLI/addon are archived separately. No later managed discovery or
SCTP work is included.

The later optional keep_discovering start flag32 now holds source-less/depleted
downloads for late peer injection within their execution deadline. It retains
pause/resume/remove cancellation, uses existing workers/inbox and a25ms bounded
idle poll. Inactive metadata trackers refresh due records under the same lock;
active worker ownership is preserved. Direct v2 consumes late inbox updates on
each candidate turn; hybrid retries honor batch start. Defaults, private checks
and explicit64/128-peer bounds remain intact; no recycling/seed initiation or
read-only DHT repetition is claimed.

The qualified older package reproduces NoPeers on the source-less managed v2
case. New codec41 tests/607 assertions and types465/71 files pass. Initial native
compile rejects clock-name shadowing; that failure is preserved, then58 focused
native tests pass. Build/format pass. The new focused SDK graph passes13/13:
24 exact native scenarios across Bun/Node, v1/v2/hybrid, TCP/uTP and fetched/
imported metadata, all paused/resumed before injection, plus2 exact independent
C++ libtorrent/uTP transfers and2 absolute-expiry/no-output cases. Full native,
audit and99-step SDK qualification are running sequentially on the frozen
/tmp/zt-persistent-discovery-snapshot. See native-persistent-discovery.md.

Managed waiting then passes the full native21/21 graph:1965 pass/one host-alias
skip,320.26s. Audit passes with unchanged Engine31554432/Live13720/tracker515376
bytes,64 balanced task-slot operations, peak24 and zero denials/in-use. The99-step
SDK graph has started. Shared-tree format and types also pass. Shared lint's
initial test-style failures are corrected without runtime changes; lint and the
41 codec tests pass again. Those test-only corrections remain separate from the
currently running frozen graph. No managed-waiting package is qualified yet.

Managed waiting completes SDK99/99 (854.29s). The70-file package at
/tmp/zt-persistent-discovery-sdk is qualified for this native checkpoint, with
CLI/addon/source archives and per-file hashes. Default Bun/Node loading and
controls34/33/32, source-less managed start, pause/resume/remove/close pass.
After the graph terminates, test formatting/stronger flag assertion and README
are applied;41 codec tests and lint pass. Eight additional source-less imported
v2/hybrid magnet cases pass across TCP/uTP and Bun/Node with pause/resume, bringing
the exact native matrix to32 plus two independent C++ cases. Production source
and binary bytes remain unchanged. No production Tofu or browser migration,
complete pause-race elimination or benchmark gain is inferred.

The managed native checkpoint's CLI and instrumented phase runner build in
ReleaseFast under /tmp/zt-managed-native-release. A standalone C++ reference also
builds after the missing phases.hpp dependency is restored in the frozen harness;
its current bounded alert mask is explicitly recorded. The first compile and
first coordinator missing-snapshot.py failure remain retained, with no measured
result claimed. All four native binaries/library are archived/hashed.

The complete39-file benchmark harness closure is frozen, with the instrumented
Zig/CPP build-source hashes checked against the compiled versions. The fresh
1GiB controlled128MiB/s case is queued for ten quiet seconds while other uTP
measurements/builds finish. It uses standalone native clients and separate raw
records; process sampling will identify observed overlap. The original partial
directory remains, and no complete51-case refresh or performance gain is claimed.
See verification/managed-native-benchmark/README.md and collection-retry-state.json.


Read-only DHT forcing now has a separate cancellable worker on the existing
lookup workspace, serialized with foreground discovery. Command33 routes manual
requests independently of publisher requests and forwards contacts through the
bounded inbox. Magnet initialization, cached metadata, transfer work teardown,
pause/resume and policy deadlines are connected. No periodic retries are added.
The previous qualified package reproduces InvalidTrackerStatus. Thirty-four
focused native tests pass, followed by an added expiry/startup regression. Both
Bun and Node individually pass six exact transfers each across TCP/uTP and
v1/v2/hybrid, including empty lookup and pause/recovery. Full native qualification
and pool audit run on /tmp/zt-readonly-dht-snapshot. Initial compile, malformed UDP
fixture, snapshot format and SDK hybrid fixture-timing failures remain retained.
See native-readonly-dht-refresh.md. No complete SDK or Tofu qualification yet.

The managed steady retry passes eight exact1GiB outputs but performance is
rejected because foreign uTP processes overlap. A stricter calm attempt stays
queued separately and is suspended during our readonly qualification. Verified
inactive derived cache objects are archived with hashes/modes before reclamation;
shared source, frozen binaries and all benchmark results are preserved.


The initial readonly candidate passes the focused SDK target13/13, complete
native21/21 (1969 passes/one host skip) and pool audit. Review then reproduces a
throttle defect when workspace acquisition is delayed1100ms. A distinct RED
UDP test fails before correction; all12 focused DHT refresh/reannounce tests
pass after computing the next permitted time at actual workspace acquisition.
The corrected production file is archived separately and now undergoes its own
sequential format/build/focused-SDK/native/audit checks. The initial full green
graph is not reused to qualify that later correction. Complete SDK remains
pending; owned sources match the isolated corrected snapshot by SHA-256.


Throttle-corrected readonly discovery passes its own native21/21 (1969 passes,
one host skip), focused SDK13/13 and audit; its native binaries are archived.
A subsequent isolated RED test reproduces worker termination across an idle
policy deadline. The new worker retains queued refreshes until an active policy
epoch, polls deadline changes within25ms, and preserves throttling across those
changes. All12 focused tests pass, including the new real UDP rearm test.
Fresh qualification is running at /tmp/zt-readonly-dht-policy-snapshot, with its
own838-file source archive under verification/readonly-dht-policy. An attempted
shared probe instead hits concurrent DTLS parameter shadowing; this is retained
and the DTLS owner's files are untouched. No global shared-tree green claim.

The calm benchmark guard reaches its1800-second bound while foreign uTP jobs
remain active. Its PID then disappears with no result directory. This is
recorded as terminal-not-started, retaining the last observation and leaving
exit_code unknown because its output handle is unavailable. No calm performance
samples exist and the earlier contended comparison stays unqualified.


The readonly policy checkpoint completes native21/21 (1970 passes/one host
skip), audit and SDK101/101 (895.00s). Its addon is unchanged across the complete
graph: e4506e02f94772e4d26087585c3e99a6a76d9f58a1d4d65120bfe95bc73921dc.
The package job waits for observed uTP timing jobs before copying/sealing the
70-file native package and running default Bun/Node factory/control smoke tests.

A new standalone Engine benchmark driver is implemented. It reads/authenticates
v1 input during startup, initializes the actual Engine, starts imported metadata
with an explicit peer, observes verified physical completion, then removes and
closes. Two driver argument/identity tests and six harness/analyzer tests pass;
shared formatting passes. Four new cases declare fresh/half/complete and1GiB
controlled load; they are not measured/qualified yet. The frozen overlay and
preparation job retain provenance, wait for an observed quiet interval before
cache reclamation/builds, and will run full native checks plus independent C++
fresh/half/complete interop. No new performance claim is made. Reserved uTP
files and Tofu are untouched. See verification/native-engine-benchmark/.


/tmp/zt-readonly-dht-sdk is now sealed and qualified for the native1970/SDK101
checkpoint:70 files, default Bun/Node load and controls34/33/32, managed waiting,
pause/resume/remove/close, archive and directory hash checks all pass. Its
manifest records macos/aarch64/Zig0.17.0 and retains the same e4506e02... addon.
Production Tofu and browser qualification remain separate. The later Engine
benchmark is outside this package's frozen code scope.

After60 observed quiet seconds, benchmark preparation archives/reclaims13 inactive
derived cache entries with verified content/modes. The first attempt then refuses
to replace an older format-status.json before any validation command. Its source
copy and failure are retained; a distinct resume verifies all source hashes and
uses format-snapshot. Format, default CLI build and driver target pass; full
native tests are running before ReleaseFast build and C++ interoperability.
No performance result is qualified. All reserved uTP and benchmark-result files
remain preserved.


The standalone Engine checkpoint passes native23/23 and ReleaseFast build, then
fails its first strict C++ interop case: source payload exceeds16MiB by128KiB.
The exact source-volume assertion is preserved. A diagnostic TCP relay proves
eight initial block requests are duplicated across already-buffered unchoke/
choke/unchoke controls; the final file hash is exact. The real state-machine
regression emits34 request bytes instead of17 before correction.

Swarm request refill now yields to unread buffered bytes and incomplete frames.
The regression and32 focused tests pass, including partial-header coverage.
A separate839-file checkpoint builds and its unchanged strict C++ fresh/half/
complete cases pass: six exact outputs and expected uploaded counts. These are
functional single-round checks, not qualified performance data. Full native is
running. Low disk space gates later audit/SDK work by suspending only our outer
coordinator; its existing native child continues. Source/binaries and failures
remain archived. See native-buffered-control.md and verification/buffered-choke/.


The buffered-control guard resumes its coordinator after verified archival/
reclamation of21 inactive derived cache entries. Native23/23 passes with1973
executed passes and one host-alias skip; audit passes. Complete SDK is running
on the same839-file checkpoint. Independent C++ fresh/half/complete interop has
already passed with all six exact hashes and exact source payload counts.
The sealed e4506e02... readonly-DHT package remains a separate earlier artifact;
it is not relabeled as containing this later fix. No performance qualification.


Buffered-control SDK qualification completes101/101 (878.89s). The new70-file
/tmp/zt-buffered-choke-sdk package is sealed with addon5c8a4f69...; Bun/Node
default load, native controls and managed pause/resume/remove/close smoke pass.
Its sources, binary/package archives and hashes remain distinct from the earlier
e4506e02... readonly-DHT package. Only the generated SDK addon changes during
the frozen build; the initial package-check failure is preserved.

The shared Zig0.17 admission deadline uses fromNanoseconds. A new pending-wait
expiration regression and all12 focused admission tests pass. The bounded rate
controller foundation now has explicit root test reachability: six named quota
tests pass among12 focused tests. Earlier import-only commands are retained and
are not rate validation. No runtime throttling/SDK limit API is wired yet. Shared
format/default build pass; full native is running. See native-transfer-rates.md.


The current shared native graph finishes23/23:2149 tests pass, five skip,300s.
This command does not supply the optional independent-uTP reference flags; it
is separate from the earlier frozen reference-enabled native and SDK runs.
After shortening rate-test lines/local names, all six named rate tests pass
again (12 total), final format/default build pass. The pending-admission
expiration regression passes. Source overlays, exact commands/statuses and
logs are archived in verification/transfer-rates; no rate integration, new
performance comparison, final reconnect stress or Tofu completion is claimed.


Native download rate gates now bind fixed global/local credit to Engine slots,
request windows and staged paths. Denial preserves pending slots; resume retains
limits and slot reuse resets local state. Eight real memory/staged v1/v2 TCP/uTP
transfers pass quota-zero waiting, local blocking across pause/resume and exact
completion. The30-test focused request/stage group and I/O pool audit pass.
The Engine struct is31625024 bytes; no new allocation/task/dependency is added.
Upload and SDK rate controls remain unfinished. Review reproduces a stale
rate-wait flag on remote choke; a correction is being verified separately.
Reference-enabled full native is running on the preceding download overlay.
All source overlays and failures are retained in verification/transfer-rates-download.


The download-rate overlay completes its final native gates: format and default
build pass; full reference-enabled graph23/23 passes2173 tests with one skip
in313.37s. The preceding graph2172/one skip remains separate. The remote-choke
reset regression reproduces RED and passes GREEN;19 focused deadline/swarm
tests pass. Source overlays, CLI/reference binary archives, hashes and all logs
are retained in verification/transfer-rates-download. Native Engine memory and
I/O pool audit pass within fixed startup structures. This overlay has no upload
enforcement or SDK rate controls and is not in the sealed5c8a4f69... package.
The global goal remains incomplete; no new performance result is qualified.


Upload queues and SDK global/local rate controls are implemented. Eight native
upload cases and codec/queue/cancellation/corruption tests pass. Both Bun/Node
pass six v1/v2/hybrid TCP/uTP rate scenarios on a frozen addon, including positive
payload-derived minimum duration, metadata under zero, local state across
pause/resume and exact bytes. The initial8s-helper failure is preserved with its
sources/binaries; the corrected512KiB fixture needs at least15s after burst at
32KiB/s. A second full native graph fails twice on the same old unknown-op35
sentinel, now a valid getter. The targeted maxu32 sentinel update passes. A third
frozen checkpoint changes only that test and is running full native/audit/SDK.
No new SDK package or performance comparison is qualified yet. See
native-transfer-rates.md and verification/transfer-rates-upload/.


Supplementary positive-cap probes pass six cases per runtime on the calculated-
window addon: isolated global/local download/upload128KiB memory transfers and
actual2MiB stage upload/download. Exact payloads and source counts plus minimum
duration checks pass; they are not comparative performance measurements. The
sentinel-adjusted full graph then fails at main unit compilation with
NoSpaceLeft (other groups446 passes/one skip); it is not qualified. The first
reserve stays below4GiB and is recorded not-started. Smaller inactive derived
objects are now archived and reclaimed before retrying the same frozen source;
see opcode-sentinel/after-small-object-state.json. All earlier statuses remain.


The smaller5MiB-object reserve ends just below4GiB and is preserved as
not-started-insufficient-reserve. A further verified pass includes inactive
1..5MiB objects; free space is about4.5GiB and increasing. Its exact process99010
is confirmed live by the after-final-margin coordinator before waiting. That
coordinator will retry native/audit/SDK on the unchanged final snapshot and
record distinct after-space statuses. No complete graph/package success is
inferred from the targeted checks or the recovered space.


The final rate checkpoint resumes after the verified disk reserve and passes
native23/23:2203 tests pass, one skips. Audit passes next; the Engine struct is
31625088 bytes and its existing fixed I/O pool remains the measured scope.
The full SDK graph is now running;225 unit tests across29 files pass within
that command, without implying overall SDK completion. A delivery coordinator
verifies live qualification process1014 before waiting, then will create the
new package, test package-name conditional exports/default factory in Bun/Node
and run the frozen64MiB C++-source immediate-resume stress with per-round stderr
archives. Consult opcode-sentinel/after-final-margin-state.json and
opcode-sentinel/delivery-state.json; no package/stress success is inferred yet.


The final rate SDK graph terminates unsuccessfully:100/103 steps succeed, with
utp_seed_network Bun failing and its dependent Node step unrun. The first failure
is an intentional mid-frame pause classified TruncatedFrame; the test now accepts
that documented framing error only in the forced-disconnect branch, requiring a
nonzero exit and ready-only output. The original frozen source is preserved.
A focused test-only overlay then reveals a separate real failure in the paced
success case: source peer_errors1 after32768 uploaded bytes, client TruncatedFrame.
The same overlaid test passes against the earlier sealed buffered-control addon.
No new package, reconnect stress or performance qualification has run. Separate
logs and diagnostic sources are in transfer-rates-upload/opcode-sentinel/.


Paced regression isolation: rate-scope-disabled still fails500ms; disabling
PMTU only in that diagnostic seed makes it pass. The initial512-byte payload
requires at least640ms per32KiB piece through the fixture's10ms-per-packet relay.
The shared fixture now uses1000ms while still requiring a transfer longer than
1500ms, zero seed peer errors and exact bytes. Full uTP-seed focused Bun and Node
commands pass on the unchanged70cabf77... original addon. No production Zig
change from the diagnostic probes is applied. All red commands, one diagnostic
print panic and the successful controlled probes remain archived separately.
A new paced-fixture snapshot changes only this SDK test among890 source files.
Its full graph/package/stress remain unqualified; a live independent uTP
collector prevents starting disk reclamation or heavy qualification now.


The paced-fixture reserve completes with verified archives of inactive derived
objects and about4.3GiB free. The separate candidate format and default build
pass; native-full is running with both independent uTP reference flags and-j1.
The live delivery coordinator is recorded in
verification/transfer-rates-upload/paced-fixture/coordinator.json. Package/stress
are conditional on actual complete native/SDK qualification, not on focused
fixture success. No new production Zig change or performance result is claimed.


Paced-fixture native23/23 passes2203 tests/one skip. The first audit cannot spawn
a removed cached executable (FileNotFound), preserved as failed; its verified
archive restores that exact object and audit-restored passes. Engine31625088
bytes;64 balanced I/O acquisitions/releases, peak24, zero denied/in-use. Two
rate declaration lint errors are fixed with unchanged signatures/exports; their
format-only packaging overlay and assertions are archived separately. SDK graph
resumption follows the successful audit, preserving every earlier failure.


The paced-fixture SDK graph finishes100/103, failing only when the PEX bridge
spawn returns ENOENT; its dependent Node command is unrun. Both uTP-seed commands
now pass. The exact bridge object was archived by our derived-cache reclamation;
it is restored with hash verification and the SDK input artifacts are retained.
The first graph stays failed. A distinct full retry is gated on observed uTP
collectors ending; package and reconnect stress have still not run.

Public TLS corpus:160 distinct actual bundled root DER files expose six
zero-serial rejections. The parser now accepts canonical zero without relaxing
negative/length or authentication checks. A behavioral RED is retained,24 focused
parser/import tests and a separate authenticated-chain test pass; six real public
root self-signatures verify. The corrected frozen CLI builds and corpus replay
confirms those six cases advance to the intended CA-as-server rejection. Other
algorithm/constraint and two key-usage cases remain; default/system trust is not
implemented. Shared formatting passes, but shared build fails in concurrent TLS
transport callback code; complete shared checks remain pending. See
native-public-tls-trust.md and verification/public-tls-roots/.


TLS serial checkpoint native23/23 passes2205 tests/one skip. Shared build now
passes; shared test remains red at2238/2245 (five skips, two InvalidPayload
failures in concurrent cached-SACK uTP tests). Its reserved files stay untouched.
The rate SDK retry after bridge restoration fails99/103 on pure64MiB v2 Timeout.
That exact selected case passes on the unchanged addon; an instrumented test-only
copy captures exact67092481 bytes,64 progress transitions and completion in1873ms.
This is evidence for diagnosis, not a resolved intermittent failure or full green.
An unqualified72-file integration preview is sealed at/tmp/zt-rate-limits-preview-sdk;
Bun/Node package-name/default factory and lifecycle/rate smoke checks pass. Its
manifest retains qualified=false and explicitly excludes the later TLS serial fix.
No new reconnect stress or performance collection has run. Twelve inactive test
executables use verified transparent filesystem compression, recovering about
1.18GB allocated storage while preserving their cache paths, bytes and metadata.


The selected64MiB diagnostic also passes in Node on the same6c54826d... addon,
with exact67092481 bytes and68 observed progress transitions. No fixture deadline
was changed and no full-SDK success is inferred. PREVIEW.md records the usable
local package and its unqualified boundary for Tofu integration, including atomic
global/local limit semantics and configuring deferred downloads before admission.
Additional transparent compression of19 inactive compiler objects preserves
paths, bytes, modes and mtimes, reducing allocated storage by640712704 bytes; no
SDK/CLI/benchmark binary is changed. Reserve still varies with concurrent work.
The full SDK Timeout remains the next diagnostic/qualification issue.


Outgoing-v2-PEX frozen948-file checkpoint: the protected full SDK retry now
passes107/107 on unchanged sources and addon2700a112af0f..., and both minute-cadence
wire checks pass. Initial105/107 failure and sleep-gap evidence remain separate;
no causal race fix is inferred. Sources/artifacts are archived and read back.
A75-file package at/tmp/zt-v2-pex-sdk passes package-name/default-factory Bun/Node
checks and public HTTPS/private override on Bun. Its initial Node public request
fails HttpInvalidResponse; an unchanged retry passes. Package manifest retains
this failure and limitation. This package excludes the later cross-transport-port
overlay. No production Tofu migration or new benchmark is claimed.

The idle-seeder cancellation hang is reproduced on the exact archived executable
and narrowed with diagnostic-only logging to Group.concurrent. A deterministic
standalone diagnostic shows Zig0.17 macOS debug allocator stack unwinding can
consume cancellation when its self-debug-info mutex is contended. This is
separate from the production fixed I/O pool. UtpSeedFixture now uses the existing
bounded production Runtime; startup/teardown still use std.testing.allocator for
leak detection. The finite two-connection workaround is removed and the port
tests explicitly cancel an infinite listener. All400 repeated IPv4/IPv6 v2/hybrid
network cases pass on the frozen corrected test executable, unchanged by hash.
Frozen format/build, native23/23 (2307 passes/five skips) and I/O audit now pass.
The pool audit records64 balanced acquisitions/releases, peak24, zero denied or
remaining slots. A separate deterministic fixed-pool cancellation diagnostic
passes under the same debug-info lock contention. The final working-tree delta
only formats the tuple under100 columns; its format/build checks pass separately.
Earlier hangs and the failed standalone diagnostic are retained under
verification/idle-seed-cancellation/. No shipped cancellation runtime fix or
universal intermittent-race resolution is claimed.


Direct-v2 transport fallback is implemented through core, Engine, ABI and SDK:
start_v2 transport auto prefers TCP, retries uTP on connectivity failure, and
retains the global deadline/peer identity/authentication. Explicit transports
remain strict. Post-handshake network failures also retry once on the other
transport; no repeated bounce, allocation, worker or workspace is added. Actual
transport drives PEX flags.13 focused Zig tests pass; Bun/Node each pass eight
real4MiB-class exact-byte IPv4/IPv6 pure/hybrid transfers with TCP stalled before
or after handshake. Original refused-TCP and post-handshake Timeout REDs remain.
SDK codecs/typechecking/changed-file lint pass; full frozen native/SDK graphs
remain pending. Generic magnets, v1 and automatic family switching remain open.
See native-v2-transport-fallback.md. A NoSpaceLeft compilation and an invalid
cached executable signature are retained separately from passing fresh builds.


The same direct-auto addon also passes independent C++ libtorrent2.1.2.0 serving
pure/hybrid over IPv4/IPv6 under Bun and Node. Each seeder explicitly confirms
uTP-only/incoming-uTP, exact4177921 uploaded bytes and clean exit; the client
compares every output byte, then reimports/resumes offline with zero writes.
The initial wrong C++ helper mode remains a failed preparation. The new SDK
build target includes these reference cases alongside stalled-TCP tests. This
is functional interop, not a benchmark or automatic family-switching proof.


Direct-auto frozen953-file validation now passes native23/23 with2318 tests/one
skip, using the pinned C++ fixture for both IPv4 and IPv6. The I/O pool audit
passes64 balanced acquisitions/releases, peak24, zero denied or remaining slots.
The new SDK target passes15/15 steps,16 stalled-TCP transfers and eight C++
transfer/offline cases. Source/binary archives are read back and hashed in
verification/v2-transport-fallback/native-target-result.json. Complete SDK graph
is still running under its guard; no new auto-transport package is qualified.
The prior75-file outgoing-PEX package is preserved. Generic magnets/v1/family,
capacity, production Tofu/RTC and final native/C++ benchmarks remain open.


The direct-auto953-file SDK graph completes111/111 with unchanged inputs.
Its75-file package/tmp/zt-v2-auto-transport-sdk now passes default package-name
Bun/Node factories, lifecycle, sixteen stalled-TCP cases and eight independent
C++ exact/offline cases. Addon eb59fb56f6b47c1bf628c68d3576354cf6f0b842ad4b14cb7733da39d017785a.
Package/source/artifact archives are read back and hashed. This does not include
the later metadata-fallback foundation or establish production Tofu/RTC closure.

Metadata transport fallback now reserves a bounded first-attempt budget before
trying the alternate transport under the original overall deadline. The same
identity and caller-supplied nonoverlapping buffers are retained; close drainage
has a separate bounded grace within that deadline. Shared transport error
classification also serves v2 data download.18 focused native tests pass,
including real IPv4/IPv6 stalled TCP with observed EOF before uTP identity reuse,
authenticated v1/hybrid/full-v2 metadata, corruption and buffer/deadline bounds.
The refused-TCP RED and a test-only obsolete Timestamp API compile failure remain
archived. Magnet/layer/swarm/SDK generic wiring and full new-source validation
are still pending. No new performance result is claimed.


The new metadata954-source snapshot also contains concurrent uTP stream/close-test
and README changes, copied unchanged and separated in concurrent-inputs.json.
Its first full native run fails19/23 on NoSpaceLeft compiling the unit executable;
450 executed tests pass/one skips, but audit/SDK do not run. This failure is kept.
Verified transparent compression of68 inactive derived-cache files preserves
bytes/paths/modes/mtimes and reduces allocated storage by4308918272 bytes. A
separate retry requires3GiB initial free space, rechecks all954 hashes, and runs
under independent guards. Metadata full qualification remains pending until its
actual result; the prior953 direct-auto package stays qualified and immutable.


Metadata combined954-source retry completes native23/23,2264 executed passes/one
skip plus cached groups, I/O audit and explicit uTP SDK19/19 steps. All source
hashes and archived artifacts verify unchanged. The initial NoSpaceLeft failure
is retained in result.json.initial_attempt. No complete SDK graph/new package
is claimed for954; the qualified953 direct-auto package remains distinct.
Current v1 swarm/layer fallback and shared budget extraction require their own
qualification; this successful snapshot does not cover later working-tree edits.


The frozen956-source v1-swarm/v2-proof fallback foundation passes format/build,
native23/23 (2331 passes/one skip), I/O audit and explicit uTP SDK19/19 steps.
Original refused-TCP negatives, proof test preparation failures, source/binary
archives and readback hashes remain in verification/v1-transport-fallback/.
It preserves the inherited concurrent uTP ACK-close delta unchanged. No full
SDK graph, generic start auto, new package or benchmark is covered by956.
Later generic Engine/magnet/ABI/SDK wiring is being validated separately.


Generic Engine.start/magnet/import ABI and SDK auto transport are now wired across
v1/v2/hybrid metadata, proof hydration and data. Public declarations and every
start envelope carry the setting; forced-uTP conflicts and controls remain
rejected.48 codec and40 focused native tests pass. Bun/Node each pass20 generic
exact/import/offline transfers; each also passes eight standalone C++ uTP-only
4MiB direct/generic transfer/offline cases. This addon predates the last v1 budget
fix; final coverage must come from the new frozen958-source run.

A short-global v1 prefix regression exposes deadline loss on timeout refresh.
The initial and incomplete fixes remain failed8/9 runs; preserving per-attempt
bounds through refresh passes9/9. Required working format/build pass after the
helper extraction. The958-source freeze retains source/binary/hash readback and
runs format/build/native/audit, the expanded auto SDK target and complete SDK
graph under guards. Full results are pending. No new package, family-switching,
Tofu production integration or benchmark success is claimed.


Frozen958 native qualification passes23/23 with2332 passes/one skip; audit also
passes. Engine static size35633984 bytes and all reported sizes/capacities are
unchanged from956. Expanded SDK auto target is progressing through
Node after Bun; complete SDK remains pending. Runtime sources remain identical
to the frozen manifest; documentation overlays are tracked separately.


The expanded SDK auto target passes17/17 on frozen958, with the final v1 budget
adjustment included. Bun/Node each pass20 generic exact/import/offline transfers,
eight stalled-TCP direct cases and eight independent C++ direct/generic exact/
offline cases. Native-target source/binary archives verify readback SHA256;
final addon933a86712ebbca04ac9296347b8e7944ec85e44ee2510b8e8f1b62b0ca2d269b.
See verification/generic-transport-fallback/native-target-result.json. The full
SDK graph has started under its2400s guard; no full SDK success or new package is
claimed yet. Family switching, capacity/API gaps, hybrid dual-swarm, production
Tofu/browser/WebRTC and final benchmarks remain open.


The frozen958 complete SDK graph finishes113/113 in1466.829s. Its guard exits0,
all958 source hashes remain unchanged and final source/artifact archives verify
readback. This qualifies generic auto on that checkpoint, not the later960
family-budget correction. A new local generic-auto package is undergoing default
package-name consumption checks; the prior953 package is preserved.

The960 family correction has reproduced tracker and metadata-peer Timeout under
Bun against the pinned958 addon. New focused coverage passes39 native tests;
Bun/Node tracker, direct-peer and auto-peer exact-byte transfers pass separately.
Frozen960 format/build pass; native/audit/targeted SDK qualification is running.
Concurrent benchmark harness changes are copied unchanged and recorded separately.
No family-wide product/HTTPS/WSS/PEX/imported-data completion is claimed.


The958 generic-auto SDK package is qualified at /tmp/zt-generic-auto-sdk:75 files,
8/8 default package-name Bun/Node consumer groups, with unchanged recorded hashes.
Addon933a86712ebbca04ac9296347b8e7944ec85e44ee2510b8e8f1b62b0ca2d269b;
package archive5bdcc9a167bf82753e784c6706d33c0569bbc984863ac5b475f05f328f19ce27.
It excludes960 family work. Earlier packages are intact and Tofu was not modified.

The combined960 family checkpoint now passes native23/23 (2339 passes/one skip),
audit, SDK auto17/17 and SDK family17/17. The latter covers36 exact-byte transfers:
Bun/Node, both family directions, v1/v2/hybrid, tracker discovery/direct metadata
peers and auto transport. Native/SDK negatives and artifacts remain archived.
All960 input hashes and artifact archives verify readback. Full960 SDK has now
started under its own2400s guard; no complete SDK or package is yet qualified
for960. Concurrent benchmark harness inputs remain separated in concurrent-inputs.json.


A separate960 diagnostic now reproduces the imported-v2 data-family gap as
Timeout: phase transferring, complete metadata available,72770 total bytes,
zero received/written/verified and two peer errors. The2500ms global limit is
consumed by the silent first-family candidate before a healthy alternate. The
confirmed scripts/addon hashes and all preparation/misconfigured runs are retained
in verification/family-data-fallback; the earlier exit0 did not actually insert
the import field and is explicitly not imported-data evidence. No data runtime
fix is included in960; this is the next concrete native work item.


Frozen960 full SDK completes119/119 in1551.610s. Its source hashes and the archived
artifacts remain unchanged and verified; see family-fallback/full-sdk-result.json.
This does not cover the later data-path correction now being tested.

The imported-v2 data Timeout is corrected in the working core: known eligible
candidates reserve initial time without changing the uTP global lifetime; initial
inactivity stays bounded across handshake/control traffic and releases after a
requested block or local quota wait. Invalid/duplicate blocks do not release it.
Bun/Node imports pass both family directions; post-handshake stalls recover and
Node auto prefix cases retain32768 verified bytes, with only40002 supplied by the
healthy server. A limited-rate uTP transfer exceeds the initial5000ms budget and
still finishes exact. These are focused results; full new-source qualification
and the expanded regression matrix remain pending.


Frozen962 qualifies the imported-v2 data-family correction: format/build,
native23/23 (2346 passes/one skip), audit, SDK auto17/17 and expanded family33/33
with92 exact-byte transfers across Bun/Node. Slow healthy TCP/uTP exceeds the
initial5000ms candidate budget; prefix cases retain32768 bytes and fetch only
40002 from the replacement. Engine static size35633984 bytes remains unchanged.
All962 source hashes and archive readbacks verify. Full SDK is now running
separately; no complete graph or new package is claimed yet. Four independent
Bun cases pass against standalone libtorrent C++ (uTP-only, incoming uTP and72770
uploaded bytes), with Node still pending. This is interop, not a benchmark.

The independent C++ imported-data family interop also passes four Node cases,
eight total across Bun/Node; cpp-data-result.json records reports and hashes.


A separate962 red now reproduces late candidate injection and PEX data wait
Timeout: a valid first peer has already requested data before the healthy contact
arrives. The working correction polls the live inbox and reserves initial data
budget for newly eligible PEX contacts. Native focused52 pass; Bun live4, Node
PEX4 and independent Bun C++ live4 complete exact data. Repeated updates cannot
extend the initial ceiling and inbox failure does not consume its revision.
Global new-source validation remains pending; the older962 full SDK remains a
distinct running qualification. See native-dynamic-family-fallback.md.


The962 full SDK graph observes two required-step failures, Bun and Node
magnet_drip Timeout; it is not fully qualified. The new absolute first-block
ceiling incorrectly reused the100ms byte-idle interval, bypassing the existing
3000ms useful-block floor. The working refinement preserves byte-idle100ms and
uses the useful-progress floor for initial candidate sharing. Native focused53
pass; v2 engine SDK is being rechecked. Initial963 archives remain intact and
its queued validation was stopped before starting; a new source will be frozen.


A focused post-prefix red exposes the remaining late replacement stall after
32768 bytes are verified/written. The working correction adds a renewable
inactivity/useful-work budget for newly queued alternatives and caps existing
request deadlines without reinstating an absolute transfer lifetime.64 focused
native tests pass, including oldest requests, quota waiting and byte-idle/null
policies. Node PEX prefix4 and independent Bun C++ late-prefix4 pass; healthy
source upload is exactly40002 bytes. Earlier963 archives are preserved and queued
global runs stopped before validation; a combined source will be qualified once.


The962 full SDK finishes102/135 successful steps with2 failures and downstream
steps not all executed. Source and artifact hashes remain unchanged; the failed
full graph is retained. The combined final963 snapshot includes initial/late-PEX
and post-prefix inactivity, short-byte-idle compatibility and64 focused native
tests. Independent C++ late-prefix8 pass across Bun/Node, each uploading only
40002 replacement bytes. Complete native and SDK qualification starts after the
older graph and successful disk-margin recovery; an earlier preflight refusal
is retained. See verification/dynamic-prefix-fallback; no global pass is yet claimed.


Final combined963 required format/build and native23/23 pass:2354 tests passed,
one skipped. Audit equals962 on every reported field, including Engine35633984
bytes and64 balanced pool operations/peak24/zero in use. Immutable963 source
hashes remain unchanged. SDK auto/family/full continue sequentially; no final
SDK or package success is claimed. See dynamic-prefix-fallback/native-audit-result.json.


Combined963 SDK auto17/17 and expanded family53/53 pass,172 real cases. All
source hashes and archived artifact readbacks verify. Full SDK has begun; no
full graph success is yet claimed. A separate late contact during a blocked
handshake still fails; its native socket regression fails before and passes
after a working correction, within a58-test focused set. That later change
is not in the combined963 qualification.


The later handshake source freezes964 files;67 focused native tests,8 final
C++ auto-uTP cases,8 SDK TCP/auto cases, final Node v2 SDK and TS/style pass.
One temporary task from the warmed pool preserves bounded join and completed
socket drain; production pool tests remain balanced, peak24 and no denial.
Concurrent uTP README is preserved separately. Global964 remains unrun because
only about130MiB is free. The963 collector fails ENOSPC before its child final
status, after captured EOF/NoSpaceLeft failures; no complete step count or package
is claimed. The unchanged exact64 diagnostic passes separately. All source and
artifact hashes still match; a local8GiB destination/free-space request is pending.


Storage recovery verified at7.9GiB. The964 source hashes still match; robust
capture is wired and its9 tests rerun successfully with persisted terminal
status. Verifier inputs are archived/readback verified. Recovered format/build/
native/audit/SDK qualification is running serially on the unchanged964 snapshot;
all older EOF/ENOSPC failures remain separate. No new package/product/benchmark
success is claimed.


Recovered964 full native passes23/23 with2358 passed tests/one skip, plus
format/build and unchanged audit. Complete terminal capture succeeds. All964
source hashes remain pinned. SDK auto/family/full and conditional16-group local
package consumption are queued/running sequentially, with no new success claim
before their actual completion. Source/results/history remain preserved.


Recovered964 complete SDK161/161 and family59/59 pass, with unchanged pinned
sources and verified archive readbacks. Native2358 passed/one skipped and audit
remain qualified. The local package is undergoing default Bun/Node consumption
checks; its completion is not assumed. Production Tofu and final performance
remain open; old failures stay archived separately.


The964 local SDK package is qualified: /tmp/zt-live-handshake-sdk,75 files,
16/16 default package-name consumer groups across Bun/Node. All file hashes and
archive readback verify; archivec0d85bf68597e645c7d0857e93002e4588c57f7af575b3e65207fd8e5e5d0a34.
This does not establish Tofu production migration or close remaining engine and
browser/WebRTC/performance gates.

The following968 source extends v1 creation with tracker tiers, comment and
creator, sharing tracker serialization with export. Focused56 tests and the
independent libtorrent C++ metainfo/path/cross-file-hash check pass; format/build
also pass. Full native/audit/SDK qualification is running on the frozen copy.
Missing C++ include-path preparations and an initial incomplete artifact-packaging
attempt are retained separately. Verified interim archives cover the source,
verifiers, emitted focused/reference tools, generated torrents, CLI and resolved
reference libraries; addon/WASM outputs are not yet built. No global success,
SDK creation API, product migration or new performance qualification is claimed.
See native-creation-envelope.md. A separate isolated five-slot TCP/DHT experiment
passes but raises static Engine size to86900480 bytes and does not solve retained
paused workspaces; production capacity stays at two.

Frozen968 complete qualification now passes: native23/23 with2380 passed/one
skipped, audit unchanged and SDK161/161. All968 source hashes and seven final
artifact archive members were independently verified after terminal success.
The later file/directory creator and cancellable creation job have27 targeted
passes, including actual depth/directory/file exhaustion, source replacement,
borrowed-input copying, blocked-read cancellation and worker saturation. These
later files are not included in968; their native/SDK wiring and full qualification
remain open. No product or new performance completion is claimed.


The new976 frozen source implements native file/directory v1 creation and
Engine.create_torrent on Bun/Node, using one existing warmed task and owned
request/result buffers. Focused33 native tests and9 SDK codec/lifecycle tests
pass. The dedicated SDK gate passes15/15,239 unit tests and six exact C++
transfer cases, including private upload and empty files. Metadata preflight
now rejects insufficient capacity before source reads; the original failing
test is retained. The full Tofu4096-UTF16 comment budget is supported without
truncation; its initial byte-limit failure is retained. Frozen format/build,
focused native and dedicated SDK pass; full native/audit/SDK is running serially.
No production Tofu, increased torrent capacity or benchmark completion is
claimed. See native-creation-sdk.md and verification/creation-files.

Frozen976 native qualification passes23/23 with2399 executed passes and one
skip; format/build and I/O audit also pass. Final audited creation job is2895136
bytes, fixed input53248 and binding State39807232. Complete SDK remains live.
The archived conditional package pipeline requires all seven global stages,
source integrity and18 Bun/Node default package-name consumer groups including
creation/C++ interoperability. It has not yet qualified a package. Capacity,
production Tofu and final performance remain open.

Final targeted creation fixtures now have a verified readback archive:356 regular
files across four separately labelled working/frozen Bun/Node runs,2835742 bytes;
four symlinks are recorded as text. Each outcome confirms independent C++
interop, exact bytes and lifecycle assertions. SHA25679f5647ca13d8b720a4a21ba3d4074ed5a334b28a39bdb02c1b48ebc821f635c.
No full SDK/package result or capacity improvement is inferred from that archive.

A separate978 source candidate adds native startup admission1..5 (default2), ABI41,
public SDK forwarding/declarations and a real five-seed Bun/Node/C++ gate.
Focused native11/11 and codec/lifecycle21/21 pass, plus SDK496/72 type checks.
The candidate statically reserves five slots without adding workers or runtime
admission allocations; its memory increase must be audited. Source/verifier
archives readback verify. Required build/native/audit/SDK qualification is queued
behind the still-live976 creation/package pipeline. Paused torrents still retain
a full workspace; durable catalogue capacity and production Tofu remain open.
See native-configured-capacity.md. No combined or real SDK capacity success yet.

The actual Tofu rename contract is now pinned read-only in
verification/file-remap-contract (four source files, archive readback verified).
The product journals physical moves and persists original-to-local filePaths,
then re-adds running torrents; admission remapping is the Zig implementation gap.
Its Unicode collision policy, ignored-file materialization and read-only paths
must remain intact. See native-file-remap-plan.md. No remapping implementation
or product rename pass is claimed. Current976 SDK remains live;978 waits for the
creation/package pipeline. No new heavy build was started concurrently.

The shared storage core now accepts owned fixed-capacity file mappings, with
single/multifile/v2 effective paths, ignored-file materialization and dynamic
reopen. Its45 focused passes include existing storage tests/import roots;
new cases check exact mapped bytes, original offsets, caller reuse, collisions,
sidecar aliases, symlinks and exhaustion. Engine/native ABI/SDK forwarding is
not yet connected. No product rename, mapped transfer interop, full global
qualification, new fuzz campaign or memory reduction is claimed. See
native-file-remap-storage.md. Frozen978 remains a separate older source.

Frozen976 creation is fully qualified: native2399 passes/one skip, SDK163/163,
format/build/audit. Independent source/artifact/archive readbacks verify. The
77-file /tmp/zt-creation-sdk package passes18/18 default Bun/Node consumer groups;
archivea7886ad9e08f40cc77c591add813cd78005d140686354eef71a60ec4e3062245.
Final full-SDK/package creation fixture archivecb2151989b84e2548ecca2ca946e4d2c09c6a4d1bb8671a3f8ada66e4181b211
also verifies. This package excludes later capacity/remapping. Frozen978's
actual SDK five-seed/C++ gate passes both runtimes; its full native/audit/SDK
remains live. Shared remapping has45 focused passes and a successful working
build; global checks are queued, capturing source only at their actual start.
No production Tofu or final benchmark success is claimed. Twelve inactive
compiler objects were transparently compressed with unchanged path/bytes/mode/
mtime and repeated activity checks, recovering1690873856 allocated bytes;
source, fixture, SDK, CLI and measured benchmark binaries were not changed.

Frozen978 capacity is fully qualified: native2402 passes/one skip, SDK165/165,
format/build/audit, all978 source hashes and four artifact readbacks independently
verified. It excludes later mapping. The current admission API adds file_paths
through core/ABI42/SDK start/start_v2/start_seed and passes51 focused native tests,
245 SDK units and19/19 dedicated steps, with12 exact mapped TCP C++ directions,
ignored reserved reads, re-selection, metadata equality and offline zero writes.

Actual SDK execution exposed a native stack regression: copying the path arena
inside storage reselection produced a215200-byte frame on256KiB workers and
crashed Bun/Node. Archived source/binaries/OS report/disassembly preserve it.
A slot now owns the immutable map; storage borrows it. The frame is17040 bytes,
with no worker/stack increase. Shared-parent sidecars are named by infohash;
the old naming fails WouldBlock in the same regression. The old C++ flush helper
also fails on virtual padding; its exit1 remains failed, and a separate pad-aware
helper still fsyncs every real file. Fixture/API-shape failures remain separate.

Working audit: Engine87230976, binding91470336, storage Workspace2360 bytes,
bridge22211648 bytes/backend,24 workers,64 balanced acquisitions/releases and
zero denial/in-use. This is not a heap trace/RSS benchmark. The deferred full
qualification was held before capture until SDK tests settled and is being
released with the current source and pinned pad-aware reference. Canonical
SDK metadata still uses original component paths. General Inspector v2/hybrid,
product mapping/sidecar journals, mapped uTP, durable capacity, remaining API
surfaces and final performance are open. See native-file-remap-admission.md.

Frozen985 remapping now passes format/build, native2420 passes/one skip and
audit, plus the dedicated mapped SDK gate. Full SDK remains active and its
22-group default package consumer pipeline waits for that actual verdict.
No combined SDK/package success is claimed yet.

Native standalone Inspector v2/hybrid is now connected through the native
lease and both SDK bindings using the existing metadata record encoders.
It does not start Engine/storage and leaves WASM's v1 path unchanged. Working
native probe3/3, new codec2/2, TypeScript and final style checks pass; real
public/private v2/hybrid runtime checks were added to the existing SDK gates.
They have not yet run against the new addon. Source snapshot990, sources and
verifiers/reference archives have verified readbacks; full qualification is
queued behind the specific live985 full SDK/package processes. See
native-inspector-v2.md. No production Tofu or benchmark completion is claimed.
Seventeen inactive derived compiler objects were compressed without changing
path, bytes, mode or mtime, recovering1520709632 allocated bytes. No source,
SDK/CLI, fixtures, reference or measured benchmark binaries were changed.

The CLI create command now shares the SDK filesystem creator, accepts directories
and rejects source symlinks. The same before tests fail2/2 on the original CLI
(directory, followed symlink and leaked startup workspace); the corrected shared
path passes2/2 with allocator leak checks. Tracker catalogue assertion and style
failures remain distinct. CLI argument defaults, exclusive output and shared
piece/file limits are documented in native-cli-creation.md. New real CLI/SDK
byte equality cases are connected to test-creation-sdk for Bun/Node, but their
new-binary runtime verdict is still pending.

The queued inspector-only qualification was intentionally superseded before any
step started, preserving its SIGTERM status and archives. The combined inspector
and CLI snapshot /tmp/zt-native-cli-creation-snapshot has990 source files with
verified archive readback; count990 does not identify a checkpoint. Its new
pinned qualifier waits for the still-live985 full SDK/package processes. No
combined build/global/SDK/package or product/benchmark success is claimed.
Eight additional inactive cache test executables were compressed byte-for-byte,
recovering798453760 allocated bytes; sources, fixtures, SDK, CLI, reference and
measured benchmark executables were unchanged. An orphaned Node debuggee from
this thread's original mapping crash investigation was identified by its pinned
old addon and debugger log, then terminated; original failure evidence remains.

Frozen985 file remapping is fully qualified: format/build, native2420 passes/
one skip, audit and SDK167/167. Its78-file /tmp/zt-file-paths-sdk package passes
22/22 default Bun/Node consumer groups; archive8210ff585f8f5be84d6f7ffb46ca5f6edde52ed25bdae6e5d6ea0e604f2fcd20.
An independent pass rechecks all985 sources, four artifact hashes and both
source/artifact archives, all terminal gate statuses and all package files/
archive. Six final mapped-fixture roots/264 regular files are separately
archived and readback verified. This source excludes later Inspector/CLI and
outgoing seed changes; no product Tofu completion follows from it.

The combined inspector/CLI frozen source passes format/build, both probes,
real SDK creation/CLI byte equality and C++ transfer under Bun/Node, and full
native2423 passes/one skip. It then stops before audit on its explicit disk
margin guard. The original failure is retained. Only audit and full SDK resume
after source/verifier hash checks and transparent derived-cache compression.
Audit now passes; the same pinned full SDK is live. Its recovery uses the same
2GiB per-stage guard on the already built source, without repeating successful
stages. No combined full SDK or new package success yet.

A later native outgoing seed prototype connects the existing manual peer inbox
to the two bounded seed peer workspaces and TCP/uTP dialers. One intermediate
17-test pass includes32 native outgoing/incoming exact upload/stop cases, but
the next90s run hangs again during that repetition; earlier180s failure and
sampled cancellation stacks remain archived. The explicit checkCancel is not
sufficient proof of a fix. Current outgoing source is unqualified. An incoming-
only C++ reference compiles after an initially missing copied header; no outgoing
SDK/C++ runtime interop yet. See native-outgoing-seeding.md. No full current-
worktree build/native/SDK or benchmark success is claimed. Cache compression
recovered1054588928 +798683136 allocated bytes with unchanged logical contents;
source, fixture, SDK/CLI/reference and measured benchmark binaries were unchanged.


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


The996-file live super-seed routing full SDK is now terminal PASS171/171.
Native2460/one skip, audit and all36 C++ live-mode cases are separately verified
on those same inputs. routing-terminal-integrity.json independently rechecks all
source/archive/runtime/reference hashes and the terminal-log archive supplement.
The older withdrawal SDK168/171 paced uTP failure remains failed. No new package,
product or performance qualification follows.

The997-file LSD packet snapshot passes format/focused/build but FAILS full native:
2466 passes/one skip/one failure. The outgoing seed regression observed uploaded
bytes3 instead of6 immediately after the receiver got its second block; the
production path records the successful send afterward. The test now waits at most
one second for exact6, consistent with the existing persistent-peer counter test.
This changes only test synchronization, not runtime accounting. Its original
terminal failure and frozen sources remain retained.
The new multicast socket passes real IPv4 loopback delivery to two shared-port
members, input/MTU rejection, incoming datagram truncation rejection and IPv6
group membership. These are transport tests, not a complete Engine/SDK discovery
service. An expanded998-file snapshot runs separate complete checks.


The frozen998 LSD transport source now also passes real IPv6 loopback multicast
delivery and bidirectional packet exchange with an independent libtorrent2.1.2
session: native decodes its actual announcement; C++ emits lsd_peer_alert for
the native-announced address. Both processes terminate0 with inputs pinned.
These are packet-level checks, not an Engine/SDK service or full LSD transfer.
The998 first native attempt terminates FAILED NoSpaceLeft during native ABI
compilation. Inactive derived-cache objects/tests were compressed with identical
bytes, reclaiming about2.1GiB. A distinct same-source native/audit retry is active.
The preparation for a live-super-seed default package targets40 Bun/Node consumer
groups; that package has not yet been executed or qualified.


LSD socket qualification is terminal PASS after space recovery: native23/23,
2472 tests/one skip and I/O audit, with unchanged998 source files. The106-member
transport archive has independent readback verification; the earlier NoSpaceLeft
and997 counter-test failure remain separate failures. Public-name default package
consumption for the996 live-super-seed source has started (target40 groups), not
yet qualified. No complete Engine/SDK LSD, Tofu or performance claim is made.


The live-super-seed local package is terminal PASS40/40 consumer groups on both
runtimes using @zigtorrent/sdk with no native_path. Its80 files, archived members,
40 terminal capture statuses and996 source files are independently rechecked.
The later final-layout transport source also passes fmt/build/native2472/one skip
and audit, with separate archive/readback evidence. Neither includes the new LSD
policy's future Engine/SDK service. The policy has11 targeted tests plus7 codec
tests; a new receive-only download regression is being checked before integration.
The package remains a distinct routing checkpoint, excluding later LSD work and
without a Tofu production/performance/final-stress claim.


Twelve bounded LSD policy tests now pass through the root (19 with import
sentinels). A receive-only download regression fails before separating contact
admission from nonzero-port announcements and passes after; its original source
and failing executable remain. Registry bounds/privacy/subnets/scheduling are
new policy evidence, not an active Engine/SDK LSD service. The upcoming999-source
graph is distinct from the qualified998 transport source and996 package.


The999-file LSD policy source passes format/build,31 focused Debug tests and19
ReleaseSafe tests, plus actual C++ packet contact/privacy/announcement checks.
Its first full native graph fails compilation with NoSpaceLeft (19/23 steps,
457 executed passes/one skip); the original complete failure remains. Further
verified inactive cache/functional-CLI compression restores space for a distinct
same-source full native/audit retry. The policy remains disconnected from an
automatic Engine/SDK service and no full LSD payload transfer is yet claimed.


The999 LSD policy native/audit retry is terminal PASS23/23,2484 tests/one skip,
with unchanged sources and independent160-member archive readback. All earlier
NoSpaceLeft/compile/receive-only failures remain. Separately the996-source80-file
default package passes renewed128 zero-hold pause/resume cycles on16 exact64MiB
C++-seeded transfers (Bun/Node), with all workspaces, outputs and source stderr
retained and archived. Inputs/package hashes remain unchanged; no duplicate-peer
message or SDK EndOfStream is observed in this sample. It is not a proof that all
intermittent races are eliminated, nor a new performance comparison or product
Tofu qualification. Next implementation gate is actual LSD Engine/SDK orchestration.


## 2026-11-08: Engine webseed and Fast handshake qualification

The restored integrated checkpoint adds Engine HTTP-only webseed admission and
scheduler plumbing. The dedicated Engine tests pass13/13 (three behavior tests,
ten import sentinels): five imported/direct v1/v2/hybrid transfers read exact
bytes, export/remove/reimport with the HTTP listener closed, and report zero
written bytes on offline rehash. This does not expose a public SDK webseed API.
Sources, executable and logs are archived with verified readback in
verification/integrated-network-20261107/engine-e2e-20261108-artifacts.json.

The first full native gate failed two independent libtorrent uTP download tests.
Both failures reproduced in isolated groups. Disabling Fast in a diagnostic copy
passed v2; permitting an early extension handshake with Fast still enabled also
passed. The production correction exempts only negotiated BEP10 handshake id0
from the initial availability ordering check. It does not consume that initial
availability position; ordinary extensions and interest messages remain rejected
before availability, and duplicate availability remains an error. BEP6 requires
initial availability immediately after handshake, while BEP10 also requests its
handshake immediately; the receive-side exception interoperates with libtorrent.
Outbound initial availability remains first. No Fast capability was disabled.

The regression fails before correction and26 targeted tests pass after it.
The corrected frozen checkpoint passes format, build,23/23 native build steps
(2631 tests pass, one skipped), audit I/O, and independent v2/IPv6 uTP groups.
Its immutable manifest is fast-handshake-fix-manifest.json; source and log evidence
and the native executable are archived separately with readback under
verification/integrated-network-20261107/fast-handshake-global-artifacts.json.
Thirty-one pure SDK codec tests also pass. Full SDK qualification is running
separately; no SDK, Tofu, RTC, proxy, public webseed API, hybrid dual-swarm or
performance completion follows from these native results. Historical failures
remain archived and are not rewritten as passes.


The subsequent full SDK graph is terminal exit1:175/177 steps succeeded and one
fixture was deliberately terminated after an unresolved first-case Node
rediscovery wait. Capture logs are complete; sources and C++ reference hashes
remain unchanged. This is not a natural timeout or a qualified SDK. The exact
27-byte output matched its source while the process retained two TCP listeners
and one UDP socket; a native sample showed Bridge.run waiting on Io.Event.
That observation does not establish which API or fixture operation was suspended.

A separate instrumented replay of the same addon completed30 rediscovery cases
in86 seconds, without changed fixture deadlines. Its first attempt failed only
because the tracing Proxy wrapped a frozen API directly; the corrected diagnostic
uses an empty Proxy target and preserves the first failure. The replay can alter
scheduling and does not prove the original intermittent wait fixed. Sources,
logs and hashes are archived with readback in rediscovery-call-trace-evidence.json;
the original graph and addon are retained in fast-handshake-sdk-terminal-artifacts.json
under verification/integrated-network-20261107. SDK/package qualification remains open.


## 2026-11-09: Native SDK Webseed admission and real package consumption

Native ABI operation51 adds a bounded Webseed envelope around imported/direct
starts, optionally around one file-remapping envelope. Decoding is iterative;
recursive envelopes and unsupported inner commands are refused. Up to32 explicit
URL/numeric-address pairs are borrowed for command decoding, then the Engine
copies URL bytes into its startup catalogue. The maximum command buffer grows
to1551665 bytes; public SDK option types and actor limits match that bound.
No automatic DNS or peer-metadata URL admission was added.

The final frozen source passes format, build,23/23 native steps (2633 tests pass,
one skipped) and audit I/O. Audit reports Engine90175808 bytes, binding State
94416704 bytes, each bridge22771072 bytes and64 balanced pool acquisitions/releases
after startup with no denials. These are measured structural/pool checks, not a
whole-process RSS or universal allocation trace. Low-reserve admission refusals
and all compiler/test artifacts remain separately recorded.

Real Bun/Node tests exercise ten cases per runtime: imported v1/v2/hybrid and
direct v2/hybrid, each plain and mapped, exact reads plus export/remove/offline
reimport with the HTTP listener closed and zero reported writes. The first two
fixture revisions failed on incorrect assumptions about single-file output paths;
they are retained, and no runtime path contract was weakened. The shortened final
fixture also passes through the local83-file package by @zigtorrent/sdk with the
default factory and no injected native_path. Package hashes remain unchanged.
The complete package/consumer/metadata/log archive has verified readback at
verification/integrated-network-20261107/webseed-sdk-package-evidence.json.

A separate Python TLS/range fixture passes23 cases with an explicit trust root.
Its original hostname-rejection worker failure is retained; a separate corrected
oracle tolerates a TLS handshake reset only for the expected hostname rejection
and requires zero HTTP requests. This does not qualify public default TLS trust
for Webseeds. Full SDK qualification, the original intermittent Node rediscovery
wait, automatic outer-metainfo source admission, proxy routes, Tofu production,
RTC/browser parity, dual-swarm and final native/C++ performance remain open.


## 2026-11-09: Reproduced Node command wait and slot-phase wake correction

A package-name command stress test reproduced BridgeDeadline:133:2 under Node
with the original bridge: a two-command wave exceeded its six-second observer.
The same finalized fixture passed33331 responses under Bun. Its queue widths1/2/7
stay within the public reserved-close capacity; every returned handle and cleanup
result is checked. It is now reachable through test-command-bridge-sdk and test-sdk.

The Node bridge now waits directly on its current slot's atomic phase and wakes
that same address after publishing ready. Phase is u32 as required by Io.futexWait;
the separate resettable Io.Event is removed. Slot buffers, ordering, cancellation
and startup ownership remain bounded; no timer workaround or relaxed observer was
introduced. A new addon was built in an immutable source candidate.

The identical stress source then passed20 fresh Node processes:200000 command
waves,666620 responses. Bun passed33331 responses, and the unchanged Node network
rediscovery fixture passed30 cases. Sources, package and addon hashes stayed
unchanged; the original red outcome is archived alongside the fixed results at
verification/integrated-network-20261107/node-phase-wait-fixed-evidence.json.
These are targeted regression checks, not proof that all intermittent races are
eliminated. Full native/build/audit/full SDK gates still need qualification for
this newest delta; the preceding2633-pass native checkpoint predates this change.

Follow-up 2026-11-09: the immutable Node phase-wait candidate now passes format,
build, audit I/O and the complete native graph:23/23 steps,2633 tests passed and
one skipped. Capture completed normally in329.95 seconds; source and independent
C++ reference hashes remained unchanged. Terminal logs and retained test/audit/CLI
images have archive readback at integrated-network-20261107/node-phase-wait-native-terminal.json.
Inactive Core binaries were transparently compressed without changing bytes,
mode or modification time; only journaled regenerable Core objects were removed.

The complete SDK graph is running on that same candidate, with standalone C++
uTP/IPv6, creation, file-path, seed-listener and LSD references. It has no verdict
yet. A separate NAT-PMP stop-withdrawal regression was added to the working tree
but has only passed format checking; it is excluded from the immutable SDK/native
candidate. No NAT-PMP behavior fix or qualification is claimed for that new test.

Subsequent source-only work adds the stop-withdrawal fix and native Engine
NAT-PMP start/snapshot/stop ownership, including close cleanup before runtime
teardown. Three new tests cover gateway observation during deletion, closed
Engine guards and real local-gateway cleanup during Engine close. Only focused
format checks have run for this overlay; compilation, test execution, SDK/ABI
exposure and downstream address publication remain pending. The overlay archive
and source hashes are at verification/natpmp-engine-source/source-only.json;
native-natpmp-engine.md records the boundary. It is still excluded from the
immutable Node phase-wait qualification candidate.

The Node phase-wait candidate's complete SDK graph subsequently finished
181/181 steps successfully in2040.90 seconds, including268 SDK unit tests,
both33331-response command stress runs and60 rediscovery cases across Bun/Node.
No source/reference changes, capture errors, signal or timeout were detected.
The terminal source/binary/library/log archive has verified readback at
integrated-network-20261107/node-phase-wait-sdk-terminal.json; its archive SHA256
is b3c62070a9bf0acc62d49146e3b5858a23a08cb5ec31bb30c9fda3804fe5c531.
node-phase-wait-qualification-complete.json closes this checkpoint's gates.
The83-file fixed package matches the qualified SDK in82 files; its README is
a later documentation revision, retained as an explicit difference. This does
not qualify current NAT-PMP overlays, every possible race, Tofu, RTC or performance.

The separate NAT-PMP test now reproduces its defect before the fix: the gateway
observes still-published address data during both deletion requests (expected0,
found2). The corrected candidate passes21 focused tests,11 behaviors and10 import
sentinels, with unchanged sources. Both red and green logs/executables and the
complete green source closure are retained with archive readback in
verification/natpmp-engine-source/focused-evidence.json. Native global tests for
that candidate are currently running; no global NAT-PMP verdict is claimed yet.

Follow-up: the native Engine NAT-PMP candidate finishes23/23 steps with2636 tests
passed and one skipped. Frozen format/default build/audit also pass; source and
C++ reference hashes remain unchanged. Evidence is retained under
verification/natpmp-engine-source/native-gates-evidence.json. This checkpoint
contains Engine ownership and stop-withdrawal only, before the later ABI/SDK work.

## 2026-11-09: Targeted native NAT-PMP ABI and SDK control

Operations52/53/54 connect Engine NAT-PMP start/snapshot/stop to native Bun/Node.
The bounded request and snapshot codecs preserve IPv4 endpoint ownership,
protocol-specific ports, bigint boot-clock expiry and counters, and separate
worker/gateway/cleanup diagnostics. Existing error numbers remain unchanged;
new codes are appended after407. Public native SDK types/exports and the complete
SDK graph include the new scenarios via test-natpmp-sdk. No capability flag,
automatic gateway discovery or downstream DHT/tracker publication was added.

Three native ABI codec tests pass. Five pure SDK tests pass with199 assertions;
source522-file/public type checks, generated-code check, focused lint and working
tree format checks pass. A frozen addon builds successfully. Real independent
local UDP fixtures pass under Bun and Node: normal mapping/stop/restart/close and
gateway refusal/cleanup-code preservation, four runtime scenarios total.

The first Bun fixture failed because its oracle required creation's suggested
external port to be zero. Existing service/wire code selects the internal port
for creation and zero for deletion. A corrected fixture is frozen separately;
the native addon remains byte-identical across the failure and successful reruns.
All outcomes are retained in verification/natpmp-sdk-20261109. Source, addon,
generated JS and logs have archive readback at targeted-evidence.json. This newer
ABI/SDK checkpoint does not yet have default-build/full-native/audit/full-SDK or
installed-package qualification; the earlier broad passes remain separately scoped.

The original64MiB pause/resume stress is prepared for the181-step-qualified Node
phase-wait package: the exact historical harness and exact archived C++ reference
are retained with hashes, eight transfers/eight zero-hold cycles per runtime.
verification/current-reconnect-20261109/prepared-inputs.json is PREPARED_NOT_RUN;
run-stress.py requires an explicit lane grant and4GiB free per runtime. It is
functional stress, not a throughput/CPU comparison. The RTC reader attempt also
remains NOT_STARTED_LOW_RESERVE; its wrapper preparation exit0 is not a test pass.
Maintenance recovered inactive regenerable caches, but the volume still remains
below4GiB. Tofu production, final current-artifact reconnect stress, RTC/browser,
full remaining protocol integration and native/C++ performance remain open.

Follow-up on the same frozen NAT-PMP ABI/SDK v3 closure: default build4/4 and
I/O audit3/3 now pass with complete natural terminal captures and unchanged
sources. Executables/logs have archive readback at natpmp-sdk-20261109/
default-build-evidence.json and audit-evidence.json. The audit records Engine
90176256 bytes and binding storage94417152 bytes;64 post-startup pool acquisitions
and64 releases end at zero use with zero denials. This bounded structural/pool
check does not establish allocation freedom across every runtime path. Complete
native/SDK/package qualification and the original128-cycle current-package
stress remain open; reserve is below the4GiB admission threshold.

The same v3 closure also passes the native NAT-PMP foreign-session dispatch test
(11/11: one named behavior plus10 import sentinels), naturally terminal in13.16s
with unchanged sources. Commands52/53/54 from another session cannot inspect or
mutate the service; valid stopped controls and post-close rejection are checked.
Evidence: natpmp-sdk-20261109/dispatch-evidence.json. This is targeted validation;
the newest complete native/SDK graph and installed package are still unqualified.

## 2026-11-09: NAT-PMP SDK renewal and expiration

The independent UDP oracle now grants two-second leases, verifies assigned-port
renewal for both protocols and checks SDK withdrawal after renewals receive no
reply. Stop cancels pending retries and cleans up both owned mappings. Together
with the original lifecycle/refusal cases, all six Bun/Node runtime scenarios
pass naturally on the unchanged c5336b41 addon; source1053 and generated JS
inputs remain unchanged. Typecheck522 and focused lint pass. Evidence and
readback-verified composite archive: verification/natpmp-sdk-renewal-20261109.
No native rebuild, complete graph, installed package, actual router, RTC, Tofu
or performance qualification follows. Complete graph/stress admission still
requires4GiB, and no worker lane has been granted.

## 2026-11-09: Bounded IP filter source foundation for Tofu

Read-only Tofu inspection confirms initial blocked ranges in main/auxiliary DHT
native sessions and live banPeer changes in both transport and native session.
Core adds net/ip_filter.zig and root test reachability: up to25000 inclusive
u128 ranges, caller storage, iterative heapsort/merge and binary queries. IPv4
uses mapped IPv6 keys; all-family prefix/alias semantics are explicit in
native-ip-filter.md. The independent Node oracle confirms only its own behavior,
not Zig correctness or libtorrent equivalence. Four Zig tests are written,
including capacity, alias/mutation, boundaries and linear-reference comparisons.

Source remains UNCOMPILED and native tests NONRUN: test admission observed
1678909440 bytes, below2GiB. No compiler launched. Global fmt passes; default
build/full native/SDK are unrun for this new source. Source-only archive readback
is at verification/ip-filter-source-20261109/source-evidence.json. No Engine
policy, SDK ban API, active network denial or capability is delivered yet. The
required next work remains synchronized configuration, incoming/outgoing/live
checks across protocols, independent interop and actual Tofu owner consumption.

## 2026-11-09: IP filter controller and Engine-owned storage, source only

The controller owns two25000-range arrays. Serialized writers validate/sort
staging before publishing a whole table under the reader mutex. Invalid input,
capacity and revision exhaustion preserve active policy; duplicate mapped-alias
bans are idempotent. Denied checks are counted separately from actual socket
closures. Engine embeds this controller and resets it on initialization, adding
1600000 bytes of range payload plus fields; compiled memory/audit gates remain
open. No Engine/SDK ban/config method or network admission hook is exposed yet.

Four additional controller tests are written, including replacement failure,
capacity, alias/idempotence and100 replacements with1000 concurrent reads;
eight named table/controller tests are root-reachable. They remain UNCOMPILED
and NONRUN. Global format passes. Source/evidence readback is retained at
verification/ip-filter-controller-source-20261109/source-evidence.json. Admission
observed859947008 bytes, below2GiB, so no compiler/test started. Source work is
not a verified policy implementation or current Engine memory qualification.

## 2026-11-09: TCP filter registration and shutdown source

The source controller adds64 fixed borrowed TCP registrations with explicit
remote addresses and nonreused generation tokens. A publication marks denied
leases, attempts shutdown(both) without cancellation during the bounded pass,
and retains pending/cumulative failure diagnostics. Covered bans retry failed
shutdown without a new revision; clearing a rule cannot revive a denied lease.
Release must happen before stream owner close; stale tokens do not affect reuse.
Explicit remote identity avoids the local getsockname address returned by
connect_posix. No session factory or Channel has been wired to this registry.

Three more mocked-Io tests are written (remote identity/sticky denial/reuse,
failure/retry, capacity/duplicate/stale), bringing table/controller total to11.
All are UNCOMPILED/NONRUN. Global format passes. Small source archive readback:
verification/ip-filter-tcp-source-20261109/source-evidence.json. Failed format
write and shell here-document ENOSPC are retained as preparation failures;
original source stayed intact, then five line wraps were recovered atomically
with exact hashes. No compiler, fixture, cleanup, signal or protected Git change
was made. Reserve fluctuated below1GiB; future gates need fresh admission.
Engine/SDK policy, actual live network denial, uTP and all-path routing, full
native/SDK/audit and Tofu remain open; this is not a banPeer implementation.

## 2026-11-09: Controller and real TCP tests pass; broad SDK active

Two isolated compile defects were corrected without changing the failed inputs.
Controller11/11 passes on two frozen files; a separate replay preserves its binary
with archive readback, explicitly retaining the earlier binary-retention gap.
Channel lease checks and release-before-close ownership now pass two real TCP
behaviors (12/12 with10 sentinels): exact pre-ban bytes, EOF and refusal after
ban, stale/copied leases and concurrent read termination before its deadline.
First channel compile failure remains distinct from corrected v2 PASS.

The1055-source snapshot /tmp/zt-ip-filter-channel-20261109-v2 now passes format,
build, native23/23 (2658 pass/1 skip) and audit, source/six reference hashes stable.
Measured structural budgets: Engine91781952B, State96022848B; pool64/64,
zero in use/denials. Full SDK is STILL RUNNING;273 unit tests pass but do not
close its network/package gate. No production Engine/SDK ban API or all-path
routing is delivered. Working source and excluded worker modules remain outside
this frozen qualification. Core retains the exclusive compiler/fixture lane.

The RTC owner completed the separately granted reader test naturally: one named
behavior and one sentinel PASS,628 source inputs unchanged. Proof result:
native-rtc-integration/owned-timeout-lane-20261109T145759Z/result.json.
This is not native RTC transfer/browser/global qualification. The lane was
returned before the Core runs. New C++/Zig IP-filter comparison probes are
SOURCE ONLY; library namespace equivalence remains unproven before activation.

## 2026-11-09: SDK terminal failure retained, tagged filter correction qualified

The1055-source global graph finishes SDK FAILED naturally (181/183 steps
successful, one failed),2037.26s. First Node v1/TCP/standalone/IPv4 outgoing
transfer gets V2SdkDeadline; source/reference inputs stay unchanged. Whole
source/binary/log/failed-fixture archive readback is at ip-filter-channel-20261109/
global-evidence.json. No package gate passes. The SAME addon/consumer then
completes24 exact cases under each runtime with the existing ready-state C++
oracle;48 targeted passes do not erase the original failure or prove its cause.

A primary C++ comparison exposes four of16 disagreements in the untagged IP
model. The family-tagged correction passes12 named tests and matches16/16
explicit C++ decisions. Arrays now reserve2400000 payload bytes; no unbounded
allocation is added. Original red comparison and parser ParseFailed test
preparation stay retained. Artifact readback: ip-filter-family-20261109/evidence.json.
Raw filter agreement does not prove live all-path policy or full equivalence.

A distinct1057-source frozen v3 candidate now runs complete gates with ready
reference f44beb73; family-global-* captures remain pending. Mutable worker
deltas remain excluded. No Engine/SDK filter API, package, final stress128,
production Tofu or performance completion is claimed.

## 2026-11-09: RTC diagnostic target prepared separately

Core adds explicit `zig build rtc-peer-probe`, using existing target/optimize and
src/rtc_peer_probe.zig. It has no default/test/install dependency and enables no
capability. Shared-tree format check passes on335 Zig inputs unchanged, recorded
in ip-filter-channel-20261109/rtc-target-shared-format-result.json. The target
has NOT been compiled or network-tested; default build/native gates for this
shared build delta remain pending. The1057-source frozen Core graph excludes
this build change and mutable RTC owner sources; its native2658/1 and audit
passes therefore do not qualify the new RTC diagnostic target. SDK is active.

## 2026-11-09: current SDK family fallback failure retained

The1057-source v3 SDK graph has a failed Bun dynamic-PEX imported v2 reverse
case: Timeout at32768/72770 verified bytes; its remaining branches are active.
Cause is unproven. Eleven fixture files and the exact a7680a3c addon are pinned
at ip-filter-channel-20261109/family-sdk-observed-failure.json. No package or
stress result is promoted; diagnostic replay waits for the original graph's
terminal result, preserves deadlines and does not constitute a fix by itself.

## 2026-11-09: family SDK terminal failure archived

The1057-source family graph ends naturally SDK exit1 in1859.47s:149/183 steps
successful, one failed and33 blocked. All1057 sources and five unique reference
binaries remain unchanged. No signal/runner timeout/capture error. Full native
2658/1, format/build/audit passes stay scoped independently. Source, eight new
native executables, addon/WASM/CLI, references, logs and eleven failure-fixture
files have archive readback: family-global-evidence.json, SHA256
80f5b505c54aa208716b3c50e261605b1e5aa35b0651ebf2bb7e82537972c242. No installed package/stress/Tofu promotion.

Same-addon, unchanged-consumer Bun dynamic-PEX imported-family diagnosis has
started separately after graph terminal and archive readback. Up to five exact
replays, stop on first failure; unchanged2500ms native timeout, no compile or
parallel fixture. Replays cannot erase the original failure.

## 2026-11-09: candidate deadline correction, targeted qualification

Same-addon original family scenario replays20/20 exact cases without changes;
they do NOT resolve the original intermittent SDK failure. A separate native
reservation invariant fails before correction. Alternate transport retries now
retain the current peer's original ceiling, and cleanup propagates a newly
introduced candidate ceiling; initial useful-progress release is retained. A
second regression fails on the prior cleanup behavior before that correction.
Both reds remain separate frozen closures. Corrected focused run22/22 includes
12 named behaviors and10 sentinels, source hashes unchanged; SDK build also
passes. Original network case then passes4 Bun+4 Node transfers with the new
b42365b9 addon, unchanged2500ms deadline. No historical root cause or complete
SDK/package/stress qualification is claimed. Evidence: family-candidate-budget-20261109.

Core's RTC target build passes3/3 naturally7.20s on the recorded shared closure
unchanged, binary e032a89a (4190128B), rtc-core-probe-20261109/result.json. It is
not a transfer test. A single bounded independent512KiB RTC fixture lane is now
explicitly handed to the RTC owner; Core global compilation waits for terminal
return. Its current335+data closure includes worker sources; it is not the
1057-source budget candidate. No flags or production Tofu changes.

## 2026-11-09: independent RTC transfer and combined qualification

The RTC owner returns the ONE granted independent fixture PASS naturally in
25.04s: WebTorrent3.0.21/Chrome152 receives524288 exact bytes, SHA256
a238afae61941ad31e659ff9f36ebe206e82a9c56be2f8b5e2ed254a1d3ba436,
warnings empty; Node/native exit0, null signal, no forced cleanup. Native
verified/uploaded counters both524288. Core inspected result/browser-result/
native-process/reference.671 inputs unchanged, minimum free57954390016B.
Evidence native-rtc-integration/independent-20261109. Scope remains Node proxy
signaling and native SDP/ICE/DTLS/SCTP/Stream/browser_seed to independent v1
WebTorrent; no Engine/SDK, native full signaling, v2, Fast or capability flag.
The original mDNS failure stays preserved. Lane returned and resumed by Core.

Deadline red/green sources, three native executables, corrected addon and eight
network passes have focused archive readback SHA256
31a6989e6ff68ee93db4dbe8d01a3035d46501ea76ba3865d1eb060dcdbef5c2. This is not a complete SDK result or proof of
the historical intermittent failure's cause.

Core freezes a NEW1062-source combined candidate at
/tmp/zt-rtc-budget-integration-20261109: corrected budget baseline plus six RTC
owner handoff files and the explicit build target. Mutable uTP peer cancellation
and other worker deltas remain excluded. Full format/default build/RTC probe/
native/audit/SDK gates have started sequentially, logs under
rtc-budget-integration-20261109/global-*. No other compiler/fixture/benchmark
slot is granted. The emitted combined probe is byte-identical to the independently tested e032
binary (4190128B), recorded in rtc-probe-identity.json. This corrects the earlier
preparation assumption of a distinct link; no second independent run is claimed.
Engine/SDK RTC remains unqualified.

## 2026-11-09: combined1062 native terminal PASS, SDK active

Combined format/default build/explicit RTC target/native/audit now pass.
Native23/23 steps,2663 passes/1 skip,287.25s naturally; all1062 sources and five
unique references unchanged. Engine92581952B and State96822848B, unchanged by
the deadline correction/RTC source overlay. New native executables are pinned
at rtc-budget-integration-20261109/native-retention.json. The SDK graph is
ACTIVE, not yet qualified. The original149/183 failed graph, setup-path error,
20 unchanged-addon diagnostic passes and two deterministic native reds remain
separate retained evidence. Package/stress128/EngineRTC/Tofu/performance remain
open; no completion percentage or global capability is inferred.

## 2026-11-09: combined SDK/package and current reconnect stress terminal PASS

Combined1062 complete SDK passes183/183 steps naturally2048.20s, all source and
reference hashes unchanged, no runner timeout/signal/capture error. Full source,
binaries, references and logs have readback at rtc-budget-integration-20261109/
global-evidence.json, SHA256c9855536b1a642c0b7a6df3b7fe58e48d0642311e8b83a841c69a90cef6d722e.
The earlier1055 and1057 failed graphs remain archived separately; this is a new
corrected candidate, not a relabeling of failed outputs.

Installed local package /tmp/zt-native-filter-sdk-20261109 has84 files and addon
bb622a3fbfe6726c23cf2b0034d70566dba99659791e0e39208412c5b7880108. Public
types/default factory/trust/lifecycle, six NAT-PMP cases and66662 command bridge
responses pass under Bun/Node, package and consumer inputs unchanged. Seven
commands pass naturally. Package archive readback SHA256
8fb3005430c8f317b8f0b7dbde023d33ae0ef12c6f151bfa25bf0460ec4f20c1.

The exact original control harness now completes128 zero-hold pause/resume
cycles on this artifact,16 hash-exact64MiB outputs under Bun/Node, total1GiB
verified before original fixture cleanup. C++ source/bin5c0 and harness unchanged,
all inputs unchanged, both runtime processes exit0 naturally. Readback:
family-reconnect-20261109/evidence.json, SHA256
8cb36ad32401ba325d29727d5a201bdcd97477b438593e693f54111e0eb6ed3f.
These are functional checks, not a new native-vs-C++ benchmark or proof of all
interleavings. Successful source alerts are not fully retained by the original
4096-byte diagnostics harness; absence of every duplicate-peer-id alert is not
proven. No production Tofu or full native Engine/SDK RTC claim follows.

Main-worktree peer-filter TCP changes are SOURCE ONLY, uncompiled and excluded
from this qualified package. Current lane is handed explicitly to the RTC owner
for ONE filtered native-signaling contract command, no network/probe/rerun; Core
waits for its terminal return before further compilation. All other lanes closed.

## 2026-11-09: outbound TCP peer-filter native qualification

Source1063 candidate passes234 focused tests and fmt/default build/full native
23/23 (2668 pass/1 skip)/audit naturally. Source and five unique references
unchanged. Engine92582016B and State96822912B (+64B), pool64/64, zero use/denial.
Peer canonicalization, owned TCP registration/release and option forwarding
cover outbound v1/v2 metadata, layers and data/magnet/hybrid paths. Five new
behaviors include real mapped-identity denial. Engine/ABI/SDK filter API and
incoming/seeds/trackers/DHT/webseed/RTC/UDP quiescence remain open; no global
filter or newer SDK/package is qualified. Proofs tcp-peer-filter-integration-20261109.

RTC native-signaling four contracts PASS on650 conservative inputs unchanged,
zero sentinel/network/fixture, natural process3.875327s; proof
native-rtc-integration/native-signaling-lane-20261109T181921Z/result.json. It does
not qualify lazy network methods or new TCP paths. That lane returned before
Core's native run. Current explicit lane is now ONE uTP multiplexer/stream
filtered command for the uTP owner; Core compilation/fixtures pause until its
terminal return. All other compiler/fixture/benchmark lanes remain closed.

## 2026-11-09: TCP archive retained; incoming source slice pending

The1063-source native evidence archive is readback-verified,1116members,
SHA25682b3e29653682cd474317cacf7fd34fbffafb79f77df29172085de8e42c306d7.
It includes234focused/2668native passes and one native skip, source/CLI/test
binaries/logs/references; it does not include a new SDK qualification.

The owner's uTP filtered command exits1 during compilation: two tests still
used the old acquire_transmit signature. No behavior executes. Exact failing
sources/logs are retained under evidence/utp-peer-gate-20261109; the owner's
subsequent source correction has no rerun authorization.

Core's next source-only slice registers accepted shared-listener TCP streams
before prefix reading, carries the lease through routing queues into v1/v2
seed channels, and releases it before socket close on all teardown paths.
Queue delivery checks policy and drops denied owned entries. Three behaviors
are written but NOT COMPILED/EXECUTED. Source-before and current hashes are in
verification/incoming-peer-filter-20261109. Standalone seeds, Engine/SDK and
a global ban-return barrier remain open.

The sole newly granted compilation lane is one PCP dedicated test command
owned by its worker, with immediate reserve and concurrency admission. Core
performs source work only until explicit terminal return.

Incoming peer-filter first focused gate FAILED by harness timeout240s (code124,
child -15, incomplete terminal logs). Ten entries including three sentinels
complete before the active-prefix ban/stop test blocks. Sources1063 unchanged;
exact executable, stack sample and logs retained incoming-peer-filter-20261109.
The current source correction propagates one-shot error.Canceled from prefix
dispatch through State.run rather than swallowing it and resuming Select.await.
An explicit cancellation-at-dispatch-lock behavior is written, NOT RUN.
The owner MSE now has one explicit dedicated-test lane; Core remains source-only
until terminal handback. No pass is inferred for this correction.

## 2026-11-09: shared incoming TCP focused terminal

Final stop-wake candidate passes22 focused tests naturally,9.687s, source1063
unchanged. Four new behaviors and strengthened routed v1/v2/hybrid tests cover
lease ownership. First and propagation-only candidates each TIMEOUT124 after
240s; exact binaries/sources/logs/samples retained in separate directories.
Explicit stop completion plus atomic state resolves the observed test; the
underlying cancel-only wait cause remains unproven. All required global native
gates and full SDK for this slice remain pending.

Current exclusive lane is a NEW single filtered multiplexer/stream command
for the uTP owner on its corrected sources. Core does no compilation/fixture
until terminal handback; its planned global snapshot excludes that mutable
uTP delta. No fuzz/benchmark or automatic second command is granted.

## 2026-11-09: combined incoming TCP/uTP native terminal

Immutable1063source snapshot combines the final incoming4 Core files with the
uTP owner's two pinned files (shared-dial admission and peer cancellation).
Fmt, default build, full native23/23 (2682 passes/1 skip,295.34s) and audit
pass naturally; all source/reference hashes unchanged. Engine92582784B and
State96823680B,768B above the preceding TCP snapshot; bridge reservation remains
unchanged. Pool exercise64 acquire/64 release, zero end use/denial. This is not
a universal allocation trace, runtime RSS budget or performance comparison.

Readback archive1181members: verification/incoming-utp-integration-20261109/
native-evidence.json, SHA256de84b35ffe5e804b1442ef3074869adda6d519d52cffda891cf4e0d6d5a58001. Sources/binaries/logs/references,
22-focused TCP result,66-focused uTP result and both listener TIMEOUT failures
are retained. Ordinary uTP tests do not constitute the required20K fuzz campaign.
No complete SDK/package result exists for this combined snapshot; last qualified
package remains frozen1062. No global ban, NAT/holepunch, Engine/SDK RTC, proxy
or production Tofu completion is claimed.

Core jobs terminal. Exclusive next lane explicitly granted to corrected PCP
for ONE dedicated command with fresh admission/closure/status; no automatic
UPnP, second command, global, benchmark or other worker execution.

## 2026-11-09: dedicated pilots after combined archive

PCP corrected dedicated root passes6/6 (four named behaviors, two sentinels),
natural0 in2.379s, source/toolchain unchanged. It does not execute the complete
service start/renew/reboot/delete lifecycle or Engine/SDK integration. Earlier
compile failure stays retained separately.

Proxy r2 collect succeeds and actual compilation exits1 naturally on two
discarded error unions in test Future.cancel cleanup (lines110/181). ZERO
behaviors executed. Original pre-Popen DER-decoding failure remains separate.
Correction SOURCE ONLY is allowed in owned tests, no rerun/fmt/fixture granted.
Result: verification/proxy-single-gate-20261109-r2/result.json.

At this boundary Core jobs are terminal, no compilation/fixture/benchmark lane
is granted to another worker. Next grants must be explicit after admission.
The goal stays active: final SDK and all-path policy guarantees, remaining
protocol pilots/integration, actual production Tofu and native-C++ benchmarking
remain required. Six main TCP/uTP sources match the qualified combined snapshot.

## 2026-11-10: seed peer filter native crash correction

Global native gate seed-peer-filter-native-20261109 crashed (ABRT) in
v2_magnet timeout-admission test: undefined Options reached the new
incoming_seed/seed_after_download/peer_filter checks in validate. Test now
initializes those three fields to null. Fmt and default build pass; plain
zig build test passes 23/23 steps, 2684/2689 (5 skipped, reference-dependent
lanes not supplied). Reference-flag rerun then passes 23/23 steps; it re-executed
only the uncached reference lanes, 392/393 (1 skipped). Not an archived gate.

## 2026-11-10: in-tree SDK gate attempts

Two in-tree zig build test-sdk runs with the six reference flags did not pass.
Run1 166/183 (2 failed). Run2 stopped at the 2h runner limit. Neither is a
qualification; frozen1062 remains the last qualified package.

creation_network spawned a relative --cli path with cwd set to its fixture.
In-tree cache paths are relative, unlike /tmp snapshot gates. The test now
resolves the CLI path; Bun and Node creation pass directly with that path.

v2_selection (Node, SelectionDeadline), dynamic_seed (Bun, AutoSeedDeadline)
and seed_outgoing (Bun, V2SdkDeadline) each failed once in the graph but pass
alone (3/3, 1/1, 1/1). Node generic_transport_fallback stalled at case
v2/hybrid=true/ipv6=true/btmh/import=false for over an hour: observe deadlines
never fired, so one native engine call never resolved. Three standalone Node
runs pass 20/20. The stall is unreproduced and unexplained.
Stress of that exact case passes 128/128 (4x --repeat=32, Node). Still unreproduced.
