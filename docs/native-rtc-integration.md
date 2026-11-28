# Native RTC integration in progress

Updated 2026-11-06. This report follows the shared-worktree coordination contract.
The existing `src/net/webrtc/connection.zig` is reused, not replaced. Engine/ABI/SDK,
`tcp.Channel` and Fast remain owned by their coordinated streams.

Implemented in the current slice:

- `Connection.init_sdp` consumes parsed local/remote descriptions and derives ICE
  credentials/role, authenticated remote fingerprint, DTLS role, SCTP ports and
  candidates. It checks the local fingerprint against the actual retained identity
  and binds offer/answer MID/setup. Local ICE-lite is explicitly unsupported.
- The negotiated remote message limit bounds application sends, including the
  unlimited SDP value mapped to the actual fixed local capacity.
- `src/net/webrtc/stream.zig` exposes `Io.Reader`/`Io.Writer` plus `read_some`,
  `read_all`, `write_all`, deadline and cancellation. A caller-owned network driver
  advances the existing connection. Its socket driver remains to be implemented.
  It retains SCTP loans across partial reads, concatenates messages, rejects buffer
  aliases, preserves errors behind Reader/Writer failures and distinguishes EOF
  from a truncated exact read. The adapter must remain at a stable address after
  exposing its Reader/Writer fields and operations must be serialized.
- `src/rtc_peer_test.zig` is an isolated test root; existing root imports already
  reach Connection tests. No shared build/root/session/SDK file was modified.

Initial targeted results: seven tests pass, including existing authenticated
duplex/loss-64KiB/negative-fingerprint tests and a new actual BEP3 handshake through
SDP-configured native connections. The stream test exercises Io.Reader, partial
consumption, multiple messages, truncation, alias rejection and cancellation.
Logs, including the initial module-root and alignment compilation errors, remain
in `docs/verification/native-rtc-integration`. The latest targeted rerun is recorded
separately in `connection-stream-final.log` and passes all seven tests. Global
format checking also passes (`fmt-global-final.log`). These results qualify only
the targeted sources, not the pending independent socket transfer.

This uses real native protocol state machines in an in-memory datagram fixture.
It is not independent WebTorrent interoperation, real socket signaling or an
Engine transfer. No native WebRTC capability is enabled. Next: socket-driving
probe using actual tracker SDP, independent peer-wire/piece transfer with exact
bytes, then core's Engine/SDK seam and browser parity. Fast remains default off.

Heavy gates `zig build` and `zig build test`, SDK qualification and browser runs
are not launched in this slice: core owns their lane. Requested handoff includes
adding the eventual RTC peer probe target and running mandatory integrated gates.
No entire-repo archive, addon replacement or publication was performed. Earlier
tracker-session logs are historical and are not current source qualification.

## Socket/probe continuation and disk stop

The added `socket_driver.zig` drives the existing Connection over a borrowed UDP
socket, with bounded poll batches/packet counts, absolute deadlines and explicit
fatal authenticated errors. The real local UDP socket test passes: it establishes
the native protocol stack and transports a valid BEP3 handshake. This is two
native endpoints, not independent WebTorrent proof.

`src/rtc_peer_probe.zig` compiles and combines parsed real SDP, Connection, the
socket driver, stream adapter and the existing verified browser_seed Zig session.
It accepts bind address, offer SDP file, torrent file, content file and local peer
ID hex; it emits its actual answer and seed accounting. Fast remains off. It is
not yet stable for core's build-target handoff.

The first independent WebTorrent 3.0.21 browser attempt is NOT qualified. The real
offer contains only mDNS host candidates; admission returns
`SdpAddressResolutionRequired`. Its SDP/data/torrent remain in
`/tmp/zt-rtc-peer-28c488553f785bbd`, with native error reproduction under this
report's evidence directory. The reference process later exits on its 64-announce
quota assertion, rather than completing a transfer. Its process failure was
retrieved explicitly; no successful independent transfer is claimed.

The browser tab is closed and no RTC compiler, native probe or reference process
remains active at the disk alert. Observed reserve: 184 MiB. All new compilers,
fixture runs, fuzz and archives are suspended until core explicitly grants a new
lane. No data or cache was deleted. Only lightweight source/document edits follow.

Pending unexecuted changes allow supported numeric ICE candidates alongside
unsupported DNS/TCP candidates, while retaining an explicit admission error if
none is usable. The reference harness now offers a real local STUN endpoint so
numeric reflexive candidates can be tested without rewriting the browser SDP or
pretending mDNS resolution exists. These changes are not validated after the disk
stop; targeted tests, source/style bounds, independent transfer and global gates
remain pending. Engine/SDK capability is still off.

## RESTART 2026-11-07: source-only handoff

Development resumed after the authorized cache maintenance. Core retains the first
exclusive compiler/test/build lane. No RTC compilation, network fixture, global
graph, fuzz or addon replacement has been launched during this restart. Only the
formatter was run on the five owned Zig files; it returned zero. Column bounds
were checked by a source-only script. Canonical global formatting and mandatory
build/test gates remain core-lane checks, not claimed passes here.

Current deltas, all uncompiled on this restart:

- The initial restart draft accepted a borrowed `timeout_ref: ?*const Io.Timeout`, suitable for core's
  operation/idle deadline hook without modifying Channel. It rejects relative
  durations instead of silently renewing them at every fragment. The owner must
  keep that reference live and serialize its mutation with stream operations.
- Read waiting follows the absolute deadline; the 64-message resource policy now
  counts empty DataChannel messages rather than socket progress calls. Empty
  messages do not become EOF. Partial/coalesced data retains the existing lease.
- Authenticated connection failure takes precedence over a driver's EOF result.
  Writer return still permits reusing caller buffers because Sender.enqueue copies
  each admitted message into its bounded workspace; the final ACK is separately
  drained by the probe before successful termination.
- Socket driver rejects relative deadlines and bounds each DTLS send by consent
  expiry as well as the caller's operation deadline.
- The partial-read regression now changes a borrowed deadline to relative/expired
  values while holding a message loan, then restores it before continuing. It is
  pending execution. Mixed numeric/unsupported ICE admission and the STUN fixture
  described above also remain unexecuted.
- The independent harness records announce quota exhaustion as a bounded error
  instead of throwing from the event callback. A passing verdict requires exact
  browser length/hash, native exit zero without signal, no native errors and exact
  verified/uploaded accounting. No such passing verdict has yet been obtained.

Source hashes: `verification/native-rtc-integration/restart-source-only.json`.
Historical command logs, dates and hashes are listed separately in
`restart-historical-log-hashes.json`. Historical terminal commands on November 6:
`zig test src/rtc_peer_test.zig --test-filter 'rtc connection:'` passed seven tests;
the real-UDP filtered command passed two. Probe compilation returned zero, while
the independent offer reproduction returned one with
`SdpAddressResolutionRequired`. Those inputs differ from current sources and none
of these outcomes qualifies the rebuilt/current tree.

Reachability read on restart: root already exports and imports webrtc_connection.
The Connection tests reference Stream and socket_driver. No build/root/shared
session/ABI/SDK edits were applied by this worker. Core's eventual target delta is
an executable `rtc-peer-probe` rooted at `src/rtc_peer_probe.zig`, using the existing
target/optimize options; defer adding its network gate until the fixture is stable.
Probe arguments: `BIND OFFER_SDP_FILE TORRENT_FILE DATA_FILE LOCAL_PEER_ID_HEX`.

Open owner gates: core's deadline/idle hookup and Engine/SDK adoption; Fast response
ledger/negotiation remains off on RTC; independent browser transfer, cancellation,
backpressure/ranges and error regressions; production signaling ownership, TURN
integration and final source/package qualification. The fixture currently relays
signaling through a Node reference socket, not the native WebSocket session.
Browser parity and v2/hybrid interoperability remain open. No native capability
flag is enabled, and no benchmark or archive campaign was resumed.

Earlier core confirmation, superseded by the owned-setter agreement below:
retain `timeout_ref` backed by stable owner storage whose lifetime covers both
Stream and Channel. Never borrow from a Channel passed by value or a temporary.
Updates must be serialized and occur only at operation boundaries. A relative
duration is not accepted. The alternative owned setter was discussed; core's
accepted borrowed-reference contract is retained for this integration.

Idle deadline propagation remains an unimplemented integration gate: core must
bound it by the operation/transfer finish, and renew it only for useful application
data, never for pump/STUN/keepalive activity. The current Stream does not claim an
integrated idle-budget implementation. These RTC changes are excluded from the
ongoing TCP1020 snapshot and must enter a subsequent integrated source snapshot.

## Current timeout interface: owned setter, 2026-11-07

Core explicitly selected `Stream.set_timeout(Io.Timeout)!void` on owned storage.
The `timeout_ref` field and borrowed-reference getter have been removed. The
setter rejects non-deadline timeouts and clocks other than awake before changing
the stored value. Expired absolute deadlines remain expired and fail the next
I/O; no fragment or pump converts or renews a relative duration. Calls are
serialized at operation boundaries; a partially consumed message loan is retained
across those boundaries until its exact release.

The source regression now checks rejected relative/real-clock setters leave the
previous deadline unchanged, then installs an expired absolute deadline and
restores a live one before continuing the partial/coalesced read. These changes
are uncompiled and unexecuted. Formatting owned files completed successfully;
the first static column check caught one long assertion, which was wrapped and
rechecked successfully. Current source hashes are in
`verification/native-rtc-integration/owned-timeout-source-only.json`; the previous
restart hash list retains the superseded draft rather than being overwritten.

No tcp.zig, Channel, SDK, root or build integration was changed. Core will apply
the future Channel hook in a subsequent integrated snapshot. Separate idle-budget
propagation and useful-data-only renewal bounded by transfer finish remain open
integration gates, not an implemented idle capability. Compiler/test/fixture lane
remains exclusively owned by core until explicit terminal handoff.

## Granted slot refused at admission, 2026-11-07

Core explicitly granted exactly the in-memory stream command, conditional on
at least 4 GiB immediately before starting. Initial preparation observed
4755271680 free bytes. After source-closure/toolchain hashing and cache-size
capture, the immediate admission check at 15:06:38.091001 UTC observed
3818754048 free bytes, below the required 4294967296.

The wrapper refused to invoke Zig. Verdict: `NOT_STARTED_LOW_RESERVE`; no test
exit code, signal, panic or behavior result exists. The preparation wrapper's
zero exit is not a passing test. No UDP/probe/fixture or second compilation was
started, and the slot was returned to core/coordinator immediately. No causal
claim is made about the reserve drop. A new grant is required for any attempt.

Evidence: `verification/native-rtc-integration/owned-timeout-lane-20261107T150550Z`.
It contains admission/result JSON, the conservative literal import/embed closure
and generated-module exceptions, toolchain hash and pre-command cache sizes.
There is no post-test source/volume snapshot because the test never started.
Historical passes still do not qualify the current source-only timeout changes.

## Second granted slot refused at admission, 2026-11-09

A new explicit grant covered the same single in-memory command. Initial checking
at 12:39:15 UTC found 4560371712 free bytes, the six owned source hashes matching
the handoff, and no competing compiler. The conservative literal source closure,
toolchain hash, cache sizes and process list were captured before admission. The
large toolchain executable was hashed in 1 MiB chunks rather than read into one
large buffer.

The immediate pre-Popen reserve was 4078030848 bytes, below 4294967296. The wrapper
therefore never launched the test and terminated with
`NOT_STARTED_LOW_RESERVE`, `command_executed=false`, null test exit and signal.
Its own zero exit is preparation status, not a test pass. Core and coordinator
were notified that the lane was returned. No retry, UDP/probe/fixture, cleanup or
shared-source edit followed. No causal explanation for the reserve drop is claimed.

Evidence is in
`verification/native-rtc-integration/owned-timeout-lane-20261109T123915Z`.
As no command started, there are no runtime logs, named behavior verdict or
post-test source/cache-growth measurements. A new explicit lane remains required;
neither the prior core snapshots nor either refused admission qualifies the
current setter or independent transfer.

## Owned-timeout stream targeted pass, 2026-11-09

A fresh explicit core handoff authorized exactly:
`zig test src/rtc_peer_test.zig --test-filter 'rtc connection: stream reader'`.
Admission found 79645712384 free bytes, the six owned hashes matching, and no
competing compiler. The command ran from 14:58:51.038361 to 14:58:55.569756 UTC
and exited naturally with code 0, no signal and no detected panic/worker error.

The named stream-reader behavior executes and passes. The second reported pass
is the SCTP root import sentinel: this is one behavior plus one sentinel, not two
independent stream behaviors. The 628-file conservative literal import/embed
closure is content/mode unchanged before/after; generated or unresolved compiler
module names are separately recorded rather than represented as ordinary files.

Evidence: `verification/native-rtc-integration/owned-timeout-lane-20261109T145759Z`.
It includes complete stdout/stderr, command/PID/terminal status, toolchain hash,
source closures, admission/process list and cache/reserve measurements. Minimum
observed free space at 0.5-second sampling is 79600427008 bytes, also the final
sample. Allocated cache growth is 13819904 bytes locally and 4096 bytes globally.
Stderr SHA256 is
`a818dbebafd45c09428e0c9723739a10618c871d94a45eb1ce6d3583ea01c7b5`.
One cached executable named test has mtime within this command's window; its path,
size/mode/hash are recorded as a time-window candidate, not inferred solely from
being the newest file. No artifact was copied or deleted.

The lane was returned with the terminal result, and notifications were sent to
core/coordinator. No second compilation, UDP test, probe, independent fixture,
cleanup, global graph or shared source edit followed. This pass qualifies the
selected in-memory reader/setter regression only. Idle integration, writer and
broader connection coverage, socket/probe interoperation and Engine/SDK/global
qualification remain open. RTC/Fast/v2 capabilities remain off.

## Core build-target handoff, source only, 2026-11-09

Core reports adding the explicit `rtc-peer-probe` executable/step in build.zig,
rooted at `src/rtc_peer_probe.zig` with the existing target/optimize options.
This worker read the declaration but did not edit build/root/Channel/Engine/SDK.
The handoff specifies no default/install/global-test dependency and no capability
flag. The build delta is not yet compiled or gate-qualified, and is excluded from
the current immutable SDK1057 snapshot.

Core retains its exclusive SDK/package lane. No new RTC test, UDP/probe/browser
fixture or compilation is authorized. The earlier reader behavior pass does not
qualify this target or the peer probe transitively. Await a separately assigned
compile/validation command after core's terminal/package handoff, independent of
any reserve observation. Owned set_timeout remains the agreed interface; separate
useful-data idle propagation remains open.

## Independent browser download from native seed: PASS, 2026-11-09

Core supplied the immutable 4190128-byte probe at
`verification/rtc-core-probe-20261109/rtc-peer-probe`, SHA256
`e032a89a70b59538dfc88d7bd496ea4d4306495120054afc3b9eab62cb75e3e3`.
One separately granted fixture ran the unmodified `tests/reference/rtc_peer.mjs`
with that probe and the existing independent bittorrent-tracker reference.
No compiler, replacement binary, source edit or second fixture was used.

The browser ran the pinned WebTorrent 3.0.21 bundle under the shared preview
browser, T3CodeBeta/Electron44.10.1/Chrome152.0.7977.169 on macOS. Actual local
STUN gathering supplied numeric candidates alongside mDNS candidates, without
rewriting the browser SDP. The native code parsed the real offer, generated an
answer bound to its actual certificate, established Connection's ICE/DTLS/SCTP/
DCEP stack over UDP and served the existing verified Zig browser_seed session
through the socket driver and Stream. The independent client started from a
magnet and reported a complete, byte-exact 524288-byte file with no warnings.

Browser/source SHA256:
`a238afae61941ad31e659ff9f36ebe206e82a9c56be2f8b5e2ed254a1d3ba436`.
Info hash: `cf16779948031951b060e72cf51a22c0302edbfb`.
Native output reports verified=524288 and uploaded=524288. Native exit code is 0
with null signal and empty stderr. The harness records passed=true and exits 0
after closing its services. The wrapper records forced_cleanup=false, reason
verdict, elapsed25.04 seconds, and all 671 pinned entries unchanged before/after
(the earlier 628-entry conservative closure plus probe/harness/references).
Minimum observed free reserve is 57954390016 bytes. No kill or timeout contributed
to a successful verdict. The owned preview tab was closed after terminal status.
A subsequent status-fetch observation failed because the fixture HTTP service
had already closed; it is recorded separately from the transfer outcome.

Evidence is in `verification/native-rtc-integration/independent-20261109`:
admission, pinned inputs before/after, process status, complete Node/native logs,
browser result, reference transcript, offer SDP and fixture location. The original
data/torrent and logs remain in `/tmp/zt-rtc-peer-a143ae6fd4765225`. Independent
Python checks recompute the fixture pattern, content/info hashes, native accounting,
empty errors, exit codes and unchanged pin set; see verification.json. Small
evidence files have individual hashes in evidence-files.json. The original mDNS
failure remains intact and is not relabeled a passing run.

The lane was returned with the terminal result to core/coordinator. This is an
actual independent public-v1 browser download from a native seeder, not merely a
DataChannel payload diagnostic. Its signaling still passes through the fixture's
Node WebSocket relay: native production WebSocket/session ownership is NOT proved.
Native download role, integrated idle budgets, TURN in this complete peer-wire
path, broader cancel/backpressure/range and lifecycle tests, Engine/ABI/SDK wiring,
v2/hybrid browser interoperability and final global/package qualification remain
open. No native WebRTC/SDK/Fast capability flag is enabled by this result.

Core confirmed the independent verdict after reading result/native-process/
browser-result/reference and resumed exclusive ownership of the lane. The six
owned sources are frozen for its immediate integrated snapshot; read-only hash
checking reports no drift against owned-timeout-source-only.json. No further
compiler, fixture or code edit is authorized automatically. Core's subsequent
combined binary has a distinct identity and requires its own qualification; this
independent pass remains bound specifically to e032a89a70b59538dfc88d7bd496ea4d4306495120054afc3b9eab62cb75e3e3.

The subsequent source-only native signaling slice is documented separately in
[native-rtc-signaling.md](native-rtc-signaling.md). It adds three new files without
editing these six qualified inputs or shared integration hotspots. It has not
compiled or run and does not extend the independent e032 verdict.

RTC native-signaling targeted contract gate 2026-11-09: four named non-network
contracts PASS, zero sentinels, natural exit0/nullsignal; 650 input hashes
unchanged and six qualified sources unchanged. Evidence
verification/native-rtc-integration/native-signaling-lane-20261109T181921Z.
This does not qualify the new direct tracker probe or network interoperation;
see native-rtc-signaling.md for exact scope and remaining gates. Lane returned,
no second command or fixture.
