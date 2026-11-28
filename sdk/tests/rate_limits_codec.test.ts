import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import {
    decode_rate_limits,
    decode_torrent_limits,
    encode_rate_limits,
    encode_torrent_limits,
} from "../src/rate_limits_codec.ts";

function encoded_limits(handle: number, download: number, upload: number): Uint8Array {
    const bytes = new Uint8Array(24);
    bytes.set([0x5a, 0x54, 0x4c, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, handle, true);
    view.setInt32(12, download, true);
    view.setInt32(16, upload, true);
    return bytes;
}

test("rate codec preserves signed bounds and refuses fractional overflowing or hostile limits", () => {
    for (const value of [-1, 0, 0x7f_ff_ff_ff]) {
        const request = encode_rate_limits(17, 9, {
            download_limit_bytes_s: value,
            upload_limit_bytes_s: value,
        });
        const view = new DataView(request.buffer);
        expect(view.getUint32(4, true)).toBe(36);
        expect(view.getInt32(12, true)).toBe(value);
        expect(view.getInt32(16, true)).toBe(value);
        expect(decode_rate_limits(encoded_limits(9, value, value)).limits).toEqual({
            download_limit_bytes_s: value,
            upload_limit_bytes_s: value,
        });
    }
    for (const value of [-2, Number.NaN, Number.POSITIVE_INFINITY, 0x80_00_00_00, 0.5]) {
        expect(() =>
            encode_rate_limits(17, 0, {
                download_limit_bytes_s: value,
                upload_limit_bytes_s: -1,
            })
        ).toThrow("InvalidRateLimit");
    }
    const getter = encode_rate_limits(17, 0);
    expect(new DataView(getter.buffer).getUint32(4, true)).toBe(35);
    expect(getter.subarray(12, 36).every((value) => value === 0)).toBe(true);
});

test("rate decoder refuses truncation wrong tags reserved bits and out-of-contract values", () => {
    const bytes = encoded_limits(0, -1, 0);
    for (let length = 0; length < 24; length += 1) {
        expect(() => decode_rate_limits(bytes.subarray(0, length))).toThrow();
    }
    for (const offset of [0, 20]) {
        const hostile = bytes.slice();
        hostile[offset] = 1;
        expect(() => decode_rate_limits(hostile)).toThrow("InvalidRateSnapshot");
    }
    expect(() => decode_rate_limits(encoded_limits(0, -2, 0))).toThrow("InvalidRateSnapshot");
    expect(() => decode_rate_limits(encoded_limits(0, 0, -2))).toThrow("InvalidRateSnapshot");
    expect(() => decode_rate_limits(new Uint8Array(25))).toThrow();
    const offset = new Uint8Array(32);
    offset.set(bytes, 4);
    expect(decode_rate_limits(offset.subarray(4, 28)).limits.upload_limit_bytes_s).toBe(0);
});

test("rate engine validates handles limits and session close before exposing success", async () => {
    const calls: Uint8Array[] = [];
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            calls.push(request.slice());
            const view = new DataView(request.buffer, request.byteOffset, request.byteLength);
            const operation = view.getUint32(4, true);
            if (operation === 0 || operation === 6) {
                const bytes = new Uint8Array(56);
                bytes.set([0x5a, 0x54, 0x53, 0x31]);
                new DataView(bytes.buffer).setUint32(4, 17, true);
                return decode(bytes);
            }
            return decode(
                encoded_limits(
                    view.getUint32(8, true),
                    view.getInt32(12, true),
                    view.getInt32(16, true)
                )
            );
        })
    );
    expect((await engine.rate_limits()).data).toEqual({
        download_limit_bytes_s: 0,
        upload_limit_bytes_s: 0,
    });
    expect(
        (
            await engine.set_rate_limits(
                {
                    download_limit_bytes_s: -1,
                    upload_limit_bytes_s: 1024,
                },
                9
            )
        ).error
    ).toBeNull();
    const count = calls.length;
    expect((await engine.rate_limits(0)).error?.code).toBe("InvalidHandle");
    expect(
        (
            await engine.set_rate_limits({
                download_limit_bytes_s: -2,
                upload_limit_bytes_s: -1,
            })
        ).error?.code
    ).toBe("InvalidRateLimit");
    expect(calls.length).toBe(count);
    await engine.close();
    expect((await engine.rate_limits()).error?.code).toBe("EngineClosed");
});

function encoded_torrent_limits(handle: number, connections: number, uploads: number): Uint8Array {
    const bytes = new Uint8Array(24);
    bytes.set([0x5a, 0x54, 0x4e, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, handle, true);
    view.setInt32(12, connections, true);
    view.setInt32(16, uploads, true);
    return bytes;
}

test("torrent limits codec encodes get and set and refuses hostile snapshots", () => {
    const getter = new DataView(encode_torrent_limits(17, 9).buffer);
    expect(getter.getUint32(4, true)).toBe(122);
    expect(getter.getUint32(8, true)).toBe(9);
    const setter = new DataView(
        encode_torrent_limits(17, 9, { max_connections: 40, max_uploads: -1 }).buffer
    );
    expect(setter.getUint32(4, true)).toBe(123);
    expect(setter.getInt32(12, true)).toBe(40);
    expect(setter.getInt32(16, true)).toBe(-1);
    expect(setter.getUint32(36, true)).toBe(17);
    for (const value of [-2, 0.5, Number.NaN, 0x80_00_00_00]) {
        expect(() =>
            encode_torrent_limits(17, 9, { max_connections: value, max_uploads: 0 })
        ).toThrow("InvalidPeerLimit");
    }
    expect(decode_torrent_limits(encoded_torrent_limits(9, 3, 1)).limits).toEqual({
        max_connections: 3,
        max_uploads: 1,
    });
    expect(() => decode_torrent_limits(encoded_torrent_limits(9, -2, 1))).toThrow(
        "InvalidTorrentLimitsSnapshot"
    );
    const hostile = encoded_torrent_limits(9, 3, 1);
    hostile[20] = 1;
    expect(() => decode_torrent_limits(hostile)).toThrow("InvalidTorrentLimitsSnapshot");
    expect(() => decode_torrent_limits(encoded_limits(9, 3, 1))).toThrow();
});

test("torrent limits engine methods update one field and keep the other", async () => {
    let stored = { max_connections: -1, max_uploads: -1 };
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const view = new DataView(request.buffer, request.byteOffset, request.byteLength);
            const operation = view.getUint32(4, true);
            if (operation === 0 || operation === 6) {
                const bytes = new Uint8Array(56);
                bytes.set([0x5a, 0x54, 0x53, 0x31]);
                new DataView(bytes.buffer).setUint32(4, 17, true);
                return decode(bytes);
            }
            if (operation === 123) {
                stored = {
                    max_connections: view.getInt32(12, true),
                    max_uploads: view.getInt32(16, true),
                };
            }
            return decode(
                encoded_torrent_limits(
                    view.getUint32(8, true),
                    stored.max_connections,
                    stored.max_uploads
                )
            );
        })
    );
    expect((await engine.set_max_connections(9, 12)).data).toEqual({
        max_connections: 12,
        max_uploads: -1,
    });
    expect((await engine.set_max_uploads(9, 2)).data).toEqual({
        max_connections: 12,
        max_uploads: 2,
    });
    expect((await engine.torrent_limits(9)).data).toEqual(stored);
    expect((await engine.set_max_uploads(9, -2)).error?.code).toBe("InvalidPeerLimit");
    expect((await engine.torrent_limits(0)).error?.code).toBe("InvalidHandle");
    await engine.close();
    expect((await engine.torrent_limits(9)).error?.code).toBe("EngineClosed");
});
