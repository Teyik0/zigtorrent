# Signature fixtures

`generate.mjs` generated these public keys and signatures using Node.js v24.4.0,
with the built-in `node:crypto` module. Private keys were never written to disk.
Generation is deliberately nondeterministic; committed fixture bytes and their
SHA256 values in `manifest.json` freeze the test inputs.

Run `node src/crypto/testing/signature_vectors/verify.mjs` from the repository to
check the manifest and verify all 21 signatures with the installed OpenSSL CLI.
The initial independent verification used OpenSSL 4.1.0, 23 Oct 2026.
Node and OpenSSL are offline test tools, not production dependencies.

The shared message includes an embedded zero byte. Fixtures cover Ed25519,
ECDSA P-256/SHA256 and P-384/SHA384, and RSA 2048/3072/4096 with PKCS1-v1_5
and PSS for SHA256/SHA384/SHA512. PSS uses MGF1 with the same hash and a salt
exactly as long as the digest. ECDSA signatures use canonical ASN.1 DER encoding;
the verifier additionally requires nonzero scalars strictly below the curve order.

The production verifier accepts borrowed raw Ed25519 keys, uncompressed SEC1
ECDSA keys, and unsigned canonical big-endian RSA modulus/exponent components.
RSA moduli must have exactly 2048, 3072, or 4096 bits; exponents are odd values
from 3 through 2^32-1 in at most four bytes. Messages are limited to 16384 bytes.
It does not parse certificates, select TLS signature schemes, validate trust
chains, implement general RSA-PSS parameter negotiation, or enable public HTTPS.

Primary specifications: [RFC8032](https://www.rfc-editor.org/rfc/rfc8032.html),
[RFC5480](https://www.rfc-editor.org/rfc/rfc5480.html),
[RFC5758](https://www.rfc-editor.org/rfc/rfc5758.html), and
[RFC8017](https://www.rfc-editor.org/rfc/rfc8017.html).
