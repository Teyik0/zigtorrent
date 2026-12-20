import { expect, mock, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const calls: { busy: boolean; refused: number; granted: number } = {
    busy: false,
    granted: 0,
    refused: 0,
};
const ffi = await import("bun:ffi");
const native_dlopen = ffi.dlopen;

mock.module("bun:ffi", () => ({
    ...ffi,
    dlopen(path: string, symbols: Parameters<typeof ffi.dlopen>[1]) {
        const library = native_dlopen(path, symbols);
        const try_begin = library.symbols.zt_engine_try_begin as unknown as (
            source: Uint8Array,
            length: Uint8Array
        ) => number;
        return {
            close: () => library.close(),
            symbols: {
                ...library.symbols,
                zt_engine_try_begin: (source: Uint8Array, length: Uint8Array) => {
                    if (calls.busy) {
                        calls.refused += 1;
                        return 0;
                    }
                    calls.granted += 1;
                    return try_begin(source, length);
                },
            },
        };
    },
}));

test("an inline query falls back to the native worker while engine calls are busy", async () => {
    const isolated = "../src/bun/actor.ts?inline-busy";
    const actor: typeof import("../src/bun/actor.ts") = await import(isolated);
    const engine = unwrap(await actor.create_bun_engine(native_path, { network_autostart: false }));
    try {
        calls.busy = true;
        const busy_stats = unwrap(await engine.session_stats());
        expect(calls.refused).toBe(1);
        expect(calls.granted).toBe(0);
        calls.busy = false;
        const inline_stats = unwrap(await engine.session_stats());
        expect(calls.granted).toBe(1);
        expect(Object.keys(busy_stats)).toEqual(Object.keys(inline_stats));
    } finally {
        calls.busy = false;
    }
    unwrap(await engine.close());
});
