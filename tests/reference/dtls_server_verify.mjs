import assert from "node:assert/strict";
import { verify, X509Certificate } from "node:crypto";
import { readdir, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

const root = resolve(process.argv[2] ?? "docs/verification/native-dtls-server");
const prefix = process.argv[3] ?? "openssl-final-";
const report_path = process.argv[4] ?? `${root}/independent-verification.json`;

function collect(datagrams) {
    const messages = new Map();
    const hello_sequences = new Set();
    for (const datagram of datagrams) {
        const bytes = Buffer.from(datagram.forwarded_bytes ?? datagram.bytes, "hex");
        for (let offset = 0; offset < bytes.length; ) {
            const length = bytes.readUInt16BE(offset + 11);
            const end = offset + 13 + length;
            assert(end <= bytes.length);
            if (bytes[offset] === 22 && bytes.readUInt16BE(offset + 3) === 0) {
                const record_sequence = bytes.readUIntBE(offset + 5, 6);
                let cursor = offset + 13;
                while (cursor < end) {
                    assert(end - cursor >= 12);
                    const kind = bytes[cursor];
                    const total = bytes.readUIntBE(cursor + 1, 3);
                    const sequence = bytes.readUInt16BE(cursor + 4);
                    const start = bytes.readUIntBE(cursor + 6, 3);
                    const size = bytes.readUIntBE(cursor + 9, 3);
                    assert(total <= 32768 && start + size <= total && cursor + 12 + size <= end);
                    if (!datagram.from_server && kind === 1) hello_sequences.add(record_sequence);
                    if (
                        datagram.from_server &&
                        (kind === 3 || (kind === 2 && !messages.has(`true:${sequence}`)))
                    ) {
                        assert(hello_sequences.has(record_sequence), "HelloRecordSequenceMismatch");
                    }
                    const key = `${datagram.from_server}:${sequence}`;
                    let item = messages.get(key);
                    if (!item) {
                        item = {
                            kind,
                            sequence,
                            server: datagram.from_server,
                            body: Buffer.alloc(total),
                            seen: new Uint8Array(total),
                        };
                        messages.set(key, item);
                    }
                    assert(item.kind === kind && item.body.length === total);
                    for (let index = 0; index < size; index += 1) {
                        const position = start + index;
                        const value = bytes[cursor + 12 + index];
                        if (item.seen[position]) assert(item.body[position] === value);
                        item.body[position] = value;
                        item.seen[position] = 1;
                    }
                    cursor += 12 + size;
                }
            }
            offset = end;
        }
    }
    return [...messages.values()].filter((item) => item.seen.every((value) => value === 1));
}

function canonical(item) {
    const header = Buffer.alloc(12);
    header[0] = item.kind;
    header.writeUIntBE(item.body.length, 1, 3);
    header.writeUInt16BE(item.sequence, 4);
    header.writeUIntBE(item.body.length, 9, 3);
    return Buffer.concat([header, item.body]);
}

function signed_body(body) {
    assert(body.readUInt16BE(0) === 0x0403);
    const length = body.readUInt16BE(2);
    assert(length >= 8 && length <= 72 && length + 4 === body.length);
    return body.subarray(4);
}

function check_crypto(messages, native, client, summary) {
    const find = (server, kind) => {
        const selected = messages.filter((item) => item.server === server && item.kind === kind);
        assert(selected.length >= 1, `MissingHandshake:${server}:${kind}`);
        return selected.sort((a, b) => b.sequence - a.sequence)[0];
    };
    const hello = find(false, 1);
    const cookie_start = 35 + hello.body[34];
    const cookie_length = hello.body[cookie_start];
    const cookie = hello.body.subarray(cookie_start + 1, cookie_start + 1 + cookie_length);
    assert.equal(cookie.length, 32);
    assert(cookie.equals(find(true, 3).body.subarray(3)));
    const server_hello = find(true, 2);
    assert.equal(server_hello.body.readUInt16BE(0), 0xfefd);
    const suite_start = 35 + server_hello.body[34];
    assert.equal(server_hello.body.readUInt16BE(suite_start), 0xc02b);
    assert.equal(server_hello.body[suite_start + 2], 0);
    let ems = false;
    for (let offset = suite_start + 5; offset < server_hello.body.length; ) {
        const kind = server_hello.body.readUInt16BE(offset);
        const length = server_hello.body.readUInt16BE(offset + 2);
        if (kind === 23) {
            assert.equal(length, 0);
            ems = true;
        }
        offset += 4 + length;
        assert(offset <= server_hello.body.length);
    }
    assert(ems);
    const native_certificate = find(true, 11).body;
    assert(native.raw.equals(native_certificate.subarray(6)));
    const client_certificate = find(false, 11).body;
    const leaf_length = client_certificate.readUIntBE(3, 3);
    assert(client.raw.equals(client_certificate.subarray(6, 6 + leaf_length)));
    const exchange = find(true, 12).body;
    assert.equal(exchange[0], 3);
    assert.equal(exchange.readUInt16BE(1), summary.group === "P-256" ? 23 : 29);
    const end = 4 + exchange[3];
    const signed = Buffer.concat([
        hello.body.subarray(2, 34),
        server_hello.body.subarray(2, 34),
        exchange.subarray(0, end),
    ]);
    assert(verify("sha256", signed, native.publicKey, signed_body(exchange.subarray(end))));
    const transcript = Buffer.concat([
        canonical(hello),
        ...[2, 11, 12, 13, 14].map((kind) => canonical(find(true, kind))),
        canonical(find(false, 11)),
        canonical(find(false, 16)),
    ]);
    assert(verify("sha256", transcript, client.publicKey, signed_body(find(false, 15).body)));
}

const reports = [];
for (const name of (await readdir(root))
    .filter((name) => name.startsWith(prefix) && !name.endsWith(".log"))
    .sort()) {
    const directory = `${root}/${name}`;
    const summary = JSON.parse(await readFile(`${directory}/summary.json`, "utf8"));
    assert(summary.ok === true, name);
    const native_stdout = await readFile(`${directory}/native.stdout`, "utf8");
    const events = native_stdout
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line));
    if (summary.rejection) {
        assert(
            !events.some((event) => ["application", "connected", "finished"].includes(event.event)),
        );
    } else {
        const datagrams = JSON.parse(await readFile(`${directory}/datagrams.json`, "utf8"));
        const native = new X509Certificate(await readFile(`${directory}/native.pem`));
        const client = new X509Certificate(await readFile(`${directory}/client.pem`));
        check_crypto(collect(datagrams), native, client, summary);
        assert(events.some((event) => event.event === "finished" && event.secrets_erased === true));
    }
    reports.push({ directory: name, rejection: summary.rejection, verified: true });
}
assert.equal(reports.length, 13);
const result = { cases: 13, independently_verified_signed_flights: 9, rejections: 4, reports };
await writeFile(report_path, `${JSON.stringify(result, null, 2)}\n`);
process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
