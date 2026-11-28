import { expect, test } from "bun:test";
import type { StartV2Options } from "../src/types.ts";
import { encode_v2_auto_seed_command } from "../src/v2_auto_seed_codec.ts";
import { encode_v2_command, file_selection } from "../src/v2_codec.ts";

test("v2 command owns input and encodes its bounded fields", () => {
    const source = new Uint8Array([42]);
    const bytes = encode_v2_command(8, {
        output_path: "x",
        peer_address: "127.0.0.1:1",
        resume_existing: true,
        torrent: source,
    });
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(15);
    expect(view.getUint32(36, true)).toBe(8);
    expect(view.getUint32(24, true)).toBe(1);
    source.fill(0);
    expect(bytes[48]).toBe(42);
});

test("v2 command rejects hostile sources after option getters run", () => {
    for (const source of [
        new Uint8Array(),
        new Uint8Array(1_048_577),
        new Uint8Array(new SharedArrayBuffer(1)),
    ]) {
        expect(() =>
            encode_v2_command(8, {
                output_path: "x",
                peer_address: "127.0.0.1:1",
                torrent: source,
            })
        ).toThrow();
    }
    const source = new Uint8Array([42]);
    expect(() =>
        encode_v2_command(8, {
            get output_path(): string {
                structuredClone(source.buffer, { transfer: [source.buffer] });
                return "x";
            },
            peer_address: "127.0.0.1:1",
            torrent: source,
        })
    ).toThrow();
});

test("v2 command rejects invalid resume flags", () => {
    for (const resume_existing of [null, 0, "true", {}]) {
        const options = {
            output_path: "x",
            peer_address: "127.0.0.1:1",
            resume_existing,
            torrent: new Uint8Array([42]),
        };
        expect(() => encode_v2_command(8, options as unknown as StartV2Options)).toThrow(
            "InvalidResumeFlag"
        );
    }
});

test("v2 dynamic selection preserves all legacy flag combinations", () => {
    for (let flags = 0; flags < 16; flags += 1) {
        const bytes = encode_v2_command(8, {
            dynamic_selection: flags >= 8,
            output_path: "x",
            peer_address: "127.0.0.1:1",
            resume_existing: flags % 2 === 1,
            selected_files: Math.floor(flags / 2) % 2 === 0 ? undefined : [63],
            torrent: new Uint8Array([42]),
            transport: Math.floor(flags / 4) % 2 === 0 ? "tcp" : "utp",
        });
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(24, true)).toBe(flags);
        expect(view.getBigUint64(16, true)).toBe(Math.floor(flags / 2) % 2 === 0 ? 0n : 2n ** 63n);
    }
});

test("v2 dynamic selection validates flags and preserves automatic incoming service", () => {
    const base = {
        output_path: "x",
        peer_address: "127.0.0.1:1",
        torrent: new Uint8Array([42]),
    };
    for (const dynamic_selection of [null, 0, "true", {}]) {
        expect(() =>
            encode_v2_command(8, { ...base, dynamic_selection } as unknown as StartV2Options)
        ).toThrow("InvalidFilePriority");
    }
    for (const transport of ["tcp", "utp"] as const) {
        const bytes = encode_v2_command(8, {
            ...base,
            dynamic_selection: true,
            resume_existing: true,
            seed_after_download: {},
            selected_files: [63],
            transport,
        });
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(17);
        expect(view.getUint32(24, true)).toBe(transport === "utp" ? 15 : 11);
        expect(view.getBigUint64(16, true)).toBe(2n ** 63n);
    }
});

test("v2 dynamic getter is captured once and detached input stays rejected", () => {
    const torrent = new Uint8Array([42]);
    let reads = 0;
    expect(() =>
        encode_v2_command(8, {
            get dynamic_selection(): boolean {
                reads += 1;
                structuredClone(torrent.buffer, { transfer: [torrent.buffer] });
                return true;
            },
            output_path: "x",
            peer_address: "127.0.0.1:1",
            torrent,
        })
    ).toThrow();
    expect(reads).toBe(1);
});

test("v2 selection preserves explicit empty masks and bit63 without changing the header", () => {
    const base = {
        output_path: "x",
        peer_address: "127.0.0.1:1",
        torrent: new Uint8Array([42]),
    };
    for (const [selected_files, mask] of [
        [[], 0n],
        [[0, 63, 63], 9223372036854775809n],
    ] as const) {
        const bytes = encode_v2_command(8, { ...base, resume_existing: true, selected_files });
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(24, true)).toBe(3);
        expect(view.getBigUint64(16, true)).toBe(mask);
        expect(bytes[48]).toBe(42);
    }
    const plain = new DataView(encode_v2_command(8, base).buffer);
    expect(plain.getUint32(24, true)).toBe(0);
    expect(plain.getBigUint64(16, true)).toBe(0n);
});

test("v2 selection rejects hostile lists and revalidates sources after index getters", () => {
    const base = {
        output_path: "x",
        peer_address: "127.0.0.1:1",
        torrent: new Uint8Array([42]),
    };
    for (const selected_files of [
        null,
        {},
        new Uint8Array([0]),
        [-1],
        [4096],
        [0.5],
        [Number.NaN],
        [Number.POSITIVE_INFINITY],
        ["0"],
        [0n],
        new Array<number>(4097).fill(0),
    ]) {
        expect(() =>
            encode_v2_command(8, { ...base, selected_files } as unknown as StartV2Options)
        ).toThrow("InvalidFileIndex");
    }
    const selected_files = [0];
    Object.defineProperty(selected_files, 0, {
        get() {
            structuredClone(base.torrent.buffer, { transfer: [base.torrent.buffer] });
            return 0;
        },
    });
    expect(() => encode_v2_command(8, { ...base, selected_files })).toThrow();
});

test("v2 selection past 64 files appends little-endian words after the address", () => {
    const base = {
        output_path: "x",
        peer_address: "127.0.0.1:1",
        torrent: new Uint8Array([42]),
    };
    const selected_files = [0, 70, 4095, 70];
    const bytes = encode_v2_command(8, { ...base, selected_files });
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(24, true)).toBe(2 + 64);
    expect(view.getBigUint64(16, true)).toBe(0n);
    expect(view.getUint32(44, true)).toBe(64);
    const words_start = 48 + 1 + 1 + 11;
    expect(bytes.byteLength).toBe(words_start + 64 * 8);
    expect(view.getBigUint64(words_start, true)).toBe(1n);
    expect(view.getBigUint64(words_start + 8, true)).toBe(2n ** 6n);
    expect(view.getBigUint64(words_start + 63 * 8, true)).toBe(2n ** 63n);
    const narrow = file_selection([64]);
    expect(narrow?.mask).toBe(0n);
    expect(narrow?.words).toEqual(new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]));
    const many = Array.from({ length: 4096 }, (_, index) => 4095 - index);
    const full = file_selection(many);
    expect(full?.words.every((byte) => byte === 255)).toBe(true);
    expect(file_selection([63])).toEqual({ mask: 2n ** 63n, words: new Uint8Array(0) });
});

test("v2 auto-seed selection past 64 files appends words after the trust roots", () => {
    const bytes = encode_v2_auto_seed_command(
        8,
        {
            output_path: "x",
            peer_address: "127.0.0.1:1",
            selected_files: [130],
            tls_root_der: new Uint8Array([1, 2]),
            torrent: new Uint8Array([42]),
        },
        { listen_address: "127.0.0.1:0" }
    );
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(17);
    const flags = view.getUint32(24, true);
    expect(Math.floor(flags / 2) % 2).toBe(1);
    expect(Math.floor(flags / 64) % 2).toBe(1);
    expect(view.getUint32(44, true)).toBe(3);
    expect(view.getUint32(68, true)).toBe(0);
    const words_start = bytes.byteLength - 24;
    expect(bytes.slice(words_start - 2, words_start)).toEqual(new Uint8Array([1, 2]));
    expect(view.getBigUint64(words_start, true)).toBe(0n);
    expect(view.getBigUint64(words_start + 16, true)).toBe(4n);
});
