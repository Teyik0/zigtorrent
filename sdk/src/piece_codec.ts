import { validate_bytes } from "./codec";
import type { BlockState, DownloadQueueEntry, PieceDeadlineOptions } from "./types";

const header_bytes = 40;
const output_header_bytes = 24;
const queue_entry_header_bytes = 8;
const pieces_max = 65_536;
const files_max = 65_536;
const queue_pieces_max = 64;
const queue_blocks_max = 1024;
const read_bytes_max = 65_536;
const priority_max = 7;
const u32_max = 0xff_ff_ff_ff;
const output_bytes_max =
    output_header_bytes +
    Math.max(files_max * 8, queue_pieces_max * (queue_entry_header_bytes + queue_blocks_max));
const block_states: readonly BlockState[] = ["none", "requested", "writing", "finished"];

export const piece_operations = Object.freeze({
    clear_piece_deadlines: 108,
    download_queue: 114,
    file_progress: 112,
    have_piece: 109,
    piece_availability: 113,
    piece_priorities: 102,
    piece_priority: 104,
    prioritize_pieces: 103,
    read_piece: 110,
    read_piece_data: 111,
    reset_piece_deadline: 107,
    sequential: 100,
    set_piece_deadline: 106,
    set_piece_priority: 105,
    set_sequential: 101,
    set_upload_mode: 116,
    upload_mode: 115,
});

type Words = Readonly<{ first?: number; second?: number; third?: number; fourth?: number }>;

function validate_u32(value: number, error: string): number {
    if (!Number.isInteger(value) || value < 0 || value > u32_max) {
        throw new RangeError(error);
    }
    return value;
}

function validate_piece(value: number): number {
    if (!Number.isInteger(value) || value < 0 || value >= pieces_max) {
        throw new RangeError("InvalidPieceIndex");
    }
    return value;
}

function validate_priority(value: unknown): number {
    if (typeof value !== "number" || !Number.isInteger(value) || value < 0) {
        throw new RangeError("InvalidPiecePriority");
    }
    if (value > priority_max) {
        throw new RangeError("InvalidPiecePriority");
    }
    return value;
}

function request(
    operation: number,
    session: number,
    handle: number,
    words: Words = {},
    payload: Uint8Array = new Uint8Array(0)
): Uint8Array {
    validate_u32(session, "InvalidEngineSession");
    if (!Number.isInteger(handle) || handle < 1 || handle > u32_max) {
        throw new RangeError("InvalidHandle");
    }
    const bytes = new Uint8Array(header_bytes + payload.length);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, words.first ?? 0, true);
    view.setUint32(16, words.second ?? 0, true);
    view.setUint32(20, words.third ?? 0, true);
    view.setUint32(24, words.fourth ?? 0, true);
    view.setUint32(36, session, true);
    bytes.set(payload, header_bytes);
    return bytes;
}

export function encode_piece_query(
    operation:
        | "clear_piece_deadlines"
        | "download_queue"
        | "file_progress"
        | "piece_availability"
        | "piece_priorities"
        | "sequential"
        | "upload_mode",
    session: number,
    handle: number
): Uint8Array {
    return request(piece_operations[operation], session, handle);
}

export function encode_piece_index(
    operation: "have_piece" | "piece_priority" | "read_piece" | "reset_piece_deadline",
    session: number,
    handle: number,
    piece_index: number
): Uint8Array {
    return request(piece_operations[operation], session, handle, {
        first: validate_piece(piece_index),
    });
}

export function encode_set_sequential(
    session: number,
    handle: number,
    enabled: boolean
): Uint8Array {
    if (typeof enabled !== "boolean") {
        throw new TypeError("InvalidEngineRequest");
    }
    return request(piece_operations.set_sequential, session, handle, { first: enabled ? 1 : 0 });
}

export function encode_set_upload_mode(
    session: number,
    handle: number,
    enabled: boolean
): Uint8Array {
    if (typeof enabled !== "boolean") {
        throw new TypeError("InvalidEngineRequest");
    }
    return request(piece_operations.set_upload_mode, session, handle, { first: enabled ? 1 : 0 });
}

export function encode_prioritize_pieces(
    session: number,
    handle: number,
    priorities: readonly number[]
): Uint8Array {
    if (!Array.isArray(priorities) || priorities.length > pieces_max) {
        throw new RangeError("InvalidPiecePriority");
    }
    const payload = Uint8Array.from(priorities, validate_priority);
    return request(
        piece_operations.prioritize_pieces,
        session,
        handle,
        { first: payload.length },
        payload
    );
}

export function encode_set_piece_priority(
    session: number,
    handle: number,
    piece_index: number,
    priority: number
): Uint8Array {
    return request(piece_operations.set_piece_priority, session, handle, {
        first: validate_piece(piece_index),
        second: validate_priority(priority),
    });
}

export function encode_set_piece_deadline(
    session: number,
    handle: number,
    piece_index: number,
    deadline_ms: number,
    options?: PieceDeadlineOptions
): Uint8Array {
    const alert = options?.alert_when_available ?? false;
    if (typeof alert !== "boolean") {
        throw new TypeError("InvalidEngineRequest");
    }
    return request(piece_operations.set_piece_deadline, session, handle, {
        first: validate_piece(piece_index),
        second: validate_u32(deadline_ms, "InvalidTimeout"),
        third: alert ? 1 : 0,
    });
}

export function encode_read_piece_data(
    session: number,
    handle: number,
    piece_index: number,
    offset_bytes: number,
    length_bytes: number
): Uint8Array {
    if (!Number.isSafeInteger(offset_bytes) || offset_bytes < 0) {
        throw new RangeError("InvalidRange");
    }
    if (!Number.isInteger(length_bytes) || length_bytes < 1 || length_bytes > read_bytes_max) {
        throw new RangeError("InvalidReadLength");
    }
    return request(piece_operations.read_piece_data, session, handle, {
        first: validate_piece(piece_index),
        fourth: Math.floor(offset_bytes / 2 ** 32),
        second: length_bytes,
        third: offset_bytes % 2 ** 32,
    });
}

export type PieceReply = Readonly<{
    session_id: number;
    handle: number;
    operation: number;
    count: number;
    value: number;
    body: Uint8Array;
}>;

export function decode_piece_reply(bytes: Uint8Array): PieceReply {
    validate_bytes(bytes, output_bytes_max);
    if (
        bytes.length < output_header_bytes ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x51 ||
        bytes[3] !== 0x31
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    return Object.freeze({
        body: bytes.subarray(output_header_bytes),
        count: view.getUint32(16, true),
        handle: view.getUint32(8, true),
        operation: view.getUint32(12, true),
        session_id: view.getUint32(4, true),
        value: view.getUint32(20, true),
    });
}

export function decode_piece_bytes(reply: PieceReply): Uint8Array<ArrayBuffer> {
    if (reply.body.length !== reply.count) {
        throw new Error("InvalidEngineSnapshot");
    }
    return new Uint8Array(reply.body);
}

export function decode_flag(reply: PieceReply): boolean {
    if (reply.value > 1 || reply.body.length !== 0) {
        throw new Error("InvalidEngineSnapshot");
    }
    return reply.value === 1;
}

export function decode_file_progress(reply: PieceReply): readonly bigint[] {
    if (reply.body.length !== reply.count * 8) {
        throw new Error("InvalidEngineSnapshot");
    }
    const view = new DataView(reply.body.buffer, reply.body.byteOffset, reply.body.byteLength);
    const values: bigint[] = [];
    for (let index = 0; index < reply.count; index += 1) {
        values.push(view.getBigUint64(index * 8, true));
    }
    return Object.freeze(values);
}

export function decode_download_queue(reply: PieceReply): readonly DownloadQueueEntry[] | null {
    if (reply.value === 0) {
        if (reply.body.length !== 0) {
            throw new Error("InvalidEngineSnapshot");
        }
        return null;
    }
    const view = new DataView(reply.body.buffer, reply.body.byteOffset, reply.body.byteLength);
    const entries: DownloadQueueEntry[] = [];
    let cursor = 0;
    for (let index = 0; index < reply.count; index += 1) {
        if (cursor + queue_entry_header_bytes > reply.body.length) {
            throw new Error("InvalidEngineSnapshot");
        }
        const piece_index = view.getUint32(cursor, true);
        const blocks_count = view.getUint32(cursor + 4, true);
        cursor += queue_entry_header_bytes;
        if (blocks_count > queue_blocks_max || cursor + blocks_count > reply.body.length) {
            throw new Error("InvalidEngineSnapshot");
        }
        const blocks = Array.from(reply.body.subarray(cursor, cursor + blocks_count), (code) => {
            const state = block_states[code];
            if (state === undefined) {
                throw new Error("InvalidEngineSnapshot");
            }
            return state;
        });
        cursor += blocks_count;
        entries.push(Object.freeze({ blocks: Object.freeze(blocks), piece_index }));
    }
    if (cursor !== reply.body.length) {
        throw new Error("InvalidEngineSnapshot");
    }
    return Object.freeze(entries);
}
