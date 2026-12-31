import assert from "node:assert/strict";
import { createSocket, type RemoteInfo, type Socket } from "node:dgram";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { create_https_tracker } from "./https_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";

export type Tracker = {
    socket: Socket;
    events: number[];
    identity?: Buffer;
    source_port?: number;
    key?: number;
    peer_port?: number;
    uploaded_bytes?: bigint;
    interval_seconds: number;
    transaction?: number;
    failure?: unknown;
    mirror?: Tracker;
};

function respond(tracker: Tracker, bytes: Buffer, remote: RemoteInfo, hash: Buffer): void {
    assert(bytes.length >= 16);
    const action = bytes.readUInt32BE(8);
    const transaction = bytes.readUInt32BE(12);
    assert.notEqual(transaction, tracker.transaction);
    tracker.transaction = transaction;
    tracker.source_port ??= remote.port;
    assert.equal(remote.port, tracker.source_port);
    if (action === 0) {
        assert.equal(bytes.length, 16);
        const response = Buffer.alloc(16);
        response.writeUInt32BE(transaction, 4);
        response.writeBigUInt64BE(10021n, 8);
        tracker.socket.send(response, remote.port, remote.address);
        return;
    }
    assert.equal(action, 1);
    assert.equal(bytes.readBigUInt64BE(0), 10021n);
    assert.deepEqual(bytes.subarray(16, 36), hash);
    tracker.identity ??= Buffer.from(bytes.subarray(36, 56));
    assert.deepEqual(bytes.subarray(36, 56), tracker.identity);
    tracker.key ??= bytes.readUInt32BE(88);
    assert.equal(bytes.readUInt32BE(88), tracker.key);
    assert.equal(bytes.readBigUInt64BE(56), 0n);
    assert.equal(bytes.readBigUInt64BE(64), 0n);
    assert.equal(bytes.readInt32BE(92), 0);
    const peer_port = bytes.readUInt16BE(96);
    assert(peer_port > 0);
    tracker.peer_port ??= peer_port;
    assert.equal(peer_port, tracker.peer_port);
    tracker.uploaded_bytes = bytes.readBigUInt64BE(72);
    assert(tracker.events.length < 16);
    tracker.events.push(bytes.readUInt32BE(80));
    const response = Buffer.alloc(20);
    response.writeUInt32BE(1);
    response.writeUInt32BE(transaction, 4);
    response.writeUInt32BE(tracker.interval_seconds, 8);
    tracker.socket.send(response, remote.port, remote.address);
}

function connect(socket: Socket, bytes: Buffer, remote: RemoteInfo): void {
    assert.equal(bytes.length, 16);
    const response = Buffer.alloc(16);
    response.writeUInt32BE(bytes.readUInt32BE(12), 4);
    response.writeBigUInt64BE(10021n, 8);
    socket.send(response, remote.port, remote.address);
}

function announcer(tracker: Tracker, bytes: Buffer, remote: RemoteInfo, hash: Buffer) {
    const { mirror } = tracker;
    if (!mirror) {
        return { hash, target: tracker };
    }
    const announced = bytes.length >= 36 && bytes.readUInt32BE(8) === 1;
    if (announced && bytes.subarray(16, 36).equals(hash)) {
        return { hash, target: tracker };
    }
    if (announced) {
        return { hash: bytes.subarray(16, 36), target: mirror };
    }
    const known = [tracker, mirror].find((value) => value.source_port === remote.port);
    return known ? { hash, target: known } : undefined;
}

export async function create_tracker(
    hash: Buffer,
    interval_seconds = 1,
    mirror_hash?: Buffer
): Promise<Tracker> {
    const tracker: Tracker = { events: [], interval_seconds, socket: createSocket("udp4") };
    if (mirror_hash) {
        tracker.mirror = { events: [], interval_seconds, socket: tracker.socket };
    }
    report_socket_errors(tracker.socket, (error) => {
        tracker.failure ??= error;
    });
    tracker.socket.on("message", (bytes, remote) => {
        try {
            const route = announcer(tracker, bytes, remote, hash);
            if (!route) {
                connect(tracker.socket, bytes, remote);
                return;
            }
            if (route.target === tracker.mirror) {
                assert(mirror_hash && route.hash.equals(mirror_hash));
            }
            respond(route.target, bytes, remote, route.hash);
        } catch (cause) {
            tracker.failure = cause;
        }
    });
    await new Promise<void>((resolve, reject) => {
        tracker.socket.once("error", reject);
        tracker.socket.bind(0, "127.0.0.1", resolve);
    });
    return tracker;
}

export function torrent_with_tracker(info: Buffer, url: string): Buffer {
    return Buffer.concat([
        Buffer.from(`d8:announce${Buffer.byteLength(url)}:${url}4:info`),
        info,
        Buffer.from("e"),
    ]);
}

async function observe(
    engine: Engine,
    handle: number,
    matches: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        if (matches(snapshot)) {
            return snapshot;
        }
        await delay(10);
    }
    throw new Error("TrackerDeadline");
}

export async function check_seed_tracker(
    engine: Engine,
    source_path: string,
    info: Buffer,
    info_hash: Buffer,
    options: { manual?: boolean } = {}
): Promise<void> {
    const tracker = await create_tracker(info_hash, options.manual ? 3600 : 1);
    try {
        const endpoint = tracker.socket.address();
        const torrent = torrent_with_tracker(info, `udp://localhost:${endpoint.port}`);
        const handle = unwrap(await engine.start_seed({ source_path, torrent }));
        if (options.manual) {
            await observe(engine, handle, (s) => s.listening && s.tracker.announces === 1);
            for (const result of await Promise.all([
                engine.reannounce(handle),
                engine.reannounce(handle),
                engine.reannounce(handle),
            ])) {
                unwrap(result);
            }
        }
        await observe(engine, handle, (s) => s.listening && s.tracker.announces >= 2);
        assert.equal(tracker.failure, undefined);
        assert.deepEqual(tracker.events, [2, 0]);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal((await engine.reannounce(handle)).error?.code, "TransferNotRunning");
        assert.equal(paused.tracker.phase, "stopped");
        assert.equal(paused.tracker.error, null);
        assert.equal(paused.tracker.failures, 0);
        assert.equal(paused.tracker.announces, 2);
        await tracker_stopped(() => tracker.events);
        assert.deepEqual(tracker.events, [2, 0, 3]);
        unwrap(await engine.remove(handle));
        const disabled = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path,
                torrent,
            })
        );
        const snapshot = await observe(engine, disabled, (s) => s.listening);
        assert.equal(snapshot.tracker.enabled, false);
        assert.equal((await engine.reannounce(disabled)).error?.code, "InvalidTrackerStatus");
        unwrap(await engine.remove(disabled));
        assert.deepEqual(tracker.events, [2, 0, 3]);
    } finally {
        tracker.socket.close();
    }
    await check_untrusted_https_seed(engine, source_path, info);
}

async function check_untrusted_https_seed(
    engine: Engine,
    source_path: string,
    info: Buffer
): Promise<void> {
    let requests = 0;
    const server = create_https_tracker((_request, response) => {
        requests += 1;
        response.destroy();
    });
    let handle: number | undefined;
    try {
        await new Promise<void>((resolve, reject) => {
            server.once("error", reject);
            server.listen(0, "127.0.0.1", resolve);
        });
        const address = server.address();
        assert(address && typeof address === "object");
        const active = unwrap(
            await engine.start_seed({
                source_path,
                torrent: torrent_with_tracker(info, `https://127.0.0.1:${address.port}/announce`),
            })
        );
        handle = active;
        const degraded = await observe(engine, active, (snapshot) => snapshot.tracker.failures > 0);
        assert.equal(degraded.tracker.enabled, true);
        assert.equal(degraded.tracker.error?.code, "CertificateUntrusted");
        assert.equal(degraded.tracker.announces, 0);
        assert(degraded.listening);
        assert.equal(requests, 0);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        server.closeAllConnections();
        if (server.listening) {
            await new Promise<void>((resolve) => server.close(() => resolve()));
        }
    }
}
