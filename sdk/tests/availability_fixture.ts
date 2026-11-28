import assert from "node:assert/strict";
import type { AvailabilitySnapshot, Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import type { DynamicSource } from "./dynamic_seed_fixture.ts";
import { data, piece_bytes } from "./file_policy_fixture.ts";
import { unwrap } from "./unwrap.ts";

export type Case = {
    api: Engine;
    handle: number;
    source: DynamicSource;
    lengths: readonly bigint[];
};
export type Retained = { snapshot: AvailabilitySnapshot; bits: Uint8Array };

export function piece_lengths(source: DynamicSource): readonly bigint[] {
    const buffers = source.source ? source.source.value.data : [data];
    const lengths: bigint[] = [];
    for (const bytes of buffers) {
        for (let offset = 0; offset < bytes.length; offset += piece_bytes) {
            lengths.push(BigInt(Math.min(piece_bytes, bytes.length - offset)));
        }
    }
    assert.equal(lengths.length, source.pair ? 5 : 6);
    return lengths;
}

export function check(value: Case, snapshot: AvailabilitySnapshot): void {
    assert(Object.isFrozen(snapshot));
    assert.equal(snapshot.format, value.source.pair ? "v1" : "v2_native");
    assert.equal(snapshot.piece_count, value.lengths.length);
    assert.equal(snapshot.piece_bits.byteLength, Math.ceil(value.lengths.length / 8));
    assert(snapshot.piece_bits.buffer instanceof ArrayBuffer);
    assert.equal(typeof snapshot.storage_ready, "boolean");
    let verified_bytes = 0n;
    let verified_piece_count = 0;
    for (const [index, length] of value.lengths.entries()) {
        const byte = snapshot.piece_bits[Math.floor(index / 8)];
        assert(byte !== undefined);
        if (Math.floor(byte / 2 ** (7 - (index % 8))) % 2 === 1) {
            verified_bytes += length;
            verified_piece_count += 1;
        }
    }
    const total_bytes = value.lengths.reduce((sum, length) => sum + length, 0n);
    assert.equal(snapshot.total_bytes, total_bytes);
    assert.equal(snapshot.verified_bytes, verified_bytes);
    assert.equal(snapshot.verified_piece_count, verified_piece_count);
    assert(snapshot.verified_bytes <= snapshot.total_bytes);
    const last = snapshot.piece_bits.at(-1);
    assert(last !== undefined);
    assert.equal(last % 2 ** ((8 - (value.lengths.length % 8)) % 8), 0);
}

export async function mask(value: Case, expected: number): Promise<AvailabilitySnapshot> {
    const result = await until(
        async () => {
            value.source.healthy();
            const transfer = unwrap(await value.api.snapshot(value.handle));
            assert.notEqual(transfer.state, "failed", transfer.error?.message ?? "TransferFailed");
            const response = await value.api.availability(value.handle);
            if (response.error) {
                assert.equal(response.error.code, "MetadataNotReady");
                return;
            }
            check(value, response.data);
            return response.data;
        },
        (snapshot) => snapshot?.storage_ready === true && snapshot.piece_bits[0] === expected
    );
    assert(result);
    assert.equal(result.storage_ready, true);
    return result;
}

export async function selected(value: Case, priorities: readonly number[]): Promise<void> {
    const requested = unwrap(await value.api.set_file_priorities(value.handle, priorities));
    await until(
        async () => unwrap(await value.api.file_policy(value.handle)),
        (snapshot) => {
            assert.equal(snapshot.error, null);
            return (
                !snapshot.applying && snapshot.applied_generation === requested.requested_generation
            );
        }
    );
}

export async function complete(value: Case): Promise<void> {
    await until(
        async () => unwrap(await value.api.snapshot(value.handle)),
        (snapshot) => {
            value.source.healthy();
            assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "TransferFailed");
            return snapshot.state === "complete";
        }
    );
}

export function retain(snapshot: AvailabilitySnapshot): Retained {
    return { bits: new Uint8Array(snapshot.piece_bits), snapshot };
}

export function retained(values: readonly Retained[]): void {
    for (const value of values) {
        assert.deepEqual(value.snapshot.piece_bits, value.bits);
        assert(Object.isFrozen(value.snapshot));
    }
}

export async function ownership(value: Case, previous: Retained): Promise<void> {
    const next = unwrap(await value.api.availability(value.handle));
    check(value, next);
    assert.notEqual(next.piece_bits.buffer, previous.snapshot.piece_bits.buffer);
    const [byte] = next.piece_bits;
    assert(byte !== undefined);
    next.piece_bits[0] = (byte + 1) % 256;
    retained([previous]);
    const unchanged = unwrap(await value.api.availability(value.handle));
    check(value, unchanged);
    assert.equal(unchanged.piece_bits[0], previous.bits[0]);
    unwrap(await value.api.metadata(value.handle));
    unwrap(await value.api.snapshot(value.handle));
    retained([previous]);
}
