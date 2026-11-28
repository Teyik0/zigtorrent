import { validate_bytes } from "./codec";
import { file_paths_extension_bytes_max, file_paths_inner_bytes_max } from "./file_paths_codec";
import type { WebseedSource } from "./types";

export const webseed_inner_bytes_max = file_paths_inner_bytes_max + file_paths_extension_bytes_max;
export const webseed_extension_bytes_max = 40 + 32 * (12 + 2048 + 128);
const kinds = ["url_list", "http_seed"] as const;

type Entry = readonly [Uint8Array, Uint8Array, number];

function kind_index(source: WebseedSource): number {
    const index = kinds.indexOf(source.kind ?? "url_list");
    if (index < 0) {
        throw new TypeError("InvalidWebseedKind");
    }
    return index;
}
const address_pattern = /^(?:\d{1,3}(?:\.\d{1,3}){3}|\[[0-9a-fA-F:.]+\]):\d{1,5}$/u;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });

function text(value: string, limit: number): Uint8Array {
    if (
        typeof value !== "string" ||
        value.length === 0 ||
        value.length > limit ||
        value.includes("\0")
    ) {
        throw new TypeError("InvalidWebseedSource");
    }
    const bytes = encoder.encode(value);
    if (bytes.length > limit || decoder.decode(bytes) !== value) {
        throw new RangeError("InvalidWebseedSource");
    }
    return bytes;
}

function address_bytes(address: string | undefined): Uint8Array {
    if (address === undefined) {
        return new Uint8Array(0);
    }
    const bytes = text(address, 128);
    if (!(address_pattern.test(address) && URL.canParse(`http://${address}`))) {
        throw new TypeError("InvalidWebseedAddress");
    }
    const port = Number(address.slice(address.lastIndexOf(":") + 1));
    if (port < 1 || port > 65_535) {
        throw new TypeError("InvalidWebseedAddress");
    }
    return bytes;
}

function entry(source: WebseedSource): Entry {
    const { url, address } = source;
    const kind = kind_index(source);
    const url_bytes = text(url, 2048);
    const parsed = new URL(url);
    if (
        !["http:", "https:"].includes(parsed.protocol) ||
        parsed.username ||
        parsed.password ||
        parsed.search ||
        parsed.hash
    ) {
        throw new TypeError("InvalidWebseedSource");
    }
    return [url_bytes, address_bytes(address), kind];
}

export function encode_webseeds(
    source: Uint8Array,
    sources?: readonly WebseedSource[]
): Uint8Array {
    if (sources === undefined) {
        return source;
    }
    if (!Array.isArray(sources)) {
        throw new TypeError("InvalidWebseedSource");
    }
    const count = sources.length;
    if (!Number.isInteger(count) || count < 0 || count > 32) {
        throw new RangeError("TooManyWebseeds");
    }
    if (count === 0) {
        return source;
    }
    validate_bytes(source, webseed_inner_bytes_max);
    if (source.length < 40 || decoder.decode(source.subarray(0, 4)) !== "ZTE1") {
        throw new TypeError("InvalidEngineRequest");
    }
    const owned = new Uint8Array(source);
    const input = new DataView(owned.buffer);
    if (![15, 17, 31, 42].includes(input.getUint32(4, true))) {
        throw new TypeError("InvalidEngineOperation");
    }
    const entries: Entry[] = [];
    for (let index = 0; index < count; index += 1) {
        entries.push(entry(sources[index]));
    }
    const typed = entries.some(([, , kind]) => kind !== 0);
    const entry_header = typed ? 12 : 8;
    const length = entries.reduce(
        (sum, [url, address]) => sum + entry_header + url.length + address.length,
        0
    );
    const bytes = new Uint8Array(40 + length + owned.length);
    bytes.set(encoder.encode("ZTE1"));
    const output = new DataView(bytes.buffer);
    output.setUint32(4, 51, true);
    output.setUint32(8, typed ? 1 : 0, true);
    output.setUint32(12, count, true);
    output.setUint32(16, length, true);
    output.setUint32(20, owned.length, true);
    output.setUint32(36, input.getUint32(36, true), true);
    let offset = 40;
    for (const [url, address, kind] of entries) {
        output.setUint32(offset, url.length, true);
        output.setUint32(offset + 4, address.length, true);
        if (typed) {
            output.setUint32(offset + 8, kind, true);
        }
        bytes.set(url, offset + entry_header);
        bytes.set(address, offset + entry_header + url.length);
        offset += entry_header + url.length + address.length;
    }
    bytes.set(owned, offset);
    return bytes;
}
