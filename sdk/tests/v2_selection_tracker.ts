import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { report_socket_errors } from "./udp_errors.ts";
import { bounded } from "./v2_peer_fixture.ts";

export type Entry = { event: number; left: bigint; downloaded: bigint };
export type Session = { identity: Buffer; key: number; port: number; events: Entry[] };

export class Tracker {
    readonly socket = createSocket("udp4");
    readonly hash: Buffer;
    readonly mirror: Buffer | null;
    readonly peer_port: number;
    readonly sessions: Session[] = [];
    readonly mirror_sessions: Session[] = [];
    failure: unknown = null;
    callbacks = 0;
    url = "";

    constructor(hash: Buffer, peer_port: number, mirror: Buffer | null = null) {
        this.hash = hash;
        this.mirror = mirror;
        this.peer_port = peer_port;
    }

    async listen(): Promise<void> {
        this.socket.on("message", (bytes, remote) => {
            try {
                this.receive(bytes, remote);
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
        this.url = `udp://127.0.0.1:${this.socket.address().port}/selected`;
    }

    async close(): Promise<void> {
        await bounded(new Promise<void>((resolve) => this.socket.close(resolve)));
    }

    private tracked(hash: Buffer): Session[] {
        if (this.mirror?.equals(hash)) {
            return this.mirror_sessions;
        }
        assert.deepEqual(hash, this.hash);
        return this.sessions;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        assert(++this.callbacks <= 64);
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length >= 16 && bytes.length <= 2048);
        const transaction = bytes.readUInt32BE(12);
        if (bytes.readUInt32BE(8) === 0) {
            assert.equal(bytes.readBigUInt64BE(), 0x41727101980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(1234n, 8);
            this.socket.send(response, remote.port, remote.address);
            return;
        }
        assert(bytes.length >= 98);
        assert.equal(bytes.readBigUInt64BE(), 1234n);
        assert.equal(bytes.readUInt32BE(8), 1);
        const sessions = this.tracked(bytes.subarray(16, 36));
        assert.equal(bytes.readBigUInt64BE(72), 0n);
        const event = bytes.readUInt32BE(80);
        let session = sessions.at(-1);
        if (!session || session.events.at(-1)?.event === 3) {
            assert.equal(event, 2);
            assert(sessions.length < 2);
            session = {
                events: [],
                identity: Buffer.from(bytes.subarray(36, 56)),
                key: bytes.readUInt32BE(88),
                port: bytes.readUInt16BE(96),
            };
            sessions.push(session);
        }
        assert.deepEqual(bytes.subarray(36, 56), session.identity);
        assert.equal(bytes.readUInt32BE(88), session.key);
        assert.equal(bytes.readUInt16BE(96), session.port);
        assert(session.port > 0 && session.events.length < 8);
        session.events.push({
            downloaded: bytes.readBigUInt64BE(56),
            event,
            left: bytes.readBigUInt64BE(64),
        });
        const response = Buffer.alloc(26);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(1, 8);
        response.set([127, 0, 0, 1], 20);
        response.writeUInt16BE(this.peer_port, 24);
        this.socket.send(response, remote.port, remote.address);
    }
}
