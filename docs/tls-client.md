# Restricted native TLS 1.3 transport

The native TLS client retrieves authenticated HTTPS responses with an explicit
DER trust root:

```text
zig build run -- tls-get https://127.0.0.1:8443/probe root.der 3000
```

Successful stdout contains the raw HTTP body. No HTTP request is sent until the
certificate chain, CertificateVerify and Finished pass. The same transport serves
native Engine/SDK HTTPS tracker discovery and download/seeding lifecycle when
`tls_root_der` is supplied. Missing explicit trust is rejected; there is no
platform-root lookup, validation bypass or plaintext fallback.

## Negotiation and authentication

The client offers TLS 1.3, `TLS_AES_128_GCM_SHA256` and X25519. Its six offered
CertificateVerify schemes are:

| Scheme | Leaf key |
| --- | --- |
| `ed25519` (`0x0807`) | Ed25519 |
| `ecdsa_secp256r1_sha256` (`0x0403`) | P-256 |
| `ecdsa_secp384r1_sha384` (`0x0503`) | P-384 |
| `rsa_pss_rsae_sha256` (`0x0804`) | RSA 2048/3072/4096 |
| `rsa_pss_rsae_sha384` (`0x0805`) | RSA 2048/3072/4096 |
| `rsa_pss_rsae_sha512` (`0x0806`) | RSA 2048/3072/4096 |

The separate certificate-signature list offers Ed25519, ECDSA/SHA256 or SHA384,
and RSA PKCS1/SHA256, SHA384 or SHA512. A certificate's ECDSA hash is independent
of its issuer's curve; CertificateVerify is curve-bound. For example, a P-256
certificate signed with SHA384 still uses P-256/SHA256 for CertificateVerify.
PKCS1 signatures are accepted in X.509 but not TLS CertificateVerify. PSS-RSAE is
accepted in CertificateVerify, not as an X.509 certificate-signature profile.
The [eleven primitives](signature-verification.md) and
[certificate policy](certificate-validation.md) describe these separate choices.
See [RFC8446 §4.2.3](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.3)
and [§4.4.3](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.3).

DNS SNI is omitted for numeric IP references. ALPN offers `http/1.1`; a server may
select that protocol or omit ALPN. Unsupported version/cipher/group, unoffered or
key-incompatible signatures, HelloRetryRequest, PSK, early data, client
authentication and unsolicited Certificate-entry extensions fail explicitly.
There is no TLS 1.2 retry. Adding signature families does not add a public trust
store or relax SAN, time, CA, KU, EKU or path-length constraints.

The transcript includes encoded handshake messages, excluding TLS record headers
and compatibility ChangeCipherSpec. The server's CertificateVerify context and
Finished MAC must authenticate before application keys are derived and the
client Finished is sent. Leaf keys borrow the retained certificate DER pool,
separate from handshake scratch. Ephemeral/shared and retained secret storage is
cleared on teardown; this is not a formal erasure guarantee for compiler
temporaries. The production client has no key-log or secret-export interface.

## Records and bounded state

AES-GCM authenticates the full record header. Nonces combine the traffic IV and
per-direction sequence. Authentication/capacity failures preserve caller output
and sequence. Records reject sequence exhaustion and apply a conservative
`2^24`-record per-key cap. Inner padding and content type are checked after
authentication. RFC8448 fixtures exercise the KDF, Finished, traffic keys/IVs and
record bytes independently of a live server.

Inbound traffic is capped at 8192 records and 4 MiB including headers. One
absolute deadline covers connect, handshake and application I/O; fragments do not
renew it. Iterative handshake assembly uses 132096 bytes. The certificate pool
holds at most eight 16384-byte DER certificates, and a CertificateVerify signature
is at most 512 bytes. Only two compatibility ChangeCipherSpec records are accepted
before handshake completion.

Post-handshake tickets are syntax/size checked and discarded, without resumption
or 0-RTT. Post-handshake messages are capped at 16, KeyUpdates at 8. A requested
KeyUpdate response is sent under the old send keys before switching epochs.
Receive-epoch and exhaustion paths have unit coverage; independent network
coverage of the requested-response path remains open. Handshake fragments cannot
interleave with application data or cross a key-epoch boundary.

Only authenticated `close_notify` produces clean TLS EOF. Raw TCP EOF is a
truncation error, so an HTTP close-delimited body cannot succeed after unauthenticated
closure. A fixed-length/chunked body may finish once its complete authenticated
HTTP frame is validated. The CLI buffers the response before stdout and attempts
a bounded `close_notify` before closing its socket.

## Memory and platform boundary

Buffers are caller-owned/preallocated. The CLI reserves its fixed workspaces
before DNS or network activity. The recorded Zig 0.17.0 macOS aarch64 audit gives:

| Structure | Bytes |
| --- | ---: |
| TLS Workspace, including certificate pool and chain Workspace | 315624 |
| TLS Connection | 704 |
| Chain Workspace, already included | 1408 |
| HTTP tracker Workspace, including one TLS Workspace | 503592 |
| Entire native Engine, including its reserved slots and runtime | 29764800 |

These overlapping rows are not additive and are not RSS or allocation traces.
Record seal/open also use fixed stack scratch of 16385/16624 bytes. Trust input
has its own 16384-byte buffer per transfer; bindings and JS have separate budgets
in [the native SDK budget](native-sdk-engine.md). Kernel sockets, runtime stacks,
fixture-server allocations and browser TLS are outside these structure sizes.
The client does not claim control over the browser's trust store or allocations.

## SDK trust and recorded tests

Native options expose `tls_root_der?: Uint8Array` where HTTPS tracker use is
supported. One DER root of at most 16384 bytes is copied before the start result;
shared/detached inputs are rejected. Later JS mutation cannot change the running
transfer's trust. Trust persists across pause/resume and final announcements.
A tracker failure may select another explicitly configured source without
changing its scheme or disabling certificate checks.

Earlier deterministic Ed25519 integration fixtures cover HTTP fixed/chunked/EOF
framing, fragmentation, wrong trust/identity, expiration/non-CA chains, abrupt or
plaintext peers, TLS 1.2/cipher rejection and closure truncation. The
[independent mixed-profile corpus](../src/crypto/testing/tls_profiles/README.md)
adds twelve OpenSSL 3.6.2 profiles, including both EC cross-hash combinations and
mixed Ed/EC/RSA chains. The recorded targeted SDK run passed 60 cases under Node
and 60 under Bun: twelve 40001-byte downloads and 48 rejections per runtime.

Successful cases check started/completed/stopped, stable tracker/peer identity,
byte counters and final disk contents. Wrong root, wrong SAN, bad X.509 signature
and corrupted CertificateVerify require zero HTTP requests and no output file.
The CertificateVerify fixture mutates one signature bit and re-encrypts the test
server's record with valid AES-GCM; the required failure is specifically
`CertificateSignatureInvalid`, not Finished failure or EOF. Test keys are public
fixtures; production key logging is not enabled. A mismatched server private key
is rejected separately by Node/OpenSSL and is not claimed as a network SDK test.

These are recorded targeted results, not a claim that every repository check was
rerun for this documentation change. They do not establish general TLS/PKI
compliance, performance gains or Tofu replacement readiness.

## CLI and remaining scope

```text
zig-out/bin/zigtorrent magnet-tls <magnet> <output> <root.der> [timeout-ms] [dns-ip:port]
zig-out/bin/zigtorrent magnet-tls-resume <magnet> <output> <root.der> [timeout-ms] [dns-ip:port]
zig-out/bin/zigtorrent seed-tls <torrent> <listen-ip:port> <source-path> <root.der> [timeout-ms]
```

Root-file reads use a 16385-byte fixed buffer and reject empty, malformed,
oversized and directory inputs. Existing CLI argument contracts are retained.
An already verified resume sends started/stopped without falsely sending
completed when it wrote no new payload.

System trust stores, general bundles, revocation/CRL/OCSP/AIA, name/policy-constraint
processing, alternative path building, other signature/key profiles, TLS 1.2,
HRR, resumption, 0-RTT, client certificates and an independent security audit
remain outside this profile. Native HTTPS requires explicit trust throughout.

Primary sources: [RFC8446](https://www.rfc-editor.org/rfc/rfc8446.html),
[RFC8448](https://www.rfc-editor.org/rfc/rfc8448.html),
[RFC5280](https://www.rfc-editor.org/rfc/rfc5280.html),
[RFC9525](https://www.rfc-editor.org/rfc/rfc9525.html), and the
[Zig cryptographic source boundary](signature-verification.md#evidence-and-source-boundary).

The separate `tls-get-pem` probe accepts an explicitly selected, bounded PEM
bundle through the [PEM decoder](pem-trust.md). It validates every root before
network activity; it does not select an OS store, filter unsupported roots or
change the tracker/SDK single-DER option.

The Engine total above includes the current fixed DHT listener reservation.
The prior TLS-only Engine budget is preserved in [progress](progress.md);
see [listener ownership and limits](native-dht-listener.md).
