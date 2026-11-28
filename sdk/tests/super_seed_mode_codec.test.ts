import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { decode_super_seed_mode, encode_super_seed_mode } from "../src/super_seed_codec.ts";

function mode_response(handle: number, enabled: boolean, session = 17): Uint8Array {
    const bytes = new Uint8Array(16);
    bytes.set([0x5a, 0x54, 0x53, 0x4d]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, session, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, enabled ? 1 : 0, true);
    return bytes;
}

test("super seed codec encodes get set and rejects nonboolean intent", () => {
    for (const enabled of [undefined, false, true]) {
        const bytes = encode_super_seed_mode(17, 7, enabled);
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(enabled === undefined ? 43 : 44);
        expect(view.getUint32(8, true)).toBe(7);
        expect(view.getUint32(12, true)).toBe(enabled ? 1 : 0);
        expect(view.getUint32(36, true)).toBe(17);
        expect(bytes.subarray(16, 36).every((value) => value === 0)).toBe(true);
    }
    for (const value of [0, 1, null, "true", {}, []]) {
        expect(() => encode_super_seed_mode(17, 7, value as boolean)).toThrow();
    }
});

test("super seed decoder rejects truncation bad tags and out-of-contract booleans", () => {
    const bytes = mode_response(7, true);
    expect(decode_super_seed_mode(bytes)).toEqual({ enabled: true, handle: 7, session_id: 17 });
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_super_seed_mode(bytes.subarray(0, length))).toThrow();
    }
    expect(() => decode_super_seed_mode(new Uint8Array(17))).toThrow();
    for (const offset of [0, 1, 2, 3, 12]) {
        const hostile = bytes.slice();
        hostile[offset] = 2;
        expect(() => decode_super_seed_mode(hostile)).toThrow();
    }
    const padded = new Uint8Array(24);
    padded.set(bytes, 4);
    expect(decode_super_seed_mode(padded.subarray(4, 20)).enabled).toBe(true);
});

test("super seed engine validates identity input lifecycle and decoded acknowledgements", async () => {
    let enabled = false;
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const view = new DataView(request.buffer, request.byteOffset, request.byteLength);
            const operation = view.getUint32(4, true);
            if (operation === 0 || operation === 6) {
                const bytes = new Uint8Array(56);
                bytes.set([0x5a, 0x54, 0x53, 0x31]);
                new DataView(bytes.buffer).setUint32(4, 17, true);
                return decode(bytes);
            }
            if (operation === 44) {
                enabled = view.getUint32(12, true) === 1;
            }
            return decode(mode_response(view.getUint32(8, true), enabled));
        })
    );
    expect((await engine.super_seeding(7)).data).toBe(false);
    expect((await engine.set_super_seeding(7, true)).data).toBe(true);
    expect((await engine.super_seeding(7)).data).toBe(true);
    expect((await engine.set_super_seeding(7, false)).data).toBe(false);
    expect((await engine.super_seeding(0)).error).not.toBeNull();
    expect(
        (await engine.set_super_seeding(7, undefined as unknown as boolean)).error
    ).not.toBeNull();
    expect((await engine.close()).error).toBeNull();
    expect((await engine.super_seeding(7)).error).not.toBeNull();
});
