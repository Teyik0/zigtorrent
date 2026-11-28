# Native WebRTC implementation plan

Read-only source audit, 3 November 2026. This is a plan, not an implementation or
compliance claim. No dependency exception is requested: the implementation must
use Zig and its standard library. Browser WebRTC currently belongs to the platform
adapter; compiling to WASM does not supply those APIs to native Zig.

## Reusable and missing components

Existing native UDP/IPv4/IPv6, fixed pools, clocks and crypto primitives can support
a bounded datagram state machine. The TLS module is a TLS1.3 TCP client, not DTLS.
The server_identity module verifies SAN names; it does not generate a DTLS identity.
Existing Ed25519 certificates are test fixtures. The tracker WebSocket module
encodes signaling messages, but there is no native WebSocket client or native SDP,
ICE, DTLS, SCTP or DCEP implementation. These distinctions must stay explicit.

## First executable milestone

Implement authenticated STUN Binding and one-component UDP ICE, then demonstrate
a nominated candidate pair with the existing browser fixture. This milestone does
not open a DataChannel or carry BitTorrent data.

1. STUN codec/integrity/transactions in src/net/stun: fixed datagram and TLV limits,
   cookie, 96-bit transactions, padding, XOR-MAPPED-ADDRESS IPv4/IPv6, USERNAME,
   HMAC-SHA1 MESSAGE-INTEGRITY and CRC32 FINGERPRINT. Authenticate before changing
   state; SHA256 requires its own verified profile. Use
   [RFC8489](https://www.rfc-editor.org/rfc/rfc8489.html) and
   [RFC5769 vectors](https://www.rfc-editor.org/rfc/rfc5769.html).
2. Pure ICE agent in src/net/ice: supplied host candidates, bounded server/peer
   reflexive candidates, pair priority, controlling/controlled roles, tie-breaker,
   role conflict487, triggered checks, regular nomination and generation-based
   restart. API accepts packets/time and produces bounded queued actions; no
   worker per transaction. Follow
   [RFC8445](https://www.rfc-editor.org/rfc/rfc8445.html) and
   [RFC8863](https://www.rfc-editor.org/rfc/rfc8863.html).
3. Native diagnostic driver: owns the UDP socket, global deadline and shutdown;
   accepts credentials/candidates explicitly. Consent expiry must stop output,
   as defined by [RFC7675](https://www.rfc-editor.org/rfc/rfc7675.html).

Proposed limits, not measured: eight local candidates, sixteen remote candidates,
128 pairs, eight active transactions, 32 attributes, 2048-byte datagrams and a
64KiB target per-agent workspace. Every queue has explicit saturation. Actual
structure and worker budgets must be measured before Engine integration; existing
24-worker capacity must not silently grow.

Tests must include official vectors, every truncated prefix, malformed lengths and
padding, invalid HMAC/fingerprint, wrong source, deterministic loss/duplication/
reordering, role conflicts, nomination, consent expiration, restart rejecting old
responses and exhaustion. Real endpoints exercise IPv4/IPv6, cancellation and port
rebinding. Existing browser_cdp.ts and local Helium can check nominated-pair stats
without a public STUN server or a new production dependency.

## Subsequent required work

DTLS needs datagram records, epochs, anti-replay, handshake fragment reassembly,
retransmission and authenticated SDP fingerprints. The existing TLS client cannot
be renamed into this behavior. The WebRTC profile requires DTLS1.2 support:
[RFC8827](https://www.rfc-editor.org/rfc/rfc8827.html).

SCTP reliability, congestion, fragmentation and association state over DTLS follow
[RFC8261](https://www.rfc-editor.org/rfc/rfc8261.html). DataChannel establishment
is separately specified by [RFC8832](https://www.rfc-editor.org/rfc/rfc8832.html).
Only after independent interoperation and hostile-input tests should these connect
to the BitTorrent stream and WebTorrent signaling.

TURN, mDNS, trickle, ICE-TCP and native signaling remain explicitly absent from the
first ICE milestone; they remain inventoried requirements. No browser allocation
control, native WebRTC readiness or performance gain follows from this plan.
