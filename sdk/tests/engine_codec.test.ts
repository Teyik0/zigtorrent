import { expect, test } from "bun:test";
import { create_engine_with, wrap_engine } from "../src/engine.ts";
import { decode_snapshot, encode_command, encode_engine_open } from "../src/engine_codec.ts";
import { error_code_names } from "../src/error_codes.ts";
import { torrent_update_poll_interval_ms } from "../src/feeds.ts";
import {
    decode_feed_subscription,
    decode_feed_update,
    decode_rss_feed,
    decode_torrent_update_outcome,
    decode_torrent_update_url,
    encode_feed_request,
    encode_subscription_request,
    feed_operation_accept,
    feed_operation_subscribe,
    feed_operation_unsubscribe,
} from "../src/feeds_codec.ts";
import { capture, capture_async } from "../src/result.ts";
import type { DownloadOptions } from "../src/types.ts";
import { encode_v2_command } from "../src/v2_codec.ts";

function snapshot_bytes(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(new TextEncoder().encode("ZTS1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 1, true);
    view.setUint32(16, 2, true);
    view.setUint32(20, 4, true);
    view.setBigUint64(24, 9_007_199_254_740_993n, true);
    view.setBigUint64(32, 15n, true);
    view.setBigUint64(40, 3n, true);
    return bytes;
}

test("storage admission flag is opt-in across native starts without replacing existing flags", () => {
    const base: DownloadOptions = {
        dynamic_selection: true,
        magnet: `magnet:?xt=urn:btih:${"01".repeat(20)}`,
        output_path: "unused-admission",
        resume_existing: true,
        transport: "utp",
    };
    for (const options of [
        base,
        { ...base, dht_bootstrap: "127.0.0.1:1" },
        { ...base, tls_root_der: new Uint8Array([1]) },
        { ...base, seed_after_download: {} },
        { ...base, torrent: new Uint8Array([1]) },
        { ...base, seed_after_download: {}, torrent: new Uint8Array([1]) },
    ]) {
        const plain = encode_command(1, 17, 0, options);
        const deferred = encode_command(1, 17, 0, { ...options, defer_storage: true });
        expect(new DataView(deferred.buffer).getUint32(24, true)).toBe(
            new DataView(plain.buffer).getUint32(24, true) + 16
        );
        expect(encode_command(1, 17, 0, { ...options, defer_storage: false })).toEqual(plain);
    }
    for (const seed_after_download of [undefined, {}]) {
        const options = {
            dynamic_selection: true,
            output_path: "unused-admission",
            peer_address: "127.0.0.1:1",
            resume_existing: true,
            seed_after_download,
            selected_files: [0],
            torrent: new Uint8Array([1]),
            transport: "utp" as const,
        };
        const plain = encode_v2_command(17, options);
        const deferred = encode_v2_command(17, { ...options, defer_storage: true });
        expect(new DataView(deferred.buffer).getUint32(24, true)).toBe(
            new DataView(plain.buffer).getUint32(24, true) + 16
        );
    }
    for (const value of [null, 1, "true", {}]) {
        expect(() =>
            encode_command(1, 17, 0, {
                ...base,
                defer_storage: value as unknown as boolean,
            })
        ).toThrow("InvalidEngineRequest");
    }
});

test("storage admission controls have no payload and validate handles before native calls", async () => {
    const requests: Uint8Array[] = [];
    const backend = await create_engine_with((source, decode) => {
        requests.push(new Uint8Array(source));
        return decode(snapshot_bytes());
    });
    const engine = wrap_engine(backend);
    expect((await engine.admit_storage(2)).error).toBeNull();
    const command = requests.at(-1);
    if (command === undefined) {
        throw new Error("MissingNativeCommand");
    }
    const view = new DataView(command.buffer);
    expect(command.length).toBe(40);
    expect(view.getUint32(4, true)).toBe(32);
    expect(view.getUint32(8, true)).toBe(2);
    expect(view.getUint32(36, true)).toBe(17);
    expect(command.subarray(12, 36)).toEqual(new Uint8Array(24));
    const before = requests.length;
    expect(await engine.admit_storage(0)).toMatchObject({ error: { message: "InvalidHandle" } });
    expect(requests.length).toBe(before);
});

test("engine codec encodes bounded UTF-8 command fields with byte lengths", () => {
    const magnet = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=é";
    const path = "téléchargement.bin";
    const bytes = encode_command(1, 7, 0, {
        magnet,
        output_path: path,
        peer_timeout_ms: 2345,
        resume_existing: true,
        source_timeout_ms: 4567,
        timeout_ms: 12_345,
    });
    const view = new DataView(bytes.buffer);
    const uri_len = new TextEncoder().encode(magnet).length;
    expect(new TextDecoder().decode(bytes.subarray(0, 4))).toBe("ZTE1");
    expect(view.getUint32(4, true)).toBe(1);
    expect(view.getUint32(12, true)).toBe(12_345);
    expect(view.getUint32(16, true)).toBe(2345);
    expect(view.getUint32(20, true)).toBe(4567);
    expect(view.getUint32(24, true)).toBe(1);
    expect(view.getUint32(28, true)).toBe(uri_len);
    expect(view.getUint32(32, true)).toBe(new TextEncoder().encode(path).length);
    expect(view.getUint32(36, true)).toBe(7);
    expect(new TextDecoder().decode(bytes.subarray(40, 40 + uri_len))).toBe(magnet);
    expect(new TextDecoder().decode(bytes.subarray(40 + uri_len))).toBe(path);
});

test("engine codec rejects hostile fields and timeouts before native calls", () => {
    const options = { magnet: "magnet:?xt=x", output_path: "output.bin" };
    for (const path of ["", "foo\0bar", "\ud800"]) {
        expect(() => encode_command(1, 1, 0, { ...options, output_path: path })).toThrow(
            "InvalidEngineText"
        );
    }
    for (const magnet of ["a".repeat(65_537), "é".repeat(32_769)]) {
        expect(() => encode_command(1, 1, 0, { ...options, magnet })).toThrow("InputTooLarge");
    }
    expect(() => encode_command(1, 1, 0, { ...options, output_path: "x".repeat(4097) })).toThrow(
        "InputTooLarge"
    );
    for (const timeout_ms of [0, -1, 4_294_967_296, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() => encode_command(1, 1, 0, { ...options, timeout_ms })).toThrow("InvalidTimeout");
    }
});

test("engine snapshots preserve bigints and outlive native buffer reuse", () => {
    const bytes = snapshot_bytes();
    const result = decode_snapshot(bytes);
    bytes.fill(0);
    expect(result.session_id).toBe(17);
    expect(result.snapshot.total_bytes).toBe(9_007_199_254_740_993n);
    expect(result.snapshot.verified_bytes).toBe(15n);
    expect(result.snapshot.written_bytes).toBe(3n);
    expect(result.snapshot.error).toBeNull();
    expect(Object.isFrozen(result)).toBe(true);
    expect(Object.isFrozen(result.snapshot)).toBe(true);
});

test("engine snapshots reject truncation, invalid enums, lengths and counters", () => {
    const bytes = snapshot_bytes();
    for (let length = 0; length < bytes.length; length++) {
        expect(() => decode_snapshot(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [12, 5],
        [16, 5],
        [48, 129],
        [52, 1],
    ]) {
        const changed = snapshot_bytes();
        new DataView(changed.buffer).setUint32(offset ?? 0, value ?? 0, true);
        expect(() => decode_snapshot(changed)).toThrow("InvalidEngineSnapshot");
    }
    new DataView(bytes.buffer).setBigUint64(32, 9_007_199_254_740_994n, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineCounters");
    expect(() => decode_snapshot(new Uint8Array(new SharedArrayBuffer(56)))).toThrow();
});

test("engine snapshots decode bounded error names and reject malformed UTF-8", () => {
    const message = new TextEncoder().encode("ConnectionRefused");
    const bytes = new Uint8Array(56 + message.length);
    bytes.set(snapshot_bytes());
    bytes.set(message, 56);
    const view = new DataView(bytes.buffer);
    view.setUint32(12, 4, true);
    view.setUint32(48, message.length, true);
    expect(decode_snapshot(bytes).snapshot.error?.message).toBe("ConnectionRefused");
    bytes[56] = 0xff;
    expect(() => decode_snapshot(bytes)).toThrow();
});

test("engine facade guards closed sessions and malformed handles", async () => {
    let calls = 0;
    const engine = await create_engine_with((_, decode) => {
        calls += 1;
        return decode(snapshot_bytes());
    });
    for (const handle of [0, -1, 1.5, Number.NaN, 0xff_ff_ff_ff]) {
        await expect((async () => await engine.snapshot(handle))()).rejects.toThrow(
            "InvalidHandle"
        );
        await expect((async () => await engine.pause(handle))()).rejects.toThrow("InvalidHandle");
        await expect((async () => await engine.resume(handle))()).rejects.toThrow("InvalidHandle");
        await expect((async () => await engine.remove(handle))()).rejects.toThrow("InvalidHandle");
    }
    expect(calls).toBe(1);
    await engine.close();
    await engine.close();
    expect(calls).toBe(2);
    await expect((async () => await engine.snapshot(2))()).rejects.toThrow("EngineClosed");
    await expect(
        (async () => await engine.start({ magnet: "x", output_path: "y" }))()
    ).rejects.toThrow("EngineClosed");
    expect(calls).toBe(2);
});

test("engine facade rejects replies from another native session", async () => {
    let calls = 0;
    const engine = await create_engine_with((_, decode) => {
        const bytes = snapshot_bytes();
        if (calls > 0) {
            new DataView(bytes.buffer).setUint32(4, 18, true);
        }
        calls += 1;
        return decode(bytes);
    });
    await expect((async () => await engine.snapshot(2))()).rejects.toThrow("InvalidEngineSession");
});

test("result boundary preserves successful falsy and void values", () => {
    expect(capture(() => 0)).toEqual({ data: 0, error: null });
    expect(capture(() => undefined)).toEqual({ data: undefined, error: null });
});

test("result boundary normalizes known and unknown errors without losing the cause", async () => {
    const known = new Error("EngineClosed");
    expect(
        capture(() => {
            throw known;
        })
    ).toEqual({
        data: null,
        error: { cause: known, code: "EngineClosed", message: "EngineClosed" },
    });
    for (const cause of [new Error("Unexpected native failure"), "unknown", null, 42]) {
        const result = capture(() => {
            throw cause;
        });
        expect(result.data).toBeNull();
        expect(result.error?.code).toBe("NativeFailure");
        expect(result.error?.cause).toBe(cause);
        const asynchronous = await capture_async(() => Promise.reject(cause));
        expect(asynchronous).toEqual(result);
    }
});

test("public engine boundary validates inputs and returns operation error codes", async () => {
    const engine = wrap_engine(await create_engine_with((_, decode) => decode(snapshot_bytes())));
    expect(await engine.snapshot(0)).toMatchObject({
        data: null,
        error: { code: "InvalidHandle" },
    });
    expect(
        await engine.read(2, { file_index: 0, length_bytes: 0, offset_bytes: 0n })
    ).toMatchObject({
        data: null,
        error: { code: "InvalidReadLength" },
    });
    expect(
        await engine.start({ magnet: "magnet:?xt=x", output_path: "x", timeout_ms: 0 })
    ).toMatchObject({ data: null, error: { code: "InvalidTimeout" } });
    expect(await engine.close()).toEqual({ data: undefined, error: null });
    expect(await engine.close()).toEqual({ data: undefined, error: null });
    expect(await engine.metadata(2)).toMatchObject({
        data: null,
        error: { code: "EngineClosed" },
    });
});

test("numeric ABI errors preserve storage failures without parsing their messages", () => {
    const message = new TextEncoder().encode("disk data changed");
    const bytes = new Uint8Array(112 + message.length);
    bytes.set(snapshot_bytes());
    bytes.set(new TextEncoder().encode("ZTS3"));
    bytes.set(message, 112);
    const view = new DataView(bytes.buffer);
    view.setUint32(12, 4, true);
    view.setUint32(48, message.length, true);
    view.setUint32(52, error_code_names().indexOf("FileLengthMismatch") + 1, true);
    const { snapshot } = decode_snapshot(bytes);
    expect(snapshot.state).toBe("failed");
    expect(snapshot.error).toMatchObject({
        code: "FileLengthMismatch",
        message: "disk data changed",
    });
    view.setUint32(52, 0xff_ff_ff_ff, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidNativeResult");
    view.setUint32(12, 1, true);
    expect(() => decode_snapshot(bytes)).toThrow("InvalidEngineSnapshot");
});

test("DHT start command extends the header without changing legacy commands", () => {
    const options = { magnet: "magnet:?xt=x", output_path: "sortie", timeout_ms: 1234 };
    const legacy = encode_command(1, 7, 0, options);
    const absent = encode_command(1, 7, 0, { ...options, dht_bootstrap: undefined });
    expect(absent).toEqual(legacy);
    let reads = 0;
    const bootstrap = "[::1]:6881";
    const bytes = encode_command(1, 7, 0, {
        ...options,
        get dht_bootstrap() {
            reads++;
            if (reads !== 1) {
                throw new Error("RepeatedDhtGetter");
            }
            return bootstrap;
        },
    });
    const view = new DataView(bytes.buffer);
    expect(reads).toBe(1);
    expect(view.getUint32(4, true)).toBe(11);
    expect(bytes.subarray(8, 40)).toEqual(legacy.subarray(8, 40));
    expect(view.getUint32(40, true)).toBe(bootstrap.length);
    expect(view.getUint32(44, true)).toBe(0);
    expect(bytes.subarray(48, legacy.length + 8)).toEqual(legacy.subarray(40));
    expect(new TextDecoder().decode(bytes.subarray(legacy.length + 8))).toBe(bootstrap);
});

test("DHT bootstrap strings reject hostile types and byte exhaustion before submission", () => {
    const options = { magnet: "magnet:?xt=x", output_path: "output" };
    for (const bootstrap of ["", "a\0b", "\ud800", null, 1, new Uint8Array(1)]) {
        expect(() =>
            encode_command(1, 1, 0, {
                ...options,
                dht_bootstrap: bootstrap as unknown as string,
            })
        ).toThrow("InvalidEngineText");
    }
    for (const dht_bootstrap of ["a".repeat(129), "é".repeat(65)]) {
        expect(() => encode_command(1, 1, 0, { ...options, dht_bootstrap })).toThrow(
            "InputTooLarge"
        );
    }
    expect(() => encode_command(2, 1, 0, { ...options, dht_bootstrap: "127.0.0.1:6881" })).toThrow(
        "InvalidEngineOperation"
    );
    expect(() =>
        encode_command(1, 1, 0, {
            ...options,
            get dht_bootstrap(): string {
                throw new Error("BootstrapGetterFailure");
            },
        })
    ).toThrow("BootstrapGetterFailure");
});

test("engine command captures the validated resume flag before encoding", () => {
    let reads = 0;
    const bytes = encode_command(1, 17, 0, {
        magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
        output_path: "output",
        get resume_existing() {
            reads++;
            return reads !== 1;
        },
    });
    expect(reads).toBe(1);
    expect(new DataView(bytes.buffer).getUint32(24, true)).toBe(0);
});

test("tracker reannounce command is payload-free and invalid handles never reach native", async () => {
    const requests: Uint8Array[] = [];
    const backend = await create_engine_with((source, decode) => {
        requests.push(new Uint8Array(source));
        return decode(snapshot_bytes());
    });
    const engine = wrap_engine(backend);
    expect((await engine.reannounce(2)).error).toBeNull();
    const command = requests.at(-1);
    if (command === undefined) {
        throw new Error("MissingNativeCommand");
    }
    const view = new DataView(command.buffer);
    expect(command.length).toBe(40);
    expect(view.getUint32(4, true)).toBe(33);
    expect(view.getUint32(8, true)).toBe(2);
    expect(view.getUint32(36, true)).toBe(17);
    expect(command.subarray(12, 36)).toEqual(new Uint8Array(24));
    const before = requests.length;
    expect(await engine.reannounce(0)).toMatchObject({ error: { message: "InvalidHandle" } });
    expect(requests.length).toBe(before);
});

test("live peer command preserves endpoint bytes and rejects invalid handles before native", async () => {
    const requests: Uint8Array[] = [];
    const backend = await create_engine_with((source, decode) => {
        requests.push(new Uint8Array(source));
        return decode(snapshot_bytes());
    });
    const api = wrap_engine(backend);
    const address = "[::1]:1234";
    expect((await api.connect_peer(2, address)).error).toBeNull();
    const request = requests.at(-1);
    if (request === undefined) {
        throw new Error("MissingNativeCommand");
    }
    const view = new DataView(request.buffer);
    expect(view.getUint32(4, true)).toBe(34);
    expect(view.getUint32(8, true)).toBe(2);
    expect(view.getUint32(12, true)).toBe(address.length);
    expect(view.getUint32(36, true)).toBe(17);
    expect(request.subarray(16, 36)).toEqual(new Uint8Array(20));
    expect(new TextDecoder().decode(request.subarray(40))).toBe(address);
    const count = requests.length;
    for (const handle of [0, -1, 1.5, Number.NaN, 0xff_ff_ff_ff]) {
        expect((await api.connect_peer(handle, address)).error?.message).toBe("InvalidHandle");
    }
    expect((await api.connect_peer(2, "")).error?.message).toBe("InvalidEngineText");
    expect((await api.connect_peer(2, "a".repeat(129))).error?.message).toBe("InputTooLarge");
    expect(requests.length).toBe(count);
});

test("managed discovery preserves flags across native starts and rejects nonboolean modes", () => {
    const base: DownloadOptions = {
        defer_storage: true,
        dynamic_selection: true,
        magnet: `magnet:?xt=urn:btih:${"01".repeat(20)}`,
        output_path: "unused-pending",
        transport: "utp",
    };
    for (const options of [
        base,
        { ...base, torrent: new Uint8Array([1]) },
        { ...base, seed_after_download: {} },
        { ...base, dht_bootstrap: "127.0.0.1:1" },
    ]) {
        const plain = encode_command(1, 17, 0, options);
        const waiting = encode_command(1, 17, 0, { ...options, keep_discovering: true });
        expect(new DataView(waiting.buffer).getUint32(24, true)).toBe(
            new DataView(plain.buffer).getUint32(24, true) + 32
        );
    }
    const direct = {
        keep_discovering: true,
        output_path: "pending",
        peer_address: "127.0.0.1:1",
        torrent: new Uint8Array([1]),
    };
    for (const seed_after_download of [undefined, {}]) {
        const bytes = encode_v2_command(1, { ...direct, seed_after_download });
        expect(new DataView(bytes.buffer).getUint32(24, true)).toBe(32);
    }
    for (const value of [null, 1, "true", {}]) {
        expect(() =>
            encode_command(1, 17, 0, { ...base, keep_discovering: value as unknown as boolean })
        ).toThrow("InvalidEngineRequest");
        expect(() =>
            encode_v2_command(1, { ...direct, keep_discovering: value as unknown as boolean })
        ).toThrow("InvalidEngineRequest");
    }
});

test("engine startup capacity is bounded and keeps the legacy default request", () => {
    expect(encode_engine_open()).toEqual(encode_command(0));
    for (const limit of [1, 2, 5, 16, 600, 4096]) {
        const bytes = encode_engine_open(limit);
        expect(bytes.length).toBe(40);
        const view = new DataView(bytes.buffer);
        expect(view.getUint32(4, true)).toBe(41);
        expect(view.getUint32(12, true)).toBe(limit);
        for (const offset of [8, 16, 20, 24, 28, 32, 36]) {
            expect(view.getUint32(offset, true)).toBe(0);
        }
    }
    for (const limit of [0, 4097, -1, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() => encode_engine_open(limit)).toThrow("InvalidEngineRequest");
    }
    const configured = new DataView(
        encode_engine_open({
            connections_limit: 4,
            file_pool_size: 16,
            files_capacity: 8192,
            max_metadata_size: 2_097_152,
            piece_deadlines_max: 2048,
            pieces_capacity: 4096,
            transfers_capacity: 8,
            v2_peers_max: 6,
        }).buffer
    );
    expect(configured.getUint32(8, true)).toBe(2_097_152);
    expect(configured.getUint32(12, true)).toBe(2);
    expect(configured.getUint32(16, true)).toBe(8192);
    expect(configured.getUint32(20, true)).toBe(16 + 2048 * 65_536);
    expect(configured.getUint32(24, true)).toBe(8);
    expect(configured.getUint32(28, true)).toBe(4096);
    expect(configured.getUint32(32, true)).toBe(4 + 6 * 256);
    for (const capacity of [
        { files_capacity: 0 },
        { files_capacity: 65_537 },
        { file_pool_size: 4097 },
        { piece_deadlines_max: 0 },
        { piece_deadlines_max: 4097 },
        { transfers_capacity: 4097 },
        { transfers_max: 4097 },
        { active_transfers_max: 0 },
        { active_transfers_max: 4097 },
        { seed_peers_max: 256 },
        { connections_limit: 4, seed_peers_max: 200 },
        { v2_peers_max: 256 },
        { download_peers_max: 0 },
        { download_peers_max: 256 },
        { download_peers_max: 40, v2_peers_max: 41 },
        { connections_limit: 256 },
        { max_metadata_size: 16_383 },
        { max_metadata_size: 33_554_433 },
    ]) {
        expect(() => encode_engine_open(capacity)).toThrow("InvalidEngineRequest");
    }
});

test("engine startup sizes download peers in the high byte of the peer word", () => {
    const explicit = new DataView(encode_engine_open({ download_peers_max: 200 }).buffer);
    expect(explicit.getUint32(32, true) >>> 24).toBe(200);
    expect(explicit.getUint32(32, true) & 0xff_ff_ff).toBe(0);
    const derived = new DataView(encode_engine_open({ v2_peers_max: 64 }).buffer);
    expect(derived.getUint32(32, true) >>> 24).toBe(64);
    expect((derived.getUint32(32, true) >>> 8) & 0xff).toBe(64);
    const legacy = new DataView(encode_engine_open({ v2_peers_max: 16 }).buffer);
    expect(legacy.getUint32(32, true) >>> 24).toBe(0);
    const full = new DataView(
        encode_engine_open({
            creation_jobs: 16,
            download_peers_max: 255,
            seed_peers_max: 255,
            v2_peers_max: 255,
        }).buffer
    );
    expect(full.getUint32(32, true)).toBe(255 + 255 * 256 + 16 * 65_536 + 255 * 16_777_216);
});

test("engine startup separates loaded transfers from active workspaces and seed peers", () => {
    const view = new DataView(
        encode_engine_open({ active_transfers_max: 32, seed_peers_max: 200, transfers_max: 1000 })
            .buffer
    );
    expect(view.getUint32(12, true)).toBe(1000);
    expect(view.getUint32(24, true)).toBe(1000);
    expect(view.getUint32(36, true)).toBe(32);
    expect(view.getUint32(32, true) & 0xff).toBe(200);
    const explicit = new DataView(
        encode_engine_open({ transfers_capacity: 900, transfers_limit: 3, transfers_max: 600 })
            .buffer
    );
    expect(explicit.getUint32(12, true)).toBe(3);
    expect(explicit.getUint32(24, true)).toBe(900);
    const legacy = new DataView(encode_engine_open({ connections_limit: 64 }).buffer);
    expect(legacy.getUint32(32, true)).toBe(64);
    expect(legacy.getUint32(36, true)).toBe(0);
});

test("engine startup carries an opt-in DHT autostart endpoint after the capacity block", () => {
    const bytes = encode_engine_open({ dht_autostart: "127.0.0.1:6881" });
    const view = new DataView(bytes.buffer);
    expect(view.getUint32(4, true)).toBe(41);
    expect(view.getUint32(40, true)).toBe(14);
    expect(new TextDecoder().decode(bytes.subarray(44))).toBe("127.0.0.1:6881");
    expect(encode_engine_open({ transfers_limit: 2 }).length).toBe(40);
    for (const dht_autostart of ["", "x".repeat(65), 7 as unknown as string]) {
        expect(() => encode_engine_open({ dht_autostart })).toThrow("InvalidEngineRequest");
    }
});

test("engine startup opts out of LSD and listener DHT autostart through the metadata word", () => {
    const quiet = new DataView(encode_engine_open({ network_autostart: false }).buffer);
    expect(quiet.getUint32(4, true)).toBe(41);
    expect(quiet.getUint32(8, true)).toBe(0x80_00_00_00);
    const sized = new DataView(
        encode_engine_open({ max_metadata_size: 65_536, network_autostart: false }).buffer
    );
    expect(sized.getUint32(8, true)).toBe(0x80_01_00_00);
    const loud = new DataView(encode_engine_open({ network_autostart: true }).buffer);
    expect(loud.getUint32(8, true)).toBe(0);
    expect(() => encode_engine_open({ network_autostart: 1 as unknown as boolean })).toThrow(
        "InvalidEngineRequest"
    );
});

test("configured capacity reaches startup once and invalid capacity submits no request", async () => {
    const requests: Uint8Array[] = [];
    const command = <T>(source: Uint8Array, decode: (bytes: Uint8Array) => T): Promise<T> => {
        requests.push(new Uint8Array(source));
        return Promise.resolve(decode(snapshot_bytes()));
    };
    const backend = await create_engine_with(command, undefined, 5);
    expect(requests).toHaveLength(1);
    expect(requests[0]).toEqual(encode_engine_open(5));
    await backend.close();
    expect(requests).toHaveLength(2);
    await expect(create_engine_with(command, undefined, 4097)).rejects.toThrow(
        "InvalidEngineRequest"
    );
    expect(requests).toHaveLength(2);
});

const feed_encoder = new TextEncoder();

function feed_reply(magic: string, operation: number, header: number, tail: Uint8Array) {
    const bytes = new Uint8Array(header + tail.byteLength);
    bytes.set(feed_encoder.encode(magic));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, operation, true);
    bytes.set(tail, header);
    return { bytes, view };
}

test("feed codec encodes stateless BEP39 and BEP36 requests with exact bounds", () => {
    const payload = feed_encoder.encode("d4:infodee");
    const plain = encode_feed_request(17, { operation: 80, payload });
    const view = new DataView(plain.buffer);
    expect([4, 12, 16, 20, 36].map((at) => view.getUint32(at, true))).toEqual([80, 10, 0, 0, 17]);
    expect(plain.byteLength).toBe(64 + 10);
    const evaluate = encode_feed_request(17, {
        info_hash: "ab".repeat(20),
        operation: 81,
        originator: new Uint8Array([7, 8]),
        payload,
        response: { now_sec: 1_800_000_000, status: 404 },
    });
    const evaluate_view = new DataView(evaluate.buffer);
    expect(evaluate_view.getUint32(16, true)).toBe(404);
    expect(evaluate_view.getUint32(20, true)).toBe(2);
    expect(evaluate_view.getBigUint64(24, true)).toBe(1_800_000_000n);
    expect(evaluate[59]).toBe(0xab);
    expect(Array.from(evaluate.subarray(64, 66))).toEqual([7, 8]);
    expect(() =>
        encode_feed_request(17, { operation: 82, payload: new Uint8Array(1_048_577) })
    ).toThrow("InputTooLarge");
    expect(() => encode_feed_request(17, { info_hash: "zz", operation: 81, payload })).toThrow(
        "InvalidInfoHash"
    );
    expect(() => encode_feed_request(0, { operation: 80, payload })).toThrow(
        "InvalidEngineSession"
    );
});

test("feed codec decodes update urls outcomes and capped RSS items", () => {
    const url = feed_encoder.encode("http://f/a");
    const request = feed_encoder.encode("http://f/a?info_hash=00");
    const inspected = feed_reply("ZTF1", 80, 56, new Uint8Array([...url, ...request]));
    inspected.view.setUint32(12, 1, true);
    inspected.view.setUint32(16, url.byteLength, true);
    inspected.view.setUint32(20, request.byteLength, true);
    inspected.bytes.fill(0x11, 32, 52);
    expect(decode_torrent_update_url(inspected.bytes).value).toEqual({
        info_hash: "11".repeat(20),
        originator: null,
        request_url: "http://f/a?info_hash=00",
        url: "http://f/a",
    });
    inspected.view.setUint32(12, 0, true);
    expect(() => decode_torrent_update_url(inspected.bytes)).toThrow("InvalidFeedSnapshot");
    const update = feed_reply("ZTF2", 81, 56, url);
    update.view.setUint32(12, 3, true);
    update.view.setUint32(16, 5, true);
    update.view.setUint32(24, url.byteLength, true);
    expect(decode_torrent_update_outcome(update.bytes).value).toMatchObject({
        automatic: true,
        next_update_url: "http://f/a",
        outcome: "update",
        signer: null,
    });
    const unchanged = feed_reply("ZTF2", 81, 56, new Uint8Array());
    unchanged.view.setUint32(12, 2, true);
    expect(decode_torrent_update_outcome(unchanged.bytes).value).toEqual({ outcome: "unchanged" });
    unchanged.view.setUint32(12, 4, true);
    expect(() => decode_torrent_update_outcome(unchanged.bytes)).toThrow("InvalidFeedSnapshot");
    const title = feed_encoder.encode("One");
    const item = new Uint8Array(84 + title.byteLength + url.byteLength);
    const item_view = new DataView(item.buffer);
    item_view.setUint32(0, 3, true);
    item_view.setUint32(4, 3, true);
    item_view.setBigUint64(8, 42n, true);
    item.fill(0xe3, 32, 52);
    item_view.setUint32(52, title.byteLength, true);
    item_view.setUint32(80, url.byteLength, true);
    item.set(title, 84);
    item.set(url, 84 + title.byteLength);
    const feed = feed_reply("ZTF3", 82, 40, new Uint8Array([...title, ...item]));
    feed.view.setUint32(12, 1, true);
    feed.view.setUint32(16, 30, true);
    feed.view.setUint32(20, 2, true);
    feed.view.setUint32(24, 1, true);
    feed.view.setUint32(28, 4, true);
    feed.view.setUint32(32, title.byteLength, true);
    const decoded = decode_rss_feed(feed.bytes).value;
    expect(decoded).toMatchObject({ items_skipped: 4, items_total: 2, title: "One", ttl_sec: 30 });
    expect(decoded.items[0]).toMatchObject({
        enclosure_length_bytes: 42n,
        info_hash: "e3".repeat(20),
        link_source: "link",
        media_size_bytes: null,
        title: "One",
        torrent_link: "http://f/a",
    });
    expect(() => decode_rss_feed(feed.bytes.subarray(0, feed.bytes.byteLength - 1))).toThrow(
        "InvalidFeedSnapshot"
    );
});

test("feed engine facade evaluates updates against the inspected current torrent", async () => {
    const operations: number[] = [];
    const engine = wrap_engine(
        await create_engine_with((source, decode) => {
            const view = new DataView(source.buffer, source.byteOffset, source.byteLength);
            const operation = view.getUint32(4, true);
            operations.push(operation);
            if (operation === 0) {
                return decode(snapshot_bytes());
            }
            if (operation === 80) {
                const reply = feed_reply("ZTF1", 80, 56, new Uint8Array());
                reply.bytes.fill(0x22, 32, 52);
                return decode(reply.bytes);
            }
            expect(source[40]).toBe(0x22);
            expect(view.getUint32(16, true)).toBe(200);
            const reply = feed_reply("ZTF2", 81, 56, new Uint8Array());
            reply.view.setUint32(12, 1, true);
            return decode(reply.bytes);
        })
    );
    const outcome = await engine.evaluate_torrent_update(new Uint8Array([1]), new Uint8Array([2]));
    expect(outcome.data).toEqual({ outcome: "no_update" });
    expect(operations).toEqual([0, 80, 81]);
    expect(torrent_update_poll_interval_ms()).toBe(3_600_000);
    expect(torrent_update_poll_interval_ms({ ttl_sec: 30 })).toBe(60_000);
    expect(torrent_update_poll_interval_ms({ interval_ms: 9e15 })).toBe(604_800_000);
    expect(() => torrent_update_poll_interval_ms({ interval_ms: -1 })).toThrow("InvalidTimeout");
});

test("BEP49 feed subscriptions encode requests and decode native updates", () => {
    const subscribe = encode_subscription_request(7, { operation: feed_operation_subscribe });
    const fields = new DataView(subscribe.buffer);
    expect(subscribe.byteLength).toBe(64);
    expect(fields.getUint32(4, true)).toBe(76);
    expect(fields.getUint32(16, true)).toBe(0);
    const accept = encode_subscription_request(7, {
        obtained_from: "magnet:?xs=urn:btpk:aa",
        operation: feed_operation_accept,
        subscription: 65_537,
        torrent: new Uint8Array([1, 2, 3]),
    });
    const accepted = new DataView(accept.buffer);
    expect(accepted.getUint32(12, true)).toBe(3);
    expect(accepted.getUint32(16, true)).toBe(65_537);
    expect(accepted.getUint32(20, true)).toBe(22);
    expect(accept.byteLength).toBe(64 + 22 + 3);
    expect(() =>
        encode_subscription_request(7, { operation: feed_operation_accept, subscription: 1 })
    ).toThrow("InvalidEngineRequest");
    expect(() =>
        encode_subscription_request(7, { operation: feed_operation_unsubscribe, subscription: 0 })
    ).toThrow("FeedSubscriptionNotFound");
    const state = new Uint8Array(24);
    state.set(new TextEncoder().encode("ZTF4"));
    const state_view = new DataView(state.buffer);
    state_view.setUint32(4, 7, true);
    state_view.setUint32(8, 76, true);
    state_view.setUint32(12, 65_537, true);
    expect(decode_feed_subscription(state).value.id).toBe(65_537);
    const update = new Uint8Array(40 + 36 + 1 + 4);
    update.set(new TextEncoder().encode("ZTF5"));
    const view = new DataView(update.buffer);
    view.setUint32(4, 7, true);
    view.setUint32(8, 77, true);
    view.setUint32(12, 2, true);
    view.setUint32(16, 1, true);
    view.setUint32(20, 4, true);
    view.setUint32(28, 1, true);
    view.setUint32(32, 1, true);
    view.setUint32(36, 65_537, true);
    view.setUint32(40, 3, true);
    view.setBigUint64(44, 9n, true);
    update.fill(0xab, 52, 72);
    view.setUint32(72, 1, true);
    update.set(new TextEncoder().encode("dsrc"), 77);
    update[76] = 0x64;
    const decoded = decode_feed_update(update).value;
    expect(decoded.items[0]).toEqual({
        file_index: 3,
        length_bytes: 9n,
        name: "d",
        sha1: "ab".repeat(20),
    });
    expect(decoded.update_source).toBe("dsrc");
    expect(decoded.archive_next).toBeNull();
    expect(() => decode_feed_update(update.subarray(0, update.byteLength - 1))).toThrow();
});
