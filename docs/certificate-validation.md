# Bounded certificate validation for explicit-trust HTTPS

The native [TLS client](tls-client.md) validates an ordered X.509 v3 chain before
sending HTTP. Ed25519, ECDSA P-256/P-384 and RSA 2048/3072/4096 keys are supported,
including mixed-family chains. Trust is supplied explicitly; this remains a
restricted validator, not general public Web PKI or an independent security audit.

## Source and trust boundary

[`src/crypto/der.zig`](../src/crypto/der.zig) and
[`certificate.zig`](../src/crypto/certificate.zig) validate untrusted DER and schema
bounds before [signature verification](signature-verification.md).
[`chain.zig`](../src/crypto/chain.zig) applies authorization constraints, and
[`server_identity.zig`](../src/crypto/server_identity.zig) checks the reference name.
No system bundle, allocator, network retrieval or recursive path search is used.

The installed Zig 0.17.0 source was inspected directly. Its certificate
signature/date verifier does not supply all the CA/basic-constraints/path-length
policy enforced here. A retained unit test constructs a signed non-CA
intermediate whose links pass the standard signature/date verifier while our
chain policy rejects it. This is a source inspection and local test, not a
claimed network exploit against the standard TLS client.

Our production certificate parser does not invoke the standard certificate/DER
parser on untrusted certificates. It uses standard Ed25519, ECDSA and RSA
arithmetic behind independent bounded readers. The installed source fingerprints
remain:

| File relative to Zig `lib/std` | SHA256 |
| --- | --- |
| `crypto/tls/Client.zig` | c6fbf80138bcf5cf5e46090294e94159815e2e175df56256679ddec87cf64d2c |
| `crypto/Certificate.zig` | df5db175d5194c460bb1465817a046734b0420528c5cb9778442d8df71061918 |

These identify the inspected installation, not arbitrary future Zig sources.
The Zig standard library is MIT-licensed; no TLS implementation was copied or
external production dependency added.

## API, ownership and CLI

`certificate_chain.verify` takes caller-owned flat DER byte pools and `u32`
start/end spans, an ordered leaf-to-root chain, explicit roots, a reference name,
Unix seconds and a `Workspace`. It returns `Verified { public_key, chain_len,
anchor_index }`. `public_key` is now a tagged `signature.Key`: its raw Ed/EC or RSA
component slices borrow the leaf DER. It is not a copied 32-byte Ed25519 value.
Keep those caller bytes immutable for the entire use of the returned key;
reusing the parser Workspace does not invalidate the key by itself. The TLS
client retains certificate DER separately from its handshake-message scratch.

```text
zig build run -- verify-chain tracker.example 1800000000 root.der leaf.der intermediate.der
```

The CLI reads one explicit DER root and one to eight ordered chain files. It
checks file kinds and byte limits, reports successful verification, writes no
certificate/data files and performs no network operation. Its Unix time is an
explicit offline input. Native TLS instead supplies current real wall-clock
time, never a peer-selected timestamp.

The chain API allows up to 64 explicit roots, but the native HTTPS/SDK trust
option currently accepts one DER certificate, at most 16384 bytes. It is neither
a PEM bundle nor automatic platform trust. Root search parses each candidate
before issuer matching: a malformed or unsupported earlier candidate can abort
verification even if a later root would match. This strict behavior is retained
and tested; candidates are not silently skipped to broaden trust.

## Certificate algorithms

Supported SPKI encodings are parameter-free Ed25519, `id-ecPublicKey` with a
named P-256 or P-384 curve and an uncompressed point, and `rsaEncryption` with
NULL parameters and a positive modulus/exponent. Public points and RSA sizes and
exponents are checked. Inner and outer signature AlgorithmIdentifiers must match
exactly; mismatch is `CertificateAlgorithmMismatch`.

Certificate signatures accept Ed25519, ECDSA/SHA256 or SHA384, and RSA
PKCS1-v1_5/SHA256, SHA384 or SHA512. An ECDSA signature's hash comes from its OID;
the curve comes from the issuer's key. Both P-256/SHA384 and P-384/SHA256 work.
RSA-PSS certificate signatures and RSA-PSS SPKI are unsupported. Their absence
does not prohibit TLS CertificateVerify with PSS-RSAE using a validated
`rsaEncryption` leaf. See the [eleven-primitive table](signature-verification.md)
for the separate certificate and TLS profiles.

## Parsing and authorization constraints

Only X.509 v3 is accepted. Serial numbers are positive and at most 20 bytes.
Dates use UTC/Generalized seconds with Z, valid calendar dates and years at least
1970. Distinguished names support the parser's UTF8, PrintableString, IA5 and BMP
forms; issuer matching compares encoded DER exactly. There is no broader name
normalization, alternative-chain discovery or issuer reordering.

DER rejects indefinite/nonminimal lengths, overruns, trailing input, invalid
primitive encodings and SET ordering violations. Traversal uses a fixed explicit
stack. Extensions have unique OIDs and bounded counts. Basic constraints, KU,
EKU and SAN are parsed. Unknown critical extensions fail. Name constraints,
certificate policies, policy mappings, policy constraints and inhibit-any-policy
remain unsupported and rejected even when noncritical. Other noncritical
extensions may be ignored after structural validation; this does not implement
AIA retrieval or revocation.

Every presented certificate is time-checked. Issuers and anchors require
`basicConstraints.cA`. Present issuer KU must allow `keyCertSign`; present leaf KU
must allow `digitalSignature` and must not claim `keyCertSign`. Present EKU must
include `serverAuth`, including on issuers and anchors. Repeated certificates,
wrong issuer order and invalid signatures fail. Path length counts non-self-issued
CA certificates below the authority; a presented anchor is counted once. A peer
cannot create trust by sending its own root. Explicit anchors still undergo this
profile's time/CA/purpose/key checks.

Server identity uses DNS/IP SAN, without common-name fallback. DNS matches
case-insensitively, normalizes at most one final dot and accepts ASCII/punycode
input without Unicode IDNA conversion. A wildcard must occupy the complete
leftmost label and match one label. Numeric IPv4/IPv6 references require the
corresponding binary IP SAN. The complete SAN is validated before a match is
accepted, including later entries. Other GeneralName forms do not establish HTTPS
identity; structural parsing is not full x400/edi semantic validation.

## Budgets and recorded evidence

| Resource | Bound |
| --- | ---: |
| One DER certificate / signature | 16384 / 512 bytes |
| DER traversal depth / nodes per pass | 16 / 512 |
| Extensions / SAN entries | 32 / 64 |
| Identity SAN / reference name | 4096 / 253 bytes |
| Ordered chain / explicit roots | 8 / 64 certificates |
| Chain / root byte pools | 131072 / 1048576 bytes |
| Chain Workspace, Zig 0.17.0 macOS aarch64 audit | 1408 bytes |
| `Parsed` / `signature.Key` / `Verified`, same target | 176 / 40 / 48 bytes |
| Offline CLI raw input storage | 9 × 16385 = 147465 bytes |

Extension OCTET contents have their own bounded passes; the 512-node bound is
per pass, not an aggregate claim for every nested extension. DER/key slices are
borrowed, not copied into the chain Workspace. The latter is included in each
[TLS workspace](tls-client.md); it is not an additional uncounted reservation.

The original deterministic Zig Ed25519 tests retain CA/KU/EKU/path-length,
identity/time/trust, weak-key and malformed-input coverage. The independent
[OpenSSL profile corpus](../src/crypto/testing/tls_profiles/README.md) adds twelve
profiles with 36 valid DER certificates, mixed families and both EC cross-hash
combinations. Targeted chain tests passed 18/18 in Debug and ReleaseSafe,
including borrowed-key lifetime, corrupt leaf/issuer signatures, 64-root bounds
and an actual 256 KiB worker stack. Existing fuzz targets remain present; this
statement is not a claim of a new fuzz campaign or full repository test run.

## Remaining PKI work

There is no system trust store, general PEM/root bundle import, revocation,
CRL/OCSP/AIA retrieval, name/policy-constraint processing, arbitrary alternate
path building or general certificate-version support. Supporting these signature
families does not establish general PKI or TLS compliance. Native HTTPS works
only within the explicitly trusted [TLS profile](tls-client.md).

References: [RFC5280](https://www.rfc-editor.org/rfc/rfc5280.html),
[RFC9525](https://www.rfc-editor.org/rfc/rfc9525.html),
[RFC8410](https://www.rfc-editor.org/rfc/rfc8410.html),
[RFC5480](https://www.rfc-editor.org/rfc/rfc5480.html),
[RFC5758](https://www.rfc-editor.org/rfc/rfc5758.html), and
[RFC8446](https://www.rfc-editor.org/rfc/rfc8446.html).
