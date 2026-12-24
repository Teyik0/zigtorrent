import type { FilePathMapping } from "./types";

export const file_paths_inner_bytes_max = 1_415_985;
export const file_paths_extension_bytes_max = 40 + 65_536 + 8 * 1024;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
type EncodedEntry = Readonly<{ file_index: number; path: Uint8Array }>;

function invalid_component(value: string): boolean {
    for (const character of value) {
        const code = character.charCodeAt(0);
        if (code < 32 || code === 127 || '\\<>:"|?*'.includes(character)) {
            return true;
        }
    }
    return false;
}

function encode_path(path: string): Uint8Array {
    if (typeof path !== "string" || path.length === 0 || path.length > 4096) {
        throw new TypeError("InvalidPath");
    }
    const bytes = encoder.encode(path);
    if (decoder.decode(bytes) !== path) {
        throw new TypeError("InvalidPath");
    }
    const components = path.split("/");
    if (bytes.length === 0 || bytes.length > 4096 || components.length > 64) {
        throw new RangeError("InvalidPath");
    }
    for (const component of components) {
        if (
            component.length === 0 ||
            component === "." ||
            component === ".." ||
            component.endsWith(".") ||
            component.endsWith(" ") ||
            invalid_component(component) ||
            encoder.encode(component).length > 255
        ) {
            throw new TypeError("InvalidPath");
        }
    }
    return bytes;
}

function collides(first: string, second: string): boolean {
    return first === second || first.startsWith(`${second}/`) || second.startsWith(`${first}/`);
}

function encode_entries(entries: readonly FilePathMapping[]): EncodedEntry[] {
    if (!Array.isArray(entries)) {
        throw new TypeError("InvalidPath");
    }
    const count = entries.length;
    if (!Number.isInteger(count) || count < 0 || count > 1024) {
        throw new TypeError("InvalidPath");
    }
    const indices = new Set<number>();
    const paths: string[] = [];
    const encoded: EncodedEntry[] = [];
    const insensitive =
        typeof process !== "undefined" &&
        (process.platform === "darwin" || process.platform === "win32");
    let length = 0;
    for (let index = 0; index < count; index += 1) {
        const entry = entries[index];
        if (entry === null || typeof entry !== "object") {
            throw new TypeError("InvalidFileIndex");
        }
        const { file_index, path: source } = entry;
        if (
            !Number.isInteger(file_index) ||
            file_index < 0 ||
            file_index >= 65_536 ||
            indices.has(file_index)
        ) {
            throw new TypeError("InvalidFileIndex");
        }
        const bytes = encode_path(source);
        const path = insensitive ? source.normalize("NFC").toLowerCase() : source;
        if (paths.some((previous) => collides(previous, path))) {
            throw new Error("ConflictingPaths");
        }
        paths.push(path);
        indices.add(file_index);
        encoded.push({ file_index, path: bytes });
        length += bytes.length;
        if (length > 65_536) {
            throw new RangeError("PathTooLong");
        }
    }
    return encoded;
}

export function encode_file_paths(
    source: Uint8Array,
    entries?: readonly FilePathMapping[]
): Uint8Array {
    if (entries === undefined) {
        return source;
    }
    const paths = encode_entries(entries);
    if (paths.length === 0) {
        return source;
    }
    if (
        source.length < 40 ||
        source.length > file_paths_inner_bytes_max ||
        source[0] !== 90 ||
        source[1] !== 84 ||
        source[2] !== 69 ||
        source[3] !== 49
    ) {
        throw new Error("InvalidEngineRequest");
    }
    const input = new DataView(source.buffer, source.byteOffset, source.byteLength);
    if (![1, 10, 11, 12, 13, 14, 15, 16, 17, 31].includes(input.getUint32(4, true))) {
        throw new Error("InvalidEngineRequest");
    }
    const length = paths.reduce((total, path) => total + path.path.length + 8, 0);
    const bytes = new Uint8Array(40 + length + source.length);
    bytes.set(encoder.encode("ZTE1"));
    const output = new DataView(bytes.buffer);
    output.setUint32(4, 42, true);
    output.setUint32(12, paths.length, true);
    output.setUint32(16, length, true);
    output.setUint32(20, source.length, true);
    output.setUint32(36, input.getUint32(36, true), true);
    let offset = 40;
    for (const entry of paths) {
        output.setUint32(offset, entry.file_index, true);
        output.setUint32(offset + 4, entry.path.length, true);
        bytes.set(entry.path, offset + 8);
        offset += 8 + entry.path.length;
    }
    bytes.set(source, offset);
    return bytes;
}
