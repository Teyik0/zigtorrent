import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { until } from "./auto_seed_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { bounded } from "./v2_peer_fixture.ts";

type Entry = { event: number; port: number; left: bigint; primary: boolean };
const connection_id = 10021n;
const suffix = Buffer.concat([Buffer.from([2, 8]), Buffer.from("/partial"), Buffer.from([0])]);

export class PartialTracker {
    readonly socket = createSocket("udp4");
    readonly events: Entry[] = [];
    readonly hash: Buffer;
    readonly mirror: Buffer | undefined;
    failure: unknown = null;
    url = "";
    packets = 0;

    constructor(hash: Buffer, mirror?: Buffer) {
        this.hash = hash;
        this.mirror = mirror;
    }

    async listen(): Promise<void> {
        report_socket_errors(this.socket, (error) => {
            this.failure ??= error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                this.receive(bytes, remote);
            } catch (error) {
                this.failure ??= error;
            }
        });
        await bounded(
            new Promise<void>((ready, reject) => {
                this.socket.once("error", reject);
                this.socket.bind(0, "127.0.0.1", ready);
            })
        );
        this.url = `udp://127.0.0.1:${this.socket.address().port}/partial`;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        assert(++this.packets <= 96);
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length >= 16 && bytes.length <= 110);
        const transaction = bytes.readUInt32BE(12);
        const action = bytes.readUInt32BE(8);
        if (action === 0) {
            assert.equal(bytes.length, 16);
            assert.equal(bytes.readBigUInt64BE(), 0x41727101980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(connection_id, 8);
            this.socket.send(response, remote.port, remote.address);
            return;
        }
        assert.equal(action, 1);
        assert.equal(bytes.length, 98 + suffix.length);
        assert.deepEqual(bytes.subarray(98), suffix);
        assert.equal(bytes.readBigUInt64BE(), connection_id);
        const announced = bytes.subarray(16, 36);
        assert(announced.equals(this.hash) || (this.mirror?.equals(announced) ?? false));
        const event = bytes.readUInt32BE(80);
        assert(event <= 3);
        assert.notEqual(event, 1, "PartialTorrentCompletedAnnounce");
        const left = bytes.readBigUInt64BE(64);
        assert(left > 0n, "PartialTorrentLeftZero");
        this.events.push({
            event,
            left,
            port: bytes.readUInt16BE(96),
            primary: announced.equals(this.hash),
        });
        const response = Buffer.alloc(20);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(1, 8);
        this.socket.send(response, remote.port, remote.address);
    }

    async announced(address: string, expected_left: bigint): Promise<void> {
        const port = Number(address.split(":").at(-1));
        const started = (value: Entry) =>
            value.port === port && value.event === 2 && value.left === expected_left;
        try {
            await until(
                () => {
                    this.healthy();
                    return this.events.some(started);
                },
                (found) => found
            );
        } catch (cause) {
            const seen = this.events.map(({ event, left, port: from }) => [event, from, left]);
            throw new Error(`StartedAnnounceMissing:${port}:${expected_left}:${seen.join(" ")}`, {
                cause,
            });
        }
    }

    healthy(): void {
        assert.equal(this.failure, null);
    }

    async close(): Promise<void> {
        if (this.url !== "") {
            await bounded(new Promise<void>((closed) => this.socket.close(closed)));
            this.url = "";
        }
        this.healthy();
    }

    torrent(bytes: Buffer): Buffer {
        assert.equal(bytes[0], 0x64);
        return Buffer.concat([
            Buffer.from(`d8:announce${Buffer.byteLength(this.url)}:${this.url}`),
            bytes.subarray(1),
        ]);
    }
}
