import { expect, test } from "bun:test";
import { error_code_names } from "../src/error_codes.ts";
import { decode_lsd_snapshot, encode_lsd_command } from "../src/lsd_codec.ts";
import type { LsdOptions } from "../src/types.ts";

function packet(): Uint8Array {
    const bytes = new Uint8Array(112);
    bytes.set(new TextEncoder().encode("ZTLD"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 7, true);
    view.setUint32(8, 1, true);
    view.setUint32(12, 1, true);
    view.setBigUint64(32, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    return bytes;
}

test("LSD command owns bounded IPv4/IPv6 records and exact control headers", () => {
    const bytes = encode_lsd_command(45, 7, {
        interfaces: [
            { listen_address: "127.0.0.1:0", prefix_bits: 8 },
            { interface_index: 1, listen_address: "[::1]:0", prefix_bits: 128 },
        ],
    });
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(45);
    expect(view.getUint32(12, true)).toBe(1);
    expect(view.getUint32(16, true)).toBe(2);
    expect(view.getUint32(36, true)).toBe(7);
    expect(view.getUint32(44, true)).toBe(8);
    expect(view.getUint32(48, true)).toBe(0);
    expect(new TextDecoder().decode(bytes.subarray(56, 67))).toBe("127.0.0.1:0");
    expect(view.getUint32(71, true)).toBe(128);
    expect(view.getUint32(75, true)).toBe(1);
    for (const operation of [46, 47] as const) {
        const control = encode_lsd_command(operation, 7);
        expect(control.length).toBe(40);
        expect(control.subarray(8, 36).every((byte) => byte === 0)).toBe(true);
        expect(() => encode_lsd_command(operation, 7, { interfaces: [] })).toThrow();
    }
    expect(encode_lsd_command(45, 7, { enabled: false, interfaces: [] }).length).toBe(40);
    for (const options of [undefined, {}, { interfaces: [] }]) {
        const automatic = encode_lsd_command(45, 7, options);
        const view = new DataView(automatic.buffer);
        expect(automatic.length).toBe(40);
        expect(view.getUint32(12, true)).toBe(1);
        expect(view.getUint32(16, true)).toBe(0);
    }
});

test("LSD command rejects malformed runtime inputs before native invocation", () => {
    const invalid = [
        null,
        { interfaces: null },
        { interfaces: 1 },
        { enabled: 1, interfaces: [] },
        { interfaces: [null] },
        { interfaces: [{ listen_address: "127.0.0.1:0", prefix_bits: 33 }] },
        { interfaces: [{ listen_address: "127.0.0.1:0", prefix_bits: 0 }] },
        { interfaces: [{ listen_address: "[::1]:0", prefix_bits: 128 }] },
        { interfaces: [{ interface_index: 1, listen_address: "[::1]:0", prefix_bits: 129 }] },
        { interfaces: [{ interface_index: 1, listen_address: "[::1%1]:0", prefix_bits: 128 }] },
        { interfaces: [{ interface_index: 1, listen_address: "127.0.0.1:0", prefix_bits: 8 }] },
        { interfaces: new Array(17).fill({ listen_address: "127.0.0.1:0", prefix_bits: 8 }) },
    ];
    for (const options of invalid) {
        expect(() => encode_lsd_command(45, 7, options as LsdOptions)).toThrow();
    }
    for (const session of [0, -1, 1.5, 0x1_00_00_00_00, Number.NaN]) {
        expect(() => encode_lsd_command(46, session)).toThrow("InvalidEngineSession");
    }
});

test("LSD snapshots preserve counters and reject malformed identity and reserved fields", () => {
    const original = packet();
    const shifted = new Uint8Array(original.length + 2);
    shifted.set(original, 1);
    const decoded = decode_lsd_snapshot(shifted.subarray(1, -1));
    expect(decoded.session_id).toBe(7);
    expect(decoded.snapshot.phase).toBe("running");
    expect(decoded.snapshot.received_packets).toBe(0xff_ff_ff_ff_ff_ff_ff_ffn);
    expect(decoded.snapshot.error).toBe(null);
    expect(Object.isFrozen(decoded.snapshot)).toBe(true);
    for (let length = 0; length < original.length; length++) {
        expect(() => decode_lsd_snapshot(original.subarray(0, length))).toThrow();
    }
    for (const offset of [28, 100, 104, 108]) {
        const mutated = original.slice();
        new DataView(mutated.buffer).setUint32(offset, 1, true);
        expect(() => decode_lsd_snapshot(mutated)).toThrow("InvalidLsdSnapshot");
    }
    for (const [offset, value] of [
        [4, 0],
        [8, 4],
        [12, 0],
        [12, 17],
    ] as const) {
        const mutated = original.slice();
        new DataView(mutated.buffer).setUint32(offset, value, true);
        expect(() => decode_lsd_snapshot(mutated)).toThrow();
    }
    expect(() => decode_lsd_snapshot(new Uint8Array([...original, 0]))).toThrow();
});

test("LSD snapshots retain three distinct typed errors and exact UTF8 boundaries", () => {
    const names = ["NetworkDown", "SystemResources", "TooManyPeers"] as const;
    const texts = names.map((name) => new TextEncoder().encode(name));
    const bytes = new Uint8Array(112 + texts.reduce((sum, text) => sum + text.length, 0));
    bytes.set(packet());
    const view = new DataView(bytes.buffer);
    view.setUint32(8, 3, true);
    view.setUint32(12, 0, true);
    let cursor = 112;
    for (const [index, text] of texts.entries()) {
        const name = names[index];
        if (name === undefined) {
            throw new Error("MissingErrorFixture");
        }
        view.setUint32(16 + index * 4, error_code_names().indexOf(name) + 1, true);
        view.setUint32(88 + index * 4, text.length, true);
        bytes.set(text, cursor);
        cursor += text.length;
    }
    const { snapshot } = decode_lsd_snapshot(bytes);
    expect(snapshot.error?.code).toBe("NetworkDown");
    expect(snapshot.last_send_error?.code).toBe("SystemResources");
    expect(snapshot.last_peer_error?.code).toBe("TooManyPeers");
    const truncated = bytes.subarray(0, -1);
    expect(() => decode_lsd_snapshot(truncated)).toThrow("InvalidLsdSnapshot");
    const malformed = bytes.slice();
    malformed[112] = 0xff;
    expect(() => decode_lsd_snapshot(malformed)).toThrow();
});
