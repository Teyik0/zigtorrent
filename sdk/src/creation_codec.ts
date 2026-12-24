import { validate_bytes } from "./codec";
import { bounded_text } from "./engine_codec";
import { torrent_bytes_max } from "./torrent_codec";
import { trackers_max } from "./trackers_codec";
import type { CreateTorrentOptions } from "./types";

const versions: readonly (string | undefined)[] = ["v1", "v2", "hybrid"];

export type CreationStatus = Readonly<{
    session_id: number;
    job_id: number;
    phase: "running" | "complete" | "released";
    torrent: Uint8Array<ArrayBuffer> | null;
}>;

function text(value: string | undefined, bytes_max = 4096): Uint8Array {
    return value === undefined || value === "" ? new Uint8Array() : bounded_text(value, bytes_max);
}

function request(operation: number, session: number, job: number, length: number): Uint8Array {
    if (!Number.isInteger(session) || session < 1 || session > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    const bytes = new Uint8Array(length);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, job, true);
    view.setUint32(36, session, true);
    return bytes;
}

function fields(options: CreateTorrentOptions | null | undefined) {
    if (typeof options !== "object" || options === null || Array.isArray(options)) {
        throw new TypeError("InvalidCreationOptions");
    }
    const piece = options.piece_length_bytes;
    if (
        piece !== undefined &&
        (!Number.isInteger(piece) ||
            piece < 16_384 ||
            piece > 4_194_304 ||
            !Number.isInteger(Math.log2(piece)))
    ) {
        throw new RangeError("InvalidPieceLength");
    }
    if (options.private_torrent !== undefined && typeof options.private_torrent !== "boolean") {
        throw new TypeError("InvalidCreationOptions");
    }
    const version = versions.indexOf(options.version ?? "v1");
    if (version < 0) {
        throw new TypeError("InvalidCreationOptions");
    }
    const trackers = options.trackers === undefined ? [] : options.trackers;
    if (!Array.isArray(trackers)) {
        throw new TypeError("InvalidTrackerList");
    }
    const count = trackers.length;
    if (count > trackers_max) {
        throw new RangeError("TooManyTrackers");
    }
    const urls: Uint8Array[] = [];
    for (let index = 0; index < count; index += 1) {
        urls.push(bounded_text(trackers[index] as string, 2048));
    }
    if (options.private_torrent && count === 0) {
        throw new Error("InvalidTrackerList");
    }
    return {
        comment: text(options.comment, 12_288),
        creator: text(options.created_by),
        path: bounded_text(options.path, 4096),
        piece: piece ?? 0,
        private_torrent: options.private_torrent === true,
        urls,
        version,
    };
}

export function encode_creation_start(session: number, options: CreateTorrentOptions): Uint8Array {
    const value = fields(options);
    const url_length = value.urls.reduce((length, url) => length + 8 + url.length, 0);
    const bytes = request(
        38,
        session,
        0,
        40 + value.path.length + value.comment.length + value.creator.length + url_length
    );
    const view = new DataView(bytes.buffer);
    view.setUint32(12, value.piece, true);
    view.setUint32(16, Number(value.private_torrent) + value.version * 2, true);
    view.setUint32(20, value.comment.length, true);
    view.setUint32(24, value.creator.length, true);
    view.setUint32(28, value.path.length, true);
    view.setUint32(32, value.urls.length, true);
    let offset = 40;
    for (const part of [value.path, value.comment, value.creator]) {
        bytes.set(part, offset);
        offset += part.length;
    }
    for (const [tier, url] of value.urls.entries()) {
        view.setUint32(offset, tier, true);
        view.setUint32(offset + 4, url.length, true);
        bytes.set(url, offset + 8);
        offset += 8 + url.length;
    }
    return bytes;
}

export function encode_creation_command(
    operation: 39 | 40,
    session: number,
    job: number
): Uint8Array {
    if (!Number.isInteger(job) || job < 1 || job > 0xff_ff_ff_fe) {
        throw new Error("InvalidCreationJob");
    }
    return request(operation, session, job, 40);
}

export function decode_creation_status(bytes: Uint8Array): CreationStatus {
    validate_bytes(bytes, 24 + torrent_bytes_max);
    if (
        bytes.length < 24 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x43 ||
        bytes[3] !== 0x31
    ) {
        throw new Error("InvalidCreationSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    const job_id = view.getUint32(8, true);
    const phase = view.getUint32(12, true);
    const length = view.getUint32(16, true);
    if (
        session_id === 0 ||
        job_id === 0 ||
        job_id === 0xff_ff_ff_ff ||
        phase > 2 ||
        view.getUint32(20, true) !== 0 ||
        length > torrent_bytes_max ||
        bytes.length !== 24 + length ||
        (phase === 1) !== (length !== 0)
    ) {
        throw new Error("InvalidCreationSnapshot");
    }
    let state: CreationStatus["phase"] = "running";
    if (phase === 1) {
        state = "complete";
    }
    if (phase === 2) {
        state = "released";
    }
    return Object.freeze({
        job_id,
        phase: state,
        session_id,
        torrent: phase === 1 ? new Uint8Array(bytes.subarray(24)) : null,
    });
}
