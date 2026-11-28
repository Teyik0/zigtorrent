# Browser/WASM and native WebRTC acceptance

This is an incomplete implementation checkpoint, not replacement approval.
The current Tofu binding and tests/torrents/webrtc.test.ts were read on 2026-11-03.
Tofu was not modified. Native reliability and Tofu integration belong to the other work stream.

## Contract and completion gates

The exported browser_transfer_capabilities describes the browser SDK factories, not
all formats the inspector can parse. It is immutable and uses literal types.
Browser applications must branch on supported capabilities rather than implement
empty Engine methods. Arbitrary TCP/UDP sockets are unavailable in browsers.

| Requirement | Current browser contract | Completion evidence still needed |
| --- | --- | --- |
| Download | Public v1, one peer per instance, verified writes then flush | Wider lifecycle and reconnect contract |
| Metadata | Complete torrent or authenticated BEP9 magnet before storage creation | Tofu admission integration |
| Resume | Rehashed caller storage; OPFS interrupted-restart test passes; no pause API | Tofu lifecycle integration and wider recovery tests |
| Verified read | Separate create_wasm_verified_reader factory, public v1 | Tofu integration; independent browser handle, not an Engine read method |
| Selection/priorities | Not exposed | Independent file policy and streaming leases; overlap/cancel tests |
| Sharing | Public v1 seeding, verify source first, one peer | Partial source, repeated peers and durable lifecycle |
| v2/hybrid | No claimed transfer interoperability | Independent v2/hybrid swarm tests before enabling capability |
| Browser RTC | Browser owns ICE/DTLS/SCTP/DCEP; real authenticated TURN/UDP transfer tested in both roles | TURN/TCP/TLS, wider failure/topology tests |
| Native RTC | ICE/DTLS client/server, SCTP/DCEP duplex, closure/cancellation, stream reuse, STUN collection, TURN/UDP, initial SDP, native ws/wss and tracker session verified | Tracker-session integration, native offerer transport staging, Engine peer-wire/Tofu integration, wider gathering and relay profiles |

Tofu's concrete RTC gate transfers 512 KiB using a WebSocket tracker with STUN
and TCP peer dialing disabled, observes webrtc peers at source and destination,
then compares exact bytes. Passing browser-only tests cannot satisfy this gate.
Tofu also requires metadata admission, paths, durable resume, priorities, streaming
range leases, reads and completion after flush. The existing direct browser API
cannot yet replace that service contract.

## Implemented in this checkpoint

All three WebTorrent factories accept ice_transport_policy: all (default) or relay.
Both offerer and answerer forward the captured policy to RTCPeerConnection.
Invalid values, including null, fail with InvalidIceTransportPolicy before opening
network resources. Relay without a usable TURN server keeps relay policy: it must
fail or time out instead of allowing host candidates. Existing ice_servers accepts
bounded TURN URLs and credentials. No production dependency was added.

A real TURN transfer has not been run. The policy option and unit tests do not
prove TURN authentication, relay selection or NAT traversal. Browser transport
allocations remain outside the fixed Zig memory budget. Native STUN is inherited
from the coordinated thread; no ICE or encrypted DataChannel implementation was
added here. See native-webrtc-plan.md for the required protocol layers.

## Executed checks

Evidence is in verification/browser-rtc. The browser bundle was built directly
from source into that directory, leaving installed addons and sdk/dist intact.
Tests used the existing zig-out/lib/zigtorrent.wasm; it was not rebuilt.

- 20 targeted tests passed, including exact policy errors and queue exhaustion.
- Real Chromium 156 direct transfer suite: 13 scenarios passed, including corrupt
  input, suspended/failing writes and flush, deadline, cancellation and EOF.
- Independent WebTorrent 3.0.21: torrent download, magnet download and cancellation,
  and seed scenarios passed. The harness checks independent source/license hashes.
- SDK type/declaration parity and lint passed after corrections. Initial failed
  lint and declaration-parity logs are retained rather than counted as passes.

These are correctness checks, not performance measurements. No benchmark results
were changed. Zig code was not changed; no Zig build or full native/SDK graph was
started here, to avoid the concurrent suites and installed-addon replacement.
No real native/browser RTC, TURN, persistence, selection or verified-read tests
are reported as passing. Sources, reference hashes, bundle, WASM and logs are pinned
by the evidence manifest; existing checkpoints and sources were not deleted.

## Subsequent verified-read checkpoint

[Verified reads](browser-verified-reads.md) adds a standalone reader using the existing
Zig piece verifier and seed workspace. Evidence is separate in verification/browser-reader.
Two real WebTorrent relay-without-TURN regressions are in verification/browser-relay.
Earlier checkpoint logs and hashes are unchanged. Positive TURN and native RTC remain open.

## Subsequent resume checkpoint

[Browser resume](browser-resume.md) adds explicit rehash-before-reuse across all
three download factories and preserves final flush admission. The durable_resume
capability requires caller-owned persistent storage; no default store or native
Engine pause method is implied. Real mixed resume, OPFS interruption and independent
WebTorrent torrent/magnet scenarios pass. Native WebRTC, positive TURN, file
selection, streaming priorities and broader sharing remain open.

## Subsequent TURN checkpoint

[TURN reference interoperation](browser-turn.md) proves browser SDK download and
seed roles via local authenticated relay candidates, with DTLS connected on both
endpoints and exact independent WebTorrent bytes. Invalid credentials fail without
direct fallback. This is not native WebRTC or public NAT/TLS completeness. Earlier
checkpoint statements describe their own dates and are not rewritten into new
proofs; each evidence directory remains separately hashed.

## Subsequent native ICE checkpoint

[Native ICE](native-ice.md) implements supplied-host UDP checks, roles/conflicts,
peer-reflexive discovery, nomination, consent and restart with fixed resources.
Native/Chromium IPv4, IPv6 and controlling-role-conflict scenarios execute actual
authenticated UDP checks and renew consent. They explicitly require an unopened
DataChannel. The test answer has no usable native DTLS identity. This advances
the first milestone without enabling native WebRTC or satisfying Tofu's RTC gate.

## Subsequent native DTLS primitives checkpoint

[Native DTLS primitives](native-dtls.md) adds AES-GCM records, anti-replay, EMS keys,
fragment reassembly, retained flights, P-256 identity and SHA256 fingerprints.
Independent Node/OpenSSL checks and targeted tests execute actual cryptography.
There is no network DTLS handshake yet, so no native DataChannel or Tofu RTC gate
is claimed. Browser transfer capabilities remain unchanged.

## Subsequent native DTLS client checkpoint

[Native DTLS client](native-dtls-client.md) completes a real mutually authenticated
UDP handshake with OpenSSL, encrypted application payloads, loss/reorder recovery
and close. Wrong fingerprints and absent EMS reject before data admission. This
does not yet combine native ICE and DTLS with a browser, implement the DTLS server
role, carry SCTP/DCEP or satisfy Tofu's WebRTC transfer gate.

## Subsequent combined native/browser ICE and DTLS checkpoint

[Native/browser DTLS](native-browser-dtls.md) connects the native DTLS client to
the nominated ICE socket/source, gates encrypted output on current consent and
erases its keys on ICE failure. Real Chromium verifies the actual native
certificate and reaches DTLS connected over IPv4/IPv6 and a role conflict. Both
directions of incorrect fingerprint reject before connection admission; dropping
the first client DTLS datagram recovers. These checks require an unopened
DataChannel: SCTP/DCEP, native WebTorrent signaling and Tofu's512KiB transfer gate
remain open. Browser capability flags are unchanged.

## Subsequent native SCTP/DCEP codec checkpoint

[Native SCTP codecs](native-sctp-codecs.md) adds bounded packet CRC32c, flat chunk/
parameter views, INIT/DATA/SACK formats and DCEP OPEN/ACK codecs. Twenty targeted
tests, three parser fuzz campaigns and actual Chromium INIT decoding execute.
The full Zig graph is red on the concurrent native peer-admission error contract;
the failure is retained. There is still no SCTP association, reliability engine,
open DataChannel or native WebTorrent transfer. The Tofu gate and all outstanding
browser capability items retain their original completion criteria.

## Subsequent native SCTP establishment checkpoint

[SCTP establishment](native-sctp-establishment.md) completes actual cookie exchange
with Chromium in responder/initiator roles, including IPv4/IPv6, simultaneous
initiation and lost INIT ACK/COOKIE ACK. Chromium reports SCTP connected and native
decodes DCEP OPEN, while the DataChannel remains unopened. Cookie HMAC/session
binding, expiry/retries and limits are tested. A real fuzz overflow was corrected;
its failed executable/log and the deterministic reproduction remain archived.
SCTP DATA reliability/reassembly, DCEP ACK/state/reset, the native DTLS server,
relay/signaling/Engine integration and Tofu's real transfer gate remain open.

## Subsequent native SCTP receive checkpoint

[SCTP receive](native-sctp-receive.md) adds bounded DATA receipt/reassembly, per-stream
delivery, application loans, SACK gaps/duplicates and window backpressure. Chromium
opens an out-of-band negotiated channel and sends eight 64 KiB messages to native
over ICE/DTLS/SCTP. IPv4/IPv6, role conflict, dropped DATA and reordered DATA pass
with independently checked exact bytes and hashes. This receive-only diagnostic
does not implement native reliable transmission, DCEP negotiation, stream reset,
WebTorrent signaling or the Tofu gate. Browser capability flags remain unchanged.

## Subsequent native SCTP send checkpoint

[SCTP send](native-sctp-send.md) adds a bounded reliable sender with fragmentation,
SACK validation/reneging, congestion control, timers, fast retransmit and zero-window
probes. Chromium and native simultaneously exchange independently checked 512 KiB
payloads in each direction. IPv4/IPv6, role conflict, native DATA loss and native
DATA reorder execute over real ICE/DTLS. This uses an out-of-band negotiated
channel; DCEP negotiation/reset, WebTorrent signaling, Engine integration and
Tofu's peer-wire gate remain open. No browser capability flag changes follow.

## Subsequent native DCEP opening checkpoint

[Native channel opening](native-datachannel.md) connects a bounded DCEP controller
to the SCTP sender/receiver. Chromium and native each initiate actual in-band
channels (`negotiated: false`) over IPv4/IPv6 and a role conflict. Every case
exchanges exact 512 KiB payloads and empty/text/binary messages in both directions.
Losing a native OPEN or ACK exercises actual SCTP timeout recovery. The current
diagnostic still ends with ABORT/DTLS close: wire reset, graceful channel closure,
relay/signaling/Engine integration and Tofu's peer-wire gate remain unfinished.
Reliable unordered has state tests only. Browser capability flags are unchanged.

## Subsequent native stream reset checkpoint

[Stream reset](native-stream-reset.md) negotiates RE-CONFIG and authenticates its
capability in the cookie. A bounded controller, DATA barrier and SSN reset connect
to actual DCEP closing. Eleven Chromium cases cover closing from either endpoint,
same-stream DCEP reuse and RE-CONFIG loss; each first exchanges exact 512 KiB
payloads in both directions. Browser close/reuse must occur while SCTP and DTLS
remain connected. Native association teardown still uses ABORT afterward.
Network cancellation, the DTLS server, native relay/signaling/Engine integration,
Tofu's peer-wire gate and outstanding browser functionality remain open.

## Subsequent native association shutdown checkpoint

[Association shutdown and cancellation](native-association-close.md) adds bounded
SHUTDOWN/ACK/COMPLETE, output/application drains, retries, reflected completion after
state erasure, and authenticated abortive mid-message cancellation. Fifteen real
Chromium152 cases cover close/loss/cancel and existing DCEP/reset regressions. The
browser JavaScript API does not report graceful SCTP close until DTLS ends; protocol
exchange evidence and API states are recorded separately. Native relay/signaling,
DTLS server, Engine/Tofu integration and outstanding browser capabilities remain open.

## Subsequent native DTLS server checkpoint

[Native DTLS server](native-dtls-server.md) implements cookie exchange, EMS,
mutual certificate/fingerprint and CertificateVerify authentication, encrypted
application loans, loss/reorder recovery and graceful closure with independent
OpenSSL. Final-flight retention lasts 240 seconds without allocating new storage.
The standalone server is not yet selected by the combined ICE transport; real
browser interoperability in this role, native relay/signaling and Engine/Tofu
integration remain open. No browser capability flag changes follow.

## Subsequent native/browser DTLS server checkpoint

[Browser server role](native-browser-server.md) selects one actual client/server
DTLS state behind the nominated ICE socket/source and consent gates. Chromium
confirms both roles and DCEP stream parity; 35 final scenarios cover duplex data,
stream close/reuse, association close, cancellation, loss and fingerprint rejection,
including existing native-client regressions. This remains a supplied-candidate
diagnostic without native gathering/TURN, automatic signaling or Engine/WebTorrent/
Tofu integration. Outstanding browser capabilities retain their original gates.

## Subsequent native STUN gathering checkpoint

[Native STUN gathering](native-stun-gather.md) adds a bounded public Binding
transaction and proves its mapped address against independent coturn over real
IPv4/IPv6 UDP, including controlled port forwarding and invalid/lost responses.
It can produce an ICE server-reflexive candidate; direct equal-host mappings are
pruned. The combined WebRTC diagnostic still uses supplied candidates. Native
TURN, signaling/Engine integration and the full Tofu gate remain open.

## Subsequent gathered native DataChannel checkpoint

[Gathered native/browser DataChannels](native-gather-browser.md) connects collection
to the actual UDP/ICE/DTLS/SCTP path. Fifteen browser cases cover collected IPv4/IPv6
candidates, both DTLS roles, loss, role conflict, stream reuse, cancellation and
direct-host regressions. Exact independent hashes and selected candidate addresses
are verified. Native TURN, production signaling/Engine/Tofu and remaining browser
capabilities still prevent full-goal completion.

## Subsequent native TURN wire checkpoint

[Native TURN wire and UDP relay](native-turn-wire.md) implements typed control/data
codecs and verifies real allocation, permission, relayed datagrams, stale-nonce
recovery, refresh and release with independent coturn over IPv4/IPv6. This remains
separate from the WebRTC transport: a bounded asynchronous TURN controller and
actual encrypted DataChannel relay tests are still required. No Engine/browser
capability or v2/hybrid transfer is enabled by those UDP results.

## Subsequent native TURN DataChannel checkpoint

[Native TURN lifecycle and browser relay](native-turn-client.md) adds bounded
allocation/permission renewal, concurrent control/data, cleanup and actual relay
ICE sockets. Twenty-five final browser cases verify encrypted duplex traffic,
stream reuse, cancellation, fingerprint rejection and authentication/permission
failures, including direct and collected-candidate regressions. Fourteen separate
coturn cases exercise the asynchronous controller. This is a real DataChannel
relay proof, while native production signaling/Engine/WebTorrent/Tofu and the
outstanding browser feature gates remain open. Capability flags are unchanged.

## Subsequent native SDP checkpoint

[Native initial SDP negotiation](native-sdp.md) parses actual browser offers,
generates native answers and binds their media identifiers before real encrypted
DataChannel transfers. Nineteen final network cases include eighteen exact duplex
exchanges and fingerprint rejection. Four separate browser cases accept native
offers and return fully gathered answers, without claiming a DTLS connection for
those syntax-only cases. DNS/mDNS and unsupported candidate transports retain
explicit typed admission limits. Production WebSocket tracker, native offerer
transport staging, Engine/WebTorrent/Tofu and outstanding browser features remain
open; transfer capability flags are unchanged.

## Subsequent native WebSocket checkpoint

[Native WebSocket transport](native-websocket.md) implements actual HTTP Upgrade,
masked client framing, bounded message loans/fragmentation, UTF8, ping/pong,
close/cancellation and authenticated WSS. Independent ws8.18.3 verifies114 cases
in each of Debug and ReleaseSafe, including blocked writes and certificate
rejection regressions. This supplies the missing network transport for tracker
signaling; it does not yet connect the existing tracker JSON/SDP codecs to Engine
or satisfy the native WebTorrent/Tofu transfer gate. Browser capability flags and
the outstanding browser feature gates are unchanged.

## Subsequent native tracker lifecycle checkpoint

[Native tracker lifecycle](native-tracker-session.md) combines the existing JSON
and SDP codecs with a bounded single-negotiation session. Actual independent
bittorrent-tracker routing, both roles, IPv4/IPv6, ws/wss, exact negative errors,
update/completed/stopped accounting and close run in 56 cases per build mode.
These fixtures use synthetic SDP identities and counters: they prove signaling,
not an ICE/DTLS/DataChannel or BitTorrent transfer. Native transport staging,
Engine integration, the real Tofu gate and outstanding browser capabilities remain
open. The first global compile fails for disk exhaustion and a later complete
serial retry passes; the SDK type command remains red on an unrelated native
large-v2 fixture. Both results are retained in the separate evidence checkpoint.
