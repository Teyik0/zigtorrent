import { expect, test } from "bun:test";
import type { Alert, AlertBatch } from "../src/alert_types.ts";
import { alert_emitter, alert_stream } from "../src/alerts.ts";
import {
    alert_categories,
    alert_mask,
    alert_operations,
    alert_types,
    decode_alerts,
    decode_peers,
    decode_post_ack,
    decode_queue_status,
    decode_session_stats,
    decode_torrent_status,
    encode_alert_command,
    peers_max,
    session_counters,
} from "../src/alerts_codec.ts";
import { error_code_names } from "../src/error_codes.ts";
import type { Result } from "../src/result.ts";

const encoder = new TextEncoder();

function alert_batch(records: Uint8Array[], pending = 0, dropped = 0n): Uint8Array {
    const bytes = new Uint8Array(32 + records.length * 80);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTA1"));
    view.setUint32(4, 9, true);
    view.setUint32(8, records.length, true);
    view.setUint32(12, pending, true);
    view.setBigUint64(16, dropped, true);
    for (const [index, record] of records.entries()) {
        bytes.set(record, 32 + index * 80);
    }
    return bytes;
}

function record(kind: number, handle: number, fill: (view: DataView, bytes: Uint8Array) => void) {
    const bytes = new Uint8Array(80);
    const view = new DataView(bytes.buffer);
    bytes[0] = kind;
    view.setUint32(4, handle, true);
    view.setBigInt64(8, 1_700_000_000_000n, true);
    fill(view, bytes);
    return bytes;
}

test("alert codec decodes typed payloads endpoints errors and dropped types", () => {
    const refused = error_code_names().indexOf("ConnectionRefused") + 1;
    const decoded = decode_alerts(
        alert_batch(
            [
                record(8, 3, (view) => view.setUint32(20, 7, true)),
                record(7, 3, (view) => {
                    view.setUint32(20, 3, true);
                    view.setUint32(24, 4, true);
                }),
                record(17, 3, (view, bytes) => {
                    view.setUint32(16, refused, true);
                    view.setUint32(20, 3, true);
                    view.setUint32(24, 1, true);
                    bytes[48] = 4;
                    view.setUint16(50, 6881, true);
                    bytes.set([127, 0, 0, 1], 52);
                }),
                record(31, 3, (view) => {
                    view.setUint32(20, 1000, true);
                    view.setBigUint64(32, 5n, true);
                    view.setBigUint64(40, 2n ** 40n, true);
                }),
                record(32, 0, (view) => {
                    view.setBigUint64(32, 4n, true);
                    view.setBigUint64(40, 2n ** 8n + 2n ** 9n, true);
                }),
                record(25, 0, (view) => {
                    view.setUint32(20, 1, true);
                    view.setUint32(24, 6881, true);
                    view.setUint32(28, 1, true);
                }),
            ],
            2,
            4n
        )
    );
    expect(decoded.session_id).toBe(9);
    expect(decoded.pending).toBe(2);
    expect(decoded.dropped_total).toBe(4n);
    const [piece, state, disconnect, stats, dropped, portmap] = decoded.alerts as Alert[];
    expect(piece).toMatchObject({
        categories: ["piece_progress"],
        handle: 3,
        piece_index: 7,
        type: "piece_finished",
    });
    expect(state).toMatchObject({ previous_state: "downloading", state: "finished" });
    expect(disconnect).toMatchObject({
        endpoint: { address: "127.0.0.1", port: 6881 },
        error: "ConnectionRefused",
        incoming: true,
        socket_type: "utp",
        type: "peer_disconnected",
    });
    expect(stats).toMatchObject({
        downloaded_bytes: 2n ** 40n,
        interval_ms: 1000,
        uploaded_bytes: 5n,
    });
    expect(dropped).toMatchObject({
        dropped_count: 4n,
        dropped_types: ["piece_finished", "hash_failed"],
        type: "alerts_dropped",
    });
    expect(portmap).toMatchObject({ external_port: 6881, protocol: "tcp", transport: "upnp" });
    expect(Object.isFrozen(decoded.alerts)).toBe(true);
});

test("alert codec names the file of a file error only when the engine knows it", () => {
    const linked = error_code_names().indexOf("HardLinkUnsupported") + 1;
    const fill = (view: DataView) => view.setUint32(16, linked, true);
    const decoded = decode_alerts(
        alert_batch([
            record(35, 3, fill),
            record(35, 3, (view, bytes) => {
                fill(view);
                bytes[1] = 1;
            }),
        ])
    );
    const [unknown, known] = decoded.alerts as Alert[];
    expect(unknown).toMatchObject({ error: "HardLinkUnsupported", type: "file_error" });
    expect(unknown).not.toHaveProperty("file_index");
    expect(known).toMatchObject({ error: "HardLinkUnsupported", file_index: 0 });
});

test("alert codec rejects unknown kinds states lengths and error codes", () => {
    expect(() => decode_alerts(alert_batch([record(99, 0, () => undefined)]))).toThrow(
        "InvalidAlertRecord"
    );
    expect(() =>
        decode_alerts(alert_batch([record(7, 0, (view) => view.setUint32(20, 6, true))]))
    ).toThrow("InvalidAlertRecord");
    expect(() =>
        decode_alerts(alert_batch([record(6, 0, (view) => view.setUint32(16, 1_000_000, true))]))
    ).toThrow("InvalidAlertRecord");
    const truncated = alert_batch([record(1, 0, () => undefined)]).subarray(0, 100);
    expect(() => decode_alerts(truncated)).toThrow("InvalidAlertBatch");
    const bad = alert_batch([]);
    bad[0] = 0x41;
    expect(() => decode_alerts(bad)).toThrow("InvalidAlertBatch");
    expect(alert_types).toHaveLength(65);
});

test("peer codec decodes client flags sources rates and progress", () => {
    const bytes = new Uint8Array(16 + 128);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTP1"));
    view.setUint32(4, 2, true);
    view.setUint32(8, 5, true);
    view.setUint32(12, 1, true);
    const peer = bytes.subarray(16);
    const peer_view = new DataView(bytes.buffer, 16, 128);
    peer[0] = 6;
    peer[1] = 3;
    peer_view.setUint16(2, 51_413, true);
    peer[19] = 1;
    peer[20] = 0;
    const client = encoder.encode("qBittorrent 4.6.5");
    peer[21] = client.length;
    peer.set(encoder.encode("-qB4650-abcdefghijkl"), 24);
    peer_view.setUint32(44, 1 + 2 ** 5 + 2 ** 10 + 2 ** 17 + 2 ** 19, true);
    peer_view.setUint32(48, 100, true);
    peer_view.setUint32(52, 200, true);
    peer_view.setUint32(56, 4, true);
    peer_view.setUint32(60, 500_000, true);
    peer_view.setBigUint64(64, 3n, true);
    peer_view.setBigUint64(72, 9n, true);
    peer.set(client, 88);
    const decoded = decode_peers(bytes);
    expect(decoded.handle).toBe(5);
    expect(decoded.peers[0]).toMatchObject({
        client: "qBittorrent 4.6.5",
        connection_type: "standard_bittorrent",
        download_rate_bytes_s: 200,
        downloaded_bytes: 9n,
        encrypted: true,
        endpoint: { address: "::1", port: 51_413 },
        flags: ["interesting", "outgoing_connection", "seed", "utp_socket", "rc4_encrypted"],
        incoming: false,
        interesting: true,
        progress: 0.5,
        seed: true,
        source: ["tracker", "dht"],
        utp: true,
    });
    const peer_id = Array.from(encoder.encode("-qB4650-abcdefghijkl"), (byte) =>
        byte.toString(16).padStart(2, "0")
    ).join("");
    expect(decoded.peers[0]?.peer_id).toBe(peer_id);
    view.setUint32(12, 2, true);
    expect(() => decode_peers(bytes)).toThrow("InvalidPeerInfo");
});

test("peer codec decodes UTF-8 client names and falls back to Latin-1", () => {
    const names = [
        Uint8Array.of(0xb5, ...encoder.encode("Torrent 3.6")),
        encoder.encode("\u03BCTorrent 3.6"),
        encoder.encode("qBittorrent 4.6.5"),
    ];
    const bytes = new Uint8Array(16 + names.length * 128);
    bytes.set(encoder.encode("ZTP1"));
    new DataView(bytes.buffer).setUint32(12, names.length, true);
    for (const [index, name] of names.entries()) {
        const start = 16 + index * 128;
        bytes[start + 21] = name.length;
        bytes.set(name, start + 88);
    }
    expect(decode_peers(bytes).peers.map((peer) => peer.client)).toEqual([
        "\u00B5Torrent 3.6",
        "\u03BCTorrent 3.6",
        "qBittorrent 4.6.5",
    ]);
});

test("peer codec lists more than 64 peers up to the connection ceiling", () => {
    expect(peers_max).toBe(510);
    const count = 300;
    const bytes = new Uint8Array(16 + count * 128);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTP1"));
    view.setUint32(8, 7, true);
    view.setUint32(12, count, true);
    for (let index = 0; index < count; index += 1) {
        const start = 16 + index * 128;
        bytes[start] = 4;
        bytes.set([127, 0, 0, 1], start + 4);
        view.setUint16(start + 2, 1000 + index, true);
    }
    const decoded = decode_peers(bytes);
    expect(decoded.peers.length).toBe(count);
    expect(decoded.peers[count - 1]?.endpoint?.port).toBe(1000 + count - 1);
    view.setUint32(12, peers_max + 1, true);
    expect(() => decode_peers(bytes)).toThrow("InvalidPeerInfo");
});

test("status stats and queue codecs decode signed and wide values", () => {
    const status = new Uint8Array(168);
    const view = new DataView(status.buffer);
    status.set(encoder.encode("ZTT1"));
    view.setUint32(4, 1, true);
    view.setUint32(8, 4, true);
    view.setUint32(12, 5, true);
    view.setUint32(16, 2 + 8 + 32, true);
    view.setUint32(24, 1_000_000, true);
    view.setInt32(52, -1, true);
    view.setInt32(60, 2, true);
    view.setUint32(64, 250_000, true);
    view.setInt32(72, -1, true);
    view.setUint32(76, 7, true);
    view.setBigUint64(128, 2_000_000n, true);
    const decoded = decode_torrent_status(status).status;
    expect(decoded).toMatchObject({
        auto_managed: true,
        distributed_copies: 2.25,
        handle: 4,
        is_seeding: true,
        num_complete: -1,
        paused: false,
        pieces_checked: 7,
        progress: 1,
        queue_position: -1,
        ratio: 2,
        seed_limit_reached: true,
        state: "seeding",
    });
    const stats = new Uint8Array(16 + session_counters.length * 8);
    const stats_view = new DataView(stats.buffer);
    stats.set(encoder.encode("ZTC1"));
    stats_view.setUint32(8, session_counters.length, true);
    stats_view.setBigUint64(16 + 19 * 8, 3n, true);
    expect(decode_session_stats(stats).stats["alerts.dropped"]).toBe(3n);
    stats_view.setUint32(8, 1, true);
    expect(() => decode_session_stats(stats)).toThrow("InvalidSessionStats");
    const queue = new Uint8Array(24);
    const queue_view = new DataView(queue.buffer);
    queue.set(encoder.encode("ZTQ1"));
    queue_view.setUint32(8, 4, true);
    queue_view.setUint32(12, 1, true);
    queue_view.setInt32(16, 2, true);
    expect(decode_queue_status(queue).status).toEqual({
        auto_managed: true,
        handle: 4,
        queue_position: 2,
        seed_limit_reached: false,
    });
});

test("alert commands and masks use libtorrent category bits", () => {
    const bytes = encode_alert_command(89, 7, 3, 2, 1);
    const view = new DataView(bytes.buffer);
    expect(new TextDecoder().decode(bytes.subarray(0, 4))).toBe("ZTE1");
    expect([view.getUint32(4, true), view.getUint32(8, true), view.getUint32(12, true)]).toEqual([
        89, 3, 2,
    ]);
    expect(view.getUint32(36, true)).toBe(7);
    expect(() => encode_alert_command(85, 0)).toThrow("InvalidEngineSession");
    expect(alert_mask(["error", "status", "status", "block_progress"])).toBe(1 + 64 + 2 ** 24);
    expect(() => alert_mask(["bogus" as never])).toThrow("InvalidAlertCategory");
});

function fake_pop(batches: AlertBatch[]): () => Promise<Result<AlertBatch>> {
    return () => {
        const next = batches.shift();
        if (next === undefined) {
            return Promise.resolve({
                data: null,
                error: { cause: null, code: "EngineClosed", message: "EngineClosed" },
            });
        }
        return Promise.resolve({ data: next, error: null });
    };
}

const sample: Alert = Object.freeze({
    categories: ["status"] as const,
    error: null,
    handle: 1,
    timestamp_ms: 0,
    type: "torrent_finished",
});
const piece: Alert = Object.freeze({
    categories: ["piece_progress"] as const,
    error: null,
    handle: 1,
    piece_index: 0,
    timestamp_ms: 0,
    type: "piece_finished",
});

test("alert stream filters types and ends when the engine closes", async () => {
    const pop = fake_pop([
        { alerts: [piece, sample], dropped_total: 0n, pending: 1 },
        { alerts: [sample], dropped_total: 0n, pending: 0 },
    ]);
    const seen: string[] = [];
    for await (const alert of alert_stream(pop, { interval_ms: 1, types: ["torrent_finished"] })) {
        seen.push(alert.type);
    }
    expect(seen).toEqual(["torrent_finished", "torrent_finished"]);
    expect(() => alert_stream(pop, { interval_ms: 0 })).toThrow("InvalidAlertInterval");
    expect(() => alert_stream(pop, { types: ["nope" as never] })).toThrow("InvalidAlertType");
});

test("alert emitter dispatches by type and wildcard until unsubscribed", async () => {
    const on = alert_emitter(
        fake_pop([{ alerts: [piece, sample], dropped_total: 0n, pending: 0 }])
    );
    const finished: number[] = [];
    const all: string[] = [];
    const done = new Promise<void>((resolve) => {
        on("torrent_finished", (alert) => {
            finished.push(alert.handle);
            resolve();
        });
    });
    const stop = on("*", (alert) => all.push(alert.type), { interval_ms: 1 });
    await done;
    stop();
    expect(finished).toEqual([1]);
    expect(all).toEqual(["piece_finished", "torrent_finished"]);
    expect(() => on("nope" as "*", () => undefined)).toThrow("InvalidAlertType");
});

test("alert emitter reports listener failures and still delivers the rest of the batch", async () => {
    const on = alert_emitter(
        fake_pop([
            { alerts: [piece, sample], dropped_total: 0n, pending: 0 },
            { alerts: [sample], dropped_total: 0n, pending: 0 },
        ])
    );
    const errors: string[] = [];
    const delivered: string[] = [];
    let finished_count = 0;
    const done = new Promise<void>((resolve) => {
        on(
            "*",
            (alert) => {
                delivered.push(alert.type);
                if (alert.type === "piece_finished") {
                    throw new Error("ListenerFailure");
                }
                finished_count += 1;
                if (finished_count === 2) {
                    resolve();
                }
            },
            { interval_ms: 1, on_error: (error) => errors.push(error.message) }
        );
    });
    await done;
    expect(delivered).toEqual(["piece_finished", "torrent_finished", "torrent_finished"]);
    expect(errors).toEqual(["ListenerFailure"]);
});

test("alert emitter keeps polling through busy and failed pops until the engine closes", async () => {
    const failure = (code: "EngineBusy" | "NativeFailure") =>
        Promise.resolve<Result<AlertBatch>>({
            data: null,
            error: { cause: null, code, message: code },
        });
    const replies = [
        failure("EngineBusy"),
        failure("NativeFailure"),
        failure("NativeFailure"),
        Promise.resolve<Result<AlertBatch>>({
            data: { alerts: [sample], dropped_total: 0n, pending: 0 },
            error: null,
        }),
    ];
    const closed = fake_pop([]);
    const pop = () => replies.shift() ?? closed();
    const on = alert_emitter(pop);
    const errors: string[] = [];
    const delivered = new Promise<string>((resolve) => {
        on("torrent_finished", (alert) => resolve(alert.type), {
            interval_ms: 1,
            on_error: (error) => errors.push(error.code),
        });
    });
    expect(await delivered).toBe("torrent_finished");
    expect(errors).toEqual(["NativeFailure"]);
});

test("alert codec resolves tracker index url and message from the text tail", () => {
    const url = encoder.encode("http://t/announce");
    const message = encoder.encode("busy");
    const records = [
        record(13, 4, (view, bytes) => {
            bytes[1] = 1;
            view.setUint32(20, 0, true);
            view.setUint32(24, 2, true);
            view.setUint32(32, 3, true);
            view.setUint32(36, 0, true);
            view.setUint32(40, url.length, true);
            view.setUint32(44, message.length, true);
            view.setUint32(48, 12, true);
            view.setUint32(52, 3, true);
            view.setUint32(56, 1800, true);
        }),
        record(14, 4, (view) => {
            view.setUint32(20, 5, true);
            view.setUint32(32, 1, true);
        }),
    ];
    const head = alert_batch(records);
    const bytes = new Uint8Array(head.length + url.length + message.length);
    bytes.set(head);
    bytes.set(url, head.length);
    bytes.set(message, head.length + url.length);
    new DataView(bytes.buffer).setUint32(24, url.length + message.length, true);
    const decoded = decode_alerts(bytes);
    const [warning, scrape] = decoded.alerts;
    expect(warning?.type).toBe("tracker_warning");
    if (warning?.type === "tracker_warning") {
        expect(warning.tracker_index).toBe(3);
        expect(warning.tracker_url).toBe("http://t/announce");
        expect(warning.message).toBe("busy");
        expect(warning.announces).toBe(2);
        expect([warning.seeds, warning.leechers, warning.interval_s]).toEqual([12, 3, 1800]);
    }
    if (scrape?.type === "scrape_reply") {
        expect(scrape.tracker_index).toBe(1);
        expect(scrape.tracker_url).toBeNull();
        expect(scrape.complete).toBe(5);
    } else {
        throw new Error("expected scrape_reply");
    }
    expect(() => decode_alerts(bytes.subarray(0, bytes.length - 1))).toThrow("InvalidAlertBatch");
    new DataView(bytes.buffer).setUint32(32 + 40, 999, true);
    expect(() => decode_alerts(bytes)).toThrow("InvalidAlertRecord");
});

test("alert codec decodes state updates session stats dht stats and source alerts", () => {
    const counters = new Uint8Array(session_counters.length * 8);
    const counter_view = new DataView(counters.buffer);
    counter_view.setBigUint64(session_counters.indexOf("ses.num_piece_passed") * 8, 12n, true);
    counter_view.setBigUint64(session_counters.indexOf("dht.dht_bytes_out") * 8, 2n ** 40n, true);
    const records = [
        record(42, 2, (view) => {
            view.setUint32(20, 3, true);
            view.setUint32(24, 0b10_0001, true);
            view.setUint32(28, 500_000, true);
            view.setUint32(40, 4, true);
            view.setInt32(48, -1, true);
            view.setBigUint64(72, 2n ** 33n, true);
        }),
        record(43, 0, (view, bytes) => {
            bytes[1] = 2;
            view.setUint32(20, 1, true);
            view.setUint32(24, session_counters.length, true);
            view.setUint32(36, 0, true);
            view.setUint32(40, counters.length, true);
        }),
        record(44, 0, (view) => {
            view.setUint32(20, 8, true);
            view.setUint32(32, 2, true);
            view.setBigUint64(64, 2n ** 34n, true);
        }),
        record(45, 2, (view, bytes) => {
            bytes[2] = 2;
            view.setUint32(32, 1, true);
        }),
        record(47, 2, (view, bytes) => {
            view.setUint32(20, 3, true);
            bytes[48] = 4;
            view.setUint16(50, 6881, true);
            bytes.set([10, 0, 0, 1], 52);
        }),
        record(39, 2, (view) => view.setUint32(20, 5, true)),
    ];
    const head = alert_batch(records);
    const bytes = new Uint8Array(head.length + counters.length);
    bytes.set(head);
    bytes.set(counters, head.length);
    new DataView(bytes.buffer).setUint32(24, counters.length, true);
    const [update, stats, dht, announce, snubbed, renamed] = decode_alerts(bytes).alerts;
    if (update?.type !== "state_update") {
        throw new Error("expected state_update");
    }
    expect(update.status).toMatchObject({
        num_peers: 4,
        paused: true,
        progress: 0.5,
        queue_position: -1,
        seed_limit_reached: true,
        state: "downloading",
        total_wanted_done_bytes: 2n ** 33n,
    });
    expect(update.categories).toEqual(["status"]);
    if (stats?.type !== "session_stats") {
        throw new Error("expected session_stats");
    }
    expect(stats.counters["ses.num_piece_passed"]).toBe(12n);
    expect(stats.counters["dht.dht_bytes_out"]).toBe(2n ** 40n);
    expect(stats.categories).toEqual([]);
    expect(dht?.type === "dht_stats" && dht.stats).toMatchObject({
        bytes_out: 2n ** 34n,
        nodes_ip4: 8,
        torrents: 2,
    });
    expect(announce?.type === "tracker_announce" && announce.event).toBe("started");
    expect(snubbed?.type === "peer_snubbed" && snubbed.endpoint).toEqual({
        address: "10.0.0.1",
        port: 6881,
    });
    expect(renamed?.type === "file_renamed" && renamed.file_index).toBe(5);
    expect(alert_categories("storage_moved_failed")).toEqual(["error", "storage"]);
    expect(alert_categories("lsd_peer")).toEqual(["peer"]);
    new DataView(bytes.buffer).setUint32(32 + 80 + 24, 3, true);
    expect(() => decode_alerts(bytes)).toThrow("InvalidAlertRecord");
});

test("post alert acknowledgements carry the requested kind and posted count", () => {
    expect(alert_operations.post_alerts).toBe(117);
    const ack = new Uint8Array(16);
    const view = new DataView(ack.buffer);
    ack.set(encoder.encode("ZTK1"));
    view.setUint32(4, 9, true);
    view.setUint32(8, 1, true);
    view.setUint32(12, 3, true);
    expect(decode_post_ack(ack)).toEqual({ kind: 1, posted: 3, session_id: 9 });
    expect(() => decode_post_ack(ack.subarray(0, 12))).toThrow("InvalidAlertPost");
    ack[0] = 0x41;
    expect(() => decode_post_ack(ack)).toThrow("InvalidAlertPost");
});

test("alert codec decodes block, DHT item, connection and service alerts", () => {
    const kind = (type: string) => alert_types.indexOf(type as Alert["type"]) + 1;
    const decoded = decode_alerts(
        alert_batch([
            record(kind("block_timeout"), 2, (view, bytes) => {
                view.setUint32(20, 4, true);
                view.setUint32(24, 9, true);
                bytes[48] = 4;
                view.setUint16(50, 7000, true);
                bytes.set([127, 0, 0, 1], 52);
            }),
            record(kind("dht_mutable_item"), 0, (view) => {
                view.setUint32(20, 12, true);
                view.setBigInt64(32, -3n, true);
            }),
            record(kind("incoming_connection"), 0, (view, bytes) => {
                bytes[48] = 4;
                view.setUint16(50, 51_000, true);
                bytes.set([10, 0, 0, 2], 52);
            }),
            record(kind("url_seed"), 5, (view) => view.setUint32(20, 1, true)),
            record(kind("alerts_dropped"), 0, (view) => {
                view.setBigUint64(32, 2n, true);
                view.setBigUint64(48, 2n ** 1n, true);
            }),
        ])
    );
    const alerts = decoded.alerts as Alert[];
    const block = alerts[0] as Extract<Alert, { type: "block_timeout" }>;
    expect(block.type).toBe("block_timeout");
    expect(block.piece_index).toBe(4);
    expect(block.block_index).toBe(9);
    expect(block.endpoint?.port).toBe(7000);
    expect(block.categories).toEqual(["block_progress", "peer"]);
    const item = alerts[1] as Extract<Alert, { type: "dht_mutable_item" }>;
    expect(item.seq).toBe(-3n);
    expect(item.value_bytes).toBe(12);
    const incoming = alerts[2] as Extract<Alert, { type: "incoming_connection" }>;
    expect(incoming.endpoint?.address).toBe("10.0.0.2");
    expect(incoming.socket_type).toBe("tcp");
    const seed = alerts[3] as Extract<Alert, { type: "url_seed" }>;
    expect(seed.web_seed_index).toBe(1);
    const dropped = alerts[4] as Extract<Alert, { type: "alerts_dropped" }>;
    expect(dropped.dropped_types).toEqual(["udp_error"]);
});

test("alert codec decodes proxy association sources for socks5 and udp_error alerts", () => {
    const kind = (type: string) => alert_types.indexOf(type as Alert["type"]) + 1;
    const failed = error_code_names().indexOf("ProxyUdpAssociateFailed") + 1;
    const decoded = decode_alerts(
        alert_batch([
            record(kind("socks5"), 0, (view) => {
                view.setUint32(16, failed, true);
                view.setUint32(20, 1, true);
                view.setUint32(24, 2, true);
                view.setUint32(28, 3, true);
            }),
            record(kind("socks5"), 0, (view) => {
                view.setUint32(20, 3, true);
                view.setUint32(24, 1, true);
            }),
            record(kind("udp_error"), 0, () => undefined),
        ])
    );
    const alerts = decoded.alerts as Alert[];
    const refused = alerts[0] as Extract<Alert, { type: "socks5" }>;
    expect(refused.error).toBe("ProxyUdpAssociateFailed");
    expect(refused.source).toBe("dht");
    expect(refused.proxy_association).toBe("retrying");
    expect(refused.proxy_retries).toBe(3);
    const recovered = alerts[1] as Extract<Alert, { type: "socks5" }>;
    expect(recovered.source).toBe("utp");
    expect(recovered.proxy_association).toBe("up");
    const plain = alerts[2] as Extract<Alert, { type: "udp_error" }>;
    expect(plain.source).toBeNull();
    expect(plain.proxy_association).toBeNull();
    for (const [offset, value] of [
        [20, 5],
        [24, 3],
    ] as const) {
        const bad = record(kind("socks5"), 0, (view) => {
            view.setUint32(20, 1, true);
            view.setUint32(offset, value, true);
        });
        expect(() => decode_alerts(alert_batch([bad]))).toThrow("InvalidAlertRecord");
    }
});
