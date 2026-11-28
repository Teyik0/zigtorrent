# Native STUN candidate gathering

This is a verified component checkpoint. The complete native WebRTC/Tofu goal is
still open. Existing encrypted DataChannel proofs remain in
[native-browser-server.md](native-browser-server.md). This checkpoint does not
connect gathering to that diagnostic or to Engine, and does not implement TURN.

## Implemented contract

`ice_gather.Binding` is exported by `src/root.zig`. It runs one modern,
unauthenticated STUN Binding transaction over a caller-owned UDP socket. The
caller supplies a freshly generated cryptographically random 96-bit transaction
ID, explicit local/server IP endpoints, socket slot and monotonic time. The native
diagnostic obtains the ID from `Io.random`. No seed or credential is retained.

The controller emits a borrowed request into caller memory. Retries reuse exact
request bytes and transaction ID, with seven attempts, an initial 500 ms interval,
exponential spacing and an 8 s final wait. A caller deadline can terminate earlier.
Delayed polling does not generate catch-up bursts. Time regression, overflow,
invalid endpoints/families, socket index and output alias/capacity fail explicitly.
The controller implements the fixed default retry profile from
[RFC8489 section 6.2.1](https://www.rfc-editor.org/rfc/rfc8489.html#section-6.2.1).

Only a response from the configured server on the configured socket, matching an
already sent transaction, can finish gathering. Present fingerprints are checked;
missing fingerprints are accepted. MESSAGE-INTEGRITY without a configured key is
rejected. XOR-MAPPED-ADDRESS is required; invalid addresses, incompatible families,
duplicate mappings and unknown required attributes are rejected without accepting
a candidate. The underlying Binding-only codec is unchanged, preserving ICE's
method checks. Legacy MAPPED-ADDRESS alone is unsupported.

States are typed: waiting, mapped, rejected, failed, closed. Numeric server errors
are observable without following redirects or adding credentials. Timeout and
packet-budget failures remain observable after cancellation. Cancellation removes
the learned mapping and transaction ID. Completed mappings can become typed
server-reflexive ICE candidates; the caller supplies priority/foundation and must
keep the socket/base alive. ICE still authenticates connectivity and nomination;
unauthenticated gathering is not evidence of peer identity or reachability.

`Binding` occupies 152 bytes on the tested aarch64 macOS target. It allocates
nothing. The caller supplies packet buffers; each input is limited to 2048 bytes,
32 attributes and 4096 received packets per transaction. Transactions are separate
values, not a growing collection or a new worker pool. A future scheduler must
bound concurrency and candidate storage; this component supplies no automatic
multi-interface discovery, DNS, mDNS, trickle or keepalive service.

## Executed validation

Evidence is in [verification/native-gather](verification/native-gather).
`gather-probe` binds a real UDP socket, performs collection and inserts the result
into an ICE agent before checks start. An equal host mapping is pruned; a changed
mapping produces a server-reflexive candidate using the same base slot. It does
not nominate a peer or exchange DataChannel/BitTorrent bytes.

The independent reference is the existing archived coturn 4.6.3 executable, whose
source, license and toolchain evidence are described in [browser-turn.md](browser-turn.md).
The fixture pins its hash and that of the tested probe. Eighteen real UDP cases
cover direct IPv4/IPv6, a two-socket controlled port forwarder, dropped request,
dropped response, bad fingerprint, wrong transaction, wrong response source,
truncation and deadline. The native mapping must equal the source endpoint seen
by coturn. The fixture independently checks every emitted request's exact format,
CRC and retransmission identity and retains packet captures and process logs.
This is local controlled forwarding, not a public Internet NAT topology test.

All positive cases report zero I/O pool allocations after the transaction starts.
Browser allocations are unrelated to this measurement. These are correctness
checks; no performance result is derived from concurrent compilation or tests.

The first network run failed in the diagnostic's report path because its synthetic
ICE credentials contained forbidden hyphens. The binary and failed logs remain
archived. They are not counted as a passing run. The initial compile failure in the fuzz helper
used an obsolete Smith API and is also retained.

The final isolated ICE suite passes 50 tests in Debug and ReleaseSafe. Targeted
fuzzing records 4075 cumulative executions and 63 unique inputs, including 2021
additional executions in the final run. Its logs contain no panic or failed-command
marker. Both normal and fuzz test executables are copied with verified hashes and
modes. SDK checks pass for 466 source and 71 declaration-test files; lint passes
for 254 files. No SDK contract or installed addon was modified.

The reference logs are retained verbatim, including coturn detached-UDP-socket
errors during the direct startup/retransmission runs. These messages are not
counted as successful checks: the positive assertions concern the native process
result, the independently expected mapping and the captured request bytes. They
do not establish coturn's behavior on a public NAT or qualify a TURN session.

The required `zig build` passes with an isolated installation prefix. The final
`zig build test` passes 2126 of 2131 tests, with five explicit skips, across all
23 build steps. The real-network build target `test-gather-network` also passes
its eighteen cases using the emitted immutable probe. The
intermediate global formatting failure in concurrently edited
`src/session/swarm.zig` is retained; the final global formatting check passes.
Only this checkpoint's two temporary CLI installation prefixes were removed,
after archiving every emitted file and verifying contents and permission modes
in `build-prefixes.tar.gz` and `build-prefixes.json`. Existing checkpoints, source
data, shared caches, installed addons and benchmark reports were preserved.

The workspace is shared: the complete source archive records each file as read,
not a globally atomic snapshot of concurrent native work. The transport files
owned here are checked against their archived hashes. Source edits in existing
ICE, STUN and combined WebRTC modules were unnecessary for this component; their
pre-change hashes are verified unchanged.

## Still required

Native gathering must join the actual ICE/DTLS/SCTP driver and signaling lifecycle,
including bounded concurrent gathering and mapping maintenance. Native TURN needs
real authentication, allocation, permissions, relay encapsulation, refresh and
release, followed by encrypted DataChannel tests through the relay. No relay
candidate, arbitrary browser socket, native WebTorrent/Engine integration or
v2/hybrid transfer capability is enabled by this component.

The broader acceptance gates remain in
[browser-rtc-completion.md](browser-rtc-completion.md). Browser file selection,
streaming priorities, partial sharing and Tofu lifecycle integration remain open.
