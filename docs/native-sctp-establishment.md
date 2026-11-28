# Native SCTP establishment checkpoint

The native endpoint now completes real SCTP cookie establishment over nominated
ICE and authenticated DTLS with Chromium. Browser RTCSctpTransport reaches
connected in both SCTP initiating and responding roles. Native decodes the
subsequent DCEP OPEN but does not acknowledge it or open a DataChannel. Reliable
DATA reception/transmission, reassembly and DCEP stream state remain required.

## Implemented control state

root.sctp.establish.Handshake is caller-driven, with listening, cookie_wait,
cookie_echoed, established and closed phases. It implements INIT/INIT ACK and
COOKIE ECHO/ACK, active retransmission/backoff, passive stateless cookie generation,
ordinary simultaneous initiation, duplicate cookies and ACKs, stale-cookie error/
bounded retry, endpoint/tag checks, bundle restrictions and authenticated ABORT.
Normal simultaneous initiation retains the original local tag and TSN. Changing
the peer tag/initial TSN of an existing association returns SctpRestartUnsupported;
full restart/tie-tag handling is not claimed.

INIT processing retains no peer TCB in a responder: the signed cookie contains
the negotiated state. One pending reply is IO backpressure, rather than a newly
allocated per-peer association. receive returns SctpOutputBusy until it is polled.
Another retained flight supplies initiator retransmissions. A too-small output
buffer does not consume a transmission or pending reply. All buffers are fixed.

cookie.zig serializes112bytes, authenticating the complete state using HMAC-SHA256
and a domain label. Ports, both tags/TSNs, receive windows, stream counts, issue
time, lifetime and a per-DTLS-instance binding nonce are protected. The nonce is
caller supplied, not a DTLS exporter. The caller must use a fresh key/binding for
each DTLS instance and provide CSPRNG-generated initial tags/TSNs. The diagnostic
derives its initial parameters separately from the cookie key; key bytes are not
published as tags. Cookies carry no private application information.

Authentication precedes interpretation. Wrong MAC, binding, ports or local state
cannot establish an association. Expired authenticated cookies generate a bounded
Stale Cookie cause without retaining peer state; duplicate cookies matching an
already established association do not reinstall state. Cancellation, deadlines,
retry exhaustion, packet exhaustion and peer ABORT seal state and erase stored
cookie keys and retained packets, preserving the first failure. Clock rollback
is explicit and cannot revive a sealed handshake.

parameters.zig implements unknown-parameter stop/skip/report actions, including
ignoring an unprocessed suffix after a stop action. It rejects address parameters
in the DTLS profile, malformed known values, duplicate known parameters, oversized
cookies and report exhaustion. Required cookies after a stop action are not read.
INIT responses encode Unrecognized Parameter items; initiator reports follow
COOKIE ECHO as ERROR causes. Recognizing a peer extension does not negotiate it:
partial reliability, interleaving and stream reset are not advertised or enabled.

The format/control references are [RFC9260](https://www.rfc-editor.org/rfc/rfc9260.html)
and [RFC8261](https://www.rfc-editor.org/rfc/rfc8261.html). This is not a full SCTP
conformance claim or an enabled Engine WebRTC backend.

## Resource and integration contract

Handshake measures2616bytes on macOS arm64 and contains no allocator, socket or
worker. It bounds packets/replies/flights to1200bytes, peer cookies to512bytes,
streams to32per direction, reports to8, received packets to8192, transmissions to8
per flight and stale-cookie restarts to3. Options bound the deadline to120seconds,
cookie lifetime to60seconds and retransmission interval to100..60000ms. The
diagnostic uses16streams, a1160-byte SCTP packet limit and reserves4096receive bytes
at startup. Peer-advertised65535streams/5MiB window do not allocate matching storage.
The caller must reserve its advertised receive window before admitting peer data.

Only authenticated DTLS application payloads may enter this handshaker. The
existing RTC transport gates every encrypted output on fresh ICE consent and its
send deadline. Abort/failure of that transport must cancel the handshaker; the
diagnostic enforces the lifetime through teardown. This helper alone is not a
complete combined Engine transport.

receive returns borrowed remaining chunks after establishment/control processing.
Their bytes and caller-owned index array must remain unchanged. This is a handoff
to the still-missing DATA receiver, not message delivery or verified torrent data.
In particular, the missing receiver must implement immediate SACK for first/bundled
DATA and all later reliability, flow control, congestion and reassembly rules.
The diagnostic retains/inspects DCEP control bytes without sending DATA SACK or
DCEP ACK. It terminates the unfinished association with encrypted SCTP ABORT,
then DTLS close_notify. Graceful shutdown and stream-reset/channel close remain open.

## Executed checks and retained failures

Thirty-four isolated tests pass in Debug and ReleaseSafe, covering four-way and
simultaneous establishment, loss of each leg, duplicate/expired/forged/wrong-binding/
wrong-endpoint cookies, admission before proof, capacities, aliases, cancellation,
deadline/packet/retry exhaustion and abort. Python struct/HMAC independently
generates the exact112-byte cookie vector checked by Zig.

The first responder-lifecycle fuzz campaign crashed after81runs on integer overflow
in conversion of stale-cookie milliseconds to microseconds. Zig still emitted a
successful build summary after ABRT; that summary is not accepted as a pass. The
crash file Zig produced is empty. Its empty hash, failing executable, source and
full trace remain archived; an explicit late-cookie unit case reproduces the path.
The corrected implementation widens before multiplication and saturates the wire
field. Its subsequent campaign completes10093runs/79unique runs without a crash.
These cover the responder through three establishment phases, not a full DATA
association fuzz campaign. Tests also exposed an unrealistic simultaneous fixture
that failed to drain pending replies; the fixture now respects output backpressure.

Eight real Chromium152 scenarios pass on the corrected pinned binary: responder
and initiator, each in IPv4, IPv6 and forced ICE controlling conflict, plus loss of
the first INIT ACK and COOKIE ACK. Both sides observe SCTP establishment; browser
stats independently report DTLS/SCTP connected. Native then sees ordered reliable
DCEP OPEN on stream1/PPID50, with renewed ICE consent. Every page checks its
DataChannel is not open. No native DCEP ACK, torrent payload, WebTorrent tracker
interoperability or performance result is inferred. Positive cases retain the
existing24-worker runtime and observe zero pool acquisitions after startup/zero
used slots at exit, not total-process or browser allocation control.

Final SDK type checks pass464source/declaration files and71type fixtures, and lint
passes252files, including the concurrent additions. Initial formatting/complexity failures and a maintenance command
issued from the wrong working directory were corrected; validation logs remain.
The required format/build checks pass. The corrected full graph completes21/21
steps,1996/2001tests passing and5skipped. This is separate from the earlier
1995/2000pass/5skip graph, which predated the wide-arithmetic regression. The graph
ran in a concurrent working tree, not a frozen source checkout. A final verifier
also detected later shared build.zig changes; their snapshot/diff is preserved,
without restoring the older file. See checks.json and snapshot-drift.json.

## Evidence and next required work

verification/native-sctp-establishment retains source inputs, the qualification
test supplement and concurrent source supplement, cookie generator/vector, first/corrected binaries, failed/corrected
fuzz logs and executable, browser logs, hashes and modes. Previous checkpoints are
unchanged. No cache, source, checkpoint or benchmark result was removed. Installed
SDK addons were not rebuilt; native engine/SDK/uTP changes remain in their other
work stream. No new production dependency was added.

Build webrtc-probe, then run bun sdk/tests/browser_native_ice.ts --dtls
--sctp=responder --external-browser and navigate each printed URL. --sctp=initiator
exercises simultaneous initiation; drop-init-ack and drop-cookie-ack inject one
lost control packet. These modes do not enable DataChannels. Reliable DATA/SACK,
fragmentation/backpressure/congestion/MTU discovery, DCEP open/reset, DTLS server role, native
relay/gathering and WebTorrent signaling/Engine integration remain necessary for
Tofu's512KiB RTC transfer gate. Browser selection/priorities/partial sharing and
v2/hybrid transfer interoperation retain their existing completion criteria.
