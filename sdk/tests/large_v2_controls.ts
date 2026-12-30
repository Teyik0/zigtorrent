import assert from "node:assert/strict";
import { open, readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { block_bytes, fill } from "./large_v2_fixture.ts";
import type { Remote } from "./large_v2_remote.ts";
import { unwrap } from "./unwrap.ts";
import { assert_running } from "./v2_peer_fixture.ts";

async function gate(
    engine: Engine,
    handle: number,
    peer: Remote,
    verified_bytes = 0n
): Promise<void> {
    for (const end = performance.now() + 6000; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.code ?? "LargeV2GateFailed");
        const gated = await stat(join(peer.directory, "peer.gated")).catch(() => null);
        if (gated && snapshot.verified_bytes >= verified_bytes) {
            return;
        }
        await assert_running(peer);
        await delay(5);
    }
    throw new Error("LargeV2GateDeadline");
}
async function disconnected(peer: Remote): Promise<void> {
    for (const end = performance.now() + 1000; performance.now() < end; ) {
        const bytes = await readFile(join(peer.directory, "peer.stats"), "utf8").catch(
            (cause: NodeJS.ErrnoException) => {
                if (cause.code === "ENOENT") {
                    return null;
                }
                throw cause;
            }
        );
        if (bytes && JSON.parse(bytes).active_connections === 0) {
            return;
        }
        await assert_running(peer);
        await delay(5);
    }
    throw new Error("LargeV2PauseDisconnectDeadline");
}
export async function before_data(engine: Engine, handle: number, peer: Remote): Promise<void> {
    await gate(engine, handle, peer);
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.verified_bytes, 0n);
    assert.equal(snapshot.written_bytes, 0n);
    assert.equal(
        (await engine.read(handle, { file_index: 0, length_bytes: 16, offset_bytes: 0n })).error
            ?.code,
        "RangeNotReady"
    );
    peer.child.stdin?.write("release\n");
}
export async function pause(engine: Engine, handle: number, peer: Remote): Promise<void> {
    const first_file_bytes = BigInt(peer.data.trees[0].length);
    await gate(engine, handle, peer, first_file_bytes);
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.state, "running");
    assert.equal(snapshot.verified_bytes, first_file_bytes);
    const range = { file_index: 0, length_bytes: 16, offset_bytes: 0n };
    const expected = Buffer.alloc(16);
    fill(expected, 0);
    assert.deepEqual(Buffer.from(unwrap(await engine.read(handle, range))), expected);
    assert.equal(unwrap(await engine.pause(handle)).state, "paused");
    await disconnected(peer);
    peer.child.stdin?.write("release\n");
    unwrap(await engine.resume(handle));
}
export async function capture(engine: Engine, handle: number, peer: Remote): Promise<void> {
    const range = { file_index: 0, length_bytes: 16, offset_bytes: 0n };
    const expected = Buffer.alloc(16);
    fill(expected, 0);
    assert.deepEqual(Buffer.from(unwrap(await engine.read(handle, range))), expected);
    const file = await open(join(peer.directory, "download/a"), "r+");
    const original = Buffer.alloc(1);
    const offset = peer.data.trees[0].length - 1;
    try {
        assert.equal((await file.read(original, 0, 1, offset)).bytesRead, 1);
        try {
            const poison = Buffer.from([(original.readUInt8(0) + 1) % 256]);
            assert.equal((await file.write(poison, 0, 1, offset)).bytesWritten, 1);
            assert.equal((await engine.read(handle, range)).error?.code, "HashMismatch");
        } finally {
            assert.equal((await file.write(original, 0, 1, offset)).bytesWritten, 1);
        }
    } finally {
        await file.close();
    }
    assert.deepEqual(Buffer.from(unwrap(await engine.read(handle, range))), expected);
}
export async function rejected(peer: Remote, hybrid: boolean): Promise<void> {
    for (const [index, name] of ["a", "nested/c"].entries()) {
        const source = peer.data.trees[index];
        assert(source);
        const file = await open(join(peer.directory, "download", name), "r").catch(
            (cause: NodeJS.ErrnoException) => {
                if (cause.code === "ENOENT") {
                    return null;
                }
                throw cause;
            }
        );
        if (!file) {
            continue;
        }
        try {
            const { size } = await file.stat();
            assert(Number.isSafeInteger(size) && size >= 0 && size <= source.length);
            const bytes = Buffer.alloc(block_bytes);
            const early = index === 0 && !hybrid;
            let corrupt_blocks = 0;
            for (let offset = 0; offset < size; offset += block_bytes) {
                const length = Math.min(block_bytes, size - offset);
                const result: { bytesRead: number } = await file.read(bytes, 0, length, offset);
                assert.equal(result.bytesRead, length);
                const read = bytes.subarray(0, length);
                const expected = Buffer.alloc(length);
                fill(expected, source.offset + offset);
                const empty = read.every((value) => value === 0);
                const exact = (index === 1 || early) && read.equals(expected);
                corrupt_blocks += Number(!(empty || exact));
            }
            assert(corrupt_blocks <= Number(early));
            assert.equal((await file.stat()).size, size);
        } finally {
            await file.close();
        }
    }
}
