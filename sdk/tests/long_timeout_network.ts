import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { data, Origin } from "./auto_seed_fixture.ts";
import { exact_files } from "./hybrid_checks.ts";
import { metadata_fixture, SilentPeer } from "./long_timeout_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, peer, stop } from "./v2_peer_fixture.ts";

const global_ms_max = 0xff_ff_ff_ff;
async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean,
    failed = false
): Promise<TransferSnapshot> {
    for (const finish = performance.now() + 6000; performance.now() < finish; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (!failed) {
            assert.notEqual(value.state, "failed", value.error?.message ?? "");
        }
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("LongTimeoutSnapshotDeadline");
}
async function v1_bytes(directory: string): Promise<void> {
    let offset = 0;
    for (const [path, length] of [
        ["a", 5000],
        ["nested/b", 7000],
        ["empty", 0],
        ["nested/c", 28_001],
    ] as const) {
        assert.deepEqual(
            await readFile(join(directory, path)),
            data.subarray(offset, offset + length)
        );
        offset += length;
    }
    assert.equal(offset, data.length);
}
async function v1_short(engine: Engine, root: string): Promise<void> {
    const origin = new Origin();
    let handle: number | undefined;
    try {
        await bounded(origin.listen());
        const output_path = join(root, "v1-short");
        handle = unwrap(
            await engine.start({
                magnet: origin.uri,
                output_path,
                peer_timeout_ms: 3000,
                source_timeout_ms: 3000,
                timeout_ms: global_ms_max,
            })
        );
        const complete = await observe(engine, handle, (value) => value.state === "complete");
        assert.equal(complete.total_bytes, BigInt(data.length));
        assert.equal(complete.verified_bytes, BigInt(data.length));
        assert.equal(complete.written_bytes, BigInt(data.length));
        assert.equal(complete.received_bytes, BigInt(data.length));
        await v1_bytes(output_path);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await bounded(origin.close());
    }
}
async function v2_short(engine: Engine): Promise<void> {
    const origin = await peer("valid");
    let handle: number | undefined;
    try {
        handle = unwrap(
            await engine.start_v2({
                output_path: join(origin.directory, "download"),
                peer_address: origin.address,
                timeout_ms: global_ms_max,
                torrent: new Uint8Array(await readFile(join(origin.directory, "v2.torrent"))),
            })
        );
        const complete = await observe(engine, handle, (value) => value.state === "complete");
        assert.equal(complete.total_bytes, 72770n);
        assert.equal(complete.verified_bytes, 72770n);
        assert.equal(complete.written_bytes, 72770n);
        assert.equal(complete.received_bytes, 72770n);
        await exact_files(origin);
        assert.equal(await bounded(origin.closed), 0, origin.stderr());
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(origin);
    }
}
async function pause_gated(engine: Engine, root: string): Promise<void> {
    const origin = new Origin();
    origin.blocked = true;
    let handle: number | undefined;
    try {
        await bounded(origin.listen());
        handle = unwrap(
            await engine.start({
                magnet: origin.uri,
                output_path: join(root, "v1-paused"),
                peer_timeout_ms: 3000,
                source_timeout_ms: 3000,
                timeout_ms: global_ms_max,
            })
        );
        await observe(engine, handle, () => origin.requests > 0);
        const before = performance.now();
        const paused = unwrap(await bounded(engine.pause(handle), 2000));
        assert(performance.now() - before < 2000, "LongGlobalPauseTooSlow");
        assert.equal(paused.state, "paused");
        assert.equal(paused.error, null);
        assert.equal(paused.verified_bytes, 0n);
        assert.equal(paused.written_bytes, 0n);
        assert.equal(paused.received_bytes, 0n);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await bounded(origin.close());
    }
}
async function close_gated(engine: Engine, root: string): Promise<void> {
    const origin = new Origin();
    origin.blocked = true;
    try {
        await bounded(origin.listen());
        const handle = unwrap(
            await engine.start({
                magnet: origin.uri,
                output_path: join(root, "v1-closed"),
                peer_timeout_ms: 3000,
                source_timeout_ms: 3000,
                timeout_ms: global_ms_max,
            })
        );
        await observe(engine, handle, () => origin.requests > 0);
        const before = performance.now();
        unwrap(await bounded(engine.close(), 2000));
        assert(performance.now() - before < 2000, "LongGlobalCloseTooSlow");
    } finally {
        await bounded(origin.close());
    }
}
async function v2_silent(engine: Engine): Promise<void> {
    const directory = await metadata_fixture();
    const hash = createHash("sha256")
        .update(await readFile(join(directory, "expected.info")))
        .digest();
    const silent = new SilentPeer(hash);
    let handle: number | undefined;
    try {
        await silent.listen();
        const before = performance.now();
        handle = unwrap(
            await engine.start_v2({
                output_path: join(directory, "download"),
                peer_address: silent.address,
                timeout_ms: global_ms_max,
                torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
            })
        );
        await bounded(silent.received.promise);
        const failed = await observe(engine, handle, (value) => value.state === "failed", true);
        const elapsed_ms = performance.now() - before;
        assert.equal(failed.error?.code, "Timeout");
        assert(elapsed_ms >= 2000 && elapsed_ms < 6000, `PerPeerDeadline:${elapsed_ms}`);
        assert.equal(failed.received_bytes, 0n);
        assert.equal(failed.written_bytes, 0n);
        assert.equal(failed.verified_bytes, 0n);
        assert.equal(silent.handshake.length, 68);
        assert.equal(silent.connections, 1);
        assert.equal(silent.failure, null);
        process.stdout.write(`v2 silent peer timed out after ${Math.round(elapsed_ms)} ms\n`);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await silent.close();
        await rm(directory, { force: true, recursive: true });
    }
}
async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    const root = await mkdtemp(join(tmpdir(), "zt-long-timeout-"));
    const state = new Set<string>();
    try {
        await v1_short(engine, root);
        await v2_short(engine);
        await pause_gated(engine, root);
        await v2_silent(engine);
        await close_gated(engine, root);
        state.add("closed");
        process.stdout.write(
            `SDK long timeout ${runtime}: maximum global, idle deadline, cancellation passed\n`
        );
    } finally {
        if (!state.has("closed")) {
            unwrap(await engine.close());
        }
        await rm(root, { force: true, recursive: true });
    }
}
await main();
