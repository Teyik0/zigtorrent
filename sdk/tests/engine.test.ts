import { CString, dlopen, toArrayBuffer } from "bun:ffi";
import { expect, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { create_bun_engine } from "../src/bun/index.ts";
import { decode_snapshot, encode_command } from "../src/engine_codec.ts";
import { create_engine } from "../src/index.ts";
import { create_native_engine } from "../src/node/index.ts";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

for (const [name, create] of [
    ["bun-entry", async () => await create_bun_engine(native_path, { network_autostart: false })],
    ["node-api", async () => await create_native_engine(native_path)],
] as const) {
    test(`${name} engine rejects multiple owners and closes idempotently`, async () => {
        const engine = unwrap(await create());
        try {
            expect(await create()).toMatchObject({
                data: null,
                error: { code: "EngineAlreadyOpen" },
            });
            expect(await engine.snapshot(1)).toMatchObject({ data: null, error: {} });
            expect(await engine.metadata(1)).toMatchObject({
                data: null,
                error: { code: "InvalidTransferHandle" },
            });
            expect(
                await engine.prioritize(1, {
                    file_index: 0,
                    length_bytes: 1n,
                    offset_bytes: 0n,
                })
            ).toMatchObject({ data: null, error: { code: "InvalidTransferHandle" } });
            expect(
                await engine.read(1, {
                    file_index: 0,
                    length_bytes: 1,
                    offset_bytes: 0n,
                })
            ).toMatchObject({ data: null, error: { code: "InvalidTransferHandle" } });
            expect(
                await engine.start({ magnet: "invalid", output_path: "output.bin" })
            ).toMatchObject({
                data: null,
                error: {},
            });
            expect(
                await engine.start({ magnet: "magnet:?xt=x", output_path: "", timeout_ms: 0 })
            ).toMatchObject({ data: null, error: {} });
        } finally {
            unwrap(await engine.close());
        }
        unwrap(await engine.close());
        expect(await engine.snapshot(1)).toMatchObject({
            data: null,
            error: { code: "EngineClosed" },
        });
        const replacement = unwrap(await create());
        unwrap(await replacement.close());
    });
}

test("package engine selects Bun FFI and rejects parallel Node-API ownership", async () => {
    const library = dlopen(native_path, {
        zt_async_abort: { args: ["u32"], returns: "u32" },
        zt_async_open: { args: [], returns: "u32" },
        zt_async_token: { args: [], returns: "u32" },
    });
    const engine = unwrap(await create_engine({ native_path, network_autostart: false }));
    try {
        const status = library.symbols.zt_async_open();
        if (status === 0) {
            library.symbols.zt_async_abort(library.symbols.zt_async_token());
        }
        expect(status).not.toBe(0);
        expect(await create_native_engine(native_path)).toMatchObject({
            data: null,
            error: { code: "EngineAlreadyOpen" },
        });
    } finally {
        unwrap(await engine.close());
        library.close();
    }
});

for (const [name, create] of [
    ["bun-entry", () => create_bun_engine(native_path, { network_autostart: false })],
    ["node-api", () => create_native_engine(native_path)],
] as const) {
    test(`${name} queues submissions beyond native slots and reserves capacity for close`, async () => {
        const engine = unwrap(await create());
        const pending = Array.from({ length: 7 }, () => engine.snapshot(1));
        const saturated = engine.snapshot(1);
        const closing = engine.close();
        const closing_again = engine.close();
        expect(await saturated).toMatchObject({ data: null, error: { code: "EngineClosed" } });
        expect(await engine.snapshot(1)).toMatchObject({
            data: null,
            error: { code: "EngineClosed" },
        });
        const results = await Promise.all(pending);
        for (const result of results) {
            expect(result).toMatchObject({
                data: null,
                error: { code: "InvalidTransferHandle" },
            });
        }
        expect(await closing).toEqual({ data: undefined, error: null });
        expect(await closing_again).toEqual({ data: undefined, error: null });
        const replacement = unwrap(await create());
        unwrap(await replacement.close());
    });
}

for (const [name, create] of [
    ["bun-entry", () => create_bun_engine(native_path, { network_autostart: false })],
    ["node-api", () => create_native_engine(native_path)],
] as const) {
    test(`${name} completes far more concurrent commands than the former seven slot limit`, async () => {
        const engine = unwrap(await create());
        try {
            const results = await Promise.all(Array.from({ length: 64 }, () => engine.snapshot(1)));
            for (const result of results) {
                expect(result).toMatchObject({
                    data: null,
                    error: { code: "InvalidTransferHandle" },
                });
            }
        } finally {
            unwrap(await engine.close());
        }
    });
}

test("failed N-API initialization preserves an engine owned through the C ABI", async () => {
    const library = dlopen(native_path, {
        zt_engine_begin: { args: ["buffer", "buffer_length"], returns: "u32" },
        zt_engine_error_len: { args: ["u32"], returns: "u32" },
        zt_engine_error_ptr: { args: ["u32"], returns: "ptr" },
        zt_engine_release: { args: ["u32"], returns: "u32" },
        zt_engine_result_len: { args: ["u32"], returns: "u32" },
        zt_engine_result_ptr: { args: ["u32"], returns: "ptr" },
        zt_engine_status: { args: ["u32"], returns: "u32" },
    });
    const native = library.symbols;
    function execute(source: Uint8Array): Uint8Array {
        const lease = native.zt_engine_begin(source, source);
        expect(lease).not.toBe(0);
        try {
            if (native.zt_engine_status(lease) !== 0) {
                throw new Error(
                    String(
                        new CString(
                            native.zt_engine_error_ptr(lease),
                            0,
                            native.zt_engine_error_len(lease)
                        )
                    )
                );
            }
            const pointer = native.zt_engine_result_ptr(lease);
            if (pointer === null) {
                throw new Error("MissingNativeResult");
            }
            return Uint8Array.from(
                new Uint8Array(toArrayBuffer(pointer, 0, native.zt_engine_result_len(lease)))
            );
        } finally {
            native.zt_engine_release(lease);
        }
    }
    const { session_id } = decode_snapshot(execute(encode_command(0)));
    try {
        expect(await create_native_engine(native_path)).toMatchObject({
            data: null,
            error: { code: "EngineAlreadyOpen" },
        });
        expect(() => execute(encode_command(2, session_id, 1))).toThrow("InvalidTransferHandle");
    } finally {
        execute(encode_command(6, session_id));
        library.close();
    }
});

for (const [name, create] of [
    ["bun-entry", async () => await create_bun_engine(native_path, { network_autostart: false })],
    ["node-api", async () => await create_native_engine(native_path)],
] as const) {
    test(`${name} engine pops alerts and reports status peers queue and counters`, async () => {
        const engine = unwrap(await create());
        try {
            const settings = unwrap(
                await engine.apply_settings({ active_downloads: 2, alert_mask: 33_550_207 })
            );
            expect(settings.active_downloads).toBe(2);
            expect(settings.share_ratio_limit).toBe(200);
            expect(
                await engine.start({ magnet: "invalid", output_path: "unused.bin" })
            ).toMatchObject({
                error: {},
            });
            const handle = unwrap(
                await engine.start({
                    magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe=127.0.0.1:1",
                    output_path: resolve(process.env.TMPDIR ?? "/tmp", `zt-alerts-${name}.bin`),
                    timeout_ms: 600_000,
                })
            );
            const status = unwrap(await engine.torrent_status(handle));
            expect(status).toMatchObject({ handle, has_metadata: false, queue_position: 0 });
            expect(unwrap(await engine.peer_info(handle))).toEqual([]);
            expect(unwrap(await engine.set_auto_managed(handle, true))).toMatchObject({
                auto_managed: true,
                handle,
                queue_position: 0,
            });
            expect(unwrap(await engine.queue_position_bottom(handle)).queue_position).toBe(0);
            const stats = unwrap(await engine.session_stats());
            expect(stats["ses.num_downloading_torrents"] + stats["ses.num_error_torrents"]).toBe(
                1n
            );
            const batch = unwrap(await engine.pop_alerts());
            const added = batch.alerts.filter((alert) => alert.type === "add_torrent");
            expect(added.map((alert) => alert.handle)).toEqual([0, handle]);
            expect(added[0]?.error).not.toBeNull();
            unwrap(await engine.remove(handle));
            const removed: string[] = [];
            for await (const alert of engine.alerts({ interval_ms: 1 })) {
                removed.push(alert.type);
                if (alert.type === "torrent_removed") {
                    break;
                }
            }
            expect(removed).toContain("torrent_removed");
            expect(await engine.torrent_status(handle)).toMatchObject({
                error: { code: "InvalidTransferHandle" },
            });
        } finally {
            unwrap(await engine.close());
        }
    });
}
