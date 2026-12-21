import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine, FilePolicySnapshot } from "../src/types.ts";
import { data, files, hash, Pair, until } from "./file_policy_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const cli = resolve(
    process.argv.find((arg) => arg.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);

type Case = { api: Engine; pair: Pair; handle: number; output: string };

async function policy(value: Case): Promise<FilePolicySnapshot> {
    value.pair.healthy();
    const snapshot = unwrap(await value.api.file_policy(value.handle));
    assert.equal(snapshot.file_count, files.length);
    assert(snapshot.completed_generation <= snapshot.applied_generation);
    assert(snapshot.applied_generation <= snapshot.requested_generation);
    assert(snapshot.invalidated_pieces <= 5 && snapshot.recovered_pieces <= 5);
    assert(snapshot.created_files <= 31n);
    return snapshot;
}

async function applied(value: Case, generation: bigint): Promise<FilePolicySnapshot> {
    return await until(
        () => policy(value),
        (snapshot) => {
            assert.equal(snapshot.error, null);
            return snapshot.applied_generation === generation && !snapshot.applying;
        }
    );
}

async function finished(value: Case, generation: bigint): Promise<FilePolicySnapshot> {
    const result = await until(
        () => policy(value),
        (snapshot) => {
            assert.equal(snapshot.error, null);
            return snapshot.completed_generation === generation;
        }
    );
    assert.equal(result.verified_target_bytes, result.target_bytes);
    assert.equal(result.verified_selected_piece_count, result.selected_piece_count);
    const state = unwrap(await value.api.snapshot(value.handle));
    assert.equal(state.state, "complete");
    return result;
}

async function update(
    value: Case,
    priorities: readonly number[],
    first_last = false
): Promise<bigint> {
    const before = await policy(value);
    const requested = unwrap(
        await value.api.set_file_priorities(value.handle, priorities, { first_last })
    );
    assert.equal(requested.requested_generation, before.requested_generation + 1n);
    assert.deepEqual(requested.priorities, priorities);
    assert.equal(requested.requested_first_last, first_last);
    return requested.requested_generation;
}

async function exact(value: Case, index: number): Promise<void> {
    const file = files[index];
    assert(file);
    assert.deepEqual(
        await readFile(join(value.output, file.name)),
        data.subarray(file.offset, file.offset + file.length)
    );
}

async function read_high(value: Case): Promise<Uint8Array> {
    const bytes = unwrap(
        await value.api.read(value.handle, {
            file_index: 3,
            length_bytes: 257,
            offset_bytes: 0n,
        })
    );
    assert.deepEqual(Buffer.from(bytes), data.subarray(131_072, 131_329));
    return bytes;
}

async function invalid(value: Case): Promise<void> {
    const before = await policy(value);
    for (const priorities of [[], [4], [4, 4, 4, 4, 4, 4]]) {
        const result = await value.api.set_file_priorities(value.handle, priorities);
        assert.equal(result.error?.code, "FilePriorityCountMismatch");
    }
    for (const priority of [-1, 8, 1.5, Number.NaN]) {
        const result = await value.api.set_file_priorities(value.handle, [4, 4, priority, 4, 4]);
        assert.equal(result.error?.code, "InvalidFilePriority");
    }
    assert.equal((await policy(value)).requested_generation, before.requested_generation);
}

async function initial(value: Case): Promise<void> {
    const metadata = await until(
        () => value.api.metadata(value.handle),
        (result) => result.error === null
    );
    const catalog = unwrap(metadata);
    assert.equal(catalog.info_hash, hash.toString("hex"));
    assert.equal(catalog.files.length, files.length);
    await until(
        () => value.pair.model.requests,
        (requests) => {
            value.pair.healthy();
            return requests.filter((request) => request.piece === 0).length >= 8;
        }
    );
    assert(value.pair.model.requests.every((request) => request.piece === 0));
    const snapshot = await policy(value);
    assert.equal(snapshot.selected_files, 1n);
    assert.equal(snapshot.target_bytes, 131_071n);
    assert.equal(value.pair.model.metadata_count, 1);
    for (const file of files.slice(1)) {
        await assert.rejects(stat(join(value.output, file.name)), { code: "ENOENT" });
    }
    await invalid(value);
}

async function burst(value: Case, priorities: readonly number[]): Promise<bigint> {
    const before = await policy(value);
    const results = await Promise.all(
        Array.from({ length: 7 }, () =>
            value.api.set_file_priorities(value.handle, priorities, { first_last: false })
        )
    );
    const generations: bigint[] = [];
    for (const result of results) {
        if (result.error) {
            assert.equal(result.error.code, "FilePolicyBusy");
        } else {
            generations.push(result.data.requested_generation);
            assert.deepEqual(result.data.priorities, priorities);
        }
    }
    assert(generations.length >= 1);
    generations.sort((left, right) => (left < right ? -1 : 1));
    for (const [index, generation] of generations.entries()) {
        assert.equal(generation, before.requested_generation + BigInt(index) + 1n);
    }
    const last = generations.at(-1);
    assert(last !== undefined);
    return last;
}

async function high(value: Case): Promise<Uint8Array> {
    const cursor = value.pair.model.requests.length;
    const generation = await burst(value, [0, 0, 0, 7, 4]);
    const selected = await applied(value, generation);
    assert.equal(selected.selected_files, 24n);
    assert.equal(selected.target_bytes, 393_217n);
    const tcp = value.pair.transport === "tcp";
    const requests = await until(
        () => value.pair.model.requests.slice(cursor),
        (items) => {
            value.pair.healthy();
            return tcp ? both_high(items) : items.some((item) => [1, 2].includes(item.piece));
        }
    );
    const selected_from = requests.findIndex((request) => request.piece !== 0);
    const observed = JSON.stringify(requests.slice(0, 16));
    const first_selected = new Map<number, number>();
    for (const request of requests.slice(selected_from)) {
        if (!first_selected.has(request.connection)) {
            first_selected.set(request.connection, request.piece);
        }
    }
    assert(
        [...first_selected.values()].some((piece) => piece === 1 || piece === 2),
        observed
    );
    assert(
        requests.slice(selected_from).every((request) => request.piece !== 0),
        observed
    );
    assert.equal(value.pair.model.metadata_count, 1);
    if (tcp) {
        value.pair.release(1);
        value.pair.release(2);
        await until(
            () => policy(value),
            (snapshot) => snapshot.verified_target_bytes === 262_144n
        );
        assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
        const bytes = await read_high(value);
        value.pair.release();
        await finished(value, generation);
        return bytes;
    }
    value.pair.release();
    await finished(value, generation);
    const released = value.pair.model.requests.slice(cursor);
    assert(both_high(released));
    assert(released.every((request) => request.piece !== 0));
    return await read_high(value);
}

function both_high(requests: readonly { piece: number }[]): boolean {
    return requests.some((item) => item.piece === 1) && requests.some((item) => item.piece === 2);
}

async function empty_and_offline(value: Case, retained: Uint8Array): Promise<void> {
    const before = unwrap(await value.api.snapshot(value.handle));
    const empty_generation = await update(value, [0, 0, 0, 0, 0]);
    const empty = await finished(value, empty_generation);
    assert.equal(empty.selected_files, 0n);
    assert.equal(empty.target_bytes, 0n);
    const excluded = await value.api.read(value.handle, {
        file_index: 3,
        length_bytes: 1,
        offset_bytes: 0n,
    });
    assert.equal(excluded.error?.code, "FileNotSelected");
    value.pair.offline(true);
    const { connections } = value.pair.model;
    const generation = await update(value, [0, 0, 0, 4, 0], true);
    const selected = await finished(value, generation);
    assert.equal(selected.first_last, true);
    assert.equal(selected.selected_files, 8n);
    assert.equal(selected.target_bytes, 262_144n);
    assert.equal(value.pair.model.connections, connections);
    assert.equal(value.pair.model.metadata_count, 1);
    const after = unwrap(await value.api.snapshot(value.handle));
    assert(after.written_bytes >= before.written_bytes);
    if (before.received_bytes !== null && after.received_bytes !== null) {
        assert(after.received_bytes >= before.received_bytes);
    }
    assert.deepEqual(Buffer.from(retained), data.subarray(131_072, 131_329));
    await exact(value, 3);
    await exact(value, 4);
}

async function materialization_failure(value: Case): Promise<void> {
    const before = await policy(value);
    await mkdir(join(value.output, "b"));
    try {
        const generation = await update(value, [0, 7, 7, 4, 0]);
        const failed = await until(
            () => policy(value),
            (snapshot) => snapshot.requested_generation === generation && snapshot.error !== null
        );
        assert.equal(failed.applied_generation, before.applied_generation);
        assert.deepEqual(failed.applied_priorities, before.applied_priorities);
        assert.equal(failed.selected_files, 8n);
        await read_high(value);
    } finally {
        await rm(join(value.output, "b"), { force: true, recursive: true });
    }
}

async function boundary(value: Case): Promise<void> {
    value.pair.offline(false);
    value.pair.gate();
    const cursor = value.pair.model.requests.length;
    const generation = await update(value, [0, 7, 7, 4, 0]);
    const selected = await applied(value, generation);
    assert.equal(selected.selected_files, 14n);
    assert.equal(selected.target_bytes, 262_145n);
    assert(selected.completed_generation < generation);
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    const requests = await until(
        () => value.pair.model.requests.slice(cursor),
        (items) => {
            value.pair.healthy();
            return items.length >= 8;
        }
    );
    assert(requests.every((request) => request.piece === 0));
    value.pair.release(0);
    await finished(value, generation);
    await exact(value, 1);
    await exact(value, 2);
    await exact(value, 3);
    assert.equal((await stat(join(value.output, "a"))).size, 0);
    value.pair.offline(true);
    const { connections } = value.pair.model;
    const recovered_generation = await update(value, [4, 4, 7, 4, 0]);
    const recovered = await finished(value, recovered_generation);
    assert.equal(recovered.target_bytes, 393_216n);
    assert.equal(value.pair.model.connections, connections);
    assert.equal(value.pair.model.metadata_count, 1);
    for (const index of [0, 1, 2, 3]) {
        await exact(value, index);
    }
}

async function lifecycle(value: Case): Promise<void> {
    const before = await policy(value);
    assert.equal(unwrap(await value.api.pause(value.handle)).state, "paused");
    unwrap(await value.api.resume(value.handle));
    const after = await finished(value, before.completed_generation);
    assert.deepEqual(after.applied_priorities, before.applied_priorities);
    await exact(value, 0);
}

async function legacy(api: Engine, pair: Pair, directory: string): Promise<void> {
    const handle = unwrap(
        await api.start({
            magnet: `${pair.uri}&so=0`,
            output_path: join(directory, "legacy"),
            transport: pair.transport,
        })
    );
    try {
        await until(
            () => api.metadata(handle),
            (result) => result.error === null
        );
        const result = await api.set_file_priorities(handle, [4, 0, 0, 0, 0]);
        assert.equal(result.error?.code, "FilePolicyNotEnabled");
    } finally {
        unwrap(await api.remove(handle));
    }
}

async function admission(api: Engine, pair: Pair, directory: string): Promise<void> {
    const automatic = await api.start({
        dynamic_selection: true,
        magnet: pair.uri,
        output_path: join(directory, "automatic"),
        seed_after_download: { peer_timeout_ms: 0 },
        transport: pair.transport,
    });
    assert.equal(automatic.error?.code, "InvalidTimeout");
    await assert.rejects(stat(join(directory, "automatic")), { code: "ENOENT" });
}

async function network(api: Engine, transport: "tcp" | "utp"): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), `zt-file-policy-${transport}-`));
    const pair = new Pair(transport);
    let handle: number | undefined;
    let failure: unknown;
    try {
        await pair.listen(directory, cli);
        await admission(api, pair, directory);
        const output = join(directory, "dynamic");
        handle = unwrap(
            await api.start({
                dynamic_selection: true,
                magnet: `${pair.uri}&so=0`,
                output_path: output,
                transport,
            })
        );
        const value = { api, handle, output, pair };
        await initial(value);
        const retained = await high(value);
        await empty_and_offline(value, retained);
        await materialization_failure(value);
        await boundary(value);
        await lifecycle(value);
        unwrap(await api.remove(handle));
        handle = undefined;
        assert.equal((await api.file_policy(value.handle)).error?.code, "InvalidTransferHandle");
        pair.offline(false);
        pair.release();
        await legacy(api, pair, directory);
        pair.healthy();
        process.stdout.write(`SDK dynamic file policy ${transport}: passed\n`);
    } catch (error) {
        failure = error;
        throw error;
    } finally {
        await cleanup(api, pair, directory, handle, failure);
    }
}

async function cleanup(
    api: Engine,
    pair: Pair,
    directory: string,
    handle: number | undefined,
    failure: unknown
): Promise<void> {
    const errors: unknown[] = [];
    const tasks = [
        async () => {
            if (handle !== undefined) {
                unwrap(await api.remove(handle));
            }
        },
        () => pair.close(),
        () => rm(directory, { force: true, recursive: true }),
    ];
    for (const task of tasks) {
        try {
            await task();
        } catch (error) {
            errors.push(error);
        }
    }
    if (errors.length > 0) {
        const causes = failure === undefined ? errors : [failure, ...errors];
        throw new AggregateError(causes, "FilePolicyCleanupFailed");
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const api: Engine = await plaintext(unwrap(await create(addon)));
    unwrap(await api.apply_settings({ allow_multiple_connections_per_ip: true }));
    try {
        await network(api, "tcp");
        await network(api, "utp");
    } finally {
        unwrap(await api.close());
    }
    assert.equal((await api.file_policy(1)).error?.code, "EngineClosed");
    process.stdout.write(`SDK dynamic file policy ${runtime}: passed\n`);
}

await main();
