import assert from "node:assert/strict";
import { createServer, type Socket } from "node:net";
import { data, frame, hash, piece_bytes, type Request } from "./file_policy_fixture.ts";

export class DataOnlyPeer {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly requests: Request[] = [];
    connections = 0;
    extensions = 0;
    failure: unknown;
    address = "";

    async listen(): Promise<void> {
        this.server.on("error", (error) => {
            this.failure ??= error;
        });
        await new Promise<void>((ready) => this.server.listen(0, "127.0.0.1", ready));
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }

    uri(partial: boolean): string {
        const suffix = partial ? "&so=0,3" : "";
        return `magnet:?xt=urn:btih:${hash.toString("hex")}&x.pe=${this.address}${suffix}`;
    }

    private connect(socket: Socket): void {
        const connection = ++this.connections;
        assert(connection <= 16 && this.sockets.size < 8);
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
                    DataOnlyPeer.handshake(socket, pending.subarray(0, 68));
                    pending.copyWithin(0, 68, used);
                    used -= 68;
                    hello = true;
                }
                for (let count = 0; hello && used >= 4; count += 1) {
                    assert(count < 64);
                    const length = pending.readUInt32BE();
                    assert(length <= 16_397);
                    if (used < length + 4) {
                        break;
                    }
                    this.message(socket, pending.subarray(4, 4 + length), connection);
                    pending.copyWithin(0, 4 + length, used);
                    used -= 4 + length;
                }
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private static handshake(socket: Socket, hello: Buffer): void {
        assert.deepEqual(hello.subarray(0, 20), Buffer.from("\x13BitTorrent protocol"));
        assert.deepEqual(hello.subarray(28, 48), hash);
        socket.write(
            Buffer.concat([
                hello.subarray(0, 20),
                Buffer.alloc(8),
                hash,
                Buffer.alloc(20, 0x65),
                frame(Buffer.from([5, 0xf8])),
                frame(Buffer.from([1])),
            ])
        );
    }

    private message(socket: Socket, payload: Buffer, connection: number): void {
        if (payload[0] === 20) {
            this.extensions += 1;
            throw new Error("UnexpectedExtension");
        }
        if (payload[0] !== 6) {
            return;
        }
        assert.equal(payload.length, 13);
        const piece = payload.readUInt32BE(1);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(piece < 5 && begin % 16_384 === 0 && length > 0 && length <= 16_384);
        const offset = piece * piece_bytes + begin;
        assert(begin + length <= Math.min(piece_bytes, data.length - piece * piece_bytes));
        assert(this.requests.length < 256);
        this.requests.push({ begin, connection, length, piece });
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(piece, 1);
        header.writeUInt32BE(begin, 5);
        socket.write(frame(Buffer.concat([header, data.subarray(offset, offset + length)])));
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
            await new Promise<void>((closed) => this.server.close(() => closed()));
        }
        this.healthy();
    }
}
