import { expect, test } from "bun:test";
import { encode_command } from "../src/engine_codec.ts";
import { encode_seed_command } from "../src/seed_codec.ts";
import { tls_root_bytes, tls_root_bytes_max } from "../src/tls_codec.ts";

const root = new Uint8Array([1, 2, 3]);

test("TLS root bytes reject empty oversized shared and detached trust", () => {
    expect(tls_root_bytes(undefined)).toHaveLength(0);
    expect(() => tls_root_bytes(new Uint8Array())).toThrow("TlsTrustRequired");
    expect(() => tls_root_bytes(new Uint8Array(tls_root_bytes_max + 1))).toThrow("InputTooLarge");
    expect(() => tls_root_bytes(new Uint8Array(new SharedArrayBuffer(3)))).toThrow(
        "ExpectedUnsharedUint8Array"
    );
    const detached = new Uint8Array(3);
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => tls_root_bytes(detached)).toThrow();
});

test("TLS download payload copies trust and composes with optional DHT", () => {
    for (const bootstrap of [undefined, "127.0.0.1:1"]) {
        const source = root.slice();
        const bytes = encode_command(1, 17, 0, {
            dht_bootstrap: bootstrap,
            magnet: "m",
            output_path: "x",
            tls_root_der: source,
        });
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(13);
        expect(view.getUint32(40, true)).toBe(bootstrap?.length ?? 0);
        expect(view.getUint32(44, true)).toBe(3);
        source.fill(0);
        expect(bytes.subarray(-3)).toEqual(root);
    }
});

test("TLS seed payload copies trust without altering legacy seed fields", () => {
    for (const bootstrap of [undefined, "127.0.0.1:1"]) {
        const source = root.slice();
        const bytes = encode_seed_command(17, {
            dht_bootstrap: bootstrap,
            source_path: "x",
            tls_root_der: source,
            torrent: new Uint8Array([42]),
        });
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(14);
        expect(view.getUint32(48, true)).toBe(bootstrap?.length ?? 0);
        expect(view.getUint32(56, true)).toBe(3);
        expect(view.getUint32(60, true)).toBe(0);
        source.fill(0);
        expect(bytes.subarray(-3)).toEqual(root);
    }
});

test("TLS trust is revalidated after getters can detach it", () => {
    const source = root.slice();
    const options = {
        get peer_timeout_ms(): number {
            structuredClone(source.buffer, { transfer: [source.buffer] });
            return 3000;
        },
        source_path: "x",
        tls_root_der: source,
        torrent: new Uint8Array([42]),
    };
    expect(() => encode_seed_command(17, options)).toThrow();
});
