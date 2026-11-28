import { validated_bytes_length } from "./codec";
import {
    bounded_text,
    discovery_flag,
    download_transport_flag,
    dynamic_flag,
    global_timeout,
    storage_admission_flag,
} from "./engine_codec";
import type { StartV2Options } from "./types";
import { encode_v2_auto_seed_command } from "./v2_auto_seed_codec";

export function encode_v2_command(
    session: number,
    options: StartV2Options,
    default_roots?: Uint8Array
): Uint8Array {
    validate_options(options);
    const transport_bits = download_transport_flag(options.transport) * 2;
    const dynamic_bits = dynamic_flag(options.dynamic_selection) * 2;
    const admission_bits =
        storage_admission_flag(options.defer_storage) + discovery_flag(options.keep_discovering);
    const auto_seed = options.seed_after_download;
    if (auto_seed !== undefined) {
        return encode_v2_auto_seed_command(
            session,
            options,
            auto_seed,
            transport_bits + dynamic_bits + admission_bits,
            default_roots
        );
    }
    if (options.tls_root_der !== undefined || options.dht_bootstrap !== undefined) {
        throw new Error("InvalidSeedOptions");
    }
    const { torrent } = options;
    const path = bounded_text(options.output_path, 4096);
    const address = bounded_text(options.peer_address, 128);
    const timeout_ms = global_timeout(options.timeout_ms, 30_000);
    const resume = options.resume_existing;
    const selected = file_selection(options.selected_files);
    if (resume !== undefined && typeof resume !== "boolean") {
        throw new TypeError("InvalidResumeFlag");
    }
    const source_length = validated_bytes_length(torrent, 1024 * 1024);
    if (source_length === 0) {
        throw new Error("InvalidEngineRequest");
    }
    const words_bytes = selected?.words.byteLength ?? 0;
    const bytes = new Uint8Array(
        48 + source_length + path.byteLength + address.byteLength + words_bytes
    );
    const view = new DataView(bytes.buffer);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    view.setUint32(4, 15, true);
    view.setUint32(12, timeout_ms, true);
    view.setUint32(
        24,
        (resume ? 1 : 0) +
            selection_flags(selected) +
            transport_bits +
            dynamic_bits +
            admission_bits,
        true
    );
    if (selected !== undefined) {
        view.setBigUint64(16, selected.mask, true);
        view.setUint32(44, words_bytes / 8, true);
    }
    view.setUint32(28, source_length, true);
    view.setUint32(32, path.byteLength, true);
    view.setUint32(36, session, true);
    view.setUint32(40, address.byteLength, true);
    bytes.set(torrent, 48);
    bytes.set(path, 48 + source_length);
    bytes.set(address, 48 + source_length + path.byteLength);
    if (selected !== undefined) {
        bytes.set(selected.words, 48 + source_length + path.byteLength + address.byteLength);
    }
    return bytes;
}

export const selection_files_max = 4096;
export const selection_words_flag = 64;
const selection_mask_files_max = 64;

export type FileSelection = Readonly<{ mask: bigint; words: Uint8Array }>;

export function file_selection(files: readonly number[] | undefined): FileSelection | undefined {
    if (files === undefined) {
        return;
    }
    if (!Array.isArray(files)) {
        throw new TypeError("InvalidFileIndex");
    }
    const { length } = files;
    if (!Number.isInteger(length) || length < 0 || length > selection_files_max) {
        throw new RangeError("InvalidFileIndex");
    }
    const bitmap = new Uint8Array(selection_files_max / 8);
    let index_max = -1;
    for (let index = 0; index < length; index += 1) {
        const file: unknown = files[index];
        if (
            typeof file !== "number" ||
            !Number.isInteger(file) ||
            file < 0 ||
            file >= selection_files_max
        ) {
            throw new RangeError("InvalidFileIndex");
        }
        const byte_index = Math.floor(file / 8);
        const bit = 2 ** (file % 8);
        const byte = bitmap[byte_index] ?? 0;
        if (Math.floor(byte / bit) % 2 === 0) {
            bitmap[byte_index] = byte + bit;
        }
        index_max = Math.max(index_max, file);
    }
    if (index_max < selection_mask_files_max) {
        const mask = new DataView(bitmap.buffer).getBigUint64(0, true);
        return { mask, words: new Uint8Array(0) };
    }
    const words_count = Math.floor(index_max / 64) + 1;
    return { mask: 0n, words: bitmap.slice(0, words_count * 8) };
}

export function selection_flags(selection: FileSelection | undefined): number {
    if (selection === undefined) {
        return 0;
    }
    return selection.words.byteLength === 0 ? 2 : 2 + selection_words_flag;
}

function validate_options(options: unknown): void {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidEngineRequest");
    }
}
