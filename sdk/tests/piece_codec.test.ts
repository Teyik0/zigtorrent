import { expect, test } from "bun:test";
import {
    decode_download_queue,
    decode_file_progress,
    decode_flag,
    decode_piece_bytes,
    decode_piece_reply,
    encode_piece_index,
    encode_piece_query,
    encode_prioritize_pieces,
    encode_read_piece_data,
    encode_set_piece_deadline,
    encode_set_piece_priority,
    encode_set_sequential,
    encode_set_upload_mode,
    piece_operations,
} from "../src/piece_codec.ts";

function words(bytes: Uint8Array): number[] {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    return [4, 8, 12, 16, 20, 24, 28, 32, 36].map((offset) => view.getUint32(offset, true));
}

function reply(fields: Readonly<{ count?: number; value?: number }>, body: number[] = []) {
    const bytes = new Uint8Array(24 + body.length);
    bytes.set([0x5a, 0x54, 0x51, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 9, true);
    view.setUint32(8, 3, true);
    view.setUint32(12, 100, true);
    view.setUint32(16, fields.count ?? 0, true);
    view.setUint32(20, fields.value ?? 0, true);
    bytes.set(body, 24);
    return bytes;
}

test("piece codec encodes every piece operation with bounded words", () => {
    expect(words(encode_piece_query("sequential", 9, 3))).toEqual([100, 3, 0, 0, 0, 0, 0, 0, 9]);
    expect(words(encode_set_sequential(9, 3, true))).toEqual([101, 3, 1, 0, 0, 0, 0, 0, 9]);
    expect(words(encode_piece_query("upload_mode", 9, 3))).toEqual([115, 3, 0, 0, 0, 0, 0, 0, 9]);
    expect(words(encode_set_upload_mode(9, 3, true))).toEqual([116, 3, 1, 0, 0, 0, 0, 0, 9]);
    expect(words(encode_piece_index("read_piece", 9, 3, 5))).toEqual([110, 3, 5, 0, 0, 0, 0, 0, 9]);
    expect(words(encode_set_piece_priority(9, 3, 2, 7))).toEqual([105, 3, 2, 7, 0, 0, 0, 0, 9]);
    expect(words(encode_set_piece_deadline(9, 3, 4, 250, { alert_when_available: true }))).toEqual([
        106, 3, 4, 250, 1, 0, 0, 0, 9,
    ]);
    const read = words(encode_read_piece_data(9, 3, 1, 2 ** 32 + 16, 65_536));
    expect(read).toEqual([111, 3, 1, 65_536, 16, 1, 0, 0, 9]);
    const priorities = encode_prioritize_pieces(9, 3, [0, 4, 7]);
    expect(words(priorities).slice(0, 3)).toEqual([piece_operations.prioritize_pieces, 3, 3]);
    expect([...priorities.subarray(40)]).toEqual([0, 4, 7]);
    expect(() => encode_prioritize_pieces(9, 3, [8])).toThrow("InvalidPiecePriority");
    expect(() => encode_set_piece_priority(9, 3, 0, -1)).toThrow("InvalidPiecePriority");
    expect(() => encode_piece_index("have_piece", 9, 3, 65_536)).toThrow("InvalidPieceIndex");
    expect(() => encode_read_piece_data(9, 3, 0, 0, 0)).toThrow("InvalidReadLength");
    expect(() => encode_piece_query("download_queue", 9, 0)).toThrow("InvalidHandle");
    expect(() => encode_set_sequential(9, 3, 1 as unknown as boolean)).toThrow();
});

test("piece codec decodes flags bytes progress and download queue strictly", () => {
    expect(decode_flag(decode_piece_reply(reply({ value: 1 })))).toBe(true);
    expect(() => decode_flag(decode_piece_reply(reply({ value: 2 })))).toThrow();
    expect([...decode_piece_bytes(decode_piece_reply(reply({ count: 2 }, [4, 0])))]).toEqual([
        4, 0,
    ]);
    expect(() => decode_piece_bytes(decode_piece_reply(reply({ count: 3 }, [4, 0])))).toThrow();
    const progress = reply({ count: 1 }, [1, 2, 0, 0, 0, 0, 0, 0]);
    expect(decode_file_progress(decode_piece_reply(progress))).toEqual([513n]);
    expect(decode_download_queue(decode_piece_reply(reply({})))).toBeNull();
    const queue = reply({ count: 1, value: 1 }, [7, 0, 0, 0, 2, 0, 0, 0, 3, 1]);
    expect(decode_download_queue(decode_piece_reply(queue))).toEqual([
        { blocks: ["finished", "requested"], piece_index: 7 },
    ]);
    const hostile = reply({ count: 1, value: 1 }, [7, 0, 0, 0, 2, 0, 0, 0, 4, 1]);
    expect(() => decode_download_queue(decode_piece_reply(hostile))).toThrow();
    const truncated = reply({ count: 1, value: 1 }, [7, 0, 0, 0, 2, 0, 0, 0, 3]);
    expect(() => decode_download_queue(decode_piece_reply(truncated))).toThrow();
    const bad_magic = reply({});
    bad_magic[2] = 0;
    expect(() => decode_piece_reply(bad_magic)).toThrow("InvalidEngineSnapshot");
    expect(() => decode_piece_reply(new Uint8Array(10))).toThrow();
});
