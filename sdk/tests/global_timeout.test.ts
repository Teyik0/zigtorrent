import { expect, test } from "bun:test";
import { encode_command, global_timeout, timeout } from "../src/engine_codec";
import { encode_seed_command } from "../src/seed_codec";
import { encode_v2_command } from "../src/v2_codec";

const native_options = {
    magnet: `magnet:?xt=urn:btih:${"01".repeat(20)}`,
    output_path: "/tmp/timeout-fixture",
};
const v2_options = {
    output_path: "/tmp/v2-timeout-fixture",
    peer_address: "127.0.0.1:5000",
    torrent: new Uint8Array([0x64, 0x65]),
};

test("native overall timeout keeps exact u32 milliseconds across every command layout", () => {
    expect(global_timeout(undefined, 30_000)).toBe(30_000);
    for (const timeout_ms of [60_001, 86_400_000, 4_294_967_295]) {
        const requests = [
            encode_command(1, 1, 0, { ...native_options, timeout_ms }),
            encode_command(1, 1, 0, {
                ...native_options,
                seed_after_download: {},
                timeout_ms,
            }),
            encode_v2_command(1, { ...v2_options, timeout_ms }),
            encode_v2_command(1, { ...v2_options, seed_after_download: {}, timeout_ms }),
        ];
        for (const bytes of requests) {
            expect(new DataView(bytes.buffer).getUint32(12, true)).toBe(timeout_ms);
        }
    }
});

test("native overall timeout rejects non-integers zero and values beyond its wire width", () => {
    for (const value of [0, -1, 4_294_967_296, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() => global_timeout(value, 30_000)).toThrow("InvalidTimeout");
        expect(() => encode_command(1, 1, 0, { ...native_options, timeout_ms: value })).toThrow(
            "InvalidTimeout"
        );
        expect(() => encode_v2_command(1, { ...v2_options, timeout_ms: value })).toThrow(
            "InvalidTimeout"
        );
    }
});

test("long overall deadlines do not relax peer source tracker or DHT operation limits", () => {
    expect(() => timeout(60_001, 3000)).toThrow("InvalidTimeout");
    for (const operation of [{ peer_timeout_ms: 60_001 }, { source_timeout_ms: 60_001 }]) {
        expect(() =>
            encode_command(1, 1, 0, { ...native_options, ...operation, timeout_ms: 4_294_967_295 })
        ).toThrow("InvalidTimeout");
    }
    for (const seed_after_download of [
        { peer_timeout_ms: 60_001 },
        { tracker_timeout_ms: 60_001 },
    ]) {
        expect(() =>
            encode_v2_command(1, { ...v2_options, seed_after_download, timeout_ms: 4_294_967_295 })
        ).toThrow("InvalidTimeout");
    }
    for (const operation of [
        { peer_timeout_ms: 60_001 },
        { tracker_timeout_ms: 60_001 },
        { dht_timeout_ms: 60_001 },
    ]) {
        expect(() =>
            encode_seed_command(1, {
                ...operation,
                source_path: "/tmp/source",
                torrent: v2_options.torrent,
            })
        ).toThrow("InvalidTimeout");
    }
});
