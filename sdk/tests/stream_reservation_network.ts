import assert from "node:assert/strict";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { skipped_v1 } from "./v1_reservation_case.ts";
import { Source } from "./v2_file_policy_fixture.ts";

const addon = resolve(
    process.argv.find((argument) => argument.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

async function skipped_v2(
    engine: Engine,
    hybrid: boolean,
    transport: "tcp" | "utp"
): Promise<void> {
    const source = new Source(hybrid, transport);
    let handle: number | undefined;
    try {
        await source.listen(engine);
        handle = unwrap(
            await engine.start_v2({
                dynamic_selection: true,
                output_path: join(source.directory, "reserved"),
                peer_address: source.address,
                selected_files: [],
                torrent: source.value.torrent,
                transport,
            })
        );
        const receiver = handle;
        await until(
            async () => unwrap(await engine.file_policy(receiver)),
            (policy) => policy.completed_generation === 1n
        );
        const range = unwrap(
            await engine.reserve_range(receiver, {
                file_index: 1,
                length_bytes: 257n,
                offset_bytes: 0n,
                ttl_ms: 30_000,
            })
        );
        await read_reserved(engine, receiver, source, range.token);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await source.close();
    }
}

async function read_reserved(engine: Engine, handle: number, source: Source, token: bigint) {
    const fence = unwrap(await engine.request_read_fence(handle, token));
    await until(
        async () => {
            source.healthy();
            const snapshot = unwrap(await engine.snapshot(handle));
            assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "TransferFailed");
            return source.watch.requests;
        },
        (requests) => requests.length >= 8
    );
    const requested = source.watch.requests.map((request) => request.piece);
    assert(requested.slice(0, 8).every((piece) => piece === 3));
    assert(requested.every((piece) => piece >= 3));
    source.allow([3]);
    await until(
        async () => unwrap(await engine.read_fence(handle, fence.ticket)),
        (value) => value.status === "ready"
    );
    const bytes = unwrap(
        await engine.read_reserved(handle, {
            fence: fence.ticket,
            length_bytes: 257n,
            offset_bytes: 0n,
            reservation: token,
        })
    );
    assert.deepEqual(Buffer.from(bytes), source.value.data[1].subarray(0, 257));
    assert.equal(unwrap(await engine.snapshot(handle)).state, "running");
    const policy = unwrap(await engine.file_policy(handle));
    assert.deepEqual(policy.applied_priorities, [0, 0, 0]);
    assert.equal(policy.target_bytes, 0n);
    assert.equal(policy.requested_generation, 1n);
    assert.equal(
        (await engine.read(handle, { file_index: 1, length_bytes: 1, offset_bytes: 0n })).error
            ?.code,
        "FileNotSelected"
    );
    assert(unwrap(await engine.release_range(handle, token)));
    assert.equal(unwrap(await engine.release_range(handle, token)), false);
    await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.state === "complete"
    );
    await paused_reader(engine, handle);
}

async function paused_reader(engine: Engine, handle: number): Promise<void> {
    const reservation = unwrap(
        await engine.reserve_range(handle, {
            file_index: 1,
            length_bytes: 257n,
            lookahead_bytes: 0,
            offset_bytes: 0n,
        })
    );
    const fence = unwrap(await engine.request_read_fence(handle, reservation.token));
    await until(
        async () => unwrap(await engine.read_fence(handle, fence.ticket)),
        (value) => value.status === "ready"
    );
    unwrap(await engine.pause(handle));
    assert.equal(
        unwrap(await engine.reservation_snapshot(handle, reservation.token)).status,
        "released"
    );
    assert.equal(unwrap(await engine.read_fence(handle, fence.ticket)).status, "cancelled");
    unwrap(await engine.resume(handle));
    assert.equal(
        (
            await engine.read_reserved(handle, {
                fence: fence.ticket,
                length_bytes: 257n,
                offset_bytes: 0n,
                reservation: reservation.token,
            })
        ).error?.code,
        "StreamNotReady"
    );
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const transport = process.argv.includes("--transport=utp") ? "utp" : "tcp";
    const backend = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? backend.create_bun_engine : backend.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        if (transport === "tcp" && !process.argv.includes("--v2-only")) {
            await skipped_v1(engine);
        }
        if (!process.argv.includes("--v1-only")) {
            await skipped_v2(engine, false, transport);
            await skipped_v2(engine, true, transport);
        }
    } finally {
        unwrap(await engine.close());
    }
    process.stdout.write(`SDK independent stream reservations ${runtime}/${transport}: passed\n`);
}

await main();
