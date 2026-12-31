import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mkdir, readFile, rm, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine, FilePolicySnapshot } from "../src/types.ts";
import { plaintext } from "./plaintext_engine.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";
import {
    dispose,
    file_bytes,
    names,
    PolicyTracker,
    type Route,
    Source,
    until,
} from "./v2_file_policy_fixture.ts";
import type { Announcer } from "./v2_selection_announce_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
type Case = { api: Engine; handle: number; source: Source; output: string; tracker?: Announcer };

async function policy(value: Case): Promise<FilePolicySnapshot> {
    value.source.healthy();
    const result = unwrap(await value.api.file_policy(value.handle));
    assert.equal(result.file_count, 3);
    assert(result.completed_generation <= result.applied_generation);
    assert(result.applied_generation <= result.requested_generation);
    assert(result.created_files < 8n);
    assert(result.invalidated_pieces <= 6 && result.recovered_pieces <= 6);
    return result;
}

async function applied(value: Case, generation: bigint): Promise<FilePolicySnapshot> {
    return await until(
        () => policy(value),
        (result) => {
            assert.equal(result.error, null);
            return result.applied_generation === generation && !result.pending && !result.applying;
        }
    );
}

async function complete(value: Case, generation: bigint): Promise<FilePolicySnapshot> {
    const result = await until(
        () => policy(value),
        (snapshot) => {
            assert.equal(snapshot.error, null);
            return snapshot.completed_generation === generation;
        }
    );
    assert.equal(result.target_bytes, result.verified_target_bytes);
    assert.equal(result.selected_piece_count, result.verified_selected_piece_count);
    const snapshot = unwrap(await value.api.snapshot(value.handle));
    assert.equal(snapshot.state, "complete");
    assert.equal(snapshot.total_bytes, result.target_bytes);
    assert.equal(snapshot.verified_bytes, result.target_bytes);
    return result;
}

async function update(value: Case, priorities: readonly number[]): Promise<bigint> {
    const before = await policy(value);
    const result = unwrap(
        await value.api.set_file_priorities(value.handle, priorities, { first_last: false })
    );
    assert.equal(result.requested_generation, before.requested_generation + 1n);
    assert.deepEqual(result.priorities, priorities);
    assert.equal(result.requested_first_last, false);
    return result.requested_generation;
}

async function exact(value: Case, index: 0 | 1 | 2): Promise<void> {
    assert.deepEqual(
        await readFile(join(value.output, names[index])),
        index === 2 ? Buffer.alloc(0) : value.source.value.data[index]
    );
    await assert.rejects(stat(join(value.output, ".pad")), { code: "ENOENT" });
}

async function read_c(value: Case): Promise<Uint8Array> {
    const bytes = unwrap(
        await value.api.read(value.handle, {
            file_index: 1,
            length_bytes: 257,
            offset_bytes: 0n,
        })
    );
    assert.deepEqual(Buffer.from(bytes), value.source.value.data[1].subarray(0, 257));
    return bytes;
}

async function requests(value: Case, cursor: number, file: 0 | 1): Promise<void> {
    const items = await until(
        () => value.source.watch.requests.slice(cursor),
        (items) => {
            value.source.healthy();
            return items.length >= 8;
        }
    ).catch(async (cause: unknown) => {
        const { watch } = value.source;
        const diagnostic = {
            attempts: watch.attempts,
            connections: watch.connections,
            controls: watch.controls,
            masks: watch.masks.slice(-8),
            policy: await policy(value),
            requests: watch.requests.slice(-32),
            seed: await value.source.seed_snapshot(),
            transfer: unwrap(await value.api.snapshot(value.handle)),
        };
        const details = JSON.stringify(diagnostic, (_key, entry: unknown) =>
            typeof entry === "bigint" ? `${entry}n` : entry
        );
        assert(details.length <= 16_384);
        throw new Error(`PolicyRequestsDeadline:${details}`, { cause });
    });
    assert.equal(Math.floor((items[0]?.piece ?? -1) / 3), file);
}

async function initial(value: Case, route: Route): Promise<void> {
    const metadata = unwrap(
        await until(
            () => value.api.metadata(value.handle),
            (result) => result.error === null
        )
    );
    assert.equal(metadata.meta_version, 2);
    assert.equal(metadata.length_bytes, BigInt(file_bytes * 2));
    assert.equal(metadata.files.length, 3);
    assert.deepEqual(
        metadata.files.map((file) => file.path),
        [["a"], ["nested", "c"], ["nested", "empty"]]
    );
    assert.equal(metadata.info_hash, value.source.value.hash.toString("hex"));
    if (value.source.value.hybrid) {
        assert("info_hash_v1" in metadata && "v1_length_bytes" in metadata);
        assert.equal(metadata.info_hash_v1, value.source.value.hash_v1.toString("hex"));
        assert.equal(metadata.v1_length_bytes, 655_361n);
    }
    await requests(value, 0, 0);
    const snapshot = await policy(value);
    assert.equal(snapshot.selected_files, 1n);
    assert.equal(snapshot.target_bytes, BigInt(file_bytes));
    assert(value.source.watch.requests.every((request) => request.piece < 3));
    assert.equal(value.source.watch.metadata_requests, route === "direct" ? 0 : 1);
    assert.equal(value.source.watch.layer_requests, route === "direct" ? 0 : 2);
    for (const name of names.slice(1)) {
        await assert.rejects(stat(join(value.output, name)), { code: "ENOENT" });
    }
    const bad = await value.api.set_file_priorities(value.handle, [4, 0, 0, 0]);
    assert.equal(bad.error?.code, "FilePriorityCountMismatch");
}

async function promote(value: Case): Promise<Uint8Array> {
    const cursor = value.source.watch.requests.length;
    const generation = await update(value, [4, 7, 0]);
    const snapshot = await applied(value, generation);
    assert.equal(snapshot.selected_files, 3n);
    await requests(value, cursor, 1);
    const seeder = await value.source.seed_snapshot();
    if (seeder) {
        assert.equal(seeder.state, "running");
        assert.equal(seeder.mode, "seed");
        assert(seeder.listening && seeder.active_connections <= 2);
        assert.notEqual(seeder.handle, value.handle);
    }
    value.source.allow([3, 4, 5]);
    await until(
        () => policy(value),
        (snapshot) => snapshot.verified_target_bytes === BigInt(file_bytes)
    );
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    const bytes = await read_c(value);
    const selected = await update(value, [0, 7, 0]);
    const completed = await complete(value, selected);
    assert.equal(completed.selected_files, 2n);
    assert.equal(completed.target_bytes, BigInt(file_bytes));
    await exact(value, 1);
    await tracker_left(value, BigInt(file_bytes), false);
    return bytes;
}

async function tracker_left(
    value: Case,
    left: bigint,
    completed: boolean,
    cursor = 0
): Promise<void> {
    const announcer = value.tracker;
    if (!announcer) {
        return;
    }
    const events = await until(
        () => announcer.sessions.at(-1)?.events ?? [],
        (events) => {
            assert.equal(announcer.failure, null);
            return events
                .slice(cursor)
                .some((event) => event.event === (completed ? 1 : 0) && event.left === left);
        }
    ).catch(async (cause: unknown) => {
        const diagnostic = {
            policy: await policy(value),
            sessions: announcer.sessions,
            transfer: unwrap(await value.api.snapshot(value.handle)),
        };
        const details = JSON.stringify(diagnostic, (_key, entry: unknown) =>
            typeof entry === "bigint" ? `${entry}n` : entry
        );
        assert(details.length <= 8192);
        throw new Error(`PolicyTrackerDeadline:${details}`, { cause });
    });
    assert.equal(events.filter((event) => event.event === 1).length, completed ? 1 : 0);
    assert(announcer.sessions.length >= 1 && announcer.sessions.length <= 2);
}

async function empty_and_cached(value: Case, retained: Uint8Array): Promise<void> {
    const cursor = value.tracker?.sessions.at(-1)?.events.length ?? 0;
    const generation = await update(value, [0, 0, 0]);
    const empty = await complete(value, generation);
    assert.equal(empty.target_bytes, 0n);
    assert.equal(empty.selected_files, 0n);
    await tracker_left(value, BigInt(file_bytes), false, cursor);
    const denied = await value.api.read(value.handle, {
        file_index: 1,
        length_bytes: 1,
        offset_bytes: 0n,
    });
    assert.equal(denied.error?.code, "FileNotSelected");
    const { connections, attempts } = value.source.watch;
    const selected = await update(value, [0, 4, 0]);
    await complete(value, selected);
    assert.equal(value.source.watch.connections, connections);
    assert.equal(value.source.watch.attempts, attempts);
    assert.deepEqual(Buffer.from(retained), value.source.value.data[1].subarray(0, 257));
    await tracker_left(value, BigInt(file_bytes), false);
}

async function failure(value: Case): Promise<void> {
    const before = await policy(value);
    const path = join(value.output, "nested", "empty");
    await mkdir(path);
    try {
        const generation = await update(value, [7, 0, 7]);
        const failed = await until(
            () => policy(value),
            (snapshot) => snapshot.requested_generation === generation && snapshot.error !== null
        );
        assert.equal(failed.applied_generation, before.applied_generation);
        assert.deepEqual(failed.applied_priorities, before.applied_priorities);
        assert.equal(failed.selected_files, 2n);
        await read_c(value);
    } finally {
        await rm(path, { force: true, recursive: true });
    }
}

async function new_work(value: Case): Promise<bigint> {
    const { watch } = value.source;
    const cursor = watch.requests.length;
    const masks = watch.masks.length;
    watch.probe = value.source.transport === "tcp";
    const generation = await update(value, [7, 0, 7]);
    const snapshot = await applied(value, generation);
    assert.equal(snapshot.selected_files, 5n);
    assert.equal(snapshot.target_bytes, BigInt(file_bytes));
    assert(snapshot.completed_generation < generation);
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    await requests(value, cursor, 0);
    assert(watch.masks.slice(masks).some((mask) => mask.equals(Buffer.from([0x1c]))));
    if (value.source.transport === "tcp") {
        await until(
            () => [watch.upload_bytes, watch.upload_proofs],
            ([bytes, proofs]) => (bytes ?? 0) >= 257 && (proofs ?? 0) >= 1
        );
        assert(unwrap(await value.api.snapshot(value.handle)).uploaded_bytes >= 257n);
        watch.probe = false;
    }
    assert.equal(
        (await value.api.read(value.handle, { file_index: 1, length_bytes: 1, offset_bytes: 0n }))
            .error?.code,
        "FileNotSelected"
    );
    await exact(value, 2);
    return generation;
}

async function resume_active(value: Case, generation: bigint): Promise<void> {
    const metadata = unwrap(await value.api.metadata(value.handle));
    const before = {
        cursor: value.source.watch.requests.length,
        layers: value.source.watch.layer_requests,
        metadata: value.source.watch.metadata_requests,
    };
    assert.equal(unwrap(await value.api.pause(value.handle)).state, "paused");
    unwrap(await value.api.resume(value.handle));
    await requests(value, before.cursor, 0);
    const snapshot = await applied(value, generation);
    assert.deepEqual(snapshot.applied_priorities, [7, 0, 7]);
    assert.deepEqual(unwrap(await value.api.metadata(value.handle)), metadata);
    assert.equal(value.source.watch.metadata_requests, before.metadata);
    assert.equal(value.source.watch.layer_requests, before.layers);
    value.source.allow([0, 1, 2]);
    await complete(value, generation);
    await exact(value, 0);
    await exact(value, 1);
    await exact(value, 2);
    await tracker_left(value, 0n, true);
}

async function offline(value: Case): Promise<void> {
    await value.source.offline();
    const before = {
        attempts: value.source.watch.attempts,
        connections: value.source.watch.connections,
        requests: value.source.watch.requests.length,
    };
    const generation = await update(value, [0, 7, 7]);
    await complete(value, generation);
    await read_c(value);
    if (value.tracker) {
        assert.equal(value.tracker.sessions.length, 2);
        const [first] = value.tracker.sessions;
        assert(first && first.events.at(-1)?.event === 3);
        assert(first.events.every((event) => event.event !== 1));
    }
    assert.equal(unwrap(await value.api.pause(value.handle)).state, "paused");
    if (value.tracker) {
        await tracker_stopped(() => value.tracker?.sessions.at(-1)?.events);
    }
    const announcements = value.tracker?.sessions.reduce(
        (count, session) => count + session.events.length,
        0
    );
    unwrap(await value.api.resume(value.handle));
    await complete(value, generation);
    const all = await update(value, [7, 7, 7]);
    const result = await complete(value, all);
    assert.equal(result.selected_files, 7n);
    assert.equal(result.target_bytes, BigInt(file_bytes * 2));
    assert.equal(value.source.watch.connections, before.connections);
    assert.equal(value.source.watch.attempts, before.attempts);
    assert.equal(value.source.watch.requests.length, before.requests);
    if (value.tracker) {
        assert.equal(value.tracker.sessions.length, 2);
        assert.equal(
            value.tracker.sessions.reduce((count, session) => count + session.events.length, 0),
            announcements
        );
    }
    for (const index of [0, 1, 2] as const) {
        await exact(value, index);
    }
}

async function start(
    api: Engine,
    source: Source,
    route: Route,
    output: string,
    announcer?: Announcer
): Promise<number> {
    const common = { dynamic_selection: true, output_path: output, transport: source.transport };
    return unwrap(
        await (route === "direct"
            ? api.start_v2({
                  ...common,
                  peer_address: source.address,
                  selected_files: [0],
                  torrent: source.value.torrent,
              })
            : api.start({
                  ...common,
                  magnet:
                      `${source.magnet(route)}&so=0` +
                      (announcer ? `&tr=${encodeURIComponent(announcer.url)}` : ""),
              }))
    );
}

async function scenario(api: Engine, hybrid: boolean, route: Route, transport: "tcp" | "utp") {
    const source = new Source(hybrid, transport);
    let handle: number | undefined;
    let announcer: Announcer | undefined;
    try {
        await source.listen(api);
        if (route !== "direct") {
            const v2_hash = source.value.hash.subarray(0, 20);
            const hash = route === "btih" ? source.value.hash_v1 : v2_hash;
            const mirror = route === "btih" ? v2_hash : source.value.hash_v1;
            const port = Number(source.address.split(":").at(-1));
            const completed = () => {
                for (const [index, name] of names.entries()) {
                    assert.deepEqual(
                        readFileSync(join(source.directory, "output", name)),
                        source.value.data[index] ?? Buffer.alloc(0)
                    );
                }
            };
            announcer = new PolicyTracker(hash, port, completed, hybrid ? mirror : undefined);
            await announcer.listen();
        }
        const output = join(source.directory, "output");
        handle = await start(api, source, route, output, announcer);
        const value = { api, handle, output, source, tracker: announcer };
        await initial(value, route);
        const retained = await promote(value);
        await empty_and_cached(value, retained);
        await failure(value);
        const generation = await new_work(value);
        await resume_active(value, generation);
        await offline(value);
        unwrap(await api.remove(handle));
        handle = undefined;
        assert.equal((await api.file_policy(value.handle)).error?.code, "InvalidTransferHandle");
        if (announcer) {
            const { sessions } = announcer;
            await tracker_stopped(() => sessions.at(-1)?.events);
            const latest = sessions.at(-1);
            assert(latest && latest.events.at(-1)?.event === 3);
            assert.equal(latest.events.at(-1)?.left, 0n);
            assert.equal(latest.events.filter((event) => event.event === 1).length, 1);
        }
        source.healthy();
        assert.equal(announcer?.failure ?? null, null);
        process.stdout.write(
            `SDK v2 policy ${transport}/${hybrid ? "hybrid" : "pure"}/${route}: passed\n`
        );
    } finally {
        await dispose([
            async () => {
                if (handle !== undefined) {
                    unwrap(await api.remove(handle));
                }
            },
            async () => {
                await announcer?.close();
            },
            () => source.close(),
        ]);
    }
}

async function admission(api: Engine, source: Source): Promise<void> {
    const common = {
        dynamic_selection: true,
        output_path: join(source.directory, "automatic"),
        seed_after_download: { peer_timeout_ms: 0 },
        transport: source.transport,
    };
    const direct = await api.start_v2({
        ...common,
        peer_address: source.address,
        torrent: source.value.torrent,
    });
    assert.equal(direct.error?.code, "InvalidTimeout");
    const magnet = await api.start({ ...common, magnet: source.magnet("btmh") });
    assert.equal(magnet.error?.code, "InvalidTimeout");
    await assert.rejects(stat(common.output_path), { code: "ENOENT" });
    assert.equal(source.watch.connections, 0);
}

async function legacy(api: Engine, hybrid: boolean, transport: "tcp" | "utp"): Promise<void> {
    const source = new Source(hybrid, transport);
    let handle: number | undefined;
    try {
        await source.listen(api);
        await admission(api, source);
        source.allow([0, 1, 2, 3, 4, 5]);
        handle = unwrap(
            await api.start_v2({
                output_path: join(source.directory, "legacy"),
                peer_address: source.address,
                torrent: source.value.torrent,
                transport,
            })
        );
        const owned = handle;
        const snapshot = await until(
            () => api.snapshot(owned),
            (result) => {
                assert.equal(result.error, null);
                assert.notEqual(result.data?.state, "failed");
                return result.data?.state === "complete";
            }
        );
        assert.equal(unwrap(snapshot).verified_bytes, BigInt(file_bytes * 2));
        assert.equal((await api.file_policy(handle)).error?.code, "FilePolicyNotEnabled");
        const result = await api.set_file_priorities(handle, [0, 7, 0]);
        assert.equal(result.error?.code, "FilePolicyNotEnabled");
        const value = { api, handle, output: join(source.directory, "legacy"), source };
        for (const index of [0, 1, 2] as const) {
            await exact(value, index);
        }
        source.healthy();
    } finally {
        await dispose([
            async () => {
                if (handle !== undefined) {
                    unwrap(await api.remove(handle));
                }
            },
            () => source.close(),
        ]);
    }
}

async function empty_origin(api: Engine): Promise<void> {
    const source = new Source(false, "tcp");
    let announcer: PolicyTracker | undefined;
    let handle: number | undefined;
    try {
        await source.listen(api);
        announcer = new PolicyTracker(
            source.value.hash.subarray(0, 20),
            Number(source.address.split(":").at(-1)),
            () => {
                throw new Error("InitialEmptySelectionCompletedAnnounce");
            }
        );
        await announcer.listen();
        const output = join(source.directory, "empty-origin");
        handle = unwrap(
            await api.start({
                dynamic_selection: true,
                magnet:
                    `magnet:?xt=urn:btmh:1220${source.value.hash.toString("hex")}` +
                    `&tr=${encodeURIComponent(announcer.url)}&so=2`,
                output_path: output,
            })
        );
        const value = { api, handle, output, source, tracker: announcer };
        await until(
            () => api.metadata(value.handle),
            (result) => result.error === null
        );
        await empty_observations(value, announcer);
        process.stdout.write("SDK v2 policy tcp/pure/empty-origin: passed\n");
    } finally {
        await dispose([
            async () => {
                if (handle !== undefined) {
                    unwrap(await api.remove(handle));
                }
            },
            async () => {
                await announcer?.close();
            },
            () => source.close(),
        ]);
    }
}

async function empty_observations(value: Case, announcer: Announcer): Promise<void> {
    const snapshot = await until(
        () => policy(value),
        (result) => result.completed_generation === result.applied_generation
    );
    const selected = await complete(value, snapshot.completed_generation);
    assert.equal(selected.selected_files, 4n);
    assert.equal(selected.target_bytes, 0n);
    const metadata = unwrap(await value.api.metadata(value.handle));
    assert.equal(metadata.length_bytes, 524_290n);
    assert.equal(metadata.meta_version, 2);
    const cursor = announcer.sessions[0]?.events.length ?? 0;
    await tracker_left(value, 524_290n, false, cursor);
    assert.equal(value.source.watch.metadata_requests, 1);
    assert.equal(value.source.watch.layer_requests, 2);
    assert.equal(value.source.watch.connections, 2);
    assert.equal(value.source.watch.requests.length, 0);
    await exact(value, 2);
    for (const name of names.slice(0, 2)) {
        await assert.rejects(stat(join(value.output, name)), { code: "ENOENT" });
    }
    assert.equal(unwrap(await value.api.pause(value.handle)).state, "paused");
    await tracker_stopped(() => announcer.sessions[0]?.events);
    const [session] = announcer.sessions;
    assert(session && announcer.sessions.length === 1);
    assert.equal(session.events.at(-1)?.event, 3);
    assert.equal(session.events.at(-1)?.left, 524_290n);
    assert(session.events.every((event) => event.event !== 1 && event.downloaded === 0n));
    assert.equal(announcer.failure, null);
    value.source.healthy();
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const api: Engine = await plaintext(unwrap(await create(addon)));
    unwrap(await api.apply_settings({ min_announce_interval: 0 }));
    const choice = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7) ?? "all";
    let cases = 0;
    try {
        if (choice === "all" || choice === "tcp/pure/empty-origin") {
            await empty_origin(api);
            cases += 1;
        }
        for (const transport of ["tcp", "utp"] as const) {
            if (choice === "all" || choice === "legacy") {
                await legacy(api, false, transport);
                await legacy(api, true, transport);
                cases += 2;
            }
            for (const [hybrid, route] of [
                [false, "direct"],
                [false, "btmh"],
                [true, "direct"],
                [true, "btmh"],
                [true, "btih"],
                [true, "dual"],
            ] as const) {
                const name = `${transport}/${hybrid ? "hybrid" : "pure"}/${route}`;
                if (choice === "all" || choice === name) {
                    await scenario(api, hybrid, route, transport);
                    cases += 1;
                }
            }
        }
    } finally {
        unwrap(await api.close());
    }
    assert(cases > 0, "UnknownCase");
    process.stdout.write(`SDK v2 dynamic file policy ${runtime}: ${cases} cases passed\n`);
}

await main();
