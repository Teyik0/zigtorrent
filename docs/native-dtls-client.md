# Native DTLS1.2 client handshake checkpoint

The native client completes a real, mutually authenticated DTLS1.2 handshake with
OpenSSL3.6.2 over loopback UDP, then exchanges exact encrypted application bytes.
This advances the earlier primitive checkpoint into an executable protocol client.
It is not an Engine WebRTC transport: ICE integration, the DTLS server role,
browser handshake, SCTP/DCEP and native WebTorrent transfers remain open.

## Implemented behavior

root.dtls.client exposes a pure caller-driven Client with caller-owned fixed
Workspace. Options require an immutable local identity, an already trusted peer
SHA256 fingerprint, a fresh random and private ephemeral seed, monotonic time,
a bounded timeout and MTU. Production entropy must come from a cryptographically
secure source. The client has no socket, allocator, thread or timer worker.

handshake.zig encodes ClientHello and validates HelloVerifyRequest, ServerHello,
certificate vectors, signed ServerKeyExchange and CertificateRequest. The profile
is DTLS1.2/ECDHE-ECDSA/AES128-GCM/SHA256 with EMS required, X25519 or P-256 key
agreement and P-256/SHA256 signatures. ALPN offers webrtc and accepts that selection
or its absence; no confidential-media promise or unsupported format is negotiated.
Unsupported versions, suites, algorithms and extensions fail explicitly.

Cookie exchange replaces the initial transcript, preserving canonical DTLS
message headers and the global deadline. The peer's leaf DER must match the
trusted fingerprint before its signing key is admitted. The owned copy of that
key survives reassembly-buffer reuse. ECDHE parameters are signed over both
randoms and the exact curve/public-key encoding; malformed/invalid peer points
and signatures reject. Domain-separated seeds derive ephemeral X25519/P-256 keys.

CertificateRequest is mandatory in this WebRTC-oriented client profile. The client
sends its certificate, ClientKeyExchange, CertificateVerify, ChangeCipherSpec and
Finished. EMS includes the transcript through ClientKeyExchange. Server Finished
is checked in constant time after authenticated epoch1 decoding and after the
client flight has been emitted. Only that verification enables application reads
and writes. Authenticated premature application records are discarded. Unknown
future epochs are discarded for retransmission rather than buffered without bound.

poll returns at most one complete output record. The caller sends it or retains
that output buffer before polling again. receive accepts a datagram suffix and
returns the consumed record length; its caller must bound coalesced-record loops.
Application bytes borrow workspace until release. Another receive returns InputBusy
while the borrow is live; an encrypted echo can use the borrow without copying.
close/cancel invalidate borrows. The caller must preserve initialized state and
exclusive workspace/identity lifetimes rather than mutating public fields.

Loss/reordering reuse the bounded reassembler and retained flight, with fresh
record sequences on retransmission and one absolute handshake deadline. Cipher
authentication and replay failures do not poison the session or expose plaintext.
Fatal handshake/identity/Finished failures, expiry and cancellation stop application
admission and clear stored secrets; subsequent cancellation preserves the first failure.
Connected sessions support encrypted close_notify and a reciprocal close response.
This is a full-close API, with no half-close or session resumption.

## Bounds and integration limits

Client measures944bytes and Workspace230576bytes on macOS arm64, excluding the
borrowed local identity, caller datagrams and temporary stack buffers. Workspace
is allocated once during diagnostic startup, with leak-checked startup allocation
in unit fixtures. No runtime heap allocation is added to the core. The diagnostic
uses the existing24-worker runtime and positive cases observe zero task-pool
acquisitions after startup and zero used slots at completion. These are not total
process allocation, peak-stack, RSS or performance guarantees.

The client accepts MTUs512..1200 and a handshake timeout up to120seconds. Outbound
application payload must fit the MTU after record expansion. There are at most64
outgoing handshake messages, four cookie exchanges,32fragments per input record
and8,388,608 input records per association, in addition to the primitive bounds.
The diagnostic limits total received datagrams to8192, records per datagram to32,
and uses one outer deadline. It checks the configured peer address before the
protocol client and binds loopback only. Resource saturation and aliases fail
explicitly. No torrent storage or BitTorrent protocol is connected to this diagnostic.

The caller still must route only the nominated ICE source, gate every DTLS output
on fresh ICE consent and wire cancellation/closure to the actual association.
Local fatal protocol errors currently terminate and erase state without generating
a fatal alert flight. Server-side handshake and final-flight retention, general
renegotiation/resumption, broader signature/suite profiles and public topology
qualification remain absent. No complete DTLS/WebRTC conformance is claimed.

## Executed independent scenarios

verification/native-dtls-client contains the final source snapshot, immutable
probe binary/hash, raw datagram traces, OpenSSL commands, certificates and logs.
Every reference server requires the actual native client certificate with
-Verify1/-verify_return_error and trusts that exact generated leaf. Native trusts
the separately generated reference server fingerprint. Both sides verify peer
possession of their private key; verification is not disabled to pass the tests.
Private PEM fixtures are ephemeral local test material, not production credentials.

| Final scenario | Executed result |
| --- | --- |
| IPv4/X25519 | Handshake, exact19/24-byte bidirectional payloads and client close |
| IPv4/P-256 | Same exact payloads and server-initiated reciprocal close |
| IPv6/X25519 | Same handshake, exact payloads and close |
| First client datagram lost | Retransmission completes and bytes match |
| Server Finished datagram lost | Full flight recovery completes and bytes match |
| Server Finished ciphertext corrupted | Authentication failure is discarded; fresh retransmission completes |
| Server flight datagrams reversed | Bounded reassembly/retransmission completes and bytes match |
| Wrong trusted fingerprint | Exact DtlsFingerprintMismatch; no connected event or application bytes |
| EMS disabled at the reference | Exact DtlsExtendedMasterSecretRequired; no connected event or application bytes |

Seven successful connections and two expected rejections pass on the archived
probe. The reference helper's zero exit for a negative scenario means it verified
the native nonzero exit and exact rejection, not that a handshake succeeded.
An additional zig build test-dtls-network execution verifies the build target uses
its emitted immutable binary. Each helper run owns a unique directory and closes
its native child, OpenSSL server and UDP proxy; explicit existing output directories
are rejected to preserve checkpoints.

The targeted Debug/ReleaseSafe suite passes64tests, including pre-Finished data
admission, authenticated incorrect Finished, borrow lifetime, exact capacity/errors,
timeout, cancellation and secret erasure. The wrong-Finished test is a deterministic
phase fixture with supplied test secrets; live negative ciphertext tests separately
exercise the actual independent endpoint. One targeted parser fuzz campaign passes
10024runs/24unique with96/9170linked regions; this is narrow parser coverage, not
whole-client or whole-engine fuzz qualification.

Two initial failures are preserved. Restricting the reference groups to X25519
alone caused OpenSSL to reject the client's P-256 signing certificate; allowing
X25519:P-256 preserves validation and selects X25519. The next run completed the
handshake/data but found the diagnostic polling after close; its loop now stops.
An initial Zig test used an invalid array-repetition expression and was corrected.
None of those failed runs is substituted for final qualification.

Format/default build pass. The full Zig graph passes21/21steps,1939/1944tests
with5skipped. Skip identities/reasons are absent from its summary and those five
are not counted as executed successes. This qualifies the compiled snapshot;
concurrent native work remains visible in source/artifact manifests. No SDK or
browser source, installed addon, Tofu binding or benchmark results were changed.
Concurrent native/benchmark build declarations remain preserved. Correctness runs
under compilation load supply no throughput or latency comparison.

## Reproduction

```sh
zig build test-dtls -j1
zig build test-dtls -Doptimize=ReleaseSafe -j1
zig build test-dtls-network -j1 -Ddtls-openssl=/absolute/path/to/openssl
zig build dtls-probe -j1 --prefix /tmp/zigtorrent-dtls-client
node tests/reference/dtls_client.mjs --probe=/tmp/zigtorrent-dtls-client/bin/dtls-probe
```

The Node helper uses the already installed OpenSSL reference only in tests, with
--openssl to override its local default. Optional --group=P-256, --family=ip6,
--close=server and --fault select the archived scenarios. No production dependency,
publication or service installation was added.

Next gates are native ICE/DTLS/browser authentication, the complementary server
role, SCTP/DCEP, reliable DataChannels and actual independent WebTorrent transfers.
The broader browser selection/priorities/sharing and TURN TCP/TLS work remains open.
Tofu's512KiB WebSocket-tracker RTC transfer is not satisfied by this diagnostic.

Protocol references: [RFC6347](https://www.rfc-editor.org/rfc/rfc6347.html),
[RFC7627](https://www.rfc-editor.org/rfc/rfc7627.html),
[RFC8422](https://www.rfc-editor.org/rfc/rfc8422.html) and
[RFC8833](https://www.rfc-editor.org/rfc/rfc8833.html).
