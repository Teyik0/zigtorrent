import { expect, test } from "bun:test";
import { decode_snapshot } from "../src/engine_codec.ts";
import { error_code_names } from "../src/error_codes.ts";
import { encode_seed_command } from "../src/seed_codec.ts";
import type { SeedOptions } from "../src/types.ts";

const encoder = new TextEncoder();

function packet(
    messages: readonly string[] = ["NoSpaceLeft", "TrackerFailure", "Timeout"]
): Uint8Array {
    const encoded = messages.map((value) => encoder.encode(value));
    const bytes = new Uint8Array(164 + encoded.reduce((length, value) => length + value.length, 0));
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTS5"));
    view.setUint32(4, 17, true);
    view.setUint32(8, 42, true);
    view.setUint32(12, 4, true);
    view.setUint32(48, encoded[0]?.length ?? 0, true);
    view.setUint32(52, error_code_names().indexOf("NoSpaceLeft") + 1, true);
    view.setUint32(112, 1, true);
    view.setUint32(116, 2, true);
    view.setUint32(120, 3, true);
    view.setUint32(124, error_code_names().indexOf("TrackerFailure") + 1, true);
    view.setUint32(128, 2, true);
    view.setUint32(132, encoded[1]?.length ?? 0, true);
    view.setUint32(136, 1, true);
    view.setUint32(140, 0xff_ff_ff_ff, true);
    view.setUint32(144, 7, true);
    view.setUint32(148, 9, true);
    view.setUint32(152, error_code_names().indexOf("Timeout") + 1, true);
    view.setUint32(156, 3, true);
    view.setUint32(160, encoded[2]?.length ?? 0, true);
    let offset = 164;
    for (const message of encoded) {
        bytes.set(message, offset);
        offset += message.length;
    }
    return bytes;
}

test("DHT seed requests preserve old encoding and own bounded extended payloads", () => {
    const source = new Uint8Array([1, 2, 3]);
    const legacy = encode_seed_command(17, { source_path: "x", torrent: source });
    const encoded = encode_seed_command(17, {
        dht_bootstrap: "[::1]:6881",
        dht_timeout_ms: 123,
        source_path: "x",
        torrent: source,
    });
    const view = new DataView(encoded.buffer);
    expect(new DataView(legacy.buffer).getUint32(4, true)).toBe(10);
    expect(view.getUint32(4, true)).toBe(12);
    expect(view.getUint32(40, true)).toBe(11);
    expect(view.getUint32(44, true)).toBe(0);
    expect(view.getUint32(48, true)).toBe(10);
    expect(view.getUint32(52, true)).toBe(123);
    expect(encoded.subarray(56, 59)).toEqual(source);
    expect(new TextDecoder().decode(encoded.subarray(59))).toBe("x127.0.0.1:0[::1]:6881");
    source.fill(9);
    expect(encoded.subarray(56, 59)).toEqual(new Uint8Array([1, 2, 3]));
});

test("DHT seed configuration captures hostile getters and revalidates input buffers", () => {
    const source = new Uint8Array(3);
    let bootstrap_reads = 0;
    let timeout_reads = 0;
    const encoded = encode_seed_command(17, {
        get dht_bootstrap() {
            bootstrap_reads++;
            return bootstrap_reads === 1 ? "127.0.0.1:6881" : "";
        },
        get dht_timeout_ms() {
            timeout_reads++;
            return timeout_reads === 1 ? 123 : 0;
        },
        source_path: "x",
        torrent: source,
    });
    expect(bootstrap_reads).toBe(1);
    expect(timeout_reads).toBe(1);
    expect(new DataView(encoded.buffer).getUint32(52, true)).toBe(123);
    expect(() =>
        encode_seed_command(17, {
            get dht_bootstrap() {
                structuredClone(source.buffer, { transfer: [source.buffer] });
                return "127.0.0.1:6881";
            },
            source_path: "x",
            torrent: source,
        })
    ).toThrow("DetachedArrayBuffer");
    for (const dht_bootstrap of ["", "a\0b", "\ud800", "x".repeat(129), "é".repeat(65)]) {
        expect(() =>
            encode_seed_command(17, { dht_bootstrap, source_path: "x", torrent: new Uint8Array() })
        ).toThrow();
    }
    for (const dht_timeout_ms of [0, -1, 60_001, 1.5, Number.NaN]) {
        expect(() =>
            encode_seed_command(17, { dht_timeout_ms, source_path: "x", torrent: new Uint8Array() })
        ).toThrow("InvalidTimeout");
    }
    expect(() =>
        encode_seed_command(17, {
            dht_bootstrap: null as unknown as string,
            source_path: "x",
            torrent: new Uint8Array(),
        } satisfies SeedOptions)
    ).toThrow("InvalidEngineText");
});

test("ZTS5 independently owns transfer tracker and DHT diagnostics", () => {
    const bytes = packet();
    const { snapshot } = decode_snapshot(bytes);
    bytes.fill(0);
    expect(snapshot.error?.code).toBe("NoSpaceLeft");
    expect(snapshot.error?.message).toBe("NoSpaceLeft");
    expect(snapshot.tracker.error?.message).toBe("TrackerFailure");
    expect(snapshot.dht).toMatchObject({
        announces: 7,
        enabled: true,
        error: { code: "Timeout", message: "Timeout" },
        failures: 9,
        lookups: 0xff_ff_ff_ff,
        phase: "waiting",
    });
    expect(Object.isFrozen(snapshot.dht)).toBe(true);
    expect(Object.isFrozen(snapshot.tracker)).toBe(true);
    const maximum = decode_snapshot(packet(["é".repeat(64), "x".repeat(128), "y".repeat(128)]));
    expect(maximum.snapshot.error?.message).toBe("é".repeat(64));
    expect(maximum.snapshot.tracker.error?.message).toBe("x".repeat(128));
    expect(maximum.snapshot.dht.error?.message).toBe("y".repeat(128));
});

test("ZTS5 rejects malformed DHT fields text lengths and inconsistent status", () => {
    const bytes = packet();
    for (let length = 0; length < bytes.length; length++) {
        expect(() => decode_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [136, 2],
        [136, 0],
        [156, 0],
        [156, 5],
        [160, 129],
        [160, 0],
        [152, 0],
        [152, 0xff_ff_ff_ff],
        [132, 129],
    ] as const) {
        const changed = packet();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_snapshot(changed)).toThrow();
    }
    const invalid_text = packet();
    invalid_text[invalid_text.length - 1] = 0xff;
    expect(() => decode_snapshot(invalid_text)).toThrow();
    const extra = new Uint8Array(bytes.length + 1);
    extra.set(bytes);
    expect(() => decode_snapshot(extra)).toThrow();
});

test("legacy snapshots retain disabled immutable DHT diagnostics", () => {
    for (const [magic, length] of [
        ["ZTS1", 56],
        ["ZTS2", 112],
        ["ZTS3", 112],
        ["ZTS4", 136],
    ]) {
        const bytes = new Uint8Array(Number(length));
        bytes.set(encoder.encode(String(magic)));
        const { snapshot } = decode_snapshot(bytes);
        expect(snapshot.dht).toEqual({
            announces: 0,
            enabled: false,
            error: null,
            failures: 0,
            lookups: 0,
            phase: "disabled",
        });
        expect(Object.isFrozen(snapshot.dht)).toBe(true);
    }
});

test("ZTS6 preserves received bigint independently of verified bytes and diagnostics", () => {
    const previous = packet();
    const bytes = new Uint8Array(previous.length + 8);
    bytes.set(previous.subarray(0, 164));
    bytes.set(encoder.encode("ZTS6"));
    bytes.set(previous.subarray(164), 172);
    const view = new DataView(bytes.buffer);
    view.setBigUint64(164, 9_007_199_254_740_993n, true);
    const result = decode_snapshot(bytes).snapshot;
    expect(result.received_bytes).toBe(9_007_199_254_740_993n);
    expect(result.verified_bytes).toBe(0n);
    expect(result.tracker.error?.code).toBe("TrackerFailure");
    expect(result.dht.error?.code).toBe("Timeout");
    view.setBigUint64(164, 18_446_744_073_709_551_615n, true);
    expect(decode_snapshot(bytes).snapshot.received_bytes).toBe(18_446_744_073_709_551_615n);
    bytes.fill(0);
    expect(result.received_bytes).toBe(9_007_199_254_740_993n);
    expect(Object.isFrozen(result)).toBe(true);
    expect(decode_snapshot(previous).snapshot.received_bytes).toBeNull();
});

test("ZTS6 rejects each incomplete header and trailing data", () => {
    const bytes = new Uint8Array(172);
    bytes.set(encoder.encode("ZTS6"));
    for (let length = 0; length < 172; length += 1) {
        expect(() => decode_snapshot(bytes.subarray(0, length))).toThrow();
    }
    expect(decode_snapshot(bytes).snapshot.received_bytes).toBe(0n);
    const extra = new Uint8Array(173);
    extra.set(bytes);
    expect(() => decode_snapshot(extra)).toThrow("InvalidEngineLength");
});

test("ZTS7 decodes tracker scrape counters and bounded swarm counts", () => {
    const bytes = new Uint8Array(200);
    bytes.set(encoder.encode("ZTS7"));
    const view = new DataView(bytes.buffer);
    view.setUint32(112, 1, true);
    view.setUint32(128, 2, true);
    view.setUint32(172, 3, true);
    view.setUint32(176, 1, true);
    view.setUint32(180, 1, true);
    view.setUint32(184, 10, true);
    view.setUint32(188, 20, true);
    view.setUint32(192, 30, true);
    const { tracker } = decode_snapshot(bytes).snapshot;
    expect(tracker).toMatchObject({
        scrape_failures: 1,
        scrapes: 3,
        swarm: { complete: 10, downloaded: 30, incomplete: 20 },
    });
    view.setUint32(180, 0, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineSnapshot");
    view.setUint32(184, 0, true);
    view.setUint32(188, 0, true);
    view.setUint32(192, 0, true);
    expect(decode_snapshot(bytes).snapshot.tracker.swarm).toBeNull();
    view.setUint32(196, 1, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineSnapshot");
    view.setUint32(196, 0, true);
    view.setUint32(180, 1, true);
    view.setUint32(172, 0, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineSnapshot");
    for (let length = 0; length < 200; length += 1) {
        expect(() => decode_snapshot(bytes.subarray(0, length))).toThrow();
    }
    const legacy = new Uint8Array(172);
    legacy.set(encoder.encode("ZTS6"));
    expect(decode_snapshot(legacy).snapshot.tracker).toMatchObject({ scrapes: 0, swarm: null });
});
