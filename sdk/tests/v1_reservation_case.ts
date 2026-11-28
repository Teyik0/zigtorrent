import assert from "node:assert/strict";
import { mkdtemp, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Engine, ReservedRead } from "../src/types.ts";
import { data, Pair, until } from "./file_policy_fixture.ts";
import { unwrap } from "./unwrap.ts";

export async function skipped_v1(engine: Engine): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-reserved-v1-"));
    const pair = new Pair("tcp");
    let handle: number | undefined;
    try {
        await pair.listen(directory, "");
        const output = join(directory, "target");
        handle = unwrap(
            await engine.start({
                dynamic_selection: true,
                magnet: `${pair.uri}&so=0`,
                output_path: output,
            })
        );
        const receiver = handle;
        await until(
            () => engine.file_policy(receiver),
            (value) => value.error === null && value.data.file_count === 5
        );
        const policy = unwrap(await engine.set_file_priorities(handle, [0, 0, 0, 0, 0]));
        await until(
            async () => unwrap(await engine.file_policy(receiver)),
            (value) => value.completed_generation === policy.requested_generation
        );
        await independent_readers(engine, handle, pair);
        await assert.rejects(stat(join(output, "high")), { code: "ENOENT" });
        const after = unwrap(await engine.file_policy(handle));
        assert.equal(after.requested_generation, policy.requested_generation);
        assert.deepEqual(after.applied_priorities, [0, 0, 0, 0, 0]);
        assert.equal(after.verified_target_bytes, 0n);
        assert.equal(after.verified_selected_piece_count, 0);
        await expiration(engine, handle);
        await saturation(engine, handle);
        pair.healthy();
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await pair.close();
        await rm(directory, { force: true, recursive: true });
    }
}

async function independent_readers(engine: Engine, handle: number, pair: Pair): Promise<void> {
    const first = unwrap(
        await engine.reserve_range(handle, {
            file_index: 3,
            length_bytes: 257n,
            offset_bytes: 0n,
            ttl_ms: 30_000,
        })
    );
    const fence = unwrap(await engine.request_read_fence(handle, first.token));
    await until(
        () => pair.model.requests,
        (requests) => requests.filter((request) => request.piece === 1).length >= 8
    );
    pair.release(1);
    await until(
        async () => unwrap(await engine.read_fence(handle, fence.ticket)),
        (value) => value.status === "ready"
    );
    const read = {
        fence: fence.ticket,
        length_bytes: 257n,
        offset_bytes: 0n,
        reservation: first.token,
    };
    await exact(engine, handle, read);
    assert.equal(unwrap(await engine.snapshot(handle)).state, "running");
    const second = unwrap(
        await engine.reserve_range(handle, {
            file_index: 3,
            length_bytes: 257n,
            lookahead_bytes: 0,
            offset_bytes: 0n,
            ttl_ms: 30_000,
        })
    );
    const own_fence = unwrap(await engine.request_read_fence(handle, second.token));
    assert.notEqual(own_fence.ticket, fence.ticket);
    unwrap(await engine.release_range(handle, first.token));
    await until(
        async () => unwrap(await engine.read_fence(handle, own_fence.ticket)),
        (value) => value.status === "ready"
    );
    assert.equal((await engine.read_reserved(handle, read)).error?.code, "StreamNotReady");
    await exact(engine, handle, { ...read, fence: own_fence.ticket, reservation: second.token });
    unwrap(await engine.release_range(handle, second.token));
}

async function exact(engine: Engine, handle: number, read: ReservedRead): Promise<void> {
    const actual = unwrap(await engine.read_reserved(handle, read));
    assert.deepEqual(Buffer.from(actual), data.subarray(131_072, 131_329));
    assert.equal(
        (await engine.read(handle, { file_index: 3, length_bytes: 1, offset_bytes: 0n })).error
            ?.code,
        "FileNotSelected"
    );
}

async function expiration(engine: Engine, handle: number): Promise<void> {
    const reservation = unwrap(
        await engine.reserve_range(handle, {
            file_index: 3,
            length_bytes: 257n,
            offset_bytes: 0n,
            ttl_ms: 80,
        })
    );
    const fence = unwrap(await engine.request_read_fence(handle, reservation.token));
    await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.state === "complete"
    );
    const expired = unwrap(await engine.reservation_snapshot(handle, reservation.token));
    assert.equal(expired.status, "expired");
    assert.equal(unwrap(await engine.read_fence(handle, fence.ticket)).status, "cancelled");
}

async function saturation(engine: Engine, handle: number): Promise<void> {
    const options = {
        file_index: 3,
        length_bytes: 1n,
        lookahead_bytes: 0,
        offset_bytes: 0n,
    };
    const reservations: bigint[] = [];
    for (let index = 0; index < 64; index += 1) {
        reservations.push(unwrap(await engine.reserve_range(handle, options)).token);
    }
    assert.equal(
        (await engine.reserve_range(handle, options)).error?.code,
        "StreamReservationLimit"
    );
    const [owner] = reservations;
    assert(owner !== undefined);
    for (let index = 0; index < 255; index += 1) {
        unwrap(await engine.request_read_fence(handle, owner));
    }
    assert.equal((await engine.request_read_fence(handle, owner)).error?.code, "StreamFenceLimit");
    for (const token of reservations) {
        assert(unwrap(await engine.release_range(handle, token)));
    }
    const replacement = unwrap(await engine.reserve_range(handle, options));
    assert.notEqual(replacement.token, owner);
    assert.equal(
        (await engine.reservation_snapshot(handle, owner)).error?.code,
        "StaleStreamReservation"
    );
    unwrap(await engine.request_read_fence(handle, replacement.token));
    unwrap(await engine.release_range(handle, replacement.token));
}
