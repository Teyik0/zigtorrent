import { expect, jest, mock, spyOn, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const completions: { held: boolean } = { held: false };
const slow_report = /^zigtorrent: native operation \d+ still running after 10000 ms$/u;
const finished_report = /^zigtorrent: native operation \d+ finished after \d+ ms$/u;
const ffi = await import("bun:ffi");
const native_dlopen = ffi.dlopen;

mock.module("bun:ffi", () => ({
    ...ffi,
    dlopen(path: string, symbols: Parameters<typeof ffi.dlopen>[1]) {
        const library = native_dlopen(path, symbols);
        const poll = library.symbols.zt_async_poll as unknown as (token: number) => number;
        return {
            close: () => library.close(),
            symbols: {
                ...library.symbols,
                zt_async_poll: (token: number) => (completions.held ? 0 : poll(token)),
            },
        };
    },
}));

test("a native command still running after the slow limit is reported once, then its end", async () => {
    const isolated = "../src/bun/actor.ts?slow-command";
    const actor: typeof import("../src/bun/actor.ts") = await import(isolated);
    const engine = unwrap(await actor.create_bun_engine(native_path, { network_autostart: false }));
    const reports: string[] = [];
    const errors = spyOn(console, "error").mockImplementation((line: unknown) => {
        reports.push(String(line));
    });
    jest.useFakeTimers();
    try {
        completions.held = true;
        const limits = engine.rate_limits();
        jest.advanceTimersByTime(actor.slow_command_ms - 1);
        expect(reports).toEqual([]);
        jest.advanceTimersByTime(2);
        expect(reports).toHaveLength(1);
        expect(reports[0]).toMatch(slow_report);
        jest.advanceTimersByTime(actor.slow_command_ms * 2);
        expect(reports).toHaveLength(1);
        completions.held = false;
        jest.advanceTimersByTime(2000);
        unwrap(await limits);
        expect(reports).toHaveLength(2);
        expect(reports[1]).toMatch(finished_report);
    } finally {
        completions.held = false;
        jest.useRealTimers();
        errors.mockRestore();
    }
    unwrap(await engine.close());
    expect(reports).toHaveLength(2);
});
