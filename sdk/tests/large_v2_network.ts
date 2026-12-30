import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { before_data, capture, pause, rejected } from "./large_v2_controls.ts";
import { block_bytes, fill, request_queue_max } from "./large_v2_fixture.ts";
import { finish, type Remote, remote, verify } from "./large_v2_remote.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { assert_running, stop } from "./v2_peer_fixture.ts";

type Options = { size: number; hybrid: boolean; mode: string };
async function terminal(
    engine: Engine,
    handle: number,
    peer: Remote,
    options: Options
): Promise<TransferSnapshot> {
    const started_ms = performance.now();
    const history: unknown[] = [];
    let last_progress = "";
    for (const end = started_ms + settle_ms; performance.now() < end; ) {
        const value = unwrap(await engine.snapshot(handle));
        assert(value.received_bytes !== null, "NativeReceivedBytesMissing");
        const progress = [
            value.state,
            value.phase,
            value.received_bytes / 1_048_576n,
            value.verified_bytes,
            value.written_bytes,
        ].join("/");
        if (progress !== last_progress && history.length < 256) {
            history.push({
                elapsed_ms: performance.now() - started_ms,
                phase: value.phase,
                received_bytes: String(value.received_bytes),
                state: value.state,
                verified_bytes: String(value.verified_bytes),
                written_bytes: String(value.written_bytes),
            });
            last_progress = progress;
        }
        if (value.state === "complete" || value.state === "failed") {
            if (value.state === "failed") {
                console.error("LargeV2TerminalFailure", {
                    elapsed_ms: performance.now() - started_ms,
                    error: value.error?.code,
                    expected_failure: options.mode === "bad_sha1" || options.mode === "corrupt",
                    history,
                    options,
                });
            }
            return value;
        }
        await assert_running(peer);
        await delay(5);
    }
    console.error("LargeV2ObservationDeadline", {
        elapsed_ms: performance.now() - started_ms,
        history,
        options,
    });
    throw new Error("LargeV2SnapshotDeadline");
}
async function completed(peer: Remote, result: TransferSnapshot, options: Options): Promise<void> {
    assert.equal(result.state, "complete", result.error?.code ?? "LargeV2Failed");
    assert.equal(result.total_bytes, BigInt(peer.data.total_bytes));
    assert.equal(result.verified_bytes, BigInt(peer.data.total_bytes));
    const received = options.mode === "pause" ? peer.data.trees[1].length : peer.data.total_bytes;
    assert.equal(result.written_bytes, BigInt(received));
    assert.equal(result.received_bytes, BigInt(received));
    await verify(peer);
    assert.equal((await stat(join(peer.directory, "download/nested/empty"))).size, 0);
    await assert.rejects(stat(join(peer.directory, "download/.pad")), { code: "ENOENT" });
}
async function metadata(engine: Engine, handle: number, peer: Remote): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.piece_length_bytes, BigInt(peer.data.piece_bytes));
    assert.equal(metadata.length_bytes, BigInt(peer.data.total_bytes));
    assert.equal(metadata.piece_count, 2);
    assert(metadata.meta_version === 2);
    assert.equal(metadata.info_hash_algorithm, "sha256");
    assert.equal(metadata.info_hash, peer.data.hash.toString("hex"));
    assert.equal(metadata.files.length, 3);
    if (peer.hybrid) {
        assert.equal(metadata.hybrid, true);
        assert.equal(metadata.info_hash_v1, peer.data.hash_v1?.toString("hex"));
        assert.equal(metadata.v1_length_bytes, BigInt(peer.data.piece_bytes + 32_769));
    } else {
        assert.equal(Object.hasOwn(metadata, "hybrid"), false);
    }
    const bytes = unwrap(
        await engine.read(handle, {
            file_index: 0,
            length_bytes: 16,
            offset_bytes: 0n,
        })
    );
    const expected = Buffer.alloc(16);
    fill(expected, 0);
    assert.deepEqual(Buffer.from(bytes), expected);
}
async function statistics(peer: Remote, options: Options): Promise<void> {
    const stats = JSON.parse(await readFile(join(peer.directory, "peer.stats"), "utf8"));
    assert(stats.queue_max <= request_queue_max && stats.queue_max > 0 && stats.reversed > 0);
    const [a, c] = peer.data.trees;
    const a_requests = Math.ceil(a.length / block_bytes);
    if (options.mode === "bad_sha1" || options.mode === "corrupt") {
        assert(stats.payload_bytes > 0 && stats.payload_bytes <= peer.data.total_bytes);
        return;
    }
    assert.equal(stats.payload_bytes, peer.data.total_bytes);
    const c_requests = Math.ceil(c.length / block_bytes);
    if (options.mode === "pause") {
        assert.equal(stats.connections.length, 2);
        assert.deepEqual(stats.connections[0], [a_requests, c_requests]);
        assert.deepEqual(stats.connections[1], [0, c_requests]);
    } else {
        assert.equal(stats.connections.length, 1);
        assert.deepEqual(stats.connections[0], [a_requests, c_requests]);
    }
}
async function run(engine: Engine, options: Options): Promise<void> {
    const peer = await remote(options.size, options.hybrid, options.mode);
    let handle: number | undefined;
    try {
        const started = await engine.start_v2({
            output_path: join(peer.directory, "download"),
            peer_address: peer.address,
            timeout_ms: 8000,
            torrent: new Uint8Array(peer.data.torrent),
        });
        if (started.error) {
            process.stdout.write(
                `large v2 ${options.hybrid ? "hybrid" : "pure"}: ${started.error.code}\n`
            );
        }
        handle = unwrap(started);
        if (options.mode === "pause") {
            await pause(engine, handle, peer);
        }
        if (options.mode === "capture") {
            await before_data(engine, handle, peer);
        }
        const result = await terminal(engine, handle, peer, options);
        if (
            result.state === "failed" &&
            options.mode !== "bad_sha1" &&
            options.mode !== "corrupt"
        ) {
            console.error("LargeV2SourceFailure", {
                options,
                stats: await readFile(join(peer.directory, "peer.stats"), "utf8").catch(() => null),
                stderr: peer.stderr(),
            });
        }
        if (options.mode === "bad_sha1" || options.mode === "corrupt") {
            assert.equal(result.state, "failed");
            assert.equal(
                result.error?.code,
                options.mode === "corrupt" ? "HashMismatch" : "HybridInconsistent"
            );
            const intact_bytes = BigInt(peer.data.trees[1].length);
            assert([0n, intact_bytes].includes(result.verified_bytes));
            assert.equal(result.written_bytes, result.verified_bytes);
            await rejected(peer, options.hybrid);
            const filter = unwrap(await engine.ip_filter_snapshot());
            assert.equal(filter.ranges_count, 0);
            assert.equal(filter.revision, 0n);
        } else {
            await completed(peer, result, options);
            await metadata(engine, handle, peer);
            if (options.mode === "capture") {
                await capture(engine, handle, peer);
            }
        }
        await finish(peer);
        await statistics(peer, options);
        const route = options.hybrid ? "hybrid" : "pure";
        process.stdout.write(`large v2 ${options.size}MiB ${route} ${options.mode}: passed\n`);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(peer);
    }
}
function selected(): Options[] {
    const route = process.argv.find((value) => value.startsWith("--case="))?.slice(7);
    assert(!route || route === "pure" || route === "hybrid");
    const size = process.argv.find((value) => value.startsWith("--size="))?.slice(7);
    assert(!size || ["4", "16", "64"].includes(size));
    const mode = process.argv.find((value) => value.startsWith("--mode="))?.slice(7);
    const cases: Options[] = [];
    for (const hybrid of [false, true]) {
        for (const size of [4, 16, 64]) {
            cases.push({ hybrid, mode: "exact", size });
        }
        for (const mode of ["corrupt", "pause", "capture"]) {
            cases.push({ hybrid, mode, size: 4 });
        }
    }
    cases.push({ hybrid: true, mode: "bad_sha1", size: 4 });
    const selected = cases.filter(
        (value) =>
            (!route || value.hybrid === (route === "hybrid")) &&
            (!size || value.size === Number(size)) &&
            (!mode || value.mode === mode)
    );
    assert(selected.length > 0, "UnknownLargeV2Scenario");
    return selected;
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
    try {
        for (const options of selected()) {
            await run(engine, options);
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
