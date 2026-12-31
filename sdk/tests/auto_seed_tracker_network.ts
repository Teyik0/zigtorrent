import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Result } from "../src/result.ts";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { Client, cleanup_clients, data, Origin, piece_bytes, until } from "./auto_seed_fixture.ts";
import { AutoTracker, type Entry } from "./auto_seed_tracker_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

async function observe(
    engine: Engine,
    handle: number,
    tracker: AutoTracker,
    accepts: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const state: { latest?: TransferSnapshot } = {};
    return await until(async () => {
        assert.equal(tracker.failure, null, String(tracker.failure));
        const snapshot = unwrap(await engine.snapshot(handle));
        state.latest = snapshot;
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        assert.equal(snapshot.handle, handle);
        return snapshot;
    }, accepts).catch((cause: unknown) => {
        const values = JSON.stringify(
            { phases: tracker.phases, snapshot: state.latest },
            (_key, value: unknown) => (typeof value === "bigint" ? `${value}n` : value)
        );
        throw new Error(`AutoTrackerObserve:${values}`, { cause });
    });
}
function totals(snapshot: TransferSnapshot): void {
    assert.equal(snapshot.total_bytes, BigInt(data.length));
    assert.equal(snapshot.piece_count, 2);
    assert.equal(snapshot.verified_bytes, BigInt(data.length));
    assert.equal(snapshot.written_bytes, BigInt(data.length));
    assert.equal(snapshot.received_bytes, BigInt(data.length));
}
function events(entries: Entry[]): number[] {
    return entries.map((entry) => entry.event).filter((value) => value !== 0);
}
function identity(tracker: AutoTracker, origin: Origin, address: string): Buffer {
    const [download, seed] = tracker.phases;
    assert(download && seed);
    assert.deepEqual(events(download.entries), [2, 1, 3]);
    assert.deepEqual(events(seed.entries), [2]);
    const [first] = download.entries;
    const [started] = seed.entries;
    assert(first && started);
    assert.deepEqual(started.identity, first.identity);
    assert.equal(started.key, first.key);
    assert.equal(started.port, Number(address.slice(address.lastIndexOf(":") + 1)));
    assert.equal(started.downloaded, BigInt(data.length));
    assert.equal(started.left, 0n);
    assert.equal(started.uploaded, 0n);
    assert(origin.identities.length >= 2 && origin.identities.length <= 3);
    for (const value of origin.identities) {
        assert.deepEqual(value, first.identity);
    }
    return first.identity;
}
async function transferred(
    engine: Engine,
    origin: Origin,
    tracker: AutoTracker,
    output: string
): Promise<{ handle: number; address: string; identity: Buffer }> {
    const handle = unwrap(
        await engine.start({
            magnet:
                `magnet:?xt=urn:btih:${origin.hash.toString("hex")}` +
                `&tr=${encodeURIComponent(tracker.uri)}`,
            output_path: output,
            peer_timeout_ms: 5000,
            seed_after_download: {
                listen_address: "127.0.0.1:0",
                peer_timeout_ms: 5000,
                tracker_timeout_ms: 3000,
            },
            timeout_ms: 15_000,
        })
    );
    const waiting = await observe(
        engine,
        handle,
        tracker,
        (snapshot) => snapshot.tracker.announces >= 2 && origin.requests > 0
    );
    assert.equal(waiting.mode, "download");
    assert.equal(waiting.listening, false);
    assert.equal(waiting.received_bytes, 0n);
    assert.equal(waiting.uploaded_bytes, 0n);
    assert.deepEqual(events(tracker.phases[0]?.entries ?? []), [2]);
    origin.release();
    await bounded(tracker.completion.promise);
    const committed = await observe(engine, handle, tracker, (snapshot) => snapshot.listening);
    assert.equal(committed.phase, "seeding");
    assert.equal(committed.mode, "seed");
    totals(committed);
    assert.equal(tracker.phases.length, 1);
    assert.deepEqual(events(tracker.phases[0]?.entries ?? []), [2, 1]);
    tracker.release_completion.resolve();
    const seeding = await observe(
        engine,
        handle,
        tracker,
        (snapshot) => snapshot.listening && tracker.phases[1]?.entries[0]?.event === 2
    );
    totals(seeding);
    assert.equal(seeding.state, "complete");
    assert.equal(seeding.phase, "seeding");
    assert.equal(seeding.mode, "seed");
    assert.equal(seeding.uploaded_bytes, committed.uploaded_bytes);
    assert.equal(seeding.tracker.error, null);
    assert(seeding.bound_address);
    const peer_id = identity(tracker, origin, seeding.bound_address);
    return { address: seeding.bound_address, handle, identity: peer_id };
}
async function upload(
    engine: Engine,
    tracker: AutoTracker,
    transfer: {
        handle: number;
        address: string;
        identity: Buffer;
    }
): Promise<TransferSnapshot> {
    await until(
        () => tracker.phases[1]?.entries ?? [],
        (entries) => entries.some((entry) => entry.event === 0)
    );
    const idle = await observe(
        engine,
        transfer.handle,
        tracker,
        (value) => value.active_connections === 0
    );
    const client = await Client.connect(transfer.address);
    try {
        await client.hello();
        assert.deepEqual(client.identity, transfer.identity);
        await client.metadata();
        await client.interested();
        const received: Buffer[] = [];
        for (let offset = 0; offset < data.length; offset += 16_384) {
            const index = Math.floor(offset / piece_bytes);
            const begin = offset % piece_bytes;
            const length = Math.min(16_384, data.length - offset, piece_bytes - begin);
            received.push(await client.block(index, begin, length));
        }
        assert.deepEqual(Buffer.concat(received), data);
    } finally {
        await client.close();
    }
    const snapshot = await observe(
        engine,
        transfer.handle,
        tracker,
        (value) => value.uploaded_bytes === BigInt(data.length) && value.active_connections === 0
    );
    totals(snapshot);
    assert.equal(snapshot.connections_accepted, 1);
    assert.equal(snapshot.peer_errors, idle.peer_errors);
    assert.equal(snapshot.listening, true);
    await until(
        () => tracker.phases[1]?.entries ?? [],
        (entries) =>
            entries.some((entry) => entry.event === 0 && entry.uploaded === snapshot.uploaded_bytes)
    );
    return snapshot;
}
function stopped(tracker: AutoTracker, before: TransferSnapshot): void {
    assert.equal(tracker.failure, null, String(tracker.failure));
    assert.equal(tracker.phases.length, 2);
    const [, seed] = tracker.phases;
    assert(seed);
    assert.deepEqual(events(seed.entries), [2, 3]);
    const last = seed.entries.at(-1);
    assert(last);
    assert.equal(last.event, 3);
    assert.equal(last.uploaded, before.uploaded_bytes);
    assert.equal(last.downloaded, before.received_bytes);
    assert.equal(last.left, 0n);
}
async function scenario(
    create: (path: string) => Promise<Result<Engine>>,
    addon: string,
    kind: "udp" | "http",
    stop: "pause" | "close"
): Promise<void> {
    const engine = await plaintext(unwrap(await create(addon)));
    unwrap(await engine.apply_settings({ min_announce_interval: 0 }));
    const directory = await mkdtemp(join(tmpdir(), `zt-auto-${kind}-${stop}-`));
    const origin = new Origin();
    origin.blocked = true;
    const state = new Set<string>();
    let tracker: AutoTracker | undefined;
    try {
        await bounded(origin.listen());
        const address = origin.server.address();
        assert(address && typeof address === "object");
        tracker = new AutoTracker(kind, address.port, join(directory, "download"));
        await tracker.listen();
        const transfer = await transferred(engine, origin, tracker, join(directory, "download"));
        await bounded(origin.close());
        const before = await upload(engine, tracker, transfer);
        if (stop === "pause") {
            const paused = unwrap(await engine.pause(transfer.handle));
            assert.equal(paused.state, "paused");
            assert.equal(paused.listening, false);
            assert.equal(paused.mode, "seed");
            assert.equal(paused.tracker.phase, "stopped");
            totals(paused);
            assert.equal(paused.uploaded_bytes, before.uploaded_bytes);
            unwrap(await engine.remove(transfer.handle));
        } else {
            unwrap(await engine.close());
            state.add("closed");
        }
        await tracker_stopped(() => tracker?.phases[1]?.entries);
        stopped(tracker, before);
    } catch (cause) {
        const phases = JSON.stringify(tracker?.phases, (_key, value: unknown) =>
            typeof value === "bigint" ? `${value}n` : value
        );
        throw new Error(
            `AutoTracker:${kind}:${stop}:metadata${origin.metadata_count}:` +
                `data${origin.data_count}:requests${origin.requests}:` +
                `callbacks${tracker?.callbacks}:phases${phases}`,
            { cause }
        );
    } finally {
        tracker?.release_completion.resolve();
        cleanup_clients();
        if (!state.has("closed")) {
            unwrap(await engine.close());
        }
        await bounded(origin.close());
        await tracker?.close();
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
    for (const kind of ["udp", "http"] as const) {
        for (const stop of ["pause", "close"] as const) {
            await scenario(create, addon, kind, stop);
        }
    }
    process.stdout.write(
        `SDK auto seed trackers ${runtime}: UDP/HTTP identity, counters, lifecycle passed\n`
    );
}
await main();
