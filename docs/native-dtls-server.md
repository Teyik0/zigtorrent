# Native DTLS1.2 server

This checkpoint implements a bounded, mutually authenticated DTLS1.2 server over
caller-delivered datagrams. It runs against independent OpenSSL3.6.2 over real UDP.
The combined ICE transport still selects the existing DTLS client. The server role
has not yet been combined with browser ICE/SCTP/DCEP, enabled in Engine/NAPI or used
for native WebTorrent signaling. Browser capability flags remain unchanged.

## Implemented contract

`src/net/dtls/server.zig` accepts the existing identity, pinned peer fingerprint,
randoms, ephemeral seed, MTU and deadline options, plus a per-instance random cookie
key and a caller-provided endpoint binding. The caller must enforce that binding
on incoming datagrams. The diagnostic hashes its fixed UDP peer address and checks
the exact source tuple before admission. This is a per-peer component with startup
storage, not a stateless, multi-peer public UDP listener.

Negotiation supports DTLS1.2, ECDHE-ECDSA-AES128-GCM-SHA256 (c02b), X25519/P-256 key
exchange, P-256 ECDSA certificates and SHA256 signatures. EMS is mandatory. The
leaf fingerprint is checked before application admission; CertificateVerify proves
possession of its private key against the actual handshake transcript. Finished
and AEAD validation then gate encrypted application reads. The existing record
anti-replay window, fragmentation/reassembly and retained flights are reused.

`server_handshake.zig` validates ClientHello lengths, suite/compression vectors,
EMS, signature/group offers, duplicate extensions, optional ALPN and version offers.
It borrows the cookie from the caller's input. Unknown client extensions are ignored
without being selected. `webrtc` is the only selected ALPN; c-webrtc and media/SRTP
profiles are not implemented. ClientHello is limited to 4096 bytes, 32 extensions and
512-byte word vectors. Existing bounded certificate/fragment limits still apply.

HelloVerifyRequest carries a 32-byte HMAC-SHA256 cookie over the endpoint binding
and a hash of ClientHello version, random, session, cipher and compression
parameters. Invalid cookies receive a new challenge, up to four attempts. Full
server flights are emitted only after a valid cookie. Initial ServerHello and
HelloVerifyRequest record sequences reflect the corresponding ClientHello record
sequence. The transcript excludes the initial cookie-less hello and challenge.
The per-instance cookie key is erased immediately after cookie admission.

The final server CCS/Finished flight remains available for 240 seconds, including
after authenticated application data. It retransmits in response to the client's
last flight, without a proactive retransmission timer after handshake completion.
The shared flight component retains its original handshake timer behavior for
clients. Retention expiration clears the retained flight without closing an active
application connection. Close/cancel clear it immediately. Tests exercise a real
late retransmission at virtual 180 seconds and an unsigned 64-bit clock boundary;
initialization reserves clock space for the configured handshake plus retention.

The server metadata is 992 bytes on the tested Darwin/arm64 target. Its caller-owned
workspace is 230576 bytes, shared in layout with the existing client. No allocator,
new runtime worker, per-packet task or production dependency is added. The UDP
harness owns its socket, exact-source check, packet limits and absolute deadline.
The core lifetime limit is 8388608 received records; cookie, transcript and flight
limits fail explicitly. Application reads use a borrowed plaintext loan with
explicit release and InputBusy backpressure.

Close/cancel erase ECDH secrets, master secret, cookie key, traffic keys/IVs,
reassembly, used flight bytes and plaintext storage. The final network diagnostic
checks these fields after closure and reports `secrets_erased:true`. The identity is
borrowed: its private signing key remains the caller's responsibility until the
identity owner clears it. Browser and OpenSSL allocations are not controlled by Zig.

The relevant primary references are preserved under
`verification/native-dtls-server/references`: RFC6347 (DTLS), RFC5246 (TLS1.2) and
RFC7627 (EMS). This single-suite profile is not a complete DTLS implementation.
There is no session resumption, renegotiation, alternate certificate algorithm,
DTLS1.3 or full fatal-alert generation policy. Local protocol failures close with
explicit errors; the negative harness does not claim a graceful peer notification.

## Executed interoperation

The final executable is
`verification/native-dtls-server/artifacts-clock/bin/dtls-server-probe`.
Thirteen final independent OpenSSL cases execute:

- IPv4/X25519 and P-256; IPv6/P-256 with a client-initiated close.
- Graceful closure initiated by either endpoint.
- Lost cookie challenge, lost server Finished and lost client Finished.
- Corrupt client Finished and reordered server handshake flights.
- Rejection of a wrong pinned fingerprint, missing EMS, missing client certificate
  and an invalid CertificateVerify signature.

Nine positive cases transfer exact 24-byte client and 19-byte server application
messages through the authenticated encrypted channel. Both directions are checked
against literal expected bytes. All report zero I/O pool calls after startup,
zero occupied tasks after shutdown and erased transport secrets. Four negatives
require their exact native error and no connected/application/completion admission.
Each case preserves datagrams, child arguments/exit status, logs and certificate
fixtures. These are correctness tests under concurrent activity, not measurements
of throughput or performance.

`tests/reference/dtls_server_verify.mjs` independently reconstructs the plaintext
handshake fragments from captured datagrams. Node's crypto implementation verifies
all nine native ServerKeyExchange signatures and all nine independent client
CertificateVerify signatures over the reconstructed canonical DTLS transcript.
It also checks cookie echo, record sequences, selected suite/version/EMS and the
actual certificate bytes. This is additional evidence beyond two Zig components
agreeing with one another. The final index is `independent-verification-clock.json`.

## Verification and retained failures

The isolated DTLS graph passes 79 tests in Debug and ReleaseSafe. The final fuzz
logs distinguish cumulative codec coverage from fresh server-state coverage; exact
run counts and all global checks are recorded in `checks.json`. Both build-wired
OpenSSL targets run, including the existing native-client regression. SDK types
and global lint pass. New modules are exported by the DTLS root and reached by the
full Zig graph and by isolated filtered tests.

Earlier logs remain separately named and are excluded from final qualification:

- The first OpenSSL fixture offered only X25519, which also excluded its peer's
  P-256 signing certificate. The fixed offer allows P-256 certificate authentication
  while the actual negotiated ECDHE group remains X25519.
- An added build target initially declared dtls-openssl twice. Both targets now use
  one declaration; the original configuration panic is retained.
- Initial filtered fuzz runs found no target because new modules were reached only
  through an unselected import test. Explicit compile-time imports now expose both
  targets. The no-target runs are not counted as fuzz campaigns.
- The first global graph encountered concurrent DHT finish_ms shadowing errors.
  The DHT owner corrected them; its source was not modified here. Later graph
  results are kept separately, with no failure log overwritten.

Initial and final source archives include embedded binary fixtures and build/test
sources. The evidence manifest records hashes, sizes and modes, including all
intermediate diagnostic executables. Shared native sources were concurrently
edited; the source snapshot records its capture state, while owned DTLS sources
and final binaries are pinned separately. No source/checkpoint or benchmark report
was deleted.

Next work is the DTLS server role in the nominated ICE transport and real browser
interop, then native relay/gathering, WebTorrent signaling and Engine integration.
Tofu's actual peer-wire transfer gate and remaining browser file selection,
priorities/streaming, partial seeding and peer lifecycle requirements stay open.
