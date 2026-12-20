import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type Socket as DatagramSocket, type RemoteInfo } from "node:dgram";
import { readFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";

const data = Buffer.from("dht-resolved-native-payload");
const bootstrap_id = Buffer.alloc(20, 0x51);
const leaf_id = Buffer.alloc(20, 0x52);
type Connection = {
    hello: boolean;
    metadata: boolean;
    pending: Buffer;
    requested: boolean;
    identity?: Buffer;
    phase: number;
    data: boolean;
};
type Query = { identity: Buffer; transaction: Buffer };
type Session = Query & { source_port: number; hops: number };
type RunOptions = {
    name: string;
    pause?: boolean;
    private_source?: boolean;
    empty_peers?: boolean;
    silent_contacts?: boolean;
};

function frame(payload: Buffer): Buffer {
    const bytes = Buffer.alloc(4);
    bytes.writeUInt32BE(payload.length);
    return Buffer.concat([bytes, payload]);
}

function compact(port: number): Buffer {
    const bytes = Buffer.from([127, 0, 0, 1, 0, 0]);
    bytes.writeUInt16BE(port, 4);
    return bytes;
}

function metainfo(private_source: boolean): Buffer {
    return Buffer.concat([
        Buffer.from(`d6:lengthi${data.length}e4:name3:dht12:piece lengthi32768e6:pieces20:`),
        createHash("sha1").update(data).digest(),
        Buffer.from(private_source ? "7:privatei1ee" : "e"),
    ]);
}

class Network {
    readonly bootstrap = createSocket("udp4");
    readonly leaf = createSocket("udp4");
    readonly silent: readonly DatagramSocket[];
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly bound_udp = new Set<DatagramSocket>();
    readonly waiting = new Set<Socket>();
    readonly sessions: Session[] = [];
    readonly data_identities: Buffer[] = [];
    readonly peer_identities: Buffer[] = [];
    phase = 0;
    readonly info: Buffer;
    readonly info_hash: Buffer;
    readonly uri: string;
    readonly options: RunOptions;
    failure: unknown = null;
    callbacks = 0;
    requests = 0;
    metadata_requests = 0;
    connections = 0;
    responses = 0;
    silent_queries = 0;
    release_data: boolean;
    peer_port = 0;

    constructor(options: RunOptions) {
        this.options = options;
        this.silent = options.silent_contacts
            ? [createSocket("udp4"), createSocket("udp4"), createSocket("udp4")]
            : [];
        this.info = metainfo(options.private_source ?? false);
        this.info_hash = createHash("sha1").update(this.info).digest();
        this.uri = `magnet:?xt=urn:btih:${this.info_hash.toString("hex")}`;
        this.release_data = !options.pause;
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", resolve);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.peer_port = address.port;
        for (const socket of [this.bootstrap, this.leaf, ...this.silent]) {
            socket.on("message", (bytes, remote) => {
                try {
                    assert(++this.callbacks <= 128);
                    this.query(socket, bytes, remote);
                } catch (error) {
                    this.failure ??= error;
                }
            });
            report_socket_errors(socket, (error) => {
                this.failure ??= error;
            });
            await new Promise<void>((resolve, reject) => {
                socket.once("error", reject);
                socket.bind(0, "127.0.0.1", resolve);
            });
            this.bound_udp.add(socket);
        }
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await new Promise<void>((resolve) => this.server.close(() => resolve()));
        }
        for (const socket of this.bound_udp) {
            await new Promise<void>((resolve) => socket.close(resolve));
        }
    }

    private parse_query(bytes: Buffer): Query {
        const prefix = Buffer.from("d1:ad2:id20:");
        assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
        const identity = bytes.subarray(prefix.length, prefix.length + 20);
        const head = Buffer.concat([
            prefix,
            identity,
            Buffer.from("9:info_hash20:"),
            this.info_hash,
            Buffer.from("4:wantl2:n4ee1:q9:get_peers2:roi1e1:t4:"),
        ]);
        assert.deepEqual(bytes.subarray(0, head.length), head);
        const transaction = bytes.subarray(head.length, head.length + 4);
        assert.equal(transaction.length, 4);
        assert.equal(bytes.subarray(head.length + 4).toString(), "1:y1:qe");
        return { identity: Buffer.from(identity), transaction: Buffer.from(transaction) };
    }

    private query(socket: DatagramSocket, bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length <= 1024);
        const query = this.parse_query(bytes);
        if (socket === this.bootstrap) {
            assert(this.sessions.length < (this.options.empty_peers ? 4 : 2));
            this.sessions.push({ ...query, hops: 1, source_port: remote.port });
            const nodes = Buffer.concat([leaf_id, compact(this.leaf.address().port)]);
            const response = Buffer.concat([
                Buffer.from("d1:rd2:id20:"),
                bootstrap_id,
                Buffer.from("5:nodes26:"),
                nodes,
                Buffer.from("5:token1:xe1:t4:"),
                query.transaction,
                Buffer.from("1:y1:re"),
            ]);
            socket.send(response, remote.port, remote.address);
            return;
        }
        if (this.silent.includes(socket)) {
            const session = this.sessions.at(-1);
            assert(session);
            assert.equal(remote.port, session.source_port);
            assert.deepEqual(query.identity, session.identity);
            assert.equal(session.hops, 2);
            assert(++this.silent_queries <= this.silent.length);
            return;
        }
        const session = this.sessions.find(
            (value) =>
                value.hops === 1 &&
                value.source_port === remote.port &&
                value.identity.equals(query.identity)
        );
        assert(session);
        assert.equal(session.hops, 1);
        assert(!session.transaction.equals(query.transaction));
        session.hops++;
        const payload = this.options.empty_peers
            ? Buffer.from("5:nodes0:5:token1:x")
            : Buffer.concat([
                  this.referrals(),
                  Buffer.from("5:token1:x6:valuesl6:"),
                  compact(this.peer_port),
                  Buffer.from("e"),
              ]);
        const response = Buffer.concat([
            Buffer.from("d1:rd2:id20:"),
            leaf_id,
            payload,
            Buffer.from("e1:t4:"),
            query.transaction,
            Buffer.from("1:y1:re"),
        ]);
        socket.send(response, remote.port, remote.address);
    }

    private referrals(): Buffer {
        if (this.silent.length === 0) {
            return Buffer.alloc(0);
        }
        const nodes = Buffer.concat(
            this.silent.map((socket, index) =>
                Buffer.concat([Buffer.alloc(20, 0x53 + index), compact(socket.address().port)])
            )
        );
        return Buffer.concat([Buffer.from(`5:nodes${nodes.length}:`), nodes]);
    }

    private connect(socket: Socket): void {
        this.sockets.add(socket);
        if (++this.connections > 4) {
            this.failure ??= new Error("DhtPeerConnectionLimitExceeded");
            socket.destroy();
            return;
        }
        const connection: Connection = {
            data: false,
            hello: false,
            metadata: false,
            pending: Buffer.alloc(0),
            phase: this.phase,
            requested: false,
        };
        socket.on("close", () => {
            this.sockets.delete(socket);
            this.waiting.delete(socket);
        });
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failure ??= error;
            }
        });
        socket.on("data", (bytes) => {
            try {
                assert(++this.callbacks <= 128);
                this.receive(
                    socket,
                    connection,
                    typeof bytes === "string" ? Buffer.from(bytes) : bytes
                );
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private receive(socket: Socket, connection: Connection, bytes: Buffer): void {
        assert(connection.pending.length + bytes.length <= 4096);
        connection.pending = Buffer.concat([connection.pending, bytes]);
        if (!connection.hello) {
            if (connection.pending.length < 68) {
                return;
            }
            this.handshake(socket, connection, connection.pending.subarray(0, 68));
            connection.pending = connection.pending.subarray(68);
            connection.hello = true;
        }
        let frames = 0;
        while (connection.pending.length >= 4) {
            assert(++frames <= 64);
            const length = connection.pending.readUInt32BE(0);
            assert(length <= 1024);
            if (connection.pending.length < length + 4) {
                return;
            }
            this.message(socket, connection, connection.pending.subarray(4, length + 4));
            connection.pending = connection.pending.subarray(length + 4);
        }
    }

    private handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), this.info_hash);
        connection.metadata = hello.readUInt8(25) % 32 >= 16;
        const identity = Buffer.from(hello.subarray(48, 68));
        connection.identity = identity;
        connection.phase = this.phase;
        if (this.phase === 0) {
            assert.equal(this.sessions.length, 1);
            assert.equal(this.sessions[0]?.hops, 2);
        }
        this.peer_identities[this.phase] ??= identity;
        assert.deepEqual(identity, this.peer_identities[this.phase]);
        if (!connection.metadata) {
            this.data_identity(connection);
        }
        const reserved = Buffer.alloc(8);
        reserved[5] = connection.metadata ? 0x10 : 0;
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, this.info_hash, Buffer.alloc(20, 0x50)])
        );
        if (!connection.metadata) {
            socket.write(Buffer.concat([frame(Buffer.from([5, 0x80])), frame(Buffer.from([1]))]));
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            connection.metadata = false;
            this.data_identity(connection);
            socket.write(Buffer.concat([frame(Buffer.from([5, 0x80])), frame(Buffer.from([1]))]));
            return;
        }
        if (connection.metadata) {
            this.metadata(socket, payload);
        } else if (payload[0] === 6) {
            assert.equal(payload.length, 13);
            assert.equal(payload.readUInt32BE(1), 0);
            assert.equal(payload.readUInt32BE(5), 0);
            assert.equal(payload.readUInt32BE(9), data.length);
            assert(!connection.requested);
            connection.requested = true;
            assert(++this.requests <= 2);
            this.waiting.add(socket);
            if (this.release_data) {
                this.flush();
            }
        }
    }

    private data_identity(connection: Connection): void {
        assert(connection.identity);
        assert.equal(connection.phase, this.phase);
        assert.deepEqual(connection.identity, this.peer_identities[this.phase]);
        assert.equal(connection.data, false);
        connection.data = true;
        this.data_identities.push(Buffer.from(connection.identity));
    }

    private metadata(socket: Socket, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            socket.write(
                frame(
                    Buffer.from(
                        `\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${this.info.length}ee`
                    )
                )
            );
        } else if (payload[0] === 20 && payload[1] === 7) {
            assert.equal(++this.metadata_requests, 1);
            assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
            socket.write(
                frame(
                    Buffer.concat([
                        Buffer.from(
                            `\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei${this.info.length}ee`
                        ),
                        this.info,
                    ])
                )
            );
        }
    }

    private flush(): void {
        for (const socket of this.waiting) {
            if (!socket.destroyed) {
                socket.write(
                    frame(Buffer.concat([Buffer.from([7, 0, 0, 0, 0, 0, 0, 0, 0]), data]))
                );
                this.responses++;
            }
        }
        this.waiting.clear();
    }
}

async function observe(
    engine: Engine,
    handle: number,
    network: Network,
    predicate: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        if (network.failure !== null) {
            throw network.failure;
        }
        const snapshot = unwrap(await engine.snapshot(handle));
        if (predicate(snapshot)) {
            return snapshot;
        }
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        await delay(10);
    }
    throw new Error("DhtSdkTestDeadlineExceeded");
}

async function check_output(engine: Engine, handle: number, output: string): Promise<void> {
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.phase, "complete");
    assert.equal(snapshot.total_bytes, BigInt(data.length));
    assert.equal(snapshot.verified_bytes, BigInt(data.length));
    assert.equal(snapshot.written_bytes, BigInt(data.length));
    assert.equal(snapshot.tracker.enabled, false);
    assert.deepEqual(await readFile(output), data);
    assert.deepEqual(
        Buffer.from(
            unwrap(
                await engine.read(handle, {
                    file_index: 0,
                    length_bytes: data.length,
                    offset_bytes: 0n,
                })
            )
        ),
        data
    );
}

function check_sessions(network: Network, options: RunOptions): void {
    if (options.silent_contacts) {
        assert.equal(network.silent_queries, 3);
    }
    assert.equal(network.sessions.length, 1);
    for (const session of network.sessions) {
        assert.equal(session.hops, 2);
    }
    assert.equal(network.metadata_requests, options.empty_peers ? 0 : 1);
    let data_connections = options.pause ? 2 : 1;
    let connections = data_connections + 1;
    if (options.empty_peers) {
        data_connections = 0;
        connections = 0;
    } else if (options.private_source) {
        data_connections = 0;
        connections = 1;
    }
    assert.equal(network.data_identities.length, data_connections);
    assert.equal(network.connections, connections);
    if (options.pause) {
        const [original, resumed] = network.peer_identities;
        assert(original && resumed);
        assert.notDeepEqual(original, resumed);
        assert.deepEqual(network.data_identities[0], original);
        assert.deepEqual(network.data_identities[1], resumed);
    }
    assert.equal(network.failure, null);
}

async function run(engine: Engine, directory: string, options: RunOptions): Promise<void> {
    const network = new Network(options);
    const output = join(directory, options.name);
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start({
                dht_bootstrap: `127.0.0.1:${network.bootstrap.address().port}`,
                magnet: network.uri,
                output_path: output,
                source_timeout_ms: options.silent_contacts ? 100 : undefined,
                timeout_ms: options.silent_contacts ? 2000 : 5000,
            })
        );
        if (options.pause) {
            await observe(engine, handle, network, () => network.requests === 1);
            assert.equal(unwrap(await engine.pause(handle)).state, "paused");
            await observe(engine, handle, network, () => network.sockets.size === 0);
            network.release_data = true;
            network.phase = 1;
            unwrap(await engine.resume(handle));
        }
        if (options.empty_peers) {
            const waiting = await observe(
                engine,
                handle,
                network,
                (value) =>
                    value.dht.phase === "waiting" &&
                    value.dht.lookups >= 1 &&
                    network.sessions[0]?.hops === 2
            );
            assert.equal(waiting.state, "running");
            assert.equal(waiting.error, null);
            assert.equal(waiting.written_bytes, 0n);
            assert.equal(network.requests, 0);
            assert.equal(network.connections, 0);
            await assert.rejects(readFile(output), { code: "ENOENT" });
            assert.equal(network.metadata_requests, 0);
            assert.equal(network.sessions[0]?.hops, 2);
            assert.equal(network.failure, null);
            return;
        }
        const snapshot = await observe(engine, handle, network, (value) =>
            options.private_source ? value.state === "failed" : value.state === "complete"
        );
        if (options.private_source) {
            const expected = "PrivateTorrentDhtForbidden";
            assert.equal(snapshot.error?.message, expected);
            assert.equal(snapshot.error?.code, expected);
            assert.equal(snapshot.written_bytes, 0n);
            assert.equal(network.requests, 0);
            assert.equal(network.connections, 1);
            await assert.rejects(readFile(output), { code: "ENOENT" });
        } else {
            await check_output(engine, handle, output);
            assert.equal(network.responses, 1);
        }
        check_sessions(network, options);
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await engine.remove(handle));
            }
        } finally {
            await network.close();
        }
    }
}

export async function check_dht(engine: Engine, directory: string): Promise<void> {
    await run(engine, directory, { name: "dht-download" });
    await run(engine, directory, { name: "dht-source-budget", silent_contacts: true });
    await run(engine, directory, { name: "dht-resume", pause: true });
    await Promise.all([
        run(engine, directory, { name: "dht-parallel-a" }),
        run(engine, directory, { name: "dht-parallel-b" }),
    ]);
    await run(engine, directory, { empty_peers: true, name: "dht-no-peers" });
    await run(engine, directory, { name: "dht-private", private_source: true });
}
