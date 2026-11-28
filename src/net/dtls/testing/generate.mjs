import assert from "node:assert/strict";
import { createCipheriv, createHash, createHmac } from "node:crypto";
import { writeFile } from "node:fs/promises";

const directory = new URL("./", import.meta.url);
const fixtures = [];

function hmac(secret, ...parts) {
    const hash = createHmac("sha256", secret);
    for (const part of parts) hash.update(part);
    return hash.digest();
}

function prf(secret, label, input, length) {
    const seed = Buffer.concat([Buffer.from(label), input]);
    const blocks = [];
    let a = hmac(secret, seed);
    for (let count = 0; count < length; count += 32) {
        blocks.push(hmac(secret, a, seed));
        a = hmac(secret, a);
    }
    return Buffer.concat(blocks).subarray(0, length);
}

function record({ key, iv, epoch, sequence, content, explicit }) {
    const header = Buffer.alloc(13);
    header[0] = 23;
    header.writeUInt16BE(0xfefd, 1);
    header.writeUInt16BE(epoch, 3);
    header.writeUIntBE(sequence, 5, 6);
    header.writeUInt16BE(content.length + 24, 11);
    const nonce = explicit ?? header.subarray(3, 11);
    const aad = Buffer.concat([header.subarray(3, 11), header.subarray(0, 3), Buffer.alloc(2)]);
    aad.writeUInt16BE(content.length, 11);
    const cipher = createCipheriv("aes-128-gcm", key, Buffer.concat([iv, nonce]));
    cipher.setAAD(aad);
    const encrypted = Buffer.concat([cipher.update(content), cipher.final()]);
    return Buffer.concat([header, nonce, encrypted, cipher.getAuthTag()]);
}

async function save(name, bytes) {
    await writeFile(new URL(name, directory), bytes);
    fixtures.push({
        bytes: bytes.length,
        name,
        sha256: createHash("sha256").update(bytes).digest("hex"),
    });
}

const shared = Buffer.from(Array.from({ length: 32 }, (_, index) => index));
const master = prf(shared, "extended master secret", Buffer.alloc(32, 0x44), 48);
const randoms = Buffer.concat([Buffer.alloc(32, 0x22), Buffer.alloc(32, 0x11)]);
const block = prf(master, "key expansion", randoms, 40);
await save("master.bin", master);
await save("key-block.bin", block);
await save("client-finished.bin", prf(master, "client finished", Buffer.alloc(32, 0x55), 12));
await save("server-finished.bin", prf(master, "server finished", Buffer.alloc(32, 0x55), 12));
const material = { iv: block.subarray(32, 36), key: block.subarray(0, 16) };
const canonical = Buffer.from("0b00000800070000000000086162636465666768", "hex");
await save("transcript.bin", createHash("sha256").update(canonical).digest());
for (const [name, sequence, content, explicit] of [
    ["record-first.bin", 0, Buffer.from("verified channel bytes")],
    ["record-later.bin", 67, Buffer.from("later")],
    ["record-reordered.bin", 66, Buffer.alloc(0)],
    [
        "record-explicit.bin", 68,
        Buffer.from("external nonce"), Buffer.from("f0f1f2f3f4f5f6f7", "hex"),
    ],
    ["record-highest.bin", 2 ** 48 - 1, Buffer.from("last sequence")],
]) {
    await save(name, record({ ...material, content, epoch: 1, explicit, sequence }));
}
assert.notDeepEqual(master.subarray(0, 32), block.subarray(0, 32));
await writeFile(new URL("manifest.json", directory), `${JSON.stringify({
    fixture: "DTLS1.2 AES128GCM SHA256 EMS independent Node crypto reference",
    fixtures,
    node: process.version,
    openssl: process.versions.openssl,
}, null, 2)}\n`);
process.stdout.write(`${JSON.stringify(fixtures)}\n`);
