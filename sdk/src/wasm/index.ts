import { decode_metadata, decode_text, validate_source } from "../codec";
import type { Result } from "../result";
import { capture, capture_async } from "../result";
import type { Inspector, TorrentMetadata } from "../types";

export { browser_transfer_capabilities } from "./browser_capabilities";
export { create_wasm_download } from "./browser_download";
export { create_wasm_verified_reader } from "./browser_reader";
export type { BrowserReaderOptions, BrowserVerifiedReader } from "./browser_reader_types";
export type {
    BrowserSeed,
    BrowserSeedOptions,
    BrowserSeedSnapshot,
    BrowserSeedStorage,
} from "./browser_seed_types";
export type {
    BrowserDownload,
    BrowserDownloadOptions,
    BrowserDownloadSnapshot,
    BrowserIceServer,
    BrowserStorage,
    WebTorrentDownloadOptions,
    WebTorrentMagnetDownloadOptions,
} from "./browser_types";
export { create_webtorrent_download } from "./webtorrent_download";
export { create_webtorrent_magnet_download } from "./webtorrent_magnet";
export { create_webtorrent_seed } from "./webtorrent_seed";

type WasmExports = WebAssembly.Exports & {
    memory: WebAssembly.Memory;
    zt_input_ptr(): number;
    zt_input_capacity(): number;
    zt_inspect(length: number): number;
    zt_result_ptr(): number;
    zt_result_len(): number;
    zt_error_ptr(): number;
    zt_error_len(): number;
};

function checked_exports(exports: WebAssembly.Exports): WasmExports {
    if (!(exports.memory instanceof WebAssembly.Memory)) {
        throw new Error("MissingWasmMemory");
    }
    for (const name of [
        "zt_input_ptr",
        "zt_input_capacity",
        "zt_inspect",
        "zt_result_ptr",
        "zt_result_len",
        "zt_error_ptr",
        "zt_error_len",
    ]) {
        if (typeof exports[name] !== "function") {
            throw new Error("InvalidWasmExports");
        }
    }
    return exports as WasmExports;
}

export function create_wasm_inspector(binary: BufferSource): Promise<Result<Inspector>> {
    return capture_async(async () => {
        const module = await WebAssembly.compile(binary);
        const instance = await WebAssembly.instantiate(module, {});
        const exports = checked_exports(instance.exports);
        return Object.freeze({
            inspect(source: Uint8Array): Result<TorrentMetadata> {
                return capture(() => {
                    validate_source(source);
                    if (source.byteLength > exports.zt_input_capacity()) {
                        throw new RangeError("InputTooLarge");
                    }
                    const memory = new Uint8Array(exports.memory.buffer);
                    memory.set(source, exports.zt_input_ptr());
                    if (exports.zt_inspect(source.byteLength) !== 0) {
                        throw new Error(
                            decode_text(
                                memory,
                                exports.zt_error_ptr(),
                                exports.zt_error_ptr() + exports.zt_error_len()
                            )
                        );
                    }
                    const encoded = memory.subarray(
                        exports.zt_result_ptr(),
                        exports.zt_result_ptr() + exports.zt_result_len()
                    );
                    return decode_metadata(source, encoded);
                });
            },
        });
    });
}
