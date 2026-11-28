import { CString, dlopen, toArrayBuffer } from "bun:ffi";
import { validated_bytes_length } from "../codec";
import { decode_inspected_metadata } from "../inspector_codec";
import { resolve_native_library } from "../native_path";
import type { Result } from "../result";
import { capture } from "../result";
import type { InspectedTorrentMetadata, Inspector } from "../types";

const libraries = new Map<string, ReturnType<typeof load>>();

function load(path: string) {
    return dlopen(path, {
        zt_error_len: { args: ["u32"], returns: "u32" },
        zt_error_ptr: { args: ["u32"], returns: "ptr" },
        zt_inspect_begin: { args: ["buffer", "buffer_length"], returns: "u32" },
        zt_inspect_empty: { args: [], returns: "u32" },
        zt_inspect_status: { args: ["u32"], returns: "u32" },
        zt_release: { args: ["u32"], returns: "u32" },
        zt_result_len: { args: ["u32"], returns: "u32" },
        zt_result_ptr: { args: ["u32"], returns: "ptr" },
    });
}

export function create_bun_inspector(
    library_path?: string | URL
): Result<Inspector> {
    return capture(() => {
        const path = resolve_native_library(library_path);
        let library = libraries.get(path);
        if (!library) {
            if (libraries.size === 8) {
                throw new Error("QueueFull");
            }
            library = load(path);
            libraries.set(path, library);
        }
        const ffi = library.symbols;
        return Object.freeze({
            inspect(source: Uint8Array): Result<InspectedTorrentMetadata> {
                return capture(() => {
                    const length = validated_bytes_length(source, 1024 * 1024);
                    const lease =
                        length === 0
                            ? ffi.zt_inspect_empty()
                            : ffi.zt_inspect_begin(source, source);
                    if (lease === 0) {
                        throw new Error("EngineBusy");
                    }
                    try {
                        return decode_lease(ffi, lease, source);
                    } finally {
                        ffi.zt_release(lease);
                    }
                });
            },
        });
    });
}

function decode_lease(
    ffi: ReturnType<typeof load>["symbols"],
    lease: number,
    source: Uint8Array
): InspectedTorrentMetadata {
    if (ffi.zt_inspect_status(lease) !== 0) {
        const pointer = ffi.zt_error_ptr(lease);
        const error_length = ffi.zt_error_len(lease);
        throw new Error(
            pointer === null || error_length === 0
                ? "InvalidNativeResult"
                : String(new CString(pointer, 0, error_length))
        );
    }
    const pointer = ffi.zt_result_ptr(lease);
    const result_length = ffi.zt_result_len(lease);
    if (pointer === null || result_length === 0) {
        throw new Error("InvalidNativeResult");
    }
    const bytes = new Uint8Array(toArrayBuffer(pointer, 0, result_length));
    return decode_inspected_metadata(source, bytes);
}
