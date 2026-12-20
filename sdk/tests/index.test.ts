import { CString, dlopen, toArrayBuffer } from "bun:ffi";
import { expect, test } from "bun:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createRequire } from "node:module";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { create_bun_inspector } from "../src/bun/index.ts";
import { create_wasm_inspector } from "../src/index.ts";
import { create_native_inspector } from "../src/node/index.ts";
import { assert_inspector } from "./inspector_fixture.ts";
import { unwrap } from "./unwrap.ts";

const addon_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const wasm_bytes = await Bun.file(wasm_path).arrayBuffer();
const native = unwrap(create_native_inspector(addon_path));
const bun_entry = unwrap(create_bun_inspector(addon_path));
const wasm = unwrap(await create_wasm_inspector(wasm_bytes));
const encode = new TextEncoder();
const info = "d6:lengthi3e4:name1:a12:piece lengthi3e6:pieces20:01234567890123456789e";
const source = encode.encode(`d8:announce1:x4:info${info}e`);
const wide_length = 2n ** 32n + 1n;
const wide_piece_length = 64n * 1024n * 1024n;
const wide_piece_count = Number((wide_length + wide_piece_length - 1n) / wide_piece_length);
const wide = encode.encode(
    `d8:announce1:x4:infod6:lengthi${wide_length}e4:name1:a` +
        `12:piece lengthi${wide_piece_length}e6:pieces${wide_piece_count * 20}:` +
        `${"0".repeat(wide_piece_count * 20)}ee`
);

const inspectors = [
    ["bun-entry", bun_entry],
    ["native", native],
    ["wasm", wasm],
] as const;
for (const [name, inspector] of inspectors) {
    test(`${name} returns typed metadata with the exact info hash`, () => {
        const result = unwrap(inspector.inspect(source));
        const padded = new Uint8Array(source.length + 14);
        padded.set(source, 7);
        expect(unwrap(inspector.inspect(padded.subarray(7, -7)))).toEqual(result);
        expect(result.name).toBe("a");
        expect(result.announce).toBe("x");
        expect(result.length_bytes).toBe(3n);
        expect(result.piece_length_bytes).toBe(3n);
        expect(result.piece_count).toBe(1);
        expect(result.files).toEqual([{ length_bytes: 3n, offset_bytes: 0n, path: ["a"] }]);
        expect(result.info_hash).toBe(createHash("sha1").update(info).digest("hex"));
    });
    test(`${name} accepts trackerless metadata`, () => {
        const trackerless = encode.encode(`d4:info${info}e`);
        const metadata = unwrap(inspector.inspect(trackerless));
        expect(metadata.announce).toBe("");
        expect(metadata.info_hash).toBe(createHash("sha1").update(info).digest("hex"));
    });
    test(`${name} keeps 64-bit lengths and rejects piece lengths past the maximum`, () => {
        const metadata = unwrap(inspector.inspect(wide));
        expect(metadata.length_bytes).toBe(wide_length);
        expect(metadata.piece_length_bytes).toBe(wide_piece_length);
        expect(metadata.piece_count).toBe(wide_piece_count);
        const beyond_precision = encode.encode(
            "d8:announce1:x4:infod6:lengthi9007199254740993e" +
                "4:name1:a12:piece lengthi9007199254740993e6:pieces20:01234567890123456789ee"
        );
        expect(inspector.inspect(beyond_precision)).toMatchObject({
            data: null,
            error: { code: "InvalidPieceLength" },
        });
    });
    test(`${name} maps multifile paths and cumulative offsets`, () => {
        const multi = encode.encode(
            "d8:announce1:x4:infod5:filesld6:lengthi3e4:pathl3:dir1:aeed6:lengthi2e4:pathl1:beee" +
                "4:name6:bundle12:piece lengthi8e6:pieces20:01234567890123456789ee"
        );
        expect(unwrap(inspector.inspect(multi)).files).toEqual([
            { length_bytes: 3n, offset_bytes: 0n, path: ["dir", "a"] },
            { length_bytes: 2n, offset_bytes: 3n, path: ["b"] },
        ]);
    });
    test(`${name} rejects every truncated prefix and oversized input`, () => {
        for (let length = 0; length < source.length; length++) {
            expect(inspector.inspect(source.subarray(0, length))).toMatchObject({
                data: null,
                error: {},
            });
        }
        expect(inspector.inspect(new Uint8Array(1024 * 1024 + 1))).toMatchObject({
            data: null,
            error: { code: "InputTooLarge" },
        });
    });
    test(`${name} reports fixed file capacity exhaustion`, () => {
        const files = Array.from({ length: 4097 }, (_, index) => {
            const path = index.toString();
            return `d6:lengthi0e4:pathl${path.length}:${path}ee`;
        }).join("");
        const large = encode.encode(
            `d8:announce1:x4:infod5:filesl${files}e4:name1:x12:piece lengthi1e6:pieces0:ee`
        );
        expect(inspector.inspect(large)).toMatchObject({
            data: null,
            error: { code: "BufferTooSmall" },
        });
    });
    test(`${name} rejects invalid v2 metadata`, () => {
        const v2 = new TextDecoder().decode(source).replace("4:name", "12:meta versioni2e4:name");
        expect(inspector.inspect(encode.encode(v2))).toMatchObject({
            data: null,
            error: { code: name === "wasm" ? "UnsupportedFormat" : "InvalidPieceLength" },
        });
    });
    test(`${name} rejects detached views and handles empty input safely`, () => {
        const detached = new Uint8Array(20);
        structuredClone(detached.buffer, { transfer: [detached.buffer] });
        expect(inspector.inspect(detached)).toMatchObject({
            data: null,
            error: { code: "DetachedArrayBuffer" },
        });
        expect(inspector.inspect(new Uint8Array(0))).toMatchObject({
            data: null,
            error: { code: "UnexpectedEof" },
        });
        expect(unwrap(inspector.inspect(source)).name).toBe("a");
    });
    test(`${name} rejects shared memory and preserves earlier results`, () => {
        expect(inspector.inspect(new Uint8Array(new SharedArrayBuffer(20)))).toMatchObject({
            data: null,
            error: {},
        });
        const first = unwrap(inspector.inspect(source));
        const renamed = new TextDecoder().decode(source).replace("name1:a", "name1:b");
        unwrap(inspector.inspect(encode.encode(renamed)));
        expect(first.files[0]?.path).toEqual(["a"]);
    });
}

for (const [name, inspector] of inspectors.slice(0, 2)) {
    for (const hybrid of [false, true]) {
        test(`${name} inspects real ${hybrid ? "hybrid" : "v2"} fixtures before admission`, async () => {
            await assert_inspector(inspector, hybrid);
        });
    }
}

test("native binding independently rejects shared and detached inputs", () => {
    const addon = createRequire(import.meta.url)(addon_path);
    expect(() => addon.inspect(new Uint16Array(4))).toThrow();
    expect(() => addon.inspect(new Uint8Array(new SharedArrayBuffer(20)))).toThrow();
    const detached = new Uint8Array(20);
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => addon.inspect(detached)).toThrow();
    const encoded = addon.inspect(source);
    const saved = Uint8Array.from(encoded);
    addon.inspect(encode.encode(new TextDecoder().decode(source).replace("name1:a", "name1:b")));
    expect(encoded).toEqual(saved);
});

test("WASM requires no imports and forbids memory growth", async () => {
    const module = await WebAssembly.compile(wasm_bytes);
    expect(WebAssembly.Module.imports(module)).toEqual([]);
    const instance = await WebAssembly.instantiate(module, {});
    const { memory } = instance.exports;
    expect(memory).toBeInstanceOf(WebAssembly.Memory);
    if (!(memory instanceof WebAssembly.Memory)) {
        throw new Error("MissingMemory");
    }
    expect(memory.buffer.byteLength).toBe(16 * 1024 * 1024);
    expect(() => memory.grow(1)).toThrow();
});

test("C ABI leases reject both SDK entries and stale releases cannot unlock them", () => {
    const library = dlopen(addon_path, {
        zt_error_len: { args: ["u32"], returns: "u32" },
        zt_error_ptr: { args: ["u32"], returns: "ptr" },
        zt_inspect_begin: { args: ["buffer", "buffer_length"], returns: "u32" },
        zt_inspect_empty: { args: [], returns: "u32" },
        zt_inspect_status: { args: ["u32"], returns: "u32" },
        zt_release: { args: ["u32"], returns: "u32" },
        zt_result_len: { args: ["u32"], returns: "u32" },
        zt_result_ptr: { args: ["u32"], returns: "ptr" },
    });
    const ffi = library.symbols;
    const first = ffi.zt_inspect_begin(source, source);
    expect(first).not.toBe(0);
    try {
        expect(ffi.zt_inspect_status(first)).toBe(0);
        const result_ptr = ffi.zt_result_ptr(first);
        assert.ok(result_ptr !== null);
        const view = new Uint8Array(toArrayBuffer(result_ptr, 0, ffi.zt_result_len(first)));
        expect(new TextDecoder().decode(view.subarray(0, 4))).toBe("ZT01");
        expect(native.inspect(source)).toMatchObject({
            data: null,
            error: { code: "EngineBusy" },
        });
        expect(bun_entry.inspect(source)).toMatchObject({
            data: null,
            error: { code: "EngineBusy" },
        });
    } finally {
        expect(ffi.zt_release(first)).toBe(0);
    }
    const second = ffi.zt_inspect_empty();
    expect(second).not.toBe(0);
    try {
        expect(ffi.zt_release(first)).toBe(2);
        expect(ffi.zt_inspect_status(second)).toBe(1);
        expect(ffi.zt_result_len(second)).toBe(0);
        expect(String(new CString(ffi.zt_error_ptr(second), 0, ffi.zt_error_len(second)))).toBe(
            "UnexpectedEof"
        );
        expect(native.inspect(source)).toMatchObject({
            data: null,
            error: { code: "EngineBusy" },
        });
    } finally {
        ffi.zt_release(second);
        library.close();
    }
    expect(unwrap(bun_entry.inspect(source))).toEqual(unwrap(native.inspect(source)));
});

test("N-API returns owned records before JS decoding and survives decoder failures", () => {
    const reentrant = Uint8Array.from(source);
    const subarray = reentrant.subarray.bind(reentrant);
    let entered = false;
    reentrant.subarray = (start, end) => {
        entered = true;
        expect(unwrap(native.inspect(source)).name).toBe("a");
        return subarray(start, end);
    };
    expect(unwrap(native.inspect(reentrant)).name).toBe("a");
    expect(entered).toBe(true);
    reentrant.subarray = () => {
        throw new Error("DecodeFailure");
    };
    expect(native.inspect(reentrant)).toMatchObject({
        data: null,
        error: { message: "DecodeFailure" },
    });
    expect(unwrap(bun_entry.inspect(source)).name).toBe("a");
});

test("package root and Bun entry inspect through FFI without Node-API marshalling", async () => {
    const { create_inspector } = await import("@zigtorrent/sdk");
    const addon = createRequire(import.meta.url)(addon_path);
    const original = addon.inspect;
    let calls = 0;
    addon.inspect = (input: Uint8Array) => {
        calls += 1;
        return original(input);
    };
    try {
        const automatic = unwrap(await create_inspector({ native_path: addon_path }));
        expect(unwrap(automatic.inspect(source))).toEqual(unwrap(bun_entry.inspect(source)));
        const packaged = unwrap(await create_inspector());
        expect(unwrap(packaged.inspect(source)).name).toBe("a");
        expect(calls).toBe(0);
    } finally {
        addon.inspect = original;
    }
});

test("ZT01 bytes match across the C ABI, Node-API and WASM", async () => {
    const library = dlopen(addon_path, {
        zt_inspect_begin: { args: ["buffer", "buffer_length"], returns: "u32" },
        zt_release: { args: ["u32"], returns: "u32" },
        zt_result_len: { args: ["u32"], returns: "u32" },
        zt_result_ptr: { args: ["u32"], returns: "ptr" },
    });
    const ffi = library.symbols;
    const addon = createRequire(import.meta.url)(addon_path);
    const { instance } = await WebAssembly.instantiate(wasm_bytes, {});
    const exports = instance.exports as WebAssembly.Exports & {
        memory: WebAssembly.Memory;
        zt_input_ptr(): number;
        zt_inspect(length: number): number;
        zt_result_ptr(): number;
        zt_result_len(): number;
    };
    const memory = new Uint8Array(exports.memory.buffer);
    const variants = [
        source,
        wide,
        encode.encode(
            "d8:announce1:x4:infod5:filesld6:lengthi3e4:pathl1:aee" +
                "d6:lengthi2e4:pathl1:beee4:name1:x12:piece lengthi8e" +
                "6:pieces20:01234567890123456789ee"
        ),
    ];
    try {
        for (const input of variants) {
            const lease = ffi.zt_inspect_begin(input, input);
            expect(lease).not.toBe(0);
            let ffi_bytes: Uint8Array<ArrayBuffer>;
            try {
                const result_ptr = ffi.zt_result_ptr(lease);
                assert.ok(result_ptr !== null);
                ffi_bytes = Uint8Array.from(
                    new Uint8Array(toArrayBuffer(result_ptr, 0, ffi.zt_result_len(lease)))
                );
            } finally {
                ffi.zt_release(lease);
            }
            expect(addon.inspect(input)).toEqual(ffi_bytes);
            memory.set(input, exports.zt_input_ptr());
            expect(exports.zt_inspect(input.byteLength)).toBe(0);
            expect(
                memory.slice(
                    exports.zt_result_ptr(),
                    exports.zt_result_ptr() + exports.zt_result_len()
                )
            ).toEqual(ffi_bytes);
            expect(unwrap(bun_entry.inspect(input))).toEqual(unwrap(wasm.inspect(input)));
        }
    } finally {
        library.close();
    }
});

test("explicit package entries and root WASM override share the Inspector interface", async () => {
    const { create_bun_inspector } = await import("@zigtorrent/sdk/bun");
    const { create_native_inspector } = await import("@zigtorrent/sdk/node");
    const { create_wasm_inspector } = await import("@zigtorrent/sdk/wasm");
    const { create_inspector } = await import("@zigtorrent/sdk");
    const expected = bun_entry.inspect(source);
    expect(unwrap(create_bun_inspector()).inspect(source)).toEqual(expected);
    expect(unwrap(create_native_inspector(addon_path)).inspect(source)).toEqual(expected);
    expect(unwrap(await create_wasm_inspector(wasm_bytes)).inspect(source)).toEqual(expected);
    expect(unwrap(await create_inspector({ wasm: wasm_bytes })).inspect(source)).toEqual(expected);
});

test("Bun package exports resolve directly to TypeScript sources", () => {
    for (const [entry, source_path] of [
        ["@zigtorrent/sdk", "../src/index.ts"],
        ["@zigtorrent/sdk/bun", "../src/bun/index.ts"],
        ["@zigtorrent/sdk/node", "../src/node/index.ts"],
        ["@zigtorrent/sdk/wasm", "../src/wasm/index.ts"],
    ] as const) {
        expect(Bun.resolveSync(entry, import.meta.dir)).toBe(
            fileURLToPath(new URL(source_path, import.meta.url))
        );
    }
});

test("factories return failures when native artifacts or WASM are invalid", async () => {
    for (const result of [
        create_native_inspector("/missing/zigtorrent.node"),
        create_bun_inspector("/missing/zigtorrent.node"),
        await create_wasm_inspector(new Uint8Array([0])),
    ]) {
        expect(result.data).toBeNull();
        expect(result.error?.code).toBe("NativeFailure");
        expect(result.error?.cause).toBeDefined();
    }
});

test("root codec helpers return results and root factories capture loading failures", async () => {
    const { validate_source, decode_metadata, create_inspector, create_engine } = await import(
        "../src/index.ts"
    );
    expect(validate_source(source)).toEqual({ data: undefined, error: null });
    expect(validate_source(new Uint8Array(new SharedArrayBuffer(20)))).toMatchObject({
        data: null,
        error: { code: "ExpectedUnsharedUint8Array" },
    });
    expect(decode_metadata(source, new Uint8Array())).toMatchObject({
        data: null,
        error: { code: "InvalidAbiHeader" },
    });
    expect(await create_inspector({ native_path: "/missing/zigtorrent.node" })).toMatchObject({
        data: null,
        error: { code: "NativeFailure" },
    });
    expect(
        await create_engine({ native_path: "/missing/zigtorrent.node", network_autostart: false })
    ).toMatchObject({
        data: null,
        error: { code: "NativeFailure" },
    });
});
