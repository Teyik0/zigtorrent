# Shared incoming session listener

The current Tofu binding constructs one libtorrent session with the configured
listenPort and adds torrents to it. The frozen native SDK probe instead starts
one seed listener per Slot: two different v1 torrents in one Engine cannot share
the first listener's endpoint, and the second fails AddressInUse. The negative
probe, runtime, sources and Tofu reference are sealed in
verification/shared-session-listener/proof.json. The requirement remains failed.

The implementation must own incoming sockets at Engine scope and select the
registered torrent from a validated handshake identity. Registrations and queued
connections must use fixed arrays and generation-stamped handles. Pausing/removing
one torrent must retire its queued/active connections before Slot reuse without
closing the listener or other torrents. Unknown hashes, unready storage and full
queues must fail explicitly and release the accepted connection exactly once.
Hybrid identities must reach the existing hybrid protocol handler; this alone
does not establish simultaneous hybrid download participation.

The handshake codec now exposes a validated48-byte prefix, before the remote
peer_id. Its complete decoder still requires68 bytes and preserves error ordering.
Nine codec tests and an82,244-case deterministic old/new decoder comparison pass.
This is a routing prerequisite, not a shared listener. The incoming router should
transfer accepted connections directly to each Slot's seed server. Preserve the
prefix when consuming it, so the normal handler can complete the handshake without
losing bytes. Reuse the seed server's notification/select path for queued arrivals;
avoid one additional blocking accept worker per registered torrent.

The existing seed Prepared/serve_connection paths own storage, quotas, metadata,
super-seed state and per-peer buffers. They should continue serving payloads after
routing. Server.stop for a routed Slot must retire only that Slot's queue, while
Engine shutdown rejects new dispatches, cancels Slot work and only then releases
the shared transport. A shared uTP multiplexer and DHT datagrams require explicit
transport ownership and separate validation. The existing per-Slot standalone
listener API must preserve its semantics when shared listening is disabled.

Completion requires two independent clients downloading different torrents from
one fixed native TCP endpoint, followed by v2/hybrid and uTP cases, delayed/partial
handshakes, unknown identity, capacity, cancellation, pause/remove/reuse and shared
port publication checks. Existing rate, partial storage, super-seed and private
source tests must still pass. Exposing a session port without verified routing,
assigning hidden alternative ports or only adding REUSEPORT is insufficient.
Product Tofu routing and NAT configuration remain separate unfulfilled gates.


The prefix prerequisite is sealed with18 source/test/runtime members and verified
archive readback SHA256
2e6c4b14153b6ef64f44d730495350e17b43c216b9ea965d28bfe83ddf5a3729.
See verification/shared-session-listener/handshake-prefix/proof.json. The82,244
comparisons are a deterministic corpus, not a fuzz-worker campaign. A separate
1006-file source snapshot queues format/build/native/audit after the active LSD
SDK capture completes. That older complete SDK graph does not cover the new
prefix implementation. No shared listener or green product port requirement is
claimed by the prefix tests.


The worktree now contains session/incoming_routes.zig and the root test graph
reaches it. The registry owns five flat entries and up to two copied identities
per owner. Lookup returns a registry-entry index, owner handle and generation;
that index is not an Engine Slot index. The future coordinator must serialize
registry mutation/dispatch, validate the ticket immediately before transfer and
resolve the actual Slot by owner handle. No socket or connection ownership is
implemented by this pure registry.

Six focused tests pass on the frozen1007-file source, covering hybrid aliases,
caller/borrowed storage, unknown hashes, duplicate owners/identity conflicts,
atomic exhaustion and capacity errors, pause/resume/remove/reuse, clear without
resetting generation, forged tickets and idempotent updates. The8-member retained
source/runtime/test proof readback verifies SHA256
b06f990888e8e66ab610e7720e3cbd9c2ee9fc3e84c4b047db3467c38c2272db.
The prior prefix-only global verifier was explicitly superseded while waiting,
before any check started; its interrupted controller status is retained. One
combined1007 prefix/registry snapshot now runs format/build/native/audit after
the older LSD SDK capture. Its build and format pass; native checks are pending.
The successful173/173 LSD SDK checkpoint excludes this later prefix/registry work.
The reproduced shared-port AddressInUse requirement remains unfulfilled until
the router and accepted-connection handoff are integrated and tested.


The combined1007 prefix/registry snapshot now passes format/build, full native
23/23 with2521 executed passes/one skip and I/O audit. Source and reference hashes
remain unchanged. The retained native archive verifies28 members, SHA256
fc162489bb8e81946e1750c9775b688657d281c3d10a76fac78babb736fa486c.
This qualifies the native routing prerequisite only: no complete SDK rerun of
this source, shared TCP/uTP acceptance, handoff or Tofu shared-port success is
claimed. The older1006 LSD snapshot separately passes SDK173/173.


The1007 Channel prefix checkpoint passes format/build/native23/23 (2523 passes,
one skip) and I/O audit. Its40-member source/runtime/log archive independently
verifies SHA25656c5abd4fd42d30d4d89e54a139c24b236ce17df0d38fb1fe94dd766b5c995d7.
The first preparation stopped at its disk-space guard before compilation; this
failed status is included. No SDK rerun or shared-port success is claimed.

The next1008 source adds incoming_tcp.Queue with two inline pending TCP sockets,
owned48-byte prefixes and generation-checked route tickets. Successful offer moves
socket ownership to the queue; rejection leaves ownership with its caller. Taking
moves ownership to the existing seed handler, while retirement closes only pending
sockets. A retired ticket cannot offer, attach or retire a replacement owner.
Queue activation requires a newer generation and completion of any borrowed callback.

seed_server accepts this routed TCP input through its existing completion loop,
with no blocking accept worker per routed torrent. Arrival and outgoing-contact
wakes have distinct tags and bounded queue space. Each loop checks route validity
even at full active-peer capacity, so retirement wakes and cancels both handlers.
The v1/v2 Prepared handlers use the preserved prefix and continue with their
existing storage verification, availability, quotas and protocol handling.

Eighteen targeted tests pass: ownership/capacity and stale epochs, callback lifetime,
full active-capacity retirement/EOF, v1 verified partial bytes across retirement and
resume on the same actual socket, plus pure v2 and both hybrid handshake identities.
This is manual accepted-socket handoff, not an Engine listener or dispatch loop.
Frozen source verification/shared-session-listener/handoff/qualified has passed
format/build; native/audit/SDK are pending. The earlier guarded preparation and
focused compile errors remain separate archived attempts.

Next integration must use a bounded Engine-owned TCP accept/prefix-reader service.
Do not infer successful shared routing from the manual handoff test. Register the
actual owner handle, preserve a distinct registry-entry index, serialize dispatch
against retirement, and reject unknown/unready/full routes before relinquishing
socket ownership. Close/join accepted prefix readers before releasing their shared
listener. Initial seed storage verification must precede route readiness, including
verification failures before bind_server is reached. Pause/reuse needs fresh queue
and registry generations, without closing other torrents or the listener.

For uTP, transferring only mux.Handle after reading a prefix is insufficient:
Stream.from_multiplexer reconstructs sequence state from the initial SYN. A router
must preserve the already-established stream and its workspace/sequence state,
or arrange ownership before consuming data. The current handoff is TCP-only and
does not touch the reserved uTP connection runtime.


The1008 handoff native graph is now terminal PASS23/23 with2529 executed passes,
one skip, format/build and I/O audit. Eighteen focused tests are retained with
before/current sources and terminal logs, including failed compilation/preparation
attempts, in a58-member readback-verified archive SHA256
ba71ea240b2f79aad1dab11e07727f77d4c430123b6d2bb7792017efced46a64.
The same frozen source is undergoing its full SDK graph. Byte-preserving native
CLI/focused-test compression retained paths, executable mode, timestamps and
SHA256 after archive verification; no measured benchmark artifact was changed.
These checks still do not implement Engine shared listening.


The1008 full SDK attempt has multiple network failures while its remaining graph
continues. The retained system power record shows11:06:10 Clamshell Sleep followed
by sleep/dark-wake cycles during execution, despite idle-sleep inhibition. This is
environmental evidence, not a causal diagnosis or a conversion to success. The
native qualification completed separately before these observations. The terminal
sealer will retain the completed failing statuses, source/runtime hashes and the
family-fallback fixture preserved by its existing diagnostic harness. Other old
harnesses may delete fixtures in finally; those are not retrospectively retained.
One isolated execution per failed SDK command is queued after terminal sealing;
its report distinguishes sleep interruptions and never replaces the failed graph.


The1009 native implementation now owns one Engine TCP listener and routes48-byte
handshake prefixes directly into the existing seed handlers. Engine.listen_tcp
requires no admitted transfers; the shared setting then governs standalone TCP
seeds. An explicit incompatible seed endpoint/transport fails instead of opening
a hidden listener. Per-owner registration occurs after storage verification, and
seed cancellation releases its queue/identity without closing the Engine listener.
Listener configuration/stop require all transfers removed. Engine.close joins
Slot workers before closing the shared accept/prefix service.

Two bounded prefix readers share one accept worker. Prefix reads have a hard
awake-clock deadline; partial bytes cannot reset it. Accepted streams retain the
registry generation at admission. A routed identity with a newer generation is
rejected, preventing a partial handshake admitted before pause/reuse from reaching
a replacement owner. A one-line removal of this guard reproduces a timeout in the
actual-socket regression; the guarded test passes. Its8-member source/runtime/log
archive verifies SHA256
cf8a63e3c2735606fd0be95a4d7d965561de5f3716fc2750acedb59650b79c50.
This is a distinct routing race, not evidence that the original duplicate-peer-id/
SDK EndOfStream or uTP intermittency is causally fixed.

Thirteen focused tests pass, including different payloads on one shared endpoint,
pause/resume/remove/handle reuse, verified-source rejection, pure v2 and both
hybrid identities, a slow handshake alongside a healthy client, and five different
owners sustaining ten live TCP peers. The warmed runtime reports no pool denial
and no task slots retained after join/stop in that capacity case. No tracker/DHT/
LSD auxiliary-load or higher peer-capacity claim follows from this fixture.
The28-member focused proof readback verifies SHA256
f8601e670073398a8d2b9c725ee32e739490220b7dae61fe8b757481914f77cf.
The frozen1009 source passes format/build and its native/audit/SDK graph is running.

This API is currently native Zig only. The public SDK's earlier AddressInUse probe
has not been repaired through its public factory. Add bounded ABI/typed SDK listener
commands, meaningful C++ interoperability and the packaged consumer test before
claiming that gate. Dynamic download/incoming Manager routing, shared uTP state,
TCP/UDP DHT multiplexing and simultaneous dual-family binding remain separate
requirements. Fatal listener status is exposed by listen_tcp_snapshot; propagation
to per-transfer status must be completed with the SDK lifecycle integration.

The1008 full SDK graph subsequently terminated FAILED80/173, with nine failed
commands and all terminal captures complete. Its51-member archive verifies SHA256
7c3e821feba341987f4efbcf1ea4f4c9ba456d930df6f2d0f462fc0ac4ab4e21;
source/reference hashes are unchanged. Nine isolated unchanged-binary diagnostics
pass without observed sleep events; their45-member archive verifies SHA256
f01d90f09373cf0e9c9af19981b67db035da060bce680f02e65923e510f4b806.
Neither the later diagnostic passes nor the retained sleep observations convert
the original full graph to a success or establish a causal runtime repair.


The [public SDK/ABI update](native-shared-tcp-sdk.md) now passes28 exact independent
C++ downloads via Bun/Node on the1013 frozen source. Its codec and native tests
cover typed commands, original fatal-listener errors, readiness and closed sessions.
The1009 native-only checkpoint separately completes SDK173/173. Neither closes
shared downloads/uTP/families, installed-package or product integration gates.
