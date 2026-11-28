import { expect, test } from "bun:test";
import {
    decode_dht_listener_snapshot,
    encode_dht_listener_command,
} from "../src/dht_listener_codec.ts";
import {
    decode_dht_operation_status,
    encode_dht_operation_command,
    encode_dht_operation_start,
} from "../src/dht_operation_codec.ts";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { btih_magnet, is_mutable_magnet, mutable_source_link } from "../src/magnet_link.ts";
import type { DhtListenerOptions } from "../src/types.ts";

const encoder = new TextEncoder();
const decoder = new TextDecoder();

function packet(): Uint8Array {
    const bytes = new Uint8Array(288);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTD1"));
    view.setUint32(4, 9, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 3, true);
    view.setUint32(248, 6882, true);
    view.setUint32(252, 6, true);
    bytes[271] = 1;
    view.setUint32(16, 6881, true);
    view.setUint32(20, 4, true);
    bytes.set([127, 0, 0, 1], 24);
    bytes.fill(0xaa, 40, 60);
    view.setUint32(68, 2576, true);
    view.setUint32(72, 61, true);
    view.setUint32(76, 3, true);
    view.setUint32(80, 1, true);
    for (let index = 0; index < 20; index += 1) {
        view.setBigUint64(88 + index * 8, 2n ** 60n + BigInt(index), true);
    }
    return bytes;
}

function open_packet(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(encoder.encode("ZTS1"));
    new DataView(bytes.buffer).setUint32(4, 9, true);
    return bytes;
}

test("DHT listener codec encodes exact bounded start, snapshot and stop requests", () => {
    const bytes = encode_dht_listener_command(18, 9, {
        bootstrap: "[::1]:9001",
        listen_address: "127.0.0.1:0",
        listen_address_ip6: "[::1]:0",
    });
    const view = new DataView(bytes.buffer);
    expect(decoder.decode(bytes.subarray(0, 4))).toBe("ZTE1");
    expect(view.getUint32(4, true)).toBe(18);
    expect(view.getUint32(8, true)).toBe(0);
    expect(view.getUint32(12, true)).toBe(11);
    expect(view.getUint32(16, true)).toBe(10);
    expect(view.getUint32(20, true)).toBe(7);
    expect([...bytes.subarray(24, 36)]).toEqual(Array.from({ length: 12 }, () => 0));
    expect(view.getUint32(36, true)).toBe(9);
    expect(decoder.decode(bytes.subarray(40))).toBe("127.0.0.1:0[::1]:9001[::1]:0");
    for (const operation of [19, 20] as const) {
        const request = encode_dht_listener_command(operation, 9);
        expect(request.byteLength).toBe(40);
        expect(new DataView(request.buffer).getUint32(4, true)).toBe(operation);
        expect([...request.subarray(8, 36)]).toEqual(Array.from({ length: 28 }, () => 0));
    }
});

test("DHT listener codec rejects malformed options and byte bounds before submission", () => {
    const invalid: unknown[] = [
        undefined,
        null,
        {},
        { listen_address: 42 },
        { listen_address: "" },
        { listen_address: "x\0y" },
        { listen_address: "x".repeat(129) },
        { listen_address: "é".repeat(65) },
        { listen_address: "\ud800" },
        { bootstrap: null, listen_address: "127.0.0.1:0" },
        { bootstrap: "", listen_address: "127.0.0.1:0" },
        { listen_address: "127.0.0.1:0", listen_address_ip6: "x".repeat(129) },
        { listen_address: "127.0.0.1:0", listen_address_ip6: "" },
        { listen_address: "127.0.0.1:0", read_only: 1 },
        { listen_address: "127.0.0.1:0", public_bootstrap: null },
        { listen_address: "x", public_bootstrap: { resolver: "x", timeout_ms: null } },
        { listen_address: "x", public_bootstrap: { resolver: "x", timeout_ms: 0 } },
        { listen_address: "x", public_bootstrap: { resolver: "x", timeout_ms: 1001 } },
        { listen_address: "127.0.0.1:0", public_address: "" },
    ];
    for (const options of invalid) {
        expect(() => encode_dht_listener_command(18, 9, options as DhtListenerOptions)).toThrow();
    }
    for (const session of [0, -1, 1.5, Number.NaN, 0x1_00_00_00_00]) {
        expect(() => encode_dht_listener_command(19, session)).toThrow("InvalidEngineSession");
    }
    expect(() => encode_dht_listener_command(19, 9, { listen_address: "x" })).toThrow();
    expect(() =>
        encode_dht_listener_command(18, 9, {
            listen_address: "127.0.0.1:0",
            listen_address_ip6: "x".repeat(128),
        })
    ).not.toThrow();
});

test("DHT listener codec keeps public discovery opt-in and bounds resolver deadline", () => {
    const bytes = encode_dht_listener_command(18, 9, {
        listen_address: "127.0.0.1:0",
        public_address: "8.8.8.8:6881",
        public_bootstrap: { resolver: "127.0.0.1:53", timeout_ms: 250 },
        read_only: true,
    });
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(8, true)).toBe(1);
    expect(view.getUint32(24, true)).toBe(12);
    expect(view.getUint32(28, true)).toBe(12);
    expect(view.getUint32(32, true)).toBe(250);
    expect(decoder.decode(bytes.subarray(40))).toBe("127.0.0.1:0127.0.0.1:538.8.8.8:6881");
    const defaults = encode_dht_listener_command(18, 9, {
        listen_address: "127.0.0.1:0",
        public_bootstrap: { resolver: "127.0.0.1:53" },
    });
    expect(new DataView(defaults.buffer).getUint32(32, true)).toBe(1000);
});

test("DHT listener codec preserves u64 counters, IPv4/IPv6 and immutable retained results", () => {
    const bytes = packet();
    const result = decode_dht_listener_snapshot(bytes);
    expect(result.session_id).toBe(9);
    expect(result.snapshot.bound_address).toBe("127.0.0.1:6881");
    expect(result.snapshot.bound_address_ip6).toBe("[::1]:6882");
    expect(result.snapshot.node_id).toBe("aa".repeat(20));
    expect(result.snapshot.received).toBe(2n ** 60n);
    expect(result.snapshot.routing_capacity_denied).toBe(2n ** 60n + 19n);
    expect(result.snapshot).toMatchObject({
        active: 3,
        error: null,
        phase: "listening",
        queued: 61,
        routing_nodes: 2576,
        torrents: 1,
    });
    expect(result.snapshot).toMatchObject({
        amplification_dropped: 2n ** 60n + 6n,
        network_errors: 2n ** 60n + 7n,
        protocol_dropped: 2n ** 60n + 5n,
        quota_admitted: 2n ** 60n + 8n,
        quota_global_denied: 2n ** 60n + 9n,
        quota_source_denied: 2n ** 60n + 10n,
        quota_sources_full: 2n ** 60n + 11n,
        received_bytes: 2n ** 60n + 2n,
        routing_failed: 2n ** 60n + 17n,
        routing_ignored: 2n ** 60n + 15n,
        routing_requests: 2n ** 60n + 18n,
        routing_responses: 2n ** 60n + 14n,
        routing_sent: 2n ** 60n + 12n,
        routing_sent_bytes: 2n ** 60n + 13n,
        routing_verified: 2n ** 60n + 16n,
        sent: 2n ** 60n + 1n,
        sent_bytes: 2n ** 60n + 3n,
        truncated: 2n ** 60n + 4n,
    });
    expect(Object.isFrozen(result)).toBe(true);
    expect(Object.isFrozen(result.snapshot)).toBe(true);
    bytes.fill(0);
    expect(result.snapshot.node_id).toBe("aa".repeat(20));
    expect(result.snapshot.received).toBe(2n ** 60n);
    const ipv6 = packet();
    new DataView(ipv6.buffer).setUint32(20, 6, true);
    ipv6.fill(0, 24, 40);
    ipv6[39] = 1;
    expect(decode_dht_listener_snapshot(ipv6).snapshot.bound_address).toBe("[::1]:6881");
});

test("DHT listener codec reports the proxy association behind a refused associate", () => {
    const idle = decode_dht_listener_snapshot(packet()).snapshot;
    expect(idle).toMatchObject({
        proxy_association: "none",
        proxy_last_error: null,
        proxy_retries: 0,
    });
    const bytes = packet();
    const view = new DataView(bytes.buffer);
    view.setUint32(272, 2, true);
    view.setUint32(276, 2487, true);
    view.setUint32(280, 2, true);
    const retrying = decode_dht_listener_snapshot(bytes).snapshot;
    expect(retrying.phase).toBe("listening");
    expect(retrying).toMatchObject({
        proxy_association: "retrying",
        proxy_last_error: "ProxyUdpAssociateFailed",
        proxy_retries: 2,
    });
    view.setUint32(272, 1, true);
    expect(decode_dht_listener_snapshot(bytes).snapshot.proxy_association).toBe("up");
});

test("DHT listener codec rejects truncations, unsupported flags and hostile framing", () => {
    const source = packet();
    for (let length = 0; length < source.byteLength; length += 1) {
        expect(() => decode_dht_listener_snapshot(source.subarray(0, length))).toThrow();
    }
    const mutations = [
        [4, 0],
        [8, 5],
        [12, 4],
        [16, 0],
        [16, 65_536],
        [20, 7],
        [28, 1],
        [60, 1],
        [64, 1],
        [68, 2577],
        [72, 65],
        [72, 62],
        [76, 4],
        [80, 65],
        [84, 1],
        [248, 0],
        [252, 4],
        [272, 3],
        [276, 0xff_ff],
        [284, 1],
    ] as const;
    for (const [offset, value] of mutations) {
        const bytes = packet();
        new DataView(bytes.buffer).setUint32(offset, value, true);
        expect(() => decode_dht_listener_snapshot(bytes)).toThrow();
    }
    const trailing = new Uint8Array(289);
    trailing.set(source);
    expect(() => decode_dht_listener_snapshot(trailing)).toThrow();
    const bad_magic = packet();
    bad_magic[0] = 0;
    expect(() => decode_dht_listener_snapshot(bad_magic)).toThrow();
    const no_bound = packet();
    new DataView(no_bound.buffer).setUint32(12, 2, true);
    no_bound.fill(0, 16, 40);
    expect(() => decode_dht_listener_snapshot(no_bound)).toThrow();
    const no_secondary = packet();
    new DataView(no_secondary.buffer).setUint32(12, 1, true);
    expect(() => decode_dht_listener_snapshot(no_secondary)).toThrow();
    no_secondary.fill(0, 248, 272);
    expect(decode_dht_listener_snapshot(no_secondary).snapshot.bound_address_ip6).toBeNull();
});

test("DHT listener codec rejects shared/detached input and preserves failure diagnostics", () => {
    expect(() => decode_dht_listener_snapshot(new Uint8Array(new SharedArrayBuffer(288)))).toThrow(
        "ExpectedUnsharedUint8Array"
    );
    const detached = packet();
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => decode_dht_listener_snapshot(detached)).toThrow("DetachedArrayBuffer");
    const message = encoder.encode("DiskFailure");
    const failed = new Uint8Array(288 + message.length);
    failed.set(packet());
    failed.set(message, 288);
    const view = new DataView(failed.buffer);
    view.setUint32(8, 4, true);
    view.setUint32(60, 1, true);
    view.setUint32(64, message.length, true);
    const { snapshot } = decode_dht_listener_snapshot(failed);
    expect(snapshot.error?.code).toBe("NativeFailure");
    expect(snapshot.error?.message).toBe("DiskFailure");
    expect(Object.isFrozen(snapshot.error)).toBe(true);
    failed[288] = 0xff;
    expect(() => decode_dht_listener_snapshot(failed)).toThrow();
});

test("DHT listener facade captures errors and validates sessions and closure", async () => {
    const operations: number[] = [];
    const state: { phase: number; start_phase: number; wrong_session: boolean } = {
        phase: 0,
        start_phase: 2,
        wrong_session: false,
    };
    const engine = wrap_engine(
        await create_engine_with((source, decode) => {
            const operation = new DataView(source.buffer).getUint32(4, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                return decode(open_packet());
            }
            const reply = packet();
            if (operation === 18) {
                state.phase = state.start_phase;
            }
            if (operation === 20) {
                state.phase = 0;
            }
            new DataView(reply.buffer).setUint32(8, state.phase, true);
            if (state.wrong_session) {
                new DataView(reply.buffer).setUint32(4, 10, true);
            }
            return decode(reply);
        })
    );
    expect((await engine.dht_snapshot()).data?.phase).toBe("stopped");
    expect((await engine.dht_start({ listen_address: "" })).error).not.toBeNull();
    expect(operations).toEqual([0, 19]);
    const first = await engine.dht_start({ listen_address: "127.0.0.1:0" });
    expect(first.error).toBeNull();
    expect((await engine.dht_snapshot()).data?.phase).toBe("listening");
    expect((await engine.dht_stop()).data?.phase).toBe("stopped");
    expect((await engine.dht_snapshot()).data?.phase).toBe("stopped");
    expect(operations).toEqual([0, 19, 18, 19, 20, 19]);
    state.wrong_session = true;
    expect((await engine.dht_snapshot()).error?.code).toBe("InvalidEngineSession");
    state.wrong_session = false;
    state.start_phase = 0;
    expect((await engine.dht_start({ listen_address: "127.0.0.1:0" })).error?.code).toBe(
        "InvalidDhtListenerSnapshot"
    );
    expect((await engine.close()).error).toBeNull();
    const count = operations.length;
    expect((await engine.dht_snapshot()).error?.code).toBe("EngineClosed");
    expect((await engine.dht_stop()).error?.code).toBe("EngineClosed");
    expect((await engine.dht_start({ listen_address: "127.0.0.1:0" })).error?.code).toBe(
        "EngineClosed"
    );
    expect(operations.length).toBe(count);
    expect(first.data?.received).toBe(2n ** 60n);
});

function operation_reply(
    job: number,
    phase: number,
    fill?: (view: DataView, bytes: Uint8Array) => Uint8Array
): Uint8Array {
    const header = new Uint8Array(136);
    const view = new DataView(header.buffer);
    header.set(encoder.encode("ZTQ1"));
    view.setUint32(4, 9, true);
    view.setUint32(8, job, true);
    view.setUint32(12, phase, true);
    if (!fill) {
        return header;
    }
    const payload = fill(view, header);
    view.setUint32(128, payload.byteLength, true);
    const bytes = new Uint8Array(136 + payload.byteLength);
    bytes.set(header);
    bytes.set(payload, 136);
    return bytes;
}

test("DHT operation codec encodes exact get put scrape and sample starts", () => {
    const target = "ab".repeat(20);
    const get = encode_dht_operation_start(9, {
        kind: "get_item",
        options: {
            bootstrap: "127.0.0.1:6881",
            mutable: true,
            salt: new Uint8Array([1, 2]),
            seq_min: 5n,
            target,
            timeout_ms: 3000,
        },
    });
    const view = new DataView(get.buffer);
    expect(decoder.decode(get.subarray(0, 4))).toBe("ZTE1");
    expect([4, 12, 16, 20, 24, 28, 32, 36].map((at) => view.getUint32(at, true))).toEqual([
        55, 1, 3000, 1000, 3, 14, 0, 9,
    ]);
    expect(get[40]).toBe(0xab);
    expect(view.getBigInt64(60, true)).toBe(5n);
    expect(view.getUint32(176, true)).toBe(2);
    expect(get.byteLength).toBe(184 + 14 + 2);
    expect(Array.from(get.subarray(198))).toEqual([1, 2]);
    const put = encode_dht_operation_start(9, {
        kind: "put_item",
        options: {
            signing: {
                cas: 1n,
                key: new Uint8Array(32).fill(4),
                seq: 2n,
                signature: new Uint8Array(64).fill(5),
            },
            value: encoder.encode("3:abc"),
        },
    });
    const put_view = new DataView(put.buffer);
    expect(put_view.getUint32(24, true)).toBe(12);
    expect(put_view.getUint32(32, true)).toBe(5);
    expect(put_view.getBigInt64(68, true)).toBe(1n);
    expect(put[76]).toBe(4);
    expect(put[171]).toBe(5);
    expect(decoder.decode(put.subarray(184))).toBe("3:abc");
    const sample = encode_dht_operation_start(9, {
        kind: "sample_infohashes",
        options: { queries_max: 8, reset: true, target },
    });
    expect(new DataView(sample.buffer).getUint32(172, true)).toBe(8);
    expect(new DataView(sample.buffer).getUint32(24, true)).toBe(16);
    const poll = encode_dht_operation_command(56, 9, 4);
    expect(new DataView(poll.buffer).getUint32(8, true)).toBe(4);
    expect(() =>
        encode_dht_operation_start(9, { kind: "scrape", options: { info_hash: "zz" } })
    ).toThrow("InvalidDhtOperation");
    expect(() =>
        encode_dht_operation_start(9, {
            kind: "get_item",
            options: { seq_min: 1n, target },
        })
    ).toThrow("DhtItemKindMismatch");
    expect(() =>
        encode_dht_operation_start(9, {
            kind: "put_item",
            options: { value: new Uint8Array(1001) },
        })
    ).toThrow("InvalidDhtOperation");
    expect(() =>
        encode_dht_operation_start(9, {
            kind: "scrape",
            options: { info_hash: target, timeout_ms: 60_001 },
        })
    ).toThrow("InvalidTimeout");
    expect(() => encode_dht_operation_command(56, 9, 0)).toThrow("InvalidDhtOperation");
});

test("DHT operation codec decodes bounded outcomes and rejects hidden state", () => {
    const item = decode_dht_operation_status(
        operation_reply(4, 1, (view, bytes) => {
            view.setUint32(16, 1, true);
            view.setUint32(20, 7, true);
            view.setBigInt64(24, 3n, true);
            bytes.fill(1, 32, 64);
            bytes.fill(2, 64, 128);
            return encoder.encode("3:abc");
        })
    );
    expect(item.outcome).toMatchObject({
        item: { key: "01".repeat(32), seq: 3n },
        kind: "get_item",
    });
    const samples = decode_dht_operation_status(
        operation_reply(4, 1, (view) => {
            view.setUint32(16, 4, true);
            view.setUint32(20, 8, true);
            view.setUint32(24, 2, true);
            view.setUint32(28, 3, true);
            return new Uint8Array(40).fill(0xcd);
        })
    );
    expect(samples.outcome).toEqual({
        kind: "sample_infohashes",
        samples: {
            full: true,
            infohashes: ["cd".repeat(20), "cd".repeat(20)],
            queried: 3,
            responded: 0,
            skipped: 0,
        },
    });
    const scrape = decode_dht_operation_status(
        operation_reply(4, 1, (view) => {
            view.setUint32(16, 3, true);
            view.setFloat64(24, 1.5, true);
            view.setFloat64(32, 2.5, true);
            view.setUint32(40, 3, true);
            return new Uint8Array();
        })
    );
    expect(scrape.outcome).toEqual({
        estimate: { peers: 2.5, responders: 3, seeds: 1.5 },
        kind: "scrape",
    });
    const running = operation_reply(4, 0);
    expect(decode_dht_operation_status(running).outcome).toBeNull();
    running[50] = 1;
    expect(() => decode_dht_operation_status(running)).toThrow("InvalidDhtOperationSnapshot");
    const truncated = operation_reply(4, 1, (view) => {
        view.setUint32(16, 4, true);
        view.setUint32(24, 2, true);
        return new Uint8Array(20);
    });
    expect(() => decode_dht_operation_status(truncated)).toThrow("InvalidDhtOperationSnapshot");
    const put = operation_reply(4, 1, (view) => {
        view.setUint32(16, 2, true);
        view.setUint32(24, 1, true);
        view.setUint32(28, 2, true);
        return new Uint8Array();
    });
    expect(() => decode_dht_operation_status(put)).toThrow("InvalidDhtOperationSnapshot");
});

test("engine DHT operations poll serialize and release failed native jobs", async () => {
    const operations: number[] = [];
    let polls = 0;
    const engine = wrap_engine(
        await create_engine_with((source, decode) => {
            const view = new DataView(source.buffer, source.byteOffset, source.byteLength);
            const operation = view.getUint32(4, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                return decode(open_packet());
            }
            if (operation === 55) {
                return decode(operation_reply(operations.length, 0));
            }
            const job = view.getUint32(8, true);
            if (operation === 57) {
                return decode(operation_reply(job, 2));
            }
            polls += 1;
            if (polls === 1) {
                return decode(operation_reply(job, 0));
            }
            if (polls === 2) {
                return decode(
                    operation_reply(job, 1, (reply) => {
                        reply.setUint32(16, 3, true);
                        return new Uint8Array();
                    })
                );
            }
            return decode(
                operation_reply(job, 1, (reply) => {
                    reply.setUint32(16, 1, true);
                    return new Uint8Array();
                })
            );
        })
    );
    const target = "00".repeat(20);
    const [scrape, mismatch] = await Promise.all([
        engine.dht_scrape({ info_hash: target }),
        engine.dht_sample_infohashes({ target }),
    ]);
    expect(scrape.data).toEqual({ peers: 0, responders: 0, seeds: 0 });
    expect(mismatch.error?.code).toBe("InvalidDhtOperationSnapshot");
    expect(operations).toEqual([0, 55, 56, 56, 55, 56]);
    expect((await engine.close()).error).toBeNull();
    expect((await engine.dht_get_item({ target })).error?.code).toBe("EngineClosed");
});

const mutable_key = "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e";
const mutable_uri =
    `magnet:?xs=urn:btpk:${mutable_key}&s=6e&dn=My%20Show` +
    "&tr=udp%3A%2F%2Ft.example%3A80&x.pe=10.0.0.1:6881&ws=http%3A%2F%2Fw%2F&kt=x#frag";

test("BEP46 magnet helpers reduce sources and rebuild exact topic links", () => {
    expect(is_mutable_magnet(mutable_uri)).toBe(true);
    expect(is_mutable_magnet(`magnet:?xt=urn:btih:${"a".repeat(40)}&xs=urn:btpk:x`)).toBe(false);
    expect(mutable_source_link(mutable_uri)).toBe(`magnet:?xs=urn:btpk:${mutable_key}&s=6e`);
    expect(btih_magnet(mutable_uri, "c".repeat(40))).toBe(
        `magnet:?xt=urn:btih:${"c".repeat(40)}&dn=My%20Show` +
            "&tr=udp%3A%2F%2Ft.example%3A80&x.pe=10.0.0.1:6881&ws=http%3A%2F%2Fw%2F"
    );
    expect(() => mutable_source_link("magnet:?dn=x")).toThrow("MissingPublicKey");
    expect(() => mutable_source_link("http://x")).toThrow("InvalidScheme");
    expect(() => btih_magnet(mutable_uri, "zz")).toThrow("InvalidInfoHash");
});

test("DHT operation codec encodes mutable torrent resolution and decodes updates", () => {
    const plain = encode_dht_operation_start(9, {
        kind: "resolve_mutable_torrent",
        options: { uri: mutable_uri },
    });
    const view = new DataView(plain.buffer);
    expect([12, 24, 32].map((at) => view.getUint32(at, true))).toEqual([5, 0, 89]);
    expect(decoder.decode(plain.subarray(184))).toBe(`magnet:?xs=urn:btpk:${mutable_key}&s=6e`);
    expect(plain.subarray(40, 172).every((byte) => byte === 0)).toBe(true);
    const known = encode_dht_operation_start(9, {
        kind: "resolve_mutable_torrent",
        options: { known: { info_hash: "ef".repeat(20), seq: 7n }, uri: mutable_uri },
    });
    const known_view = new DataView(known.buffer);
    expect(known_view.getUint32(24, true)).toBe(2);
    expect(known[59]).toBe(0xef);
    expect(known_view.getBigInt64(60, true)).toBe(7n);
    expect(() =>
        encode_dht_operation_start(9, {
            kind: "resolve_mutable_torrent",
            options: { known: { info_hash: "ef".repeat(20), seq: -1n }, uri: mutable_uri },
        })
    ).toThrow("DhtItemSequenceInvalid");
    const reply = (update: number, tail = 0) =>
        operation_reply(4, 1, (reply_view, bytes) => {
            reply_view.setUint32(16, 5, true);
            reply_view.setUint32(20, update, true);
            reply_view.setBigInt64(24, 12n, true);
            bytes.fill(0x5c, 32, 52);
            bytes[52] = tail;
            return new Uint8Array();
        });
    expect(decode_dht_operation_status(reply(2)).outcome).toEqual({
        kind: "resolve_mutable_torrent",
        resolution: { info_hash: "5c".repeat(20), seq: 12n, update: "republished" },
    });
    expect(() => decode_dht_operation_status(reply(4))).toThrow("InvalidDhtOperationSnapshot");
    expect(() => decode_dht_operation_status(reply(1, 1))).toThrow("InvalidDhtOperationSnapshot");
});

function transfer_packet(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(encoder.encode("ZTS1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 9, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 1, true);
    return bytes;
}

function mutable_engine(updates: number[], starts: string[]) {
    return create_engine_with((source, decode) => {
        const view = new DataView(source.buffer, source.byteOffset, source.byteLength);
        const operation = view.getUint32(4, true);
        if (operation === 0 || operation === 6) {
            return decode(open_packet());
        }
        if (operation === 1 || operation === 2) {
            if (operation === 1) {
                starts.push(decoder.decode(source));
            }
            return decode(transfer_packet());
        }
        if (operation === 55) {
            return decode(operation_reply(3, 0));
        }
        const update = updates.shift() ?? 3;
        return decode(
            operation_reply(3, 1, (reply_view, bytes) => {
                reply_view.setUint32(16, 5, true);
                reply_view.setUint32(20, update, true);
                reply_view.setBigInt64(24, BigInt(update), true);
                bytes.fill(update, 32, 52);
                return new Uint8Array();
            })
        );
    });
}

test("engine add_magnet resolves BEP46 links and watch reports changed info hashes", async () => {
    const starts: string[] = [];
    const engine = wrap_engine(await mutable_engine([1, 1, 3, 2], starts));
    const added = await engine.add_magnet(mutable_uri, { output_path: "out" });
    expect(added.error).toBeNull();
    expect(added.data?.mutable).toEqual({ info_hash: "01".repeat(20), seq: 1n });
    expect(added.data?.magnet.startsWith(`magnet:?xt=urn:btih:${"01".repeat(20)}&dn=`)).toBe(true);
    expect(starts[0]?.includes(`xt=urn:btih:${"01".repeat(20)}`)).toBe(true);
    const updates: string[] = [];
    const watched = await engine.watch_mutable_torrent(mutable_uri, {
        interval_ms: 1000,
        on_update: (resolution) => updates.push(resolution.update),
    });
    expect(watched.error).toBeNull();
    await new Promise((resolve) => setTimeout(resolve, 30));
    watched.data?.stop();
    expect(updates).toEqual(["changed"]);
    const invalid = await engine.watch_mutable_torrent(mutable_uri, {
        interval_ms: 10,
        on_update: () => undefined,
    });
    expect(invalid.error?.code).toBe("InvalidTimeout");
    const classic = await engine.add_magnet(`magnet:?xt=urn:btih:${"a".repeat(40)}`, {
        output_path: "out",
    });
    expect(classic.data?.mutable).toBeNull();
    expect(starts.length).toBe(2);
});

test("DHT operation codec encodes BEP46 publish requests and decodes publications", () => {
    const seed = new Uint8Array(32).fill(0x21);
    const automatic = encode_dht_operation_start(9, {
        kind: "publish_mutable_torrent",
        options: { info_hash: "3c".repeat(20), salt: encoder.encode("feed"), seed },
    });
    const view = new DataView(automatic.buffer);
    expect([12, 24, 32, 176].map((at) => view.getUint32(at, true))).toEqual([6, 0, 0, 4]);
    expect(automatic[59]).toBe(0x3c);
    expect(automatic[107]).toBe(0x21);
    expect(automatic.subarray(60, 76).every((byte) => byte === 0)).toBe(true);
    expect(decoder.decode(automatic.subarray(184))).toBe("feed");
    const explicit = encode_dht_operation_start(9, {
        kind: "publish_mutable_torrent",
        options: { cas: 3n, info_hash: "3c".repeat(20), seed, seq: 4n },
    });
    const explicit_view = new DataView(explicit.buffer);
    expect(explicit_view.getUint32(24, true)).toBe(10);
    expect(explicit_view.getBigInt64(60, true)).toBe(4n);
    expect(explicit_view.getBigInt64(68, true)).toBe(3n);
    expect(() =>
        encode_dht_operation_start(9, {
            kind: "publish_mutable_torrent",
            options: { info_hash: "3c".repeat(20), seed: new Uint8Array(31) },
        })
    ).toThrow("InvalidDhtOperation");
    const reply = (tail = 0) =>
        operation_reply(4, 1, (reply_view, bytes) => {
            reply_view.setUint32(16, 6, true);
            reply_view.setUint32(24, 3, true);
            reply_view.setUint32(28, 2, true);
            reply_view.setBigInt64(40, 5n, true);
            bytes.fill(8, 48, 68);
            bytes.fill(9, 68, 100);
            bytes[100] = tail;
            return new Uint8Array();
        });
    expect(decode_dht_operation_status(reply()).outcome).toEqual({
        kind: "publish_mutable_torrent",
        publication: {
            info_hash: "08".repeat(20),
            key: "09".repeat(32),
            put: { acknowledged: 2, attempted: 3, failure_code: null, rejected: 0 },
            seq: 5n,
            uri: `magnet:?xs=urn:btpk:${"09".repeat(32)}`,
        },
    });
    expect(() => decode_dht_operation_status(reply(1))).toThrow("InvalidDhtOperationSnapshot");
});

function publish_engine(requests: DataView[]) {
    return create_engine_with((source, decode) => {
        const view = new DataView(source.buffer, source.byteOffset, source.byteLength);
        const operation = view.getUint32(4, true);
        if (operation === 0 || operation === 6) {
            return decode(open_packet());
        }
        if (operation === 55) {
            requests.push(new DataView(source.slice().buffer));
            return decode(operation_reply(requests.length, 0));
        }
        const request = requests.at(-1) as DataView;
        const flags = request.getUint32(24, true);
        const seq = flags % 4 >= 2 ? request.getBigInt64(60, true) : 1n;
        return decode(
            operation_reply(requests.length, 1, (reply_view, bytes) => {
                reply_view.setUint32(16, 6, true);
                reply_view.setUint32(24, 1, true);
                reply_view.setUint32(28, 1, true);
                reply_view.setBigInt64(40, seq, true);
                bytes.set(new Uint8Array(request.buffer, 40, 20), 48);
                bytes.fill(0x77, 68, 100);
                return new Uint8Array();
            })
        );
    });
}

test("engine publish_mutable_torrent signs, updates with CAS and republishes on a timer", async () => {
    const requests: DataView[] = [];
    const engine = wrap_engine(await publish_engine(requests));
    const published: bigint[] = [];
    const publisher = await engine.publish_mutable_torrent({
        info_hash: "aa".repeat(20),
        interval_ms: 1000,
        on_publish: (publication) => published.push(publication.seq),
        salt: encoder.encode("n"),
        seed: new Uint8Array(32).fill(1),
    });
    expect(publisher.error).toBeNull();
    expect(publisher.data?.uri).toBe(`magnet:?xs=urn:btpk:${"77".repeat(32)}&s=6e`);
    expect(publisher.data?.current().seq).toBe(1n);
    expect(requests[0]?.getUint32(24, true)).toBe(0);
    const updated = await publisher.data?.update("bb".repeat(20));
    expect(updated?.data?.info_hash).toBe("bb".repeat(20));
    expect(updated?.data?.seq).toBe(2n);
    expect(requests[1]?.getUint32(24, true)).toBe(10);
    expect(requests[1]?.getBigInt64(68, true)).toBe(1n);
    const again = await publisher.data?.republish();
    expect(again?.data?.seq).toBe(2n);
    expect(requests[2]?.getUint32(24, true)).toBe(2);
    expect(published).toEqual([2n, 2n]);
    publisher.data?.stop();
    expect((await publisher.data?.update("cc".repeat(20)))?.error?.code).toBe("Canceled");
    const invalid = await engine.publish_mutable_torrent({
        info_hash: "aa".repeat(20),
        interval_ms: 10,
        seed: new Uint8Array(32),
    });
    expect(invalid.error?.code).toBe("InvalidTimeout");
    const direct = await engine.dht_publish_mutable_torrent({
        info_hash: "dd".repeat(20),
        seed: new Uint8Array(32).fill(2),
        seq: 9n,
    });
    expect(direct.data?.seq).toBe(9n);
    expect(direct.data?.uri).toBe(`magnet:?xs=urn:btpk:${"77".repeat(32)}`);
});
