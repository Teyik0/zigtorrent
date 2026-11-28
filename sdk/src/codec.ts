import type { TorrentFile, TorrentMetadata } from "./types";

export type { Inspector, InspectorOptions, TorrentFile, TorrentMetadata } from "./types";

const detached_getter = Object.getOwnPropertyDescriptor(ArrayBuffer.prototype, "detached")?.get;
const typed_array_prototype = Object.getPrototypeOf(Uint8Array.prototype);
const buffer_getter = Object.getOwnPropertyDescriptor(typed_array_prototype, "buffer")?.get;
const byte_length_getter = Object.getOwnPropertyDescriptor(
    typed_array_prototype,
    "byteLength"
)?.get;
const apply_intrinsic = Reflect.apply;
const DataViewIntrinsic = DataView;
const decoder = new TextDecoder("utf-8", { fatal: true });

export function validate_source(source: Uint8Array): void {
    validate_bytes(source, 1024 * 1024);
}

export function validate_bytes(source: Uint8Array, bytes_max: number): void {
    validated_bytes_length(source, bytes_max);
}

export function validated_bytes_length(source: Uint8Array, bytes_max: number): number {
    if (!(source instanceof Uint8Array && buffer_getter && byte_length_getter)) {
        throw new TypeError("ExpectedUnsharedUint8Array");
    }
    const buffer: unknown = apply_intrinsic(buffer_getter, source, []);
    if (!(buffer instanceof ArrayBuffer)) {
        throw new TypeError("ExpectedUnsharedUint8Array");
    }
    if (detached_getter) {
        if (apply_intrinsic(detached_getter, buffer, [])) {
            throw new TypeError("DetachedArrayBuffer");
        }
    } else {
        try {
            if (new DataViewIntrinsic(buffer, 0, 0).byteLength !== 0) {
                throw new TypeError("DetachedArrayBuffer");
            }
        } catch (error) {
            if (error instanceof TypeError) {
                throw new TypeError("DetachedArrayBuffer", { cause: error });
            }
            throw error;
        }
    }
    const length: number = apply_intrinsic(byte_length_getter, source, []);
    if (length > bytes_max) {
        throw new RangeError("InputTooLarge");
    }
    return length;
}

export function decode_text(source: Uint8Array, start: number, end: number): string {
    if (start > end || end > source.byteLength) {
        throw new Error("InvalidAbiSpan");
    }
    return decoder.decode(source.subarray(start, end));
}

export function decode_metadata(source: Uint8Array, encoded: Uint8Array): TorrentMetadata {
    if (encoded.byteLength < 68 || decoder.decode(encoded.subarray(0, 4)) !== "ZT01") {
        throw new Error("InvalidAbiHeader");
    }
    const view = new DataView(encoded.buffer, encoded.byteOffset, encoded.byteLength);
    const files_count = view.getUint32(4, true);
    const paths_count = view.getUint32(20, true);
    if (
        files_count > 4096 ||
        paths_count > 16_384 ||
        encoded.byteLength !== 68 + files_count * 24 + paths_count * 8
    ) {
        throw new Error("InvalidAbiLength");
    }
    const paths_start = 68 + files_count * 24;
    const paths: string[] = [];
    for (let index = 0; index < paths_count; index += 1) {
        const start = paths_start + index * 8;
        paths.push(
            decode_text(source, view.getUint32(start, true), view.getUint32(start + 4, true))
        );
    }
    const files: TorrentFile[] = [];
    let offset_bytes = 0n;
    for (let index = 0; index < files_count; index += 1) {
        const start = 68 + index * 24;
        const length_bytes = view.getBigUint64(start, true);
        const first = view.getUint32(start + 16, true);
        const count = view.getUint32(start + 20, true);
        if (first + count > paths.length || view.getBigUint64(start + 8, true) !== offset_bytes) {
            throw new Error("InvalidAbiFile");
        }
        files.push(
            Object.freeze({
                length_bytes,
                offset_bytes,
                path: Object.freeze(paths.slice(first, first + count)),
            })
        );
        offset_bytes += length_bytes;
    }
    if (offset_bytes !== view.getBigUint64(24, true)) {
        throw new Error("InvalidAbiTotal");
    }
    return Object.freeze({
        announce: decode_text(source, view.getUint32(60, true), view.getUint32(64, true)),
        files: Object.freeze(files),
        info_hash: Array.from(encoded.subarray(40, 60), (byte) =>
            byte.toString(16).padStart(2, "0")
        ).join(""),
        length_bytes: offset_bytes,
        name: decode_text(source, view.getUint32(12, true), view.getUint32(16, true)),
        piece_count: view.getUint32(8, true),
        piece_length_bytes: view.getBigUint64(32, true),
    });
}

function zero_run(groups: readonly number[]): Readonly<{ start: number; length: number }> {
    let best = { length: 0, start: -1 };
    let start = -1;
    for (let index = 0; index <= groups.length; index += 1) {
        if (index < groups.length && groups[index] === 0) {
            start = start === -1 ? index : start;
            continue;
        }
        if (start !== -1 && index - start > best.length) {
            best = { length: index - start, start };
        }
        start = -1;
    }
    return best.length >= 2 ? best : { length: 0, start: -1 };
}

export function ipv6_text(groups: readonly number[]): string {
    if (groups.length !== 8) {
        throw new RangeError("InvalidIpv6Address");
    }
    const mapped = groups.slice(0, 5).every((group) => group === 0) && groups[5] === 0xff_ff;
    if (mapped) {
        const high = groups[6] ?? 0;
        const low = groups[7] ?? 0;
        const octets = [Math.floor(high / 256), high % 256, Math.floor(low / 256), low % 256];
        return `::ffff:${octets.join(".")}`;
    }
    const run = zero_run(groups);
    const hex = groups.map((group) => group.toString(16));
    if (run.start === -1) {
        return hex.join(":");
    }
    const head = hex.slice(0, run.start).join(":");
    const tail = hex.slice(run.start + run.length).join(":");
    return `${head}::${tail}`;
}

export function ipv6_text_at(view: DataView, offset: number): string {
    return ipv6_text(
        Array.from({ length: 8 }, (_, index) => view.getUint16(offset + index * 2, false))
    );
}
