# Native ICE and DTLS browser checkpoint

The caller-driven native transport now completes authenticated ICE and DTLS1.2
with real Chromium. This is an intermediate transport, with no SCTP association,
DCEP, open DataChannel, BitTorrent stream or Engine integration. The browser
capability contract and Tofu's512KiB WebRTC transfer gate remain unchanged.

## Implemented behavior

root.webrtc_transport.Transport combines the existing bounded ICE agent and DTLS
client. Initialization requires one monotonic clock origin and handshake deadline.
The two small public tick methods advance expiry even when no packet is emitted.
STUN runs before DTLS output. DTLS is neither emitted nor admitted before ICE
nomination and fresh bidirectional consent. Incoming DTLS must match both the
nominated remote address and physical local socket, including the base socket of
a reflexive candidate. Non-STUN/DTLS datagrams fail explicitly.

receive returns the consumed record length. Its caller bounds coalesced-record
loops. Authenticated application bytes borrow the DTLS workspace until release;
STUN can still run while that borrow is held. Output buffers must not alias the
transport, workspace or identity. Application input may use the borrowed plaintext
but cannot alias the transport or identity. Empty/oversized datagrams, exhausted
buffers, bad sources, unsupported protocols and clock rollback have explicit errors.

Every encrypted output carries send_before_ms derived from its current ICE
consent. The caller must send or retain its output buffer before polling again,
limit the actual IO deadline accordingly and discard queued output on cancellation,
revocation or closure. A previously returned closing datagram is the sole output
allowed after its own successful close. This core does not own an asynchronous
socket queue. A too-small output buffer is retryable and does not close the
transport. A fatal child failure closes both children, clears stored DTLS secrets
and preserves the first failure across later cancellation and old timestamps.

The diagnostic binds one UDP socket, supplies real entropy and identity time,
accepts explicit signaling credentials and peer fingerprint, and retains the
existing24-worker runtime. It limits received datagrams to8192, records/actions
per turn to32, datagram storage to65508bytes and output storage to2048bytes. Only
the first ignored protocol error is logged. Every IO has an outer deadline and
DTLS sends additionally respect the consent deadline. All core state/workspace is
caller-owned; startup is the only heap allocation added by the diagnostic.

Transport measures8672bytes plus the230576-byte DTLS workspace on macOS arm64,
excluding the borrowed identity, IO buffers and temporary stack. Positive browser
scenarios observe zero task-pool acquisitions after startup and zero used slots
on exit. This does not measure all process allocations, peak stack, RSS or speed.
Browser allocations remain outside Zig's control.

## Actual independent browser checks

sdk/tests/browser_native_ice.ts retains its ICE-only mode and adds --dtls plus
fault scenarios. A local HTTP fixture exchanges fresh browser SDP ICE credentials
and certificate fingerprint for native credentials, port and actual fingerprint.
The answer requests setup:active, making native the DTLS client. Native checks
the browser's certificate, signed ephemeral key and Finished. Chromium verifies
the native certificate and possession of its private key; the page additionally
hashes the actual remote DER from getRemoteCertificates using SHA256 and compares
it with the signaled native fingerprint. Certificate verification is not bypassed.

| Scenario | Required observed behavior |
| --- | --- |
| IPv4, native ICE controlled | Nominated host pair, mutual DTLS connected, renewed consent |
| IPv6, native ICE controlled | Same, using IPv6 socket/address |
| IPv4, forced native controlling | Authenticated487 conflict, opposite browser role, connected |
| Wrong trusted browser fingerprint | Exact DtlsFingerprintMismatch, no native connected event |
| Wrong signaled native fingerprint | Chromium DTLS failed, no native connected event |
| First native DTLS datagram dropped | Exactly one injected loss, retransmission, connected and renewed consent |

Successful cases receive132bytes of authenticated DTLS application payload from
Chromium before native sends encrypted close_notify. These are opaque payloads
to this diagnostic; no SCTP decoding, channel establishment or useful torrent data
is claimed. The page explicitly checks its DataChannel is not open. On wrong
native fingerprint Chromium aborts without a completed handshake; the diagnostic
currently exits at its bounded deadline rather than interpreting every fatal alert.

zig build test-webrtc runs103tests, including four new integration-policy tests
and the imported ICE/DTLS/crypto tests. Both Debug and ReleaseSafe pass. New tests
cover nomination/source/socket gates, consent expiry with no timestamp revival,
capacity/aliasing/cancellation, and authenticated consent refusal erasing traffic
keys. The refusal unit test installs test record keys to isolate the policy;
only real browser scenarios prove handshake integration. No new fuzz campaign or
performance comparison is claimed in this checkpoint.

The required zig fmt --check build.zig src and zig build pass. The full
zig build test graph passes21/21steps with1945/1950tests passing and5skipped.
SDK check passes459source/declaration files and71type-fixture files; lint checks
247files successfully. This does not claim a rerun of the entire SDK network
graph, browser download/resume/seed suites or Tofu. Those were not changed here.
The three ICE-only browser fixture regressions also pass with the previously
archived immutable ice-probe; they continue to require DTLS unconnected and a
closed/unopened channel. Its separate binary hash is retained in environment.json.

Reproduce with zig build webrtc-probe test-webrtc, then
zig build test-webrtc-browser -Drtc-external-browser=true. Navigate the printed
per-scenario URL in the shared browser. Optional -Drtc-fault accepts
native-fingerprint, browser-fingerprint or drop-first-dtls. A local compatible
browser executable can instead be passed with -Dbrowser. These targets do not
rebuild or replace the installed SDK addon or browser distribution.

## Evidence and remaining work

verification/native-browser-dtls retains source snapshots, source archive with
per-entry hashes/modes, the exact ReleaseSafe probe, browser logs and all initial
failures. The initial certificate assertion used an unavailable Chromium stats
field; it was replaced by hashing actual remote DER. An unattended external-browser
run timed out. One test compilation failed for lack of disk, then103tests passed
on retry after free space became available; no files were deleted here. An initial
archive requested nonexistent biome.json; its failure is retained and the complete
archive includes the actual biome.jsonc. Earlier checkpoint evidence is unchanged.

The native DTLS server role, general fatal alert handling, SCTP reliability and
congestion/reassembly, DCEP, native tracker WebSocket/SDP signaling, server-reflexive
gathering, native TURN, mDNS/trickle/ICE-TCP and broader topology checks remain
open. Transport does not expose ICE restart; cancel and initialize a fresh
association instead of changing its child state directly. ICE role conflict is
independent of DTLS role. The diagnostic's local HTTP
exchange is test signaling and cannot replace WebTorrent tracker interoperability.
Browser selection/priorities/partial sharing and Tofu lifecycle integration remain
separate open contract items. No v2/hybrid transfer interoperability is inferred.
