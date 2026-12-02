import { expect, test } from "bun:test";
import assert from "node:assert/strict";
import { create_engine_with } from "../src/engine.ts";
import { encode_command } from "../src/engine_codec.ts";
import { error_code_names } from "../src/error_codes.ts";
import { encode_seed_command } from "../src/seed_codec.ts";
import {
    decode_bundled_trust,
    decode_trust,
    encode_bundled_trust,
    encode_trust,
} from "../src/trust_codec.ts";
import { encode_v2_command } from "../src/v2_codec.ts";

function admission(): Uint8Array {
    const bytes = new Uint8Array(64);
    bytes.set(new TextEncoder().encode("ZTA1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 3, true);
    view.setUint32(12, 16, true);
    for (let index = 0; index < 3; index += 1) {
        view.setUint32(16 + 16 * index, index, true);
        view.setUint32(20 + 16 * index, 1, true);
    }
    view.setUint32(40, 1, true);
    view.setUint32(56, error_code_names().indexOf("UnsupportedCertificateAlgorithm") + 1, true);
    return bytes;
}

test("native trust diagnostics cannot interpret NativeFailure or unsupported keys as admission", () => {
    const roots = new Uint8Array([1, 2, 3]);
    const request = encode_trust(17, roots);
    expect(new DataView(request.buffer).getUint32(4, true)).toBe(37);
    expect(request.subarray(40)).toEqual(roots);
    const result = decode_trust(admission(), roots);
    expect(result.session_id).toBe(17);
    expect(result.records.map((record) => record.error?.code ?? null)).toEqual([
        null,
        "NativeFailure",
        "UnsupportedCertificateAlgorithm",
    ]);
    const bytes = admission();
    for (let length = 0; length < bytes.byteLength; length += 1) {
        expect(() => decode_trust(bytes.subarray(0, length), roots)).toThrow();
    }
    for (const [offset, value] of [
        [4, 0],
        [8, 257],
        [12, 12],
        [16, 1],
        [20, 0],
        [28, 1],
        [40, 9999],
    ] as const) {
        const changed = bytes.slice();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_trust(changed, roots)).toThrow();
    }
    expect(() => decode_trust(bytes, new Uint8Array(4))).toThrow();
    expect(() => encode_trust(17, new Uint8Array())).toThrow("TlsTrustRequired");
});

test("native default roots reach every TLS start and explicit private roots replace them", () => {
    const defaults = new Uint8Array([41, 42, 43]);
    const private_root = new Uint8Array([71]);
    for (const explicit of [undefined, private_root]) {
        const root = explicit ?? defaults;
        const options = { magnet: "m", output_path: "x", tls_root_der: explicit };
        const commands = [
            encode_command(1, 17, 0, options, defaults),
            encode_command(1, 17, 0, { ...options, seed_after_download: {} }, defaults),
            encode_command(1, 17, 0, { ...options, torrent: new Uint8Array([1]) }, defaults),
            encode_seed_command(
                17,
                { source_path: "x", tls_root_der: explicit, torrent: new Uint8Array([1]) },
                defaults
            ),
            encode_v2_command(
                17,
                {
                    output_path: "x",
                    peer_address: "127.0.0.1:1",
                    seed_after_download: {},
                    tls_root_der: explicit,
                    torrent: new Uint8Array([1]),
                },
                defaults
            ),
        ];
        const root_offsets = new Map([
            [13, 44],
            [16, 44],
            [31, 52],
            [14, 56],
            [17, 64],
        ]);
        for (const bytes of commands) {
            const view = new DataView(bytes.buffer);
            const opcode = view.getUint32(4, true);
            const root_offset = root_offsets.get(opcode);
            assert(root_offset !== undefined);
            expect(view.getUint32(root_offset, true)).toBe(root.byteLength);
            const root_end = bytes.byteLength - (opcode === 16 ? view.getUint32(48, true) : 0);
            expect(bytes.subarray(root_end - root.byteLength, root_end)).toEqual(root);
        }
    }
    expect(encode_command(2, 17, 9, undefined, defaults).byteLength).toBe(40);
    expect(() =>
        encode_command(
            1,
            17,
            0,
            { magnet: "m", output_path: "x", tls_root_der: new Uint8Array() },
            defaults
        )
    ).toThrow("TlsTrustRequired");
});

function bundled_admission(): Uint8Array {
    const records = admission();
    const bytes = new Uint8Array(records.byteLength + 32 * 3);
    bytes.set(records);
    bytes.fill(0xaa, records.byteLength, records.byteLength + 32);
    bytes.fill(0x01, records.byteLength + 32, records.byteLength + 64);
    bytes.fill(0x02, records.byteLength + 64);
    return bytes;
}

test("bundled trust requests carry no roots and decode admitted and rejected digests", () => {
    const request = encode_bundled_trust(17);
    const view = new DataView(request.buffer);
    expect(request.byteLength).toBe(40);
    expect([view.getUint32(4, true), view.getUint32(8, true), view.getUint32(12, true)]).toEqual([
        37, 1, 0,
    ]);
    const result = decode_bundled_trust(bundled_admission());
    expect(result.session_id).toBe(17);
    expect(result.admitted_sha256).toBe("aa".repeat(32));
    expect(result.rejected_sha256).toEqual(["01".repeat(32), "02".repeat(32)]);
    const bytes = bundled_admission();
    for (let length = 0; length < bytes.byteLength; length += 1) {
        expect(() => decode_bundled_trust(bytes.subarray(0, length))).toThrow();
    }
    const extended = new Uint8Array(bytes.byteLength + 32);
    extended.set(bytes);
    expect(() => decode_bundled_trust(extended)).toThrow();
    for (const [offset, value] of [
        [8, 257],
        [8, 4],
        [16, 1],
        [20, 0],
        [20, 16_385],
    ] as const) {
        const changed = bytes.slice();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_bundled_trust(changed)).toThrow();
    }
});

function snapshot(handle = 0): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(new TextEncoder().encode("ZTS1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, 1, true);
    return bytes;
}

test("native startup admits its roots once and closes the opened session if admission fails", async () => {
    const requests: Uint8Array[] = [];
    const roots = new Uint8Array([41, 42]);
    const engine = await create_engine_with(
        (source, decode) => {
            requests.push(source);
            return Promise.resolve(decode(snapshot(requests.length === 1 ? 0 : 2)));
        },
        (session) => {
            expect(session).toBe(17);
            return Promise.resolve(roots);
        }
    );
    roots.fill(0);
    expect(await engine.start({ magnet: "m", output_path: "x" })).toBe(2);
    const [, start_bytes] = requests;
    assert(start_bytes);
    const start = new DataView(start_bytes.buffer);
    expect(start.getUint32(4, true)).toBe(1);
    expect(start_bytes.includes(41)).toBe(false);
    await engine.close();
    const failed: Uint8Array[] = [];
    await expect(
        create_engine_with(
            (source, decode) => {
                failed.push(source);
                return Promise.resolve(decode(snapshot()));
            },
            () => Promise.reject(new Error("TlsTrustRequired"))
        )
    ).rejects.toThrow("TlsTrustRequired");
    expect(failed).toHaveLength(2);
    const [, close_bytes] = failed;
    assert(close_bytes);
    const close = new DataView(close_bytes.buffer);
    expect(close.getUint32(4, true)).toBe(6);
    expect(close.getUint32(36, true)).toBe(17);
});
