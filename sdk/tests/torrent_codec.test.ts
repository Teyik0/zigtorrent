import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import {
    encode_command,
    engine_legacy_request_bytes_max,
    engine_request_bytes_max,
} from "../src/engine_codec.ts";
import {
    decode_export_chunk,
    decode_exported_torrent,
    encode_export_chunk_command,
    encode_stage_commands,
    stage_chunk_bytes,
    torrent_staged_bytes_max,
} from "../src/torrent_codec.ts";
import type { DownloadOptions } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const base = {
    magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
    output_path: "out",
};

function exported(torrent = new Uint8Array([100, 101]), format = 0): Uint8Array {
    const bytes = new Uint8Array(24 + torrent.length);
    bytes.set([0x5a, 0x54, 0x54, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, format, true);
    view.setUint32(16, torrent.length, true);
    bytes.set(torrent, 24);
    return bytes;
}

test("torrent export copies bytes independently before the native result expires", () => {
    const bytes = exported();
    const value = decode_exported_torrent(bytes);
    bytes.fill(0);
    expect(value.session_id).toBe(17);
    expect(value.handle).toBe(2);
    expect(value.torrent).toEqual(new Uint8Array([100, 101]));
    expect(Object.isFrozen(value)).toBe(true);
});

test("torrent import selects a dedicated command without silently ignoring its bytes", () => {
    const options = { ...base, torrent: new Uint8Array([100, 101]) };
    const bytes = encode_command(1, 17, 0, options);
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(31);
    expect(view.getUint32(40, true)).toBe(2);
    expect(bytes.subarray(72 + base.magnet.length, 74 + base.magnet.length)).toEqual(
        options.torrent
    );
});

test("torrent import encodes the complete fixed header and ordered binary payload", () => {
    const torrent = new Uint8Array([0, 100, 101, 255]);
    const options = {
        ...base,
        dht_bootstrap: "127.0.0.1:8",
        dynamic_selection: true,
        peer_timeout_ms: 2345,
        resume_existing: true,
        seed_after_download: {
            listen_address: "[::1]:0",
            peer_timeout_ms: 4567,
            tracker_timeout_ms: 5678,
        },
        source_timeout_ms: 3456,
        timeout_ms: 1234,
        tls_root_der: new Uint8Array([0x30, 0, 0xff]),
        torrent,
        transport: "utp" as const,
    };
    const bytes = encode_command(1, 17, 0, options);
    const view = new DataView(bytes.buffer);
    const expected = [
        31,
        0,
        1234,
        2345,
        3456,
        15,
        base.magnet.length,
        base.output_path.length,
        17,
        4,
        7,
        11,
        3,
        4567,
        5678,
        0,
        0,
    ];
    expect(bytes.subarray(0, 4)).toEqual(new Uint8Array([0x5a, 0x54, 0x45, 0x31]));
    for (const [index, value] of expected.entries()) {
        expect(view.getUint32(4 + index * 4, true)).toBe(value);
    }
    expect(bytes.subarray(72)).toEqual(
        new Uint8Array(
            Buffer.concat([
                Buffer.from(base.magnet),
                torrent,
                Buffer.from(base.output_path),
                Buffer.from("[::1]:0"),
                Buffer.from("127.0.0.1:8"),
                options.tls_root_der,
            ])
        )
    );
});

test("torrent import combinations keep all sixteen flags and absent seed fields exact", () => {
    for (let flags = 0; flags < 16; flags += 1) {
        const auto = flags >= 8;
        const options = {
            ...base,
            dynamic_selection: Math.floor(flags / 4) % 2 !== 0,
            resume_existing: flags % 2 !== 0,
            seed_after_download: auto ? {} : undefined,
            torrent: new Uint8Array([100, 101]),
            transport: Math.floor(flags / 2) % 2 === 0 ? ("tcp" as const) : ("utp" as const),
        };
        const bytes = encode_command(1, 17, 0, options);
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(31);
        expect(view.getUint32(24, true)).toBe(flags);
        expect(view.getUint32(44, true)).toBe(auto ? 11 : 0);
        expect(view.getUint32(48, true)).toBe(0);
        expect(view.getUint32(52, true)).toBe(0);
        expect(view.getUint32(56, true)).toBe(auto ? 30_000 : 0);
        expect(view.getUint32(60, true)).toBe(auto ? 3000 : 0);
        expect(view.getUint32(64, true)).toBe(0);
        expect(view.getUint32(68, true)).toBe(0);
    }
    expect(encode_command(1, 17, 0, { ...base, torrent: undefined })).toEqual(
        encode_command(1, 17, 0, base)
    );
});

test("torrent import rejects invalid buffers and control operations without fallback", () => {
    for (const invalid of [
        null,
        "torrent",
        [],
        {},
        new ArrayBuffer(4),
        new DataView(new ArrayBuffer(4)),
        new Uint8Array(new SharedArrayBuffer(2)),
    ]) {
        expect(() => encode_command(1, 17, 0, { ...base, torrent: invalid as Uint8Array })).toThrow(
            "ExpectedUnsharedUint8Array"
        );
    }
    expect(() => encode_command(1, 17, 0, { ...base, torrent: new Uint8Array() })).toThrow(
        "InvalidEngineRequest"
    );
    const detached = new Uint8Array(2);
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => encode_command(1, 17, 0, { ...base, torrent: detached })).toThrow(
        "DetachedArrayBuffer"
    );
    expect(() =>
        encode_command(1, 17, 0, {
            ...base,
            torrent: new Uint8Array(torrent_staged_bytes_max + 1),
        })
    ).toThrow("InputTooLarge");
    for (const opcode of [0, 2, 3, 6, 7, 29, 30]) {
        expect(() =>
            encode_command(opcode, 17, 2, { ...base, torrent: new Uint8Array([100, 101]) })
        ).toThrow("InvalidEngineOperation");
    }
});

test("torrent import reaches the declared request bound with every field at capacity", () => {
    const bytes = encode_command(1, 17, 0, {
        dht_bootstrap: "b".repeat(128),
        magnet: "m".repeat(65_536),
        output_path: "p".repeat(4096),
        seed_after_download: { listen_address: "l".repeat(128) },
        tls_root_der: new Uint8Array(262_144),
        torrent: new Uint8Array(1_083_881),
    });
    expect(bytes.byteLength).toBe(1_415_985);
    expect(bytes.byteLength).toBe(engine_legacy_request_bytes_max);
    expect(bytes.byteLength).toBeLessThanOrEqual(engine_request_bytes_max);
    expect(new DataView(bytes.buffer).getUint32(40, true)).toBe(1_083_881);
    expect(new DataView(bytes.buffer).getUint32(52, true)).toBe(262_144);
});

test("torrent export rejects malformed headers lengths truncation and unshared violations", () => {
    const bytes = exported();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_exported_torrent(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [0, 0],
        [4, 0],
        [8, 0],
        [8, 0xff_ff_ff_ff],
        [12, 2],
        [16, 0],
        [16, 3],
        [16, 1_083_882],
        [20, 1],
    ] as const) {
        const changed = exported();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_exported_torrent(changed)).toThrow();
    }
    expect(() => decode_exported_torrent(new Uint8Array([...bytes, 0]))).toThrow();
    expect(() => decode_exported_torrent(new Uint8Array(1_083_906))).toThrow("InputTooLarge");
    const shared = new Uint8Array(new SharedArrayBuffer(bytes.length));
    shared.set(bytes);
    expect(() => decode_exported_torrent(shared)).toThrow("ExpectedUnsharedUint8Array");
    structuredClone(bytes.buffer, { transfer: [bytes.buffer] });
    expect(() => decode_exported_torrent(bytes)).toThrow("DetachedArrayBuffer");
});

test("torrent export accepts the maximum envelope and v2 format with an offset view", () => {
    const payload = new Uint8Array(1_083_881);
    payload[0] = 100;
    payload[payload.length - 1] = 101;
    const bytes = exported(payload, 1);
    const outer = new Uint8Array(bytes.length + 13);
    outer.set(bytes, 7);
    const value = decode_exported_torrent(outer.subarray(7, 7 + bytes.length));
    expect(value.torrent.byteLength).toBe(1_083_881);
    expect(value.torrent.buffer.byteLength).toBe(1_083_881);
    expect(value.torrent[0]).toBe(100);
    expect(value.torrent.at(-1)).toBe(101);
    value.torrent[0] = 0;
    expect(outer[31]).toBe(100);
});

test("torrent import captures changing option getters once before serialization", () => {
    const calls = new Map<string, number>();
    const original = {
        ...base,
        dht_bootstrap: "127.0.0.1:9",
        dynamic_selection: true,
        peer_timeout_ms: 800,
        resume_existing: true,
        seed_after_download: {
            listen_address: "127.0.0.1:0",
            peer_timeout_ms: 600,
            tracker_timeout_ms: 500,
        },
        source_timeout_ms: 700,
        timeout_ms: 900,
        tls_root_der: new Uint8Array([0x30, 0]),
        torrent: new Uint8Array([100, 101]),
        transport: "utp" as const,
    };
    const options = {} as DownloadOptions;
    for (const [key, value] of Object.entries(original)) {
        Object.defineProperty(options, key, {
            get: () => {
                const count = (calls.get(key) ?? 0) + 1;
                calls.set(key, count);
                return count === 1 ? value : undefined;
            },
        });
    }
    const expected = encode_command(1, 17, 0, original);
    const actual = encode_command(1, 17, 0, options);
    expect(actual).toEqual(expected);
    expect(Array.from(calls.values()).every((count) => count === 1)).toBe(true);
    original.torrent.fill(0);
    expect(actual.subarray(72 + base.magnet.length, 74 + base.magnet.length)).toEqual(
        new Uint8Array([100, 101])
    );
});

function bootstrap(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set([0x5a, 0x54, 0x53, 0x31]);
    new DataView(bytes.buffer).setUint32(4, 17, true);
    new DataView(bytes.buffer).setUint32(8, 2, true);
    return bytes;
}

test("torrent facade owns exported bytes after later calls and close", async () => {
    const operations: number[] = [];
    const api = wrap_engine(
        await create_engine_with((source, decode) => {
            const view = new DataView(source.buffer);
            const opcode = view.getUint32(4, true);
            operations.push(opcode);
            if (opcode !== 30) {
                return decode(bootstrap());
            }
            expect(source.byteLength).toBe(40);
            expect(view.getUint32(8, true)).toBe(2);
            expect(view.getUint32(36, true)).toBe(17);
            for (const offset of [12, 16, 20, 24, 28, 32]) {
                expect(view.getUint32(offset, true)).toBe(0);
            }
            const bytes = exported();
            const value = decode(bytes);
            bytes.fill(0);
            return value;
        })
    );
    const pending = api.export_torrent(2);
    expect(pending).toBeInstanceOf(Promise);
    const bytes = unwrap(await pending);
    unwrap(await api.export_torrent(2));
    unwrap(await api.remove(2));
    unwrap(await api.close());
    expect(bytes).toEqual(new Uint8Array([100, 101]));
    expect(operations).toEqual([0, 30, 30, 5, 6]);
    expect((await api.export_torrent(2)).error?.code).toBe("EngineClosed");
});

test("torrent facade validates handles and correlates export replies", async () => {
    for (const mismatch of ["session", "handle"]) {
        let calls = 0;
        const api = wrap_engine(
            await create_engine_with((source, decode) => {
                calls += 1;
                if (new DataView(source.buffer).getUint32(4, true) !== 30) {
                    return decode(bootstrap());
                }
                const bytes = exported();
                new DataView(bytes.buffer).setUint32(
                    mismatch === "session" ? 4 : 8,
                    mismatch === "session" ? 18 : 3,
                    true
                );
                return decode(bytes);
            })
        );
        expect((await api.export_torrent(2)).error?.code).toBe(
            mismatch === "session" ? "InvalidEngineSession" : "InvalidEngineHandle"
        );
        const previous = calls;
        for (const handle of [0, -1, 1.5, Number.NaN, 0xff_ff_ff_ff]) {
            expect((await api.export_torrent(handle)).error?.code).toBe("InvalidHandle");
        }
        expect(calls).toBe(previous);
        unwrap(await api.close());
    }
});

test("torrent import rejects invalid option values without falling back", () => {
    const imported = { ...base, torrent: new Uint8Array([100, 101]) };
    for (const [name, value, error] of [
        ["resume_existing", 1, "InvalidResumeFlag"],
        ["dynamic_selection", 1, "InvalidFilePriority"],
        ["transport", "udp", "InvalidTransport"],
        ["timeout_ms", 0, "InvalidTimeout"],
        ["peer_timeout_ms", 60_001, "InvalidTimeout"],
        ["source_timeout_ms", 1.5, "InvalidTimeout"],
        ["seed_after_download", null, "InvalidSeedOptions"],
        ["seed_after_download", [], "InvalidSeedOptions"],
        ["seed_after_download", { peer_timeout_ms: 0 }, "InvalidTimeout"],
        ["seed_after_download", { tracker_timeout_ms: 0 }, "InvalidTimeout"],
        ["tls_root_der", new Uint8Array(), "TlsTrustRequired"],
        ["magnet", "m".repeat(65_537), "InputTooLarge"],
        ["output_path", "p".repeat(4097), "InputTooLarge"],
        ["dht_bootstrap", "b".repeat(129), "InputTooLarge"],
        ["seed_after_download", { listen_address: "l".repeat(129) }, "InputTooLarge"],
    ] as const) {
        expect(() =>
            encode_command(1, 17, 0, { ...imported, [name]: value } as DownloadOptions)
        ).toThrow(error);
    }
});

test("torrent export clears reserved fields while preserving legacy control bytes", () => {
    for (const opcode of [29, 30]) {
        const bytes = encode_command(opcode, 17, 2);
        const expected = new Uint8Array(40);
        expected.set([0x5a, 0x54, 0x45, 0x31]);
        const view = new DataView(expected.buffer);
        view.setUint32(4, opcode, true);
        view.setUint32(8, 2, true);
        view.setUint32(36, 17, true);
        expect(bytes).toEqual(expected);
    }
    const legacy = new DataView(encode_command(2, 17, 2).buffer);
    expect(legacy.getUint32(12, true)).toBe(30_000);
    expect(legacy.getUint32(16, true)).toBe(3000);
    expect(legacy.getUint32(20, true)).toBe(3000);
});

test("torrent import ignores overridden typed array accessors when advancing payload", () => {
    const torrent = new Uint8Array([100, 101]);
    const reads: string[] = [];
    for (const key of ["byteLength", "byteOffset", "buffer"]) {
        Object.defineProperty(torrent, key, {
            get: () => {
                reads.push(key);
                if (key === "byteLength") {
                    return 0;
                }
                throw new Error("UnexpectedTypedArrayAccessor");
            },
        });
    }
    const bytes = encode_command(1, 17, 0, { ...base, output_path: "target", torrent });
    const start = 72 + base.magnet.length;
    expect(new DataView(bytes.buffer).getUint32(40, true)).toBe(2);
    expect(bytes.subarray(start, start + 2)).toEqual(new Uint8Array([100, 101]));
    expect(Buffer.from(bytes.subarray(start + 2)).toString()).toBe("target");
    expect(reads).toEqual([]);
});

function export_chunk(total: number, offset: number, chunk: Uint8Array, handle = 2): Uint8Array {
    const bytes = new Uint8Array(32 + chunk.byteLength);
    bytes.set([0x5a, 0x54, 0x54, 0x32]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, 1, true);
    view.setUint32(16, total, true);
    view.setUint32(20, offset, true);
    view.setUint32(24, chunk.byteLength, true);
    bytes.set(chunk, 32);
    return bytes;
}

test("torrent import past the inline bound stages ordered chunks and flags the command", () => {
    const torrent = new Uint8Array(2 * stage_chunk_bytes + 5);
    torrent[0] = 1;
    torrent[torrent.length - 1] = 2;
    const command = encode_command(1, 17, 0, { ...base, torrent });
    const view = new DataView(command.buffer);
    expect(view.getUint32(4, true)).toBe(31);
    expect(Math.floor(view.getUint32(24, true) / 128) % 2).toBe(1);
    expect(view.getUint32(40, true)).toBe(0);
    expect(command.byteLength).toBeLessThan(stage_chunk_bytes);
    const stages = encode_stage_commands(17, torrent);
    expect(stages.length).toBe(3);
    let assembled = 0;
    for (const stage of stages) {
        const header = new DataView(stage.buffer);
        expect(header.getUint32(4, true)).toBe(120);
        expect(header.getUint32(8, true)).toBe(assembled);
        expect(header.getUint32(12, true)).toBe(torrent.length);
        expect(header.getUint32(36, true)).toBe(17);
        assembled += stage.byteLength - 40;
    }
    expect(assembled).toBe(torrent.length);
    expect(stages.at(-1)?.at(-1)).toBe(2);
    expect(() => encode_stage_commands(17, new Uint8Array())).toThrow("InvalidEngineRequest");
});

test("torrent export chunks decode totals offsets and reject inconsistent headers", () => {
    const value = decode_export_chunk(export_chunk(5, 2, new Uint8Array([7, 8])));
    expect(value.total).toBe(5);
    expect(value.offset).toBe(2);
    expect(value.chunk).toEqual(new Uint8Array([7, 8]));
    for (const [offset, field] of [
        [16, 0],
        [16, 3],
        [20, 4],
        [24, 9],
        [28, 1],
        [12, 2],
    ] as const) {
        const changed = export_chunk(5, 2, new Uint8Array([7, 8]));
        new DataView(changed.buffer).setUint32(offset, field, true);
        expect(() => decode_export_chunk(changed)).toThrow();
    }
    const command = new DataView(encode_export_chunk_command(17, 2, 9).buffer);
    expect(command.getUint32(4, true)).toBe(121);
    expect(command.getUint32(8, true)).toBe(2);
    expect(command.getUint32(12, true)).toBe(9);
    expect(() => encode_export_chunk_command(17, 2, -1)).toThrow("InvalidEngineRequest");
});

test("torrent facade stages large imports and falls back to chunked export", async () => {
    const operations: number[] = [];
    const payload = new Uint8Array(1_083_884).map((_, index) => index % 251);
    const api = wrap_engine(
        await create_engine_with((source, decode) => {
            const view = new DataView(source.buffer, source.byteOffset, source.byteLength);
            const opcode = view.getUint32(4, true);
            operations.push(opcode);
            if (opcode === 30) {
                throw new Error("OutputTooSmall");
            }
            if (opcode === 121) {
                const offset = view.getUint32(12, true);
                const end = Math.min(payload.length, offset + stage_chunk_bytes);
                return decode(export_chunk(payload.length, offset, payload.subarray(offset, end)));
            }
            return decode(bootstrap());
        })
    );
    unwrap(await api.start({ ...base, torrent: payload }));
    expect(operations.slice(0, 4)).toEqual([0, 120, 120, 31]);
    const exported_bytes = unwrap(await api.export_torrent(2));
    expect(exported_bytes).toEqual(payload);
    expect(operations.slice(4)).toEqual([30, 121, 121]);
});

type StagingRegion = { length: number; total: number; exporting: boolean };

function stage_into(region: StagingRegion, view: DataView, chunk_bytes: number): void {
    const offset = view.getUint32(8, true);
    const total = view.getUint32(12, true);
    if (offset === 0) {
        Object.assign(region, { exporting: false, length: 0, total });
    }
    if (total !== region.total || offset !== region.length) {
        throw new Error("InvalidEngineRequest");
    }
    region.length += chunk_bytes;
}

function take_staged(region: StagingRegion): void {
    if (region.total === 0 || region.length !== region.total || region.exporting) {
        throw new Error("InvalidEngineRequest");
    }
    Object.assign(region, { length: 0, total: 0 });
}

function export_from(region: StagingRegion, view: DataView, payload: Uint8Array): Uint8Array {
    const offset = view.getUint32(12, true);
    if (offset === 0) {
        Object.assign(region, { exporting: true, length: 0, total: 0 });
    } else if (!region.exporting) {
        throw new Error("InvalidEngineRequest");
    }
    const end = Math.min(payload.length, offset + stage_chunk_bytes);
    return export_chunk(payload.length, offset, payload.subarray(offset, end));
}

test("torrent facade serializes concurrent staged starts and chunked exports", async () => {
    const region: StagingRegion = { exporting: false, length: 0, total: 0 };
    const operations: number[] = [];
    const first = new Uint8Array(1_083_882).fill(1);
    const second = new Uint8Array(1_083_900).fill(2);
    const exported_payload = new Uint8Array(stage_chunk_bytes + 3).fill(3);
    const api = wrap_engine(
        await create_engine_with(async (source, decode) => {
            await new Promise((resolve) => setTimeout(resolve, 1));
            const view = new DataView(source.buffer, source.byteOffset, source.byteLength);
            const opcode = view.getUint32(4, true);
            operations.push(opcode);
            if (opcode === 120) {
                stage_into(region, view, source.byteLength - 40);
            } else if (opcode === 31) {
                take_staged(region);
            } else if (opcode === 30) {
                throw new Error("OutputTooSmall");
            } else if (opcode === 121) {
                return decode(export_from(region, view, exported_payload));
            }
            return decode(bootstrap());
        })
    );
    const results = await Promise.all([
        api.start({ ...base, torrent: first }),
        api.start({ ...base, torrent: second }),
        api.export_torrent(2),
    ]);
    for (const result of results) {
        expect(result.error).toBeNull();
    }
    expect(results[2]?.data).toEqual(exported_payload);
    const staged_operations = operations.filter((opcode) => opcode !== 30);
    expect(staged_operations).toEqual([0, 120, 120, 31, 120, 120, 31, 121, 121]);
});

test("engine facade closes its session once through async disposal", async () => {
    const operations: number[] = [];
    const api = wrap_engine(
        await create_engine_with((source, decode) => {
            operations.push(new DataView(source.buffer, source.byteOffset).getUint32(4, true));
            return decode(bootstrap());
        })
    );
    {
        await using disposed = api;
        unwrap(await disposed.snapshot(2));
    }
    await api[Symbol.asyncDispose]();
    expect(operations).toEqual([0, 2, 6]);
    expect((await api.snapshot(2)).error?.code).toBe("EngineClosed");
});
