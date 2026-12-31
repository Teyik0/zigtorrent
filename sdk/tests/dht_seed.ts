import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type Socket as DatagramSocket, type RemoteInfo } from "node:dgram";
import { writeFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { create_tracker, type Tracker, torrent_with_tracker } from "./seed_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";

const metadata_pattern = /11:ut_metadatai(?<id>\d+)e/u;
const port_pattern = /^(?<port>\d+)e/u;
const data = Buffer.from("bounded-dht-seed-data");
const bootstrap_id = Buffer.alloc(20, 0x31);
const leaf_id = Buffer.alloc(20, 0x32);
const info_prefix = Buffer.from(
    `d6:lengthi${data.length}e4:name7:dhtseed12:piece lengthi32768e6:pieces20:`
);
const hash = createHash("sha1").update(data).digest();
const info = Buffer.concat([info_prefix, hash, Buffer.from("e")]);
const info_hash = createHash("sha1").update(info).digest();
const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);

type Session = {
    identity: Buffer;
    source_port: number;
    transactions: Buffer[];
    gets: number;
    announces: number;
    peer_port?: number;
};

function compact(port: number): Buffer {
    const value = Buffer.from([127, 0, 0, 1, 0, 0]);
    value.writeUInt16BE(port, 4);
    return value;
}

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

class Network {
    readonly nodes = [createSocket("udp4"), createSocket("udp4")];
    readonly sessions: Session[] = [];
    readonly bound = new Set<DatagramSocket>();
    readonly timers = new Set<ReturnType<typeof setTimeout>>();
    readonly mode: "success" | "rejected" | "poison";
    readonly tracker_enabled: boolean;
    readonly rounds_max: 1 | 2;
    tracker?: Tracker;
    failure: unknown = null;
    packets = 0;

    constructor(
        options: {
            mode?: "success" | "rejected" | "poison";
            tracker_enabled?: boolean;
            rounds_max?: 1 | 2;
        } = {}
    ) {
        this.rounds_max = options.rounds_max ?? 1;
        this.mode = options.mode ?? "success";
        this.tracker_enabled = options.tracker_enabled ?? false;
    }

    async listen(): Promise<void> {
        if (this.tracker_enabled) {
            this.tracker = await create_tracker(info_hash, 60);
        }
        for (const socket of this.nodes) {
            socket.on("message", (bytes, remote) => {
                try {
                    assert(++this.packets <= 64);
                    this.query(socket, bytes, remote);
                } catch (error) {
                    this.failure ??= error;
                }
            });
            await new Promise<void>((resolve, reject) => {
                socket.once("error", reject);
                socket.bind(0, "127.0.0.1", resolve);
            });
            this.bound.add(socket);
        }
    }

    get bootstrap(): string {
        const [socket] = this.nodes;
        assert(socket);
        return `127.0.0.1:${socket.address().port}`;
    }

    get torrent(): Buffer {
        return this.tracker
            ? torrent_with_tracker(info, `udp://127.0.0.1:${this.tracker.socket.address().port}`)
            : torrent;
    }

    async close(): Promise<void> {
        for (const timer of this.timers) {
            clearTimeout(timer);
        }
        for (const socket of this.bound) {
            await new Promise<void>((resolve) => socket.close(resolve));
        }
        if (this.tracker) {
            await new Promise<void>((resolve) => this.tracker?.socket.close(resolve));
        }
    }

    private session(identity: Buffer, remote: RemoteInfo): Session {
        const previous = this.sessions.find((value) => value.identity.equals(identity));
        if (previous) {
            assert.equal(previous.source_port, remote.port);
            return previous;
        }
        assert(this.sessions.length < 2);
        const session: Session = {
            announces: 0,
            gets: 0,
            identity: Buffer.from(identity),
            source_port: remote.port,
            transactions: [],
        };
        this.sessions.push(session);
        return session;
    }

    private token(socket: DatagramSocket): Buffer {
        return Buffer.from([0x54, 0, socket === this.nodes[0] ? 1 : 2, 0xff]);
    }

    private query(socket: DatagramSocket, bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length <= 1024);
        const prefix = Buffer.from("d1:ad2:id20:");
        assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
        const identity = bytes.subarray(prefix.length, prefix.length + 20);
        const session = this.session(identity, remote);
        const head = Buffer.concat([prefix, identity, Buffer.from("9:info_hash20:"), info_hash]);
        assert.deepEqual(bytes.subarray(0, head.length), head);
        const remaining = bytes.subarray(head.length);
        if (remaining.subarray(0, 6).toString() === "4:want") {
            this.get_peers(socket, remaining, remote, session);
        } else {
            this.announce(socket, remaining, remote, session);
        }
    }

    private static transaction(bytes: Buffer, prefix: Buffer, session: Session): Buffer {
        assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
        const transaction = bytes.subarray(prefix.length, prefix.length + 4);
        assert.equal(transaction.length, 4);
        assert.equal(bytes.subarray(prefix.length + 4).toString(), "1:y1:qe");
        assert(session.transactions.length < 8);
        assert(!session.transactions.some((previous) => previous.equals(transaction)));
        session.transactions.push(Buffer.from(transaction));
        return transaction;
    }

    private get_peers(
        socket: DatagramSocket,
        bytes: Buffer,
        remote: RemoteInfo,
        session: Session
    ): void {
        const transaction = Network.transaction(
            bytes,
            Buffer.from("4:wantl2:n4ee1:q9:get_peers2:roi1e1:t4:"),
            session
        );
        assert(++session.gets <= 2 * this.rounds_max);
        const [, leaf] = this.nodes;
        assert(leaf);
        const contacts =
            socket === this.nodes[0]
                ? Buffer.concat([leaf_id, compact(leaf.address().port)])
                : Buffer.alloc(0);
        const body = Buffer.concat([
            Buffer.from(`5:nodes${contacts.length}:`),
            contacts,
            Buffer.from(`5:token${this.token(socket).length}:`),
            this.token(socket),
        ]);
        this.reply(socket, remote, transaction, body);
    }

    private announce(
        socket: DatagramSocket,
        bytes: Buffer,
        remote: RemoteInfo,
        session: Session
    ): void {
        assert.equal(bytes.subarray(0, 7).toString(), "4:porti");
        const match = bytes.subarray(7).toString().match(port_pattern);
        assert(match?.groups?.port);
        const port = Number(match.groups.port);
        assert(port > 0 && port <= 65_535);
        if (session.peer_port !== undefined) {
            assert.equal(port, session.peer_port);
        }
        session.peer_port = port;
        const prefix = Buffer.concat([
            Buffer.from(`4:porti${port}e5:token${this.token(socket).length}:`),
            this.token(socket),
            Buffer.from("e1:q13:announce_peer2:roi1e1:t4:"),
        ]);
        const transaction = Network.transaction(bytes, prefix, session);
        assert(++session.announces <= 2 * this.rounds_max);
        if (socket === this.nodes[0] && this.mode !== "success") {
            this.bad_ack(socket, remote, transaction);
            return;
        }
        const timer = setTimeout(
            () => {
                this.timers.delete(timer);
                this.reply(socket, remote, transaction, Buffer.alloc(0));
            },
            this.mode === "success" ? 0 : 20
        );
        this.timers.add(timer);
    }

    private bad_ack(socket: DatagramSocket, remote: RemoteInfo, transaction: Buffer): void {
        if (this.mode === "rejected") {
            socket.send(
                Buffer.concat([
                    Buffer.from("d1:eli203e8:rejectede1:t4:"),
                    transaction,
                    Buffer.from("1:y1:ee"),
                ]),
                remote.port,
                remote.address
            );
            return;
        }
        const wrong = Buffer.from(transaction);
        wrong[0] = ((wrong[0] ?? 0) + 1) % 256;
        this.reply(socket, remote, wrong, Buffer.alloc(0));
        this.reply(socket, remote, transaction, Buffer.alloc(0), Buffer.alloc(20, 0x66));
    }

    private reply(
        socket: DatagramSocket,
        remote: RemoteInfo,
        transaction: Buffer,
        body: Buffer,
        identity?: Buffer
    ): void {
        const response = Buffer.concat([
            Buffer.from("d1:rd2:id20:"),
            identity ?? (socket === this.nodes[0] ? bootstrap_id : leaf_id),
            body,
            Buffer.from("e1:t4:"),
            transaction,
            Buffer.from("1:y1:re"),
        ]);
        socket.send(response, remote.port, remote.address);
    }
}

class Client {
    readonly socket: Socket;
    readonly iterator: AsyncIterator<string | Buffer>;
    pending = Buffer.alloc(0);
    chunks = 0;
    frames = 0;

    private constructor(socket: Socket) {
        this.socket = socket;
        socket.on("error", () => undefined);
        this.iterator = socket[Symbol.asyncIterator]();
    }

    static async connect(address: string): Promise<Client> {
        const separator = address.lastIndexOf(":");
        const socket = createConnection({
            host: address.slice(0, separator),
            port: Number(address.slice(separator + 1)),
        });
        const timer = setTimeout(() => socket.destroy(new Error("DhtSeedConnectDeadline")), 2000);
        try {
            await new Promise<void>((resolve, reject) => {
                socket.once("connect", resolve);
                socket.once("error", reject);
            });
            return new Client(socket);
        } catch (error) {
            socket.destroy();
            throw error;
        } finally {
            clearTimeout(timer);
        }
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 32_774);
        while (this.pending.length < length) {
            const timer = setTimeout(
                () => this.socket.destroy(new Error("DhtSeedReadDeadline")),
                2000
            );
            let result: IteratorResult<string | Buffer>;
            try {
                result = await this.iterator.next();
            } finally {
                clearTimeout(timer);
            }
            assert(!result.done);
            assert(++this.chunks <= 64);
            const bytes =
                typeof result.value === "string" ? Buffer.from(result.value) : result.value;
            assert(this.pending.length + bytes.length <= 65_536);
            this.pending = Buffer.concat([this.pending, bytes]);
        }
        const bytes = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return bytes;
    }

    async message(): Promise<Buffer> {
        assert(++this.frames <= 32);
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length <= 32_768);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }

    async transfer(): Promise<void> {
        const reserved = Buffer.alloc(8);
        reserved[5] = 16;
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                reserved,
                info_hash,
                Buffer.alloc(20, 0x44),
            ])
        );
        const hello = await this.read(68);
        assert.deepEqual(hello.subarray(28, 48), info_hash);
        const extension = await this.message();
        assert.equal(extension[0], 20);
        const match = extension.subarray(2).toString().match(metadata_pattern);
        assert(match?.groups?.id);
        assert.deepEqual(await this.message(), Buffer.from([5, 0x80]));
        this.socket.write(frame(Buffer.from("\x14\x00d1:md11:ut_metadatai7eee")));
        this.socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, Number(match.groups.id)]),
                    Buffer.from("d8:msg_typei0e5:piecei0ee"),
                ])
            )
        );
        const expected = Buffer.concat([
            Buffer.from(`\x14\x07d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`),
            info,
        ]);
        assert.deepEqual(await this.message(), expected);
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(data.length, 9);
        this.socket.write(frame(request));
        const piece = Buffer.alloc(9);
        piece[0] = 7;
        assert.deepEqual(await this.message(), Buffer.concat([piece, data]));
    }

    async closed(): Promise<void> {
        if (this.socket.closed) {
            return;
        }
        this.socket.resume();
        const timer = setTimeout(
            () => this.socket.destroy(new Error("DhtSeedCloseDeadline")),
            2000
        );
        try {
            await new Promise<void>((resolve) => this.socket.once("close", resolve));
        } finally {
            clearTimeout(timer);
        }
    }
}

async function observe(
    engine: Engine,
    handle: number,
    network: Network,
    accepts: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        if (network.tracker?.failure !== undefined) {
            throw network.tracker.failure;
        }
        if (network.failure !== null) {
            throw network.failure;
        }
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        if (accepts(snapshot)) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("DhtSeedSnapshotDeadline");
}

async function source_closed(port: number): Promise<void> {
    const probe = createSocket("udp4");
    await new Promise<void>((resolve, reject) => {
        probe.once("error", reject);
        probe.bind(port, "127.0.0.1", resolve);
    });
    await new Promise<void>((resolve) => probe.close(resolve));
}

async function serving(
    engine: Engine,
    handle: number,
    network: Network
): Promise<TransferSnapshot> {
    const expected = network.mode === "success" ? 2 : 1;
    const snapshot = await observe(
        engine,
        handle,
        network,
        (value) =>
            value.listening &&
            value.dht.phase === "waiting" &&
            value.dht.announces === expected &&
            (!network.tracker_enabled || value.tracker.phase === "waiting")
    );
    assert.equal(snapshot.dht.enabled, true);
    assert.equal(snapshot.dht.error, null);
    assert.equal(snapshot.dht.lookups, 1);
    assert.equal(snapshot.dht.failures, network.mode === "success" ? 0 : 1);
    const session = network.sessions.at(-1);
    assert(session);
    assert.equal(session.gets, 2);
    assert.equal(session.announces, 2);
    assert(snapshot.bound_address);
    assert.equal(session.peer_port, Number(snapshot.bound_address.split(":").at(-1)));
    check_tracker(network, snapshot, false);
    return snapshot;
}

function check_tracker(network: Network, snapshot: TransferSnapshot, stopped: boolean): void {
    const { tracker } = network;
    if (!tracker) {
        assert.equal(snapshot.tracker.enabled, false);
        return;
    }
    assert.equal(tracker.failure, undefined);
    assert.equal(snapshot.tracker.enabled, true);
    assert.equal(snapshot.tracker.phase, stopped ? "stopped" : "waiting");
    assert.equal(snapshot.tracker.announces, 1);
    assert.equal(snapshot.tracker.failures, 0);
    assert.equal(snapshot.tracker.error, null);
    assert.deepEqual(tracker.events, stopped ? [2, 3] : [2]);
    assert.equal(tracker.peer_port, network.sessions.at(-1)?.peer_port);
    if (!stopped) {
        assert.equal(tracker.peer_port, Number(snapshot.bound_address?.split(":").at(-1)));
    }
    assert.equal(tracker.uploaded_bytes, stopped ? BigInt(data.length) : 0n);
}

async function pause(
    engine: Engine,
    handle: number,
    network: Network,
    clients: Client[]
): Promise<void> {
    await observe(engine, handle, network, (value) => value.active_connections === 2);
    const paused = unwrap(await engine.pause(handle));
    assert.equal(paused.dht.phase, "stopped");
    assert.equal(paused.active_connections, 0);
    assert.equal(paused.uploaded_bytes, BigInt(data.length));
    assert.equal(paused.dht.announces, network.mode === "success" ? 2 : 1);
    assert.equal(paused.dht.lookups, 1);
    const { tracker } = network;
    if (tracker) {
        await tracker_stopped(() => tracker.events);
    }
    check_tracker(network, paused, true);
    for (const client of clients) {
        await client.closed();
    }
    const session = network.sessions.at(-1);
    assert(session);
    await source_closed(session.source_port);
    const { packets } = network;
    await delay(30);
    assert.equal(network.packets, packets);
}

async function run(
    engine: Engine,
    directory: string,
    mode: "success" | "rejected" | "poison",
    restart: boolean,
    suffix: string,
    coexist?: () => Promise<void>
): Promise<void> {
    const network = new Network({ mode, tracker_enabled: coexist !== undefined });
    const clients: Client[] = [];
    const source_path = join(directory, `dht-seed-${suffix}`);
    await writeFile(source_path, data);
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: network.tracker_enabled,
                dht_bootstrap: network.bootstrap,
                dht_timeout_ms: 500,
                peer_timeout_ms: 4000,
                source_path,
                torrent: network.torrent,
            })
        );
        const snapshot = await serving(engine, handle, network);
        assert(snapshot.bound_address);
        clients.push(await Client.connect(snapshot.bound_address));
        clients.push(await Client.connect(snapshot.bound_address));
        await clients[1]?.transfer();
        await coexist?.();
        await pause(engine, handle, network, clients);
        assert.equal(snapshot.dht.phase, "waiting");
        if (restart) {
            unwrap(await engine.resume(handle));
            await serving(engine, handle, network);
            assert.equal(network.sessions.length, 2);
            assert.notDeepEqual(network.sessions[0]?.identity, network.sessions[1]?.identity);
        }
        assert.equal(network.failure, null);
    } finally {
        for (const client of clients) {
            client.socket.destroy();
        }
        try {
            if (handle !== undefined) {
                unwrap(await engine.remove(handle));
            }
        } finally {
            await network.close();
        }
    }
}

async function private_source(engine: Engine, directory: string): Promise<void> {
    const network = new Network();
    const source_path = join(directory, "dht-private-seed");
    await writeFile(source_path, data);
    try {
        await network.listen();
        const private_info = Buffer.concat([info_prefix, hash, Buffer.from("7:privatei1ee")]);
        const result = await engine.start_seed({
            dht_bootstrap: network.bootstrap,
            source_path,
            torrent: Buffer.concat([Buffer.from("d4:info"), private_info, Buffer.from("e")]),
        });
        if (result.error === null) {
            unwrap(await engine.remove(result.data));
        }
        assert.equal(result.error?.code, "PrivateTorrentDhtForbidden");
        await delay(30);
        assert.equal(network.packets, 0);
        assert.equal(network.sessions.length, 0);
    } finally {
        await network.close();
    }
}

export async function check_dht_seed(engine: Engine, directory: string): Promise<void> {
    await run(engine, directory, "success", true, "normal");
    await run(engine, directory, "rejected", false, "rejected");
    await run(engine, directory, "poison", false, "poison");
    await coexistence(engine, directory);
    await private_source(engine, directory);
}

async function coexistence(engine: Engine, directory: string): Promise<void> {
    let ready = 0;
    const rendezvous = async (): Promise<void> => {
        assert(++ready <= 2);
        const deadline = Date.now() + 2000;
        while (ready < 2) {
            assert(Date.now() < deadline, "DhtTrackerParallelDeadline");
            await delay(5);
        }
    };
    const parallel = await Promise.allSettled([
        run(engine, directory, "success", false, "parallel-a", rendezvous),
        run(engine, directory, "success", false, "parallel-b", rendezvous),
    ]);
    for (const result of parallel) {
        if (result.status === "rejected") {
            throw result.reason;
        }
    }
}

export async function check_utp_dht_seed(engine: Engine, directory: string): Promise<void> {
    const network = new Network();
    const source_path = join(directory, "dht-utp-seed");
    await writeFile(source_path, data);
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                dht_bootstrap: network.bootstrap,
                dht_timeout_ms: 500,
                source_path,
                torrent,
                transport: "utp",
            })
        );
        await serving(engine, handle, network);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.active_connections, 0);
        assert.equal(paused.listening, false);
        assert.equal(paused.dht.phase, "stopped");
        const [first] = network.sessions;
        assert(first);
        await source_closed(first.source_port);
        assert(first.peer_port);
        await source_closed(first.peer_port);
        unwrap(await engine.resume(handle));
        await serving(engine, handle, network);
        assert.equal(network.sessions.length, 2);
        assert.notDeepEqual(network.sessions[0]?.identity, network.sessions[1]?.identity);
        assert.equal(network.failure, null);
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

export async function check_manual_dht_seed(
    engine: Engine,
    directory: string,
    tracker_enabled: boolean
): Promise<void> {
    const network = new Network({ rounds_max: 2, tracker_enabled });
    const source_path = join(directory, `dht-manual-${tracker_enabled}`);
    await writeFile(source_path, data);
    let handle: number | undefined;
    try {
        await network.listen();
        const active_handle = unwrap(
            await engine.start_seed({
                announce_trackers: tracker_enabled,
                dht_bootstrap: network.bootstrap,
                dht_timeout_ms: 500,
                source_path,
                torrent: network.torrent,
            })
        );
        handle = active_handle;
        const initial = await serving(engine, handle, network);
        for (const result of await Promise.all([
            engine.reannounce(handle),
            engine.reannounce(handle),
            engine.reannounce(handle),
        ])) {
            unwrap(result);
        }
        const refreshed = await observe(
            engine,
            handle,
            network,
            (value) =>
                value.dht.phase === "waiting" &&
                value.dht.announces === 4 &&
                (!tracker_enabled || value.tracker.announces === 2)
        );
        assert.equal(refreshed.dht.lookups, 2);
        assert.equal(refreshed.dht.failures, 0);
        assert.equal(refreshed.dht.error, null);
        assert.equal(refreshed.bound_address, initial.bound_address);
        assert.equal(network.sessions.length, 1);
        const [session] = network.sessions;
        assert(session);
        assert.equal(session.gets, 4);
        assert.equal(session.announces, 4);
        assert.equal(session.transactions.length, 8);
        if (network.tracker) {
            assert.equal(network.tracker.failure, undefined);
            assert.deepEqual(network.tracker.events, [2, 0]);
        }
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.dht.phase, "stopped");
        assert.equal((await engine.reannounce(handle)).error?.code, "TransferNotRunning");
        await source_closed(session.source_port);
        const { packets } = network;
        await delay(30);
        assert.equal(network.packets, packets);
        if (network.tracker) {
            await tracker_stopped(() => network.tracker?.events);
            assert.deepEqual(network.tracker.events, [2, 0, 3]);
        }
        unwrap(await engine.remove(handle));
        assert.equal((await engine.reannounce(handle)).error?.code, "InvalidTransferHandle");
        handle = undefined;
        console.log(`DHT manual reannounce tracker=${tracker_enabled}: passed`);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await network.close();
    }
}
