import { expect, test } from "bun:test";
import { create_engine_with } from "../src/engine.ts";
import { encode_command } from "../src/engine_codec.ts";
import { error_code_names } from "../src/error_codes.ts";
import { decode_file_policy, encode_file_policy_command } from "../src/file_policy_codec.ts";
import type { DownloadOptions } from "../src/types.ts";

const generation = 9_007_199_254_740_993n;

function reply(): Uint8Array {
    const bytes = new Uint8Array(114);
    bytes.set(new TextEncoder().encode("ZTP1"));
    const view = new DataView(bytes.buffer);
    for (const [offset, value] of [
        [4, 17],
        [8, 2],
        [12, 5],
        [72, 3],
        [76, 1],
        [80, 9],
    ]) {
        view.setUint32(offset as number, value as number, true);
    }
    view.setBigUint64(16, generation + 1n, true);
    view.setBigUint64(24, generation, true);
    view.setBigUint64(32, generation - 1n, true);
    view.setBigUint64(40, 1n, true);
    view.setBigUint64(48, 10n, true);
    view.setBigUint64(56, generation, true);
    view.setBigUint64(64, 3n, true);
    view.setBigUint64(88, 1n, true);
    view.setUint32(96, 2, true);
    view.setUint32(100, 3, true);
    bytes.set([0, 7, 0, 4, 0, 4, 0, 0, 0, 0], 104);
    return bytes;
}

function bootstrap(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(new TextEncoder().encode("ZTS1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    return bytes;
}

test("file policy codec retains bigints, independent vectors and immutable snapshots", () => {
    const bytes = reply();
    const result = decode_file_policy(bytes);
    bytes.fill(0);
    expect(result.session_id).toBe(17);
    expect(result.handle).toBe(2);
    expect(result.policy.requested_generation).toBe(generation + 1n);
    expect(result.policy.applied_generation).toBe(generation);
    expect(result.policy.completed_generation).toBe(generation - 1n);
    expect(result.policy.target_bytes).toBe(generation);
    expect(result.policy.verified_target_bytes).toBe(3n);
    expect(result.policy.priorities).toEqual([0, 7, 0, 4, 0]);
    expect(result.policy.applied_priorities).toEqual([4, 0, 0, 0, 0]);
    expect(result.policy.pending).toBe(true);
    expect(result.policy.applying).toBe(false);
    expect(result.policy.first_last).toBe(false);
    expect(result.policy.requested_first_last).toBe(true);
    expect(result.policy.created_files).toBe(1n);
    expect(result.policy.invalidated_pieces).toBe(2);
    expect(result.policy.recovered_pieces).toBe(3);
    expect(result.policy.error).toBeNull();
    for (const value of [
        result,
        result.policy,
        result.policy.priorities,
        result.policy.applied_priorities,
    ]) {
        expect(Object.isFrozen(value)).toBe(true);
    }
});

test("file policy codec rejects every truncation and malformed shape", () => {
    const bytes = reply();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_file_policy(bytes.subarray(0, length))).toThrow();
    }
    expect(() => decode_file_policy(new Uint8Array(115))).toThrow();
    for (const [offset, value] of [
        [0, 0],
        [12, 0],
        [12, 64],
        [12, 65],
        [80, 16],
    ]) {
        const source = reply();
        new DataView(source.buffer).setUint32(offset as number, value as number, true);
        expect(() => decode_file_policy(source)).toThrow("InvalidFilePolicySnapshot");
    }
    for (const offset of [104, 109]) {
        const source = reply();
        source[offset] = 8;
        expect(() => decode_file_policy(source)).toThrow("InvalidFilePolicySnapshot");
    }
});

test("file policy codec rejects counter, generation and mask inconsistencies", () => {
    const invalid: readonly (readonly [number, bigint])[] = [
        [16, 0n],
        [24, 0n],
        [24, generation + 2n],
        [32, generation + 1n],
        [40, 2n],
        [48, 0n],
        [64, generation + 1n],
        [88, 32n],
    ];
    for (const [offset, value] of invalid) {
        const source = reply();
        new DataView(source.buffer).setBigUint64(offset, value, true);
        expect(() => decode_file_policy(source)).toThrow("InvalidFilePolicySnapshot");
    }
    for (const [offset, value] of [
        [72, 65_537],
        [76, 4],
        [80, 2],
        [96, 65_537],
        [100, 65_537],
    ]) {
        const source = reply();
        new DataView(source.buffer).setUint32(offset as number, value as number, true);
        expect(() => decode_file_policy(source)).toThrow("InvalidFilePolicySnapshot");
    }
    const same_generation = reply();
    new DataView(same_generation.buffer).setBigUint64(16, generation, true);
    expect(() => decode_file_policy(same_generation)).toThrow("InvalidFilePolicySnapshot");
    const pending_error = reply();
    new DataView(pending_error.buffer).setUint32(84, 1, true);
    expect(() => decode_file_policy(pending_error)).toThrow("InvalidFilePolicySnapshot");
});

test("file policy codec preserves applied errors and full-width masks", () => {
    const source = new Uint8Array(232);
    source.set(reply().subarray(0, 104));
    const view = new DataView(source.buffer);
    view.setUint32(12, 64, true);
    view.setUint32(80, 0, true);
    view.setUint32(84, error_code_names().indexOf("FileNotFound") + 1, true);
    const last = 2n ** 63n;
    view.setBigUint64(40, last, true);
    view.setBigUint64(48, last, true);
    view.setBigUint64(88, last, true);
    source[167] = 7;
    source[231] = 4;
    const result = decode_file_policy(source);
    expect(result.policy.file_count).toBe(64);
    expect(result.policy.selected_files).toBe(last);
    expect(result.policy.requested_files).toBe(last);
    expect(result.policy.created_files).toBe(last);
    expect(result.policy.error?.code).toBe("FileNotFound");
    expect(Object.isFrozen(result.policy.error)).toBe(true);
    view.setUint32(84, 0xff_ff_ff_ff, true);
    expect(() => decode_file_policy(source)).toThrow("InvalidNativeResult");
});

test("file policy codec rejects shared, detached, oversized and non-byte sources", () => {
    expect(() => decode_file_policy(new Uint8Array(new SharedArrayBuffer(114)))).toThrow(
        "ExpectedUnsharedUint8Array"
    );
    const source = reply();
    structuredClone(source.buffer, { transfer: [source.buffer] });
    expect(() => decode_file_policy(source)).toThrow("DetachedArrayBuffer");
    expect(() => decode_file_policy(new Uint8Array(104 + 2 * 65_536 + 1))).toThrow("InputTooLarge");
    expect(() => decode_file_policy(new Uint16Array(57) as never)).toThrow(
        "ExpectedUnsharedUint8Array"
    );
});

test("file policy commands preserve ABI fields and all priority options", () => {
    const source = encode_file_policy_command(21, 17, 2, [0, 7, 0, 4, 0], { first_last: true });
    expect(source).toHaveLength(45);
    const view = new DataView(source.buffer);
    expect(new TextDecoder().decode(source.subarray(0, 4))).toBe("ZTE1");
    for (const [offset, value] of [
        [4, 21],
        [8, 2],
        [24, 1],
        [28, 5],
        [36, 17],
    ]) {
        expect(view.getUint32(offset as number, true)).toBe(value as number);
    }
    expect(Array.from(source.subarray(40))).toEqual([0, 7, 0, 4, 0]);
    expect(Array.from(source.subarray(12, 24))).toEqual(new Array(12).fill(0));
    expect(view.getUint32(32, true)).toBe(0);
    const snapshot = encode_file_policy_command(22, 17, 2);
    expect(snapshot).toHaveLength(40);
    expect(new DataView(snapshot.buffer).getUint32(28, true)).toBe(0);
    const maximum = encode_file_policy_command(21, 17, 2, new Array(64).fill(7));
    expect(maximum).toHaveLength(104);
    expect(Array.from(maximum.subarray(40))).toEqual(new Array(64).fill(7));
    const large = encode_file_policy_command(21, 17, 2, new Array(5000).fill(1));
    expect(large).toHaveLength(5040);
    expect(new DataView(large.buffer).getUint32(28, true)).toBe(5000);
});

test("file policy codec decodes snapshots beyond sixty four files", () => {
    const count = 200;
    const bytes = new Uint8Array(104 + count * 2);
    bytes.set([0x5a, 0x54, 0x50, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 3, true);
    view.setUint32(8, 9, true);
    view.setUint32(12, count, true);
    view.setBigUint64(16, 2n, true);
    view.setBigUint64(24, 1n, true);
    view.setBigUint64(40, 2n ** 63n - 1n, true);
    bytes.fill(4, 104 + count, 104 + count + 64);
    bytes[104 + 130] = 7;
    const decoded = decode_file_policy(bytes);
    expect(decoded.policy.file_count).toBe(count);
    expect(decoded.policy.priorities[130]).toBe(7);
    expect(decoded.policy.requested_files).toBe(0n);
    expect(decoded.policy.applied_priorities.slice(0, 64)).toEqual(new Array(64).fill(4));
    view.setBigUint64(40, 2n ** 64n - 1n, true);
    expect(() => decode_file_policy(bytes)).toThrow("InvalidFilePolicySnapshot");
});

test("file policy commands reject malformed vectors and operation arguments", () => {
    for (const vector of [undefined, [], new Array(65_537).fill(4), new Uint8Array(5)]) {
        expect(() => encode_file_policy_command(21, 17, 2, vector as never)).toThrow(
            "FilePriorityCountMismatch"
        );
    }
    for (const priority of [-1, 8, 1.5, Number.NaN, Number.POSITIVE_INFINITY, "4", undefined]) {
        expect(() => encode_file_policy_command(21, 17, 2, [priority] as never)).toThrow(
            "InvalidFilePriority"
        );
    }
    expect(() => encode_file_policy_command(21, 17, 2, [4], { first_last: 1 } as never)).toThrow(
        "InvalidFilePriority"
    );
    expect(() => encode_file_policy_command(22, 17, 2, [4])).toThrow("InvalidEngineOperation");
    expect(() => encode_file_policy_command(22, 17, 2, undefined, { first_last: false })).toThrow(
        "InvalidEngineOperation"
    );
});

test("file policy facade verifies session and handle correlation and closed state", async () => {
    let mode = "valid";
    let calls = 0;
    const engine = await create_engine_with((command, decode) => {
        calls += 1;
        const operation = new DataView(command.buffer).getUint32(4, true);
        if (operation === 0 || operation === 6) {
            return decode(bootstrap());
        }
        expect(operation === 21 || operation === 22).toBe(true);
        const bytes = reply();
        const view = new DataView(bytes.buffer);
        if (mode === "session") {
            view.setUint32(4, 18, true);
        } else if (mode === "handle") {
            view.setUint32(8, 3, true);
        }
        return decode(bytes);
    });
    expect((await engine.file_policy(2)).requested_generation).toBe(generation + 1n);
    expect((await engine.set_file_priorities(2, [0, 7, 0, 4, 0])).requested_files).toBe(10n);
    mode = "session";
    await expect(engine.file_policy(2)).rejects.toThrow("InvalidEngineSession");
    mode = "handle";
    await expect(engine.set_file_priorities(2, [0, 7, 0, 4, 0])).rejects.toThrow(
        "InvalidEngineHandle"
    );
    const before = calls;
    for (const handle of [0, -1, 1.5, Number.NaN, 0xff_ff_ff_ff]) {
        await expect(engine.file_policy(handle)).rejects.toThrow("InvalidHandle");
    }
    expect(calls).toBe(before);
    await engine.close();
    await expect(engine.file_policy(2)).rejects.toThrow("EngineClosed");
    await expect(engine.set_file_priorities(2, [4, 4, 4, 4, 4])).rejects.toThrow("EngineClosed");
});

const download = {
    magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
    output_path: "dynamic-output",
};
const root = new Uint8Array([1, 2, 3]);
const routes = [
    { extra: {}, opcode: 1 },
    { extra: { dht_bootstrap: "[::1]:6881" }, opcode: 11 },
    { extra: { tls_root_der: root }, opcode: 13 },
    { extra: { dht_bootstrap: "127.0.0.1:6881", tls_root_der: root }, opcode: 13 },
] as const;

test("dynamic selection composes all eight flag values across plain, DHT and TLS starts", () => {
    for (const route of routes) {
        for (let flags = 0; flags <= 7; flags += 1) {
            const options: DownloadOptions = {
                ...download,
                ...route.extra,
                dynamic_selection: flags >= 4,
                resume_existing: flags % 2 === 1,
                transport: Math.floor(flags / 2) % 2 === 1 ? "utp" : "tcp",
            };
            const source = encode_command(1, 17, 0, options);
            const view = new DataView(source.buffer);
            expect(view.getUint32(4, true)).toBe(route.opcode);
            expect(view.getUint32(24, true)).toBe(flags);
            expect(view.getUint32(36, true)).toBe(17);
            expect(view.getUint32(28, true)).toBe(download.magnet.length);
            expect(view.getUint32(32, true)).toBe(download.output_path.length);
            const header = route.opcode === 1 ? 40 : 48;
            expect(
                new TextDecoder().decode(source.subarray(header, header + download.magnet.length))
            ).toBe(download.magnet);
            const path = header + download.magnet.length;
            expect(
                new TextDecoder().decode(source.subarray(path, path + download.output_path.length))
            ).toBe(download.output_path);
            if (route.opcode !== 1) {
                const bootstrap = options.dht_bootstrap ?? "";
                const trust = options.tls_root_der ?? new Uint8Array();
                expect(view.getUint32(40, true)).toBe(bootstrap.length);
                expect(view.getUint32(44, true)).toBe(trust.byteLength);
                const suffix = path + download.output_path.length;
                expect(
                    new TextDecoder().decode(source.subarray(suffix, suffix + bootstrap.length))
                ).toBe(bootstrap);
                expect(source.subarray(suffix + bootstrap.length)).toEqual(trust);
            }
        }
    }
});

test("absent dynamic selection preserves legacy payloads and malformed flags are rejected", () => {
    for (const route of routes) {
        const plain = { ...download, ...route.extra };
        expect(encode_command(1, 17, 0, plain)).toEqual(
            encode_command(1, 17, 0, { ...plain, dynamic_selection: false })
        );
        for (const dynamic_selection of [0, 1, null, "true", {}, [], Number.NaN]) {
            expect(() =>
                encode_command(1, 17, 0, {
                    ...plain,
                    dynamic_selection: dynamic_selection as never,
                })
            ).toThrow("InvalidFilePriority");
        }
    }
    for (const opcode of [0, 2, 3, 4, 5, 6, 11, 13, 21, 22]) {
        expect(() =>
            encode_command(opcode, 17, 2, {
                ...download,
                dynamic_selection: true,
            })
        ).toThrow("InvalidEngineOperation");
    }
});

test("dynamic selection and automatic incoming service preserve flags on every route", () => {
    for (const route of routes) {
        for (const transport of ["tcp", "utp"] as const) {
            const bytes = encode_command(1, 17, 0, {
                ...download,
                ...route.extra,
                dynamic_selection: true,
                resume_existing: true,
                seed_after_download: {},
                transport,
            });
            const view = new DataView(bytes.buffer);
            expect(view.getUint32(4, true)).toBe(16);
            expect(view.getUint32(24, true)).toBe(transport === "utp" ? 7 : 5);
        }
    }
});

test("dynamic and transport getters are captured once even when their values change", () => {
    for (const route of routes) {
        const reads = { dynamic: 0, resume: 0, transport: 0 };
        const source = encode_command(1, 17, 0, {
            ...download,
            ...route.extra,
            get dynamic_selection() {
                reads.dynamic += 1;
                return reads.dynamic === 1;
            },
            get resume_existing() {
                reads.resume += 1;
                return reads.resume === 1;
            },
            get transport() {
                reads.transport += 1;
                return reads.transport === 1 ? "utp" : "tcp";
            },
        });
        expect(reads).toEqual({ dynamic: 1, resume: 1, transport: 1 });
        expect(new DataView(source.buffer).getUint32(24, true)).toBe(7);
    }
    let reads = 0;
    expect(() =>
        encode_command(1, 17, 0, {
            ...download,
            get dynamic_selection() {
                reads += 1;
                return (reads === 1 ? "true" : true) as never;
            },
        })
    ).toThrow("InvalidFilePriority");
    expect(reads).toBe(1);
    expect(() =>
        encode_command(1, 17, 0, {
            ...download,
            get dynamic_selection(): boolean {
                throw new Error("DynamicGetterFailure");
            },
        })
    ).toThrow("DynamicGetterFailure");
});

test("a changing dynamic getter cannot enable the flag after false was validated", () => {
    let reads = 0;
    const source = encode_command(1, 17, 0, {
        ...download,
        get dynamic_selection() {
            reads += 1;
            return reads !== 1;
        },
    });
    expect(reads).toBe(1);
    expect(new DataView(source.buffer).getUint32(24, true)).toBe(0);
});
