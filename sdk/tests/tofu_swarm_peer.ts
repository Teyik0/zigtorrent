import { randomBytes } from "node:crypto";
import type { FileHandle } from "node:fs/promises";
import { createServer, type Server, type Socket } from "node:net";

export type Misbehavior = "garbage" | "drop" | "choke" | "snub";

export type PeerLayout = {
    info_hash: Buffer;
    piece_bytes: number;
    total_bytes: number;
    source: FileHandle;
};

export type PeerCounts = { connections: number; requests: number; blocks: number };

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

function bitfield(layout: PeerLayout): Buffer {
    const count = Math.ceil(layout.total_bytes / layout.piece_bytes);
    const bytes = Buffer.alloc(Math.ceil(count / 8), 0xff);
    const spare = bytes.length * 8 - count;
    bytes[bytes.length - 1] = 256 - 2 ** spare;
    return Buffer.concat([Buffer.from([5]), bytes]);
}

class Connection {
    readonly socket: Socket;
    readonly layout: PeerLayout;
    readonly behavior: Misbehavior;
    readonly counts: PeerCounts;
    pending = Buffer.alloc(0);
    hello: boolean;
    served = 0;
    choked = false;

    constructor(socket: Socket, layout: PeerLayout, behavior: Misbehavior, counts: PeerCounts) {
        this.socket = socket;
        this.layout = layout;
        this.behavior = behavior;
        this.counts = counts;
        this.hello = false;
    }

    start(): void {
        this.socket.on("error", () => this.socket.destroy());
        this.socket.on("data", (bytes: Buffer) => this.receive(bytes));
    }

    private receive(bytes: Buffer): void {
        this.pending = Buffer.concat([this.pending, bytes]);
        if (!this.hello) {
            if (this.pending.length < 68) {
                return;
            }
            if (!this.pending.subarray(28, 48).equals(this.layout.info_hash)) {
                this.socket.destroy();
                return;
            }
            this.handshake();
        }
        while (this.pending.length >= 4) {
            const length = this.pending.readUInt32BE(0);
            if (length > 2 ** 20) {
                this.socket.destroy();
                return;
            }
            if (this.pending.length < 4 + length) {
                return;
            }
            const payload = this.pending.subarray(4, 4 + length);
            this.pending = this.pending.subarray(4 + length);
            if (payload.length === 13 && payload[0] === 6) {
                this.request(
                    payload.readUInt32BE(1),
                    payload.readUInt32BE(5),
                    payload.readUInt32BE(9)
                );
            }
        }
    }

    private handshake(): void {
        const response = Buffer.alloc(68);
        response[0] = 19;
        response.write("BitTorrent protocol", 1, "latin1");
        this.layout.info_hash.copy(response, 28);
        randomBytes(20).copy(response, 48);
        this.socket.write(response);
        this.socket.write(frame(bitfield(this.layout)));
        this.socket.write(frame(Buffer.from([1])));
        this.pending = this.pending.subarray(68);
        this.hello = true;
    }

    private request(index: number, begin: number, length: number): void {
        this.counts.requests += 1;
        if (this.behavior === "snub" || this.choked || length === 0 || length > 16_384) {
            return;
        }
        const offset = index * this.layout.piece_bytes + begin;
        if (offset + length > this.layout.total_bytes) {
            this.socket.destroy();
            return;
        }
        this.served += 1;
        if (this.behavior === "drop" && this.served > 5) {
            this.socket.destroy();
            return;
        }
        if (this.behavior === "choke" && this.served > 3) {
            this.choked = true;
            this.socket.write(frame(Buffer.from([0])));
            return;
        }
        this.block(index, begin, length, offset).catch(() => {
            this.socket.destroy();
        });
    }

    private async block(index: number, begin: number, length: number, offset: number) {
        const data = Buffer.alloc(length);
        if (this.behavior === "garbage") {
            randomBytes(length).copy(data);
        } else {
            await this.layout.source.read(data, 0, length, offset);
        }
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(index, 1);
        header.writeUInt32BE(begin, 5);
        if (!this.socket.destroyed) {
            this.socket.write(frame(Buffer.concat([header, data])));
            this.counts.blocks += 1;
        }
    }
}

export class MisbehavingPeer {
    readonly server: Server;
    readonly counts: PeerCounts = { blocks: 0, connections: 0, requests: 0 };
    readonly sockets = new Set<Socket>();

    constructor(layout: PeerLayout, behavior: Misbehavior) {
        this.server = createServer((socket) => {
            this.counts.connections += 1;
            this.sockets.add(socket);
            socket.on("close", () => this.sockets.delete(socket));
            new Connection(socket, layout, behavior, this.counts).start();
        });
    }

    listen(host: string): Promise<string> {
        return new Promise((done, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, host, () => {
                const address = this.server.address();
                if (address === null || typeof address === "string") {
                    reject(new Error("PeerAddressUnavailable"));
                    return;
                }
                done(host.includes(":") ? `[${host}]:${address.port}` : `${host}:${address.port}`);
            });
        });
    }

    close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        return new Promise((done) => this.server.close(() => done()));
    }
}
