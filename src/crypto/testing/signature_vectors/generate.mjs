import {
    constants,
    createHash,
    generateKeyPairSync,
    sign,
    verify,
} from "node:crypto";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const directory = fileURLToPath(new URL(".", import.meta.url));
const message = Buffer.from("zigtorrent signature profile v1\u0000independent fixture");
const manifest = { node: process.version, message: "message.bin", files: {} };
function save(name, bytes) {
    writeFileSync(join(directory, name), bytes);
    manifest.files[name] = createHash("sha256").update(bytes).digest("hex");
}
function signed(name, hash, pair, options = {}) {
    const key = { key: pair.privateKey, ...options };
    const signature = sign(hash, message, key);
    if (!verify(hash, message, { key: pair.publicKey, ...options }, signature)) {
        throw new Error("FixtureVerificationFailed");
    }
    save(name, signature);
}
function public_parts(pair, name) {
    const jwk = pair.publicKey.export({ format: "jwk" });
    save(`${name}.pem`, pair.publicKey.export({ format: "pem", type: "spki" }));
    return jwk;
}
save("message.bin", message);
const ed = generateKeyPairSync("ed25519");
const ed_jwk = public_parts(ed, "ed25519");
save("ed25519.key", Buffer.from(ed_jwk.x, "base64url"));
signed("ed25519.sig", null, ed);
for (const [name, curve, hash] of [
    ["p256", "prime256v1", "sha256"],
    ["p384", "secp384r1", "sha384"],
]) {
    const pair = generateKeyPairSync("ec", { namedCurve: curve });
    const jwk = public_parts(pair, name);
    save(`${name}.key`, Buffer.concat([
        Buffer.from([4]),
        Buffer.from(jwk.x, "base64url"),
        Buffer.from(jwk.y, "base64url"),
    ]));
    signed(`${name}.sig`, hash, pair);
}
for (const bits of [2048, 3072, 4096]) {
    const name = `rsa${bits}`;
    const pair = generateKeyPairSync("rsa", { modulusLength: bits, publicExponent: 65537 });
    const jwk = public_parts(pair, name);
    save(`${name}.modulus`, Buffer.from(jwk.n, "base64url"));
    save(`${name}.exponent`, Buffer.from(jwk.e, "base64url"));
    for (const [hash, saltLength] of [["sha256", 32], ["sha384", 48], ["sha512", 64]]) {
        signed(`${name}.pkcs1.${hash}.sig`, hash, pair, {
            padding: constants.RSA_PKCS1_PADDING,
        });
        signed(`${name}.pss.${hash}.sig`, hash, pair, {
            padding: constants.RSA_PKCS1_PSS_PADDING,
            saltLength,
        });
    }
}
writeFileSync(join(directory, "manifest.json"), `${JSON.stringify(manifest, null, 2)}\n`);
