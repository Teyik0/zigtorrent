# Native DTLS1.2 primitives checkpoint

This advances native-webrtc-plan.md after the verified ICE milestone. It supplies
bounded cryptographic, identity and handshake-framing primitives under root.dtls.
There is no DTLS network handshake or Engine transport yet. No native DataChannel,
authenticated browser session, SCTP/DCEP or BitTorrent transfer is enabled.

## Implemented modules

keys.zig implements the SHA256 TLS1.2 PRF, extended master secret, directional
AES128-GCM keys/fixed IVs and client/server Finished values. The profile requires
EMS; it does not silently fall back to the legacy master-secret construction.
The eventual handshake must negotiate this profile and authenticate the exchange.
Key agreement and negotiation are not implemented by this module.

record.zig handles DTLS1.2 headers, explicit epochs and48-bit record sequences.
It preserves datagram boundaries and returns one borrowed record plus its consumed
length, permitting bounded caller-controlled coalescing. Plaintext handshake
records may use the initial DTLS1.0 record version; encrypted records require
DTLS1.2. Ciphertexts use an eight-byte explicit nonce and sixteen-byte GCM tag.
The explicit receive nonce need not equal the header sequence: both are correctly
bound through nonce construction and authenticated associated data.

The receive window covers64sequence positions. Authentication must succeed before
the window or accepted count changes. Decryption uses a fixed temporary buffer;
failed authentication, capacity, framing and replay checks do not expose plaintext
or mutate caller output. A forged high sequence cannot slide the window. Keys
have an explicit2^24-record budget and clear invalidates further use. Each live
sender owns its counter and must not be copied/reinitialized with reused key/IV
material. The eventual association must enforce epoch transitions, handshake
completion before application delivery and bounded unauthenticated input handling.

fragments.zig reassembles four message sequence positions in fixed caller memory.
It accepts reordering, identical overlaps and retransmission with smaller fragment
sizes; contradictory overlaps or metadata reject before modifying an active slot.
Old and outside-window messages produce explicit dispositions. A peeked message
borrows workspace until release; input is rejected while that borrow is live.
The transcript hashes canonical unfragmented DTLS headers and complete bodies.
The future handshake controls message ordering and exclusion of the initial
ClientHello/HelloVerifyRequest when a cookie exchange occurs.

flight.zig retains handshake bodies and ChangeCipherSpec in a flat eight-item
flight. poll emits one fragment, preserving its cursor on insufficient output
capacity. A caller can retain the returned output under socket backpressure and
must wrap every emitted fragment in a fresh record before sending, including
retransmissions. The timer starts at1second and doubles to60seconds; retransmitted
peer flights are paced, share the16-retry bound and cannot extend the absolute
deadline. Partial incoming data does not reset that timer. The current deadline
bound is120seconds. Final-flight retention after a completed server handshake and
the full flight-state protocol still require the future association driver.

identity.zig creates a self-signed ECDSA P-256 certificate in fixed buffers from a
caller-supplied private32-byte random seed and validated wall-clock time. Production
callers must obtain that seed from a cryptographically secure source. The public
deterministic seed in dtls_identity_fixture.zig is exclusively a test fixture.
Validity is one day before creation through thirty days after creation, with
bounded UTC/GeneralizedTime encoding. Signing supports the SHA256 transcript hash.

Fingerprint parsing accepts only the SHA256 profile, exactly32colon-separated hex
bytes, and rejects malformed syntax or unsupported algorithms. Certificate
admission compares its full DER hash in constant time against the supplied trusted
fingerprint, then uses the existing bounded certificate/public-key parser. It
returns borrows into immutable caller DER. This is not CA/hostname trust or a
completed handshake: the signaling source of the expected fingerprint and proof
of the peer's private key must still be authenticated by the association.

## Resource boundaries

| Component | Bound or measured macOS arm64 layout |
| --- | --- |
| Record plaintext |16384bytes, plus13-byte header and24-byte encryption expansion |
| Sender/receiver state |32/48bytes |
| Reassembly state/workspace |64/147456bytes; four messages of32768bytes with bitmaps |
| Flight state/workspace |192/65536bytes; eight items |
| Identity state |1200bytes; certificate buffer1024bytes |
| Transcript |64messages,262144encoded bytes |
| PRF call | Secret256, label64, seed128, output256bytes maximum |

These are structure sizes and declared limits, not stack peak, RSS or measured
throughput. Workspaces are supplied at initialization and remain exclusive for
their owner's lifetime. Core modules allocate no heap memory or worker and use no
recursion. Cipher open additionally uses a16384-byte temporary stack buffer.
Actual association integration must account for all simultaneous workspaces and
stack use; no existing24-worker budget is expanded or newly qualified here.
Browser internal allocations remain outside Zig's resource guarantee.

## Executed evidence

verification/native-dtls preserves source snapshots, generated vectors, diagnostic
public identity data, logs and manifests. The targeted suite passes56tests in
Debug and ReleaseSafe:25DTLS tests, two aggregation tests and29inherited crypto
tests. The encrypted primitive integration test loses a record, retransmits the
flight at a smaller MTU, checks fresh record sequences and processes each logical
message exactly once. It uses supplied test keys; no network handshake is implied.

Node24.4.0/OpenSSL3.0.16 independently generates ten binary fixtures covering EMS,
both traffic directions, Finished values, canonical transcript hash and record
ciphertexts, including reordered, empty, non-header explicit nonce and maximum
48-bit sequence cases. Node also parses Zig's297-byte certificate, verifies its
self-signature and transcript signature, compares exact validity and fingerprint,
and rejects a modified signature. This is cryptographic/framing interoperation,
not independent DTLS endpoint or browser DataChannel interoperation.

Separate bounded fuzz campaigns pass10,087record executions/87unique and
10,447fragment executions/447unique. Coverage is219/9789and137/9391linked regions
respectively, scoped to their distinct instrumented binaries. It is not global
engine coverage. The first filtered build selected zero tests because imports
were only inside a filtered aggregation test; explicit comptime imports corrected
discovery, and the subsequent logs identify one actual fuzz test per campaign.
The initial direct identity compile failed outside its module root; the dedicated
root fixed that. Both initial logs remain and are not counted as passing checks.

Format and default build pass. The full Zig graph passes21/21steps with1928/1933
tests passing and5skipped. Skip identities/reasons are not present in its summary;
those five are not counted as executed successes. The graph qualifies its compiled
snapshot; full-source-start.tar.gz and the DTLS source manifest preserve the
capture boundary. A concurrent optional SHA1 benchmark target was added to
build.zig after that capture; it is preserved and was not run here. Targeted tests
do not substitute for the full graph. No SDK/browser source was changed in this
checkpoint. No installed addon was rebuilt and no benchmark report was modified.
No correctness/fuzz timings are reported as performance comparisons.

Reproduce from the repository root:

```sh
zig build test-dtls -j1
zig build test-dtls -Doptimize=ReleaseSafe -j1
zig build test-dtls -Ddtls-filter='DTLS records: fuzz' --fuzz=10000 -j1
zig build test-dtls -Ddtls-filter='DTLS fragments: fuzz' --fuzz=10000 -j1
zig build dtls-identity-fixture -j1 > /tmp/dtls-public-identity.json
node src/net/dtls/testing/check_identity.mjs /tmp/dtls-public-identity.json
```

## Remaining work

Implement DTLS ClientHello/HelloVerifyRequest and peer-flight parsing, negotiation,
ephemeral key agreement, Certificate/CertificateVerify/Finished verification,
fingerprint admission from real signaling, epoch/alert/close state and retransmission
integration with ICE consent and UDP. Verify a real independent DTLS endpoint and
browser handshake, including loss, cancellation and wrong fingerprints. Then
implement SCTP/DCEP and actual WebTorrent transfers. STUN gathering, TURN, production
SDP/tracker signaling and browser selection/priorities remain separately open.

References: [RFC6347](https://www.rfc-editor.org/rfc/rfc6347.html),
[RFC5246](https://www.rfc-editor.org/rfc/rfc5246.html),
[RFC5288](https://www.rfc-editor.org/rfc/rfc5288.html),
[RFC7627](https://www.rfc-editor.org/rfc/rfc7627.html),
[RFC8122](https://www.rfc-editor.org/rfc/rfc8122.html).

A subsequent [native client handshake checkpoint](native-dtls-client.md) completes
mutually authenticated DTLS1.2 against OpenSSL with exact encrypted payloads,
loss/reordering recovery and explicit rejection tests. It remains separate from
ICE/browser integration, the server role and SCTP/DCEP; this primitive checkpoint's
evidence is preserved unchanged.
