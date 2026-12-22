import assert from "node:assert/strict";
import { open } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { Client, hashes } from "./large_v2_client.ts";
import { block_bytes, fill } from "./large_v2_fixture.ts";
import type { Remote } from "./large_v2_remote.ts";
import { unwrap } from "./unwrap.ts";

async function ready(engine: Engine, handle: number): Promise<string> {
    for (const end = performance.now() + settle_ms; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.code ?? "LargeV2SeedFailed");
        if (snapshot.listening && snapshot.bound_address) {
            return snapshot.bound_address;
        }
        await delay(5);
    }
    throw new Error("LargeV2SeedReadyDeadline");
}
function expected(bytes: Buffer, offset: number): void {
    const reference = Buffer.alloc(bytes.length);
    fill(reference, offset);
    assert.deepEqual(bytes, reference);
}
async function counters(
    engine: Engine,
    handle: number,
    bytes: bigint,
    failure: boolean,
    timing?: { started_ms: number; poison_ms: number; eof_ms: number }
): Promise<void> {
    for (const end = performance.now() + 1000; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (
            snapshot.uploaded_bytes === bytes &&
            (!failure || snapshot.error?.code === "HashMismatch")
        ) {
            return;
        }
        await delay(5);
    }
    const snapshot = unwrap(await engine.snapshot(handle));
    process.stderr.write(
        `${JSON.stringify({
            active_connections: snapshot.active_connections,
            eof_after_ms: timing ? timing.eof_ms - timing.started_ms : null,
            error: snapshot.error?.code ?? null,
            peer_errors: snapshot.peer_errors,
            phase: snapshot.phase,
            poison_after_ms: timing ? timing.poison_ms - timing.started_ms : null,
            state: snapshot.state,
            uploaded: snapshot.uploaded_bytes.toString(),
        })}\n`
    );
    assert.equal(snapshot.uploaded_bytes, bytes);
    if (failure) {
        assert.equal(snapshot.error?.code, "HashMismatch");
    }
}
async function proofs(client: Client, peer: Remote): Promise<void> {
    const [a, c] = peer.data.trees;
    const unknown = Buffer.alloc(49, 0);
    unknown[0] = 21;
    unknown.fill(122, 1, 33);
    unknown.writeUInt32BE(2, 41);
    unknown.writeUInt32BE(a.depth - 1, 45);
    client.send(unknown);
    assert.deepEqual(
        await client.message(),
        Buffer.concat([Buffer.from([23]), unknown.subarray(1)])
    );
    const length = Math.min(512, a.width / 4);
    for (let index = 0; index < a.width; index += length) {
        await hashes(client, a, 0, index, length, true);
    }
    await hashes(client, a, 1, 2, 2, true);
    await hashes(client, c, 0, 2, 2, true);
}
async function data(client: Client, peer: Remote): Promise<void> {
    const [a, c] = peer.data.trees;
    expected(await client.block(0, 0, block_bytes), 0);
    await hashes(client, a, 0, 0, 2, true);
    expected(await client.block(1, 0, block_bytes), c.offset);
    expected(await client.block(0, a.length - block_bytes, block_bytes), a.length - block_bytes);
    expected(await client.block(1, block_bytes, block_bytes), c.offset + block_bytes);
}
async function corruption(
    engine: Engine,
    handle: number,
    client: Client,
    peer: Remote
): Promise<void> {
    const [a, c] = peer.data.trees;
    expected(await client.block(0, 0, block_bytes), 0);
    expected(await client.block(1, 0, block_bytes), c.offset);
    await counters(engine, handle, BigInt(block_bytes * 6), false);
    const file = await open(join(peer.directory, "download/a"), "r+");
    const original = Buffer.alloc(1);
    let poisoned = false;
    try {
        assert.equal((await file.read(original, 0, 1, a.length - 1)).bytesRead, 1);
        const poison = Buffer.from([(original.readUInt8(0) + 1) % 256]);
        assert.equal((await file.write(poison, 0, 1, a.length - 1)).bytesWritten, 1);
        poisoned = true;
        const timing = { eof_ms: 0, poison_ms: performance.now(), started_ms: client.started_ms };
        let uploaded = BigInt(block_bytes * 6);
        let { frames } = client;
        let failed = false;
        try {
            await hashes(client, a, 0, 0, 2, true);
            ({ frames } = client);
            expected(
                await client.block(0, a.length - block_bytes, block_bytes),
                a.length - block_bytes
            );
            uploaded += BigInt(block_bytes);
        } catch (cause) {
            if (!(cause instanceof Error) || cause.message !== "EndOfStream") {
                throw cause;
            }
            assert.equal(client.pending.length, 0);
            assert.equal(client.frames, frames);
            failed = true;
            timing.eof_ms = performance.now();
        }
        await counters(engine, handle, uploaded, failed, timing);
    } finally {
        try {
            if (poisoned) {
                assert.equal((await file.write(original, 0, 1, a.length - 1)).bytesWritten, 1);
            }
        } finally {
            await file.close();
        }
    }
}
async function idle(engine: Engine, handle: number): Promise<void> {
    for (const end = performance.now() + 1000; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.code ?? "LargeSeedFailed");
        if (snapshot.active_connections === 0) {
            return;
        }
        await delay(5);
    }
    throw new Error("LargeV2SeedIdleDeadline");
}
async function connect(
    engine: Engine,
    handle: number,
    peer: Remote,
    timeout_ms: number
): Promise<Client> {
    const client = new Client(await ready(engine, handle), { timeout_ms });
    try {
        await client.hello_seed(peer.data.hash);
        return client;
    } catch (cause) {
        await client.close();
        throw cause;
    }
}
export type SeedTimings = {
    peer_timeout_ms: number;
    proofs_ms: number;
    data_ms: number;
    corruption_ms: number;
};
export async function seed(engine: Engine, peer: Remote): Promise<Readonly<SeedTimings>> {
    const timeout_ms = peer.data.piece_bytes === 64 * 1024 * 1024 ? 10_000 : 3000;
    const timings: SeedTimings = {
        corruption_ms: 0,
        data_ms: 0,
        peer_timeout_ms: timeout_ms,
        proofs_ms: 0,
    };
    const handle = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            peer_timeout_ms: timeout_ms,
            source_path: join(peer.directory, "download"),
            torrent: new Uint8Array(peer.data.torrent),
        })
    );
    let client: Client | undefined;
    try {
        client = await connect(engine, handle, peer, timeout_ms);
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.piece_length_bytes, BigInt(peer.data.piece_bytes));
        assert.equal(metadata.info_hash, peer.data.hash.toString("hex"));
        await proofs(client, peer);
        await counters(engine, handle, 0n, false);
        timings.proofs_ms = Math.round(performance.now() - client.started_ms);
        await client.close();
        await idle(engine, handle);
        client = await connect(engine, handle, peer, timeout_ms);
        await data(client, peer);
        await counters(engine, handle, BigInt(block_bytes * 4), false);
        timings.data_ms = Math.round(performance.now() - client.started_ms);
        await client.close();
        await idle(engine, handle);
        client = await connect(engine, handle, peer, timeout_ms);
        await corruption(engine, handle, client, peer);
        timings.corruption_ms = Math.round(performance.now() - client.started_ms);
        return timings;
    } finally {
        await client?.close();
        unwrap(await engine.remove(handle));
    }
}
