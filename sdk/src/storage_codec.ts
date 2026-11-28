import { parse_ip } from "./session_controls_codec";
import type {
    MoveStorageFlags,
    MoveStorageReport,
    WebSeedEntry,
    WebSeedKind,
    WebSeedOptions,
} from "./types";

const header_bytes = 40;
const address_bytes = 16;
const text_bytes_max = 2048;
const listing_header_bytes = 24;
const listing_entry_header_bytes = 16;
const web_seeds_max = 32;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const move_flags: readonly MoveStorageFlags[] = [
    "always_replace_files",
    "fail_if_exist",
    "dont_replace",
    "reset_save_path",
    "reset_save_path_unchecked",
];
const kinds: readonly WebSeedKind[] = ["url_list", "http_seed"];
const provenances = ["metainfo", "explicit_user", "magnet"] as const;

export const storage_operations = Object.freeze({
    add_web_seed: 92,
    move_storage: 90,
    remove_web_seed: 93,
    rename_file: 91,
    web_seeds: 94,
});

function validate_id(value: number, error: string): void {
    if (!Number.isInteger(value) || value < 1 || value > 0xff_ff_ff_ff) {
        throw new RangeError(error);
    }
}

function text(value: unknown, error: string): Uint8Array {
    if (typeof value !== "string" || value.length === 0 || value.includes("\0")) {
        throw new TypeError(error);
    }
    const bytes = encoder.encode(value);
    if (bytes.length > text_bytes_max || decoder.decode(bytes) !== value) {
        throw new RangeError(error);
    }
    return bytes;
}

function request(
    operation: number,
    session: number,
    handle: number,
    payload: Uint8Array,
    trailing_bytes = 0
) {
    validate_id(session, "InvalidEngineSession");
    validate_id(handle, "InvalidHandle");
    const bytes = new Uint8Array(header_bytes + payload.length + trailing_bytes);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(16, payload.length, true);
    view.setUint32(36, session, true);
    bytes.set(payload, header_bytes);
    return { bytes, view };
}

function kind_index(kind: unknown): number {
    const index = kinds.indexOf((kind ?? "url_list") as WebSeedKind);
    if (index < 0) {
        throw new TypeError("InvalidWebseedKind");
    }
    return index;
}

export function encode_move_storage(
    session: number,
    handle: number,
    path: string,
    flags: MoveStorageFlags = "always_replace_files"
): Uint8Array {
    const index = move_flags.indexOf(flags);
    if (index < 0) {
        throw new TypeError("InvalidMoveFlags");
    }
    const { bytes, view } = request(90, session, handle, text(path, "InvalidOutputPath"));
    view.setUint32(12, index, true);
    return bytes;
}

export function encode_rename_file(
    session: number,
    handle: number,
    file_index: number,
    name: string
): Uint8Array {
    if (!Number.isInteger(file_index) || file_index < 0 || file_index > 0xff_ff_ff_ff) {
        throw new RangeError("InvalidFileIndex");
    }
    const { bytes, view } = request(91, session, handle, text(name, "InvalidPath"));
    view.setUint32(12, file_index, true);
    return bytes;
}

const port_pattern = /^\d{1,5}$/u;

function parse_address(address: string): { family: 4 | 6; bytes: Uint8Array; port: number } {
    if (typeof address !== "string") {
        throw new TypeError("InvalidWebseedAddress");
    }
    const separator = address.lastIndexOf(":");
    if (separator < 1) {
        throw new TypeError("InvalidWebseedAddress");
    }
    const host = address.slice(0, separator);
    const port_text = address.slice(separator + 1);
    const port = port_pattern.test(port_text) ? Number(port_text) : 0;
    if (port < 1 || port > 65_535) {
        throw new RangeError("InvalidWebseedAddress");
    }
    const bracketed = host.startsWith("[") && host.endsWith("]");
    let parsed: { family: 4 | 6; bytes: Uint8Array };
    try {
        parsed = parse_ip(bracketed ? host.slice(1, -1) : host);
    } catch (cause) {
        throw new TypeError("InvalidWebseedAddress", { cause });
    }
    if ((parsed.family === 6) !== bracketed) {
        throw new TypeError("InvalidWebseedAddress");
    }
    return { ...parsed, port };
}

export function encode_web_seed(
    operation: "add" | "remove",
    session: number,
    handle: number,
    url: string,
    options: WebSeedOptions = {}
): Uint8Array {
    const url_bytes = text(url, "InvalidWebseedSource");
    const kind = kind_index(options.kind);
    if (operation === "remove" || options.address === undefined) {
        if (operation === "remove" && options.address !== undefined) {
            throw new TypeError("InvalidWebseedAddress");
        }
        const { bytes, view } = request(operation === "add" ? 92 : 93, session, handle, url_bytes);
        view.setUint32(12, kind, true);
        return bytes;
    }
    const address = parse_address(options.address);
    const { bytes, view } = request(92, session, handle, url_bytes, address_bytes);
    view.setUint32(12, kind, true);
    view.setUint32(20, address.family, true);
    view.setUint32(24, address.port, true);
    bytes.set(address.bytes, header_bytes + url_bytes.length);
    return bytes;
}

export function encode_web_seeds(session: number, handle: number): Uint8Array {
    const { bytes, view } = request(94, session, handle, new Uint8Array(0));
    view.setUint32(16, 0, true);
    return bytes;
}

function check_magic(bytes: Uint8Array, magic: string, length: number, error: string): DataView {
    if (!(bytes instanceof Uint8Array) || bytes.length < length) {
        throw new Error(error);
    }
    if (decoder.decode(bytes.subarray(0, 4)) !== magic) {
        throw new Error(error);
    }
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

export function decode_move_storage(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    report: MoveStorageReport;
}> {
    const view = check_magic(bytes, "ZTSM", 32, "InvalidStorageResult");
    if (bytes.length !== 32 || view.getUint32(28, true) !== 0) {
        throw new Error("InvalidStorageResult");
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        report: Object.freeze({
            copied_files: view.getUint32(16, true),
            kept_files: view.getUint32(20, true),
            missing_files: view.getUint32(24, true),
            moved_files: view.getUint32(12, true),
        }),
        session_id: view.getUint32(4, true),
    });
}

export function decode_web_seeds(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    added: boolean;
    seeds: readonly WebSeedEntry[];
}> {
    const view = check_magic(bytes, "ZTWL", listing_header_bytes, "InvalidWebseedListing");
    const count = view.getUint32(12, true);
    const added = view.getUint32(16, true);
    if (count > web_seeds_max || added > 1 || view.getUint32(20, true) !== 0) {
        throw new Error("InvalidWebseedListing");
    }
    const seeds: WebSeedEntry[] = [];
    let cursor = listing_header_bytes;
    for (let index = 0; index < count; index += 1) {
        if (cursor + listing_entry_header_bytes > bytes.length) {
            throw new Error("InvalidWebseedListing");
        }
        const kind = kinds[view.getUint32(cursor, true)];
        const provenance = provenances[view.getUint32(cursor + 4, true)];
        const resolved = view.getUint32(cursor + 8, true);
        const length = view.getUint32(cursor + 12, true);
        const start = cursor + listing_entry_header_bytes;
        if (
            kind === undefined ||
            provenance === undefined ||
            resolved > 1 ||
            length === 0 ||
            length > text_bytes_max ||
            start + length > bytes.length
        ) {
            throw new Error("InvalidWebseedListing");
        }
        seeds.push(
            Object.freeze({
                kind,
                provenance,
                resolved: resolved === 1,
                url: decoder.decode(bytes.subarray(start, start + length)),
            })
        );
        cursor = start + length;
    }
    if (cursor !== bytes.length) {
        throw new Error("InvalidWebseedListing");
    }
    return Object.freeze({
        added: added === 1,
        handle: view.getUint32(8, true),
        seeds: Object.freeze(seeds),
        session_id: view.getUint32(4, true),
    });
}
