import type {
    Alert,
    AlertCategory,
    AlertEndpoint,
    AlertType,
    AnnounceEvent,
    BlockReason,
    ConnectionType,
    DhtStats,
    PeerFlag,
    PeerInfo,
    PeerSource,
    PerformanceWarning,
    PortmapTransport,
    QueueStatus,
    SessionCounter,
    SessionStats,
    TorrentState,
    TorrentStateUpdate,
    TorrentStatus,
} from "./alert_types";
import { ipv6_text_at, validate_bytes } from "./codec";
import { error_code_at } from "./error_codes";
import { proxy_association_state } from "./proxy_association_codec";
import type { ErrorCode } from "./result";
import type { ProxyAssociationSource } from "./types";

const header_bytes = 40;
const alert_header_bytes = 32;
const alert_record_bytes = 80;
const peer_header_bytes = 16;
const peer_record_bytes = 128;
const status_bytes = 168;
const queue_bytes = 24;
const post_bytes = 16;
const decoder = new TextDecoder("utf-8", { fatal: true });
const latin = new TextDecoder("latin1");
const encoder = new TextEncoder();

export const pop_max = 256;
export const peers_max = 510;

export const alert_operations = Object.freeze({
    peer_info: 86,
    pop_alerts: 85,
    post_alerts: 117,
    queue: 89,
    session_stats: 88,
    torrent_status: 87,
});

export const queue_actions = Object.freeze({
    bottom: 3,
    down: 1,
    top: 2,
    up: 0,
});

export const alert_types: readonly AlertType[] = Object.freeze([
    "add_torrent",
    "torrent_finished",
    "torrent_paused",
    "torrent_resumed",
    "torrent_removed",
    "torrent_error",
    "state_changed",
    "piece_finished",
    "hash_failed",
    "file_completed",
    "tracker_reply",
    "tracker_error",
    "tracker_warning",
    "scrape_reply",
    "scrape_failed",
    "peer_connect",
    "peer_disconnected",
    "peer_ban",
    "peer_blocked",
    "save_resume_data",
    "save_resume_data_failed",
    "metadata_received",
    "metadata_failed",
    "dht_bootstrap",
    "portmap",
    "portmap_error",
    "external_ip",
    "listen_succeeded",
    "listen_failed",
    "performance",
    "stats",
    "alerts_dropped",
    "torrent_checked",
    "dht_reply",
    "file_error",
    "read_piece",
    "storage_moved",
    "storage_moved_failed",
    "file_renamed",
    "file_rename_failed",
    "file_prio",
    "state_update",
    "session_stats",
    "dht_stats",
    "tracker_announce",
    "peer_error",
    "peer_snubbed",
    "peer_unsnubbed",
    "torrent_need_cert",
    "lsd_peer",
    "incoming_connection",
    "block_finished",
    "block_downloading",
    "block_timeout",
    "unwanted_block",
    "url_seed",
    "trackerid",
    "fastresume_rejected",
    "lsd_error",
    "i2p",
    "socks5",
    "dht_put",
    "dht_mutable_item",
    "dht_immutable_item",
    "udp_error",
] as const);

export const post_kinds = Object.freeze({
    dht_stats: 3,
    session_stats: 2,
    torrent_updates: 1,
});

export const alert_category_bits: Readonly<Record<AlertCategory, number>> = Object.freeze({
    block_progress: 24,
    connect: 5,
    dht: 10,
    dht_log: 17,
    dht_operation: 18,
    error: 0,
    file_progress: 21,
    incoming_request: 16,
    ip_block: 8,
    peer: 1,
    peer_log: 15,
    performance_warning: 9,
    picker_log: 20,
    piece_progress: 22,
    port_mapping: 2,
    port_mapping_log: 19,
    session_log: 13,
    stats: 11,
    status: 6,
    storage: 3,
    torrent_log: 14,
    tracker: 4,
    upload: 23,
});

const kind_categories: Readonly<Partial<Record<AlertType, readonly AlertCategory[]>>> = {
    alerts_dropped: ["error"],
    block_downloading: ["block_progress"],
    block_finished: ["block_progress"],
    block_timeout: ["block_progress", "peer"],
    dht_bootstrap: ["dht"],
    dht_immutable_item: ["dht"],
    dht_mutable_item: ["dht"],
    dht_put: ["dht"],
    dht_reply: ["dht", "tracker"],
    dht_stats: [],
    fastresume_rejected: ["error", "status"],
    file_completed: ["file_progress"],
    file_error: ["error", "status"],
    file_prio: ["storage"],
    file_rename_failed: ["error", "storage"],
    file_renamed: ["storage"],
    i2p: ["error"],
    incoming_connection: ["peer"],
    listen_failed: ["error", "status"],
    lsd_error: ["error"],
    lsd_peer: ["peer"],
    metadata_failed: ["error", "status"],
    peer_ban: ["peer"],
    peer_blocked: ["ip_block"],
    peer_connect: ["connect"],
    peer_disconnected: ["connect"],
    peer_error: ["peer"],
    peer_snubbed: ["peer"],
    peer_unsnubbed: ["peer"],
    performance: ["performance_warning"],
    piece_finished: ["piece_progress"],
    portmap: ["port_mapping"],
    portmap_error: ["error", "port_mapping"],
    read_piece: ["storage"],
    save_resume_data: ["storage"],
    save_resume_data_failed: ["error", "storage"],
    scrape_failed: ["error", "tracker"],
    scrape_reply: ["tracker"],
    session_stats: [],
    socks5: ["error"],
    stats: ["stats"],
    storage_moved: ["storage"],
    storage_moved_failed: ["error", "storage"],
    torrent_error: ["error", "status"],
    tracker_announce: ["tracker"],
    tracker_error: ["error", "tracker"],
    tracker_reply: ["tracker"],
    tracker_warning: ["error", "tracker"],
    udp_error: ["error"],
    unwanted_block: ["peer"],
    url_seed: ["error", "peer"],
};

export function alert_categories(type: AlertType): readonly AlertCategory[] {
    return kind_categories[type] ?? ["status"];
}

export function alert_mask(categories: readonly AlertCategory[]): number {
    const bits = new Set<number>();
    for (const category of categories) {
        const bit = alert_category_bits[category];
        if (bit === undefined) {
            throw new TypeError("InvalidAlertCategory");
        }
        bits.add(bit);
    }
    let mask = 0;
    for (const bit of bits) {
        mask += 2 ** bit;
    }
    return mask;
}

function has_bit(mask: number, index: number): boolean {
    return Math.floor(mask / 2 ** index) % 2 === 1;
}

const torrent_states: Readonly<Record<number, TorrentState>> = {
    1: "checking_files",
    2: "downloading_metadata",
    3: "downloading",
    4: "finished",
    5: "seeding",
    7: "checking_resume_data",
};
const block_reasons: readonly BlockReason[] = [
    "ip_filter",
    "port_filter",
    "i2p_mixed",
    "privileged_ports",
    "utp_disabled",
    "tcp_disabled",
    "invalid_local_interface",
];
const performance_warnings: Readonly<Record<number, PerformanceWarning>> = {
    0: "outstanding_disk_buffer_limit_reached",
    1: "outstanding_request_limit_reached",
    2: "upload_limit_too_low",
    3: "download_limit_too_low",
    4: "send_buffer_watermark_too_low",
    5: "too_many_optimistic_unchoke_slots",
    6: "too_high_disk_queue_limit",
    7: "aio_limit_reached",
    9: "too_few_outgoing_ports",
    10: "too_few_file_descriptors",
};
const portmap_transports: readonly PortmapTransport[] = ["natpmp", "upnp", "pcp"];
const peer_flags: readonly (PeerFlag | null)[] = [
    "interesting",
    "choked",
    "remote_interested",
    "remote_choked",
    "supports_extensions",
    "outgoing_connection",
    "handshake",
    "connecting",
    null,
    "on_parole",
    "seed",
    "optimistic_unchoke",
    "snubbed",
    "upload_only",
    "endgame_mode",
    "holepunched",
    "i2p_socket",
    "utp_socket",
    "ssl_socket",
    "rc4_encrypted",
    "plaintext_encrypted",
];
const peer_sources: readonly PeerSource[] = [
    "tracker",
    "dht",
    "pex",
    "lsd",
    "resume_data",
    "incoming",
];
const connection_types: readonly ConnectionType[] = [
    "standard_bittorrent",
    "web_seed",
    "http_seed",
    "rtc",
];

export const session_counters: readonly SessionCounter[] = Object.freeze([
    "net.sent_payload_bytes",
    "net.recv_payload_bytes",
    "net.upload_rate",
    "net.download_rate",
    "ses.num_checking_torrents",
    "ses.num_stopped_torrents",
    "ses.num_downloading_torrents",
    "ses.num_seeding_torrents",
    "ses.num_queued_download_torrents",
    "ses.num_queued_seeding_torrents",
    "ses.num_error_torrents",
    "peer.num_peers_connected",
    "peer.num_tcp_peers",
    "peer.num_utp_peers",
    "peer.error_peers",
    "peer.incoming_connections",
    "net.has_incoming_connections",
    "dht.dht_nodes",
    "alerts.posted",
    "alerts.dropped",
    "alerts.queued",
    "ip_filter.denied",
    "tracker.announces",
    "tracker.failures",
    "ses.uptime_ms",
    "ses.num_piece_passed",
    "ses.num_piece_failed",
    "peer.num_banned_peers",
    "peer.disconnected_peers",
    "ses.num_have_pieces",
    "ses.num_total_pieces_added",
    "peer.num_ssl_peers",
    "peer.num_i2p_peers",
    "peer.num_peers_down_interested",
    "peer.num_peers_up_interested",
    "peer.num_peers_up_unchoked",
    "peer.num_peers_down_unchoked",
    "dht.dht_torrents",
    "dht.dht_messages_in",
    "dht.dht_messages_out",
    "dht.dht_bytes_in",
    "dht.dht_bytes_out",
] as const);

const announce_events: readonly AnnounceEvent[] = ["none", "completed", "started", "stopped"];

export function encode_alert_command(
    operation: number,
    session: number,
    handle = 0,
    first = 0,
    second = 0
): Uint8Array<ArrayBuffer> {
    if (!Number.isInteger(session) || session < 1 || session > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    const bytes = new Uint8Array(header_bytes);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, first, true);
    view.setUint32(16, second, true);
    view.setUint32(36, session, true);
    return bytes;
}

function view_of(bytes: Uint8Array): DataView {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

function magic(bytes: Uint8Array, expected: string, error: string): void {
    if (bytes.length < 4 || decoder.decode(bytes.subarray(0, 4)) !== expected) {
        throw new Error(error);
    }
}

function error_of(code: number, error: string): ErrorCode | null {
    if (code === 0) {
        return null;
    }
    const name = error_code_at(code);
    if (name === undefined) {
        throw new Error(error);
    }
    return name;
}

function lookup<T>(table: Readonly<Record<number, T>> | readonly T[], index: number): T {
    const value = (table as Readonly<Record<number, T>>)[index];
    if (value === undefined) {
        throw new Error("InvalidAlertRecord");
    }
    return value;
}

export function format_address(family: number, bytes: Uint8Array): string {
    if (family === 4) {
        return Array.from(bytes.subarray(0, 4)).join(".");
    }
    if (family !== 6) {
        throw new Error("InvalidAlertEndpoint");
    }
    return ipv6_text_at(view_of(bytes), 0);
}

function read_endpoint(record: Uint8Array): AlertEndpoint | null {
    const family = record[0] ?? 0;
    if (family === 0) {
        return null;
    }
    return Object.freeze({
        address: format_address(family, record.subarray(4, 20)),
        port: view_of(record).getUint16(2, true),
    });
}

const text_decoder = new TextDecoder("utf-8", { fatal: true });
const tracker_text_bytes_max = 2048 + 1024;

function tracker_source(record: Uint8Array, tail: Uint8Array): Record<string, unknown> {
    const view = view_of(record);
    const tracker_index = view.getUint32(32, true);
    if (tracker_index > 0xff) {
        throw new Error("InvalidAlertRecord");
    }
    if (record[1] !== 1) {
        return { message: null, tracker_index, tracker_url: null };
    }
    const offset = view.getUint32(36, true);
    const url_len = view.getUint32(40, true);
    const message_len = view.getUint32(44, true);
    if (
        url_len + message_len > tracker_text_bytes_max ||
        offset + url_len + message_len > tail.length
    ) {
        throw new Error("InvalidAlertRecord");
    }
    const url = tail.subarray(offset, offset + url_len);
    const message = tail.subarray(offset + url_len, offset + url_len + message_len);
    return {
        message: message_len === 0 ? null : text_decoder.decode(message),
        tracker_index,
        tracker_url: text_decoder.decode(url),
    };
}

const extended_types: ReadonlySet<AlertType> = new Set(alert_types.slice(36));

function payload(type: AlertType, record: Uint8Array, tail: Uint8Array): Record<string, unknown> {
    if (extended_types.has(type)) {
        return extended_payload(type, record, tail);
    }
    const view = view_of(record);
    const word = (offset: number) => view.getUint32(offset, true);
    const wide = (offset: number) => view.getBigUint64(offset, true);
    const endpoint = () => read_endpoint(record.subarray(48, 68));
    const counts = () => ({ announces: word(24), failures: word(28), num_peers: word(20) });
    const socket = () => (word(20) === 3 ? "utp" : "tcp");
    const portmap = () => ({
        external_port: word(24),
        protocol: word(20) === 0 ? "udp" : "tcp",
        transport: lookup(portmap_transports, word(28)),
    });
    switch (type) {
        case "state_changed":
            return {
                previous_state: lookup(torrent_states, word(20)),
                state: lookup(torrent_states, word(24)),
            };
        case "piece_finished":
        case "hash_failed":
            return { piece_index: word(20) };
        case "file_completed":
            return { file_index: word(20) };
        case "file_error":
            return record[1] === 1 ? { file_index: word(20) } : {};
        case "tracker_reply":
        case "tracker_error":
        case "tracker_warning":
            return {
                ...counts(),
                interval_s: word(56),
                leechers: word(52),
                seeds: word(48),
                ...tracker_source(record, tail),
            };
        case "dht_reply":
            return counts();
        case "scrape_reply":
            return {
                complete: word(20),
                downloaded: word(28),
                incomplete: word(24),
                ...tracker_source(record, tail),
            };
        case "scrape_failed":
            return tracker_source(record, tail);
        case "peer_connect":
        case "peer_disconnected":
        case "peer_ban":
            return { endpoint: endpoint(), incoming: word(24) === 1, socket_type: socket() };
        case "peer_blocked":
            return {
                count: word(24),
                endpoint: endpoint(),
                reason: lookup(block_reasons, word(20)),
            };
        case "save_resume_data":
            return { length_bytes: wide(32) };
        case "read_piece":
            return { length_bytes: wide(32), piece_index: word(20) };
        case "dht_bootstrap":
            return { nodes: word(20) };
        case "portmap":
        case "portmap_error":
            return portmap();
        case "external_ip":
            return { external_address: endpoint()?.address ?? "" };
        case "listen_succeeded":
        case "listen_failed":
            return { endpoint: endpoint(), socket_type: socket() };
        case "performance":
            return { warning: lookup(performance_warnings, word(20)) };
        case "stats":
            return { downloaded_bytes: wide(40), interval_ms: word(20), uploaded_bytes: wide(32) };
        case "alerts_dropped":
            return {
                dropped_count: wide(32),
                dropped_types: dropped_types(wide(40) + wide(48) * 2n ** 64n),
            };
        default:
            return {};
    }
}

function extended_payload(
    type: AlertType,
    record: Uint8Array,
    tail: Uint8Array
): Record<string, unknown> {
    const view = view_of(record);
    switch (type) {
        case "file_renamed":
        case "file_rename_failed":
            return { file_index: view.getUint32(20, true) };
        case "state_update":
            return { status: state_update(view) };
        case "session_stats":
            return { counters: alert_counters(record, tail) };
        case "dht_stats":
            return { stats: dht_stats(view) };
        case "tracker_announce":
            return {
                event: lookup(announce_events, record[2] ?? 0),
                ...tracker_source(record, tail),
            };
        case "peer_error":
        case "peer_snubbed":
        case "peer_unsnubbed":
        case "lsd_peer":
            return {
                endpoint: read_endpoint(record.subarray(48, 68)),
                incoming: view.getUint32(24, true) === 1,
                socket_type: view.getUint32(20, true) === 3 ? "utp" : "tcp",
            };
        default:
            return later_payload(type, record, tail);
    }
}

function later_payload(
    type: AlertType,
    record: Uint8Array,
    tail: Uint8Array
): Record<string, unknown> {
    const view = view_of(record);
    switch (type) {
        case "incoming_connection":
            return {
                endpoint: read_endpoint(record.subarray(48, 68)),
                socket_type: view.getUint32(20, true) === 3 ? "utp" : "tcp",
            };
        case "block_finished":
        case "block_downloading":
        case "block_timeout":
        case "unwanted_block":
            return {
                block_index: view.getUint32(24, true),
                endpoint: read_endpoint(record.subarray(48, 68)),
                piece_index: view.getUint32(20, true),
            };
        case "url_seed":
            return { web_seed_index: view.getUint32(20, true) };
        case "trackerid":
            return tracker_source(record, tail);
        case "socks5":
        case "udp_error":
            return proxy_event(view);
        case "dht_put":
        case "dht_mutable_item":
        case "dht_immutable_item":
            return {
                acknowledged: view.getUint32(24, true),
                seq: view.getBigInt64(32, true),
                value_bytes: view.getUint32(20, true),
            };
        default:
            return {};
    }
}

const proxy_sources: readonly (ProxyAssociationSource | null)[] = [
    null,
    "dht",
    "tracker",
    "utp",
    "seed",
];

function proxy_event(view: DataView): Record<string, unknown> {
    const source = lookup(proxy_sources, view.getUint32(20, true));
    const state = view.getUint32(24, true);
    const proxy_association = source === null ? null : proxy_association_state(state);
    if (proxy_association === undefined || (source === null && state !== 0)) {
        throw new Error("InvalidAlertRecord");
    }
    return { proxy_association, proxy_retries: view.getUint32(28, true), source };
}

function state_update(view: DataView): TorrentStateUpdate {
    const flags = view.getUint32(24, true);
    const progress_ppm = view.getUint32(28, true);
    if (flags > 0x3f || progress_ppm > 1_000_000) {
        throw new Error("InvalidAlertRecord");
    }
    return Object.freeze({
        auto_managed: has_bit(flags, 1),
        download_rate_bytes_s: view.getUint32(32, true),
        has_metadata: has_bit(flags, 4),
        is_finished: has_bit(flags, 2),
        is_seeding: has_bit(flags, 3),
        num_peers: view.getUint32(40, true),
        num_seeds: view.getUint32(44, true),
        paused: has_bit(flags, 0),
        progress: progress_ppm / 1_000_000,
        progress_ppm,
        queue_position: view.getInt32(48, true),
        seed_limit_reached: has_bit(flags, 5),
        state: lookup(torrent_states, view.getUint32(20, true)),
        total_download_bytes: view.getBigUint64(56, true),
        total_upload_bytes: view.getBigUint64(64, true),
        total_wanted_done_bytes: view.getBigUint64(72, true),
        upload_rate_bytes_s: view.getUint32(36, true),
    });
}

function dht_stats(view: DataView): DhtStats {
    return Object.freeze({
        bytes_in: view.getBigUint64(56, true),
        bytes_out: view.getBigUint64(64, true),
        messages_in: view.getBigUint64(40, true),
        messages_out: view.getBigUint64(48, true),
        nodes_ip4: view.getUint32(20, true),
        nodes_ip6: view.getUint32(24, true),
        searches_active: view.getUint32(28, true),
        torrents: view.getUint32(32, true),
    });
}

function alert_counters(record: Uint8Array, tail: Uint8Array): SessionStats {
    const view = view_of(record);
    const count = view.getUint32(24, true);
    const offset = view.getUint32(36, true);
    const length = view.getUint32(40, true);
    if (
        record[1] !== 2 ||
        count !== session_counters.length ||
        length !== count * 8 ||
        offset + length > tail.length
    ) {
        throw new Error("InvalidAlertRecord");
    }
    const values = view_of(tail.subarray(offset, offset + length));
    const stats: Partial<Record<SessionCounter, bigint>> = {};
    for (const [index, name] of session_counters.entries()) {
        stats[name] = values.getBigUint64(index * 8, true);
    }
    return Object.freeze(stats) as SessionStats;
}

function dropped_types(mask: bigint): readonly AlertType[] {
    return Object.freeze(
        alert_types.filter((_, index) => (mask / 2n ** BigInt(index + 1)) % 2n === 1n)
    );
}

function decode_alert(record: Uint8Array, tail: Uint8Array): Alert {
    const view = view_of(record);
    const type = alert_types[(record[0] ?? 0) - 1];
    if (type === undefined) {
        throw new Error("InvalidAlertRecord");
    }
    return Object.freeze({
        ...payload(type, record, tail),
        categories: Object.freeze([...alert_categories(type)]),
        error: error_of(view.getUint32(16, true), "InvalidAlertRecord"),
        handle: view.getUint32(4, true),
        timestamp_ms: Number(view.getBigInt64(8, true)),
        type,
    }) as Alert;
}

export function decode_alerts(bytes: Uint8Array): Readonly<{
    session_id: number;
    alerts: readonly Alert[];
    pending: number;
    dropped_total: bigint;
}> {
    validate_bytes(
        bytes,
        alert_header_bytes + pop_max * (alert_record_bytes + tracker_text_bytes_max)
    );
    magic(bytes, "ZTA1", "InvalidAlertBatch");
    const view = view_of(bytes);
    const count = view.getUint32(8, true);
    const tail_bytes = view.getUint32(24, true);
    const records_end = alert_header_bytes + count * alert_record_bytes;
    if (
        count > pop_max ||
        view.getUint32(28, true) !== 0 ||
        bytes.length !== records_end + tail_bytes
    ) {
        throw new Error("InvalidAlertBatch");
    }
    const tail = bytes.subarray(records_end);
    const alerts: Alert[] = [];
    for (let index = 0; index < count; index += 1) {
        const start = alert_header_bytes + index * alert_record_bytes;
        alerts.push(decode_alert(bytes.subarray(start, start + alert_record_bytes), tail));
    }
    return Object.freeze({
        alerts: Object.freeze(alerts),
        dropped_total: view.getBigUint64(16, true),
        pending: view.getUint32(12, true),
        session_id: view.getUint32(4, true),
    });
}

function bit_names<T>(mask: number, names: readonly (T | null)[]): readonly T[] {
    const result: T[] = [];
    for (const [index, name] of names.entries()) {
        if (name !== null && has_bit(mask, index)) {
            result.push(name);
        }
    }
    return Object.freeze(result);
}

function client_text(bytes: Uint8Array): string {
    try {
        return decoder.decode(bytes);
    } catch {
        return latin.decode(bytes);
    }
}

function decode_peer(record: Uint8Array): PeerInfo {
    const view = view_of(record);
    const flags = view.getUint32(44, true);
    const names = bit_names(flags, peer_flags);
    const client_len = record[21] ?? 0;
    if (client_len > 32) {
        throw new Error("InvalidPeerInfo");
    }
    const has = (name: PeerFlag) => names.includes(name);
    return Object.freeze({
        choked: has("choked"),
        client: client_text(record.subarray(88, 88 + client_len)),
        connected_ms: Number(view.getBigInt64(80, true)),
        connection_type: lookup(connection_types, record[20] ?? 0),
        download_rate_bytes_s: view.getUint32(52, true),
        downloaded_bytes: view.getBigUint64(72, true),
        encrypted: has("rc4_encrypted") || has("plaintext_encrypted"),
        endpoint: read_endpoint(record.subarray(0, 20)),
        flags: names,
        holepunched: has("holepunched"),
        incoming: !has("outgoing_connection"),
        interesting: has("interesting"),
        peer_id: Array.from(record.subarray(24, 44), (byte) =>
            byte.toString(16).padStart(2, "0")
        ).join(""),
        pieces_count: view.getUint32(56, true),
        progress: view.getUint32(60, true) / 1_000_000,
        seed: has("seed"),
        snubbed: has("snubbed"),
        source: bit_names(record[1] ?? 0, peer_sources),
        upload_rate_bytes_s: view.getUint32(48, true),
        uploaded_bytes: view.getBigUint64(64, true),
        utp: has("utp_socket"),
    });
}

export function decode_peers(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    peers: readonly PeerInfo[];
}> {
    validate_bytes(bytes, peer_header_bytes + peers_max * peer_record_bytes);
    magic(bytes, "ZTP1", "InvalidPeerInfo");
    const view = view_of(bytes);
    const count = view.getUint32(12, true);
    if (count > peers_max || bytes.length !== peer_header_bytes + count * peer_record_bytes) {
        throw new Error("InvalidPeerInfo");
    }
    const peers: PeerInfo[] = [];
    for (let index = 0; index < count; index += 1) {
        const start = peer_header_bytes + index * peer_record_bytes;
        peers.push(decode_peer(bytes.subarray(start, start + peer_record_bytes)));
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        peers: Object.freeze(peers),
        session_id: view.getUint32(4, true),
    });
}

export function decode_torrent_status(bytes: Uint8Array): Readonly<{
    session_id: number;
    status: TorrentStatus;
}> {
    validate_bytes(bytes, status_bytes);
    magic(bytes, "ZTT1", "InvalidTorrentStatus");
    if (bytes.length !== status_bytes) {
        throw new Error("InvalidTorrentStatus");
    }
    const view = view_of(bytes);
    const flags = view.getUint32(16, true);
    const word = (index: number) => view.getUint32(24 + index * 4, true);
    const signed = (index: number) => view.getInt32(24 + index * 4, true);
    const wide = (index: number) => view.getBigUint64(80 + index * 8, true);
    const time = (index: number) => view.getBigInt64(80 + index * 8, true);
    const full_copies = signed(9);
    const fraction = word(10) / 1_000_000;
    return Object.freeze({
        session_id: view.getUint32(4, true),
        status: Object.freeze({
            active_time_s: time(7),
            added_time_s: time(9),
            all_time_download_bytes: wide(4),
            all_time_upload_bytes: wide(5),
            auto_managed: has_bit(flags, 1),
            completed_time_s: time(10),
            distributed_copies: full_copies < 0 ? -1 : full_copies + fraction,
            distributed_fraction: fraction,
            distributed_full_copies: full_copies,
            download_rate_bytes_s: word(3),
            error: error_of(view.getUint32(20, true), "InvalidTorrentStatus"),
            handle: view.getUint32(8, true),
            has_metadata: has_bit(flags, 4),
            is_finished: has_bit(flags, 2),
            is_seeding: has_bit(flags, 3),
            next_announce_s: signed(11),
            num_complete: signed(7),
            num_incomplete: signed(8),
            num_peers: word(5),
            num_pieces: word(1),
            num_seeds: word(6),
            paused: has_bit(flags, 0),
            pieces_checked: word(13),
            pieces_verified: word(2),
            progress: word(0) / 1_000_000,
            progress_ppm: word(0),
            queue_position: signed(12),
            ratio: Number(wide(6)) / 1_000_000,
            seed_limit_reached: has_bit(flags, 5),
            seeding_time_s: time(8),
            state: lookup(torrent_states, view.getUint32(12, true)),
            total_download_bytes: wide(2),
            total_upload_bytes: wide(3),
            total_wanted_bytes: wide(0),
            total_wanted_done_bytes: wide(1),
            upload_rate_bytes_s: word(4),
        }),
    });
}

export function decode_session_stats(bytes: Uint8Array): Readonly<{
    session_id: number;
    stats: SessionStats;
}> {
    const expected = 16 + session_counters.length * 8;
    validate_bytes(bytes, expected);
    magic(bytes, "ZTC1", "InvalidSessionStats");
    const view = view_of(bytes);
    if (bytes.length !== expected || view.getUint32(8, true) !== session_counters.length) {
        throw new Error("InvalidSessionStats");
    }
    const stats: Partial<Record<SessionCounter, bigint>> = {};
    for (const [index, name] of session_counters.entries()) {
        stats[name] = view.getBigUint64(16 + index * 8, true);
    }
    return Object.freeze({
        session_id: view.getUint32(4, true),
        stats: Object.freeze(stats) as SessionStats,
    });
}

export function decode_queue_status(bytes: Uint8Array): Readonly<{
    session_id: number;
    status: QueueStatus;
}> {
    validate_bytes(bytes, queue_bytes);
    magic(bytes, "ZTQ1", "InvalidQueueStatus");
    if (bytes.length !== queue_bytes) {
        throw new Error("InvalidQueueStatus");
    }
    const view = view_of(bytes);
    return Object.freeze({
        session_id: view.getUint32(4, true),
        status: Object.freeze({
            auto_managed: view.getUint32(12, true) === 1,
            handle: view.getUint32(8, true),
            queue_position: view.getInt32(16, true),
            seed_limit_reached: view.getUint32(20, true) === 1,
        }),
    });
}

export function decode_post_ack(bytes: Uint8Array): Readonly<{
    session_id: number;
    kind: number;
    posted: number;
}> {
    validate_bytes(bytes, post_bytes);
    magic(bytes, "ZTK1", "InvalidAlertPost");
    if (bytes.length !== post_bytes) {
        throw new Error("InvalidAlertPost");
    }
    const view = view_of(bytes);
    return Object.freeze({
        kind: view.getUint32(8, true),
        posted: view.getUint32(12, true),
        session_id: view.getUint32(4, true),
    });
}
