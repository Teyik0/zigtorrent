import { ipv6_text_at, validate_bytes } from "./codec";
import { error_code_at } from "./error_codes";
import type { ErrorCode } from "./result";
import type {
    AnnounceEntry,
    SimilarReason,
    SimilarTorrent,
    TrackerEdit,
    TrackerEndpoint,
    TrackerMessageKind,
} from "./types";

const header_bytes = 40;
const output_header_bytes = 24;
const record_bytes = 96;
const entry_header_bytes = 8;
const url_bytes_max = 2048;
const message_bytes_max = 1024;
export const trackers_max = 64;
const urls_bytes_max = 16 * url_bytes_max;
const listed_max = 2 * trackers_max;
const tier_max = 0xff;
const output_bytes_max =
    output_header_bytes + listed_max * (record_bytes + url_bytes_max + message_bytes_max);
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const message_kinds: readonly TrackerMessageKind[] = ["none", "warning", "failure"];

export const tracker_operations = Object.freeze({
    add_tracker: 97,
    replace_trackers: 98,
    scrape_tracker: 96,
    similar_torrents: 99,
    trackers: 95,
});
const similar_reasons: readonly SimilarReason[] = ["similar", "collection", "both"];
const similar_max = 16;

function validate_id(value: number, error: string): void {
    if (!Number.isInteger(value) || value < 1 || value > 0xff_ff_ff_ff) {
        throw new RangeError(error);
    }
}

function validate_tier(value: unknown): number {
    const tier = value ?? 0;
    if (typeof tier !== "number" || !Number.isInteger(tier) || tier < 0 || tier > tier_max) {
        throw new RangeError("InvalidTrackerTier");
    }
    return tier;
}

function url_bytes(value: unknown): Uint8Array {
    if (typeof value !== "string" || value.length === 0 || value.includes("\0")) {
        throw new TypeError("InvalidTrackerUrl");
    }
    const bytes = encoder.encode(value);
    if (bytes.length > url_bytes_max || decoder.decode(bytes) !== value) {
        throw new RangeError("InvalidTrackerUrl");
    }
    return bytes;
}

function request(
    operation: number,
    session: number,
    handle: number,
    words: Readonly<{ first?: number; second?: number }>,
    payload: Uint8Array = new Uint8Array(0)
): Uint8Array {
    validate_id(session, "InvalidEngineSession");
    validate_id(handle, "InvalidHandle");
    const bytes = new Uint8Array(header_bytes + payload.length);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, words.first ?? 0, true);
    view.setUint32(16, words.second ?? 0, true);
    view.setUint32(36, session, true);
    bytes.set(payload, header_bytes);
    return bytes;
}

export function encode_trackers(session: number, handle: number): Uint8Array {
    return request(tracker_operations.trackers, session, handle, {});
}

export function encode_scrape_tracker(
    session: number,
    handle: number,
    tracker_index?: number
): Uint8Array {
    if (tracker_index === undefined) {
        return request(tracker_operations.scrape_tracker, session, handle, {});
    }
    if (!Number.isInteger(tracker_index) || tracker_index < 0 || tracker_index > tier_max) {
        throw new RangeError("InvalidTrackerIndex");
    }
    return request(tracker_operations.scrape_tracker, session, handle, {
        first: tracker_index + 1,
    });
}

export function encode_add_tracker(
    session: number,
    handle: number,
    url: string,
    tier?: number
): Uint8Array {
    const bytes = url_bytes(url);
    return request(
        tracker_operations.add_tracker,
        session,
        handle,
        { first: validate_tier(tier), second: bytes.length },
        bytes
    );
}

type EncodedTracker = Readonly<{ key: string; tier: number; url: Uint8Array }>;

function first_fitting(entries: readonly EncodedTracker[]): readonly EncodedTracker[] {
    const kept = new Map<string, EncodedTracker>();
    let urls_bytes = 0;
    for (const entry of [...entries].sort((left, right) => left.tier - right.tier)) {
        if (kept.has(entry.key)) {
            continue;
        }
        urls_bytes += entry.url.length;
        if (kept.size === trackers_max || urls_bytes > urls_bytes_max) {
            break;
        }
        kept.set(entry.key, entry);
    }
    return [...kept.values()];
}

export function encode_replace_trackers(
    session: number,
    handle: number,
    trackers: readonly TrackerEdit[]
): Uint8Array {
    if (!Array.isArray(trackers)) {
        throw new TypeError("InvalidTrackerList");
    }
    const entries = first_fitting(
        trackers.map((entry) => {
            if (entry === null || typeof entry !== "object") {
                throw new TypeError("InvalidTrackerList");
            }
            return { key: entry.url, tier: validate_tier(entry.tier), url: url_bytes(entry.url) };
        })
    );
    const length = entries.reduce((sum, entry) => sum + entry_header_bytes + entry.url.length, 0);
    const payload = new Uint8Array(length);
    const view = new DataView(payload.buffer);
    let offset = 0;
    for (const entry of entries) {
        view.setUint32(offset, entry.url.length, true);
        view.setUint32(offset + 4, entry.tier, true);
        payload.set(entry.url, offset + entry_header_bytes);
        offset += entry_header_bytes + entry.url.length;
    }
    return request(
        tracker_operations.replace_trackers,
        session,
        handle,
        { first: entries.length, second: length },
        payload
    );
}

function error_of(code: number): ErrorCode | null {
    if (code === 0) {
        return null;
    }
    const name = error_code_at(code);
    if (name === undefined) {
        throw new Error("InvalidTrackerListing");
    }
    return name;
}

function endpoint_of(record: Uint8Array, view: DataView): TrackerEndpoint | null {
    const family = record[76] ?? 0xff;
    if (family === 0) {
        return null;
    }
    const port = view.getUint16(78, true);
    if (family === 4) {
        return Object.freeze({ address: Array.from(record.subarray(80, 84)).join("."), port });
    }
    if (family !== 6) {
        throw new Error("InvalidTrackerListing");
    }
    return Object.freeze({ address: ipv6_text_at(view, 80), port });
}

function decode_entry(record: Uint8Array, url: string, message: string): AnnounceEntry {
    const view = new DataView(record.buffer, record.byteOffset, record.byteLength);
    const word = (offset: number) => view.getUint32(offset, true);
    const kind = message_kinds[record[10] ?? 0xff];
    const flags = record[11] ?? 0;
    if (kind === undefined || flags > 0x7f || word(92) !== 0) {
        throw new Error("InvalidTrackerListing");
    }
    const flag = (bit: number) => Math.floor(flags / bit) % 2 === 1;
    const scraped = flag(32);
    return Object.freeze({
        announces: word(28),
        completed_sent: flag(16),
        endpoint: endpoint_of(record, view),
        failed_rounds: word(72),
        fails: word(12),
        info_hash_version: flag(64) ? "v2" : "v1",
        interval_s: word(44),
        last_error: error_of(word(16)),
        leechers: word(40),
        message: message.length === 0 ? null : message,
        message_kind: kind,
        min_announce_s: word(24),
        min_interval_s: word(48),
        next_announce_s: word(20),
        num_peers: word(32),
        retired: flag(8),
        scrape: scraped
            ? Object.freeze({ complete: word(52), downloaded: word(60), incomplete: word(56) })
            : null,
        scrape_failures: word(68),
        scrapes: word(64),
        seeders: word(36),
        tier: record[8] ?? 0,
        tracker_index: record[9] === tier_max ? null : (record[9] ?? 0),
        updating: flag(4),
        url,
        verified: flag(1),
        working: flag(2),
    });
}

export function decode_trackers(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    added: boolean;
    trackers: readonly AnnounceEntry[];
}> {
    validate_bytes(bytes, output_bytes_max);
    if (bytes.length < output_header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTK1") {
        throw new Error("InvalidTrackerListing");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const count = view.getUint32(12, true);
    const added = view.getUint32(16, true);
    if (count > listed_max || added > 1 || view.getUint32(20, true) !== bytes.length) {
        throw new Error("InvalidTrackerListing");
    }
    const trackers: AnnounceEntry[] = [];
    let offset = output_header_bytes;
    for (let index = 0; index < count; index += 1) {
        if (bytes.length - offset < record_bytes) {
            throw new Error("InvalidTrackerListing");
        }
        const record = bytes.subarray(offset, offset + record_bytes);
        const url_len = view.getUint32(offset, true);
        const message_len = view.getUint32(offset + 4, true);
        offset += record_bytes;
        if (
            url_len === 0 ||
            url_len > url_bytes_max ||
            message_len > message_bytes_max ||
            bytes.length - offset < url_len + message_len
        ) {
            throw new Error("InvalidTrackerListing");
        }
        const url = decoder.decode(bytes.subarray(offset, offset + url_len));
        const message = decoder.decode(
            bytes.subarray(offset + url_len, offset + url_len + message_len)
        );
        offset += url_len + message_len;
        trackers.push(decode_entry(record, url, message));
    }
    if (offset !== bytes.length) {
        throw new Error("InvalidTrackerListing");
    }
    return Object.freeze({
        added: added === 1,
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
        trackers: Object.freeze(trackers),
    });
}

export function encode_similar_torrents(session: number, handle: number): Uint8Array {
    return request(tracker_operations.similar_torrents, session, handle, {});
}

export function decode_similar_torrents(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    torrents: readonly SimilarTorrent[];
}> {
    validate_bytes(bytes, 16 + similar_max * 8);
    if (bytes.length < 16 || decoder.decode(bytes.subarray(0, 4)) !== "ZTH1") {
        throw new Error("InvalidTrackerListing");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const count = view.getUint32(12, true);
    if (count > similar_max || bytes.length !== 16 + count * 8) {
        throw new Error("InvalidTrackerListing");
    }
    const torrents: SimilarTorrent[] = [];
    for (let index = 0; index < count; index += 1) {
        const handle = view.getUint32(16 + index * 8, true);
        const reason = similar_reasons[view.getUint32(20 + index * 8, true)];
        if (handle === 0 || reason === undefined) {
            throw new Error("InvalidTrackerListing");
        }
        torrents.push(Object.freeze({ handle, reason }));
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
        torrents: Object.freeze(torrents),
    });
}
