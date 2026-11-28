# Native-owned tracker signaling slice

Prepared 2026-11-09 during core's exclusive SDK1062 lane. No compiler, formatter,
test, network/browser fixture or benchmark was run for this slice. The independent
512 KiB pass remains bound to the old e032 probe and its Node signaling relay;
it does not qualify these new sources. See native-rtc-integration.md for that proof.

## Targeted contract gate, 2026-11-09

A later explicit lane authorized exactly `zig test src/rtc_native_signaling_test.zig
--test-filter 'native signaling:'`. It finished naturally at 18:19:26.131834Z,
exit 0, signal null, in 3.875327 seconds: four named contract behaviors PASS,
zero sentinels, no panic/worker failure reported. No probe, network fixture,
second command or rerun was launched. Core/compiler admission was empty and
reserve was 49,469,718,528 bytes before Popen; the minimum observed including
terminal observation was 49,457,381,376 bytes. The 650 conservative literal
import/embed inputs were unchanged, and the six frozen RTC sources still match.
The closure includes the shared tcp.zig through native_signaling -> WebSocket
client -> TLS client -> tcp_listener -> tcp. Its hash remained stable; this is
a dependency record, not qualification of Core's source-only TCP changes.
Logs, admission, source copies, toolchain identity, before/after hashes and result:
`verification/native-rtc-integration/native-signaling-lane-20261109T181921Z`.

This qualifies origin/proxy/scope rejection, numeric URL binding versus explicit
caller-resolved hostname, absolute awake deadline validation, and factory policy
rejection before transport I/O. It does not qualify direct tracker networking,
the new probe, lazy-unreferenced Zig methods, TLS, native signaling interoperation,
Engine/SDK integration or capability flags. Full fmt/build/test remain separate
gates; no automatic next lane is claimed. Historical source-only preparation
below describes the state before this targeted gate.

## Exact files and reused seams

New files only:

- src/net/webrtc/native_signaling.zig
- src/rtc_native_signaling_test.zig
- src/rtc_native_tracker_probe.zig

The composition reuses tracker/websocket_session.zig, tracker/websocket.zig,
net/websocket/client.zig, SDP, Connection, socket_driver, Stream and the existing
verified browser_seed session. There is no replacement JSON, WebSocket, ICE,
DTLS, SCTP or DCEP codec. No tracker/WebSocket/shared/Engine/SDK/build/root file or
previously qualified RTC source was modified. The old six hashes remain pinned.

## Admission and correlation

Signaling.connect accepts an explicit ws/wss URL, a numeric caller-vetted address,
and provenance configured or verified_metadata. Peer-supplied provenance rejects;
proxy_required, disabled routing and non-public-v1 scopes reject before connecting.
These are caller policy inputs, not claims that the module itself implements the
Engine's proxy/IP filter/privacy policy. `verified_metadata` specifically means
membership in a tracker catalogue approved by Core, with approval supplied by
that owner before construction. It must not be inferred from a matching infohash:
the infohash does not authenticate outer metainfo tracker fields, magnet `tr`,
`url-list` or peer-provided URLs. Peer SDP cannot promote an endpoint to configured
or verified_metadata provenance. The enum records an admission decision; it is
not cryptographic evidence. Core must actually vet the catalogue, endpoint and
address before construction. A hostname is not resolved here: its supplied
numeric endpoint must have the same port. Numeric URLs additionally bind the exact
IP endpoint. WSS delegates hostname/chain checks to the existing client with
caller-owned roots; there is no plaintext fallback. Plain WS remains plaintext,
not an authenticated tracker identity.

Endpoint text is copied into a fixed startup workspace. Received peers can supply
only existing tracker messages/SDP; they cannot update that endpoint or its
provenance. A malformed peer offer is rejected with a bounded count rather than
being promoted to tracker configuration. Authoritative tracker failure closes the
session. A single first accepted offer owns the slot: no subsequent peer replaces
its directional peer_id/offer_id. Answer encoding uses the retained remote IDs,
not the native identity's unused local outgoing-offer ID. The new probe also
checks the received BEP3 handshake's peer_id against the tracker-selected peer and
checks its info hash before feeding it to the existing seeding session.

The existing Session provides MID/setup binding and retained SDP storage. Its
decoded offer remains borrowed through Connection.init_sdp and answer generation;
the native answer is sent before releasing that loan. Connection has copied its
needed credentials/fingerprint/candidate state by then. Stop/cancel clear the
owned signaling workspace, including SDP and endpoint copies. Callers retain root
certificate buffers for the connection lifetime and serialize all operations.

## Resource and time contract

One caller-owned Workspace contains the existing WebSocket workspace, existing
session workspace, 2048-byte URL, 65536-byte outbound JSON and 32768-byte answer.
There is one peer/offer slot, at most 128 received messages and eight rejected
messages. There are no runtime allocations or DNS calls in the signaling owner.
The probe allocates bounded startup storage, including an 8 MiB content ceiling,
before opening its tracker. Private/unsupported source admission and piece
verification use the existing seeding core before any tracker announce.

One absolute awake deadline, at most 60 seconds by the existing WebSocket profile,
is propagated unchanged through connect/TLS/announce/wait/answer/transfer/stop.
The new diagnostic chooses 30 seconds once, before startup reads/verification.
Remaining milliseconds are derived by subtraction, never by renewing a duration.
ICE/DTLS get the current remaining budget. The pilot's PeerIo adapter updates the
not-yet-started SCTP association's remaining timeout immediately before lazy
association creation, and rejects operation deadlines later than the original
finish. Existing socket/Stream I/O stays bounded by that original finish. No
existing Connection/Stream source change is required for this staging.

Cancel is explicit and idempotent and does not wait for a fresh cleanup budget.
Successful stop sends accounting/stopped and the WebSocket close under the same
remaining original deadline; failure or expiry is an error, not successful EOF.
Budget exhaustion, malformed protocol, certificate/fingerprint, socket and peer
identity failures remain failures. No asynchronous read/write of a shared
WebSocket or unbounded queue is introduced.

## Pilot and future core delta

The new diagnostic's intended arguments are:

```text
rtc-native-tracker-probe TRACKER_URL TRACKER_ADDRESS UDP_BIND TORRENT DATA PEER_ID_HEX [ROOT_DER]
```

It directly connects to the tracker, announces a verified public-v1 native seed,
waits for the actual offer, answers from its own UDP/DTLS identity, then serves
peer-wire data. The old e032 executable is untouched. A future independent oracle
must run the real WebTorrent tracker/browser with no relay client representing
the native seeder and no Node process writing SDP answers on its behalf. Readiness
output currently means the initial announce was written, not that registration
was acknowledged. The fixture should observe the server's registration event.

Only after core grants a separate integration window, add an explicit executable
step rooted at src/rtc_native_tracker_probe.zig, using the existing target/optimize
options. Suggested name: rtc-native-tracker-probe. Add a dedicated filtered test
root src/rtc_native_signaling_test.zig with filter native signaling:. No default
dependency, SDK export or capability flag is requested. Core alone applies shared
build/root deltas. The four prepared contract tests cover provenance/privacy,
numeric binding/no implicit DNS, absolute deadlines and pre-network refusal;
none has compiled or passed yet.

## Limits and remaining gates

This is a single seed/offer/answer pilot. The tracker module separately supports
outgoing offers, but the new owner does not expose an unqualified native download
role. It does not implement reconnection, multi-peer/swarm admission, trickle,
renegotiation, continuous tracker processing/reannounce while transferring, or a
persistent Engine worker. The pilot keeps a short global budget; periodic tracker
worker integration remains necessary for long-lived seeding. WS operations remain
serialized, so concurrent duplex access is not implied.

There is no TURN allocation/relay-only policy in this pilot's socket driver.
Existing isolated TURN proofs do not close that complete-path gap. mDNS is still
not resolved: only supported numeric candidates can be admitted alongside skipped
unsupported ones. Idle timeout propagation distinct from the absolute finish,
useful-data-only renewal, range leases, cancellation/backpressure stress, peer
spoofing/replay/unknown-offer network tests, WSS negative/positive tests and exact
native-to-oracle/browser transfer all remain to execute under separate lanes.

Endpoint/proxy/private policy and runtime/worker/memory accounting require core
integration review; Enum provenance is not a cryptographic certificate. Every
malformed offer rejection must preserve tracker authority and eventual resource
exhaustion must close cleanly. Output alias/borrow lifetimes need regression tests.
The source-level guards and planned tests are not conformance evidence.

Required fmt/build/test and SDK/package qualification have not run. No RTC native,
SDK, Fast or v2/hybrid flag is enabled, and no full native signaling capability is
claimed before direct independent interoperation and the integrated gates.
