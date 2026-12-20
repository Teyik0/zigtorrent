import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { cleanup_clients, until } from "./auto_seed_fixture.ts";
import {
    type Case,
    check,
    complete,
    mask,
    ownership,
    piece_lengths,
    type Retained,
    retain,
    retained,
    selected,
} from "./availability_fixture.ts";
import {
    DynamicSource,
    type Factory,
    type Format,
    type Transport,
} from "./dynamic_seed_fixture.ts";
import { data, piece_bytes } from "./file_policy_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

const addon = resolve(
    process.argv.find((argument) => argument.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../native/zigtorrent.node", import.meta.url))
);
const cli = resolve(
    process.argv.find((argument) => argument.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);
const chosen = process.argv.find((argument) => argument.startsWith("--case="))?.slice(7) ?? "all";

async function admission(api: Engine): Promise<void> {
    assert.equal((await api.availability(1)).error?.code, "InvalidTransferHandle");
}

async function metadata(value: Case): Promise<void> {
    const result = await until(
        () => value.api.metadata(value.handle),
        (snapshot) => snapshot.error === null
    );
    const catalog = unwrap(result);
    assert.equal(catalog.piece_count, value.lengths.length);
    assert.equal(catalog.piece_length_bytes, BigInt(piece_bytes));
    assert.equal(catalog.length_bytes, value.source.pair ? 524_289n : 524_290n);
    if (value.source.pair) {
        assert.equal(catalog.files.length, 5);
        assert.equal(catalog.meta_version ?? 1, 1);
    } else {
        assert.equal(catalog.meta_version, 2);
        assert(catalog.meta_version === 2);
        assert.deepEqual(
            catalog.files.map((file) => file.piece_start),
            [0, 3, 6]
        );
        assert.deepEqual(
            catalog.files.map((file) => file.piece_count),
            [3, 3, 0]
        );
        if (value.source.format === "hybrid") {
            assert.equal(catalog.hybrid, true);
            assert(catalog.hybrid);
            assert.equal(catalog.v1_length_bytes, catalog.length_bytes + 131_071n);
        }
    }
}

async function initial(value: Case): Promise<Retained> {
    await metadata(value);
    await until(
        () => value.source.requests(),
        (requests) => {
            value.source.healthy();
            return requests.filter((request) => request.piece === 0).length >= 8;
        }
    );
    const empty = await mask(value, 0);
    assert.equal(empty.verified_bytes, 0n);
    assert.equal(empty.verified_piece_count, 0);
    value.source.allow([0]);
    const first = retain(await mask(value, 0x80));
    assert.equal(first.snapshot.verified_bytes, 131_072n);
    assert.equal(first.snapshot.verified_piece_count, 1);
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    await ownership(value, first);
    return first;
}

async function empty_selection(value: Case): Promise<void> {
    await selected(value, value.source.priorities(false));
    await complete(value);
    const availability = await mask(value, 0x80);
    const policy = unwrap(await value.api.file_policy(value.handle));
    assert.equal(policy.selected_files, 0n);
    assert.equal(policy.target_bytes, 0n);
    assert.equal(policy.verified_target_bytes, 0n);
    assert.equal(availability.verified_bytes, 131_072n);
    const snapshot = unwrap(await value.api.snapshot(value.handle));
    assert.equal(snapshot.total_bytes, value.source.pair ? availability.total_bytes : 0n);
    assert.equal(snapshot.verified_bytes, value.source.pair ? availability.verified_bytes : 0n);
}

async function short_tail(value: Case): Promise<Retained> {
    const owner = unwrap(
        await value.api.reserve_range(value.handle, {
            file_index: value.source.pair ? 4 : 0,
            length_bytes: 1n,
            lookahead_bytes: 0,
            offset_bytes: value.source.pair ? 131_072n : 262_144n,
            ttl_ms: 30_000,
        })
    );
    const fence = unwrap(await value.api.request_read_fence(value.handle, owner.token));
    const index = value.source.pair ? 4 : 2;
    await until(
        () => value.source.requests(),
        (requests) => requests.some((request) => request.piece === index)
    );
    assert.equal(unwrap(await value.api.read_fence(value.handle, fence.ticket)).status, "pending");
    value.source.allow([0, index]);
    const snapshot = retain(await mask(value, value.source.pair ? 0x88 : 0xa0));
    assert.equal(snapshot.snapshot.verified_bytes, 131_073n);
    assert.equal(snapshot.snapshot.verified_piece_count, 2);
    await until(
        async () => unwrap(await value.api.read_fence(value.handle, fence.ticket)),
        (result) => {
            assert.notEqual(result.status, "failed", result.error?.message ?? "FenceFailed");
            return result.status === "ready";
        }
    );
    const bytes = unwrap(
        await value.api.read_reserved(value.handle, {
            fence: fence.ticket,
            length_bytes: 1n,
            offset_bytes: value.source.pair ? 131_072n : 262_144n,
            reservation: owner.token,
        })
    );
    const expected = value.source.source?.value.data[0] ?? data;
    assert.deepEqual(Buffer.from(bytes), expected.subarray(-1));
    assert(unwrap(await value.api.release_range(value.handle, owner.token)));
    await complete(value);
    return snapshot;
}

async function reselect(value: Case): Promise<Retained> {
    const cursor = value.source.requests().length;
    await selected(value, value.source.priorities(true));
    const first_piece = value.source.pair ? 1 : 3;
    const tail_piece = value.source.pair ? 4 : 2;
    await until(
        () => value.source.requests().slice(cursor),
        (requests) => requests.some((request) => request.piece === first_piece)
    );
    await mask(value, value.source.pair ? 0x88 : 0xa0);
    value.source.allow([0, tail_piece, first_piece]);
    const partial = await mask(value, value.source.pair ? 0xc8 : 0xb0);
    assert.equal(partial.verified_bytes, 262_145n);
    assert.equal(partial.verified_piece_count, 3);
    assert.equal(unwrap(await value.api.snapshot(value.handle)).state, "running");
    const policy = unwrap(await value.api.file_policy(value.handle));
    assert.equal(policy.verified_target_bytes, 131_072n);
    value.source.allow(value.source.pair ? [0, 1, 2, 4] : [0, 2, 3, 4, 5]);
    const last = retain(await mask(value, value.source.pair ? 0xe8 : 0xbc));
    await complete(value);
    assert.equal(last.snapshot.verified_piece_count, value.source.pair ? 4 : 5);
    assert.equal(last.snapshot.verified_bytes, value.source.pair ? 393_217n : 393_218n);
    assert.deepEqual(
        await readFile(join(value.source.directory, "download", value.source.selected_path())),
        value.source.selected_expected()
    );
    await ownership(value, last);
    return last;
}

async function offline_resume(value: Case, last: Retained): Promise<void> {
    await value.source.offline();
    const requests = value.source.requests().length;
    const before = unwrap(await value.api.availability(value.handle));
    assert.equal(unwrap(await value.api.pause(value.handle)).state, "paused");
    const paused = unwrap(await value.api.availability(value.handle));
    check(value, paused);
    assert.deepEqual(paused.piece_bits, before.piece_bits);
    unwrap(await value.api.resume(value.handle));
    await complete(value);
    const resumed = await mask(value, last.bits[0] ?? 0);
    assert.equal(resumed.verified_bytes, last.snapshot.verified_bytes);
    assert.equal(resumed.verified_piece_count, last.snapshot.verified_piece_count);
    assert.equal(unwrap(await value.api.snapshot(value.handle)).written_bytes, 0n);
    assert.equal(value.source.requests().length, requests);
}

async function capacity(value: Case, output_path: string): Promise<Retained | undefined> {
    const seed = value.source.source?.seed_handle;
    if (seed === undefined) {
        return;
    }
    const snapshot = unwrap(await value.api.availability(seed));
    check(value, snapshot);
    assert.equal(snapshot.verified_piece_count, 6);
    assert.equal(snapshot.piece_bits[0], 0xfc);
    const result = await value.api.start({
        dynamic_selection: true,
        magnet: value.source.uri(),
        output_path,
        transport: value.source.transport,
    });
    assert.equal(result.error?.code, "TransferCapacityExceeded");
    return retain(snapshot);
}

async function close_case(
    api: Engine,
    source: DynamicSource,
    handle: number | undefined,
    failure: unknown
): Promise<void> {
    const errors: unknown[] = [];
    for (const action of [
        async () => {
            if (handle !== undefined) {
                unwrap(await api.remove(handle));
            }
        },
        () => source.close(),
        async () => unwrap(await api.close()),
    ]) {
        try {
            await action();
        } catch (error) {
            errors.push(error);
        }
    }
    if (errors.length > 0) {
        throw new AggregateError(
            failure === undefined ? errors : [failure, ...errors],
            "AvailabilityCleanupFailed"
        );
    }
}

async function scenario(factory: Factory, directory: string, format: Format, transport: Transport) {
    const api = await factory();
    const source = new DynamicSource(format, transport, directory);
    let handle: number | undefined;
    let removed_handle: number | undefined;
    let failure: unknown;
    const saved: Retained[] = [];
    try {
        await admission(api);
        await source.listen(api, cli);
        handle = unwrap(
            await api.start({
                dynamic_selection: true,
                magnet: source.uri(),
                output_path: join(source.directory, "download"),
                timeout_ms: 8000,
                transport,
            })
        );
        removed_handle = handle;
        const value: Case = { api, handle, lengths: piece_lengths(source), source };
        const seed = await capacity(value, join(source.directory, "overflow"));
        if (seed) {
            saved.push(seed);
        }
        saved.push(await initial(value));
        await empty_selection(value);
        saved.push(await short_tail(value));
        saved.push(await reselect(value));
        const last = saved.at(-1);
        assert(last);
        await offline_resume(value, last);
        retained(saved);
        unwrap(await api.remove(handle));
        handle = undefined;
        assert.equal((await api.availability(value.handle)).error?.code, "InvalidTransferHandle");
        retained(saved);
    } catch (error) {
        failure = error;
        throw error;
    } finally {
        await close_case(api, source, handle, failure);
    }
    retained(saved);
    assert(removed_handle !== undefined);
    assert.equal((await api.availability(removed_handle)).error?.code, "EngineClosed");
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const factory: Factory = async () =>
        await plaintext(
            unwrap(
                await (runtime === "bun"
                    ? binding.create_bun_engine(addon, { network_autostart: false })
                    : binding.create_native_engine(addon, { network_autostart: false }))
            )
        );
    if (process.argv.includes("--admission-only")) {
        const api = await factory();
        try {
            await admission(api);
        } finally {
            unwrap(await api.close());
        }
        process.stdout.write(`SDK availability ${runtime}: admission passed\n`);
        return;
    }
    const directory = await mkdtemp(join(tmpdir(), "zt-availability-"));
    let count = 0;
    try {
        for (const transport of ["tcp", "utp"] as const) {
            for (const format of ["v1", "v2", "hybrid"] as const) {
                if (chosen !== "all" && chosen !== `${transport}/${format}`) {
                    continue;
                }
                await scenario(factory, join(directory, String(count++)), format, transport);
                process.stdout.write(
                    `SDK availability ${runtime} ${transport}/${format}: passed\n`
                );
            }
        }
        assert(count > 0, `UnknownCase:${chosen}`);
    } finally {
        cleanup_clients();
        await rm(directory, { force: true, recursive: true });
    }
    process.stdout.write(`SDK availability ${runtime}: ${count} cases passed\n`);
}

await main();
