import { encode_auto_seed_command } from "./auto_seed_codec";
import { validate_bytes, validated_bytes_length } from "./codec";
import { decode_dht, disabled_dht } from "./dht_snapshot";
import { file_paths_extension_bytes_max, file_paths_inner_bytes_max } from "./file_paths_codec";
import type { SdkError } from "./result";
import { native_error } from "./result";
import { decode_seed_fields, legacy_seed_fields } from "./seed_snapshot";
import { control_request_bytes_max, extension_overhead_bytes } from "./session_controls_codec";
import { tls_root_bytes, tls_root_bytes_max } from "./tls_codec";
import { encode_import_command } from "./torrent_codec";
import { decode_tracker, disabled_tracker } from "./tracker_snapshot";
import type { DownloadOptions, EngineCapacity, TransferSnapshot } from "./types";
import { webseed_extension_bytes_max } from "./webseeds_codec";

const encoder = new TextEncoder();
export const transfers_capacity_max = 4096;
const transfers_default = 2;
export const creation_jobs_max = 16;
export const seed_peers_capacity_max = 255;
export const download_peers_capacity_max = 255;
export const download_peers_default = 32;
const decoder = new TextDecoder("utf-8", { fatal: true });
const states = ["empty", "running", "paused", "complete", "failed"] as const;
const phases = ["resolving", "verifying", "transferring", "flushing", "complete"] as const;
const seed_phases = [...phases, "seeding"] as const;

export const engine_legacy_request_bytes_max = file_paths_inner_bytes_max;
export const engine_base_request_bytes_max =
    engine_legacy_request_bytes_max + file_paths_extension_bytes_max + webseed_extension_bytes_max;
export const engine_request_bytes_max = Math.max(
    engine_base_request_bytes_max + extension_overhead_bytes,
    control_request_bytes_max
);

export type EngineResult = Readonly<{ session_id: number; snapshot: TransferSnapshot }>;
export type EngineCommand = <T>(
    source: Uint8Array,
    decode: (bytes: Uint8Array) => T
) => T | Promise<T>;

export function bounded_text(value: string, bytes_max: number): Uint8Array {
    if (typeof value !== "string" || value.length === 0 || value.includes("\0")) {
        throw new TypeError("InvalidEngineText");
    }
    if (value.length > bytes_max) {
        throw new RangeError("InputTooLarge");
    }
    const bytes = encoder.encode(value);
    if (bytes.byteLength > bytes_max) {
        throw new RangeError("InputTooLarge");
    }
    if (decoder.decode(bytes) !== value) {
        throw new TypeError("InvalidEngineText");
    }
    return bytes;
}

export function timeout(value: number | undefined, fallback: number): number {
    const result = value ?? fallback;
    if (!Number.isInteger(result) || result < 1 || result > 60_000) {
        throw new RangeError("InvalidTimeout");
    }
    return result;
}

export function global_timeout(value: number | undefined, fallback: number): number {
    const result = value ?? fallback;
    if (!Number.isInteger(result) || result < 1 || result > 4_294_967_295) {
        throw new RangeError("InvalidTimeout");
    }
    return result;
}

export function transport_flag(value: unknown): number {
    if (value === undefined || value === "tcp") {
        return 0;
    }
    if (value === "utp") {
        return 2;
    }
    throw new TypeError("InvalidTransport");
}

export function download_transport_flag(value: unknown): number {
    return value === "auto" ? 64 : transport_flag(value);
}

function resume_flag(value: unknown): number {
    if (value !== undefined && typeof value !== "boolean") {
        throw new TypeError("InvalidResumeFlag");
    }
    return value ? 1 : 0;
}

export function storage_admission_flag(value: unknown): number {
    if (value === undefined || value === false) {
        return 0;
    }
    if (value === true) {
        return 16;
    }
    throw new TypeError("InvalidEngineRequest");
}

export function discovery_flag(value: unknown): number {
    if (value === undefined || value === false) {
        return 0;
    }
    if (value === true) {
        return 32;
    }
    throw new TypeError("InvalidEngineRequest");
}

export function dynamic_flag(value: unknown): number {
    if (value !== undefined && typeof value !== "boolean") {
        throw new TypeError("InvalidFilePriority");
    }
    return value ? 4 : 0;
}

function seed_peers_field(options: EngineCapacity): number {
    const legacy = capacity_field(options.connections_limit, 1, seed_peers_capacity_max);
    const peers = capacity_field(options.seed_peers_max, 1, seed_peers_capacity_max);
    if (legacy !== 0 && peers !== 0 && legacy !== peers) {
        throw new RangeError("InvalidEngineRequest");
    }
    return peers === 0 ? legacy : peers;
}

function download_peers_field(options: EngineCapacity, v2_peers: number): number {
    const explicit = capacity_field(options.download_peers_max, 1, download_peers_capacity_max);
    if (explicit !== 0 && v2_peers > explicit) {
        throw new RangeError("InvalidEngineRequest");
    }
    if (explicit !== 0) {
        return explicit;
    }
    return v2_peers > download_peers_default ? v2_peers : 0;
}

function capacity_field(value: unknown, minimum: number, maximum: number): number {
    if (value === undefined) {
        return 0;
    }
    if (
        typeof value !== "number" ||
        !Number.isInteger(value) ||
        value < minimum ||
        value > maximum
    ) {
        throw new RangeError("InvalidEngineRequest");
    }
    return value;
}

const dht_autostart_bytes_max = 64;

function dht_autostart_bytes(value: unknown): Uint8Array {
    if (value === undefined) {
        return new Uint8Array();
    }
    if (typeof value !== "string") {
        throw new TypeError("InvalidEngineRequest");
    }
    const bytes = encoder.encode(value);
    if (bytes.length === 0 || bytes.length > dht_autostart_bytes_max) {
        throw new RangeError("InvalidEngineRequest");
    }
    return bytes;
}

const capacity_autostart_off_bit = 0x80_00_00_00;

function network_autostart_bit(value: unknown): number {
    if (value === undefined || value === true) {
        return 0;
    }
    if (value !== false) {
        throw new TypeError("InvalidEngineRequest");
    }
    return capacity_autostart_off_bit;
}

export const piece_deadlines_capacity_max = 4096;

function validate_capacity(options: unknown): void {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidEngineRequest");
    }
}

export function encode_engine_open(capacity?: number | EngineCapacity): Uint8Array {
    if (capacity === undefined) {
        return encode_command(0);
    }
    const options: EngineCapacity =
        typeof capacity === "number" ? { transfers_limit: capacity } : capacity;
    validate_capacity(options);
    const autostart = dht_autostart_bytes(options.dht_autostart);
    const bytes = new Uint8Array(autostart.length === 0 ? 40 : 44 + autostart.length);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 41, true);
    if (autostart.length !== 0) {
        view.setUint32(40, autostart.length, true);
        bytes.set(autostart, 44);
    }
    const transfers = capacity_field(options.transfers_max, 1, transfers_capacity_max);
    const limit = capacity_field(options.transfers_limit, 1, transfers_capacity_max);
    const slots = capacity_field(options.transfers_capacity, 1, transfers_capacity_max);
    const loaded = limit === 0 ? transfers : limit;
    view.setUint32(12, loaded === 0 ? transfers_default : loaded, true);
    view.setUint32(16, capacity_field(options.files_capacity, 1, 65_536), true);
    view.setUint32(
        20,
        capacity_field(options.file_pool_size, 1, 4096) +
            capacity_field(options.piece_deadlines_max, 1, piece_deadlines_capacity_max) * 65_536,
        true
    );
    view.setUint32(24, Math.max(slots, transfers), true);
    view.setUint32(28, capacity_field(options.pieces_capacity, 1, 2_097_152), true);
    view.setUint32(
        36,
        capacity_field(options.active_transfers_max, 1, transfers_capacity_max),
        true
    );
    const connections = seed_peers_field(options);
    const peers = capacity_field(options.v2_peers_max, 1, download_peers_capacity_max);
    const download_peers = download_peers_field(options, peers);
    const creation_jobs = capacity_field(options.creation_jobs, 1, creation_jobs_max);
    view.setUint32(
        32,
        connections + peers * 256 + creation_jobs * 65_536 + download_peers * 16_777_216,
        true
    );
    const metadata = capacity_field(options.max_metadata_size, 16_384, 33_554_432);
    view.setUint32(8, metadata + network_autostart_bit(options.network_autostart), true);
    return bytes;
}

export function encode_command(
    opcode: number,
    session_id = 0,
    handle = 0,
    options?: DownloadOptions,
    default_roots?: Uint8Array
): Uint8Array {
    const torrent = options?.torrent;
    if (torrent !== undefined) {
        if (opcode !== 1 || !options || handle !== 0) {
            throw new Error("InvalidEngineOperation");
        }
        return encode_import_command(session_id, options, torrent, default_roots);
    }
    const bytes = encode_legacy_command(
        opcode,
        session_id,
        handle,
        options,
        opcode === 1 ? default_roots : undefined
    );
    if (opcode === 29 || opcode === 30 || opcode === 32 || opcode === 33) {
        bytes.fill(0, 12, 36);
    }
    return bytes;
}

function encode_legacy_command(
    opcode: number,
    session_id = 0,
    handle = 0,
    options?: DownloadOptions,
    default_roots?: Uint8Array
): Uint8Array {
    const transport = options?.transport;
    const transport_bits = download_transport_flag(transport);
    const start_flags =
        dynamic_flag(options?.dynamic_selection) +
        storage_admission_flag(options?.defer_storage) +
        discovery_flag(options?.keep_discovering);
    if (opcode !== 1 && (start_flags !== 0 || transport !== undefined)) {
        throw new Error("InvalidEngineOperation");
    }
    const auto_seed = options?.seed_after_download;
    if (auto_seed !== undefined) {
        if (opcode !== 1 || !options) {
            throw new Error("InvalidEngineOperation");
        }
        return encode_auto_seed_command(
            session_id,
            options,
            auto_seed,
            transport_bits + start_flags,
            default_roots
        );
    }
    const uri = options ? bounded_text(options.magnet, 65_536) : new Uint8Array(0);
    const path = options ? bounded_text(options.output_path, 4096) : new Uint8Array(0);
    const bootstrap_value = options?.dht_bootstrap;
    const root_value = options?.tls_root_der;
    const resume_existing = options?.resume_existing;
    const bootstrap =
        bootstrap_value === undefined ? new Uint8Array(0) : bounded_text(bootstrap_value, 128);
    if ((bootstrap.byteLength !== 0 || root_value !== undefined) && opcode !== 1) {
        throw new Error("InvalidEngineOperation");
    }
    const { timeout_ms: timeout_value } = options ?? {};
    const timeout_ms = global_timeout(timeout_value, 30_000);
    const peer_timeout_ms = timeout(options?.peer_timeout_ms, 3000);
    const source_timeout_ms = timeout(options?.source_timeout_ms, 3000);
    const root = tls_root_bytes(root_value, default_roots);
    const root_length = validated_bytes_length(root, tls_root_bytes_max);
    const header_bytes = bootstrap.byteLength === 0 && root_length === 0 ? 40 : 48;
    const bytes = new Uint8Array(
        header_bytes + uri.byteLength + path.byteLength + bootstrap.length + root_length
    );
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    const plain_opcode = bootstrap.byteLength === 0 ? opcode : 11;
    view.setUint32(4, root_length === 0 ? plain_opcode : 13, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, timeout_ms, true);
    view.setUint32(16, peer_timeout_ms, true);
    view.setUint32(20, source_timeout_ms, true);
    view.setUint32(24, resume_flag(resume_existing) + transport_bits + start_flags, true);
    view.setUint32(28, uri.byteLength, true);
    view.setUint32(32, path.byteLength, true);
    view.setUint32(36, session_id, true);
    if (header_bytes === 48) {
        view.setUint32(40, bootstrap.byteLength, true);
        view.setUint32(44, root_length, true);
    }
    bytes.set(uri, header_bytes);
    bytes.set(path, header_bytes + uri.byteLength);
    bytes.set(bootstrap, header_bytes + uri.byteLength + path.byteLength);
    bytes.set(root, header_bytes + uri.byteLength + path.byteLength + bootstrap.byteLength);
    return bytes;
}

export function decode_snapshot(bytes: Uint8Array): EngineResult {
    validate_bytes(bytes, 584);
    if (bytes.byteLength < 56) {
        throw new Error("InvalidEngineHeader");
    }
    const magic = decoder.decode(bytes.subarray(0, 4));
    const header_bytes = snapshot_header_bytes(magic);
    const received = magic === "ZTS7" || magic === "ZTS6";
    const tracked = received || magic === "ZTS5" || magic === "ZTS4";
    const numeric = tracked || magic === "ZTS3";
    if (bytes.byteLength < header_bytes) {
        throw new Error("InvalidEngineLength");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const state = states[view.getUint32(12, true)];
    const phase = (magic === "ZTS1" ? phases : seed_phases)[view.getUint32(16, true)];
    const error_len = view.getUint32(48, true);
    if (!(state && phase) || (!numeric && view.getUint32(52, true) !== 0) || error_len > 128) {
        throw new Error("InvalidEngineSnapshot");
    }
    if (!tracked && bytes.byteLength !== header_bytes + error_len) {
        throw new Error("InvalidEngineLength");
    }
    const total_bytes = view.getBigUint64(24, true);
    const verified_bytes = view.getBigUint64(32, true);
    if (verified_bytes > total_bytes) {
        throw new Error("InvalidEngineCounters");
    }
    const seed_fields = magic === "ZTS1" ? legacy_seed_fields : decode_seed_fields(bytes, view);
    if (phase === "seeding" && seed_fields.mode !== "seed") {
        throw new Error("InvalidEngineSnapshot");
    }
    const message =
        error_len === 0
            ? null
            : decoder.decode(bytes.subarray(header_bytes, header_bytes + error_len));
    const status = numeric ? view.getUint32(52, true) : 1;
    const failure = outcome(state, { message, numeric, status });
    const snapshot: TransferSnapshot = Object.freeze({
        ...seed_fields,
        ...failure,
        ...decode_diagnostics(bytes, view, { error_len, header_bytes, magic }),
        handle: view.getUint32(8, true),
        phase,
        piece_count: view.getUint32(20, true),
        received_bytes: received ? view.getBigUint64(164, true) : null,
        total_bytes,
        verified_bytes,
        written_bytes: view.getBigUint64(40, true),
    });
    return Object.freeze({ session_id: view.getUint32(4, true), snapshot });
}

function decode_diagnostics(
    bytes: Uint8Array,
    view: DataView,
    layout: Readonly<{ magic: string; header_bytes: number; error_len: number }>
): Pick<TransferSnapshot, "dht" | "tracker"> {
    const scrape = layout.magic === "ZTS7";
    const latest = scrape || layout.magic === "ZTS6" || layout.magic === "ZTS5";
    const tracked = latest || layout.magic === "ZTS4";
    return {
        dht: latest ? decode_dht(bytes, view, layout.error_len, layout.header_bytes) : disabled_dht,
        tracker: tracked
            ? decode_tracker(bytes, view, layout.error_len, {
                  header_bytes: layout.header_bytes,
                  scrape,
                  trailing_bytes: latest ? view.getUint32(160, true) : 0,
              })
            : disabled_tracker,
    };
}

function snapshot_header_bytes(magic: string): number {
    switch (magic) {
        case "ZTS1":
            return 56;
        case "ZTS2":
        case "ZTS3":
            return 112;
        case "ZTS4":
            return 136;
        case "ZTS5":
            return 164;
        case "ZTS6":
            return 172;
        case "ZTS7":
            return 200;
        default:
            throw new Error("InvalidEngineHeader");
    }
}

type Outcome =
    | Readonly<{ state: "failed"; error: SdkError }>
    | Readonly<{ state: Exclude<(typeof states)[number], "failed">; error: null }>;

function outcome(
    state: (typeof states)[number],
    options: Readonly<{ message: string | null; status: number; numeric: boolean }>
): Outcome {
    if (
        (state === "failed") !== (options.message !== null) ||
        (options.numeric && (state === "failed") !== (options.status !== 0))
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    if (state === "failed") {
        return { error: native_error(options.status, options.message ?? "NativeFailure"), state };
    }
    return { error: null, state };
}

export function encode_peer_command(
    session_id: number,
    handle: number,
    address: string
): Uint8Array {
    const encoded = bounded_text(address, 128);
    const bytes = new Uint8Array(40 + encoded.byteLength);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 34, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, encoded.byteLength, true);
    view.setUint32(36, session_id, true);
    bytes.set(encoded, 40);
    return bytes;
}
