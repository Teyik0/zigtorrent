import { expect, mock, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const libraries = { closed: 0, opened: 0 };
const ffi = await import("bun:ffi");
const native_dlopen = ffi.dlopen;

mock.module("bun:ffi", () => ({
    ...ffi,
    dlopen(path: string, symbols: Parameters<typeof ffi.dlopen>[1]) {
        const library = native_dlopen(path, symbols);
        libraries.opened += 1;
        return {
            close() {
                libraries.closed += 1;
                library.close();
            },
            symbols: library.symbols,
        };
    },
}));

test("closing a Bun engine keeps the native library loaded while its worker threads exit", async () => {
    const isolated = "../src/bun/actor.ts?library-lifetime";
    const { create_bun_engine }: typeof import("../src/bun/actor.ts") = await import(isolated);
    for (let cycle = 0; cycle < 2; cycle += 1) {
        const engine = unwrap(await create_bun_engine(native_path, { network_autostart: false }));
        unwrap(await engine.close());
    }
    expect(libraries.opened).toBe(1);
    expect(libraries.closed).toBe(0);
});
