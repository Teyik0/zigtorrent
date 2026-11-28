import { expect, test } from "bun:test";
import { decode_availability } from "../src/availability_codec.ts";
import { create_engine_with, wrap_engine } from "../src/engine.ts";

function reply(count = 10, bits = [0x81, 0x40]): Uint8Array {
    const bytes = new Uint8Array(48 + bits.length);
    bytes.set([0x5a, 0x54, 0x41, 0x31]);
    const view = new DataView(bytes.buffer);
    for (const [offset, value] of [
        [4, 17],
        [8, 2],
        [12, 0],
        [16, count],
        [20, bits.length],
        [24, 3],
        [28, 1],
    ]) {
        view.setUint32(offset as number, value as number, true);
    }
    view.setBigUint64(32, 9_007_199_254_740_993n, true);
    view.setBigUint64(40, 131_073n, true);
    bytes.set(bits, 48);
    return bytes;
}

test("availability owns its MSB bitmap and preserves global bigint counters", () => {
    const bytes = reply();
    const result = decode_availability(bytes);
    expect(result.session_id).toBe(17);
    expect(result.handle).toBe(2);
    expect(result.availability.format).toBe("v1");
    expect(result.availability.piece_count).toBe(10);
    expect(result.availability.verified_piece_count).toBe(3);
    expect(result.availability.total_bytes).toBe(9_007_199_254_740_993n);
    expect(result.availability.verified_bytes).toBe(131_073n);
    expect(result.availability.storage_ready).toBe(true);
    bytes.fill(0);
    expect(result.availability.piece_bits).toEqual(new Uint8Array([0x81, 0x40]));
    expect(Object.isFrozen(result)).toBe(true);
    expect(Object.isFrozen(result.availability)).toBe(true);
});

test("availability rejects impossible verified bytes and geometry", () => {
    for (const [offset, value] of [
        [32, 0n],
        [40, 0n],
        [40, 9_007_199_254_740_993n],
        [40, 9_007_199_254_740_994n],
    ] as const) {
        const bytes = reply();
        new DataView(bytes.buffer).setBigUint64(offset, value, true);
        expect(() => decode_availability(bytes)).toThrow("InvalidEngineSnapshot");
    }
});

test("availability rejects every truncation, extra byte and malformed header", () => {
    const bytes = reply();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_availability(bytes.subarray(0, length))).toThrow();
    }
    expect(() => decode_availability(new Uint8Array(8241))).toThrow("InputTooLarge");
    expect(() => decode_availability(new Uint8Array([...bytes, 0]))).toThrow();
    for (const [offset, value] of [
        [0, 0],
        [4, 0],
        [8, 0],
        [8, 0xff_ff_ff_ff],
        [12, 2],
        [16, 65_537],
        [20, 0],
        [20, 3],
        [24, 2],
        [24, 11],
        [28, 2],
    ] as const) {
        const changed = reply();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_availability(changed)).toThrow("InvalidEngineSnapshot");
    }
    const padding = reply();
    padding[49] = 0x01;
    expect(() => decode_availability(padding)).toThrow("InvalidEngineSnapshot");
});

test("availability rejects shared and detached ABI buffers", () => {
    const shared = new Uint8Array(new SharedArrayBuffer(50));
    shared.set(reply());
    expect(() => decode_availability(shared)).toThrow("ExpectedUnsharedUint8Array");
    const detached = reply();
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => decode_availability(detached)).toThrow("DetachedArrayBuffer");
});

test("availability handles the full bitmap capacity with exact UInt64 counters", () => {
    const bytes = reply(
        65_536,
        Array.from({ length: 8192 }, () => 0xff)
    );
    const view = new DataView(bytes.buffer);
    view.setUint32(12, 1, true);
    view.setUint32(24, 65_536, true);
    view.setBigUint64(32, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    view.setBigUint64(40, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    const value = decode_availability(bytes).availability;
    expect(value.format).toBe("v2_native");
    expect(value.piece_count).toBe(65_536);
    expect(value.verified_piece_count).toBe(65_536);
    expect(value.piece_bits.byteLength).toBe(8192);
    expect(value.verified_bytes).toBe(0xff_ff_ff_ff_ff_ff_ff_ffn);
    value.piece_bits[0] = 0;
    expect(bytes[48]).toBe(0xff);
    expect(decode_availability(bytes).availability.piece_bits[0]).toBe(0xff);
});

test("availability accepts empty torrents and retained bits after storage closes", () => {
    const empty = reply(0, []);
    const view = new DataView(empty.buffer);
    view.setUint32(24, 0, true);
    view.setUint32(28, 0, true);
    view.setBigUint64(32, 0n, true);
    view.setBigUint64(40, 0n, true);
    const zero = decode_availability(empty).availability;
    expect(zero.piece_count).toBe(0);
    expect(zero.verified_bytes).toBe(0n);
    expect(zero.piece_bits).toEqual(new Uint8Array());
    expect(zero.storage_ready).toBe(false);
    const paused = reply();
    new DataView(paused.buffer).setUint32(28, 0, true);
    const retained = decode_availability(paused).availability;
    expect(retained.storage_ready).toBe(false);
    expect(retained.verified_piece_count).toBe(3);
});

test("availability handles metadata with no verified pieces and nonzero view offsets", () => {
    const empty = reply(10, [0, 0]);
    const view = new DataView(empty.buffer);
    view.setUint32(24, 0, true);
    view.setUint32(28, 0, true);
    view.setBigUint64(40, 0n, true);
    const outer = new Uint8Array(empty.length + 13);
    outer.fill(0xff);
    outer.set(empty, 7);
    const snapshot = decode_availability(outer.subarray(7, 7 + empty.length)).availability;
    expect(snapshot.total_bytes).toBe(9_007_199_254_740_993n);
    expect(snapshot.verified_piece_count).toBe(0);
    expect(snapshot.verified_bytes).toBe(0n);
    expect(snapshot.piece_bits).toEqual(new Uint8Array([0, 0]));
    expect(snapshot.piece_bits.buffer.byteLength).toBe(2);
});

function bootstrap(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set([0x5a, 0x54, 0x53, 0x31]);
    new DataView(bytes.buffer).setUint32(4, 17, true);
    new DataView(bytes.buffer).setUint32(8, 2, true);
    return bytes;
}

test("availability facade copies before lease release and correlates requests", async () => {
    const observed: number[] = [];
    const backend = await create_engine_with((source, decode) => {
        const request = new DataView(source.buffer, source.byteOffset, source.byteLength);
        const opcode = request.getUint32(4, true);
        observed.push(opcode);
        if (opcode !== 29) {
            return decode(bootstrap());
        }
        expect(source.byteLength).toBe(40);
        expect(Array.from(source.subarray(0, 4))).toEqual([0x5a, 0x54, 0x45, 0x31]);
        expect(request.getUint32(8, true)).toBe(2);
        expect(request.getUint32(36, true)).toBe(17);
        for (const offset of [12, 16, 20, 24, 28, 32]) {
            expect(request.getUint32(offset, true)).toBe(0);
        }
        const bytes = reply();
        const value = decode(bytes);
        bytes.fill(0);
        return value;
    });
    const api = wrap_engine(backend);
    const pending = api.availability(2);
    expect(pending).toBeInstanceOf(Promise);
    const first = await pending;
    expect(first.error).toBeNull();
    expect(first.data?.piece_bits).toEqual(new Uint8Array([0x81, 0x40]));
    if (!first.data) {
        throw new Error("MissingAvailability");
    }
    first.data.piece_bits[0] = 0;
    const second = await api.availability(2);
    expect(second.data?.piece_bits).toEqual(new Uint8Array([0x81, 0x40]));
    await api.close();
    expect(second.data?.piece_bits).toEqual(new Uint8Array([0x81, 0x40]));
    expect((await api.availability(2)).error?.code).toBe("EngineClosed");
    expect(observed).toEqual([0, 29, 29, 6]);
});

test("availability facade rejects wrong session handle and invalid caller handles", async () => {
    for (const mismatch of ["session", "handle"]) {
        let calls = 0;
        const backend = await create_engine_with((source, decode) => {
            calls += 1;
            const opcode = new DataView(source.buffer).getUint32(4, true);
            if (opcode !== 29) {
                return decode(bootstrap());
            }
            const bytes = reply();
            new DataView(bytes.buffer).setUint32(
                mismatch === "session" ? 4 : 8,
                mismatch === "session" ? 18 : 3,
                true
            );
            return decode(bytes);
        });
        const api = wrap_engine(backend);
        expect((await api.availability(2)).error?.code).toBe(
            mismatch === "session" ? "InvalidEngineSession" : "InvalidEngineHandle"
        );
        const before = calls;
        for (const handle of [0, -1, 1.1, Number.NaN, Number.POSITIVE_INFINITY, 0xff_ff_ff_ff]) {
            expect((await api.availability(handle)).error?.code).toBe("InvalidHandle");
        }
        expect(calls).toBe(before);
        await api.close();
    }
});
