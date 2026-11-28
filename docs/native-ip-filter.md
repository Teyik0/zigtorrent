# Native IP filter integration

## Current boundary, 2026-11-09

The frozen1062-source checkpoint passes native2663/1 skip, complete SDK183/183,
installed-package checks and128 reconnect cycles. It contains the raw filter
foundation and optional Channel lease, not a global Engine/SDK ban API. Earlier
1055/1057 SDK failures remain archived; the corrected checkpoint does not erase
them. No Tofu production adapter or capability flag was changed.

A separate1063-source candidate adds canonical peer admission and owned TCP
connections across outbound metadata, Merkle layers, swarm and v2 data routes.
It passes234 focused tests and format/default build/full native/audit,
with2668 native passes/1 skip. This newer candidate is not SDK/package qualified and does not include
incoming/seeds, UDP quiescence, tracker/DHT/webseed/RTC policy or a global ban API.

The actual read-only Tofu contract accepts at most25000 validated IP/CIDR/range
entries. `service.ts` applies a runtime ban to its transport and native session,
then persists the blocklist. `native/libtorrent/binding.cc` installs initial
filters in its main and optional auxiliary DHT sessions. These routes must all
be accounted for by the replacement; hiding a peer from diagnostics is inadequate.

## Source behavior

Current ranges contain a family tag and two u128 bounds. The fixed-capacity
representation uses48 bytes per range, at most25000 inputs,1200000 bytes per
array and2400000 bytes for the controller arrays. IPv4 and IPv6 remain separate,
as in libtorrent::ip_filter; IPv6-mapped IPv4 stays in the IPv6 table. Ports and
interface indexes do not alter the raw IP decision. Prefixes accept0..32 for
IPv4 and0..128 for IPv6. Mixed-family/inverted ranges and oversized IPv4 integer
bounds are explicit errors. Transport address normalization/rejection is a
separate required admission step; raw table agreement alone does not prove the
absence of a mapped-address network bypass. No DNS/text-list parser is added.

Compile validates every range, capacity and partial aliasing before writing.
Exact in-place compilation is accepted. Standard-library heapsort uses constant
extra space and iterative traversal; adjacent, overlapping and duplicate ranges
merge. Query uses binary search over the compiled disjoint ranges. No production
allocator or recursive traversal is introduced. Callers must retain and freeze
the compiled storage while queries use it; the synchronized controller below publishes copied storage under a reader mutex. Empty filters allow every address.

The original untagged model followed Node BlockList. The primary C++ probe
found four disagreements among16 decisions: IPv4-mapped queries and all-IPv6
ranges crossed family boundaries. That original red comparison is retained.
The tagged correction matches all16 decisions with libtorrent2.1.2.0. This
finite differential gate is not full filter or transport equivalence. Node
BlockList retains different family semantics; Tofu's transport/native contract
must account for that distinction explicitly.

Historical source-only state before compilation:

Four named Zig tests are written: mapped/subnet boundaries, merging including
u128 maximum, rejection without mutation, and maximum-capacity/binary-membership
checks plus deterministic ranges compared against a linear reference. They are
reachable from `src/root.zig`. They have NOT been compiled or executed: reserve
is below the2GiB isolated-compiler threshold. Global format passes; required
default build/full native graph remain unrun for this source change. Source
hashes, oracle and admission record are in
`verification/ip-filter-source-20261109/`.

## Required continuation before activation

- Complete all-path/live-ban interoperability and pending-I/O quiescence.
- Add startup-owned storage and serialized atomic policy replacement to Engine.
- Apply deny decisions before dialing and handshake admission, after discovery
  and DNS results, on fallback/retry, and to already-connected peers. A denied
  peer must close and must not be reintroduced by PEX, trackers or DHT.
- Cover TCP, uTP, shared incoming listeners, seeds, downloads and hybrid routes;
  coordinate uTP/RTC hooks with their owners. Enforce the session/DHT/tracker/
  transport scopes actually required by Tofu rather than assuming one peer check
  covers every socket.
- Expose bounded validated ABI/SDK configuration and runtime bans with session
  ownership, failure atomicity, truthful diagnostics and explicit capacity errors.
- Qualify denial of existing traffic, simultaneous updates, IPv4-mapped bypass,
  reconnect/fallback, independent peers, full native/SDK and installed package.
- Have the Tofu owner consume the qualified contract and validate real product
  behavior. This foundation alone does not satisfy `banPeer`.

## Historical controller source handoff, before compilation

`net/ip_filter_controller.zig` adds two fixed arrays owned by the Controller.
The Engine embeds the controller and resets it on initialization; no public
Engine filter configuration or ban API is exposed yet. The two arrays reserve
1600000 bytes of range payload plus synchronization/counter fields; the new
compiled Engine/audit budget still needs measurement and qualification.

All writers serialize on a configuration mutex. Configure validates/sorts into
staging before taking the reader mutex and copying one complete active table.
Invalid input, exhausted revision or cancellation before publication leaves
the active table unchanged. Readers and snapshots never borrow staging or an
internal mutable slice. The monotonic revision does not wrap. Duplicate bans,
including mapped aliases, retain the current revision; a new ban composes with
the active table and saturation returns an explicit capacity error. Clear is
an explicit empty replacement. Diagnostics count denied checks, not fabricated
closed connections. No runtime allocation or independent worker is introduced.

Four further tests are written: replacement/generation failure atomicity,
idempotent alias bans and clearing, capacity failure preserving policy, and
100 replacements concurrent with1000 reads of an always-denied address.
Together with the table tests, eight named tests are reachable from the root.
All remain UNCOMPILED/NONRUN. Only source format has passed for this delta.

The source-only closure and current admission are retained separately under
`verification/ip-filter-controller-source-20261109/`; the earlier one-file
foundation archive remains unchanged. Network gates, existing-connection
shutdown, Engine/ABI/SDK control, policy scopes and real Tofu integration remain
required before this can be called an effective ban. Default build/full native
and updated memory audit have not run for the new Engine layout.

## Historical TCP registration source handoff, before compilation

The Controller now has64 fixed borrowed TCP registrations. Each records a
stream, explicit remote address, nonreused generation and sticky denial state.
The explicit peer address is required: connect_posix builds socket.address from
getsockname, so using that field as a remote identity would filter the local
endpoint. Callers must precheck before dial, register the established peer,
and release the lease BEFORE the stream owner closes its descriptor. The
registry never closes or takes ownership of a descriptor.

A successful policy publication marks denied registrations and attempts
shutdown(both) under the reader lock with cancellation blocked for that bounded
pass. The policy remains denied if shutdown fails. Snapshots separately retain
pending shutdown count, attempts, failures and the last historical error.
Repeating a covered ban retries incomplete shutdown without a new revision.
A removed deny does not revive an already-denied stream. Duplicate descriptors,
capacity and generation exhaustion are explicit errors; a stale lease cannot
check or release a replacement owner.

Three more tests are WRITTEN, NOT RUN: explicit remote vs local identity,
sticky denial/descriptor reuse; failed shutdown/retry diagnostics; and64-slot
capacity, duplicate and forged/stale tokens. Shutdown uses a fake Io vtable
in those tests, so even a future pass will not prove real network interruption.
There are now11 named table/controller tests written and root-reachable.

Channel lease checks and session factories have NOT been wired. There is still
no public Engine/SDK ban/config API and no effective production network ban.
uTP needs per-connection cancellation coordinated with its owner: shutting down
its shared UDP socket would wrongly affect other peers and is not implemented.
Actual TCP close/read races, all session scopes, full memory/audit/native/SDK,
interop and Tofu acceptance remain open.

Disk pressure refused an apply_patch format write and then a shell here-document
with ENOSPC. The original17495-byte source remained intact with SHA256
675d9f9dc62759d84b62cbe02dc06351662cf94d88cabb5515c17a72bb02df00.
A Python -c atomic temporary-write/verify/replace corrected only five line wraps.
The resulting source is17650 bytes, SHA256
ec8938d11f51804aa497093d4946287c0afc52013b3730c756a3b73baeed816b.
The preparation failures remain failures. No compiler, fixture, benchmark,
cleanup, signal or protected Git modification was performed. Evidence for this
source-only tranche is verification/ip-filter-tcp-source-20261109.

## Compiled controller and real TCP follow-up, 2026-11-09

The first isolated compile failed on a comptime-integer shift and an untyped
anonymous options variable. Fixed-width u128 masking and named TcpRegistration
resolve both in a separate immutable two-file closure. Eleven named tests pass.
The first successful executable was not located during retention; no original
binary identity is claimed for that run. The SAME frozen sources were rerun
11/11 naturally in2.84s and that executable, original failures, both source
versions and logs have verified archive readback at
ip-filter-tcp-source-20261109/targeted-evidence.json.

Channel.attach_ip_filter now registers explicit remote identity; callers must
defer Channel.release_ip_filter AFTER deferring stream close, so release runs
before descriptor close. Copied channels retain the same generation token.
A released channel stays stale instead of reverting to unfiltered I/O.
TCP reads check before receiving and before returning successful data; writes
check before each operation and after successful writes. Non-cancellation
inner transport errors observe a current denied lease; explicit cancellation
and outer operateTimeout errors retain their original propagation.

The first channel compile attempted catch after an already-unwrapped try and
failed. The v2 closure preserves outer try and filters inner operation results.
Two REAL TCP behaviors pass, plus10 import sentinels (12/12), naturally7.44s:
exact bidirectional bytes before ban, peer EOF after ban, rejected later I/O,
sticky denial after clear, safe copied/stale leases, and a concurrent read
ending before its original deadline. This is a local functional timing bound,
not a performance comparison or proof of every scheduler interleaving.
The executable is pinned at
ip-filter-channel-20261109/targeted-native-executable.json.

The1055-source frozen closure now passes format, default build, native23/23
steps (2658 pass/1 skip,289.71s) and audit. Source and six C++ reference inputs
remain unchanged at gate boundaries. Engine is91781952 bytes; binding storage
96022848 bytes. Bun/Node bridge reservation remains22771072/22771136 bytes.
The audit pool exercise acquires/releases64 slots and ends with zero use and
zero denials; this is not a universal allocation trace or process RSS proof.
The complete SDK graph subsequently FAILED; its terminal result is below.
Native session factories, public Engine/SDK policy and all-path scopes remain
unwired. Mutable RTC/uTP/MSE/other worker deltas are excluded from this snapshot.

A separate owned-timeout RTC lane now passes its single named reader behavior
and one sentinel,628 source inputs unchanged. Its original low-reserve refusals
remain historical non-starts. This targeted result does not qualify native
RTC transfers, UDP, browser/global SDK or production signaling.

The source-only src/ip_filter_probe.zig and tests/reference/ip_filter_libtorrent.cc
prepare a16-decision primary C++ comparison with identical reported ranges and
queries. Neither probe has been compiled or run; no C++ agreement is claimed.
They are outside the running1055-source closure and must get their own lane.

## Terminal SDK failure and family correction

The1055-source graph is terminal: format/build/native/audit pass, but SDK fails
naturally after2037.26s (181/183 successful steps, one failed). Node's first
v1/TCP/standalone-seed/IPv4 incoming-only C++ transfer hits V2SdkDeadline.
The original source, nine native test executables, CLI/addon/WASM, generated JS,
reference binaries, logs and failed fixture have archive readback at
ip-filter-channel-20261109/global-evidence.json. Addon ac7747ac4817241ec59195a94d461df88907d9a5cda9895bad14e025832f0f89.
No package was prepared; its qualification guard stays closed.

The unchanged consumer/addon separately passes24 cases per runtime against the
existing C++ oracle that waits for the torrent to accept peers before declaring
readiness (f44beb735630073196cd0532df914020bab7f925c1fae762aca67fcb75373d53).
This is48 exact transfers with normal terminal captures. A prior historical
diagnosis reproduced that oracle-admission race, but these new passes alone do
not prove the precise cause of this run's original failure. It remains failed.

Family qualification is retained in ip-filter-family-20261109/evidence.json:
old12/16 agreement/red result, corrected16/16, twelve unit tests, original
sources, compiled probes/test binary and complete captures with archive readback.
The first corrected-family test encountered a stdlib parser limitation:
::ffff:c000:207 is valid IPv6 but this installed parser insists on a dotted
tail after ::ffff:. The equivalent expanded spelling0:0:0:0:0:ffff:c000:207
tests byte-identity idempotence successfully. The ParseFailed is retained;
general text acceptance has not been fixed or qualified by this filter work.

The new1057-source immutable candidate includes the tagged arrays and both
semantic probes. Format/build/native/audit/SDK are running sequentially with
the ready C++ reference. Their outcomes live under family-global-*; the prior
global-* failure and archives stay unchanged. All-path gates, Engine/SDK
control, installed package, stress128, RTC/browser/Tofu and performance remain
open. Structural memory budgets must be measured again for the tagged layout.

## Family-tagged complete native gate, 2026-11-09

The distinct1057-source frozen v3 candidate passes format, default build and
native23/23 (2658 pass/1 skip), naturally296.64s. Audit also passes: Engine
92581952B and State96822848B; the800000-byte increase matches the two tagged
range arrays. The SDK gate is RUNNING. All sources and reference hashes remain
unchanged at completed gate boundaries. No installed package is qualified yet.

The48 ready-reference diagnostic cases and their fixtures now have separate
archive readback: ip-filter-channel-20261109/ready-reference-evidence.json,
SHA25636e92741eabc62076cafc9475df97e86ae91ed4d98da5835cc72e992508ad3cc.
This archive does not relabel the original SDK failure or prove its cause.

## SDK v3 failure observed before terminal completion

The SDK graph has a failing Bun family-fallback step with --peers --data-stall
--dynamic=pex --auto --imported. Its reverse v2 case ends Timeout after32768 of
72770 verified/written bytes. The source seed reports one accepted connection
and32768 uploaded bytes. This does not identify the cause or implicate the raw
filter table, which is not attached to production session channels yet.

The complete graph continues its other branches; no terminal step count is
claimed here. Eleven failure-fixture files and the exact addon are retained in
family-sdk-observed-failure.json. Addon SHA256 is
a7680a3cfac9f9086f6a3c54c10b5950b966f6a297a07dd5d1c2a049b2b08e44.
The observed failure blocks package/stress promotion. An unchanged-consumer,
unchanged-addon replay is prepared but NOT STARTED before the graph terminates.
Replays do not replace or erase the original red gate.

## Outbound TCP peer-policy candidate, 2026-11-09

Raw Table.contains and Controller.require/ban retain the separate C++ family
namespaces. New require_peer/ban_peer use standard-library IpAddress.fromIp6
canonicalization: an IPv4-mapped TCP peer is checked as its physical IPv4
address. Native IPv6 remains IPv6, including interface/flow values. This does
not merge raw IPv4 and IPv6 rules or claim whole-network C++ equivalence. TCP
registrations store canonical peer identity, so a later IPv4 ban finds a lease
registered under its mapped representation.

net/tcp_peer.zig owns a stream and optional lease. It checks peer policy before
connect, rechecks while registering the connected socket, and releases the
registration before closing its descriptor. Owner close is idempotent. Channel
copies borrow the generation token, never own the descriptor. The constructor
for existing streams consumes ownership even on registration failure.

Optional peer_filter values are forwarded through direct v1 TCP, metadata v1/v2,
v2 Merkle-layer fetch, swarm and v2 download, including magnet/hybrid wrappers.
Default null retains existing routes. Configured filtered uTP explicitly refuses
unsupported policy before transport I/O; it is not silently run unfiltered.
The Engine/ABI/SDK does NOT expose this incomplete policy. Trackers, DHT,
webseeds and incoming/seed routes have NOT been wired by this tranche.

Five new behaviors are prepared: canonical/raw separation, mapped lease denial,
pre-connect refusal, release-before-close ownership and a real mapped-identity
TCP shutdown. All pass in the234-test focused1063-source run. The first two use
pure/fake I/O; the last proves actual local bytes then EOF. It does not by
itself prove an AF_INET6-mapped dial on every platform.

Precheck plus post-connect check is NOT an atomic ban-return barrier for a
connect already in flight. Pending-dial registration, operation counters and
quiescence still need implementation before public activation. Shared uTP
sockets must never be shut down to stop one peer; its cancellation marker alone
is not such a barrier. Do not infer any of these guarantees from234 passing
tests or from the older1062 package's unrelated complete SDK qualification.

Proofs: tcp-peer-filter-integration-20261109/{source-manifest,focused-result}.json.
The mandatory native gate passes separately; no complete SDK result for
this candidate is claimed. Mutable RTC signaling/uTP/proxy/MSE/other worker
modules are excluded from the controlled snapshot.

## TCP peer candidate native terminal, 2026-11-09

The1063-source candidate passes all four required native gates naturally,
including23/23 native steps,2668 passes/1 skip in286.72s. All sources and five
unique references remain unchanged. Structural audit: Engine92582016B and
State96822912B,64B more than1062; bridge reservation unchanged. Pool exercise
acquires/releases64, ends at zero use/denials. This is not a universal allocation
trace or an end-to-end memory benchmark.

No complete SDK/package gate has run for this newer candidate. The separately
qualified84-file package remains frozen1062 with183/183 SDK and128 reconnect
cycles. Full global bans remain unimplemented. Current uTP owner has one
explicit multiplexer/stream test lane; no other execution is granted.

## Shared incoming TCP slice, 2026-11-09

The next frozen1063-source candidate passes22 focused tests naturally in9.687s,
with source hashes unchanged. Optional Listener.start.peer_filter registers the
accepted REMOTE endpoint before reading its handshake prefix. Prefix channels,
routing queues and v1/v2 seed handlers retain that same lease through ownership
transfer. Denied queued entries are closed on take; retirement and error/stop
cleanup release the lease before closing the descriptor. Routed v1/v2/hybrid
exact-transfer tests now exercise leases and assert zero registrations after
joined teardown. Standalone seed listeners remain unconnected to this option.

An active-prefix ban/stop test exposed a hang. First evidence times out240s,
and propagating dispatch cancellation alone still times out240s. Both source
closures, executables, logs and stack samples are retained separately; neither
is a pass. The final candidate retains cancellation propagation and adds an
explicit stop completion plus atomic stop state. Listener owns the borrowed
Select pointer only while its worker frame lives; publication/removal and stop
notification share its mutex. One additional completion slot accommodates the
stop event alongside the bounded accept/prefix producers. Worker cleanup joins
those producers before draining owners and clearing the borrowed pointer.
The precise underlying reason that Future.cancel alone missed this wait is not
proven by the stack samples, and is not claimed as a stdlib defect.

Four new behaviors cover pre-prefix rejection, queued-entry removal, active
prefix teardown and cancellation at the dispatch lock. The final focused pass
is under verification/incoming-peer-filter-stop-20261109. Required full native
gates and SDK remain pending for this newer slice. Global Engine/SDK filtering,
UDP quiescence, pending-dial barriers and non-peer network scopes remain open.

## Combined native gates after shared listener, 2026-11-09

The1063-source combined snapshot now passes fmt/default build/full native23/23
(2682 passes/1 skip) and audit. It combines the final incoming correction with
the owner's two pinned uTP files; ordinary unit tests do not qualify fuzzing,
same-bind outgoing exact transfers, kernel-writer isolation or standalone UDP
cancellation. Engine92582784B/State96823680B, fixed bridge sizes unchanged.
Archive/source identity and both prior stop timeouts are retained under
verification/incoming-utp-integration-20261109/native-evidence.json.
The entire SDK/package and Engine global filter contract remain unqualified
for this newer snapshot. The parent1062 SDK qualification is separate.
