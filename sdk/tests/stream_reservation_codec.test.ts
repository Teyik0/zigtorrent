import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine";
import { error_code_names } from "../src/error_codes";
import {
    decode_read_fence,
    decode_release,
    decode_reservation,
    encode_reservation_token,
    encode_reserve_range,
    encode_reserved_read,
} from "../src/stream_reservation_codec";

const large = 9_007_199_254_740_993n;

test("reservation command preserves 64 bit offsets and bounded defaults", () => {
    const bytes = encode_reserve_range(17, 2, {
        file_index: 63,
        length_bytes: 100n,
        offset_bytes: large,
    });
    const view = new DataView(bytes.buffer);
    expect(bytes.byteLength).toBe(48);
    expect(view.getUint32(4, true)).toBe(23);
    expect(view.getUint32(12, true)).toBe(63);
    expect(view.getBigUint64(16, true)).toBe(large);
    expect(view.getBigUint64(24, true)).toBe(100n);
    expect(view.getUint32(32, true)).toBe(16 * 1024 * 1024);
    expect(view.getUint32(36, true)).toBe(17);
    expect(view.getUint32(40, true)).toBe(30_000);
    expect(view.getUint32(44, true)).toBe(0);
});

test("reservation inputs reject hostile scalar fields without truncation", () => {
    const valid = { file_index: 1, length_bytes: 1n, offset_bytes: 0n };
    for (const invalid of [
        { file_index: 65_536 },
        { file_index: 1.5 },
        { offset_bytes: -1n },
        { length_bytes: 0n },
        { length_bytes: 1 },
        { offset_bytes: 2n ** 64n - 1n },
        { lookahead_bytes: 16_777_217 },
        { ttl_ms: 0 },
        { ttl_ms: 300_001 },
    ]) {
        expect(() => encode_reserve_range(17, 2, { ...valid, ...invalid } as never)).toThrow();
    }
    let reads = 0;
    const source = {
        file_index: 1,
        length_bytes: 1n,
        get offset_bytes() {
            reads += 1;
            return large;
        },
    };
    encode_reserve_range(17, 2, source);
    expect(reads).toBe(1);
    expect(() => encode_reserve_range(0, 2, valid)).toThrow("InvalidEngineSession");
    expect(() => encode_reserve_range(17, 0, valid)).toThrow("InvalidHandle");
});

function reservation_reply(): Uint8Array {
    const bytes = new Uint8Array(96);
    bytes.set(new TextEncoder().encode("ZRS1"));
    const view = new DataView(bytes.buffer);
    for (const [offset, value] of [
        [4, 17],
        [8, 2],
        [12, 63],
        [64, 2],
        [68, 3],
        [72, 1],
        [76, 8],
        [80, 1],
    ]) {
        view.setUint32(offset as number, value as number, true);
    }
    for (const [offset, value] of [
        [16, large],
        [24, large],
        [32, large + 1n],
        [40, 30_000n],
        [48, large],
        [56, 20n],
    ] as const) {
        view.setBigUint64(offset, value, true);
    }
    return bytes;
}

function fence_reply(): Uint8Array {
    const bytes = new Uint8Array(48);
    bytes.set(new TextEncoder().encode("ZRF1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 1, true);
    view.setBigUint64(16, large + 1n, true);
    view.setBigUint64(24, large, true);
    view.setBigUint64(32, large, true);
    return bytes;
}

test("reservation replies retain immutable independent 64 bit snapshots", () => {
    const bytes = reservation_reply();
    const result = decode_reservation(bytes);
    bytes.fill(0);
    expect(result.session_id).toBe(17);
    expect(result.handle).toBe(2);
    expect(result.reservation.token).toBe(large);
    expect(result.reservation.revision).toBe(large);
    expect(result.reservation.applied_revision).toBe(large + 1n);
    expect(result.reservation.offset_bytes).toBe(large);
    expect(result.reservation.status).toBe("active");
    expect(Object.isFrozen(result)).toBe(true);
    expect(Object.isFrozen(result.reservation)).toBe(true);
    const reply = fence_reply();
    const fence = decode_read_fence(reply);
    reply.fill(0);
    expect(fence.fence.ticket).toBe(large + 1n);
    expect(fence.fence.owner_reservation).toBe(large);
    expect(fence.fence.status).toBe("ready");
    expect(Object.isFrozen(fence.fence)).toBe(true);
});

test("reservation outputs reject truncation shared memory and malformed fields", () => {
    const bytes = reservation_reply();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_reservation(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [4, 0],
        [8, 0],
        [12, 64],
        [64, 3],
        [68, 9],
        [72, 3],
        [76, 65_537],
        [80, 5],
        [84, 0xff_ff],
        [88, 1],
    ]) {
        const invalid = reservation_reply();
        new DataView(invalid.buffer).setUint32(offset as number, value as number, true);
        expect(() => decode_reservation(invalid)).toThrow();
    }
    expect(() => decode_reservation(new Uint8Array(new SharedArrayBuffer(96)))).toThrow();
    const detached = reservation_reply();
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => decode_reservation(detached)).toThrow();
    for (let length = 0; length < 48; length += 1) {
        expect(() => decode_read_fence(fence_reply().subarray(0, length))).toThrow();
    }
    const invalid = fence_reply();
    new DataView(invalid.buffer).setUint32(44, 1, true);
    expect(() => decode_read_fence(invalid)).toThrow();
});

test("token commands and reserved reads preserve association without scalar truncation", () => {
    for (const opcode of [24, 25, 26, 27] as const) {
        const bytes = encode_reservation_token(opcode, 17, 2, large);
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(opcode);
        expect(view.getBigUint64(16, true)).toBe(large);
        expect(view.getBigUint64(24, true)).toBe(0n);
    }
    const source = {
        fence: large + 1n,
        length_bytes: 20n,
        offset_bytes: large,
        reservation: large,
    };
    const bytes = encode_reserved_read(17, 2, source);
    const view = new DataView(bytes.buffer);
    expect(bytes.length).toBe(64);
    expect(view.getBigUint64(16, true)).toBe(large);
    expect(view.getBigUint64(24, true)).toBe(large + 1n);
    expect(view.getBigUint64(48, true)).toBe(large);
    expect(view.getBigUint64(56, true)).toBe(20n);
    for (const invalid of [0n, 1n, 256n, 321n, 2n ** 64n]) {
        expect(() => encode_reservation_token(24, 17, 2, invalid)).toThrow();
    }
    expect(() => encode_reserved_read(17, 2, { ...source, length_bytes: 65_537n })).toThrow();
    const released = new Uint8Array(16);
    released.set(new TextEncoder().encode("ZRR1"));
    const result = new DataView(released.buffer);
    result.setUint32(4, 17, true);
    result.setUint32(8, 2, true);
    result.setUint32(12, 1, true);
    expect(decode_release(released).released).toBe(true);
    result.setUint32(12, 2, true);
    expect(() => decode_release(released)).toThrow();
});

function basic_reply(magic: string, length: number): Uint8Array {
    const bytes = new Uint8Array(length);
    bytes.set(new TextEncoder().encode(magic));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    return bytes;
}

function command_reply(operation: number): Uint8Array {
    if (operation === 0 || operation === 6) {
        return basic_reply("ZTS1", 56);
    }
    if (operation === 23 || operation === 24) {
        return reservation_reply();
    }
    if (operation === 26 || operation === 27) {
        return fence_reply();
    }
    if (operation === 25) {
        const bytes = basic_reply("ZRR1", 16);
        new DataView(bytes.buffer).setUint32(12, 1, true);
        return bytes;
    }
    const bytes = basic_reply("ZTR1", 35);
    const view = new DataView(bytes.buffer);
    view.setUint32(12, 3, true);
    view.setBigUint64(16, large, true);
    view.setUint32(24, 63, true);
    bytes.set([1, 2, 3], 32);
    return bytes;
}

test("reservation facade routes six asynchronous result operations and owns read output", async () => {
    const observed: number[] = [];
    let reply: Uint8Array = new Uint8Array(0);
    const backend = await create_engine_with((source, decode) => {
        const opcode = new DataView(source.buffer).getUint32(4, true);
        observed.push(opcode);
        reply = command_reply(opcode);
        return decode(reply);
    });
    const engine = wrap_engine(backend);
    const reserved = await engine.reserve_range(2, {
        file_index: 63,
        length_bytes: 20n,
        offset_bytes: large,
    });
    expect(reserved.error).toBeNull();
    expect((await engine.reservation_snapshot(2, large)).data?.token).toBe(large);
    expect((await engine.request_read_fence(2, large)).data?.ticket).toBe(large + 1n);
    expect((await engine.read_fence(2, large + 1n)).data?.owner_reservation).toBe(large);
    const read = await engine.read_reserved(2, {
        fence: large + 1n,
        length_bytes: 3n,
        offset_bytes: large,
        reservation: large,
    });
    reply.fill(0);
    expect(read.data).toEqual(new Uint8Array([1, 2, 3]));
    expect((await engine.release_range(2, large)).data).toBe(true);
    expect(observed).toEqual([0, 23, 24, 26, 27, 28, 25]);
    await engine.close();
    expect((await engine.reservation_snapshot(2, large)).error?.code).toBe("EngineClosed");
});

test("reservation facade rejects stale session handle owner and read response correlation", async () => {
    for (const corrupt of ["session", "handle", "owner", "range"]) {
        const backend = await create_engine_with((source, decode) => {
            const opcode = new DataView(source.buffer).getUint32(4, true);
            const bytes = command_reply(opcode);
            if (opcode !== 0 && opcode !== 6) {
                const view = new DataView(bytes.buffer);
                if (corrupt === "session") {
                    view.setUint32(4, 18, true);
                }
                if (corrupt === "handle") {
                    view.setUint32(8, 3, true);
                }
                if (corrupt === "owner") {
                    view.setBigUint64(24, large + 1n, true);
                }
                if (corrupt === "range") {
                    view.setBigUint64(16, large + 1n, true);
                }
            }
            return decode(bytes);
        });
        const engine = wrap_engine(backend);
        const result =
            corrupt === "range"
                ? await engine.read_reserved(2, {
                      fence: large + 1n,
                      length_bytes: 3n,
                      offset_bytes: large,
                      reservation: large,
                  })
                : await engine.request_read_fence(2, large);
        expect(result.data).toBeNull();
        expect(result.error).not.toBeNull();
        await engine.close();
    }
});

test("reservation terminal diagnostics survive release while fence sync errors stay explicit", () => {
    const bytes = reservation_reply();
    const view = new DataView(bytes.buffer);
    view.setUint32(84, error_code_names().indexOf("NoSpaceLeft") + 1, true);
    view.setBigUint64(32, 0n, true);
    for (const status of [4, 2, 3]) {
        view.setUint32(80, status, true);
        expect(decode_reservation(bytes).reservation.error?.code).toBe("NoSpaceLeft");
    }
    const fence = fence_reply();
    const fields = new DataView(fence.buffer);
    fields.setUint32(12, 3, true);
    fields.setUint32(40, error_code_names().indexOf("StorageFlushFailed") + 1, true);
    expect(decode_read_fence(fence).fence.error?.code).toBe("StorageFlushFailed");
});
