import { decode_text, validate_bytes, validate_source } from "../codec";
import type { TorrentMetadata } from "../types";
import { BrowserMemory, metadata_from_memory } from "./browser_memory";

type SeedExports = Readonly<{
    memory: WebAssembly.Memory;
    zt_seed_source_ptr(): number;
    zt_seed_source_capacity(): number;
    zt_seed_source_len(): number;
    zt_seed_peer_id_ptr(): number;
    zt_seed_input_ptr(): number;
    zt_seed_input_capacity(): number;
    zt_seed_init(length: number, timeout_ms: number, now_ms: bigint): number;
    zt_seed_begin_peer(now_ms: bigint): number;
    zt_seed_feed(length: number, now_ms: bigint): number;
    zt_seed_tick(now_ms: bigint): number;
    zt_seed_end_input(now_ms: bigint): number;
    zt_seed_end_feed(length: number, now_ms: bigint): number;
    zt_seed_cancel(): number;
    zt_seed_action(): number;
    zt_seed_consumed(): number;
    zt_seed_read_ptr(): number;
    zt_seed_read_len(): number;
    zt_seed_read_offset(): bigint;
    zt_seed_ack_read(accepted: number, now_ms: bigint): number;
    zt_seed_output_ptr(): number;
    zt_seed_output_len(): number;
    zt_seed_ack_output(accepted: number, now_ms: bigint): number;
    zt_seed_total_bytes(): bigint;
    zt_seed_piece_count(): number;
    zt_seed_verified_bytes(): bigint;
    zt_seed_uploaded_bytes(): bigint;
    zt_seed_close_reason(): number;
    zt_seed_metadata_ptr(): number;
    zt_seed_metadata_len(): number;
    zt_seed_error_ptr(): number;
    zt_seed_error_len(): number;
}>;

const functions = [
    "zt_seed_source_ptr",
    "zt_seed_source_capacity",
    "zt_seed_source_len",
    "zt_seed_peer_id_ptr",
    "zt_seed_input_ptr",
    "zt_seed_input_capacity",
    "zt_seed_init",
    "zt_seed_begin_peer",
    "zt_seed_feed",
    "zt_seed_tick",
    "zt_seed_end_input",
    "zt_seed_end_feed",
    "zt_seed_cancel",
    "zt_seed_action",
    "zt_seed_consumed",
    "zt_seed_read_ptr",
    "zt_seed_read_len",
    "zt_seed_read_offset",
    "zt_seed_ack_read",
    "zt_seed_output_ptr",
    "zt_seed_output_len",
    "zt_seed_ack_output",
    "zt_seed_total_bytes",
    "zt_seed_piece_count",
    "zt_seed_verified_bytes",
    "zt_seed_uploaded_bytes",
    "zt_seed_close_reason",
    "zt_seed_metadata_ptr",
    "zt_seed_metadata_len",
    "zt_seed_error_ptr",
    "zt_seed_error_len",
] as const;

function checked_exports(exports: WebAssembly.Exports): SeedExports {
    if (!(exports.memory instanceof WebAssembly.Memory)) {
        throw new Error("MissingWasmMemory");
    }
    for (const name of functions) {
        if (typeof exports[name] !== "function") {
            throw new Error("InvalidWasmExports");
        }
    }
    const checked = exports as SeedExports;
    if (
        checked.zt_seed_source_capacity() !== 1024 * 1024 ||
        checked.zt_seed_input_capacity() !== 65_536
    ) {
        throw new Error("InvalidWasmExports");
    }
    return checked;
}

function validate_inputs(torrent: Uint8Array, peer_id: Uint8Array, timeout_ms: number): void {
    validate_source(torrent);
    validate_bytes(peer_id, 20);
    if (peer_id.byteLength !== 20) {
        throw new Error("InvalidPeerId");
    }
    if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
        throw new RangeError("InvalidTimeout");
    }
}

export class BrowserSeedCore extends BrowserMemory<SeedExports> {
    static async create(
        binary: BufferSource,
        torrent: Uint8Array<ArrayBuffer>,
        peer_id: Uint8Array<ArrayBuffer>,
        timeout_ms: number,
        reader = false
    ): Promise<BrowserSeedCore> {
        validate_inputs(torrent, peer_id, timeout_ms);
        const module = await WebAssembly.compile(binary);
        const instance = await WebAssembly.instantiate(module, {});
        validate_inputs(torrent, peer_id, timeout_ms);
        const exports = checked_exports(instance.exports);
        const core = new BrowserSeedCore(exports);
        core.view(exports.zt_seed_source_ptr(), torrent.byteLength).set(torrent);
        core.view(exports.zt_seed_peer_id_ptr(), 20).set(peer_id);
        const initialize = reader ? instance.exports.zt_reader_init : exports.zt_seed_init;
        if (typeof initialize !== "function") {
            throw new Error("InvalidWasmExports");
        }
        core.check(initialize(torrent.byteLength, timeout_ms, core.now()));
        return core;
    }

    check(status: number): void {
        if (status === 0) {
            return;
        }
        if (status === 2) {
            throw new Error("EngineBusy");
        }
        throw this.error();
    }

    error(): Error {
        const length = this.exports.zt_seed_error_len();
        if (length > 256) {
            throw new Error("InvalidAbiLength");
        }
        const message = this.view(this.exports.zt_seed_error_ptr(), length);
        return new Error(decode_text(message, 0, message.byteLength) || "NativeFailure");
    }

    metadata(): TorrentMetadata {
        const { exports } = this;
        return metadata_from_memory(this, {
            output_length: exports.zt_seed_metadata_len(),
            output_ptr: exports.zt_seed_metadata_ptr(),
            source_length: exports.zt_seed_source_len(),
            source_ptr: exports.zt_seed_source_ptr(),
        });
    }
}
