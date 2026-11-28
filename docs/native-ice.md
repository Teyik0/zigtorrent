# Native UDP ICE checkpoint

The first executable milestone of native-webrtc-plan.md is implemented. This is
an ICE diagnostic and pure agent, not a native WebRTC or DataChannel backend.
It does not satisfy Tofu's WebRTC transfer gate. No Engine capability is enabled.

## Implemented profile

src/net/ice contains owned bounded ICE credentials, authenticated Binding checks,
and a one-component UDP agent. It uses the inherited STUN packet codec without
modifying it. Checks use receiver:sender USERNAME, short-term MESSAGE-INTEGRITY
and FINGERPRINT. Role, priority and nomination attributes are validated after
authentication. Unknown mandatory attributes fail explicitly; the agent does not
yet generate a 420 response. SHA256 STUN integrity is not negotiated.

The agent accepts supplied literal host candidates and optional local reflexive
aliases of a host socket. It constructs a fixed checklist, prioritizes pairs,
unfreezes foundations, handles triggered checks and both role-conflict directions,
and performs regular nomination. Authenticated checks can discover remote peer
reflexive candidates; authenticated responses can discover a local mapped address
while retaining its base socket. This is not STUN-server gathering or demonstrated
public NAT traversal. One nominated pair remains fixed until explicit restart.

Requests have paced checks and exponential retransmission. Source, transaction,
credentials and expiry must match before accepting responses. Restart requires
new local ufrag and password and changes transaction generation. The caller supplies
a private random seed; the diagnostic obtains it from std.Io.random. Transactions
derive from HMAC-SHA256 with a bounded sequence and generation. Do not substitute
public or JavaScript-controlled entropy in production.

Consent probes have fresh transaction IDs, randomized four-to-six-second spacing,
no retransmission and a thirty-second expiry. Incoming requests do not renew
outgoing consent. Expiry, authenticated consent refusal and cancellation stop
permission to send; stale timestamps and late replies cannot revive it. can_send
and selected_pair grant only ICE permission. They do not authenticate a DTLS
identity, open a channel or permit bypassing subsequent protocol checks.

## Resource and API contract

Agent.init, add_local, add_remote, receive, poll, selected_pair, can_send, restart
and cancel are exposed through root.ice_agent. receive accepts a timestamp,
physical local socket index, source address and borrowed datagram. poll returns
at most one datagram borrowing the caller's output buffer, its physical socket
index and destination. Send or copy it before reusing that buffer. Input/output
must not alias the agent; output capacity failure preserves queued responses.
The caller must preserve initialized agent state and provide monotonic milliseconds.

Limits are eight local candidates, sixteen remote candidates, 128 pairs, eight
transactions, eight queued responses, 32 STUN attributes and 2048-byte datagrams.
The connection deadline is at most sixty seconds. Authenticated input is bounded
to 8,388,608 accepted packets per generation. Saturation is explicit. A deployment
must additionally bound unauthenticated packet processing and socket queues.
The diagnostic bounds total received packets to 8192 and actions per turn to32.

The agent has no allocator, socket, worker, timer thread or recursive traversal.
Its measured macOS arm64 structure size is7720bytes. This excludes caller packet
buffers, temporary stack usage, the runtime, OS resources and browser allocations.
The diagnostic reuses the existing24-worker runtime and adds no worker per check.
The successful browser scenarios report zero pool acquisitions after startup and
zero used slots at completion; this does not establish whole-engine allocation
or scheduling guarantees.

## Executed interoperation

verification/native-ice/browser-final-preview.log records three real Chromium152
scenarios in the T3 browser: IPv4, IPv6 and an IPv4 conflict with both endpoints
initially controlling. In the conflict case native sends authenticated487 and
Chromium becomes controlled. Every case reports a succeeded, nominated candidate
pair and a subsequent authenticated response renewing native outgoing consent.
All require the DataChannel to remain unopened and DTLS to be new/connecting.
Earlier Helium/Chromium156 runs and failures are preserved separately.

The test-only Bun HTTP fixture exchanges actual ICE credentials with the native
UDP process and inserts its bound address into a minimal answer. It copies the
browser fingerprint into that answer as an explicitly nonfunctional placeholder;
the native process has no certificate or DTLS handshake. setup:active makes the
browser wait for that absent handshake so this diagnostic can isolate ICE.
This is not production SDP/signaling, tracker interoperation or secure peer
authentication. No BitTorrent byte traverses this native diagnostic.

The fixture now isolates each scenario with a random run identifier, keeps the
peer connection and channel alive until the native process exits, allows its
bounded long poll to finish and waits for stdout/stderr closure before inspecting
events. Prior duplicate-start, consent-not-renewed and timeout failures remain in
the evidence. Their presence is not hidden by the successful runs.

Reproduction from the repository root:

```sh
zig build test-ice -j1
zig build test-ice -Doptimize=ReleaseSafe -j1
zig build test-ice-browser -j1 -Dbrowser=/absolute/path/to/chromium
```

The browser target uses the emitted immutable probe binary. Alternatively build
ice-probe, then run sdk/tests/browser_native_ice.ts with --probe and
--external-browser; open each printed loopback URL in the controlled browser.
The fixture binds loopback only, shuts down its child, and stops its HTTP server.
No service, dependency, deployment or benchmark was added.

The final targeted suites pass37tests in Debug and ReleaseSafe. They include
the inherited three RFC5769 vectors, truncated prefixes, malformed attributes,
wrong authentication/source, duplicate and reordered responses, loss and exact
retransmission, mapped local base sockets, both role conflicts, consent renewal,
expiry/refusal, cancellation, restart/reconnection, stale credentials, capacity
exhaustion, alias rejection and small-output preservation. A bounded fuzz run
records20,568executions,568unique and467/11,560linked coverage regions. Those
coverage totals describe that instrumented test binary, not the whole engine.
Two additional deterministic tests were added after that fuzz run; its exact
instrumented binary and earlier source snapshot are retained separately.

SDK types pass459source files and71type-test files; full SDK lint passes247files.
The default Zig build and format check pass. The full Zig graph is recorded
separately:21/21steps succeeded,1899/1904tests passed and5were skipped. The
summary does not identify individual skip reasons, so those five are not claimed
as executed successes. This result is not substituted by the focused tests.
The graph started before the
last two deterministic tests and public type aliases were added; its result
qualifies that earlier compilation snapshot. Check logs and manifests in
verification/native-ice for the precise source/artifact boundaries. No performance
number is inferred from any correctness or fuzz run under concurrent compilation.

## Remaining native transport work

Native STUN-server gathering, TURN, mDNS, trickle completion, ICE-TCP, production
SDP and WebSocket tracker signaling remain absent. Loss/reorder and mapped-address
unit tests are not public NAT, port-rebinding or relay interoperation evidence.
DTLS1.2 records/epochs/replay protection, handshake fragmentation and retransmission,
certificate generation and authenticated SDP fingerprints remain absent. SCTP
association, reliability/congestion/fragmentation and DCEP remain absent. Only
after those layers and independent transfer tests can native/browser WebTorrent
interoperability or Tofu replacement be claimed. v2/hybrid is not implied.

A subsequent [DTLS primitives checkpoint](native-dtls.md) implements records,
anti-replay, fragments, flight retention and identity in separate bounded modules.
It has independent cryptographic evidence but no network handshake yet. The ICE
evidence above remains its original snapshot and makes no new DataChannel claim.

Protocol references: [RFC8445](https://www.rfc-editor.org/rfc/rfc8445.html),
[RFC7675](https://www.rfc-editor.org/rfc/rfc7675.html),
[RFC8489](https://www.rfc-editor.org/rfc/rfc8489.html) and
[RFC5769](https://www.rfc-editor.org/rfc/rfc5769.html).
