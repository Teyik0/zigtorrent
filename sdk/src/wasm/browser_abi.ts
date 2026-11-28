import { decode_text, validate_bytes, validate_source } from "../codec";
import type { TorrentMetadata } from "../types";
import { BrowserMemory, checked_memory, metadata_from_memory } from "./browser_memory";

const source_bytes_max = 1024 * 1024;
const input_bytes_max = 65_536;

export type BrowserExports = Readonly<{
    memory: WebAssembly.Memory;
    zt_browser_source_ptr(): number;
    zt_browser_source_capacity(): number;
    zt_browser_source_len(): number;
    zt_browser_info_hash_ptr(): number;
    zt_browser_peer_id_ptr(): number;
    zt_browser_input_ptr(): number;
    zt_browser_input_capacity(): number;
    zt_browser_init(length: number, timeout_ms: number, now_ms: bigint): number;
    zt_browser_init_resume(length: number, timeout_ms: number, now_ms: bigint): number;
    zt_browser_init_magnet_resume(length: number, timeout_ms: number, now_ms: bigint): number;
    zt_browser_init_magnet(length: number, timeout_ms: number, now_ms: bigint): number;
    zt_browser_feed(length: number, now_ms: bigint): number;
    zt_browser_tick(now_ms: bigint): number;
    zt_browser_end_input(now_ms: bigint): number;
    zt_browser_cancel(): number;
    zt_browser_action(): number;
    zt_browser_consumed(): number;
    zt_browser_output_ptr(): number;
    zt_browser_output_len(): number;
    zt_browser_piece_ptr(): number;
    zt_browser_piece_len(): number;
    zt_browser_piece_offset(): bigint;
    zt_browser_ack_output(accepted: number, now_ms: bigint): number;
    zt_browser_ack_store(accepted: number, now_ms: bigint): number;
    zt_browser_ack_flush(accepted: number, now_ms: bigint): number;
    zt_browser_ack_metadata(accepted: number, now_ms: bigint): number;
    zt_browser_metadata_ptr(): number;
    zt_browser_metadata_len(): number;
    zt_browser_error_ptr(): number;
    zt_browser_error_len(): number;
    zt_browser_total_bytes(): bigint;
    zt_browser_piece_count(): number;
    zt_browser_private_torrent(): number;
    zt_browser_received_bytes(): bigint;
    zt_browser_verified_bytes(): bigint;
    zt_browser_written_bytes(): bigint;
    zt_browser_resume_ptr(): number;
    zt_browser_resume_len(): number;
    zt_browser_resume_offset(): bigint;
    zt_browser_ack_resume(present: number, now_ms: bigint): number;
    zt_browser_resumed_bytes(): bigint;
}>;

const function_names = [
    "zt_browser_source_ptr",
    "zt_browser_source_capacity",
    "zt_browser_source_len",
    "zt_browser_info_hash_ptr",
    "zt_browser_peer_id_ptr",
    "zt_browser_input_ptr",
    "zt_browser_input_capacity",
    "zt_browser_init",
    "zt_browser_init_magnet",
    "zt_browser_init_resume",
    "zt_browser_init_magnet_resume",
    "zt_browser_feed",
    "zt_browser_tick",
    "zt_browser_end_input",
    "zt_browser_cancel",
    "zt_browser_action",
    "zt_browser_consumed",
    "zt_browser_output_ptr",
    "zt_browser_output_len",
    "zt_browser_piece_ptr",
    "zt_browser_piece_len",
    "zt_browser_piece_offset",
    "zt_browser_ack_output",
    "zt_browser_ack_store",
    "zt_browser_ack_flush",
    "zt_browser_ack_metadata",
    "zt_browser_metadata_ptr",
    "zt_browser_metadata_len",
    "zt_browser_error_ptr",
    "zt_browser_error_len",
    "zt_browser_total_bytes",
    "zt_browser_piece_count",
    "zt_browser_private_torrent",
    "zt_browser_received_bytes",
    "zt_browser_verified_bytes",
    "zt_browser_written_bytes",
    "zt_browser_resume_ptr",
    "zt_browser_resume_len",
    "zt_browser_resume_offset",
    "zt_browser_ack_resume",
    "zt_browser_resumed_bytes",
] as const;

function checked_exports(exports: WebAssembly.Exports): BrowserExports {
    if (!(exports.memory instanceof WebAssembly.Memory)) {
        throw new Error("MissingWasmMemory");
    }
    checked_memory(exports.memory);
    for (const name of function_names) {
        if (typeof exports[name] !== "function") {
            throw new Error("InvalidWasmExports");
        }
    }
    const checked = exports as BrowserExports;
    if (
        checked.zt_browser_source_capacity() !== source_bytes_max ||
        checked.zt_browser_input_capacity() !== input_bytes_max
    ) {
        throw new Error("InvalidWasmExports");
    }
    return checked;
}

function validate_inputs(torrent: Uint8Array, peer_id: Uint8Array, timeout_ms: number): void {
    validate_source(torrent);
    validate_bytes(peer_id, 20);
    if (peer_id.byteLength !== 20) {
        throw new RangeError("InvalidLength");
    }
    if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
        throw new RangeError("InvalidTimeout");
    }
}

export class BrowserCore extends BrowserMemory<BrowserExports> {
    private constructor(exports: BrowserExports) {
        super(exports);
    }

    static create(
        binary: BufferSource,
        torrent: Uint8Array<ArrayBuffer>,
        peer_id: Uint8Array<ArrayBuffer>,
        timeout_ms: number,
        resume_existing = false
    ): Promise<BrowserCore> {
        return BrowserCore.create_session(
            binary,
            torrent,
            peer_id,
            timeout_ms,
            "torrent",
            resume_existing
        );
    }

    static create_magnet(
        binary: BufferSource,
        source: Uint8Array<ArrayBuffer>,
        peer_id: Uint8Array<ArrayBuffer>,
        timeout_ms: number,
        resume_existing = false
    ): Promise<BrowserCore> {
        return BrowserCore.create_session(
            binary,
            source,
            peer_id,
            timeout_ms,
            "magnet",
            resume_existing
        );
    }

    private static async create_session(
        binary: BufferSource,
        torrent: Uint8Array<ArrayBuffer>,
        peer_id: Uint8Array<ArrayBuffer>,
        timeout_ms: number,
        mode: "torrent" | "magnet",
        resume_existing: boolean
    ): Promise<BrowserCore> {
        validate_inputs(torrent, peer_id, timeout_ms);
        const module = await WebAssembly.compile(binary);
        const instance = await WebAssembly.instantiate(module, {});
        validate_inputs(torrent, peer_id, timeout_ms);
        const exports = checked_exports(instance.exports);
        const core = new BrowserCore(exports);
        core.view(exports.zt_browser_source_ptr(), source_bytes_max).set(torrent);
        core.view(exports.zt_browser_peer_id_ptr(), 20).set(peer_id);
        core.view(exports.zt_browser_input_ptr(), input_bytes_max);
        let initialize = resume_existing ? exports.zt_browser_init_resume : exports.zt_browser_init;
        if (mode === "magnet") {
            initialize = resume_existing
                ? exports.zt_browser_init_magnet_resume
                : exports.zt_browser_init_magnet;
        }
        core.check(initialize(torrent.byteLength, timeout_ms, core.now()));
        return core;
    }

    info_hash(): string {
        return Array.from(this.view(this.exports.zt_browser_info_hash_ptr(), 20), (byte) =>
            byte.toString(16).padStart(2, "0")
        ).join("");
    }

    error(): Error {
        const { exports } = this;
        const length = exports.zt_browser_error_len();
        if (length > 256) {
            throw new Error("InvalidAbiLength");
        }
        const bytes = this.view(exports.zt_browser_error_ptr(), length);
        return new Error(decode_text(bytes, 0, bytes.byteLength) || "NativeFailure");
    }

    check(status: number): void {
        if (status === 2) {
            throw new Error("EngineBusy");
        }
        if (status !== 0) {
            throw this.error();
        }
    }

    metadata(): TorrentMetadata {
        const { exports } = this;
        return metadata_from_memory(this, {
            output_length: exports.zt_browser_metadata_len(),
            output_ptr: exports.zt_browser_metadata_ptr(),
            source_length: exports.zt_browser_source_len(),
            source_ptr: exports.zt_browser_source_ptr(),
        });
    }
}
