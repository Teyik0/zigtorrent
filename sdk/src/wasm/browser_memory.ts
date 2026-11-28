import { decode_metadata } from "../codec";
import type { TorrentMetadata } from "../types";

type MemoryExports = Readonly<{ memory: WebAssembly.Memory }>;
type MetadataLocation = Readonly<{
    source_ptr: number;
    source_length: number;
    output_ptr: number;
    output_length: number;
}>;

export function checked_memory(memory: WebAssembly.Memory): ArrayBuffer {
    const { buffer } = memory;
    if (!(buffer instanceof ArrayBuffer) || buffer.byteLength !== 16 * 1024 * 1024) {
        throw new Error("InvalidWasmExports");
    }
    return buffer;
}

export class BrowserMemory<Exports extends MemoryExports> {
    readonly exports: Exports;
    private clock_ms = 0n;

    constructor(exports: Exports) {
        checked_memory(exports.memory);
        this.exports = exports;
    }

    view(pointer: number, length: number): Uint8Array<ArrayBuffer> {
        const buffer = checked_memory(this.exports.memory);
        if (
            !(Number.isSafeInteger(pointer) && Number.isSafeInteger(length)) ||
            pointer < 0 ||
            length < 0 ||
            pointer > buffer.byteLength ||
            length > buffer.byteLength - pointer
        ) {
            throw new Error("InvalidAbiSpan");
        }
        return new Uint8Array(buffer, pointer, length);
    }

    now(): bigint {
        const current = Math.floor(performance.now());
        if (!Number.isSafeInteger(current) || current < 0) {
            throw new RangeError("InvalidTimeout");
        }
        const milliseconds = BigInt(current);
        if (milliseconds > this.clock_ms) {
            this.clock_ms = milliseconds;
        }
        return this.clock_ms;
    }
}

export function metadata_from_memory(
    core: BrowserMemory<MemoryExports>,
    location: MetadataLocation
): TorrentMetadata {
    const { source_ptr, source_length, output_ptr, output_length } = location;
    if (output_length === 0 || source_length === 0) {
        throw new Error("MetadataNotReady");
    }
    if (
        source_length > 1024 * 1024 ||
        output_length < 68 ||
        output_length > 68 + 64 * 24 + 4096 * 8
    ) {
        throw new Error("InvalidAbiLength");
    }
    const encoded = core.view(output_ptr, output_length);
    const header = new DataView(encoded.buffer, encoded.byteOffset, encoded.byteLength);
    if (header.getUint32(4, true) > 64 || header.getUint32(20, true) > 4096) {
        throw new Error("InvalidAbiLength");
    }
    return decode_metadata(core.view(source_ptr, source_length), encoded);
}
