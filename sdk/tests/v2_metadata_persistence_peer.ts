import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { createServer, type Socket } from "node:net";
import { bind, bytes_field, field } from "./dht_listener_fixture.ts";
import { proof } from "./large_v2_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { type Fixture, frame, piece_bytes, type Request } from "./v2_file_policy_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";

export class DataPeer {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly value: Fixture;
    readonly requests: Request[] = [];
    connections = 0;
    extensions = 0;
    proofs = 0;
    failure: unknown;
    address = "";

    constructor(value: Fixture) {
        this.value = value;
    }

    async listen(): Promise<void> {
        this.server.on("error", (error) => {
            this.failure ??= error;
        });
        await bounded(
            new Promise<void>((ready, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", ready);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }

    private connect(socket: Socket): void {
        const id = ++this.connections;
        assert(id <= 16 && this.sockets.size < 8);
        this.sockets.add(socket);
        const pending = Buffer.alloc(65_536);
        let used = 0;
        let hello = false;
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET" && error.code !== "EPIPE") {
                this.failure ??= error;
            }
        });
        socket.on("data", (chunk) => {
            try {
                const bytes = Buffer.from(chunk);
                assert(used + bytes.length <= pending.length);
                bytes.copy(pending, used);
                used += bytes.length;
                if (!hello && used >= 68) {
                    this.handshake(socket, pending.subarray(0, 68));
                    pending.copyWithin(0, 68, used);
                    used -= 68;
                    hello = true;
                }
                for (let count = 0; hello && used >= 4; count += 1) {
                    assert(count < 64);
                    const length = pending.readUInt32BE();
                    assert(length <= 18_033);
                    if (used < length + 4) {
                        break;
                    }
                    this.message(socket, pending.subarray(4, 4 + length), id);
                    pending.copyWithin(0, 4 + length, used);
                    used -= 4 + length;
                }
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private handshake(socket: Socket, bytes: Buffer): void {
        assert.deepEqual(bytes.subarray(0, 20), Buffer.from("\x13BitTorrent protocol"));
        const hash = bytes.subarray(28, 48);
        assert(
            hash.equals(this.value.hash.subarray(0, 20)) ||
                (this.value.hybrid && hash.equals(this.value.hash_v1))
        );
        socket.write(
            Buffer.concat([
                bytes.subarray(0, 20),
                Buffer.alloc(8),
                hash,
                Buffer.alloc(20, 0x77),
                frame(Buffer.from([5, 0xfc])),
                frame(Buffer.from([1])),
            ])
        );
    }

    private message(socket: Socket, bytes: Buffer, connection: number): void {
        if (bytes[0] === 20) {
            this.extensions += 1;
            throw new Error("UnexpectedBep9");
        }
        if (bytes[0] === 21) {
            const tree = this.value.trees.find((value) => value.root.equals(bytes.subarray(1, 33)));
            assert(tree && ++this.proofs <= 32);
            const response = proof(tree, bytes);
            assert(response);
            socket.write(frame(response));
            return;
        }
        if (bytes[0] !== 6) {
            return;
        }
        assert.equal(bytes.length, 13);
        const piece = bytes.readUInt32BE(1);
        const begin = bytes.readUInt32BE(5);
        const length = bytes.readUInt32BE(9);
        assert(piece < 6 && begin % 16_384 === 0 && length > 0 && length <= 16_384);
        assert(begin + length <= (piece % 3 === 2 ? 1 : piece_bytes));
        assert(this.requests.length < 256);
        this.requests.push({ begin, connection, length, piece });
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(piece, 1);
        header.writeUInt32BE(begin, 5);
        const file = this.value.data[piece < 3 ? 0 : 1];
        const offset = (piece % 3) * piece_bytes + begin;
        socket.write(frame(Buffer.concat([header, file.subarray(offset, offset + length)])));
        assert(socket.writableLength <= 1024 * 1024);
    }

    healthy(): void {
        assert.equal(this.failure, undefined);
        assert.equal(this.extensions, 0);
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await new Promise<void>((ready) => this.server.close(() => ready()));
        }
        this.healthy();
    }
}

export class Discovery {
    readonly socket = createSocket("udp4");
    readonly hash: Buffer;
    readonly mirror: Buffer | undefined;
    readonly peer_port: number;
    readonly mode: "tracker" | "dht";
    failure: unknown;
    packets = 0;
    queries = 0;
    address = "";
    bound = Boolean(false);

    constructor(mode: "tracker" | "dht", hash: Buffer, peer_address: string, mirror?: Buffer) {
        this.mode = mode;
        this.hash = hash;
        this.mirror = mirror;
        this.peer_port = Number(peer_address.split(":").at(-1));
    }

    async listen(): Promise<void> {
        report_socket_errors(this.socket, (error) => {
            this.failure ??= error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                assert(++this.packets <= 96 && bytes.length <= 2048);
                assert.equal(remote.address, "127.0.0.1");
                if (this.mode === "tracker") {
                    this.tracker(bytes, remote);
                } else {
                    this.dht(bytes, remote);
                }
            } catch (error) {
                this.failure ??= error;
            }
        });
        await bounded(bind(this.socket));
        this.bound = true;
        this.address = `127.0.0.1:${this.socket.address().port}`;
    }

    private announced(hash: Buffer): boolean {
        return hash.equals(this.hash) || (this.mirror !== undefined && hash.equals(this.mirror));
    }

    get url(): string {
        return `udp://${this.address}/persist`;
    }

    private compact(): Buffer {
        const peer = Buffer.from([127, 0, 0, 1, 0, 0]);
        peer.writeUInt16BE(this.peer_port, 4);
        return peer;
    }

    private tracker(bytes: Buffer, remote: RemoteInfo): void {
        assert(bytes.length >= 16);
        const transaction = bytes.readUInt32BE(12);
        if (bytes.readUInt32BE(8) === 0) {
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(1234n, 8);
            this.socket.send(response, remote.port, remote.address);
            return;
        }
        assert(bytes.length >= 98);
        assert.equal(bytes.readUInt32BE(8), 1);
        assert(this.announced(bytes.subarray(16, 36)));
        this.queries += 1;
        const response = Buffer.alloc(26);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(60, 8);
        this.compact().copy(response, 20);
        this.socket.send(response, remote.port, remote.address);
    }

    private dht(bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(bytes_field(bytes, "y").toString(), "q");
        const args = field(bytes, "a");
        assert(args);
        assert(this.announced(bytes_field(args, "info_hash")));
        const transaction = bytes_field(bytes, "t");
        assert(transaction.length > 0 && transaction.length <= 8);
        const method = bytes_field(bytes, "q").toString();
        let body = Buffer.alloc(0);
        if (method === "get_peers") {
            this.queries += 1;
            body = Buffer.concat([
                Buffer.from("5:nodes0:5:token1:t6:valuesl6:"),
                this.compact(),
                Buffer.from("e"),
            ]);
        } else {
            assert.equal(method, "announce_peer");
            assert.equal(bytes_field(args, "token").toString(), "t");
        }
        this.socket.send(
            Buffer.concat([
                Buffer.from("d1:rd2:id20:"),
                Buffer.alloc(20, 0x55),
                body,
                Buffer.from(`e1:t${transaction.length}:`),
                transaction,
                Buffer.from("1:y1:re"),
            ]),
            remote.port,
            remote.address
        );
    }

    healthy(): void {
        assert.equal(this.failure, undefined);
    }

    async close(): Promise<void> {
        if (this.bound) {
            this.bound = false;
            await bounded(new Promise<void>((ready) => this.socket.close(ready)));
        }
        this.healthy();
    }
}
