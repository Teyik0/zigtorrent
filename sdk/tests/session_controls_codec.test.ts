import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import {
    decode_check,
    decode_ip_filter,
    decode_peer_class,
    decode_resume,
    encode_check,
    encode_ip_filter,
    encode_peer_class,
    encode_port_filter,
    encode_resume_directory,
    encode_start_extensions,
    parse_ip,
} from "../src/session_controls_codec.ts";

const encoder = new TextEncoder();

function view(bytes: Uint8Array): DataView {
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

test("session controls codec: IP rules encode exact families flags and reject hostile input", () => {
    const bytes = encode_ip_filter(7, [
        { first: "10.0.0.0", flags: 1, last: "10.255.255.255" },
        { first: "::ffff:1.2.3.4", flags: 0, last: "2001:db8::ffff" },
    ]);
    const fields = view(bytes);
    expect(bytes.length).toBe(40 + 2 * 40);
    expect(fields.getUint32(4, true)).toBe(61);
    expect(fields.getUint32(16, true)).toBe(2);
    expect(fields.getUint32(40, true)).toBe(4);
    expect(fields.getUint32(44, true)).toBe(1);
    expect(Array.from(bytes.subarray(64, 68))).toEqual([10, 255, 255, 255]);
    expect(fields.getUint32(80, true)).toBe(6);
    expect(Array.from(bytes.subarray(88 + 10, 88 + 16))).toEqual([255, 255, 1, 2, 3, 4]);
    expect(Array.from(parse_ip("::").bytes)).toEqual(new Array(16).fill(0));
    expect(parse_ip("fe80::1").bytes[15]).toBe(1);
    for (const address of ["1.2.3", "256.0.0.1", "1::2::3", "fe80::1%en0", "hostname", ""]) {
        expect(() => parse_ip(address)).toThrow("InvalidIpFilterRange");
    }
    expect(() => encode_ip_filter(7, [{ first: "1.1.1.1", flags: 1, last: "::1" }])).toThrow(
        "InvalidIpFilterRange"
    );
    expect(() => encode_ip_filter(7, [{ first: "1.1.1.1", flags: 2, last: "1.1.1.1" }])).toThrow(
        "InvalidIpFilterFlags"
    );
    expect(() => encode_ip_filter(0, [])).toThrow("InvalidEngineSession");
    const ports = view(encode_port_filter(7, [{ first: 1, flags: 1, last: 1023 }]));
    expect(ports.getUint32(12, true)).toBe(1);
    expect(ports.getUint16(42, true)).toBe(1023);
    expect(() => encode_port_filter(7, [{ first: 9, flags: 1, last: 8 }])).toThrow(
        "InvalidPortFilterRange"
    );
});

test("session controls codec: classes checks and resume frames validate every field", () => {
    const set = view(encode_peer_class(7, "local", { upload_limit_bytes_s: 100 }));
    expect(set.getUint32(4, true)).toBe(63);
    expect(set.getUint32(12, true)).toBe(3);
    expect(set.getInt32(20, true)).toBe(-1);
    expect(set.getUint32(24, true)).toBe(1);
    expect(() => encode_peer_class(7, "other" as "tcp")).toThrow("InvalidPeerClass");
    expect(() => encode_peer_class(7, "tcp", { connection_limit_factor: 0 })).toThrow(
        "InvalidPeerClass"
    );
    const reply = new Uint8Array(32);
    reply.set(encoder.encode("ZTPC"));
    view(reply).setUint32(4, 7, true);
    view(reply).setUint32(8, 1, true);
    view(reply).setInt32(12, 5, true);
    view(reply).setUint32(24, 100, true);
    view(reply).setUint32(28, 0x02_01, true);
    const decoded = decode_peer_class(reply);
    expect(decoded.name).toBe("tcp");
    expect(decoded.info.download_priority).toBe(2);
    view(reply).setUint32(20, 2, true);
    expect(() => decode_peer_class(reply)).toThrow("InvalidPeerClassSnapshot");
    expect(view(encode_check(7, "force", 3, 9)).getUint32(12, true)).toBe(9);
    expect(() => encode_check(7, "force", 3, 256)).toThrow("InvalidCheckPriority");
    expect(() => encode_check(7, "limit", 0, 0)).toThrow("InvalidCheckQueueLimit");
    const check = new Uint8Array(32);
    check.set(encoder.encode("ZTCQ"));
    view(check).setUint32(8, 3, true);
    view(check).setUint32(12, 1, true);
    view(check).setUint32(16, 1, true);
    view(check).setUint32(20, 2, true);
    expect(decode_check(check).position).toEqual({
        paused: false,
        position: 2,
        priority: 0,
        state: "checking",
    });
    view(check).setUint32(12, 3, true);
    expect(() => decode_check(check)).toThrow("InvalidCheckQueueSnapshot");
    const resume = new Uint8Array(24 + 3);
    resume.set(encoder.encode("ZTRD"));
    view(resume).setUint32(12, 3, true);
    resume.set([100, 101, 102], 24);
    expect(Array.from(decode_resume(resume).data)).toEqual([100, 101, 102]);
    view(resume).setUint32(12, 4, true);
    expect(() => decode_resume(resume)).toThrow("InvalidResumeSnapshot");
    expect(encode_resume_directory(7, null).length).toBe(40);
    expect(() => encode_resume_directory(7, "a\0b")).toThrow("InvalidOutputPath");
    const filter = new Uint8Array(48);
    filter.set(encoder.encode("ZTIF"));
    view(filter).setBigUint64(8, 9_007_199_254_740_993n, true);
    expect(decode_ip_filter(filter).snapshot.revision).toBe(9_007_199_254_740_993n);
    expect(() => decode_ip_filter(filter.subarray(0, 47))).toThrow("InvalidIpFilterSnapshot");
});

test("session controls codec: add-time file priorities ride the extension tail", () => {
    const inner = new Uint8Array(40);
    inner.set(encoder.encode("ZTE1"));
    const priorities = new Array(100).fill(0);
    priorities[70] = 7;
    const wrapped = encode_start_extensions(inner, 7, {
        file_priorities: priorities,
        resume_data: new Uint8Array([1, 2]),
    });
    const fields = view(wrapped);
    expect(fields.getUint32(8, true)).toBe(8 + 16);
    expect(fields.getUint32(16, true)).toBe(2);
    expect(fields.getUint32(40 + 52, true)).toBe(100);
    expect(wrapped.length).toBe(40 + 64 + 2 + 100 + 40);
    expect(wrapped[40 + 64 + 2 + 70]).toBe(7);
    expect(Array.from(wrapped.subarray(wrapped.length - 40, wrapped.length - 36))).toEqual(
        Array.from(encoder.encode("ZTE1"))
    );
    for (const values of [[], new Array(65_537).fill(0)]) {
        expect(() => encode_start_extensions(inner, 7, { file_priorities: values })).toThrow(
            "FilePriorityCountMismatch"
        );
    }
    for (const value of [8, -1, 1.5]) {
        expect(() => encode_start_extensions(inner, 7, { file_priorities: [value] })).toThrow(
            "InvalidFilePriority"
        );
    }
});

test("session controls codec: start extensions wrap inner requests only when needed", () => {
    const inner = new Uint8Array(40);
    inner.set(encoder.encode("ZTE1"));
    expect(encode_start_extensions(inner, 7, {})).toBe(inner);
    const wrapped = encode_start_extensions(inner, 7, {
        resume_data: new Uint8Array([1, 2, 3]),
        swarm: { choking: { unchoke_slots_limit: null }, share_mode: { ratio_target: 4 } },
        tracker: { announce_to_all_tiers: true, dns_policy: true, dns_policy_server: "1.1.1.1:53" },
    });
    const fields = view(wrapped);
    expect(fields.getUint32(4, true)).toBe(72);
    expect(fields.getUint32(8, true)).toBe(11);
    expect(fields.getUint32(12, true)).toBe(40);
    expect(fields.getUint32(16, true)).toBe(3);
    expect(fields.getUint32(20, true)).toBe(10);
    expect(fields.getUint32(36, true)).toBe(7);
    expect(fields.getUint32(40, true)).toBe(5);
    expect(fields.getUint32(48, true)).toBe(7);
    expect(fields.getUint32(60, true)).toBe(4);
    expect(fields.getUint16(66, true)).toBe(0xff_ff);
    expect(wrapped.length).toBe(40 + 64 + 10 + 3 + 40);
    const seed = view(encode_start_extensions(inner, 7, { choking: {}, seed_mode: true }));
    expect(seed.getUint32(8, true)).toBe(4);
    expect(seed.getUint32(84, true)).toBe(3);
    expect(() =>
        encode_start_extensions(inner, 7, { swarm: { max_out_request_queue: 2049 } })
    ).toThrow("InvalidSwarmOptions");
    const tuned = view(
        encode_start_extensions(inner, 7, { swarm: { enable_holepunch: false, peers_max: 32 } })
    );
    expect(tuned.getUint32(48, true)).toBe(1 + 8 + 16);
    expect(tuned.getUint32(88, true)).toBe(32);
    expect(tuned.getUint32(56, true)).toBe(2000);
    expect(view(encode_start_extensions(inner, 7, { swarm: {} })).getUint32(88, true)).toBe(0);
    const sequential = view(encode_start_extensions(inner, 7, { sequential_download: true }));
    expect(sequential.getUint32(8, true)).toBe(32);
    expect(sequential.getUint32(96, true)).toBe(1);
    expect(encode_start_extensions(inner, 7, { sequential_download: false })).toBe(inner);
    expect(() =>
        encode_start_extensions(inner, 7, { sequential_download: 1 as unknown as boolean })
    ).toThrow("InvalidEngineRequest");
    expect(
        view(encode_start_extensions(inner, 7, { swarm: { peers_max: 200 } })).getUint32(88, true)
    ).toBe(200);
    for (const peers_max of [0, 256, 1.5]) {
        expect(() => encode_start_extensions(inner, 7, { swarm: { peers_max } })).toThrow(
            "InvalidPeerLimit"
        );
    }
    expect(() => encode_start_extensions(inner, 7, { resume_data: new Uint8Array() })).toThrow(
        "InvalidResumeData"
    );
    expect(() =>
        encode_start_extensions(inner, 7, { choking: { algorithm: "other" as "rate_based" } })
    ).toThrow("InvalidChokerConfig");
});

test("session controls facade: engine methods own sessions handles and closed state", async () => {
    const operations: number[] = [];
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const operation = new DataView(request.buffer).getUint32(4, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                const reply = new Uint8Array(56);
                reply.set(encoder.encode("ZTS1"));
                view(reply).setUint32(4, 17, true);
                return decode(reply);
            }
            if (operation === 61 || operation === 62) {
                const reply = new Uint8Array(48);
                reply.set(encoder.encode("ZTIF"));
                view(reply).setUint32(4, 17, true);
                view(reply).setUint32(16, operation === 61 ? 1 : 0, true);
                return decode(reply);
            }
            if (operation >= 65 && operation <= 69) {
                const reply = new Uint8Array(32);
                reply.set(encoder.encode("ZTCQ"));
                view(reply).setUint32(4, 17, true);
                view(reply).setUint32(8, operation === 69 ? 0 : 4, true);
                view(reply).setUint32(12, operation === 67 ? 2 : 1, true);
                return decode(reply);
            }
            const reply = new Uint8Array(24 + 2);
            reply.set(encoder.encode("ZTRD"));
            view(reply).setUint32(4, 17, true);
            view(reply).setUint32(8, operation === 70 ? 4 : 0, true);
            view(reply).setUint32(12, 2, true);
            return decode(reply);
        })
    );
    const rules = [{ first: "203.0.113.0", flags: 1, last: "203.0.113.255" }];
    expect((await engine.set_ip_filter(rules)).data?.ranges_count).toBe(1);
    expect((await engine.ip_filter_snapshot()).data?.ranges_count).toBe(0);
    expect((await engine.force_recheck(4, 3)).data?.state).toBe("queued");
    expect((await engine.cancel_check(4)).data).toBe(true);
    expect((await engine.force_recheck(5)).error?.code).toBe("InvalidEngineHandle");
    expect((await engine.set_active_checking(2)).error).toBeNull();
    expect(Array.from((await engine.save_resume_data(4)).data ?? [])).toEqual([0, 0]);
    expect((await engine.save_resume_data(0)).error?.code).toBe("InvalidHandle");
    expect((await engine.close()).error).toBeNull();
    const count = operations.length;
    expect((await engine.set_port_filter([])).error?.code).toBe("EngineClosed");
    expect((await engine.peer_class("global")).error?.code).toBe("EngineClosed");
    expect(operations).toHaveLength(count);
});

test("session state codec: settings encode sorted libtorrent names and reject hostile input", async () => {
    const codec = await import("../src/session_state_codec.ts");
    const { decode_session_settings, decode_session_state, encode_load_state } = codec;
    const { encode_session_settings, encode_ssl_certificate } = codec;
    const state = encode_session_settings({
        allow_i2p_mixed: true,
        out_enc_policy: "forced",
        proxy_hostname: "127.0.0.1",
        proxy_port: 1080,
        proxy_type: "socks5",
    });
    expect(new TextDecoder().decode(state)).toBe(
        "d8:settingsd15:allow_i2p_mixedi1e14:out_enc_policyi0e14:proxy_hostname9:127.0.0.1" +
            "10:proxy_porti1080e10:proxy_typei2eee"
    );
    expect(decode_session_settings(state)).toEqual({
        allow_i2p_mixed: true,
        out_enc_policy: "forced",
        proxy_hostname: "127.0.0.1",
        proxy_port: 1080,
        proxy_type: "socks5",
    });
    expect(() => encode_session_settings({ proxy_type: "i2p" as never })).toThrow(
        "ProxyTypeUnsupported"
    );
    expect(() => encode_session_settings({ ssl_listen: 0 })).toThrow("InvalidSessionSettings");
    expect(() => encode_session_settings({ bogus: 1 } as never)).toThrow("InvalidSessionSettings");
    const load = encode_load_state(9, state);
    expect(view(load).getUint32(4, true)).toBe(74);
    expect(view(load).getUint32(12, true)).toBe(state.length);
    const certificate = encode_ssl_certificate(9, 3, "cert", "key!");
    expect(view(certificate).getUint32(4, true)).toBe(75);
    expect(view(certificate).getUint32(8, true)).toBe(3);
    expect(view(certificate).getUint32(16, true)).toBe(4);
    expect(() => encode_ssl_certificate(9, 3, "", "key")).toThrow("InvalidSslCertificate");
    const reply = new Uint8Array(16 + 2);
    reply.set(encoder.encode("ZTSS"));
    view(reply).setUint32(4, 9, true);
    view(reply).setUint32(12, 2, true);
    expect(Array.from(decode_session_state(reply).state)).toEqual([0, 0]);
    view(reply).setUint32(12, 3, true);
    expect(() => decode_session_state(reply)).toThrow("InvalidSessionState");
    expect(() => decode_session_settings(encoder.encode("d8:settingsdee"))).not.toThrow();
    expect(() => decode_session_settings(encoder.encode("de"))).toThrow("InvalidSessionState");
});

test("session state codec: DHT settings use libtorrent names and skip saved dht state", async () => {
    const { decode_session_settings, encode_load_state, encode_session_settings } = await import(
        "../src/session_state_codec.ts"
    );
    const settings = {
        dht_announce_interval: 900,
        dht_block_ratelimit: 16,
        dht_bootstrap_nodes: "dht.libtorrent.org:25401,router.bittorrent.com:6881",
        dht_max_dht_items: 64,
        dht_max_peers_reply: 100,
        dht_max_torrents: 256,
        dht_read_only: true,
        dht_upload_rate_limit: 8000,
        enable_dht: false,
    } as const;
    const state = encode_session_settings(settings);
    const text = new TextDecoder().decode(state);
    expect(text.startsWith("d8:settingsd21:dht_announce_intervali900e19:dht_block_ratelimit")).toBe(
        true
    );
    expect(text.endsWith("21:dht_upload_rate_limiti8000e10:enable_dhti0eee")).toBe(true);
    expect(decode_session_settings(state)).toEqual(settings);
    const parts = [
        encoder.encode(`d9:dht stated7:node-id20:${"a".repeat(20)}5:nodes26:${"b".repeat(20)}`),
        new Uint8Array([127, 0, 0, 1, 0x1a, 0xe1]),
        encoder.encode(`e${text.slice(1)}`),
    ];
    const saved = new Uint8Array(parts.reduce((total, part) => total + part.length, 0));
    let offset = 0;
    for (const part of parts) {
        saved.set(part, offset);
        offset += part.length;
    }
    expect(decode_session_settings(saved)).toEqual(settings);
    const sections = encoder.encode(
        `d9:ip filter0:12:peer classes0:11:port filter0:${text.slice(1)}`
    );
    expect(decode_session_settings(sections)).toEqual(settings);
    expect(view(encode_load_state(9, saved)).getUint32(12, true)).toBe(saved.length);
    expect(() => decode_session_settings(encoder.encode("d9:dht statei1e8:settingsdee"))).toThrow(
        "InvalidSessionState"
    );
    expect(() => decode_session_settings(encoder.encode("d9:dht stated8:settingsdee"))).toThrow(
        "InvalidSessionState"
    );
    expect(encode_load_state(9, new Uint8Array(925_083)).length).toBe(40 + 925_083);
    expect(() => encode_load_state(9, new Uint8Array(925_084))).toThrow();
    for (const hostile of [
        { dht_announce_interval: 0 },
        { dht_block_ratelimit: 500_001 },
        { dht_bootstrap_nodes: "x".repeat(513) },
        { dht_max_dht_items: 65 },
        { dht_max_peers_reply: 0 },
        { dht_max_torrents: 257 },
        { dht_read_only: 1 },
        { dht_upload_rate_limit: -1 },
        { enable_dht: "yes" },
    ]) {
        expect(() => encode_session_settings(hostile as never)).toThrow();
    }
});

test("session state codec: port mapping switches use libtorrent and zt names", async () => {
    const { decode_session_settings, encode_session_settings } = await import(
        "../src/session_state_codec.ts"
    );
    const settings = {
        enable_natpmp: true,
        enable_upnp: false,
        zt_enable_pcp: true,
        zt_port_mapping_ipv6: false,
    } as const;
    const state = encode_session_settings(settings);
    expect(new TextDecoder().decode(state)).toBe(
        "d8:settingsd13:enable_natpmpi1e11:enable_upnpi0e13:zt_enable_pcpi1e" +
            "20:zt_port_mapping_ipv6i0eee"
    );
    expect(decode_session_settings(state)).toEqual(settings);
    for (const hostile of [
        { enable_natpmp: 1 },
        { enable_upnp: "yes" },
        { zt_enable_pcp: null },
        { zt_port_mapping_ipv6: 0 },
    ]) {
        expect(() => encode_session_settings(hostile as never)).toThrow();
    }
});

test("I2P codec: commands bound text and snapshots decode exact counters", async () => {
    const { decode_i2p_snapshot, encode_i2p_command, i2p_operations } = await import(
        "../src/i2p_codec.ts"
    );
    const start = encode_i2p_command(i2p_operations.start, 7, 0, "zt");
    expect(view(start).getUint32(4, true)).toBe(76);
    expect(view(start).getUint32(12, true)).toBe(2);
    expect(start.length).toBe(42);
    expect(
        view(encode_i2p_command(i2p_operations.connect, 7, 3, "a.b32.i2p")).getUint32(8, true)
    ).toBe(3);
    expect(() => encode_i2p_command(i2p_operations.start, 7, 0, "")).toThrow("InvalidEngineText");
    expect(() => encode_i2p_command(i2p_operations.start, 7, 0, "n".repeat(65))).toThrow(
        "InvalidEngineText"
    );
    const reply = new Uint8Array(96);
    reply.set(encoder.encode("ZTI2"));
    view(reply).setUint32(4, 7, true);
    view(reply).setUint32(8, 3, true);
    view(reply).setUint32(12, 7, true);
    view(reply).setBigUint64(16, 5n, true);
    view(reply).setUint32(24, 590, true);
    view(reply).setUint32(40, 2, true);
    view(reply).setBigUint64(88, 9n, true);
    const decoded = decode_i2p_snapshot(reply);
    expect(decoded.torrent_is_i2p).toBe(true);
    expect(decoded.snapshot.active).toBe(true);
    expect(decoded.snapshot.failure).toBe("I2pSessionBusy");
    expect(decoded.snapshot.relays.piping).toBe(2);
    expect(decoded.snapshot.relays.bytes_inbound).toBe(9n);
    expect(decoded.snapshot.relays.last_failure).toBeNull();
    expect(() => decode_i2p_snapshot(reply.subarray(0, 95))).toThrow("InvalidI2pSnapshot");
    view(reply).setUint32(12, 2, true);
    expect(() => decode_i2p_snapshot(reply)).toThrow("InvalidI2pSnapshot");
});

test("I2P facade: methods route operations handles and torrent classification", async () => {
    const operations: number[] = [];
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const fields = new DataView(request.buffer);
            const operation = fields.getUint32(4, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                const reply = new Uint8Array(56);
                reply.set(encoder.encode("ZTS1"));
                view(reply).setUint32(4, 17, true);
                return decode(reply);
            }
            const handle = fields.getUint32(8, true);
            const reply = new Uint8Array(96);
            reply.set(encoder.encode("ZTI2"));
            view(reply).setUint32(4, 17, true);
            view(reply).setUint32(8, handle, true);
            view(reply).setUint32(12, (operation === 78 ? 0 : 1) + (handle === 0 ? 0 : 6), true);
            return decode(reply);
        })
    );
    expect((await engine.i2p_start("zt")).data?.active).toBe(true);
    expect((await engine.i2p_snapshot()).data?.active).toBe(true);
    expect((await engine.torrent_is_i2p(4)).data).toBe(true);
    expect((await engine.connect_i2p_peer(4, "peer.b32.i2p")).data?.active).toBe(true);
    expect((await engine.i2p_stop()).data?.active).toBe(false);
    expect((await engine.torrent_is_i2p(0)).error?.code).toBe("InvalidHandle");
    expect(operations.slice(1)).toEqual([76, 77, 77, 79, 78]);
    expect((await engine.close()).error).toBeNull();
});

test("RTC codec: tracker configuration frames and snapshots stay exact", async () => {
    const { decode_rtc_snapshot, encode_rtc_command } = await import("../src/rtc_codec.ts");
    const bytes = encode_rtc_command(7, {
        bind_address: "127.0.0.1:0",
        stun_server: "127.0.0.1:3478",
        trackers: ["ws://127.0.0.1:1/a", "ws://127.0.0.1:2/b"],
    });
    const fields = view(bytes);
    expect(fields.getUint32(4, true)).toBe(83);
    expect([12, 16, 20, 24].map((offset) => fields.getUint32(offset, true))).toEqual([
        2, 11, 14, 37,
    ]);
    expect(new TextDecoder().decode(bytes.subarray(40))).toBe(
        "127.0.0.1:0127.0.0.1:3478ws://127.0.0.1:1/a\nws://127.0.0.1:2/b"
    );
    expect(view(encode_rtc_command(7)).getUint32(4, true)).toBe(84);
    expect(view(encode_rtc_command(7, {})).getUint32(16, true)).toBe(11);
    expect(() => encode_rtc_command(7, { trackers: ["a", "b", "c", "d", "e"] })).toThrow(
        "RtcTrackersFull"
    );
    expect(() => encode_rtc_command(7, { trackers: ["ws://a\nb"] })).toThrow("InvalidTrackerUrl");
    const reply = new Uint8Array(72);
    reply.set(encoder.encode("ZTRT"));
    view(reply).setUint32(4, 7, true);
    view(reply).setUint32(8, 1, true);
    view(reply).setUint32(12, 2, true);
    view(reply).setUint32(16, 627, true);
    view(reply).setBigUint64(48, 9n, true);
    const decoded = decode_rtc_snapshot(reply).snapshot;
    expect(decoded.enabled).toBe(true);
    expect(decoded.active_slots).toBe(2);
    expect(decoded.last_failure).toBe("RtcBindAddressRequired");
    expect(decoded.bytes_inbound).toBe(9n);
    view(reply).setUint32(20, 1, true);
    expect(() => decode_rtc_snapshot(reply)).toThrow("InvalidRtcSnapshot");
});

test("storage codec: move rename and web seed requests encode exact fields", async () => {
    const codec = await import("../src/storage_codec.ts");
    const move = view(codec.encode_move_storage(7, 3, "/srv/data", "dont_replace"));
    expect(move.getUint32(4, true)).toBe(90);
    expect(move.getUint32(8, true)).toBe(3);
    expect(move.getUint32(12, true)).toBe(2);
    expect(move.getUint32(16, true)).toBe(9);
    expect(move.getUint32(36, true)).toBe(7);
    expect(() => codec.encode_move_storage(7, 3, "", "dont_replace")).toThrow("InvalidOutputPath");
    const reset = view(codec.encode_move_storage(7, 3, "/srv/data", "reset_save_path"));
    expect(reset.getUint32(12, true)).toBe(3);
    const unchecked = view(codec.encode_move_storage(7, 3, "/x", "reset_save_path_unchecked"));
    expect(unchecked.getUint32(12, true)).toBe(4);
    expect(() => codec.encode_move_storage(7, 3, "/x", "other" as "dont_replace")).toThrow(
        "InvalidMoveFlags"
    );
    const rename = view(codec.encode_rename_file(7, 3, 2048, "a/b"));
    expect(rename.getUint32(4, true)).toBe(91);
    expect(rename.getUint32(12, true)).toBe(2048);
    expect(() => codec.encode_rename_file(7, 3, -1, "a")).toThrow("InvalidFileIndex");
    const added = codec.encode_web_seed("add", 7, 3, "http://h/x", {
        address: "[::1]:8080",
        kind: "http_seed",
    });
    const fields = view(added);
    expect(fields.getUint32(4, true)).toBe(92);
    expect(fields.getUint32(12, true)).toBe(1);
    expect(fields.getUint32(16, true)).toBe(10);
    expect(fields.getUint32(20, true)).toBe(6);
    expect(fields.getUint32(24, true)).toBe(8080);
    expect(added.length).toBe(40 + 10 + 16);
    expect(added[40 + 10 + 15]).toBe(1);
    const plain = view(codec.encode_web_seed("remove", 7, 3, "http://h/x"));
    expect(plain.getUint32(4, true)).toBe(93);
    expect(plain.getUint32(20, true)).toBe(0);
    for (const address of ["h:1", "1.2.3.4", "1.2.3.4:0", "::1:80", "[1.2.3.4]:80"]) {
        expect(() => codec.encode_web_seed("add", 7, 3, "http://h/x", { address })).toThrow(
            "InvalidWebseedAddress"
        );
    }
    expect(() =>
        codec.encode_web_seed("add", 7, 3, "http://h/x", { kind: "ftp" as "url_list" })
    ).toThrow("InvalidWebseedKind");
    expect(view(codec.encode_web_seeds(7, 3)).getUint32(4, true)).toBe(94);
});

function storage_reply(magic: string, length: number, session: number, handle: number) {
    const reply = new Uint8Array(length);
    reply.set(encoder.encode(magic));
    view(reply).setUint32(4, session, true);
    view(reply).setUint32(8, handle, true);
    return reply;
}

function listing_reply(session: number, handle: number, urls: readonly string[], added: boolean) {
    const encoded = urls.map((url) => encoder.encode(url));
    const length = 24 + encoded.reduce((total, url) => total + 16 + url.length, 0);
    const reply = storage_reply("ZTWL", length, session, handle);
    view(reply).setUint32(12, urls.length, true);
    view(reply).setUint32(16, added ? 1 : 0, true);
    let cursor = 24;
    for (const url of encoded) {
        view(reply).setUint32(cursor, 1, true);
        view(reply).setUint32(cursor + 4, 1, true);
        view(reply).setUint32(cursor + 8, 1, true);
        view(reply).setUint32(cursor + 12, url.length, true);
        reply.set(url, cursor + 16);
        cursor += 16 + url.length;
    }
    return reply;
}

test("storage codec: listings and move reports decode strictly", async () => {
    const codec = await import("../src/storage_codec.ts");
    const listing = codec.decode_web_seeds(listing_reply(7, 3, ["http://a/s"], true));
    expect(listing.added).toBe(true);
    expect(listing.seeds).toEqual([
        { kind: "http_seed", provenance: "explicit_user", resolved: true, url: "http://a/s" },
    ]);
    const truncated = listing_reply(7, 3, ["http://a/s"], false).subarray(0, 40);
    expect(() => codec.decode_web_seeds(truncated)).toThrow("InvalidWebseedListing");
    const hostile = listing_reply(7, 3, [], false);
    view(hostile).setUint32(12, 33, true);
    expect(() => codec.decode_web_seeds(hostile)).toThrow("InvalidWebseedListing");
    const moved = storage_reply("ZTSM", 32, 7, 3);
    view(moved).setUint32(12, 4, true);
    view(moved).setUint32(24, 1, true);
    expect(codec.decode_move_storage(moved).report).toEqual({
        copied_files: 0,
        kept_files: 0,
        missing_files: 1,
        moved_files: 4,
    });
    expect(() => codec.decode_move_storage(moved.subarray(0, 31))).toThrow("InvalidStorageResult");
});

test("storage facade: engine methods own handles and decode native storage replies", async () => {
    const operations: number[] = [];
    const engine = wrap_engine(
        await create_engine_with((request, decode) => {
            const fields = new DataView(request.buffer);
            const operation = fields.getUint32(4, true);
            const handle = fields.getUint32(8, true);
            operations.push(operation);
            if (operation === 0 || operation === 6) {
                return decode(storage_reply("ZTS1", 56, 17, 0));
            }
            if (operation === 90 || operation === 91) {
                return decode(storage_reply("ZTSM", 32, 17, handle === 9 ? 1 : handle));
            }
            return decode(listing_reply(17, handle, ["http://a/s"], operation === 92));
        })
    );
    expect((await engine.move_storage(4, "/srv/x")).data?.moved_files).toBe(0);
    expect((await engine.rename_file(4, 1, "b")).error).toBeNull();
    expect((await engine.rename_file(9, 1, "b")).error?.code).toBe("InvalidEngineHandle");
    expect((await engine.add_web_seed(4, "http://a/s", { kind: "http_seed" })).data?.added).toBe(
        true
    );
    expect((await engine.remove_web_seed(4, "http://a/s")).data?.seeds).toHaveLength(1);
    expect((await engine.web_seeds(4)).data?.added).toBe(false);
    expect((await engine.web_seeds(0)).error?.code).toBe("InvalidHandle");
    expect((await engine.close()).error).toBeNull();
    const count = operations.length;
    expect((await engine.move_storage(4, "/x")).error?.code).toBe("EngineClosed");
    expect(operations).toHaveLength(count);
    expect(operations).toEqual([0, 90, 91, 91, 92, 93, 94, 6]);
});

test("session state codec: storage settings use libtorrent names", async () => {
    const codec = await import("../src/session_state_codec.ts");
    const state = codec.encode_session_settings({
        file_pool_size: 8,
        files_capacity: 2048,
        storage_mode: "allocate",
        use_part_file: true,
    });
    expect(new TextDecoder().decode(state)).toBe(
        "d8:settingsd14:file_pool_sizei8e14:files_capacityi2048e12:storage_modei0e" +
            "13:use_part_filei1eee"
    );
    expect(codec.decode_session_settings(state)).toEqual({
        file_pool_size: 8,
        files_capacity: 2048,
        storage_mode: "allocate",
        use_part_file: true,
    });
    expect(() => codec.encode_session_settings({ storage_mode: "full" as "sparse" })).toThrow(
        "InvalidStorageSettings"
    );
    expect(() => codec.encode_session_settings({ file_pool_size: 0 })).toThrow(
        "InvalidSessionSettings"
    );
});

test("tracker settings encode under libtorrent names and round-trip", async () => {
    const codec = await import("../src/session_state_codec.ts");
    const state = codec.encode_session_settings({
        announce_ip: "10.0.0.7",
        announce_to_all_tiers: true,
        announce_to_all_trackers: false,
        auto_scrape_interval: 120,
        min_announce_interval: 30,
        num_want: 50,
        stop_tracker_timeout: 2,
        zt_local_tracker_discovery: true,
    });
    const text = new TextDecoder().decode(state);
    expect(text).toContain("21:announce_to_all_tiersi1e");
    expect(text).toContain("20:auto_scrape_intervali120e");
    expect(text).toContain("26:zt_local_tracker_discoveryi1e");
    expect(codec.decode_session_settings(state)).toEqual({
        announce_ip: "10.0.0.7",
        announce_to_all_tiers: true,
        announce_to_all_trackers: false,
        auto_scrape_interval: 120,
        min_announce_interval: 30,
        num_want: 50,
        stop_tracker_timeout: 2,
        zt_local_tracker_discovery: true,
    });
    expect(() => codec.encode_session_settings({ num_want: 1001 })).toThrow();
    expect(() => codec.encode_session_settings({ stop_tracker_timeout: 61 })).toThrow();
});

function tracker_listing(
    entries: Array<{
        url: string;
        message: string;
        fill: (view: DataView, record: Uint8Array) => void;
    }>
) {
    const encoder = new TextEncoder();
    const parts = entries.map((entry) => ({
        ...entry,
        message_bytes: encoder.encode(entry.message),
        url_bytes: encoder.encode(entry.url),
    }));
    const length = parts.reduce(
        (sum, part) => sum + 96 + part.url_bytes.length + part.message_bytes.length,
        24
    );
    const bytes = new Uint8Array(length);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTK1"));
    view.setUint32(4, 7, true);
    view.setUint32(8, 3, true);
    view.setUint32(12, parts.length, true);
    view.setUint32(16, 1, true);
    view.setUint32(20, length, true);
    let offset = 24;
    for (const part of parts) {
        const record = bytes.subarray(offset, offset + 96);
        const record_view = new DataView(bytes.buffer, offset, 96);
        record_view.setUint32(0, part.url_bytes.length, true);
        record_view.setUint32(4, part.message_bytes.length, true);
        part.fill(record_view, record);
        offset += 96;
        bytes.set(part.url_bytes, offset);
        offset += part.url_bytes.length;
        bytes.set(part.message_bytes, offset);
        offset += part.message_bytes.length;
    }
    return bytes;
}

test("tracker codec frames requests and decodes announce entries", async () => {
    const codec = await import("../src/trackers_codec.ts");
    const { error_code_names } = await import("../src/error_codes.ts");
    const listed = new DataView(codec.encode_trackers(7, 3).buffer);
    expect(listed.getUint32(4, true)).toBe(95);
    const scrape_all = new DataView(codec.encode_scrape_tracker(7, 3).buffer);
    expect(scrape_all.getUint32(12, true)).toBe(0);
    const scrape_one = new DataView(codec.encode_scrape_tracker(7, 3, 4).buffer);
    expect(scrape_one.getUint32(12, true)).toBe(5);
    expect(() => codec.encode_scrape_tracker(7, 3, 256)).toThrow("InvalidTrackerIndex");
    const added = codec.encode_add_tracker(7, 3, "udp://127.0.0.1:1", 2);
    const added_view = new DataView(added.buffer);
    expect(added_view.getUint32(4, true)).toBe(97);
    expect(added_view.getUint32(12, true)).toBe(2);
    expect(added_view.getUint32(16, true)).toBe(17);
    expect(new TextDecoder().decode(added.subarray(40))).toBe("udp://127.0.0.1:1");
    expect(() => codec.encode_add_tracker(7, 3, "", 0)).toThrow("InvalidTrackerUrl");
    expect(() => codec.encode_add_tracker(7, 3, "udp://a:1", 256)).toThrow("InvalidTrackerTier");
    const replaced = codec.encode_replace_trackers(7, 3, [
        { url: "udp://a:1" },
        { tier: 1, url: "http://b/announce" },
    ]);
    const replaced_view = new DataView(replaced.buffer);
    expect(replaced_view.getUint32(12, true)).toBe(2);
    expect(replaced_view.getUint32(16, true)).toBe(8 + 9 + 8 + 17);
    expect(replaced_view.getUint32(48 + 9 + 4, true)).toBe(1);
    const first_url = (bytes: Uint8Array) =>
        new TextDecoder().decode(
            bytes.subarray(48, 48 + new DataView(bytes.buffer).getUint32(40, true))
        );
    const long_list = Array.from({ length: 70 }, (_, index) => ({
        tier: 69 - index,
        url: `udp://a:${index + 1}`,
    }));
    const cut_list = codec.encode_replace_trackers(7, 3, [...long_list, ...long_list]);
    expect(new DataView(cut_list.buffer).getUint32(12, true)).toBe(64);
    expect(first_url(cut_list)).toBe("udp://a:70");
    const large = Array.from({ length: 20 }, (_, index) => ({
        url: `udp://a:${index + 10}/`.padEnd(2048, "x"),
    }));
    const budgeted = codec.encode_replace_trackers(7, 3, large);
    expect(new DataView(budgeted.buffer).getUint32(12, true)).toBe(16);
    expect(budgeted.length).toBe(40 + 16 * (8 + 2048));
    expect(() => codec.encode_replace_trackers(7, 3, [...long_list, { url: "" }])).toThrow(
        "InvalidTrackerUrl"
    );
    const timeout = error_code_names().indexOf("Timeout") + 1;
    const decoded = codec.decode_trackers(
        tracker_listing([
            {
                fill: (view, record) => {
                    record[8] = 1;
                    record[9] = 2;
                    record[10] = 1;
                    record[11] = 0b10_0011;
                    view.setUint32(12, 1, true);
                    view.setUint32(16, timeout, true);
                    view.setUint32(20, 1800, true);
                    view.setUint32(28, 4, true);
                    view.setUint32(52, 5, true);
                    view.setUint32(56, 7, true);
                    view.setUint32(60, 6, true);
                    record[76] = 4;
                    view.setUint16(78, 6969, true);
                    record.set([127, 0, 0, 1], 80);
                },
                message: "busy",
                url: "http://t/announce",
            },
            {
                fill: (_view, record) => {
                    record[9] = 0xff;
                },
                message: "",
                url: "udp://x:1",
            },
        ])
    );
    expect(decoded.added).toBe(true);
    expect(decoded.handle).toBe(3);
    const [first, second] = decoded.trackers;
    expect(first?.url).toBe("http://t/announce");
    expect(first?.message).toBe("busy");
    expect(first?.message_kind).toBe("warning");
    expect(first?.last_error).toBe("Timeout");
    expect(first?.verified && first?.working && !first?.updating).toBe(true);
    expect(first?.scrape).toEqual({ complete: 5, downloaded: 6, incomplete: 7 });
    expect(first?.endpoint).toEqual({ address: "127.0.0.1", port: 6969 });
    expect(first?.next_announce_s).toBe(1800);
    expect(first?.info_hash_version).toBe("v1");
    expect(second?.tracker_index).toBeNull();
    expect(second?.message).toBeNull();
    const truncated = tracker_listing([{ fill: () => undefined, message: "", url: "udp://x:1" }]);
    expect(() => codec.decode_trackers(truncated.subarray(0, truncated.length - 1))).toThrow(
        "InvalidTrackerListing"
    );
    const mirrored = tracker_listing([
        {
            fill: (_view, record) => {
                record[11] = 0x40;
            },
            message: "",
            url: "u",
        },
    ]);
    expect(codec.decode_trackers(mirrored).trackers[0]?.info_hash_version).toBe("v2");
    const flagged = tracker_listing([
        {
            fill: (_view, record) => {
                record[11] = 0x80;
            },
            message: "",
            url: "u",
        },
    ]);
    expect(() => codec.decode_trackers(flagged)).toThrow("InvalidTrackerListing");
    const [all_flags, no_flags] = codec.decode_trackers(
        tracker_listing([
            {
                fill: (_view, record) => {
                    record[11] = 0x7f;
                },
                message: "",
                url: "u",
            },
            { fill: () => undefined, message: "", url: "v" },
        ])
    ).trackers;
    expect(all_flags).toMatchObject({
        completed_sent: true,
        info_hash_version: "v2",
        retired: true,
        scrape: { complete: 0, downloaded: 0, incomplete: 0 },
        updating: true,
        verified: true,
        working: true,
    });
    expect(no_flags).toMatchObject({
        completed_sent: false,
        endpoint: null,
        info_hash_version: "v1",
        retired: false,
        scrape: null,
        updating: false,
        verified: false,
        working: false,
    });
    const unknown_family = tracker_listing([
        {
            fill: (_view, record) => {
                record[76] = 5;
            },
            message: "",
            url: "u",
        },
    ]);
    expect(() => codec.decode_trackers(unknown_family)).toThrow("InvalidTrackerListing");
});

test("similar torrents codec frames requests and validates reasons", async () => {
    const codec = await import("../src/trackers_codec.ts");
    const request = new DataView(codec.encode_similar_torrents(7, 3).buffer);
    expect(request.getUint32(4, true)).toBe(99);
    const bytes = new Uint8Array(24);
    const view = new DataView(bytes.buffer);
    bytes.set(new TextEncoder().encode("ZTH1"));
    view.setUint32(4, 7, true);
    view.setUint32(8, 3, true);
    view.setUint32(12, 1, true);
    view.setUint32(16, 5, true);
    view.setUint32(20, 2, true);
    expect(codec.decode_similar_torrents(bytes).torrents).toEqual([{ handle: 5, reason: "both" }]);
    view.setUint32(20, 3, true);
    expect(() => codec.decode_similar_torrents(bytes)).toThrow("InvalidTrackerListing");
    expect(() => codec.decode_similar_torrents(bytes.subarray(0, 20))).toThrow(
        "InvalidTrackerListing"
    );
});

test("session state codec: swarm rate transport and DHT storage settings round-trip", async () => {
    const { decode_session_settings, encode_session_settings } = await import(
        "../src/session_state_codec.ts"
    );
    const settings = {
        auto_manage_prefer_seeds: true,
        choking_algorithm: "rate_based",
        connections_limit: 40,
        dht_item_lifetime: 0,
        dht_max_infohashes_sample_count: 5,
        dht_max_peers: 9,
        dht_sample_infohashes_interval: 600,
        download_rate_limit: 50_000,
        enable_incoming_tcp: false,
        enable_incoming_utp: true,
        enable_lsd: false,
        enable_outgoing_tcp: true,
        enable_outgoing_utp: false,
        max_out_request_queue: 32,
        num_optimistic_unchoke_slots: 2,
        optimistic_unchoke_interval: 45,
        peer_connect_timeout: 12,
        request_queue_time: 4,
        seed_choking_algorithm: "anti_leech",
        seeding_piece_quota: 6,
        send_redundant_have: false,
        unchoke_interval: 20,
        unchoke_slots_limit: -1,
        upload_rate_limit: 20_000,
    } as const;
    const ports = {
        apply_filter_to_dht: false,
        i2p_inbound_length_variance: -2,
        i2p_outbound_length_variance: 3,
        natpmp_gateway: "10.0.0.138",
        natpmp_lease_duration: 600,
        share_mode_target: 5,
        upnp_lease_duration: 1200,
    } as const;
    expect(decode_session_settings(encode_session_settings(ports))).toEqual(ports);
    const tuning = {
        max_allowed_in_request_queue: 40,
        tracker_maximum_response_length: 4096,
        urlseed_timeout: 9,
        user_agent: "Agent/1.0",
        utp_connect_timeout: 2500,
        utp_cwnd_reduce_timer: 200,
        utp_fin_resends: 2,
        utp_gain_factor: 1500,
        utp_loss_multiplier: 70,
        utp_min_timeout: 400,
        utp_num_resends: 3,
        utp_syn_resends: 2,
        utp_target_delay: 75,
    } as const;
    expect(decode_session_settings(encode_session_settings(tuning))).toEqual(tuning);
    const policy = {
        announce_port: 6990,
        auto_scrape_min_interval: 600,
        ban_web_seeds: false,
        dht_enforce_node_id: false,
        dht_max_fail_count: 9,
        dht_restrict_routing_ips: false,
        dht_search_branching: 6,
        handshake_client_version: "Agent/2.0",
        handshake_timeout: 9,
        inactivity_timeout: 300,
        max_peerlist_size: 120,
        max_pex_peers: 20,
        max_web_seed_connections: 0,
        peer_dscp: 0x2e,
        peer_fingerprint: "-AG2000-",
        peer_timeout: 40,
        piece_timeout: 15,
        recv_socket_buffer_size: 65_536,
        request_timeout: 25,
        send_not_sent_low_watermark: 8192,
        send_socket_buffer_size: 131_072,
        tracker_backoff: 100,
        tracker_completion_timeout: 20,
        tracker_receive_timeout: 5,
        udp_tracker_token_expiry: 90,
        urlseed_wait_retry: 45,
    } as const;
    expect(decode_session_settings(encode_session_settings(policy))).toEqual(policy);
    const admission = {
        active_dht_limit: 40,
        active_lsd_limit: -1,
        active_tracker_limit: 300,
        allow_idna: true,
        auto_manage_interval: 15,
        connection_speed: 12,
        dht_block_timeout: 90,
        dht_ignore_dark_internet: false,
        dht_prefer_verified_node_ids: false,
        local_service_announce_interval: 120,
        max_concurrent_http_announces: 9,
        max_failcount: 5,
        max_paused_peerlist_size: 80,
        min_reconnect_time: 20,
        no_connect_privileged_ports: true,
        prefer_udp_trackers: false,
        torrent_connect_boost: 4,
        web_seed_name_lookup_retry: 600,
    } as const;
    expect(decode_session_settings(encode_session_settings(admission))).toEqual(admission);
    expect(() => encode_session_settings({ max_failcount: 0 })).toThrow("InvalidSessionSettings");
    expect(() => encode_session_settings({ active_dht_limit: -2 })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() => encode_session_settings({ peer_dscp: 64 })).toThrow("InvalidSessionSettings");
    expect(() => encode_session_settings({ handshake_timeout: 61 })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() => encode_session_settings({ dht_search_branching: 0 })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() => encode_session_settings({ utp_num_resends: 8 })).toThrow("InvalidSessionSettings");
    expect(() => encode_session_settings({ i2p_inbound_length_variance: 8 })).toThrow(
        "InvalidSessionSettings"
    );
    const state = encode_session_settings(settings);
    const text = new TextDecoder().decode(state);
    expect(
        text.startsWith("d8:settingsd24:auto_manage_prefer_seedsi1e17:choking_algorithmi2e")
    ).toBe(true);
    expect(text).toContain("22:seed_choking_algorithmi2e");
    expect(text.endsWith("19:unchoke_slots_limiti-1e17:upload_rate_limiti20000eee")).toBe(true);
    expect(decode_session_settings(state)).toEqual(settings);
    expect(() => encode_session_settings({ choking_algorithm: "bittyrant" as never })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() => encode_session_settings({ peer_connect_timeout: 61 })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() => encode_session_settings({ unchoke_slots_limit: -2 })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() => encode_session_settings({ upload_rate_limit: -1 })).toThrow(
        "InvalidSessionSettings"
    );
    expect(() =>
        decode_session_settings(new TextEncoder().encode("d8:settingsd17:choking_algorithmi1eee"))
    ).toThrow("InvalidSessionState");
});

test("session state codec: SSRF switches use their names and stay optional", async () => {
    const codec = await import("../src/session_state_codec.ts");
    const state = codec.encode_session_settings({
        allow_local_web_seeds: true,
        ssrf_mitigation: false,
    });
    expect(new TextDecoder().decode(state)).toBe(
        "d8:settingsd21:allow_local_web_seedsi1e15:ssrf_mitigationi0eee"
    );
    expect(codec.decode_session_settings(state)).toEqual({
        allow_local_web_seeds: true,
        ssrf_mitigation: false,
    });
    const earlier = new TextEncoder().encode("d8:settingsd13:ban_web_seedsi1eee");
    expect(codec.decode_session_settings(earlier)).toEqual({ ban_web_seeds: true });
    expect(() =>
        codec.encode_session_settings({ ssrf_mitigation: 1 as unknown as boolean })
    ).toThrow("InvalidSessionSettings");
});
