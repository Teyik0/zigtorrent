import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { Client, hashes, root } from "./large_v2_client.ts";
import { block_bytes, digest } from "./large_v2_fixture.ts";
import { finish, type Remote, remote } from "./large_v2_remote.ts";
import { stop } from "./v2_peer_fixture.ts";

async function download(
    client: Client,
    peer: Remote,
    index: number,
    valid: boolean
): Promise<Buffer> {
    const source = peer.data.trees[index];
    assert(source);
    const leaves = Buffer.alloc(source.width * 32);
    const sha1 = createHash("sha1");
    for (let start = 0; start < source.length; start += block_bytes * 8) {
        const waiting = new Map<number, Buffer | null>();
        for (
            let begin = start;
            begin < Math.min(source.length, start + block_bytes * 8);
            begin += block_bytes
        ) {
            const request = Buffer.alloc(13);
            request[0] = 6;
            request.writeUInt32BE(index, 1);
            request.writeUInt32BE(begin, 5);
            request.writeUInt32BE(Math.min(block_bytes, source.length - begin), 9);
            waiting.set(begin, null);
            client.send(request);
        }
        for (let count = 0; count < waiting.size; count += 1) {
            const payload = await client.message();
            assert.equal(payload[0], 7);
            assert.equal(payload.readUInt32BE(1), index);
            const begin = payload.readUInt32BE(5);
            assert(waiting.has(begin) && waiting.get(begin) === null);
            const bytes = payload.subarray(9);
            assert.equal(bytes.length, Math.min(block_bytes, source.length - begin));
            digest(bytes).copy(leaves, (begin / block_bytes) * 32);
            waiting.set(begin, bytes);
        }
        for (const bytes of waiting.values()) {
            assert(bytes);
            sha1.update(bytes);
        }
    }
    const actual = root(leaves);
    if (valid) {
        assert.deepEqual(actual, source.root);
    } else {
        assert.notDeepEqual(actual, source.root);
    }
    if (peer.hybrid && index === 0) {
        const zeros = Buffer.alloc(block_bytes);
        for (let count = 0; count < 3; count += 1) {
            sha1.update(zeros);
        }
    }
    return sha1.digest();
}
async function smoke(size: number, hybrid: boolean, mode: string): Promise<void> {
    const peer = await remote(size, hybrid, mode);
    const client = new Client(peer.address);
    try {
        await client.hello(peer);
        const v1 = [
            await download(client, peer, 0, mode !== "corrupt"),
            await download(client, peer, 1, true),
        ];
        if (hybrid && mode !== "corrupt") {
            const prefix = Buffer.from("6:pieces40:");
            const begin = peer.data.info.lastIndexOf(prefix) + prefix.length;
            const encoded = peer.data.info.subarray(begin, begin + 40);
            if (mode === "bad_sha1") {
                assert.notDeepEqual(v1[0], encoded.subarray(0, 20));
                assert.deepEqual(v1[1], encoded.subarray(20));
            } else {
                assert.deepEqual(Buffer.concat(v1), encoded);
            }
        }
        const [source] = peer.data.trees;
        const length = Math.min(512, source.width / 4);
        for (let index = 0; index < source.width; index += length) {
            await hashes(client, source, 0, index, length, mode !== "bad_proof");
        }
        await hashes(client, source, 1, 2, 2, mode !== "bad_proof");
        await hashes(client, peer.data.trees[1], 0, 0, 2, mode !== "bad_proof");
        await hashes(client, peer.data.trees[1], 0, 2, 2, mode !== "bad_proof");
        await client.close();
        await finish(peer);
        const stats = JSON.parse(await readFile(join(peer.directory, "peer.stats"), "utf8"));
        assert.equal(stats.payload_bytes, peer.data.total_bytes);
        assert.equal(stats.rejected, 0);
        assert(stats.queue_max <= 8 && stats.reversed > 0);
        const route = hybrid ? "hybrid" : "pure";
        const payload = `${stats.payload_bytes} bytes, ${stats.hashes} hash responses`;
        process.stdout.write(
            `large v2 smoke ${size}MiB ${route} ${mode}: ${payload}, queue${stats.queue_max}\n`
        );
    } finally {
        await client.close();
        await stop(peer);
    }
}
const selected = process.argv.find((value) => value.startsWith("--case="))?.slice(7);
assert(!selected || selected === "pure" || selected === "hybrid");
const mode = process.argv.find((value) => value.startsWith("--mode="))?.slice(7) ?? "exact";
assert(["exact", "bad_sha1", "corrupt", "bad_proof"].includes(mode));
assert(mode !== "bad_sha1" || selected === "hybrid");
const size = Number(process.argv.find((value) => value.startsWith("--size="))?.slice(7) ?? 4);
for (const hybrid of [false, true].filter(
    (value) => !selected || value === (selected === "hybrid")
)) {
    await smoke(size, hybrid, mode);
}
