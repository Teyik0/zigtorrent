import assert from "node:assert/strict";
import type { Socket } from "node:net";

const local_pex_pattern = /6:ut_pexi(?<id>\d+)e/u;

export type StalledCounts = { requests: number; sent_bytes: number; piece?: number };

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

export class StalledPeer {
    readonly socket: Socket;
    readonly counts: StalledCounts;
    readonly pieces?: readonly Buffer[];
    pending = Buffer.alloc(0);
    hello = Boolean(false);
    frames = 0;
    replacement?: string;
    replacement_utp = Boolean(false);
    replacement_sent = Boolean(false);
    local_pex_id = 0;

    constructor(socket: Socket, counts: StalledCounts, pieces?: readonly Buffer[]) {
        this.socket = socket;
        this.counts = counts;
        this.pieces = pieces;
        socket.on("data", (bytes) => {
            assert(Buffer.isBuffer(bytes));
            this.receive(bytes);
        });
    }

    private receive(bytes: Buffer): void {
        assert(this.pending.length + bytes.length <= 8192);
        this.pending = Buffer.concat([this.pending, bytes]);
        if (!this.hello) {
            if (this.pending.length < 68) {
                return;
            }
            this.handshake();
        }
        while (this.pending.length >= 4) {
            const length = this.pending.readUInt32BE(0);
            assert(length <= 4096);
            if (this.pending.length < 4 + length) {
                return;
            }
            const payload = this.pending.subarray(4, 4 + length);
            this.pending = this.pending.subarray(4 + length);
            this.frames += 1;
            assert(this.frames <= 256);
            this.message(payload);
        }
    }

    private handshake(): void {
        const response = Buffer.from(this.pending.subarray(0, 68));
        assert.equal(response.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        response.fill(0, 20, 28);
        response[27] = 0x10;
        if (this.replacement) {
            response[25] = 0x10;
        }
        response.fill(0x62, 48, 68);
        this.socket.write(response);
        if (this.replacement) {
            this.socket.write(frame(Buffer.from("\x14\x00d1:md6:ut_pexi9eee")));
        }
        this.socket.write(frame(Buffer.from([5, 0xf0])));
        this.socket.write(frame(Buffer.from([1])));
        this.pending = this.pending.subarray(68);
        this.hello = true;
    }

    private publish_replacement(): void {
        assert(this.replacement && this.local_pex_id > 0);
        const ipv6 = this.replacement.startsWith("[");
        const port = Number(this.replacement.slice(this.replacement.lastIndexOf(":") + 1));
        const peer = Buffer.alloc(ipv6 ? 18 : 6);
        if (ipv6) {
            peer[15] = 1;
        } else {
            peer.set([127, 0, 0, 1]);
        }
        peer.writeUInt16BE(port, peer.length - 2);
        const key = ipv6 ? "added6" : "added";
        this.socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, this.local_pex_id]),
                    Buffer.from(`d${key.length}:${key}${peer.length}:`),
                    peer,
                    Buffer.from(`${key.length + 2}:${key}.f1:`),
                    Buffer.from([this.replacement_utp ? 4 : 0]),
                    Buffer.from("e"),
                ])
            )
        );
        this.replacement_sent = true;
    }

    private message(payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0 && this.replacement) {
            const match = local_pex_pattern.exec(payload.subarray(2).toString("latin1"));
            this.local_pex_id = Number(match?.groups?.id ?? 0);
            assert(this.local_pex_id > 0 && this.local_pex_id < 256);
        }
        if (payload[0] !== 6) {
            return;
        }
        assert.equal(payload.length, 13);
        this.counts.requests += 1;
        if (this.replacement && !this.replacement_sent) {
            this.publish_replacement();
        }
        const index = payload.readUInt32BE(1);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(index < 4 && length > 0 && length <= 16_384);
        if (!this.pieces) {
            return;
        }
        this.counts.piece ??= index;
        const piece = this.pieces[index];
        if (index !== this.counts.piece || !piece) {
            return;
        }
        assert(begin <= piece.length && length <= piece.length - begin);
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(index, 1);
        header.writeUInt32BE(begin, 5);
        this.socket.write(frame(Buffer.concat([header, piece.subarray(begin, begin + length)])));
        this.counts.sent_bytes += length;
        assert(this.counts.sent_bytes <= piece.length);
    }
}
