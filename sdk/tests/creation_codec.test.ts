import { expect, test } from "bun:test";
import {
    decode_creation_status,
    encode_creation_command,
    encode_creation_start,
} from "../src/creation_codec";
import type { CreateTorrentOptions } from "../src/types";

function response(phase: number, payload = new Uint8Array()): Uint8Array {
    const bytes = new Uint8Array(24 + payload.length);
    bytes.set([0x5a, 0x54, 0x43, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 7, true);
    view.setUint32(8, 3, true);
    view.setUint32(12, phase, true);
    view.setUint32(16, payload.length, true);
    bytes.set(payload, 24);
    return bytes;
}

test("creation codec preserves UTF8 fields and ordered tracker tiers", () => {
    const options: CreateTorrentOptions = {
        comment: "créé",
        created_by: "Tofu/test",
        path: "/tmp/été",
        piece_length_bytes: 65_536,
        private_torrent: true,
        trackers: ["https://one.example/a", "udp://two.example:80/a"],
    };
    const bytes = encode_creation_start(7, options);
    const view = new DataView(bytes.buffer);
    const encoder = new TextEncoder();
    expect(view.getUint32(4, true)).toBe(38);
    expect(view.getUint32(8, true)).toBe(0);
    expect(view.getUint32(12, true)).toBe(65_536);
    expect(view.getUint32(16, true)).toBe(1);
    expect(view.getUint32(32, true)).toBe(2);
    let offset = 40;
    for (const [index, text] of [options.path, options.comment, options.created_by].entries()) {
        const value = encoder.encode(text);
        const field = index === 0 ? 28 : 16 + index * 4;
        expect(view.getUint32(field, true)).toBe(value.length);
        expect(bytes.subarray(offset, offset + value.length)).toEqual(value);
        offset += value.length;
    }
    for (const [tier, tracker] of (options.trackers ?? []).entries()) {
        const url = encoder.encode(tracker);
        expect(view.getUint32(offset, true)).toBe(tier);
        expect(view.getUint32(offset + 4, true)).toBe(url.length);
        expect(bytes.subarray(offset + 8, offset + 8 + url.length)).toEqual(url);
        offset += 8 + url.length;
    }
    expect(offset).toBe(bytes.length);
});

test("creation codec rejects hostile geometry and text before native submission", () => {
    for (const piece of [0, -1, 16_383, 16_385, 8_388_608, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() =>
            encode_creation_start(7, { path: "/tmp/a", piece_length_bytes: piece })
        ).toThrow("InvalidPieceLength");
    }
    for (const value of [null, undefined, [], "source"]) {
        expect(() => encode_creation_start(7, value as unknown as CreateTorrentOptions)).toThrow(
            "InvalidCreationOptions"
        );
    }
    for (const fields of [
        { private_torrent: true },
        { trackers: null },
        { trackers: [""] },
        { trackers: ["bad\0url"] },
        { comment: "bad\0text" },
        { created_by: "\ud800" },
    ]) {
        expect(() =>
            encode_creation_start(7, { path: "/tmp/a", ...fields } as CreateTorrentOptions)
        ).toThrow();
    }
    expect(() =>
        encode_creation_start(7, {
            path: "/tmp/a",
            trackers: Array.from({ length: 17 }, () => "https://example/a"),
        })
    ).toThrow("TooManyTrackers");
    expect(() => encode_creation_start(7, { comment: "漢".repeat(4097), path: "/tmp/a" })).toThrow(
        "InputTooLarge"
    );
    for (const id of [0, -1, 0xff_ff_ff_ff, 1.5, Number.NaN]) {
        expect(() => encode_creation_command(39, 7, id)).toThrow("InvalidCreationJob");
    }
});

test("creation response validates phases lengths reserved words and owns returned bytes", () => {
    expect(decode_creation_status(response(0)).phase).toBe("running");
    expect(decode_creation_status(response(2)).phase).toBe("released");
    const payload = new TextEncoder().encode("torrent bytes");
    const bytes = response(1, payload);
    const decoded = decode_creation_status(bytes);
    expect(decoded.torrent).toEqual(payload);
    bytes.fill(0);
    expect(decoded.torrent).toEqual(payload);
    for (const invalid of [response(1), response(0, payload), response(2, payload), response(3)]) {
        expect(() => decode_creation_status(invalid)).toThrow("InvalidCreationSnapshot");
    }
    const valid = response(1, payload);
    for (let length = 0; length < valid.length; length += 1) {
        expect(() => decode_creation_status(valid.subarray(0, length))).toThrow(
            "InvalidCreationSnapshot"
        );
    }
    for (const [offset, value] of [
        [0, 0],
        [4, 0],
        [8, 0],
        [8, 0xff_ff_ff_ff],
        [20, 1],
    ] as const) {
        const invalid = new Uint8Array(valid);
        new DataView(invalid.buffer).setUint32(offset, value, true);
        expect(() => decode_creation_status(invalid)).toThrow("InvalidCreationSnapshot");
    }
});

test("Tofu comment limit accepts 4096 UTF16 units encoded as 12288 UTF8 bytes", () => {
    const comment = "漢".repeat(4096);
    const bytes = encode_creation_start(7, { comment, path: "/tmp/a" });
    const view = new DataView(bytes.buffer);
    expect(comment.length).toBe(4096);
    expect(view.getUint32(20, true)).toBe(12_288);
    expect(new TextDecoder().decode(bytes.subarray(46))).toBe(comment);
});
