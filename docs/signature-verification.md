# Bounded signature verification

[`src/crypto/signature.zig`](../src/crypto/signature.zig) verifies signatures using
Zig 0.17.0 standard cryptographic primitives. Its API accepts borrowed keys,
message bytes and signature bytes; it does not allocate, parse a certificate,
select a trust anchor or authorize a TLS peer. Those decisions belong to the
[certificate validator](certificate-validation.md) and [TLS client](tls-client.md).

## Eleven primitives and their callers

| `signature.Algorithm` | Public key | X.509 signature | TLS 1.3 CertificateVerify |
| --- | --- | --- | --- |
| `ed25519` | Ed25519 | Yes | `ed25519`, `0x0807` |
| `ecdsa_p256_sha256` | P-256 | ECDSA/SHA256 | `ecdsa_secp256r1_sha256`, `0x0403` |
| `ecdsa_p256_sha384` | P-256 | ECDSA/SHA384 | Not offered |
| `ecdsa_p384_sha256` | P-384 | ECDSA/SHA256 | Not offered |
| `ecdsa_p384_sha384` | P-384 | ECDSA/SHA384 | `ecdsa_secp384r1_sha384`, `0x0503` |
| `rsa_pkcs1_sha256` | RSA | PKCS1-v1_5/SHA256 | Not offered |
| `rsa_pkcs1_sha384` | RSA | PKCS1-v1_5/SHA384 | Not offered |
| `rsa_pkcs1_sha512` | RSA | PKCS1-v1_5/SHA512 | Not offered |
| `rsa_pss_rsae_sha256` | RSA | Not accepted by the certificate parser | `rsa_pss_rsae_sha256`, `0x0804` |
| `rsa_pss_rsae_sha384` | RSA | Not accepted by the certificate parser | `rsa_pss_rsae_sha384`, `0x0805` |
| `rsa_pss_rsae_sha512` | RSA | Not accepted by the certificate parser | `rsa_pss_rsae_sha512`, `0x0806` |

An ECDSA certificate's signature OID selects its hash, while the issuer's SPKI
selects its curve. Consequently P-256/SHA384 and P-384/SHA256 certificates are
accepted. The leaf key need not belong to the same family as its issuer's key.
This separation follows [RFC5758 §3.2](https://www.rfc-editor.org/rfc/rfc5758.html#section-3.2)
and [RFC5480](https://www.rfc-editor.org/rfc/rfc5480.html).

TLS 1.3 CertificateVerify uses the narrower curve-bound schemes above. A P-256
leaf signed with ECDSA/SHA384 still authenticates its TLS handshake using
`ecdsa_secp256r1_sha256`. A RSA leaf may have a PKCS1-signed certificate, but its
TLS CertificateVerify must use one of the offered PSS-RSAE schemes. The client
advertises separate `signature_algorithms` and `signature_algorithms_cert` lists;
PKCS1 is in the certificate list only. See
[RFC8446 §4.2.3](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.3).

## Keys, encodings and limits

`Key` is a tagged union of borrowed raw Ed25519 bytes, uncompressed SEC1 P-256 or
P-384 bytes, or unsigned big-endian RSA modulus/exponent slices. `validate_key`
checks the same key profile used by `verify`. Inputs must remain immutable during
the call. A successful primitive verification returns no retained key or buffer.

| Input | Bound and validation |
| --- | --- |
| Message | At most 16384 bytes |
| Ed25519 key / signature | Exactly 32 / 64 bytes; canonical point and expected subgroup; strict signature verification |
| P-256 / P-384 key | Exactly 65 / 97 bytes, uncompressed SEC1, valid nonidentity point |
| ECDSA signature | Canonical DER sequence of two positive, nonzero integers below the curve order; at most 72 / 104 bytes |
| RSA modulus | Exactly 2048, 3072 or 4096 bits; unsigned canonical representation and odd modulus |
| RSA exponent | One to four bytes, no leading zero; odd integer from 3 through `2^32-1` |
| RSA signature | Exactly the modulus width: 256, 384 or 512 bytes |
| RSA-PSS | MGF1 uses the selected message hash; salt length equals that hash's digest length |

There is no caller-selected PSS salt/MGF profile, RSA-PSS SPKI support, SHA1,
DSA, Ed448, P-521, compressed EC key or signing/private-key API in this verifier.
ECDSA DER canonicality is not a claim of a unique low-S signature representation.

Primitive errors distinguish key/algorithm mismatch, invalid key or exponent,
unsupported RSA size, malformed signature encoding, signature mismatch and message
saturation. Certificate-chain callers retain explicit certificate error names;
TLS rejects an unoffered or key-incompatible CertificateVerify scheme with
`TlsUnsupportedNegotiation`. A mathematically invalid CertificateVerify produces
`CertificateSignatureInvalid`, before Finished or HTTP processing.

## Evidence and source boundary

The original [signature vectors](../src/crypto/testing/signature_vectors/README.md)
freeze 21 independently generated signatures: Ed25519, the two matching-hash EC
variants and six RSA variants at three modulus sizes. The additional two EC
cross-hash primitives are exercised by independently signed certificates in the
[twelve TLS profiles](../src/crypto/testing/tls_profiles/README.md), including mixed
Ed/EC/RSA chains. The profile tests also exercise the distinct CertificateVerify
selection. Unit tests cover hostile keys, DER integers, capacities, tampered
signatures and an actual 256 KiB worker stack. These are targeted results, not a
claim of a new complete repository test run or an independent security audit.

The implementation uses the toolchain's Ed25519/ECDSA primitives and
`std.crypto.Certificate.rsa` verification arithmetic. Certificate framing and path
policy remain our bounded readers. The inspected toolchain is Zig 0.17.0; the
[official ECDSA source](https://github.com/ziglang/zig/blob/master/lib/std/crypto/ecdsa.zig)
and [RSA source](https://github.com/ziglang/zig/blob/master/lib/std/crypto/Certificate.zig)
links are repository navigation, not fingerprints of that installed version.
Zig's standard library is MIT-licensed; no external production dependency or
copied TLS implementation is introduced.

Algorithm references: [RFC8032](https://www.rfc-editor.org/rfc/rfc8032.html),
[RFC8410](https://www.rfc-editor.org/rfc/rfc8410.html),
[RFC5480](https://www.rfc-editor.org/rfc/rfc5480.html),
[RFC5758](https://www.rfc-editor.org/rfc/rfc5758.html), and
[RFC8017](https://www.rfc-editor.org/rfc/rfc8017.html).
