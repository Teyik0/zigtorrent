import { validate_bytes } from "./codec";
import { error_code_at } from "./error_codes";
import type { RtcOptions, RtcSnapshot, RtcTurnServer } from "./types";

const header_bytes = 40;
const legacy_snapshot_bytes = 72;
const snapshot_bytes = 88;
const trackers_max = 4;
const url_bytes_max = 256;
const address_bytes_max = 64;
const turn_servers_max = 2;
const turn_username_bytes_max = 128;
const turn_credential_bytes_max = 256;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });

export const rtc_operations = Object.freeze({ configure: 83, snapshot: 84 });

function text(value: unknown, limit: number, error: string): Uint8Array {
    if (typeof value !== "string") {
        throw new TypeError(error);
    }
    const bytes = encoder.encode(value);
    if (bytes.length === 0 || bytes.length > limit) {
        throw new RangeError(error);
    }
    return bytes;
}

function join_lines(parts: readonly Uint8Array[]): Uint8Array {
    const joined = new Uint8Array(
        Math.max(
            0,
            parts.reduce((sum, part) => sum + part.length + 1, -1)
        )
    );
    let offset = 0;
    for (const [index, part] of parts.entries()) {
        if (index !== 0) {
            joined[offset] = 10;
            offset += 1;
        }
        joined.set(part, offset);
        offset += part.length;
    }
    return joined;
}

function turn_field(value: unknown, limit: number): Uint8Array {
    if (typeof value !== "string") {
        throw new TypeError("TurnCredentialBounds");
    }
    const bytes = encoder.encode(value);
    if (bytes.length === 0 || bytes.length > limit) {
        throw new RangeError("TurnCredentialBounds");
    }
    if (bytes.some((byte) => byte < 0x20 || byte > 0x7e)) {
        throw new RangeError("TurnCredentialEncodingUnsupported");
    }
    return bytes;
}

function turn_server(value: unknown): RtcTurnServer {
    if (value === null || typeof value !== "object") {
        throw new TypeError("InvalidTurnUrl");
    }
    return value as RtcTurnServer;
}

function turn_bytes(servers: unknown): Uint8Array {
    if (!Array.isArray(servers)) {
        throw new TypeError("InvalidTurnUrl");
    }
    if (servers.length > turn_servers_max) {
        throw new RangeError("TurnServersFull");
    }
    const parts = servers.flatMap((entry: unknown) => {
        const server = turn_server(entry);
        const url = text(server.url, url_bytes_max, "InvalidTurnUrl");
        if (url.includes(10)) {
            throw new TypeError("InvalidTurnUrl");
        }
        return [
            url,
            turn_field(server.username, turn_username_bytes_max),
            turn_field(server.credential, turn_credential_bytes_max),
        ];
    });
    return join_lines(parts);
}

function tracker_bytes(trackers: unknown): Uint8Array {
    if (!Array.isArray(trackers)) {
        throw new TypeError("InvalidTrackerUrl");
    }
    if (trackers.length > trackers_max) {
        throw new RangeError("RtcTrackersFull");
    }
    const parts = trackers.map((url) => {
        const bytes = text(url, url_bytes_max, "InvalidTrackerUrl");
        if (bytes.includes(10)) {
            throw new TypeError("InvalidTrackerUrl");
        }
        return bytes;
    });
    return join_lines(parts);
}

export function encode_rtc_command(session: number, options?: RtcOptions): Uint8Array<ArrayBuffer> {
    let fields = [0, 0, 0, 0, 0, 0];
    let payload = new Uint8Array();
    if (options !== undefined) {
        if (options === null || typeof options !== "object") {
            throw new TypeError("InvalidEngineRequest");
        }
        const trackers = options.trackers ?? [];
        const bind = text(
            options.bind_address ?? "127.0.0.1:0",
            address_bytes_max,
            "InvalidListenAddress"
        );
        const stun =
            options.stun_server === undefined
                ? new Uint8Array()
                : text(options.stun_server, address_bytes_max, "InvalidListenAddress");
        const urls = tracker_bytes(trackers);
        const servers = options.turn_servers ?? [];
        const turn = turn_bytes(servers);
        fields = [
            trackers.length,
            bind.length,
            stun.length,
            urls.length,
            servers.length,
            turn.length,
        ];
        payload = new Uint8Array(bind.length + stun.length + urls.length + turn.length);
        payload.set(bind);
        payload.set(stun, bind.length);
        payload.set(urls, bind.length + stun.length);
        payload.set(turn, bind.length + stun.length + urls.length);
    }
    const bytes = new Uint8Array(header_bytes + payload.length);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(
        4,
        options === undefined ? rtc_operations.snapshot : rtc_operations.configure,
        true
    );
    for (const [index, value] of fields.entries()) {
        view.setUint32(12 + index * 4, value, true);
    }
    view.setUint32(36, session, true);
    bytes.set(payload, header_bytes);
    return bytes;
}

export function decode_rtc_snapshot(bytes: Uint8Array): Readonly<{
    session_id: number;
    snapshot: RtcSnapshot;
}> {
    validate_bytes(bytes, snapshot_bytes);
    const sized = bytes.length === snapshot_bytes || bytes.length === legacy_snapshot_bytes;
    if (!sized || decoder.decode(bytes.subarray(0, 4)) !== "ZTRT") {
        throw new Error("InvalidRtcSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const status = view.getUint32(16, true);
    const failure = status === 0 ? null : error_code_at(status);
    if (failure === undefined || view.getUint32(20, true) !== 0) {
        throw new Error("InvalidRtcSnapshot");
    }
    const trackers = view.getUint32(8, true);
    const counter = (index: number) => view.getBigUint64(24 + index * 8, true);
    const extended = bytes.length === snapshot_bytes;
    return Object.freeze({
        session_id: view.getUint32(4, true),
        snapshot: Object.freeze({
            active_slots: view.getUint32(12, true),
            bytes_inbound: counter(3),
            bytes_outbound: counter(4),
            enabled: trackers !== 0,
            last_failure: failure,
            relay_failures: extended ? counter(6) : 0n,
            sessions_connected: counter(1),
            sessions_failed: counter(2),
            sessions_relayed: extended ? counter(5) : 0n,
            sessions_started: counter(0),
            trackers,
            turn_servers: extended ? view.getUint32(80, true) : 0,
        }),
    });
}
