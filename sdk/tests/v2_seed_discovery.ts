import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo } from "node:dgram";
import { readFile } from "node:fs/promises";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { create_https_tracker, tls_root_der } from "./https_tracker.ts";
import { create_tracker } from "./seed_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

type Clients = (address: string, identity?: string) => Promise<void>;
const binary_pattern = /^(?:%[\da-f]{2}){20}$/iu;
const port_pattern = /^(?<port>\d+)e/u;

async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        assert.notEqual(value.state, "failed", value.error?.message ?? "");
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("V2SeedDiscoveryDeadline");
}

async function torrent_with_tracker(directory: string, url: string): Promise<Uint8Array> {
    const source = await readFile(join(directory, "v2.torrent"));
    return new Uint8Array(
        Buffer.concat([
            Buffer.from(`d8:announce${Buffer.byteLength(url)}:${url}`),
            source.subarray(1),
        ])
    );
}

function binary(url: string, key: string): Buffer {
    const value = url
        .split("&")
        .find((part) => part.startsWith(`${key}=`))
        ?.slice(key.length + 1);
    assert(value && binary_pattern.test(value));
    return Buffer.from(value.replaceAll("%", ""), "hex");
}

class HttpTracker {
    readonly server: Server;
    readonly hash: Buffer;
    readonly events: string[] = [];
    readonly secure: boolean;
    identity: string | undefined;
    key: string | undefined;
    port: string | undefined;
    uploaded = 0n;
    callbacks = 0;
    failure: unknown = null;
    url = "";

    constructor(hash: Buffer, secure: boolean) {
        this.hash = hash;
        this.secure = secure;
        const create = secure ? create_https_tracker : createServer;
        this.server = create((request, response) => {
            try {
                this.respond(request, response);
            } catch (error) {
                this.failure ??= error;
                response.destroy();
            }
        });
    }

    async listen(): Promise<void> {
        await bounded(
            new Promise<void>((resolve, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", resolve);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        const scheme = this.secure ? "https" : "http";
        const host = this.secure ? "127.0.0.1" : "localhost";
        this.url = `${scheme}://${host}:${address.port}/announce?token=a%2Bb`;
    }

    async close(): Promise<void> {
        this.server.closeAllConnections();
        if (this.server.listening) {
            await bounded(new Promise<void>((resolve) => this.server.close(() => resolve())));
        }
    }

    private respond(request: IncomingMessage, response: ServerResponse): void {
        assert(++this.callbacks <= 16);
        assert.equal(request.method, "GET");
        const raw = request.url ?? "";
        assert(raw.startsWith("/announce?token=a%2Bb&"));
        const query = raw.slice(raw.indexOf("?") + 1);
        const url = new URL(raw, "http://localhost");
        assert.equal(url.searchParams.get("token"), "a+b");
        assert.deepEqual(binary(query, "info_hash"), this.hash);
        const identity = binary(query, "peer_id").toString("hex");
        this.identity ??= identity;
        assert.equal(identity, this.identity);
        this.key ??= url.searchParams.get("key") ?? "";
        this.port ??= url.searchParams.get("port") ?? "";
        assert(this.key.length > 0 && Number(this.port) > 0);
        assert.equal(url.searchParams.get("key"), this.key);
        assert.equal(url.searchParams.get("port"), this.port);
        assert.equal(url.searchParams.get("left"), "0");
        assert.equal(url.searchParams.get("downloaded"), "0");
        assert.equal(url.searchParams.get("numwant"), "0");
        const event = url.searchParams.get("event") ?? "none";
        assert(["started", "none", "stopped"].includes(event));
        this.events.push(event);
        const uploaded = BigInt(url.searchParams.get("uploaded") ?? "-1");
        assert(uploaded >= this.uploaded && uploaded <= 145_540n);
        this.uploaded = uploaded;
        if (event === "stopped") {
            assert.equal(this.uploaded, 145_540n);
        }
        const body = Buffer.from("d8:intervali1e5:peers0:e");
        response.writeHead(200, { "Content-Length": String(body.length) });
        response.end(body);
    }
}

async function udp(
    engine: Engine,
    directory: string,
    hash: Buffer,
    clients: Clients
): Promise<void> {
    const tracker = await create_tracker(hash);
    let handle: number | undefined;
    try {
        const { port } = tracker.socket.address();
        handle = unwrap(
            await engine.start_seed({
                peer_timeout_ms: 4000,
                source_path: join(directory, "expected"),
                torrent: await torrent_with_tracker(directory, `udp://localhost:${port}/announce`),
            })
        );
        const ready = await observe(
            engine,
            handle,
            (value) => value.listening && value.tracker.announces >= 1
        );
        assert(ready.bound_address && tracker.identity);
        assert.equal(tracker.peer_port, Number(ready.bound_address.split(":").at(-1)));
        await clients(ready.bound_address, tracker.identity.toString("hex"));
        await observe(
            engine,
            handle,
            (value) =>
                value.uploaded_bytes === 145_540n &&
                value.tracker.announces >= 2 &&
                tracker.uploaded_bytes === 145_540n
        );
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.tracker.phase, "stopped");
        assert.equal(paused.tracker.failures, 0);
        assert.equal(tracker.failure, undefined);
        await tracker_stopped(() => tracker.events);
        assert.equal(tracker.events[0], 2);
        assert.equal(tracker.events.at(-1), 3);
        assert(tracker.events.slice(1, -1).length >= 1);
        assert(tracker.events.slice(1, -1).every((event) => event === 0));
        assert.equal(tracker.uploaded_bytes, 145_540n);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await bounded(new Promise<void>((resolve) => tracker.socket.close(resolve)));
    }
}

async function http(
    engine: Engine,
    directory: string,
    hash: Buffer,
    clients: Clients,
    secure: boolean
): Promise<void> {
    const tracker = new HttpTracker(hash, secure);
    let handle: number | undefined;
    try {
        await tracker.listen();
        handle = unwrap(
            await engine.start_seed({
                peer_timeout_ms: 4000,
                source_path: join(directory, "expected"),
                torrent: await torrent_with_tracker(directory, tracker.url),
                ...(secure ? { tls_root_der: Uint8Array.from(tls_root_der) } : {}),
            })
        );
        const ready = await observe(
            engine,
            handle,
            (value) => value.listening && value.tracker.announces >= 1
        );
        assert(ready.bound_address && tracker.identity);
        assert.equal(Number(tracker.port), Number(ready.bound_address.split(":").at(-1)));
        await clients(ready.bound_address, tracker.identity);
        await observe(
            engine,
            handle,
            (value) =>
                value.uploaded_bytes === 145_540n &&
                value.tracker.announces >= 2 &&
                tracker.uploaded === 145_540n
        );
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.tracker.phase, "stopped");
        assert.equal(paused.tracker.failures, 0);
        assert.equal(tracker.failure, null);
        await tracker_stopped(() => tracker.events);
        assert.equal(tracker.events[0], "started");
        assert.equal(tracker.events.at(-1), "stopped");
        assert(tracker.events.slice(1, -1).length >= 1);
        assert(tracker.events.slice(1, -1).every((event) => event === "none"));
        assert.equal(tracker.uploaded, 145_540n);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await tracker.close();
    }
}

async function wrong_root(engine: Engine, directory: string, hash: Buffer): Promise<void> {
    const tracker = new HttpTracker(hash, true);
    let handle: number | undefined;
    try {
        await tracker.listen();
        const root = await readFile(new URL("./fixtures/wrong_root.der", import.meta.url));
        handle = unwrap(
            await engine.start_seed({
                source_path: join(directory, "expected"),
                tls_root_der: Uint8Array.from(root),
                torrent: await torrent_with_tracker(directory, tracker.url),
                tracker_timeout_ms: 1000,
            })
        );
        const degraded = await observe(engine, handle, (value) => value.tracker.failures > 0);
        assert.equal(degraded.listening, true);
        assert.equal(degraded.tracker.announces, 0);
        assert.equal(degraded.tracker.error?.code, "CertificateSignatureInvalid");
        assert.equal(tracker.callbacks, 0);
        unwrap(await engine.pause(handle));
        assert.equal(tracker.callbacks, 0);
        assert.equal(tracker.failure, null);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await tracker.close();
    }
}

class Dht {
    readonly socket = createSocket("udp4");
    readonly hash: Buffer;
    readonly transactions: string[] = [];
    identity: Buffer | undefined;
    source_port = 0;
    peer_port = 0;
    gets = 0;
    announces = 0;
    failure: unknown = null;
    bootstrap = "";

    constructor(hash: Buffer) {
        this.hash = hash;
    }

    async listen(): Promise<void> {
        this.socket.on("message", (bytes, remote) => {
            try {
                this.query(bytes, remote);
            } catch (error) {
                this.failure ??= error;
            }
        });
        report_socket_errors(this.socket, (error) => {
            this.failure ??= error;
        });
        await bounded(
            new Promise<void>((resolve, reject) => {
                this.socket.once("error", reject);
                this.socket.bind(0, "127.0.0.1", resolve);
            })
        );
        this.bootstrap = `127.0.0.1:${this.socket.address().port}`;
    }

    private query(bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length <= 1024);
        const prefix = Buffer.from("d1:ad2:id20:");
        assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
        const identity = bytes.subarray(prefix.length, prefix.length + 20);
        this.identity ??= Buffer.from(identity);
        assert.deepEqual(identity, this.identity);
        if (this.source_port === 0) {
            this.source_port = remote.port;
        }
        assert.equal(remote.port, this.source_port);
        const head = Buffer.concat([prefix, identity, Buffer.from("9:info_hash20:"), this.hash]);
        assert.deepEqual(bytes.subarray(0, head.length), head);
        const remaining = bytes.subarray(head.length);
        if (remaining.subarray(0, 6).toString() === "4:want") {
            this.get(remaining, remote);
        } else {
            this.announce(remaining, remote);
        }
    }

    private transaction(bytes: Buffer, prefix: Buffer): Buffer {
        assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
        const value = bytes.subarray(prefix.length, prefix.length + 4);
        assert.equal(value.length, 4);
        assert.equal(bytes.subarray(prefix.length + 4).toString(), "1:y1:qe");
        assert(this.transactions.length < 4);
        assert(!this.transactions.includes(value.toString("hex")));
        this.transactions.push(value.toString("hex"));
        return value;
    }

    private get(bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(++this.gets, 1);
        const transaction = this.transaction(
            bytes,
            Buffer.from("4:wantl2:n4ee1:q9:get_peers2:roi1e1:t4:")
        );
        this.reply(remote, transaction, Buffer.from("5:nodes0:5:token4:t0k!"));
    }

    private announce(bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(++this.announces, 1);
        assert.equal(bytes.subarray(0, 7).toString(), "4:porti");
        const match = bytes.subarray(7).toString().match(port_pattern);
        assert(match?.groups?.port);
        this.peer_port = Number(match.groups.port);
        assert(this.peer_port > 0 && this.peer_port <= 65_535);
        const prefix = Buffer.from(
            `4:porti${this.peer_port}e5:token4:t0k!e1:q13:announce_peer2:roi1e1:t4:`
        );
        this.reply(remote, this.transaction(bytes, prefix), Buffer.alloc(0));
    }

    private reply(remote: RemoteInfo, transaction: Buffer, body: Buffer): void {
        this.socket.send(
            Buffer.concat([
                Buffer.from("d1:rd2:id20:"),
                Buffer.alloc(20, 0x51),
                body,
                Buffer.from("e1:t4:"),
                transaction,
                Buffer.from("1:y1:re"),
            ]),
            remote.port,
            remote.address
        );
    }
}

async function dht(
    engine: Engine,
    directory: string,
    hash: Buffer,
    clients: Clients
): Promise<void> {
    const network = new Dht(hash);
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                dht_bootstrap: network.bootstrap,
                dht_timeout_ms: 1000,
                source_path: join(directory, "expected"),
                torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
            })
        );
        const ready = await observe(
            engine,
            handle,
            (value) => value.listening && value.dht.announces === 1
        );
        assert(ready.bound_address);
        assert.equal(network.peer_port, Number(ready.bound_address.split(":").at(-1)));
        assert.equal(ready.dht.lookups, 1);
        assert.equal(ready.dht.failures, 0);
        await clients(ready.bound_address);
        await observe(engine, handle, (value) => value.uploaded_bytes === 145_540n);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.dht.phase, "stopped");
        assert.equal(network.failure, null);
        assert.equal(network.gets, 1);
        assert.equal(network.announces, 1);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await bounded(new Promise<void>((resolve) => network.socket.close(resolve)));
    }
}

async function private_dht(engine: Engine, directory: string, hash: Buffer): Promise<void> {
    const network = new Dht(hash);
    try {
        await network.listen();
        const info = await readFile(join(directory, "expected.info"));
        const source = await readFile(join(directory, "v2.torrent"));
        const private_info = Buffer.concat([info.subarray(0, -1), Buffer.from("7:privatei1ee")]);
        const torrent = Buffer.concat([
            source.subarray(0, 7),
            private_info,
            source.subarray(7 + info.length),
        ]);
        const result = await engine.start_seed({
            dht_bootstrap: network.bootstrap,
            source_path: join(directory, "expected"),
            torrent: new Uint8Array(torrent),
        });
        assert.equal(result.error?.code, "PrivateTorrentDhtForbidden");
        assert.equal(network.gets, 0);
        assert.equal(network.announces, 0);
        assert.equal(network.failure, null);
    } finally {
        await bounded(new Promise<void>((resolve) => network.socket.close(resolve)));
    }
}

export async function check_v2_seed_discovery(
    engine: Engine,
    directory: string,
    clients: Clients
): Promise<void> {
    const info = await readFile(join(directory, "expected.info"));
    const hash = createHash("sha256").update(info).digest().subarray(0, 20);
    await udp(engine, directory, hash, clients);
    await http(engine, directory, hash, clients, false);
    await http(engine, directory, hash, clients, true);
    await wrong_root(engine, directory, hash);
    await dht(engine, directory, hash, clients);
    await private_dht(engine, directory, hash);
}
