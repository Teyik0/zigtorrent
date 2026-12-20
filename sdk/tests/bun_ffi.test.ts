import { CString, dlopen, toArrayBuffer } from "bun:ffi";
import { expect, test } from "bun:test";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { open_bun_command } from "../src/bun/actor.ts";
import { create_bun_engine, create_bun_inspector } from "../src/bun/index.ts";
import { decode_snapshot, encode_command } from "../src/engine_codec.ts";
import { create_engine } from "../src/index.ts";
import { create_native_engine } from "../src/node/index.ts";
import { unwrap } from "./unwrap.ts";

const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        process.env.ZIGTORRENT_ADDON ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const source = new TextEncoder().encode(
    "d4:infod6:lengthi3e4:name1:a12:piece lengthi3e6:pieces20:01234567890123456789ee"
);

test("Bun FFI holds the metadata lease through decoding and releases it on decoder failure", () => {
    const inspector = unwrap(create_bun_inspector(native_path));
    const reentrant = Uint8Array.from(source);
    const subarray = reentrant.subarray.bind(reentrant);
    let entered = false;
    reentrant.subarray = (start, end) => {
        entered = true;
        expect(inspector.inspect(source)).toMatchObject({
            data: null,
            error: { code: "EngineBusy" },
        });
        return subarray(start, end);
    };
    const first = unwrap(inspector.inspect(reentrant));
    expect(entered).toBe(true);
    expect(first.name).toBe("a");
    expect(Object.isFrozen(first)).toBe(true);
    expect(Object.isFrozen(first.files)).toBe(true);
    expect(Object.isFrozen(first.files[0]?.path)).toBe(true);
    reentrant.subarray = () => {
        throw new Error("DecodeFailure");
    };
    expect(inspector.inspect(reentrant)).toMatchObject({
        data: null,
        error: { message: "DecodeFailure" },
    });
    const renamed = new TextEncoder().encode(
        new TextDecoder().decode(source).replace("name1:a", "name1:b")
    );
    expect(unwrap(inspector.inspect(renamed)).name).toBe("b");
    expect(first.name).toBe("a");
});

test("Bun dispatch owns the direct FFI actor and pending work leaves the event loop available", async () => {
    const library = dlopen(native_path, {
        zt_async_abort: { args: ["u32"], returns: "u32" },
        zt_async_open: { args: [], returns: "u32" },
        zt_async_token: { args: [], returns: "u32" },
    });
    let ticks = 0;
    const timer = setInterval(() => {
        ticks += 1;
    }, 1);
    try {
        const engine = unwrap(await create_engine({ native_path, network_autostart: false }));
        try {
            const status = library.symbols.zt_async_open();
            if (status === 0) {
                library.symbols.zt_async_abort(library.symbols.zt_async_token());
            }
            expect(status).not.toBe(0);
            const queued = Array.from({ length: 7 }, () => engine.snapshot(1));
            expect(await engine.snapshot(1)).toMatchObject({
                data: null,
                error: { code: "InvalidTransferHandle" },
            });
            await Promise.all(queued);
            expect(ticks).toBeGreaterThan(0);
        } finally {
            unwrap(await engine.close());
        }
        const replacement = unwrap(
            await create_bun_engine(native_path, { network_autostart: false })
        );
        unwrap(await replacement.close());
    } finally {
        clearInterval(timer);
        library.close();
    }
});

test("Bun and Node actors reject foreign ownership without closing the owning engine", async () => {
    const bun = unwrap(await create_bun_engine(native_path, { network_autostart: false }));
    try {
        expect(await create_native_engine(native_path)).toMatchObject({
            data: null,
            error: { code: "EngineAlreadyOpen" },
        });
        expect(await bun.snapshot(1)).toMatchObject({
            data: null,
            error: { code: "InvalidTransferHandle" },
        });
    } finally {
        unwrap(await bun.close());
    }
    const node = unwrap(await create_native_engine(native_path));
    try {
        expect(await create_bun_engine(native_path, { network_autostart: false })).toMatchObject({
            data: null,
            error: { code: "EngineAlreadyOpen" },
        });
        expect(await node.snapshot(1)).toMatchObject({
            data: null,
            error: { code: "InvalidTransferHandle" },
        });
    } finally {
        unwrap(await node.close());
    }
});

test("failed Bun initialization leaves a foreign direct C ABI session open", async () => {
    const library = dlopen(native_path, {
        zt_engine_begin: { args: ["buffer", "buffer_length"], returns: "u32" },
        zt_engine_error_len: { args: ["u32"], returns: "u32" },
        zt_engine_error_ptr: { args: ["u32"], returns: "ptr" },
        zt_engine_release: { args: ["u32"], returns: "u32" },
        zt_engine_result_len: { args: ["u32"], returns: "u32" },
        zt_engine_result_ptr: { args: ["u32"], returns: "ptr" },
        zt_engine_status: { args: ["u32"], returns: "u32" },
    });
    const ffi = library.symbols;
    function command(source: Uint8Array) {
        const lease = ffi.zt_engine_begin(source, source);
        expect(lease).not.toBe(0);
        try {
            if (ffi.zt_engine_status(lease) !== 0) {
                throw new Error(
                    String(
                        new CString(
                            ffi.zt_engine_error_ptr(lease),
                            0,
                            ffi.zt_engine_error_len(lease)
                        )
                    )
                );
            }
            const pointer = ffi.zt_engine_result_ptr(lease);
            if (pointer === null) {
                throw new Error("MissingNativeResult");
            }
            return decode_snapshot(
                new Uint8Array(toArrayBuffer(pointer, 0, ffi.zt_engine_result_len(lease)))
            );
        } finally {
            ffi.zt_engine_release(lease);
        }
    }
    const initial = command(encode_command(0));
    try {
        expect(await create_bun_engine(native_path, { network_autostart: false })).toMatchObject({
            data: null,
            error: { code: "EngineAlreadyOpen" },
        });
    } finally {
        const closed = command(encode_command(6, initial.session_id));
        expect(closed.session_id).toBe(initial.session_id);
        library.close();
    }
});

test("Bun FFI keeps cleanup off the event loop while a raw ABI lease is held", async () => {
    const library = dlopen(native_path, {
        zt_async_token: { args: [], returns: "u32" },
        zt_engine_empty: { args: [], returns: "u32" },
        zt_engine_release: { args: ["u32"], returns: "u32" },
    });
    const engine = unwrap(await create_bun_engine(native_path));
    const held = library.symbols.zt_engine_empty();
    expect(held).not.toBe(0);
    let released = false;
    try {
        expect(await engine.close()).toMatchObject({
            data: null,
            error: { code: "EngineBusy" },
        });
        let ticked = false;
        await new Promise<void>((resolve) => {
            setTimeout(() => {
                ticked = true;
                resolve();
            }, 5);
        });
        expect(ticked).toBe(true);
        expect(library.symbols.zt_async_token()).not.toBe(0);
        expect(library.symbols.zt_engine_release(held)).toBe(0);
        released = true;
        for (let index = 0; index < 1000; index += 1) {
            if (library.symbols.zt_async_token() === 0) {
                break;
            }
            await Bun.sleep(1);
        }
        expect(library.symbols.zt_async_token()).toBe(0);
    } finally {
        if (!released) {
            library.symbols.zt_engine_release(held);
        }
        library.close();
    }
});

test("native engine session state applies libtorrent settings and fails closed under a proxy", async () => {
    const engine = unwrap(await create_engine({ native_path, network_autostart: false }));
    try {
        expect((await engine.session_settings()).data).toMatchObject({
            active_checking: 1,
            allowed_enc_level: "both",
            in_enc_policy: "enabled",
            out_enc_policy: "enabled",
            prefer_rc4: false,
            ssl_listen: 4433,
        });
        const applied = await engine.apply_settings({
            proxy_hostname: "127.0.0.1",
            proxy_port: 1080,
            proxy_type: "socks5",
        });
        expect(applied.error).toBeNull();
        expect(applied.data?.proxy_type).toBe("socks5");
        expect((await engine.dht_start({ listen_address: "127.0.0.1:0" })).error?.code).toBe(
            "ProxyExposureDenied"
        );
        const saved = unwrap(await engine.save_state());
        expect((await engine.apply_settings({ proxy_type: "none" })).error).toBeNull();
        expect((await engine.load_state(saved)).error).toBeNull();
        expect((await engine.session_settings()).data?.proxy_port).toBe(1080);
        expect(
            (await engine.load_state(new TextEncoder().encode("d10:prefer_rc4i7ee"))).error?.code
        ).toBe("InvalidSessionState");
        expect((await engine.set_ssl_certificate(1, "x", "y")).error).not.toBeNull();
    } finally {
        await engine.close();
    }
});

test("Bun actor results stay readable after the native slot is released and trimmed", async () => {
    const actor = open_bun_command(native_path);
    try {
        const opened = await actor.command(encode_command(0), (bytes) => bytes);
        expect(Array.from(opened.subarray(0, 4))).toEqual([0x5a, 0x54, 0x53, 0x37]);
        const session_id = new DataView(opened.buffer, opened.byteOffset).getUint32(4, true);
        expect(session_id).not.toBe(0);
        const closed = await actor.command(encode_command(6, session_id), decode_snapshot);
        expect(closed.session_id).toBe(session_id);
        expect(Array.from(opened.subarray(0, 4))).toEqual([0x5a, 0x54, 0x53, 0x37]);
    } finally {
        await actor.abort();
    }
});

test("Bun process exit closes the engine before the process ends", async () => {
    const child = Bun.spawn(
        [
            process.execPath,
            fileURLToPath(new URL("bun_exit_child.ts", import.meta.url)),
            native_path,
        ],
        { stderr: "pipe", stdout: "pipe" }
    );
    const [exit_code, output] = await Promise.all([
        child.exited,
        new Response(child.stdout).text(),
    ]);
    expect(exit_code).toBe(0);
    expect(output.trim()).toBe("token=0");
});
