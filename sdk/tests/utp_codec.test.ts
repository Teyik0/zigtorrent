import { expect, test } from "bun:test";
import { encode_auto_seed_command } from "../src/auto_seed_codec.ts";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { encode_command, transport_flag } from "../src/engine_codec.ts";
import { error_code_names } from "../src/error_codes.ts";
import { capture, native_error } from "../src/result.ts";
import { encode_seed_command } from "../src/seed_codec.ts";
import type { DownloadOptions, SeedOptions, StartV2Options } from "../src/types.ts";
import { encode_v2_auto_seed_command } from "../src/v2_auto_seed_codec.ts";
import { encode_v2_command } from "../src/v2_codec.ts";

const base = {
    magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
    output_path: "output",
};

test("uTP codec preserves all command bytes except the explicit transport bit", () => {
    const variants = [
        {},
        { dht_bootstrap: "127.0.0.1:6881" },
        { tls_root_der: new Uint8Array([0x30, 0]) },
        { dht_bootstrap: "127.0.0.1:6881", tls_root_der: new Uint8Array([0x30, 0]) },
    ];
    for (const variant of variants) {
        for (const resume_existing of [false, true]) {
            const options = { ...base, ...variant, resume_existing };
            const defaults = encode_command(1, 7, 0, options);
            expect(encode_command(1, 7, 0, { ...options, transport: "tcp" })).toEqual(defaults);
            const expected = new Uint8Array(defaults);
            new DataView(expected.buffer).setUint32(24, (resume_existing ? 1 : 0) + 2, true);
            const actual = encode_command(1, 7, 0, { ...options, transport: "utp" });
            expect(actual).toEqual(expected);
            expect(new DataView(actual.buffer).getUint32(36, true)).toBe(7);
        }
    }
});

test("uTP codec rejects unknown transports and control flags before dispatch", () => {
    for (const value of [null, 0, true, "", "udp", "uTP", {}, []]) {
        const transport = value as DownloadOptions["transport"];
        expect(capture(() => transport_flag(transport)).error?.code).toBe("InvalidTransport");
        expect(capture(() => encode_command(1, 7, 0, { ...base, transport })).error?.code).toBe(
            "InvalidTransport"
        );
    }
    for (const transport of ["tcp", "utp"] as const) {
        expect(() => encode_command(2, 7, 1, { ...base, transport })).toThrow(
            "InvalidEngineOperation"
        );
    }
    expect(transport_flag(undefined)).toBe(0);
    expect(transport_flag("tcp")).toBe(0);
    expect(transport_flag("utp")).toBe(2);
});

test("uTP auto seeding preserves the transport and resume flags", () => {
    for (const resume_existing of [false, true]) {
        const options = { ...base, resume_existing, seed_after_download: {} };
        const plain = encode_command(1, 7, 0, options);
        const expected = new Uint8Array(plain);
        new DataView(expected.buffer).setUint32(24, (resume_existing ? 1 : 0) + 2, true);
        expect(encode_command(1, 7, 0, { ...options, transport: "utp" })).toEqual(expected);
        expect(encode_auto_seed_command(7, { ...options, transport: "utp" }, {})).toEqual(expected);
        expect(encode_command(1, 7, 0, { ...options, transport: "tcp" })).toEqual(plain);
    }
    expect(() =>
        encode_auto_seed_command(
            7,
            { ...base, transport: "wrong" as DownloadOptions["transport"] },
            {}
        )
    ).toThrow("InvalidTransport");
});

function response(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(new TextEncoder().encode("ZTS1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 1, true);
    return bytes;
}

test("uTP facade submits the selected transport and retains typed admission failures", async () => {
    const submitted: Uint8Array[] = [];
    const engine = wrap_engine(
        await create_engine_with((bytes, decode) => {
            submitted.push(new Uint8Array(bytes));
            return decode(response());
        })
    );
    try {
        expect((await engine.start({ ...base, transport: "utp" })).data).toBe(2);
        expect(submitted.length).toBe(2);
        const [, request] = submitted;
        expect(request).toBeDefined();
        if (!request) {
            throw new Error("MissingRequest");
        }
        expect(new DataView(request.buffer).getUint32(24, true)).toBe(2);
        const rejected = await engine.start({
            ...base,
            transport: "invalid" as DownloadOptions["transport"],
        });
        expect(rejected.data).toBeNull();
        expect(rejected.error?.code).toBe("InvalidTransport");
        expect(submitted.length).toBe(2);
    } finally {
        await engine.close();
    }
});

test("uTP failures retain stable known error codes and frozen diagnostics", () => {
    for (const code of [
        "InvalidTransport",
        "UnsupportedTransport",
        "ConnectionReset",
        "ConnectionClosed",
        "InvalidHandshake",
    ] as const) {
        const status = error_code_names().indexOf(code) + 1;
        const error = native_error(status, code);
        expect(error.code).toBe(code);
        expect(error.cause).toBeNull();
        expect(Object.isFrozen(error)).toBe(true);
    }
});

test("v2 commands validate transport names and retain explicit TCP defaults", () => {
    const torrent = new Uint8Array([0x64, 0x65]);
    const v2 = { output_path: "v2", peer_address: "127.0.0.1:6881", torrent };
    const invalid = { ...v2, transport: "wrong" as StartV2Options["transport"] };
    expect(() => encode_v2_command(7, invalid)).toThrow("InvalidTransport");
    expect(() => encode_v2_auto_seed_command(7, invalid, {})).toThrow("InvalidTransport");
    expect(encode_v2_command(7, { ...v2, transport: "tcp" })).toEqual(encode_v2_command(7, v2));
});

test("uTP choice captured before auto seed validation cannot be changed by a getter", () => {
    let reads = 0;
    const options = {
        ...base,
        seed_after_download: {},
        get transport(): "tcp" | "utp" {
            reads += 1;
            return reads === 1 ? "utp" : "tcp";
        },
    };
    const bytes = encode_command(1, 7, 0, options);
    expect(new DataView(bytes.buffer).getUint32(24, true)).toBe(2);
    expect(reads).toBe(1);
});

test("transport command bounds ignore shadowed torrent and trust byte lengths", () => {
    let reads = 0;
    const torrent = new Uint8Array([0x64, 0x65]);
    const root = new Uint8Array([0x30, 0]);
    const spoofed_length = {
        get(): number {
            reads += 1;
            return Number.MAX_SAFE_INTEGER;
        },
    };
    Object.defineProperty(torrent, "byteLength", spoofed_length);
    Object.defineProperty(root, "byteLength", spoofed_length);
    const download = encode_command(1, 7, 0, { ...base, tls_root_der: root, transport: "utp" });
    expect(new DataView(download.buffer).getUint32(44, true)).toBe(2);
    const seed = encode_seed_command(7, { source_path: "source", tls_root_der: root, torrent });
    const view = new DataView(seed.buffer);
    expect(view.getUint32(28, true)).toBe(2);
    expect(view.getUint32(56, true)).toBe(2);
    expect(reads).toBe(0);
});

test("seed source capacity cannot be hidden behind an observable zero byte length", () => {
    const torrent = new Uint8Array(1024 * 1024 + 1);
    Object.defineProperty(torrent, "byteLength", { value: 0 });
    expect(() => encode_seed_command(7, { source_path: "source", torrent })).toThrow(
        "InputTooLarge"
    );
});

test("uTP seed commands preserve announcement and transport bits in every header", () => {
    const seed = { source_path: "source", torrent: new Uint8Array([0x64, 0x65]) };
    for (const variant of [
        {},
        { dht_bootstrap: "127.0.0.1:6881" },
        { tls_root_der: new Uint8Array([0x30, 0]) },
        { dht_bootstrap: "127.0.0.1:6881", tls_root_der: new Uint8Array([0x30, 0]) },
    ]) {
        for (const announce_trackers of [false, true]) {
            const options = { ...seed, ...variant, announce_trackers };
            const plain = encode_seed_command(7, { ...options, transport: "tcp" });
            const automatic = new Uint8Array(plain);
            new DataView(automatic.buffer).setUint32(24, (announce_trackers ? 1 : 0) + 64, true);
            expect(encode_seed_command(7, options)).toEqual(automatic);
            expect(encode_seed_command(7, { ...options, transport: "auto" })).toEqual(automatic);
            const expected = new Uint8Array(plain);
            new DataView(expected.buffer).setUint32(24, (announce_trackers ? 1 : 0) + 2, true);
            expect(encode_seed_command(7, { ...options, transport: "utp" })).toEqual(expected);
        }
    }
    expect(() =>
        encode_seed_command(7, {
            ...seed,
            transport: "wrong" as SeedOptions["transport"],
        })
    ).toThrow("InvalidTransport");
});

test("v2 transport validation reads the value when a Proxy hides property membership", () => {
    const options = {
        output_path: "v2",
        peer_address: "127.0.0.1:6881",
        torrent: new Uint8Array([0x64, 0x65]),
        transport: "utp" as const,
    };
    const hidden = new Proxy(options, { has: () => false });
    expect("transport" in hidden).toBe(false);
    for (const bytes of [
        encode_v2_command(7, hidden),
        encode_v2_auto_seed_command(7, hidden, {}),
    ]) {
        expect(new DataView(bytes.buffer).getUint32(24, true)).toBe(4);
    }
});

test("v2 uTP flags preserve selection, bigints and resume in direct and auto seed commands", () => {
    const base = {
        output_path: "v2",
        peer_address: "127.0.0.1:6881",
        torrent: new Uint8Array([0x64, 0x65]),
    };
    for (const selected_files of [undefined, [], [0, 63]]) {
        for (const resume_existing of [false, true]) {
            const options = { ...base, resume_existing, selected_files };
            for (const seed_after_download of [undefined, {}]) {
                const current = { ...options, seed_after_download };
                const plain = encode_v2_command(7, current);
                const expected = new Uint8Array(plain);
                const view = new DataView(expected.buffer);
                view.setUint32(24, view.getUint32(24, true) + 4, true);
                expect(encode_v2_command(7, { ...current, transport: "utp" })).toEqual(expected);
                expect(encode_v2_command(7, { ...current, transport: "tcp" })).toEqual(plain);
                expect(view.getBigUint64(16, true)).toBe(
                    selected_files?.length ? 1n + 2n ** 63n : 0n
                );
            }
        }
    }
});

test("v2 auto seed captures transport once even with a changing getter", () => {
    let reads = 0;
    const options = {
        output_path: "v2",
        peer_address: "127.0.0.1:6881",
        seed_after_download: {},
        torrent: new Uint8Array([0x64, 0x65]),
        get transport(): "tcp" | "utp" {
            reads += 1;
            return reads === 1 ? "utp" : "tcp";
        },
    };
    expect(new DataView(encode_v2_command(7, options).buffer).getUint32(24, true)).toBe(4);
    expect(reads).toBe(1);
});

test("v2 automatic transport is separate from explicit choices and seed transport", () => {
    const options: StartV2Options = {
        output_path: "v2",
        peer_address: "127.0.0.1:6881",
        torrent: new Uint8Array([0x64, 0x65]),
        transport: "auto",
    };
    expect(new DataView(encode_v2_command(7, options).buffer).getUint32(24, true)).toBe(128);
    expect(
        new DataView(encode_v2_auto_seed_command(7, options, {}).buffer).getUint32(24, true)
    ).toBe(128);
    expect(() => transport_flag("auto")).toThrow("InvalidTransport");
    expect(
        new DataView(
            encode_v2_command(7, {
                ...options,
                defer_storage: true,
                dynamic_selection: true,
                keep_discovering: true,
                resume_existing: true,
                selected_files: [0, 63],
            }).buffer
        ).getUint32(24, true)
    ).toBe(187);
});

test("generic download auto transport reaches every start envelope", () => {
    const variants = [
        {},
        { dht_bootstrap: "127.0.0.1:6881" },
        { tls_root_der: new Uint8Array([0x30, 0]) },
        { seed_after_download: {} },
        { torrent: new Uint8Array([0x64, 0x65]) },
        { seed_after_download: {}, torrent: new Uint8Array([0x64, 0x65]) },
    ];
    for (const variant of variants) {
        const options = { ...base, ...variant, resume_existing: true };
        const expected = encode_command(1, 7, 0, options);
        const view = new DataView(expected.buffer);
        view.setUint32(24, view.getUint32(24, true) + 64, true);
        expect(
            encode_command(1, 7, 0, {
                ...options,
                transport: "auto" as DownloadOptions["transport"],
            })
        ).toEqual(expected);
    }
    expect(() =>
        encode_command(2, 7, 1, { ...base, transport: "auto" as DownloadOptions["transport"] })
    ).toThrow("InvalidEngineOperation");
});
