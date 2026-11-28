import { expect, test } from "bun:test";
import { encode_command } from "../src/engine_codec.ts";
import { encode_file_paths } from "../src/file_paths_codec.ts";
import { webseed_inner_bytes_max } from "../src/webseeds_codec.ts";

function inner(opcode = 1): Uint8Array {
    const bytes = new Uint8Array(40);
    bytes.set(new TextEncoder().encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, opcode, true);
    view.setUint32(36, 17, true);
    return bytes;
}

test("file mapping wraps owned paths and keeps an unchanged legacy default", () => {
    const source = inner();
    expect(encode_file_paths(source)).toBe(source);
    expect(encode_file_paths(source, [])).toBe(source);
    const entries = [{ file_index: 2, path: "目录/renamed.bin" }];
    const bytes = encode_file_paths(source, entries);
    entries[0] = { file_index: 0, path: "wrong" };
    source.fill(0);
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(42);
    expect(view.getUint32(12, true)).toBe(1);
    expect(view.getUint32(36, true)).toBe(17);
    expect(view.getUint32(40, true)).toBe(2);
    const length = view.getUint32(44, true);
    expect(new TextDecoder().decode(bytes.subarray(48, 48 + length))).toBe("目录/renamed.bin");
    expect(new TextDecoder().decode(bytes.subarray(48 + length, 52 + length))).toBe("ZTE1");
});

test("file mapping rejects hostile paths indices nesting and collisions before submission", () => {
    for (const path of ["", "/a", "a/../b", "a//b", "a/", "a\\b", "a. ", "\0", "\uD800"]) {
        expect(() => encode_file_paths(inner(), [{ file_index: 0, path }])).toThrow("InvalidPath");
    }
    for (const file_index of [-1, 65_536, 0.5, Number.NaN]) {
        expect(() => encode_file_paths(inner(), [{ file_index, path: "a" }])).toThrow(
            "InvalidFileIndex"
        );
    }
    expect(() =>
        encode_file_paths(inner(), [
            { file_index: 0, path: "a" },
            { file_index: 0, path: "b" },
        ])
    ).toThrow("InvalidFileIndex");
    for (const path of ["a", "a/child"]) {
        expect(() =>
            encode_file_paths(inner(), [
                { file_index: 0, path: "a" },
                { file_index: 1, path },
            ])
        ).toThrow("ConflictingPaths");
    }
    for (const opcode of [0, 2, 6, 38, 41, 42]) {
        expect(() => encode_file_paths(inner(opcode), [{ file_index: 0, path: "a" }])).toThrow(
            "InvalidEngineRequest"
        );
    }
});

test("file mapping preserves the host NFC and case collision policy", () => {
    if (process.platform !== "darwin" && process.platform !== "win32") {
        return;
    }
    for (const [first, second] of [
        ["é", "e\u0301"],
        ["A", "a/child"],
    ]) {
        expect(() =>
            encode_file_paths(inner(), [
                { file_index: 0, path: first ?? "" },
                { file_index: 1, path: second ?? "" },
            ])
        ).toThrow("ConflictingPaths");
    }
});

function long_path(index: number): string {
    return [
        String(index).padStart(2, "0") + "x".repeat(253),
        ...Array.from({ length: 14 }, () => "x".repeat(255)),
        "y".repeat(254),
        "z",
    ].join("/");
}

test("file mapping reaches the exact mapped inner bound with full entries and import fields", () => {
    const short_name = (index: number) =>
        String.fromCharCode(
            97 + Math.floor(index / 676),
            97 + (Math.floor(index / 26) % 26),
            97 + (index % 26)
        );
    const entries = Array.from({ length: 1024 }, (_value, file_index) => ({
        file_index,
        path:
            file_index < 16
                ? long_path(file_index).slice(0, file_index === 15 ? 1072 : 4096)
                : short_name(file_index - 16),
    }));
    const source = encode_command(1, 17, 0, {
        dht_bootstrap: "b".repeat(128),
        magnet: "m".repeat(65_536),
        output_path: "p".repeat(4096),
        seed_after_download: { listen_address: "l".repeat(128) },
        tls_root_der: new Uint8Array(262_144),
        torrent: new Uint8Array(1_083_545),
    });
    expect(encode_file_paths(source, entries).byteLength).toBe(webseed_inner_bytes_max);
    entries[15] = { file_index: 15, path: long_path(15).slice(0, 1073) };
    expect(() => encode_file_paths(source, entries)).toThrow("PathTooLong");
});
