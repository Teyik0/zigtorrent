import { validate_bytes } from "./codec";
import type {
    ChokingAlgorithm,
    EncryptionLevel,
    EncryptionPolicy,
    ProxyType,
    SeedChokingAlgorithm,
    SessionSettings,
    StorageMode,
} from "./types";

const header_bytes = 40;
const output_header_bytes = 16;
const settings_bytes_max = 16_384;
const dht_state_key = "9:dht state";
const dht_nodes_max = 1288;
const dht_state_bytes_max = 96 + dht_nodes_max * (26 + 38);
const filter_entry_bytes = (key: string, payload: number) => 16 + key.length + payload;
const extras_bytes_max =
    filter_entry_bytes("ip filter", 25_000 * 33) +
    filter_entry_bytes("peer classes", 4 * 14) +
    filter_entry_bytes("port filter", 256 * 4);
const state_bytes_max =
    settings_bytes_max + dht_state_key.length + dht_state_bytes_max + extras_bytes_max;
const dht_bootstrap_nodes_bytes_max = 512;
const dht_announce_interval_max = Math.floor(0xff_ff_ff_ff / 1000);
const certificate_bytes_max = 64 * 1024;
const credential_bytes_max = 255;
const int_max = 0x7f_ff_ff_ff;
const uint_max = 0xff_ff_ff_ff;
const alert_mask_all = 0x01_ff_ef_7f;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });

const policy_codes: Readonly<Record<EncryptionPolicy, number>> = {
    disabled: 2,
    enabled: 1,
    forced: 0,
};
const level_codes: Readonly<Record<EncryptionLevel, number>> = { both: 3, plaintext: 1, rc4: 2 };
const storage_mode_codes: Readonly<Record<StorageMode, number>> = { allocate: 0, sparse: 1 };
const choking_codes: Readonly<Record<ChokingAlgorithm, number>> = {
    fixed_slots: 0,
    rate_based: 2,
};
const seed_choking_codes: Readonly<Record<SeedChokingAlgorithm, number>> = {
    anti_leech: 2,
    fastest_upload: 1,
    round_robin: 0,
};
const proxy_codes: Readonly<Record<ProxyType, number>> = {
    http: 4,
    none: 0,
    socks4: 1,
    socks5: 2,
};

type Field =
    | { kind: "policy"; key: string }
    | { kind: "level"; key: string }
    | { kind: "proxy"; key: string }
    | { kind: "storage_mode"; key: string }
    | { kind: "choking"; key: string }
    | { kind: "seed_choking"; key: string }
    | { kind: "flag"; key: string }
    | { kind: "text"; key: string; bytes_max: number }
    | { kind: "integer"; key: string; minimum: number; maximum: number };

const fields: Readonly<Record<keyof SessionSettings, Field>> = {
    active_checking: { key: "active_checking", kind: "integer", maximum: 64, minimum: 1 },
    active_dht_limit: { key: "active_dht_limit", kind: "integer", maximum: int_max, minimum: -1 },
    active_downloads: { key: "active_downloads", kind: "integer", maximum: int_max, minimum: -1 },
    active_limit: { key: "active_limit", kind: "integer", maximum: int_max, minimum: -1 },
    active_lsd_limit: { key: "active_lsd_limit", kind: "integer", maximum: int_max, minimum: -1 },
    active_seeds: { key: "active_seeds", kind: "integer", maximum: int_max, minimum: -1 },
    active_tracker_limit: {
        key: "active_tracker_limit",
        kind: "integer",
        maximum: int_max,
        minimum: -1,
    },
    alert_mask: { key: "alert_mask", kind: "integer", maximum: alert_mask_all, minimum: 0 },
    alert_queue_size: { key: "alert_queue_size", kind: "integer", maximum: 4096, minimum: 1 },
    allow_i2p_mixed: { key: "allow_i2p_mixed", kind: "flag" },
    allow_idna: { key: "allow_idna", kind: "flag" },
    allow_local_web_seeds: { key: "allow_local_web_seeds", kind: "flag" },
    allow_multiple_connections_per_ip: { key: "allow_multiple_connections_per_ip", kind: "flag" },
    allowed_enc_level: { key: "allowed_enc_level", kind: "level" },
    announce_ip: { bytes_max: 64, key: "announce_ip", kind: "text" },
    announce_port: { key: "announce_port", kind: "integer", maximum: 0xff_ff, minimum: 0 },
    announce_to_all_tiers: { key: "announce_to_all_tiers", kind: "flag" },
    announce_to_all_trackers: { key: "announce_to_all_trackers", kind: "flag" },
    apply_filter_to_dht: { key: "apply_filter_to_dht", kind: "flag" },
    apply_ip_filter_to_trackers: { key: "apply_ip_filter_to_trackers", kind: "flag" },
    auto_manage_interval: {
        key: "auto_manage_interval",
        kind: "integer",
        maximum: 86_400,
        minimum: 1,
    },
    auto_manage_prefer_seeds: { key: "auto_manage_prefer_seeds", kind: "flag" },
    auto_manage_startup: {
        key: "auto_manage_startup",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    auto_scrape_interval: {
        key: "auto_scrape_interval",
        kind: "integer",
        maximum: dht_announce_interval_max,
        minimum: 0,
    },
    auto_scrape_min_interval: {
        key: "auto_scrape_min_interval",
        kind: "integer",
        maximum: dht_announce_interval_max,
        minimum: 0,
    },
    ban_web_seeds: { key: "ban_web_seeds", kind: "flag" },
    choking_algorithm: { key: "choking_algorithm", kind: "choking" },
    connection_speed: { key: "connection_speed", kind: "integer", maximum: int_max, minimum: 0 },
    connections_limit: { key: "connections_limit", kind: "integer", maximum: uint_max, minimum: 1 },
    dht_announce_interval: {
        key: "dht_announce_interval",
        kind: "integer",
        maximum: dht_announce_interval_max,
        minimum: 1,
    },
    dht_block_ratelimit: {
        key: "dht_block_ratelimit",
        kind: "integer",
        maximum: 500_000,
        minimum: 1,
    },
    dht_block_timeout: { key: "dht_block_timeout", kind: "integer", maximum: 86_400, minimum: 0 },
    dht_bootstrap_nodes: {
        bytes_max: dht_bootstrap_nodes_bytes_max,
        key: "dht_bootstrap_nodes",
        kind: "text",
    },
    dht_enforce_node_id: { key: "dht_enforce_node_id", kind: "flag" },
    dht_ignore_dark_internet: { key: "dht_ignore_dark_internet", kind: "flag" },
    dht_item_lifetime: { key: "dht_item_lifetime", kind: "integer", maximum: uint_max, minimum: 0 },
    dht_max_dht_items: { key: "dht_max_dht_items", kind: "integer", maximum: 64, minimum: 1 },
    dht_max_fail_count: { key: "dht_max_fail_count", kind: "integer", maximum: 255, minimum: 1 },
    dht_max_infohashes_sample_count: {
        key: "dht_max_infohashes_sample_count",
        kind: "integer",
        maximum: uint_max,
        minimum: 0,
    },
    dht_max_peers: { key: "dht_max_peers", kind: "integer", maximum: uint_max, minimum: 1 },
    dht_max_peers_reply: {
        key: "dht_max_peers_reply",
        kind: "integer",
        maximum: 0xff_ff,
        minimum: 1,
    },
    dht_max_torrents: { key: "dht_max_torrents", kind: "integer", maximum: 256, minimum: 1 },
    dht_prefer_verified_node_ids: { key: "dht_prefer_verified_node_ids", kind: "flag" },
    dht_read_only: { key: "dht_read_only", kind: "flag" },
    dht_restrict_routing_ips: { key: "dht_restrict_routing_ips", kind: "flag" },
    dht_sample_infohashes_interval: {
        key: "dht_sample_infohashes_interval",
        kind: "integer",
        maximum: 21_600,
        minimum: 0,
    },
    dht_search_branching: { key: "dht_search_branching", kind: "integer", maximum: 64, minimum: 1 },
    dht_upload_rate_limit: {
        key: "dht_upload_rate_limit",
        kind: "integer",
        maximum: 0xff_ff_ff_ff,
        minimum: 0,
    },
    dont_count_slow_torrents: { key: "dont_count_slow_torrents", kind: "flag" },
    download_rate_limit: {
        key: "download_rate_limit",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    enable_dht: { key: "enable_dht", kind: "flag" },
    enable_incoming_tcp: { key: "enable_incoming_tcp", kind: "flag" },
    enable_incoming_utp: { key: "enable_incoming_utp", kind: "flag" },
    enable_lsd: { key: "enable_lsd", kind: "flag" },
    enable_natpmp: { key: "enable_natpmp", kind: "flag" },
    enable_outgoing_tcp: { key: "enable_outgoing_tcp", kind: "flag" },
    enable_outgoing_utp: { key: "enable_outgoing_utp", kind: "flag" },
    enable_upnp: { key: "enable_upnp", kind: "flag" },
    file_pool_size: { key: "file_pool_size", kind: "integer", maximum: 4096, minimum: 1 },
    files_capacity: { key: "files_capacity", kind: "integer", maximum: 65_536, minimum: 1 },
    handshake_client_version: { bytes_max: 32, key: "handshake_client_version", kind: "text" },
    handshake_timeout: { key: "handshake_timeout", kind: "integer", maximum: 60, minimum: 1 },
    i2p_hostname: { bytes_max: 64, key: "i2p_hostname", kind: "text" },
    i2p_inbound_length: { key: "i2p_inbound_length", kind: "integer", maximum: 7, minimum: 0 },
    i2p_inbound_length_variance: {
        key: "i2p_inbound_length_variance",
        kind: "integer",
        maximum: 7,
        minimum: -7,
    },
    i2p_inbound_quantity: {
        key: "i2p_inbound_quantity",
        kind: "integer",
        maximum: 16,
        minimum: 1,
    },
    i2p_outbound_length: { key: "i2p_outbound_length", kind: "integer", maximum: 7, minimum: 0 },
    i2p_outbound_length_variance: {
        key: "i2p_outbound_length_variance",
        kind: "integer",
        maximum: 7,
        minimum: -7,
    },
    i2p_outbound_quantity: {
        key: "i2p_outbound_quantity",
        kind: "integer",
        maximum: 16,
        minimum: 1,
    },
    i2p_port: { key: "i2p_port", kind: "integer", maximum: 0xff_ff, minimum: 1 },
    in_enc_policy: { key: "in_enc_policy", kind: "policy" },
    inactive_down_rate: {
        key: "inactive_down_rate",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    inactive_up_rate: { key: "inactive_up_rate", kind: "integer", maximum: int_max, minimum: 0 },
    inactivity_timeout: { key: "inactivity_timeout", kind: "integer", maximum: 86_400, minimum: 1 },
    local_service_announce_interval: {
        key: "local_service_announce_interval",
        kind: "integer",
        maximum: 86_400,
        minimum: 1,
    },
    max_allowed_in_request_queue: {
        key: "max_allowed_in_request_queue",
        kind: "integer",
        maximum: int_max,
        minimum: 1,
    },
    max_concurrent_http_announces: {
        key: "max_concurrent_http_announces",
        kind: "integer",
        maximum: int_max,
        minimum: 1,
    },
    max_failcount: { key: "max_failcount", kind: "integer", maximum: 31, minimum: 1 },
    max_metadata_size: {
        key: "max_metadata_size",
        kind: "integer",
        maximum: 33_554_432,
        minimum: 16_384,
    },
    max_out_request_queue: {
        key: "max_out_request_queue",
        kind: "integer",
        maximum: uint_max,
        minimum: 1,
    },
    max_paused_peerlist_size: {
        key: "max_paused_peerlist_size",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    max_peerlist_size: { key: "max_peerlist_size", kind: "integer", maximum: int_max, minimum: 1 },
    max_pex_peers: { key: "max_pex_peers", kind: "integer", maximum: int_max, minimum: 0 },
    max_web_seed_connections: {
        key: "max_web_seed_connections",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    min_announce_interval: {
        key: "min_announce_interval",
        kind: "integer",
        maximum: 86_400,
        minimum: 0,
    },
    min_reconnect_time: { key: "min_reconnect_time", kind: "integer", maximum: 86_400, minimum: 0 },
    natpmp_gateway: { bytes_max: 64, key: "natpmp_gateway", kind: "text" },
    natpmp_lease_duration: {
        key: "natpmp_lease_duration",
        kind: "integer",
        maximum: uint_max,
        minimum: 1,
    },
    no_connect_privileged_ports: { key: "no_connect_privileged_ports", kind: "flag" },
    num_optimistic_unchoke_slots: {
        key: "num_optimistic_unchoke_slots",
        kind: "integer",
        maximum: uint_max,
        minimum: 0,
    },
    num_want: { key: "num_want", kind: "integer", maximum: 1000, minimum: 0 },
    optimistic_unchoke_interval: {
        key: "optimistic_unchoke_interval",
        kind: "integer",
        maximum: dht_announce_interval_max,
        minimum: 1,
    },
    out_enc_policy: { key: "out_enc_policy", kind: "policy" },
    peer_connect_timeout: { key: "peer_connect_timeout", kind: "integer", maximum: 60, minimum: 1 },
    peer_dscp: { key: "peer_dscp", kind: "integer", maximum: 0x3f, minimum: 0 },
    peer_fingerprint: { bytes_max: 64, key: "peer_fingerprint", kind: "text" },
    peer_timeout: { key: "peer_timeout", kind: "integer", maximum: 3600, minimum: 1 },
    piece_timeout: { key: "piece_timeout", kind: "integer", maximum: 3600, minimum: 1 },
    prefer_rc4: { key: "prefer_rc4", kind: "flag" },
    prefer_udp_trackers: { key: "prefer_udp_trackers", kind: "flag" },
    proxy_hostname: { bytes_max: 64, key: "proxy_hostname", kind: "text" },
    proxy_hostnames: { key: "proxy_hostnames", kind: "flag" },
    proxy_password: { bytes_max: credential_bytes_max, key: "proxy_password", kind: "text" },
    proxy_peer_connections: { key: "proxy_peer_connections", kind: "flag" },
    proxy_port: { key: "proxy_port", kind: "integer", maximum: 0xff_ff, minimum: 0 },
    proxy_tracker_connections: { key: "proxy_tracker_connections", kind: "flag" },
    proxy_type: { key: "proxy_type", kind: "proxy" },
    proxy_username: { bytes_max: credential_bytes_max, key: "proxy_username", kind: "text" },
    recv_socket_buffer_size: {
        key: "recv_socket_buffer_size",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    request_queue_time: {
        key: "request_queue_time",
        kind: "integer",
        maximum: dht_announce_interval_max,
        minimum: 1,
    },
    request_timeout: { key: "request_timeout", kind: "integer", maximum: 3600, minimum: 1 },
    seed_choking_algorithm: { key: "seed_choking_algorithm", kind: "seed_choking" },
    seed_time_limit: { key: "seed_time_limit", kind: "integer", maximum: int_max, minimum: -1 },
    seed_time_ratio_limit: {
        key: "seed_time_ratio_limit",
        kind: "integer",
        maximum: int_max,
        minimum: -1,
    },
    seeding_piece_quota: {
        key: "seeding_piece_quota",
        kind: "integer",
        maximum: uint_max,
        minimum: 1,
    },
    send_not_sent_low_watermark: {
        key: "send_not_sent_low_watermark",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    send_redundant_have: { key: "send_redundant_have", kind: "flag" },
    send_socket_buffer_size: {
        key: "send_socket_buffer_size",
        kind: "integer",
        maximum: int_max,
        minimum: 0,
    },
    share_mode_target: { key: "share_mode_target", kind: "integer", maximum: uint_max, minimum: 1 },
    share_ratio_limit: { key: "share_ratio_limit", kind: "integer", maximum: int_max, minimum: -1 },
    ssl_listen: { key: "ssl_listen", kind: "integer", maximum: 0xff_ff, minimum: 1 },
    ssrf_mitigation: { key: "ssrf_mitigation", kind: "flag" },
    stop_tracker_timeout: { key: "stop_tracker_timeout", kind: "integer", maximum: 60, minimum: 0 },
    storage_mode: { key: "storage_mode", kind: "storage_mode" },
    torrent_connect_boost: {
        key: "torrent_connect_boost",
        kind: "integer",
        maximum: 255,
        minimum: 0,
    },
    tracker_backoff: { key: "tracker_backoff", kind: "integer", maximum: 100_000, minimum: 0 },
    tracker_completion_timeout: {
        key: "tracker_completion_timeout",
        kind: "integer",
        maximum: 60,
        minimum: 1,
    },
    tracker_maximum_response_length: {
        key: "tracker_maximum_response_length",
        kind: "integer",
        maximum: int_max,
        minimum: 1,
    },
    tracker_receive_timeout: {
        key: "tracker_receive_timeout",
        kind: "integer",
        maximum: 60,
        minimum: 1,
    },
    udp_tracker_token_expiry: {
        key: "udp_tracker_token_expiry",
        kind: "integer",
        maximum: 86_400,
        minimum: 1,
    },
    unchoke_interval: {
        key: "unchoke_interval",
        kind: "integer",
        maximum: dht_announce_interval_max,
        minimum: 1,
    },
    unchoke_slots_limit: {
        key: "unchoke_slots_limit",
        kind: "integer",
        maximum: int_max,
        minimum: -1,
    },
    upload_rate_limit: { key: "upload_rate_limit", kind: "integer", maximum: int_max, minimum: 0 },
    upnp_lease_duration: {
        key: "upnp_lease_duration",
        kind: "integer",
        maximum: uint_max,
        minimum: 1,
    },
    urlseed_timeout: { key: "urlseed_timeout", kind: "integer", maximum: 60, minimum: 1 },
    urlseed_wait_retry: { key: "urlseed_wait_retry", kind: "integer", maximum: 86_400, minimum: 0 },
    use_part_file: { key: "use_part_file", kind: "flag" },
    user_agent: { bytes_max: 128, key: "user_agent", kind: "text" },
    utp_connect_timeout: {
        key: "utp_connect_timeout",
        kind: "integer",
        maximum: 60_000,
        minimum: 1,
    },
    utp_cwnd_reduce_timer: {
        key: "utp_cwnd_reduce_timer",
        kind: "integer",
        maximum: 60_000,
        minimum: 0,
    },
    utp_fin_resends: { key: "utp_fin_resends", kind: "integer", maximum: 7, minimum: 1 },
    utp_gain_factor: { key: "utp_gain_factor", kind: "integer", maximum: 307_200, minimum: 1 },
    utp_loss_multiplier: { key: "utp_loss_multiplier", kind: "integer", maximum: 100, minimum: 1 },
    utp_min_timeout: { key: "utp_min_timeout", kind: "integer", maximum: 60_000, minimum: 1 },
    utp_num_resends: { key: "utp_num_resends", kind: "integer", maximum: 7, minimum: 1 },
    utp_syn_resends: { key: "utp_syn_resends", kind: "integer", maximum: 7, minimum: 1 },
    utp_target_delay: { key: "utp_target_delay", kind: "integer", maximum: 60_000, minimum: 1 },
    web_seed_name_lookup_retry: {
        key: "web_seed_name_lookup_retry",
        kind: "integer",
        maximum: 86_400,
        minimum: 0,
    },
    zt_enable_pcp: { key: "zt_enable_pcp", kind: "flag" },
    zt_local_tracker_discovery: { key: "zt_local_tracker_discovery", kind: "flag" },
    zt_local_tracker_dns: { bytes_max: 80, key: "zt_local_tracker_dns", kind: "text" },
    zt_port_mapping_ipv6: { key: "zt_port_mapping_ipv6", kind: "flag" },
    zt_proxy_dht: { key: "zt_proxy_dht", kind: "flag" },
    zt_proxy_require: { key: "zt_proxy_require", kind: "flag" },
    zt_proxy_udp_associate: { key: "zt_proxy_udp_associate", kind: "flag" },
    zt_proxy_webseeds: { key: "zt_proxy_webseeds", kind: "flag" },
};

function header(operation: number, session: number, handle: number, payload: number) {
    if (!Number.isInteger(session) || session < 1 || session > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    const bytes = new Uint8Array(header_bytes + payload);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(36, session, true);
    return { bytes, view };
}

export function encode_save_state(session: number): Uint8Array {
    return header(73, session, 0, 0).bytes;
}

export function encode_load_state(session: number, state: Uint8Array): Uint8Array {
    validate_bytes(state, state_bytes_max);
    const { bytes, view } = header(74, session, 0, state.length);
    view.setUint32(12, state.length, true);
    bytes.set(state, header_bytes);
    return bytes;
}

export function encode_ssl_certificate(
    session: number,
    handle: number,
    certificate_pem: string,
    private_key_pem: string
): Uint8Array {
    if (typeof certificate_pem !== "string" || typeof private_key_pem !== "string") {
        throw new TypeError("InvalidSslCertificate");
    }
    const certificate = encoder.encode(certificate_pem);
    const key = encoder.encode(private_key_pem);
    const sizes = [certificate.length, key.length];
    if (sizes.some((size) => size === 0 || size > certificate_bytes_max)) {
        throw new RangeError("InvalidSslCertificate");
    }
    const { bytes, view } = header(75, session, handle, certificate.length + key.length);
    view.setUint32(12, certificate.length, true);
    view.setUint32(16, key.length, true);
    bytes.set(certificate, header_bytes);
    bytes.set(key, header_bytes + certificate.length);
    return bytes;
}

export function decode_session_state(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    state: Uint8Array<ArrayBuffer>;
}> {
    validate_bytes(bytes, output_header_bytes + state_bytes_max);
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    if (bytes.length < output_header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTSS") {
        throw new Error("InvalidSessionState");
    }
    const length = view.getUint32(12, true);
    if (bytes.length !== output_header_bytes + length || length > state_bytes_max) {
        throw new Error("InvalidSessionState");
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
        state: new Uint8Array(bytes.subarray(output_header_bytes)),
    });
}

function bencode_text(value: Uint8Array): Uint8Array {
    const prefix = encoder.encode(`${value.length}:`);
    const output = new Uint8Array(prefix.length + value.length);
    output.set(prefix);
    output.set(value, prefix.length);
    return output;
}

function encode_value(field: Field, value: unknown): Uint8Array {
    const integer = (number: number) => encoder.encode(`i${number}e`);
    switch (field.kind) {
        case "policy":
            return integer(lookup(policy_codes, value, "InvalidEncryptionPolicy"));
        case "level":
            return integer(lookup(level_codes, value, "InvalidEncryptionLevel"));
        case "proxy":
            return integer(lookup(proxy_codes, value, "ProxyTypeUnsupported"));
        case "storage_mode":
            return integer(lookup(storage_mode_codes, value, "InvalidStorageSettings"));
        case "choking":
            return integer(lookup(choking_codes, value, "InvalidSessionSettings"));
        case "seed_choking":
            return integer(lookup(seed_choking_codes, value, "InvalidSessionSettings"));
        case "flag":
            if (typeof value !== "boolean") {
                throw new TypeError("InvalidSessionSettings");
            }
            return integer(value ? 1 : 0);
        case "text": {
            const bytes = typeof value === "string" ? encoder.encode(value) : null;
            if (bytes === null || bytes.length > field.bytes_max) {
                throw new TypeError("InvalidSessionSettings");
            }
            return bencode_text(bytes);
        }
        default:
            if (
                typeof value !== "number" ||
                !Number.isInteger(value) ||
                value < field.minimum ||
                value > field.maximum
            ) {
                throw new RangeError("InvalidSessionSettings");
            }
            return integer(value);
    }
}

function lookup(table: Readonly<Record<string, number>>, value: unknown, error: string): number {
    if (typeof value !== "string" || !Object.hasOwn(table, value)) {
        throw new TypeError(error);
    }
    return table[value] as number;
}

function validate_settings(settings: unknown): void {
    if (settings === null || typeof settings !== "object") {
        throw new TypeError("InvalidSessionSettings");
    }
}

export function encode_session_settings(settings: SessionSettings): Uint8Array<ArrayBuffer> {
    validate_settings(settings);
    const parts: Uint8Array[] = [encoder.encode("d8:settingsd")];
    for (const name of Object.keys(settings).sort()) {
        if (!Object.hasOwn(fields, name)) {
            throw new TypeError("InvalidSessionSettings");
        }
        const field = fields[name as keyof SessionSettings];
        const value = settings[name as keyof SessionSettings];
        if (value === undefined) {
            continue;
        }
        parts.push(bencode_text(encoder.encode(field.key)), encode_value(field, value));
    }
    parts.push(encoder.encode("ee"));
    const output = new Uint8Array(parts.reduce((total, part) => total + part.length, 0));
    let offset = 0;
    for (const part of parts) {
        output.set(part, offset);
        offset += part.length;
    }
    if (output.length > settings_bytes_max) {
        throw new RangeError("InputTooLarge");
    }
    return output;
}

function skip_value(bytes: Uint8Array, start: number): number {
    let offset = start;
    let depth = 0;
    do {
        const byte = bytes[offset];
        if (byte === undefined) {
            throw new Error("InvalidSessionState");
        }
        if (byte === 0x64 || byte === 0x6c) {
            depth += 1;
            offset += 1;
        } else if (byte === 0x65) {
            if (depth === 0) {
                throw new Error("InvalidSessionState");
            }
            depth -= 1;
            offset += 1;
        } else if (byte === 0x69) {
            [, offset] = parse_integer(bytes, offset);
        } else {
            [, offset] = parse_text(bytes, offset);
        }
    } while (depth > 0);
    return offset;
}

const state_sections: ReadonlySet<string> = new Set([
    "dht state",
    "ip filter",
    "peer classes",
    "port filter",
]);

function settings_offset(state: Uint8Array): number {
    let offset = 1;
    for (;;) {
        const lead = state[offset];
        if (state[0] !== 0x64 || lead === undefined || lead < 0x30 || lead > 0x39) {
            return offset - 1;
        }
        const [key, after_key] = parse_text(state, offset);
        const name = decoder.decode(key);
        if (!state_sections.has(name)) {
            return offset - 1;
        }
        if (name === "dht state" && state[after_key] !== 0x64) {
            throw new Error("InvalidSessionState");
        }
        offset = skip_value(state, after_key);
    }
}

type Scalar = number | Uint8Array;

function parse_flat_dict(bytes: Uint8Array, start: number): [Map<string, Scalar>, number] {
    const entries = new Map<string, Scalar>();
    let offset = start + 1;
    while (bytes[offset] !== 0x65) {
        const [key, after_key] = parse_text(bytes, offset);
        const [value, after_value] =
            bytes[after_key] === 0x69
                ? parse_integer(bytes, after_key)
                : parse_text(bytes, after_key);
        entries.set(decoder.decode(key), value);
        offset = after_value;
    }
    return [entries, offset + 1];
}

function parse_text(bytes: Uint8Array, offset: number): [Uint8Array, number] {
    const colon = bytes.indexOf(0x3a, offset);
    const digits = bytes.subarray(offset, colon);
    if (colon <= offset || digits.some((byte) => byte < 0x30 || byte > 0x39)) {
        throw new Error("InvalidSessionState");
    }
    const length = Number(decoder.decode(digits));
    if (colon < 0 || !Number.isSafeInteger(length) || colon + 1 + length > bytes.length) {
        throw new Error("InvalidSessionState");
    }
    return [bytes.subarray(colon + 1, colon + 1 + length), colon + 1 + length];
}

function parse_integer(bytes: Uint8Array, offset: number): [number, number] {
    const end = bytes.indexOf(0x65, offset);
    const value = Number(decoder.decode(bytes.subarray(offset + 1, end)));
    if (end < 0 || !Number.isSafeInteger(value)) {
        throw new Error("InvalidSessionState");
    }
    return [value, end + 1];
}

function reverse<T extends string>(table: Readonly<Record<T, number>>, code: Scalar): T {
    const entry = Object.entries(table).find(([, value]) => value === code);
    if (entry === undefined) {
        throw new Error("InvalidSessionState");
    }
    return entry[0] as T;
}

function canonical_proxy_code(value: Scalar): Scalar {
    if (value === 3) {
        return 2;
    }
    if (value === 5) {
        return 4;
    }
    return value;
}

function decode_field(field: Field, value: Scalar): unknown {
    const text_or_number = typeof value === "number" ? null : decoder.decode(value);
    switch (field.kind) {
        case "policy":
            return reverse(policy_codes, value);
        case "level":
            return reverse(level_codes, value);
        case "proxy":
            return reverse(proxy_codes, canonical_proxy_code(value));
        case "storage_mode":
            return reverse(storage_mode_codes, value);
        case "choking":
            return reverse(choking_codes, value);
        case "seed_choking":
            return reverse(seed_choking_codes, value);
        case "flag":
            return value === 1;
        case "text":
            if (text_or_number === null) {
                throw new Error("InvalidSessionState");
            }
            return text_or_number;
        default:
            if (typeof value !== "number") {
                throw new Error("InvalidSessionState");
            }
            return value;
    }
}

export function decode_session_settings(state: Uint8Array): Readonly<SessionSettings> {
    const start = settings_offset(state);
    const prefix = encoder.encode("d8:settingsd");
    if (!prefix.every((byte, index) => index === 0 || state[start + index] === byte)) {
        throw new Error("InvalidSessionState");
    }
    if (start === 0 && state[0] !== 0x64) {
        throw new Error("InvalidSessionState");
    }
    const [entries, end] = parse_flat_dict(state, start + prefix.length - 1);
    if (end + 1 !== state.length || state[end] !== 0x65) {
        throw new Error("InvalidSessionState");
    }
    const result: Record<string, unknown> = {};
    for (const [name, field] of Object.entries(fields)) {
        const value = entries.get(field.key);
        if (value !== undefined) {
            result[name] = decode_field(field, value);
        }
    }
    return Object.freeze(result) as Readonly<SessionSettings>;
}
