import { expect, mock, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { native_error } from "../src/result.ts";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const close_request_id = 0xff_ff_ff_ff;
const releases: { busy: number; failing: boolean; refused: number } = {
    busy: 0,
    failing: false,
    refused: 0,
};
const ffi = await import("bun:ffi");
const native_dlopen = ffi.dlopen;

function status_of(code: string): number {
    for (let status = 1; status < 4096; status += 1) {
        if (native_error(status, "").code === code) {
            return status;
        }
    }
    throw new Error("UnknownNativeStatus");
}

const busy_status = status_of("EngineBusy");
const close_status = status_of("NatPmpGatewayRefused");

mock.module("bun:ffi", () => ({
    ...ffi,
    dlopen(path: string, symbols: Parameters<typeof ffi.dlopen>[1]) {
        const library = native_dlopen(path, symbols);
        type Request = (token: number, id: number) => number;
        const status = library.symbols.zt_async_status as unknown as Request;
        const release = library.symbols.zt_async_release as unknown as Request;
        return {
            close: () => library.close(),
            symbols: {
                ...library.symbols,
                zt_async_release: (token: number, id: number) => {
                    if (id === close_request_id && releases.busy > 0) {
                        releases.busy -= 1;
                        releases.refused += 1;
                        return busy_status;
                    }
                    return release(token, id);
                },
                zt_async_status: (token: number, id: number) =>
                    releases.failing && id === close_request_id ? close_status : status(token, id),
            },
        };
    },
}));

test("a failed close reports its error only once a new engine can open", async () => {
    const isolated = "../src/bun/actor.ts?failed-close";
    const actor: typeof import("../src/bun/actor.ts") = await import(isolated);
    const engine = unwrap(await actor.create_bun_engine(native_path, { network_autostart: false }));
    releases.failing = true;
    releases.busy = 3;
    const closed = await engine.close();
    expect(closed.error?.code).toBe("NatPmpGatewayRefused");
    expect(releases.refused).toBe(3);
    releases.failing = false;
    const reopened = unwrap(
        await actor.create_bun_engine(native_path, { network_autostart: false })
    );
    unwrap(await reopened.close());
});
