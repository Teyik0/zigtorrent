import { validate_bytes, validated_bytes_length } from "./codec";
import type {
    DistributedFeedItem,
    DistributedFeedUpdate,
    FeedSubscriptionState,
    RssFeed,
    RssItem,
    RssLinkSource,
    TorrentUpdateOutcome,
    TorrentUpdateResponseOptions,
    TorrentUpdateUrl,
} from "./types";

export const feed_operation_update_url = 80;
export const feed_operation_evaluate_update = 81;
export const feed_operation_parse_rss = 82;
const request_header_bytes = 64;
const payload_bytes_max = 1024 * 1024;
const originator_bytes_max = 16 * 1024;
const update_header_bytes = 56;
const evaluate_header_bytes = 56;
const rss_header_bytes = 40;
const rss_item_header_bytes = 84;
const output_bytes_max = 8 * 1024 * 1024;
const url_bytes_max = 2048;
const link_sources = ["enclosure", "media_content", "magnet_uri", "link", "guid"] as const;
const outcomes = ["no_update", "unchanged", "update"] as const;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const hex_pattern = /^[0-9a-f]{40}$/u;

export type FeedRequest = Readonly<{
    operation:
        | typeof feed_operation_update_url
        | typeof feed_operation_evaluate_update
        | typeof feed_operation_parse_rss;
    payload: Uint8Array;
    info_hash?: string;
    originator?: Uint8Array | null;
    response?: TorrentUpdateResponseOptions;
}>;

type Decoded<T> = Readonly<{ session_id: number; value: T }>;

function validate_session(session_id: number): void {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
}

function hash_bytes(value: string | undefined): Uint8Array {
    if (value === undefined) {
        return new Uint8Array(20);
    }
    if (typeof value !== "string" || !hex_pattern.test(value)) {
        throw new TypeError("InvalidInfoHash");
    }
    return Uint8Array.from({ length: 20 }, (_, index) =>
        Number.parseInt(value.slice(index * 2, index * 2 + 2), 16)
    );
}

function response_fields(request: FeedRequest): readonly [number, bigint] {
    const status = request.response?.status ?? 200;
    const now_sec = request.response?.now_sec ?? Math.floor(Date.now() / 1000);
    if (!Number.isInteger(status) || status < 0 || status > 0xff_ff) {
        throw new RangeError("InvalidEngineRequest");
    }
    if (!Number.isSafeInteger(now_sec) || now_sec < 0) {
        throw new RangeError("InvalidEngineRequest");
    }
    return [status, BigInt(now_sec)];
}

export function encode_feed_request(session_id: number, request: FeedRequest): Uint8Array {
    validate_session(session_id);
    const payload_length = validated_bytes_length(request.payload, payload_bytes_max);
    const evaluate = request.operation === feed_operation_evaluate_update;
    const originator = evaluate && request.originator ? request.originator : new Uint8Array();
    const originator_length = validated_bytes_length(originator, originator_bytes_max);
    const bytes = new Uint8Array(request_header_bytes + originator_length + payload_length);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, request.operation, true);
    view.setUint32(12, payload_length, true);
    view.setUint32(36, session_id, true);
    if (evaluate) {
        const [status, now_sec] = response_fields(request);
        view.setUint32(16, status, true);
        view.setUint32(20, originator_length, true);
        view.setBigUint64(24, now_sec, true);
        bytes.set(hash_bytes(request.info_hash), 40);
    } else if (
        request.operation !== feed_operation_update_url &&
        request.operation !== feed_operation_parse_rss
    ) {
        throw new Error("InvalidEngineOperation");
    }
    bytes.set(new Uint8Array(originator), request_header_bytes);
    bytes.set(new Uint8Array(request.payload), request_header_bytes + originator_length);
    return bytes;
}

function flag(flags: number, bit: number): boolean {
    return Math.floor(flags / bit) % 2 === 1;
}

function hex(bytes: Uint8Array): string {
    return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

type Reader = { bytes: Uint8Array; cursor: number };

function take(reader: Reader, length: number): Uint8Array {
    const end = reader.cursor + length;
    if (end > reader.bytes.byteLength) {
        throw new Error("InvalidFeedSnapshot");
    }
    const result = reader.bytes.subarray(reader.cursor, end);
    reader.cursor = end;
    return result;
}

function text(reader: Reader, length: number): string {
    try {
        return decoder.decode(take(reader, length));
    } catch (cause) {
        throw new Error("InvalidFeedSnapshot", { cause });
    }
}

function header(bytes: Uint8Array, magic: string, operation: number, minimum: number): DataView {
    validate_bytes(bytes, output_bytes_max);
    if (bytes.byteLength < minimum || decoder.decode(bytes.subarray(0, 4)) !== magic) {
        throw new Error("InvalidEngineHeader");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    if (view.getUint32(4, true) === 0 || view.getUint32(8, true) !== operation) {
        throw new Error("InvalidFeedSnapshot");
    }
    return view;
}

export function decode_torrent_update_url(bytes: Uint8Array): Decoded<TorrentUpdateUrl> {
    const view = header(bytes, "ZTF1", feed_operation_update_url, update_header_bytes);
    const flags = view.getUint32(12, true);
    const lengths = [16, 20, 24].map((offset) => view.getUint32(offset, true));
    const [url_length = 0, request_length = 0, originator_length = 0] = lengths;
    if (
        flags > 3 ||
        view.getUint32(28, true) !== 0 ||
        bytes.subarray(52, update_header_bytes).some((byte) => byte !== 0) ||
        url_length > url_bytes_max ||
        !flag(flags, 1) !== (url_length === 0 && request_length === 0) ||
        !flag(flags, 2) !== (originator_length === 0) ||
        bytes.byteLength !== update_header_bytes + url_length + request_length + originator_length
    ) {
        throw new Error("InvalidFeedSnapshot");
    }
    const reader: Reader = { bytes, cursor: update_header_bytes };
    const url = text(reader, url_length);
    const request_url = text(reader, request_length);
    const originator = take(reader, originator_length);
    return Object.freeze({
        session_id: view.getUint32(4, true),
        value: Object.freeze({
            info_hash: hex(bytes.subarray(32, 52)),
            originator: flag(flags, 2) ? new Uint8Array(originator) : null,
            request_url: flag(flags, 1) ? request_url : null,
            url: flag(flags, 1) ? url : null,
        }),
    });
}

export function decode_torrent_update_outcome(bytes: Uint8Array): Decoded<TorrentUpdateOutcome> {
    const view = header(bytes, "ZTF2", feed_operation_evaluate_update, evaluate_header_bytes);
    const outcome = outcomes[view.getUint32(12, true) - 1];
    const flags = view.getUint32(16, true);
    const signer_length = view.getUint32(20, true);
    const url_length = view.getUint32(24, true);
    const session_id = view.getUint32(4, true);
    if (
        outcome === undefined ||
        flags > 7 ||
        view.getUint32(28, true) !== 0 ||
        (!flag(flags, 2) && signer_length !== 0) ||
        (!flag(flags, 4) && url_length !== 0) ||
        bytes.byteLength !== evaluate_header_bytes + signer_length + url_length
    ) {
        throw new Error("InvalidFeedSnapshot");
    }
    if (outcome !== "update") {
        if (bytes.subarray(16, evaluate_header_bytes).some((byte) => byte !== 0)) {
            throw new Error("InvalidFeedSnapshot");
        }
        return Object.freeze({ session_id, value: Object.freeze({ outcome }) });
    }
    const reader: Reader = { bytes, cursor: evaluate_header_bytes };
    const signer = text(reader, signer_length);
    const next_update_url = text(reader, url_length);
    return Object.freeze({
        session_id,
        value: Object.freeze({
            automatic: flag(flags, 1),
            info_hash: hex(bytes.subarray(32, 52)),
            next_update_url: flag(flags, 4) ? next_update_url : null,
            outcome,
            signer: flag(flags, 2) ? signer : null,
        }),
    });
}

function optional_size(view: DataView, flags: number, bit: number, offset: number) {
    return flag(flags, bit) ? view.getBigUint64(offset, true) : null;
}

function decode_item(reader: Reader): RssItem {
    const fixed = take(reader, rss_item_header_bytes);
    const view = new DataView(fixed.buffer, fixed.byteOffset, fixed.byteLength);
    const flags = view.getUint32(0, true);
    const link_source: RssLinkSource | undefined = link_sources[view.getUint32(4, true)];
    if (flags > 15 || link_source === undefined) {
        throw new Error("InvalidFeedSnapshot");
    }
    const lengths = Array.from({ length: 8 }, (_, index) => view.getUint32(52 + index * 4, true));
    const [title, guid, link, enclosure_url, media_url, magnet_uri, file_name, torrent_link] =
        lengths.map((length) => text(reader, length));
    return Object.freeze({
        content_length_bytes: optional_size(view, flags, 8, 24),
        enclosure_length_bytes: optional_size(view, flags, 2, 8),
        enclosure_url: enclosure_url ?? "",
        file_name: file_name ?? "",
        guid: guid ?? "",
        info_hash: flag(flags, 1) ? hex(fixed.subarray(32, 52)) : null,
        link: link ?? "",
        link_source,
        magnet_uri: magnet_uri ?? "",
        media_size_bytes: optional_size(view, flags, 4, 16),
        media_url: media_url ?? "",
        title: title ?? "",
        torrent_link: torrent_link ?? "",
    });
}

export function decode_rss_feed(bytes: Uint8Array): Decoded<RssFeed> {
    const view = header(bytes, "ZTF3", feed_operation_parse_rss, rss_header_bytes);
    const flags = view.getUint32(12, true);
    const items_total = view.getUint32(20, true);
    const encoded = view.getUint32(24, true);
    if (
        flags > 1 ||
        (flags === 0 && view.getUint32(16, true) !== 0) ||
        encoded > items_total ||
        view.getUint32(36, true) !== 0
    ) {
        throw new Error("InvalidFeedSnapshot");
    }
    const reader: Reader = { bytes, cursor: rss_header_bytes };
    const title = text(reader, view.getUint32(32, true));
    const items = Object.freeze(Array.from({ length: encoded }, () => decode_item(reader)));
    if (reader.cursor !== bytes.byteLength) {
        throw new Error("InvalidFeedSnapshot");
    }
    return Object.freeze({
        session_id: view.getUint32(4, true),
        value: Object.freeze({
            items,
            items_skipped: view.getUint32(28, true),
            items_total,
            title,
            ttl_sec: flags ? view.getUint32(16, true) : null,
        }),
    });
}

export const feed_operation_subscribe = 76;
export const feed_operation_accept = 77;
export const feed_operation_unsubscribe = 78;
const subscription_header_bytes = 24;
const feed_update_header_bytes = 40;
const feed_item_header_bytes = 36;
const feed_link_bytes_max = 65_536;

export type SubscriptionRequest = Readonly<{
    operation:
        | typeof feed_operation_subscribe
        | typeof feed_operation_accept
        | typeof feed_operation_unsubscribe;
    subscription?: number;
    torrent?: Uint8Array;
    obtained_from?: string;
}>;

function subscription_id(value: unknown): number {
    if (
        typeof value !== "number" ||
        !Number.isInteger(value) ||
        value < 1 ||
        value > 0xff_ff_ff_ff
    ) {
        throw new RangeError("FeedSubscriptionNotFound");
    }
    return value;
}

export function encode_subscription_request(
    session_id: number,
    request: SubscriptionRequest
): Uint8Array {
    validate_session(session_id);
    const accept = request.operation === feed_operation_accept;
    const subscribe = request.operation === feed_operation_subscribe;
    if (!(accept || subscribe) && request.operation !== feed_operation_unsubscribe) {
        throw new Error("InvalidEngineOperation");
    }
    const torrent = accept ? (request.torrent ?? new Uint8Array()) : new Uint8Array();
    const payload_length = validated_bytes_length(torrent, payload_bytes_max);
    if (accept && payload_length === 0) {
        throw new TypeError("InvalidEngineRequest");
    }
    const link =
        accept && request.obtained_from ? encoder.encode(request.obtained_from) : new Uint8Array();
    if (link.length > feed_link_bytes_max) {
        throw new RangeError("InvalidFeedLink");
    }
    const bytes = new Uint8Array(request_header_bytes + link.length + payload_length);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, request.operation, true);
    view.setUint32(12, payload_length, true);
    view.setUint32(16, subscribe ? 0 : subscription_id(request.subscription), true);
    view.setUint32(20, link.length, true);
    view.setUint32(36, session_id, true);
    bytes.set(link, request_header_bytes);
    bytes.set(new Uint8Array(torrent), request_header_bytes + link.length);
    return bytes;
}

export function decode_feed_subscription(bytes: Uint8Array): Decoded<FeedSubscriptionState> {
    validate_bytes(bytes, subscription_header_bytes);
    if (
        bytes.byteLength !== subscription_header_bytes ||
        decoder.decode(bytes.subarray(0, 4)) !== "ZTF4"
    ) {
        throw new Error("InvalidEngineHeader");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const operation = view.getUint32(8, true);
    if (
        view.getUint32(4, true) === 0 ||
        (operation !== feed_operation_subscribe && operation !== feed_operation_unsubscribe)
    ) {
        throw new Error("InvalidFeedSnapshot");
    }
    return Object.freeze({
        session_id: view.getUint32(4, true),
        value: Object.freeze({
            id: subscription_id(view.getUint32(12, true)),
            revisions: view.getUint32(16, true),
            seen_items: view.getUint32(20, true),
        }),
    });
}

function decode_feed_item(reader: Reader): DistributedFeedItem {
    const fixed = take(reader, feed_item_header_bytes);
    const view = new DataView(fixed.buffer, fixed.byteOffset, fixed.byteLength);
    return Object.freeze({
        file_index: view.getUint32(0, true),
        length_bytes: view.getBigUint64(4, true),
        name: text(reader, view.getUint32(32, true)),
        sha1: hex(fixed.subarray(12, 32)),
    });
}

export function decode_feed_update(bytes: Uint8Array): Decoded<DistributedFeedUpdate> {
    const view = header(bytes, "ZTF5", feed_operation_accept, feed_update_header_bytes);
    const flags = view.getUint32(12, true);
    const count = view.getUint32(16, true);
    const source_length = view.getUint32(20, true);
    const archive_length = view.getUint32(24, true);
    if (
        flags > 7 ||
        count > 4096 ||
        (!flag(flags, 2) && source_length !== 0) ||
        (!flag(flags, 4) && archive_length !== 0) ||
        source_length > feed_link_bytes_max ||
        archive_length > feed_link_bytes_max
    ) {
        throw new Error("InvalidFeedSnapshot");
    }
    const reader: Reader = { bytes, cursor: feed_update_header_bytes };
    const items = Object.freeze(Array.from({ length: count }, () => decode_feed_item(reader)));
    const update_source = text(reader, source_length);
    const archive_next = text(reader, archive_length);
    if (reader.cursor !== bytes.byteLength) {
        throw new Error("InvalidFeedSnapshot");
    }
    return Object.freeze({
        session_id: view.getUint32(4, true),
        value: Object.freeze({
            archive: flag(flags, 1),
            archive_next: flag(flags, 4) ? archive_next : null,
            items,
            revisions: view.getUint32(28, true),
            seen_items: view.getUint32(32, true),
            subscription: subscription_id(view.getUint32(36, true)),
            update_source: flag(flags, 2) ? update_source : null,
        }),
    });
}
