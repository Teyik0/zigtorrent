import { expect, test } from "bun:test";
import { encode_command } from "../src/engine_codec";
import type { DownloadOptions } from "../src/types";
import { encode_v2_command } from "../src/v2_codec";

const options: DownloadOptions = {
    magnet: `magnet:?xt=urn:btih:${"01".repeat(20)}`,
    output_path: "/tmp/auto-seed-fixture",
};

test("automatic seeding is opt-in and keeps legacy start requests unchanged", () => {
    const legacy = encode_command(1, 23, 0, options);
    expect(new DataView(legacy.buffer).getUint32(4, true)).toBe(1);
    const bytes = encode_command(1, 23, 0, { ...options, seed_after_download: {} });
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(16);
    expect(view.getUint32(36, true)).toBe(23);
    expect(view.getUint32(52, true)).toBe(30_000);
    expect(view.getUint32(56, true)).toBe(3000);
    expect(view.getUint32(60, true)).toBe(0);
    expect(new TextDecoder().decode(bytes.subarray(64))).toBe(
        `${options.magnet}${options.output_path}127.0.0.1:0`
    );
});

test("automatic seeding composes independent listener DHT and owned TLS inputs", () => {
    const root = new Uint8Array([0x30, 1, 2]);
    const bytes = encode_command(1, 7, 0, {
        ...options,
        dht_bootstrap: "127.0.0.1:4000",
        resume_existing: true,
        seed_after_download: {
            listen_address: "[::1]:0",
            peer_timeout_ms: 45_000,
            tracker_timeout_ms: 9000,
        },
        tls_root_der: root,
    });
    root.fill(0);
    const view = new DataView(bytes.buffer);
    const root_offset = 64 + view.getUint32(28, true) + view.getUint32(32, true) + 14;
    expect(bytes.subarray(root_offset, root_offset + 3)).toEqual(new Uint8Array([0x30, 1, 2]));
    expect(new TextDecoder().decode(bytes.subarray(root_offset + 3))).toBe("[::1]:0");
    expect(view.getUint32(24, true)).toBe(1);
    expect(view.getUint32(52, true)).toBe(45_000);
    expect(view.getUint32(56, true)).toBe(9000);
});

test("automatic seeding rejects malformed options and independent timeout exhaustion", () => {
    for (const seed of [null, true, [], 1]) {
        const invalid = { ...options, seed_after_download: seed } as unknown as DownloadOptions;
        expect(() => encode_command(1, 1, 0, invalid)).toThrow("InvalidSeedOptions");
    }
    for (const seed of [{ peer_timeout_ms: 0 }, { tracker_timeout_ms: 60_001 }]) {
        expect(() => encode_command(1, 1, 0, { ...options, seed_after_download: seed })).toThrow(
            "InvalidTimeout"
        );
    }
    expect(() => encode_command(2, 1, 0, { ...options, seed_after_download: {} })).toThrow(
        "InvalidEngineOperation"
    );
});

test("v2 automatic seeding preserves bit63 and actual input length through trust composition", () => {
    const torrent = new Uint8Array([0x64, 0x65]);
    Object.defineProperty(torrent, "byteLength", { value: 99_999_999 });
    const root = new Uint8Array([0x30, 1, 2]);
    const configured = {
        dht_bootstrap: "127.0.0.1:4000",
        output_path: "/tmp/v2-auto",
        peer_address: "127.0.0.1:5000",
        resume_existing: true,
        seed_after_download: { listen_address: "127.0.0.1:0" },
        selected_files: [63],
        tls_root_der: root,
        torrent,
    };
    const bytes = encode_v2_command(4, configured);
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(17);
    expect(view.getUint32(28, true)).toBe(2);
    expect(view.getUint32(24, true)).toBe(3);
    expect(view.getBigUint64(16, true)).toBe(2n ** 63n);
    expect(view.getUint32(44, true)).toBe(0);
    expect(view.getUint32(68, true)).toBe(0);
    root.fill(0);
    expect(bytes.subarray(-3)).toEqual(new Uint8Array([0x30, 1, 2]));
    expect(() => encode_v2_command(4, { ...configured, seed_after_download: undefined })).toThrow(
        "InvalidSeedOptions"
    );
});

test("v2 automatic seeding validates borrowed inputs after caller option getters", () => {
    const buffer = new ArrayBuffer(2);
    const torrent = new Uint8Array(buffer);
    const seed = {
        get listen_address(): string {
            structuredClone(buffer, { transfer: [buffer] });
            return "127.0.0.1:0";
        },
    };
    expect(() =>
        encode_v2_command(4, {
            output_path: "/tmp/v2-auto",
            peer_address: "127.0.0.1:5000",
            seed_after_download: seed,
            torrent,
        })
    ).toThrow("DetachedArrayBuffer");
});
