import assert from "node:assert/strict";
import { open, readFile, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { chunk_bytes_max, fill_chunk, request_queue_max } from "./large_piece_fixture.ts";
import { finish, type Remote, remote, untouched, verify_file } from "./large_piece_remote.ts";
import { seed } from "./large_piece_seed.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { assert_running, stop } from "./v2_peer_fixture.ts";

type Options = { size: number; mode: string; multi?: boolean };
async function observe(
    engine: Engine,
    handle: number,
    peer: Remote,
    accepts: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    for (const end = performance.now() + settle_ms; performance.now() < end; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (value.state === "failed" || accepts(value)) {
            return value;
        }
        await assert_running(peer);
        await delay(5);
    }
    throw new Error("LargePieceSnapshotDeadline");
}
async function marker(peer: Remote): Promise<void> {
    for (const end = performance.now() + 6000; performance.now() < end; ) {
        if (await stat(join(peer.directory, "peer.gated")).catch(() => null)) {
            return;
        }
        await assert_running(peer);
        await delay(5);
    }
    throw new Error("LargePieceGateDeadline");
}
async function bytes(peer: Remote, selected: boolean): Promise<void> {
    const output = join(peer.directory, "download");
    if (peer.data.files.length === 1) {
        await verify_file(output, 0, peer.data.total_bytes);
        return;
    }
    for (const [index, file] of peer.data.files.entries()) {
        if (selected && index !== 0) {
            await assert.rejects(stat(join(output, file.path)), { code: "ENOENT" });
        } else {
            await verify_file(join(output, file.path), file.offset, file.length);
        }
    }
}
async function stream(engine: Engine, handle: number, peer: Remote): Promise<void> {
    await marker(peer);
    const initial = unwrap(await engine.snapshot(handle));
    assert.equal(initial.state, "running", initial.error?.code ?? "LargePieceNotRunning");
    assert.equal(initial.verified_bytes, 0n);
    assert.equal(initial.written_bytes, 0n);
    if (peer.data.files.length > 1 && peer.child.spawnargs.includes("selected")) {
        const excluded = { file_index: 1, length_bytes: 1, offset_bytes: 0n };
        assert.equal((await engine.read(handle, excluded)).error?.code, "FileNotSelected");
        assert.equal(
            (await engine.prioritize(handle, { ...excluded, length_bytes: 1n })).error?.code,
            "FileNotSelected"
        );
    }
    const range = { file_index: 0, length_bytes: 16, offset_bytes: 0n };
    assert.equal((await engine.read(handle, range)).error?.code, "RangeNotReady");
    unwrap(await engine.prioritize(handle, { ...range, length_bytes: 16n }));
    peer.child.stdin?.write("release\n");
}
async function disconnected(peer: Remote): Promise<void> {
    for (const end = performance.now() + 1000; performance.now() < end; ) {
        const stats = JSON.parse(await readFile(join(peer.directory, "peer.stats"), "utf8"));
        if (stats.active_connections === 0) {
            return;
        }
        await assert_running(peer);
        await delay(5);
    }
    throw new Error("LargePeerPauseCloseDeadline");
}
async function pause(engine: Engine, handle: number, peer: Remote): Promise<void> {
    await marker(peer);
    const committed = await observe(
        engine,
        handle,
        peer,
        (snapshot) => snapshot.verified_bytes >= BigInt(peer.data.piece_bytes)
    );
    assert.equal(committed.state, "running", committed.error?.code ?? "LargePieceNotRunning");
    assert.equal(committed.verified_bytes, BigInt(peer.data.piece_bytes));
    const first = unwrap(
        await engine.read(handle, {
            file_index: 0,
            length_bytes: 16,
            offset_bytes: 0n,
        })
    );
    const expected = Buffer.alloc(16);
    fill_chunk(expected, 0);
    assert.deepEqual(Buffer.from(first), expected);
    assert.equal(unwrap(await engine.pause(handle)).state, "paused");
    await disconnected(peer);
    peer.child.stdin?.write("release\n");
    unwrap(await engine.resume(handle));
}
type PeerStats = { connections: [number, number][]; payload_bytes: number; requests: number };
function corrupt_traffic(stats: PeerStats, peer: Remote): void {
    const piece_requests = peer.data.piece_bytes / chunk_bytes_max;
    const total_requests = Math.ceil(peer.data.total_bytes / chunk_bytes_max);
    const first = stats.connections.reduce((sum, counts) => sum + counts[0], 0);
    assert.equal(first, piece_requests);
    assert(stats.requests >= piece_requests && stats.requests <= total_requests);
    assert(stats.payload_bytes >= peer.data.piece_bytes);
    assert(stats.payload_bytes <= peer.data.total_bytes);
}
async function stats(
    engine: Engine,
    handle: number,
    peer: Remote,
    options: Options
): Promise<void> {
    const stats = JSON.parse(await readFile(join(peer.directory, "peer.stats"), "utf8"));
    assert.equal(stats.metadata_count, 1);
    assert(stats.queue_max > 0 && stats.queue_max <= request_queue_max);
    const full_bytes = options.mode === "selected" ? peer.data.piece_bytes : peer.data.total_bytes;
    if (options.mode === "corrupt") {
        corrupt_traffic(stats, peer);
        assert.equal(stats.corruptions, 1);
    } else {
        assert.equal(stats.payload_bytes, full_bytes);
        const full_requests = Math.ceil(full_bytes / chunk_bytes_max);
        assert.equal(stats.requests, full_requests + (options.mode === "pause" ? 3 : 0));
    }
    assert(stats.requests <= 5000 && stats.reversed > 0);
    if (options.mode === "pause") {
        assert.equal(stats.connections.length, 3);
        assert.deepEqual(stats.connections[0], [0, 0]);
        assert.equal(stats.connections[2]?.[0], 0);
        assert.equal(stats.connections[2]?.[1], 3);
    }
    if (options.mode === "selected") {
        assert.equal(stats.connections[1]?.[1], 0);
        assert.equal(
            (await engine.read(handle, { file_index: 1, length_bytes: 1, offset_bytes: 0n })).error
                ?.code,
            "FileNotSelected"
        );
    }
}
async function read_integrity(engine: Engine, handle: number, peer: Remote): Promise<void> {
    const range = { file_index: 0, length_bytes: 16, offset_bytes: 0n };
    const expected = Buffer.alloc(16);
    fill_chunk(expected, 0);
    assert.deepEqual(Buffer.from(unwrap(await engine.read(handle, range))), expected);
    const file = await open(join(peer.directory, "download/nested/b"), "r+");
    const original = Buffer.alloc(1);
    try {
        assert.equal((await file.read(original, 0, 1, 0)).bytesRead, 1);
        try {
            const poison = Buffer.from([(original.readUInt8(0) + 1) % 256]);
            assert.equal((await file.write(poison, 0, 1, 0)).bytesWritten, 1);
            assert.equal((await engine.read(handle, range)).error?.code, "HashMismatch");
        } finally {
            assert.equal((await file.write(original, 0, 1, 0)).bytesWritten, 1);
        }
    } finally {
        await file.close();
    }
    assert.deepEqual(Buffer.from(unwrap(await engine.read(handle, range))), expected);
}
async function run(engine: Engine, options: Options): Promise<void> {
    const peer = await remote(options.size, options.mode, options.multi ?? false);
    let handle: number | undefined;
    try {
        const before = performance.now();
        handle = unwrap(
            await engine.start({
                magnet: `${peer.uri}${options.mode === "selected" ? "&so=0" : ""}`,
                output_path: join(peer.directory, "download"),
                peer_timeout_ms: 3000,
                source_timeout_ms: 3000,
                timeout_ms: 8000,
            })
        );
        if (options.mode === "streaming" || options.mode === "selected") {
            await stream(engine, handle, peer);
        }
        if (options.mode === "pause") {
            await pause(engine, handle, peer);
        }
        const result = await observe(engine, handle, peer, (value) => value.state === "complete");
        if (options.mode === "corrupt") {
            assert.equal(result.state, "failed");
            assert.equal(result.error?.code, "HashMismatch");
            const tail_bytes = BigInt(peer.data.total_bytes - peer.data.piece_bytes);
            assert([0n, tail_bytes].includes(result.verified_bytes));
            assert.equal(result.written_bytes, result.verified_bytes);
            const output = join(peer.directory, "download");
            await untouched(output, peer.data.total_bytes, 0);
            const filter = unwrap(await engine.ip_filter_snapshot());
            assert.equal(filter.ranges_count, 0);
            assert.equal(filter.revision, 0n);
        } else {
            assert.equal(result.state, "complete", result.error?.code ?? "LargePieceFailed");
            const expected =
                options.mode === "selected" ? peer.data.piece_bytes : peer.data.total_bytes;
            assert.equal(result.total_bytes, BigInt(peer.data.total_bytes));
            assert.equal(result.verified_bytes, BigInt(expected));
            const transferred = options.mode === "pause" ? 32_769 : expected;
            assert.equal(result.written_bytes, BigInt(transferred));
            assert.equal(result.received_bytes, BigInt(transferred));
            await bytes(peer, options.mode === "selected");
        }
        if (options.mode === "streaming") {
            await read_integrity(engine, handle, peer);
        }
        await finish(peer);
        await stats(engine, handle, peer, options);
        if (options.mode === "exact" && options.size !== 16) {
            unwrap(await engine.remove(handle));
            handle = undefined;
            await seed(engine, peer);
        }
        const elapsed_ms = Math.round(performance.now() - before);
        process.stdout.write(`large piece ${options.size}MiB ${options.mode}: ${elapsed_ms}ms\n`);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(peer);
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
    const selected = process.argv.find((value) => value.startsWith("--case="))?.slice(7);
    const cases: Options[] = [
        { mode: "exact", size: 4 },
        { mode: "exact", size: 16 },
        { mode: "exact", size: 64 },
        { mode: "corrupt", size: 4 },
        { mode: "pause", size: 4 },
        { mode: "streaming", multi: true, size: 4 },
        { mode: "selected", multi: true, size: 4 },
    ];
    assert(!selected || cases.some((value) => `${value.mode}${value.size}` === selected));
    try {
        for (const options of cases.filter(
            (value) => !selected || `${value.mode}${value.size}` === selected
        )) {
            await run(engine, options);
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
