import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { decode_snapshot, engine_request_bytes_max } from "../src/engine_codec.ts";
import { encode_seed_command } from "../src/seed_codec.ts";
import type { SeedOptions } from "../src/types.ts";

const encoder = new TextEncoder();

test("seed super-seeding flag preserves transport and announcement bits", () => {
    const common = { source_path: "data", torrent: new Uint8Array([1]) };
    const enabled = encode_seed_command(7, {
        ...common,
        super_seeding: true,
        transport: "utp",
    });
    expect(new DataView(enabled.buffer).getUint32(24, true)).toBe(7);
    const disabled = encode_seed_command(7, { ...common, super_seeding: false });
    expect(new DataView(disabled.buffer).getUint32(24, true)).toBe(65);
    for (const value of [null, 1, "true", {}]) {
        expect(() =>
            encode_seed_command(7, { ...common, super_seeding: value } as SeedOptions)
        ).toThrow("InvalidSeedOptions");
    }
});

function snapshot_packet(listening = true): Uint8Array {
    const bytes = new Uint8Array(112);
    bytes.set(encoder.encode("ZTS2"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 42, true);
    view.setUint32(12, 1, true);
    view.setUint32(16, 5, true);
    view.setUint32(20, 2, true);
    view.setBigUint64(24, 40_001n, true);
    view.setBigUint64(32, 40_001n, true);
    view.setUint32(56, 1, true);
    view.setUint32(60, listening ? 1 : 0, true);
    view.setBigUint64(64, 9_007_199_254_740_993n, true);
    view.setUint32(72, 12, true);
    view.setUint32(76, 2, true);
    view.setUint32(80, 1, true);
    if (listening) {
        view.setUint32(84, 6881, true);
        view.setUint32(88, 4, true);
        bytes.set([127, 0, 0, 1], 96);
    }
    return bytes;
}

function legacy_packet(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(encoder.encode("ZTS1"));
    new DataView(bytes.buffer).setUint32(4, 17, true);
    return bytes;
}

test("seed command preserves source views and bounded UTF-8 configuration", () => {
    const original = new Uint8Array([9, 1, 2, 3, 9]);
    const bytes = encode_seed_command(17, {
        connections_limit: 3,
        listen_address: "[::1]:0",
        peer_timeout_ms: 1234,
        source_path: "téléchargement",
        torrent: original.subarray(1, 4),
    });
    const view = new DataView(bytes.buffer);
    expect(new TextDecoder().decode(bytes.subarray(0, 4))).toBe("ZTE1");
    expect(view.getUint32(4, true)).toBe(10);
    expect(view.getUint32(8, true)).toBe(0);
    expect(view.getUint32(12, true)).toBe(1234);
    expect(view.getUint32(16, true)).toBe(3);
    expect(view.getUint32(20, true)).toBe(3000);
    expect(view.getUint32(24, true)).toBe(65);
    expect(view.getUint32(28, true)).toBe(3);
    expect(view.getUint32(32, true)).toBe(encoder.encode("téléchargement").length);
    expect(view.getUint32(36, true)).toBe(17);
    expect(view.getUint32(40, true)).toBe(7);
    expect(view.getUint32(44, true)).toBe(0);
    expect(bytes.subarray(48, 51)).toEqual(new Uint8Array([1, 2, 3]));
    original.fill(0);
    expect(bytes.subarray(48, 51)).toEqual(new Uint8Array([1, 2, 3]));
    expect(new TextDecoder().decode(bytes.subarray(51))).toBe("téléchargement[::1]:0");
});

test("seed command keeps its legacy payload budget within native capacity and persistent defaults", () => {
    const maximum = encode_seed_command(17, {
        listen_address: "x".repeat(128),
        source_path: "x".repeat(4096),
        torrent: new Uint8Array(1_048_576),
    });
    expect(maximum.byteLength).toBe(1_052_848);
    const extended = encode_seed_command(17, {
        dht_bootstrap: "x".repeat(128),
        listen_address: "x".repeat(128),
        source_path: "x".repeat(4096),
        torrent: new Uint8Array(1_048_576),
    });
    expect(extended.byteLength).toBe(1_052_984);
    const secured = encode_seed_command(17, {
        dht_bootstrap: "x".repeat(128),
        listen_address: "x".repeat(128),
        source_path: "x".repeat(4096),
        tls_root_der: new Uint8Array(262_144),
        torrent: new Uint8Array(1_048_576),
    });
    expect(secured.byteLength).toBe(1_315_136);
    expect(secured.byteLength).toBeLessThanOrEqual(engine_request_bytes_max);
    const defaults = encode_seed_command(17, { source_path: "x", torrent: new Uint8Array() });
    const view = new DataView(defaults.buffer);
    expect(view.getUint32(12, true)).toBe(30_000);
    expect(view.getUint32(16, true)).toBe(0);
    expect(new TextDecoder().decode(defaults.subarray(49))).toBe("127.0.0.1:0");
});

test("seed command captures one source reference and revalidates after option getters", () => {
    let reads = 0;
    const source = new Uint8Array([1, 2, 3]);
    const options = {
        source_path: "x",
        get torrent(): Uint8Array {
            reads += 1;
            return reads === 1 ? source : new Uint8Array(1_048_577);
        },
    };
    expect(encode_seed_command(17, options).subarray(48, 51)).toEqual(source);
    expect(reads).toBe(1);
    const resizable = new ArrayBuffer(3, { maxByteLength: 1_048_577 });
    const resizing_options = {
        get source_path(): string {
            resizable.resize(1_048_577);
            return "x";
        },
        torrent: new Uint8Array(resizable),
    };
    expect(() => encode_seed_command(17, resizing_options)).toThrow("InputTooLarge");
});

test("seed command rejects hostile buffers, text, timeouts and connection limits", () => {
    const options: SeedOptions = { source_path: "x", torrent: new Uint8Array(3) };
    expect(() => encode_seed_command(17, null as unknown as SeedOptions)).toThrow();
    expect(() =>
        encode_seed_command(17, {
            ...options,
            torrent: new Uint8Array(new SharedArrayBuffer(3)),
        })
    ).toThrow("ExpectedUnsharedUint8Array");
    const detached = new Uint8Array(3);
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => encode_seed_command(17, { ...options, torrent: detached })).toThrow(
        "DetachedArrayBuffer"
    );
    expect(() =>
        encode_seed_command(17, {
            ...options,
            torrent: new Uint8Array(1_048_577),
        })
    ).toThrow("InputTooLarge");
    for (const source_path of ["", "a\0b", "\ud800", "x".repeat(4097), "é".repeat(2049)]) {
        expect(() => encode_seed_command(17, { ...options, source_path })).toThrow();
    }
    for (const listen_address of ["", "a\0b", "\ud800", "x".repeat(129)]) {
        expect(() => encode_seed_command(17, { ...options, listen_address })).toThrow();
    }
    for (const peer_timeout_ms of [0, -1, 60_001, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() => encode_seed_command(17, { ...options, peer_timeout_ms })).toThrow(
            "InvalidTimeout"
        );
    }
    for (const connections_limit of [-1, 129, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() => encode_seed_command(17, { ...options, connections_limit })).toThrow(
            "InvalidConnectionLimit"
        );
    }
});

test("seed snapshots decode counters and bound addresses without borrowing source memory", () => {
    const bytes = snapshot_packet();
    const { snapshot } = decode_snapshot(bytes);
    bytes.fill(0);
    expect(snapshot.mode).toBe("seed");
    expect(snapshot.phase).toBe("seeding");
    expect(snapshot.listening).toBe(true);
    expect(snapshot.bound_address).toBe("127.0.0.1:6881");
    expect(snapshot.uploaded_bytes).toBe(9_007_199_254_740_993n);
    expect(snapshot.connections_accepted).toBe(12);
    expect(snapshot.peer_errors).toBe(2);
    expect(snapshot.active_connections).toBe(1);
    const concurrent = snapshot_packet();
    new DataView(concurrent.buffer).setUint32(80, 2, true);
    expect(decode_snapshot(concurrent).snapshot.active_connections).toBe(2);
    expect(Object.isFrozen(snapshot)).toBe(true);
    const ipv6 = snapshot_packet();
    const view = new DataView(ipv6.buffer);
    view.setUint32(88, 6, true);
    ipv6.fill(0, 96);
    ipv6[111] = 1;
    expect(decode_snapshot(ipv6).snapshot.bound_address).toBe("[::1]:6881");
    expect(decode_snapshot(snapshot_packet(false)).snapshot.bound_address).toBeNull();
    expect(decode_snapshot(legacy_packet()).snapshot.mode).toBe("download");
    expect(decode_snapshot(legacy_packet()).snapshot.uploaded_bytes).toBe(0n);
});

test("seed snapshots reject truncated, reserved and invalid endpoint fields", () => {
    const bytes = snapshot_packet();
    for (let length = 0; length < bytes.length; length++) {
        expect(() => decode_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [16, 6],
        [52, 1],
        [56, 2],
        [60, 2],
        [80, 3],
        [84, 0],
        [84, 65_536],
        [88, 0],
        [88, 5],
        [92, 1],
    ] as const) {
        const changed = snapshot_packet();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_snapshot(changed)).toThrow();
    }
    const padded_ipv4 = snapshot_packet();
    padded_ipv4[111] = 1;
    expect(() => decode_snapshot(padded_ipv4)).toThrow();
    const closed_endpoint = snapshot_packet();
    new DataView(closed_endpoint.buffer).setUint32(60, 0, true);
    expect(() => decode_snapshot(closed_endpoint)).toThrow();
    const download_phase = snapshot_packet(false);
    new DataView(download_phase.buffer).setUint32(56, 0, true);
    expect(() => decode_snapshot(download_phase)).toThrow();
    const message = encoder.encode("HashMismatch");
    const failed = new Uint8Array(112 + message.length);
    failed.set(snapshot_packet(false));
    failed.set(message, 112);
    new DataView(failed.buffer).setUint32(12, 4, true);
    new DataView(failed.buffer).setUint32(48, message.length, true);
    expect(decode_snapshot(failed).snapshot.error?.message).toBe("HashMismatch");
    failed[112] = 0xff;
    expect(() => decode_snapshot(failed)).toThrow();
});

test("seed facade captures admission errors and validates the returned transfer mode", async () => {
    let calls = 0;
    const engine = wrap_engine(
        await create_engine_with((source, decode) => {
            calls += 1;
            const opcode = new DataView(source.buffer).getUint32(4, true);
            return decode(opcode === 0 ? legacy_packet() : snapshot_packet(false));
        })
    );
    const options: SeedOptions = { source_path: "x", torrent: new Uint8Array(3) };
    expect((await engine.start_seed({ ...options, connections_limit: 129 })).error?.code).toBe(
        "InvalidConnectionLimit"
    );
    expect(calls).toBe(1);
    expect(await engine.start_seed(options)).toEqual({ data: 42, error: null });
    expect(calls).toBe(2);
    expect((await engine.close()).error).toBeNull();
    expect((await engine.start_seed(options)).error?.code).toBe("EngineClosed");
    expect(calls).toBe(3);
    const wrong_mode = wrap_engine(
        await create_engine_with((source, decode) => {
            const packet = legacy_packet();
            if (new DataView(source.buffer).getUint32(4, true) !== 0) {
                new DataView(packet.buffer).setUint32(8, 42, true);
            }
            return decode(packet);
        })
    );
    expect((await wrong_mode.start_seed(options)).error?.code).toBe("InvalidEngineSnapshot");
});

test("tracker snapshots preserve diagnostic errors and reject hostile ZTS4 records", async () => {
    const { error_code_names } = await import("../src/error_codes.ts");
    const message = encoder.encode("UnsupportedTrackerScheme");
    const bytes = new Uint8Array(136 + message.length);
    bytes.set(snapshot_packet());
    bytes.set(encoder.encode("ZTS4"));
    bytes.set(message, 136);
    const view = new DataView(bytes.buffer);
    view.setUint32(112, 1, true);
    view.setUint32(116, 2, true);
    view.setUint32(120, 1, true);
    view.setUint32(124, error_code_names().indexOf("UnsupportedTrackerScheme") + 1, true);
    view.setUint32(128, 2, true);
    view.setUint32(132, message.length, true);
    const { tracker } = decode_snapshot(bytes).snapshot;
    expect(tracker).toMatchObject({
        announces: 2,
        enabled: true,
        error: { code: "UnsupportedTrackerScheme", message: "UnsupportedTrackerScheme" },
        failures: 1,
        phase: "waiting",
    });
    expect(Object.isFrozen(tracker)).toBe(true);
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [112, 2],
        [128, 4],
        [132, 129],
        [124, 0],
    ] as const) {
        const original = view.getUint32(offset, true);
        view.setUint32(offset, value, true);
        expect(() => decode_snapshot(bytes)).toThrow();
        view.setUint32(offset, original, true);
    }
    bytes.fill(0);
    expect(tracker.error?.message).toBe("UnsupportedTrackerScheme");
    expect(decode_snapshot(legacy_packet()).snapshot.tracker.enabled).toBe(false);
});

test("seed tracker options default to announcing and validate explicit override and timeout", () => {
    const options = { source_path: "x", torrent: new Uint8Array() };
    const encoded = encode_seed_command(17, {
        ...options,
        announce_trackers: false,
        tracker_timeout_ms: 123,
    });
    const view = new DataView(encoded.buffer);
    expect(view.getUint32(20, true)).toBe(123);
    expect(view.getUint32(24, true)).toBe(64);
    for (const tracker_timeout_ms of [0, -1, 60_001, Number.NaN]) {
        expect(() => encode_seed_command(17, { ...options, tracker_timeout_ms })).toThrow(
            "InvalidTimeout"
        );
    }
    expect(() =>
        encode_seed_command(17, {
            ...options,
            announce_trackers: "yes" as unknown as boolean,
        })
    ).toThrow("InvalidSeedOptions");
});

test("download snapshots preserve upload counters and active outgoing peers", () => {
    const bytes = snapshot_packet(false);
    const view = new DataView(bytes.buffer);
    view.setUint32(16, 2, true);
    view.setUint32(56, 0, true);
    view.setUint32(72, 0, true);
    view.setUint32(80, 2, true);
    const { snapshot } = decode_snapshot(bytes);
    expect(snapshot.mode).toBe("download");
    expect(snapshot.listening).toBe(false);
    expect(snapshot.bound_address).toBeNull();
    expect(snapshot.connections_accepted).toBe(0);
    expect(snapshot.peer_errors).toBe(2);
    expect(snapshot.active_connections).toBe(2);
    expect(snapshot.uploaded_bytes).toBe(9_007_199_254_740_993n);
    expect(Object.isFrozen(snapshot)).toBe(true);
    bytes.fill(0);
    expect(snapshot.uploaded_bytes).toBe(9_007_199_254_740_993n);
    for (const [offset, value] of [
        [80, 511],
        [60, 1],
        [84, 6881],
        [88, 4],
    ]) {
        const hostile = snapshot_packet(false);
        const changed = new DataView(hostile.buffer);
        changed.setUint32(16, 2, true);
        changed.setUint32(56, 0, true);
        changed.setUint32(72, 0, true);
        changed.setUint32(offset ?? 0, value ?? 0, true);
        expect(() => decode_snapshot(hostile)).toThrow("InvalidEngineSnapshot");
    }
});

test("download listeners retain incoming counters with a bounded combined capacity", () => {
    const bytes = snapshot_packet();
    const view = new DataView(bytes.buffer);
    view.setUint32(16, 2, true);
    view.setUint32(56, 0, true);
    view.setUint32(80, 4, true);
    const { snapshot } = decode_snapshot(bytes);
    expect(snapshot.mode).toBe("download");
    expect(snapshot.listening).toBe(true);
    expect(snapshot.active_connections).toBe(4);
    expect(snapshot.connections_accepted).toBeGreaterThan(0);
    view.setUint32(80, 510, true);
    expect(decode_snapshot(bytes).snapshot.active_connections).toBe(510);
    view.setUint32(80, 511, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineSnapshot");
    view.setUint32(56, 1, true);
    view.setUint32(80, 3, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineSnapshot");
    const paused = snapshot_packet(false);
    const paused_view = new DataView(paused.buffer);
    paused_view.setUint32(16, 2, true);
    paused_view.setUint32(56, 0, true);
    paused_view.setUint32(80, 0, true);
    expect(decode_snapshot(paused).snapshot.connections_accepted).toBeGreaterThan(0);
});
