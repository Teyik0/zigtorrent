import assert from "node:assert/strict";
import { createHash, verify, X509Certificate } from "node:crypto";
import { readFile } from "node:fs/promises";

const file = process.argv[2];
assert(file, "IdentityFixturePathRequired");
const input = await readFile(file);
assert(input.length <= 4096, "IdentityFixtureLimit");
const fixture = JSON.parse(input.toString());
const raw = Buffer.from(fixture.certificate, "hex");
const certificate = new X509Certificate(raw);
assert.equal(certificate.publicKey.asymmetricKeyType, "ec");
assert.equal(certificate.publicKey.asymmetricKeyDetails.namedCurve, "prime256v1");
assert(certificate.checkIssued(certificate));
assert(certificate.verify(certificate.publicKey));
assert.equal(`sha-256 ${certificate.fingerprint256}`, fixture.fingerprint);
assert.equal(certificate.validFromDate.getTime() / 1000, 1793741712 - 86400);
assert.equal(certificate.validToDate.getTime() / 1000, 1793741712 + 2592000);
assert(verify("sha256", Buffer.from("transcript"), certificate.publicKey,
    Buffer.from(fixture.signature, "hex")));
const wrong = Buffer.from(fixture.signature, "hex");
wrong[wrong.length - 1] ^= 1;
assert(!verify("sha256", Buffer.from("transcript"), certificate.publicKey, wrong));
process.stdout.write(`${JSON.stringify({
    certificate_bytes: raw.length,
    certificate_sha256: createHash("sha256").update(raw).digest("hex"),
    fingerprint: fixture.fingerprint,
    node: process.version,
    openssl: process.versions.openssl,
    self_signature: true,
    transcript_signature: true,
    valid_from: certificate.validFromDate.toISOString(),
    valid_to: certificate.validToDate.toISOString(),
})}\n`);
