import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Result } from "../src/result.ts";
import type { DownloadOptions, Engine, StartV2Options, TransferSnapshot } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { exact_files } from "./hybrid_checks.ts";
import { hybrid_padding_client, hybrid_v1_client } from "./hybrid_process.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import {
    cleanup,
    client,
    finished,
    magnet,
    origin_done,
    partial_origin,
    type Route,
    type Source,
    source,
    stop_source,
} from "./v2_auto_seed_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";

const real_bytes = 72770n;
const v1_bytes = 105537n;
const config: NonNullable<DownloadOptions["seed_after_download"]> = {
    listen_address: "127.0.0.1:0",
    peer_timeout_ms: 10_000,
    tracker_timeout_ms: 1000,
};
async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean,
    failed = false
): Promise<TransferSnapshot> {
    const state: { latest?: TransferSnapshot } = {};
    for (const deadline = Date.now() + settle_ms; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        state.latest = value;
        assert.equal(value.handle, handle);
        if (!failed) {
            assert.notEqual(value.state, "failed", value.error?.message ?? "");
        }
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error(
        `V2AutoSeedDeadline:${JSON.stringify(state.latest, (_key, value: unknown) =>
            typeof value === "bigint" ? value.toString() : value
        )}`
    );
}
function address(value: TransferSnapshot): string {
    assert(value.bound_address);
    assert.equal(value.state, "complete");
    assert.equal(value.phase, "seeding");
    assert.equal(value.mode, "seed");
    assert.equal(value.listening, true);
    return value.bound_address;
}
function totals(value: TransferSnapshot): void {
    assert.equal(value.piece_count, 4);
    assert.equal(value.total_bytes, real_bytes);
    assert.equal(value.verified_bytes, real_bytes);
    assert.equal(value.written_bytes, real_bytes);
    assert.equal(value.received_bytes, real_bytes);
    assert.equal(value.peer_errors, 0);
}
async function start(
    engine: Engine,
    remote: Source,
    invalid_selection = false
): Promise<Result<number>> {
    if (remote.route !== "direct") {
        return engine.start({
            magnet: invalid_selection
                ? (await magnet(remote, true)).replace("&so=0", "&so=63")
                : await magnet(remote, false),
            output_path: join(remote.directory, "download"),
            peer_timeout_ms: 4000,
            seed_after_download: config,
            source_timeout_ms: 4000,
            timeout_ms: 6000,
        });
    }
    const torrent = new Uint8Array(await readFile(join(remote.directory, "v2.torrent")));
    const options: StartV2Options & { seed_after_download: typeof config } = {
        output_path: join(remote.directory, "download"),
        peer_address: remote.address,
        seed_after_download: config,
        selected_files: invalid_selection ? [63] : [0, 1, 2],
        timeout_ms: 6000,
        torrent,
    };
    const result = await engine.start_v2(options);
    torrent.fill(0);
    return result;
}
async function catalogue(engine: Engine, handle: number, remote: Source): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.meta_version, 2);
    assert.equal(metadata.info_hash_algorithm, "sha256");
    assert.equal(metadata.info_hash, await readFile(join(remote.directory, "v2.hash"), "utf8"));
    assert.equal(metadata.length_bytes, real_bytes);
    assert.equal(metadata.piece_count, 4);
    assert.equal(metadata.files.length, 3);
    if (remote.hybrid) {
        assert("hybrid" in metadata && metadata.hybrid);
        assert("info_hash_v1" in metadata && "v1_length_bytes" in metadata);
        assert.equal(
            metadata.info_hash_v1,
            await readFile(join(remote.directory, "v1.hash"), "utf8")
        );
        assert.equal(metadata.v1_length_bytes, v1_bytes);
    } else {
        assert(!("hybrid" in metadata));
    }
    const expected = await readFile(join(remote.directory, "expected", "a"));
    const tail = unwrap(
        await engine.read(handle, { file_index: 0, length_bytes: 1, offset_bytes: 32768n })
    );
    assert.deepEqual(Buffer.from(tail), expected.subarray(32_768));
    const invalid = await engine.read(handle, {
        file_index: 0,
        length_bytes: 2,
        offset_bytes: 32768n,
    });
    assert.equal(invalid.error?.code, "InvalidRange");
    const padding = await engine.read(handle, { file_index: 3, length_bytes: 1, offset_bytes: 0n });
    assert.equal(padding.error?.code, "InvalidFileIndex");
    await exact_files(remote);
}
async function restart(
    engine: Engine,
    handle: number,
    remote: Source,
    before: TransferSnapshot
): Promise<TransferSnapshot> {
    const held = [client(address(before), remote, "hold"), client(address(before), remote, "hold")];
    try {
        await bounded(Promise.all(held.map((value) => value.ready)));
        await observe(engine, handle, (value) => value.active_connections === 2);
        await catalogue(engine, handle, remote);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.listening, false);
        assert.equal(paused.active_connections, 0);
        assert.equal(paused.uploaded_bytes, before.uploaded_bytes);
        totals(paused);
        await Promise.all(held.map(finished));
        unwrap(await engine.resume(handle));
        const resumed = await observe(engine, handle, (value) => value.listening);
        address(resumed);
        totals(resumed);
        assert.equal(resumed.uploaded_bytes, before.uploaded_bytes);
        return resumed;
    } finally {
        await cleanup();
    }
}
async function upload(
    engine: Engine,
    handle: number,
    remote: Source,
    ready: TransferSnapshot,
    identity: string
): Promise<TransferSnapshot> {
    const endpoint = address(ready);
    const v2 = finished(client(endpoint, remote, "full", identity));
    const other = remote.hybrid
        ? hybrid_v1_client(endpoint, remote.directory)
        : finished(client(endpoint, remote, "full", identity));
    const results = await Promise.allSettled([v2, other]);
    for (const result of results) {
        if (result.status === "rejected") {
            throw result.reason;
        }
    }
    const expected = remote.hybrid ? real_bytes + v1_bytes : 2n * real_bytes;
    const value = await observe(
        engine,
        handle,
        (snapshot) => snapshot.uploaded_bytes === expected && snapshot.active_connections === 0
    );
    totals(value);
    return value;
}
async function proofs(
    engine: Engine,
    handle: number,
    remote: Source,
    previous: TransferSnapshot
): Promise<TransferSnapshot> {
    const endpoint = address(previous);
    const script = fileURLToPath(new URL("./lower_hash_client.ts", import.meta.url));
    await finished(client(endpoint, remote, "proofs", "", script));
    assert.equal(unwrap(await engine.snapshot(handle)).uploaded_bytes, previous.uploaded_bytes);
    await finished(client(endpoint, remote, "after_piece", "", script));
    let expected = previous.uploaded_bytes + 16384n;
    if (remote.hybrid) {
        await hybrid_padding_client(endpoint, remote.directory);
        expected += 32768n;
    }
    const snapshot = await observe(
        engine,
        handle,
        (value) => value.uploaded_bytes === expected && value.active_connections === 0
    );
    totals(snapshot);
    await catalogue(engine, handle, remote);
    return snapshot;
}
async function positive(
    engine: Engine,
    hybrid: boolean,
    route: Route,
    close = false
): Promise<void> {
    const remote = await source(hybrid, route);
    let handle: number | undefined;
    const stopped = new Set<string>();
    try {
        const result = await start(engine, remote);
        handle = unwrap(result);
        const ready = await observe(engine, handle, (value) => value.listening);
        address(ready);
        totals(ready);
        assert.equal(ready.uploaded_bytes, 0n);
        const identity = await origin_done(remote);
        await catalogue(engine, handle, remote);
        const uploaded = await upload(engine, handle, remote, ready, identity);
        const resumed = await restart(engine, handle, remote, uploaded);
        await proofs(engine, handle, remote, resumed);
        if (close) {
            unwrap(await engine.close());
            stopped.add("engine");
            handle = undefined;
        } else {
            unwrap(await engine.remove(handle));
            handle = undefined;
        }
    } finally {
        await cleanup();
        if (handle !== undefined && !stopped.has("engine")) {
            unwrap(await engine.remove(handle));
        }
        await stop_source(remote);
    }
}
async function invalid_selection(engine: Engine, hybrid: boolean, route: Route): Promise<void> {
    const remote = await source(hybrid, route, true);
    let handle: number | undefined;
    try {
        const result = await start(engine, remote, true);
        if (result.error) {
            assert.equal(result.error.code, "InvalidFileIndex");
        } else {
            assert.notEqual(route, "direct", "Complete metainfo must reject before admission");
            handle = result.data;
            const failed = await observe(engine, handle, (value) => value.state === "failed", true);
            assert.equal(failed.error?.code, "InvalidFileIndex");
            assert.equal(failed.written_bytes, 0n);
            assert.equal(failed.received_bytes, 0n);
            assert.equal(failed.listening, false);
        }
        await partial_origin(remote);
        await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_source(remote);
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
    const state = new Set<string>();
    const cases: readonly [boolean, Route][] = [
        [false, "direct"],
        [true, "direct"],
        [false, "btmh"],
        [true, "btmh"],
        [true, "dual"],
        [true, "btih"],
    ];
    try {
        for (const [hybrid, route] of cases) {
            await invalid_selection(engine, hybrid, route);
        }
        for (const [index, [hybrid, route]] of cases.entries()) {
            const last = index === cases.length - 1;
            await positive(engine, hybrid, route, last);
            if (last) {
                state.add("closed");
            }
        }
        process.stdout.write(
            `SDK v2 auto seed ${runtime}: direct, magnets, dual seeding, ` +
                "proofs, offline resume passed\n"
        );
    } finally {
        await cleanup();
        if (!state.has("closed")) {
            unwrap(await engine.close());
        }
    }
}
await main();
