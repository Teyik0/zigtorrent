import { validate_bytes } from "./codec";
import { bounded_text } from "./engine_codec";
import { mutable_source_link } from "./magnet_link";
import type {
    DhtGetItemOptions,
    DhtItem,
    DhtPublishMutableTorrentOptions,
    DhtPutItemOptions,
    DhtPutResult,
    DhtRequestOptions,
    DhtResolveMutableTorrentOptions,
    DhtSampleOptions,
    DhtSamples,
    DhtScrapeEstimate,
    DhtScrapeOptions,
    MutableTorrentPublication,
    MutableTorrentResolution,
} from "./types";

export const dht_operation_start = 55;
export const dht_operation_poll = 56;
export const dht_operation_release = 57;
const fixed_bytes = 184;
const result_bytes = 136;
const value_bytes_max = 1000;
const salt_bytes_max = 64;
const infohashes_max = 1024;
const queries_max = 64;
const timeout_ms_max = 60_000;
const kinds = [
    "get_item",
    "put_item",
    "scrape",
    "sample_infohashes",
    "resolve_mutable_torrent",
    "publish_mutable_torrent",
] as const;
const mutable_updates = ["changed", "republished", "unchanged"] as const;
const phases = ["running", "complete", "released"] as const;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const hex_pattern = /^[0-9a-fA-F]{40}$/u;

export type DhtOperationKind = (typeof kinds)[number];

export type DhtOperationOutcome =
    | Readonly<{ kind: "get_item"; item: DhtItem }>
    | Readonly<{ kind: "put_item"; put: DhtPutResult }>
    | Readonly<{ kind: "scrape"; estimate: DhtScrapeEstimate }>
    | Readonly<{ kind: "sample_infohashes"; samples: DhtSamples }>
    | Readonly<{ kind: "resolve_mutable_torrent"; resolution: MutableTorrentResolution }>
    | Readonly<{ kind: "publish_mutable_torrent"; publication: MutableTorrentPublication }>;

export type DhtOperationStatus = Readonly<{
    session_id: number;
    job_id: number;
    phase: (typeof phases)[number];
    outcome: DhtOperationOutcome | null;
}>;

export type DhtOperationRequest =
    | Readonly<{ kind: "get_item"; options: DhtGetItemOptions }>
    | Readonly<{ kind: "put_item"; options: DhtPutItemOptions }>
    | Readonly<{ kind: "scrape"; options: DhtScrapeOptions }>
    | Readonly<{ kind: "sample_infohashes"; options: DhtSampleOptions }>
    | Readonly<{ kind: "resolve_mutable_torrent"; options: DhtResolveMutableTorrentOptions }>
    | Readonly<{ kind: "publish_mutable_torrent"; options: DhtPublishMutableTorrentOptions }>;

type Fields = {
    flags: number;
    target?: Uint8Array;
    first?: bigint;
    second?: bigint;
    key?: Uint8Array;
    signature?: Uint8Array;
    queries: number;
    salt: Uint8Array;
    value: Uint8Array;
};

function validate_session(session_id: number): void {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
}

function options_object(options: unknown): void {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidDhtOperation");
    }
}

function hash(value: unknown): Uint8Array {
    if (typeof value !== "string" || !hex_pattern.test(value)) {
        throw new TypeError("InvalidDhtOperation");
    }
    return Uint8Array.from({ length: 20 }, (_, index) =>
        Number.parseInt(value.slice(index * 2, index * 2 + 2), 16)
    );
}

function bytes_field(value: unknown, minimum: number, maximum: number): Uint8Array {
    if (
        !(value instanceof Uint8Array) ||
        value.byteLength < minimum ||
        value.byteLength > maximum
    ) {
        throw new TypeError("InvalidDhtOperation");
    }
    return new Uint8Array(value);
}

function sequence(value: unknown): bigint {
    if (typeof value !== "bigint" || value < 0n || value > 0x7f_ff_ff_ff_ff_ff_ff_ffn) {
        throw new TypeError("DhtItemSequenceInvalid");
    }
    return value;
}

function timing(options: DhtRequestOptions): readonly [number, number, Uint8Array] {
    const timeout = options.timeout_ms ?? 10_000;
    const query = options.query_timeout_ms ?? Math.min(1000, timeout);
    if (
        !Number.isInteger(timeout) ||
        timeout < 1 ||
        timeout > timeout_ms_max ||
        !Number.isInteger(query) ||
        query < 1 ||
        query > timeout
    ) {
        throw new RangeError("InvalidTimeout");
    }
    const bootstrap =
        options.bootstrap === undefined ? new Uint8Array() : bounded_text(options.bootstrap, 128);
    return [timeout, query, bootstrap];
}

function get_fields(options: DhtGetItemOptions): Fields {
    const mutable = options.mutable ?? false;
    if (typeof mutable !== "boolean") {
        throw new TypeError("InvalidDhtOperation");
    }
    const salt = options.salt === undefined ? new Uint8Array() : bytes_field(options.salt, 0, 64);
    if (!mutable && (salt.byteLength !== 0 || options.seq_min !== undefined)) {
        throw new TypeError("DhtItemKindMismatch");
    }
    const has_seq = options.seq_min !== undefined;
    return {
        first: has_seq ? sequence(options.seq_min) : undefined,
        flags: (mutable ? 1 : 0) + (has_seq ? 2 : 0),
        queries: 0,
        salt,
        target: hash(options.target),
        value: new Uint8Array(),
    };
}

function put_fields(options: DhtPutItemOptions): Fields {
    const value = bytes_field(options.value, 1, value_bytes_max);
    const { signing } = options;
    if (signing === undefined) {
        return { flags: 0, queries: 0, salt: new Uint8Array(), value };
    }
    options_object(signing);
    const has_cas = signing.cas !== undefined;
    return {
        first: sequence(signing.seq),
        flags: 4 + (has_cas ? 8 : 0),
        key: bytes_field(signing.key, 32, 32),
        queries: 0,
        salt:
            signing.salt === undefined
                ? new Uint8Array()
                : bytes_field(signing.salt, 0, salt_bytes_max),
        second: has_cas ? sequence(signing.cas) : undefined,
        signature: bytes_field(signing.signature, 64, 64),
        value,
    };
}

function sample_fields(options: DhtSampleOptions): Fields {
    const queries = options.queries_max ?? queries_max;
    const reset = options.reset ?? false;
    if (!Number.isInteger(queries) || queries < 1 || queries > queries_max) {
        throw new RangeError("InvalidDhtCrawl");
    }
    if (typeof reset !== "boolean") {
        throw new TypeError("InvalidDhtOperation");
    }
    return {
        flags: reset ? 16 : 0,
        queries,
        salt: new Uint8Array(),
        target: hash(options.target),
        value: new Uint8Array(),
    };
}

function mutable_fields(options: DhtResolveMutableTorrentOptions): Fields {
    const value = encoder.encode(mutable_source_link(options.uri));
    if (value.byteLength > value_bytes_max) {
        throw new RangeError("InputTooLarge");
    }
    const { known } = options;
    if (known === undefined) {
        return { flags: 0, queries: 0, salt: new Uint8Array(), value };
    }
    options_object(known);
    return {
        first: sequence(known.seq),
        flags: 2,
        queries: 0,
        salt: new Uint8Array(),
        target: hash(known.info_hash),
        value,
    };
}

function publish_fields(options: DhtPublishMutableTorrentOptions): Fields {
    const has_seq = options.seq !== undefined;
    const has_cas = options.cas !== undefined;
    return {
        first: has_seq ? sequence(options.seq) : undefined,
        flags: (has_seq ? 2 : 0) + (has_cas ? 8 : 0),
        key: bytes_field(options.seed, 32, 32),
        queries: 0,
        salt:
            options.salt === undefined
                ? new Uint8Array()
                : bytes_field(options.salt, 0, salt_bytes_max),
        second: has_cas ? sequence(options.cas) : undefined,
        target: hash(options.info_hash),
        value: new Uint8Array(),
    };
}

function fields_for(request: DhtOperationRequest): Fields {
    options_object(request.options);
    switch (request.kind) {
        case "get_item":
            return get_fields(request.options);
        case "put_item":
            return put_fields(request.options);
        case "scrape":
            return {
                flags: 0,
                queries: 0,
                salt: new Uint8Array(),
                target: hash(request.options.info_hash),
                value: new Uint8Array(),
            };
        case "sample_infohashes":
            return sample_fields(request.options);
        case "resolve_mutable_torrent":
            return mutable_fields(request.options);
        case "publish_mutable_torrent":
            return publish_fields(request.options);
        default:
            throw new TypeError("InvalidDhtOperation");
    }
}

export function encode_dht_operation_start(
    session_id: number,
    request: DhtOperationRequest
): Uint8Array {
    validate_session(session_id);
    const fields = fields_for(request);
    const [timeout, query, bootstrap] = timing(request.options);
    const bytes = new Uint8Array(
        fixed_bytes + bootstrap.byteLength + fields.salt.byteLength + fields.value.byteLength
    );
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, dht_operation_start, true);
    view.setUint32(12, kinds.indexOf(request.kind) + 1, true);
    view.setUint32(16, timeout, true);
    view.setUint32(20, query, true);
    view.setUint32(24, fields.flags, true);
    view.setUint32(28, bootstrap.byteLength, true);
    view.setUint32(32, fields.value.byteLength, true);
    view.setUint32(36, session_id, true);
    if (fields.target) {
        bytes.set(fields.target, 40);
    }
    view.setBigInt64(60, fields.first ?? 0n, true);
    view.setBigInt64(68, fields.second ?? 0n, true);
    bytes.set(fields.key ?? new Uint8Array(), 76);
    bytes.set(fields.signature ?? new Uint8Array(), 108);
    view.setUint32(172, fields.queries, true);
    view.setUint32(176, fields.salt.byteLength, true);
    bytes.set(bootstrap, fixed_bytes);
    bytes.set(fields.salt, fixed_bytes + bootstrap.byteLength);
    bytes.set(fields.value, fixed_bytes + bootstrap.byteLength + fields.salt.byteLength);
    return bytes;
}

export function encode_dht_operation_command(
    operation: typeof dht_operation_poll | typeof dht_operation_release,
    session_id: number,
    job_id: number
): Uint8Array {
    validate_session(session_id);
    if (operation !== dht_operation_poll && operation !== dht_operation_release) {
        throw new Error("InvalidEngineOperation");
    }
    if (!Number.isInteger(job_id) || job_id < 1 || job_id > 0xff_ff_ff_fe) {
        throw new RangeError("InvalidDhtOperation");
    }
    const bytes = new Uint8Array(40);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, operation, true);
    view.setUint32(8, job_id, true);
    view.setUint32(36, session_id, true);
    return bytes;
}

function hex(bytes: Uint8Array): string {
    return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function decode_item(bytes: Uint8Array, view: DataView, payload: Uint8Array): DhtItem {
    const flags = view.getUint32(20, true);
    if (![0, 1, 6, 7].includes(flags)) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    const signed = flags >= 6;
    return Object.freeze({
        key: signed ? hex(bytes.subarray(32, 64)) : null,
        seq: flags % 2 === 1 ? view.getBigInt64(24, true) : null,
        signature: signed ? hex(bytes.subarray(64, 128)) : null,
        value: new Uint8Array(payload),
    });
}

function decode_put(view: DataView, payload: Uint8Array): DhtPutResult {
    const flags = view.getUint32(20, true);
    const attempted = view.getUint32(24, true);
    const acknowledged = view.getUint32(28, true);
    const rejected = view.getUint32(32, true);
    const code = view.getUint32(36, true);
    if (
        payload.byteLength !== 0 ||
        (flags !== 0 && flags !== 16) ||
        (flags === 0 && code !== 0) ||
        acknowledged + rejected > attempted ||
        attempted > 8
    ) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    return Object.freeze({ acknowledged, attempted, failure_code: flags ? code : null, rejected });
}

function decode_scrape(view: DataView, payload: Uint8Array): DhtScrapeEstimate {
    const seeds = view.getFloat64(24, true);
    const peers = view.getFloat64(32, true);
    if (
        payload.byteLength !== 0 ||
        view.getUint32(20, true) !== 0 ||
        !(Number.isFinite(seeds) && Number.isFinite(peers)) ||
        seeds < 0 ||
        peers < 0
    ) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    return Object.freeze({ peers, responders: view.getUint32(40, true), seeds });
}

function decode_samples(view: DataView, payload: Uint8Array): DhtSamples {
    const flags = view.getUint32(20, true);
    const count = view.getUint32(24, true);
    if (
        (flags !== 0 && flags !== 8) ||
        count > infohashes_max ||
        payload.byteLength !== count * 20
    ) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    const infohashes = Object.freeze(
        Array.from({ length: count }, (_, index) =>
            hex(payload.subarray(index * 20, index * 20 + 20))
        )
    );
    return Object.freeze({
        full: flags === 8,
        infohashes,
        queried: view.getUint32(28, true),
        responded: view.getUint32(32, true),
        skipped: view.getUint32(36, true),
    });
}

function decode_resolution(
    bytes: Uint8Array,
    view: DataView,
    payload: Uint8Array
): MutableTorrentResolution {
    const update = mutable_updates[view.getUint32(20, true) - 1];
    const seq = view.getBigInt64(24, true);
    if (
        update === undefined ||
        payload.byteLength !== 0 ||
        seq < 0n ||
        bytes.subarray(52, 128).some((byte) => byte !== 0)
    ) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    return Object.freeze({ info_hash: hex(bytes.subarray(32, 52)), seq, update });
}

function decode_publication(
    bytes: Uint8Array,
    view: DataView,
    payload: Uint8Array
): MutableTorrentPublication {
    const put = decode_put(view, payload);
    const seq = view.getBigInt64(40, true);
    if (seq < 0n || bytes.subarray(100, 128).some((byte) => byte !== 0)) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    const key = hex(bytes.subarray(68, 100));
    return Object.freeze({
        info_hash: hex(bytes.subarray(48, 68)),
        key,
        put,
        seq,
        uri: `magnet:?xs=urn:btpk:${key}`,
    });
}

function decode_outcome(
    kind: DhtOperationKind,
    bytes: Uint8Array,
    view: DataView,
    payload: Uint8Array
): DhtOperationOutcome {
    switch (kind) {
        case "get_item":
            return Object.freeze({ item: decode_item(bytes, view, payload), kind });
        case "put_item":
            return Object.freeze({ kind, put: decode_put(view, payload) });
        case "scrape":
            return Object.freeze({ estimate: decode_scrape(view, payload), kind });
        case "resolve_mutable_torrent":
            return Object.freeze({ kind, resolution: decode_resolution(bytes, view, payload) });
        case "publish_mutable_torrent":
            return Object.freeze({ kind, publication: decode_publication(bytes, view, payload) });
        default:
            return Object.freeze({ kind, samples: decode_samples(view, payload) });
    }
}

export function decode_dht_operation_status(bytes: Uint8Array): DhtOperationStatus {
    validate_bytes(bytes, result_bytes + infohashes_max * 20);
    if (bytes.byteLength < result_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTQ1") {
        throw new Error("InvalidEngineHeader");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    const job_id = view.getUint32(8, true);
    const phase = phases[view.getUint32(12, true)];
    const kind_code = view.getUint32(16, true);
    const length = view.getUint32(128, true);
    if (
        session_id === 0 ||
        job_id === 0 ||
        !phase ||
        bytes.byteLength !== result_bytes + length ||
        view.getUint32(132, true) !== 0 ||
        (phase === "complete") !== (kind_code !== 0) ||
        kind_code > kinds.length
    ) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    if (phase !== "complete") {
        if (length !== 0 || bytes.subarray(20, 128).some((byte) => byte !== 0)) {
            throw new Error("InvalidDhtOperationSnapshot");
        }
        return Object.freeze({ job_id, outcome: null, phase, session_id });
    }
    const kind = kinds[kind_code - 1];
    const payload = bytes.subarray(result_bytes);
    if (!kind || (kind === "get_item" && length > value_bytes_max)) {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    const outcome = decode_outcome(kind, bytes, view, payload);
    return Object.freeze({ job_id, outcome, phase, session_id });
}
