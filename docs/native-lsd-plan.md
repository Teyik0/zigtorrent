# Native Local Service Discovery

Status: packet codec, multicast transport, bounded policy and an explicit-interface
Engine/SDK service are implemented. The service checkpoint passes21 focused
native tests and actual262161-byte LSD-only transfers in Bun and Node, including
independent libtorrent in both directions. Full native/SDK qualification is pending.
The earlier packet/policy results below retain their original scope. Tofu's native contract exposes
`lsd?: boolean` and enables it by
default only when neither a proxy nor an explicit bind address restricts the
session. This is a real remaining replacement requirement, not a claim that every
network setting has a reproduced failing transfer.

## Current packet layer

`src/lsd/message.zig` encodes/decodes the accepted
[BEP14](https://www.bittorrent.org/beps/bep_0014.html) announcement shape with
canonical IPv4/IPv6 multicast Host fields. Storage is caller supplied:1400 packet
bytes,20 hashes,32 headers and64 cookie bytes maximum. Cookie text borrows the
input; binary hashes use caller output. Unknown valid headers and mixed-case
field names are accepted; duplicated singleton fields, malformed hashes/ports,
control bytes, folded headers, trailing bodies and exhausted storage fail
explicitly. Port bounds are1..65535. Encode/decode reject overlapping storage;
invalid encode inputs fail before output mutation. No allocation or recursion is
introduced. These bounds and parsing policies are narrower than an unbounded
HTTP parser and do not establish complete LSD service interoperability.

Seven codec tests pass through the root module (14 executed including import
sentinels). The997-file packet snapshot has readback-verified sources. Its
format/focused/build pass, but full native FAILED2466 passes/one skip/one
failure in the existing outgoing-upload counter test. The unchanged production
send records counters after delivering the block; the test now waits for its
exact expected counter. The original failure is retained.

The initial socket uses fixed caller packet storage and native macOS/Linux UDP
options, joins the configured interface, and shares6771 through REUSEADDR/REUSEPORT.
Real IPv4 loopback multicast reaches two independent bound sockets. Targeted
tests also pass IPv6 group membership, invalid hops/interface admission and
oversized outgoing/incoming packet rejection. Close is idempotent. The blocked
receive also cancels and joins before close. A separate diagnostic
passes real IPv6 loopback multicast delivery to two members on the prescribed
group. An actual libtorrent2.1.2 session emits an announcement decoded by native;
native replies through multicast and the session reports127.0.0.1:43123 through
lsd_peer_alert. Both independent processes exit0. This is packet-level interop,
not an LSD-driven torrent transfer or Engine/SDK discovery service.
The C++ build initially failed for a missing Boost include path, then for a typed
alert-category conversion; original source and logs are preserved.

The998-file snapshot passes format/focused20/build. The first full-native attempt
is terminal FAILED with NoSpaceLeft during native ABI compilation; other groups
were allowed to finish. Compression of13 inactive compiler objects and18 inactive
test executables recovered about2.1GiB with unchanged hashes, permissions and
paths. The unchanged-source retry passes native23/23 with2472 tests/one skip and
I/O audit; all998 source hashes and verifier inputs are unchanged. Its independent
transport archive readback verifies106 members, including source archive, emitted
CLI, C++ source/binary, native packet probe and complete qualification logs.
Archive SHA256: `197d6e2d157ae7709e498bca76497a331cb2effbf961e79e052de926e9478577`.
The archive-controller log snapshots were empty during collection; its terminal
logs/status remain outside that archive and are checked separately.
See verification/lsd-socket/independent-transport-integrity.json.

The unrelated996-file super-seed SDK171/171 contains no LSD implementation and
must not be cited as LSD service qualification. No complete SDK run was performed
for these packet/socket additions; they are not yet connected to Engine.

## Remaining implementation and completion evidence

- Discover actual host interfaces within fixed startup storage, enforce their
  selection policies, and validate membership failures and Linux behavior. The
  macOS loopback multicast checks do not qualify real LAN or every platform.
- Discover addresses from the datagram origin and announced TCP port, filter
  loopback cookies and enforce local-network/interface policy. Schedule normal
  announcements every five minutes with at most one per minute per interface.
  Bound packet work, peer storage and queued events.
- Integrate known public/private metadata admission, magnet discovery policy,
  hybrid identities, lifecycle and peer source ownership with Engine. Private
  torrents and restricted proxy/bind modes must not leak announcements or use
  forbidden contacts. Preserve explicit errors and a typed SDK capability.
- Implement the actual SDK control/configuration used by Tofu and report service
  state/failures. Startup and teardown must preserve fixed resource budgets;
  runtime discovery must not allocate.
- Require actual independent C++ libtorrent LSD announcements/contacts and exact
  native transfers, both directions where supported, plus cookie/private/MTU/
  malformed/cancellation/resource tests. A C++-only test is reference calibration,
  not Zig equivalence. Archive sources, runtime artifacts, complete logs and hashes.
- Validate the production Tofu route separately. No proxy, UPnP/NAT-PMP, browser,
  product or performance completion follows from this packet layer.

Protocol investigation uses BEP14 and the primary
[libtorrent2.1.2 LSD implementation](https://github.com/arvidn/libtorrent/blob/v2.1.2/src/lsd.cpp).
Do not infer malformed-input equivalence from source inspection: for example,
its inspected port check excludes65535 while the native codec admits that valid
16-bit nonzero port. This difference has not been qualified through a C++ corpus.

The final socket layout wraps five lines to enforce the100-column repository
limit. The native Zig tokenizer proves unchanged tokens except optional trailing
commas; both source forms and the passing proof are retained. The separately
archived998-file final-layout source passes format/build/native2472/one skip and
audit after the package qualification ends. final-style-integrity.json checks
its source archive and terminal captures independently. Supplement SHA256:
`29c3e404cdd3311db87ed2483dd12a98fb3c0bd6f77ce33a94f40f707b95f69b`.
This result excludes the subsequent policy module and root import.

## Bounded discovery policy under integration

The working root now reaches src/lsd/policy.zig. Twelve policy tests pass through
the root (19 executed including import sentinels), covering actual IPv4 subnet
boundaries, IPv6 link-local scope, private/unknown/paused admission, proxy/bind/
disabled sessions, copied caller storage, five-transfer capacity, transactional
output limits, own cookies/ports, duplicate hashes and clock boundaries. The
registry owns five fixed records with at most two identities each,16 fixed
interface schedules and a64-byte cookie. Each interface sends at most once per
minute; five distinct ports rotate and each refreshes after five minutes. Shared
ports batch and deduplicate v1/truncated-v2 identities. Scheduling records the
attempt before network I/O; UDP send failure does not permit a multicast storm.
Interface indices must remain stable for the registry lifetime.

Public receive-only downloads may have port0: incoming contacts use the datagram
origin address and the announced TCP port, but these records cannot announce.
The regression failed with InvalidLsdAnnounce before separating the two states
and passes after; original source, test executable and terminal failure remain.
The first compile also failed for a shadowed helper and an untyped shift operand;
its source/log remain retained.

This policy is not yet an active Engine/SDK service. Registry mutation and
transport sends will need one service mutex to serialize private/removal changes
with emissions and peer-inbox dispatch. Unknown metadata is currently excluded;
source-less magnets depending solely on LSD remain an explicit product-policy
gap. Interface enumeration, lifecycle registration, stable interface ownership
and actual LSD-driven transfers remain open. A separate999-file source
qualification will cover this new root import and policy; prior998 transport
passes do not cover it.

The999-file policy snapshot passes format/build,31 focused Debug tests and19
ReleaseSafe tests. Its first full native graph terminates FAILED19/23 steps with
NoSpaceLeft compiling the main unit graph; the other executed457 tests pass
with one skip. Original terminal logs and sources remain. Compression with
archive/readback and identical hashes of nine inactive functional Debug CLI
copies, followed by inactive object/test compression, restores space. No measured
benchmark path is touched. An unchanged-source native/audit retry is active.
The policy's real C++ packet probe also passes with both processes exiting0;
it checks public contact routing, private suppression and registry-generated
announcements. No LSD-driven payload transfer or Engine/SDK service follows.

The999-file policy native/audit retry is now terminal PASS:23/23 steps,2484 tests
and one skip, with unchanged source/verifier inputs. Its160-member archive
retains the initial compile and NoSpaceLeft failures, the receive-only red test
and executable, actual C++ probe, CLI and sources/logs. Independent readback is in
verification/lsd-policy/independent-policy-integrity.json. Archive SHA256:
`d2a1e0714fbf80e2289f21c30ddcf8cb041065610e9cc91d4bf12e3c68b33982`.
The999 policy source has no new full SDK qualification and is not the996-file
package; LSD Engine/SDK orchestration and full payload interop remain open.


## Engine and SDK service checkpoint under qualification

The1004-file `lsd-service/processes-source-manifest.json` snapshot adds one bounded
service to Engine. It owns16 socket/network slots and five subscriptions and uses
one worker from the fixed runtime pool. Subscribe/refresh/announce/contact dispatch
share a mutex. Pause/remove/close retire borrowed Slot callbacks before cancel,
close or reuse; resume registers the new lifetime. Private and unknown metadata
are excluded from announcements and contacts. Receive-only known-public downloads
accept discovered contacts without announcing an unbound port. Hybrid registrations
carry both hashes; simultaneous dual-swarm payload participation is not proved.

The public native SDK provides `lsd_start({interfaces, enabled?})`, `lsd_snapshot()`
and `lsd_stop()`. Each interface supplies a numeric `listen_address` with port0,
`prefix_bits` and, for IPv6, a nonzero `interface_index`. Service state includes
seven bigint counters and distinct worker/send/contact errors. Requests own copied
network values and responses own their decoded values. The ABI uses independent
session-checked operations45..47 and does not change existing torrent snapshots.

Format, SDK build, TypeScript and local SDK lint pass. The21 focused native tests
include private multicast exclusion, pool saturation/rollback, callback retirement,
slot reuse, receive-only exact transfer, copied ABI storage and foreign-session
rejection. Bun and Node each pass native-to-native, C++-to-native and
native-to-C++ exact262161-byte transfers; the native pair runs in two processes.
No explicit peer address, tracker, DHT or PEX supplies these contacts. Private
seed suppression also passes. These functional fixtures are not benchmarks.

The initial SDK test failed with EngineAlreadyOpen because it attempted two
sessions against the same process-global addon. That test source and full failure
remain preserved; the corrected fixture starts an independent native source
process. Its terminal transfer logs and all fixture files remain retained.
The first full native graph reports InvalidExe for a zero-byte cached unit test
executable. That is a failed global attempt, not a unit success; diagnosis/retry
must be recorded separately. Other graph groups are allowed to finish.

Automatic host-interface selection and Tofu's default boolean configuration are
still missing. Interface identities/order/prefix cannot change after successful
configuration in the same Engine lifetime. Known metadata is required for LSD-only
magnet discovery. The runtime socket backend is macOS/Linux, with macOS loopback
qualification only; real LAN, Linux runtime, browser and production Tofu remain
unverified. Proxy/bind restrictions are present in the native policy, but complete
proxy integration and product settings are separate open requirements. The
previous super-seed package does not contain any of this LSD service work.


The first full service-native attempt is terminal FAILED20/23 steps:461 tests
pass with one skip, but the main unit executable is empty and cannot be launched.
The zero-byte file is retained with its observed metadata. Moving that derived
cache output alone does not invalidate Zig's compilation cache; the next graph
reports FileNotFound for the same output and remains failed. A new compiler-mode
cache entry is needed; neither failure is reclassified as a source-test pass.

The verified functional archive contains137 members, five retained fixture
workspaces, both source archives, native addon/WASM artifacts, C++ source/binary,
reference dylibs and terminal focused captures. Readback SHA256:
`0e5079ade903cf70ddac3d2959a69391818f0a72fb0eb6679f6fa94e4d7ebbb5`.
See `verification/lsd-service/retained-transfer-artifacts.json`. The first archive
attempt retained a dylib symlink without its target and failed readback; that
failure and archive remain preserved. The successful archive dereferences library
links. This focused archive excludes the then-running global native capture and
its controller; it proves the focused scope only.


Retiring the single identified root-unit compilation manifest regenerates the
394MiB executable without source changes. That complete root-unit run is terminal
FAILED2040/2041: the v1/uTP upload quota-zero release case reports an unexpected
transfer failure. The generic existing test helper does not retain its underlying
transfer error. The complete failing executable and source remain retained.
An independent toolchain-protocol controller then runs that exact test index400
eight times against the same binary and seed; all eight pass with zero failure,
leak and error-log flags. Those focused repetitions do not identify a cause,
repair the runtime, or erase the complete-run failure. No uTP-owned source was
modified. A new complete native/audit/SDK attempt uses the same1004 sources and
preserves all earlier terminal failures.

The `-fno-incremental` build-driver attempt did not invalidate the unit compiler
cache entry and immediately encountered the same missing output. It was explicitly
stopped after that confirmed failure to avoid repeating the remaining network
groups again; its interrupted terminal status is retained. The cache repair uses
only the identified manifest, not a repository reset or whole-cache deletion.


## Automatic interfaces and listener binding under implementation

The worktree now captures macOS route-interface data during Engine startup into
caller storage:64KiB input,128 link records,16 selected networks. It selects active
multicast-capable links, excluding loopback and point-to-point flags, and keeps one
IPv4 and one preferred link-local IPv6 address per link. IPv6 embedded scope is
normalized and checked against the interface index. Parsing validates lengths,
alignment, masks, capacity and overlap before publishing output. No allocation,
recursion, OS-owned linked list or background rescan is introduced. Enumeration
failure is retained for automatic LSD startup; it does not fail Engine creation
or prevent explicit-interface operation. Linux automatic enumeration is still
unsupported; manual Linux socket configuration remains a separate backend.

`lsd_start()` / `lsd_start({})` use this startup selection. Disabled startup needs
no interfaces. The empty enabled ABI request now selects the captured list rather
than rejecting it. Five appended error codes398..402 preserve all earlier values.
The new SDK auto-start fixture fails with InvalidLsdInterface against the old1004
addon, as expected; its failure is retained.

An actual-host test first fails DuplicateLsdInterface because Zig's IPv6 address
equality ignores scope indices. LSD now compares indices during duplicate admission,
restart identity and listener refresh. Different physical interfaces sharing the
same link-local address remain distinct; changing an existing scope is rejected.

Automatic multicast must not expose loopback-only listeners on the LAN. Engine
feeds include the real bound address; policy batches and records announcement
pacing only for listeners reachable on the selected interface. Wildcard listeners
are limited to the matching address family. Tests cover same-port listeners on
different addresses and a real loopback listener with the automatic LAN selection.
The root-focused gate passes55 tests after the scope correction. The existing
complete1004 SDK graph does not cover this new worktree implementation.


The1004-file explicit-interface checkpoint finishes native23/23,2433 executed
passes/one skip plus cached groups and I/O audit. Complete SDK is FAILED162/171:
Node family_fallback with peers/data-stall/source-uTP/dynamic-PEX/automatic/imported
terminates with Timeout. This is separate from the earlier root-unit upload-quota
failure, and neither is repaired by isolated repetitions. The185-member terminal
archive readback verifies SHA256
`4a112d69910b57a03c709b4eb95850400d2ec41dc30605e97d17eadec73902d7`.
No globally qualified LSD package is claimed.

The newer1006-file tracked-interface source passes format, SDK build,55 focused
root tests, Bun/Node automatic membership/bind/private/restart checks, and exact
explicit-interface native/C++ transfers. Both runtimes join four actual automatic
memberships while emitting no announcement for the loopback-only public listener
or the private torrent. Its first private fixture wrongly omitted the required
tracker during creation and failed InvalidTrackerList; a local tracker URL is now
provided while tracker announces remain disabled. The original fixture and failure
remain retained. Full build/native/audit/SDK validation of this newer snapshot has
not run yet: a2GiB free-space gate stopped the pipeline before global compilation.
See verification/lsd-interfaces/tracked-state.json and tracked-space-gate.json.

The attempted global resume also stops at its pre-compilation free-space guard;
all1006 frozen source hashes are independently unchanged. Compression of eight
inactive SDK copies preserves bytes and reclaims recorded907546624 allocated
bytes, but available space fluctuates below the2GiB threshold. No global build or
test started in that resume; see resumed-pipeline-status.json.


Further space recovery removes195 inactive derived compiler intermediates with
hash/metadata records (855416832 allocated bytes), preserving every final
executable and evidence archive. Twelve inactive Debug CLI copies matching owned
snapshot hashes are archived/read back and transparently compressed with unchanged
bytes/path/mode/mtime, reducing recorded allocation by1332121600 bytes. This
restores about3GiB and permits a new global attempt on the unchanged1006 sources.

The isolated old-binary Node family-fallback diagnostic passes its four v2/hybrid
forward/reverse cases. Its SDK and native binary are the frozen1004 versions;
only failure diagnostics/fixture retention are added to its test controller.
The complete graph Timeout remains failed and has no causal repair. The worktree
family fixture now retains failure.json, source/receiver snapshots and failed
fixture files instead of deleting the evidence; assertions and deadlines are
unchanged. TypeScript and local lint pass. This diagnostic fixture change is not
part of the1006 runtime qualification snapshot.


The focused1006-source checkpoint is sealed in a138-member archive with eight
fixture workspaces, native addon/WASM artifacts, C++ source/executable and reference
libraries. SHA256:
`009a04d28aee9691baa08aa2ec8d53e38ffbb331f6c1f3b2ec00d9604e28a6c3`.
An independent verifier checks every member, all1006 frozen source hashes, both
Bun/Node automatic membership/bind/private/restart results and six exact262161-byte
outputs across the native/native and bidirectional C++ transfers. The archive
controller's own initially empty log snapshots are explicitly outside the passing
test evidence; its complete terminal status/logs are checked separately.
See verification/lsd-interfaces/independent-focused-integrity.json. This is focused
qualification, not a complete native/SDK/product/performance verdict.


The first complete1006 native attempt is FAILED20/23:2513 executed passes/one
skip, but an old cached standalone measure-test executable is absent. The2051-test
main unit group passes. Preserving/retiring only the two standalone measure-test
compiler manifests and recompiling with the original build name recreates that
exact cache output and its unit test passes. The unnamed direct compilation also
passes but emits a different output key; no binary was substituted across keys.

The next unchanged-source graph exposes a separate real fixture failure: the
oversized-packet socket test expects LsdPacketTooLarge but receives Timeout. It
sent unicast to the shared REUSEPORT6771 endpoint, which may deliver that datagram
to another bound socket/process. A deterministic two-socket regression reproduces
this failure. Sending through the configured multicast destination instead makes
both members reject both oversized payload lengths with the original1-second
deadline. Root-focused regression passes8/8 including import sentinels. This is
a test-only correction: socket production code and uTP-owned files are unchanged.
Original source, red source, failure and green captures remain retained under
verification/lsd-interfaces/oversize-fixture. A new fixture snapshot also carries
the earlier family-fallback failure diagnostics; it does not claim a uTP fix.


The shared-port regression is sealed in oversize-fixture/proof.tar.gz with19
members, including the red/green sources and terminal captures, a retained passing
executable and the complete new fixture source archive. Readback SHA256:
`3a1ade873011a4ca0397ff616bb262e806817588b93c594b638d7cc8f16a2543`.
The new fixture source passes format, SDK build, automatic Bun/Node memberships,
explicit C++ transfers and all55 focused LSD tests. Its first qualification
controller incorrectly recorded the previous native PID as0 because the ps comm
column was truncated; no global tests started from that controller. A corrected
resume verifies the actual capture process and terminal record, performs inactive
artifact recovery, then stops at the2GiB space guard. This controller error and
space stop are retained separately from runtime/test failures. The complete
native/audit/SDK qualification of the fixture correction remains pending.


The isolated Node failure scenario passes eight fresh-process rounds (32 exact
v2/hybrid forward/reverse cases) using the same native binary and frozen SDK,
with unchanged assertions/deadlines and added failure snapshot/fixture retention.
All input hashes are unchanged. The355-member source/runtime/control archive
readback verifies SHA256
`420e58d4b9200ec12d6c2ae27f7b8ca54800a9bf4b7fd74187ed0e43e3f651da`.
This diagnostic campaign is not a causal uTP fix or a passing complete SDK graph.

A new full fixture-native attempt fails explicitly with NoSpaceLeft during the
main unit compilation; its previous2GiB startup guard was insufficient. Storage
inventory then identifies abandoned _zcu.o files in the local/global Zig tmp
folders.111 inactive old temporary intermediates are hashed/logged and removed,
recovering recorded6991724544 allocated bytes while retaining every executable,
source, fixture, checkpoint and evidence archive. Available space rises to about
7GiB. The unchanged1006 fixture sources resume full build/native/audit/SDK checks
with a4GiB startup guard. This is a new attempt; no earlier failure is reclassified.
See abandoned-temporaries/result.json, complete-native-status.json and ample-pipeline.


With ample space, the corrected1006 fixture source passes full native23/23:
2443 executed passes/one skip plus cached groups. The2051-test main unit group
passes, as does the standalone measure unit after selective cache regeneration.
I/O audit passes3/3 with64 balanced post-startup pool acquisitions/releases,
peak24, zero live slots and zero denial. This is a bounded I/O-pool audit, not
a whole-process heap trace. The complete SDK graph remains running on this exact
source; no complete SDK, new package or production Tofu success follows yet.


The ample-space1006 fixture checkpoint completes successfully: full SDK173/173,
format/build, native23/23 (2443 executed passes/one skip plus cached groups) and
I/O audit. Its verifier confirms all1006 source hashes and reference inputs
unchanged. Earlier SDK162/171, cache/NoSpace and root-unit failures remain failed
and retained. This success neither proves a causal uTP repair nor qualifies the
later incoming-prefix/routes worktree, a new default-consumer SDK package, Tofu
production, WebRTC/browser or final performance. See ample-result.json and
ample-sdk-full-status.json for terminal evidence.
