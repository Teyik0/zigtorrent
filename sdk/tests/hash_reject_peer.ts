import assert from "node:assert/strict";
import { createServer, type Socket } from "node:net";
import { is_data_handshake } from "./data_handshake.ts";
import { shared_port } from "./shared_port.ts";

function frame(payload: Buffer): Buffer {
    const output = Buffer.alloc(4 + payload.length);
    output.writeUInt32BE(payload.length);
    payload.copy(output, 4);
    return output;
}

export class HashRejectPeer {
    readonly sockets = new Set<Socket>();
    readonly info: Buffer;
    readonly server = createServer((socket) => this.accept(socket));
    rejections = 0;
    metadata = 0;
    address = "";

    constructor(info: Buffer) {
        assert(info.length > 0 && info.length <= 16_384);
        this.info = info;
    }

    async listen(ipv6: boolean): Promise<void> {
        const port = await shared_port();
        await new Promise<void>((ready, reject) => {
            this.server.once("error", reject);
            this.server.listen({ host: ipv6 ? "::1" : "127.0.0.1", ipv6Only: ipv6, port }, ready);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = ipv6 ? `[::1]:${address.port}` : `127.0.0.1:${address.port}`;
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        await new Promise<void>((closed) => this.server.close(() => closed()));
    }

    private accept(socket: Socket): void {
        assert(this.sockets.size < 8);
        this.sockets.add(socket);
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            assert(error.code === "ECONNRESET" || error.code === "EPIPE");
        });
        let pending = Buffer.alloc(0);
        let hello = false;
        let frames = 0;
        socket.on("data", (bytes: Buffer) => {
            assert(pending.length + bytes.length <= 32_768);
            pending = Buffer.concat([pending, bytes]);
            if (!hello) {
                if (pending.length < 68) {
                    return;
                }
                const response = Buffer.from(pending.subarray(0, 68));
                assert.equal(response.subarray(0, 20).toString(), "\x13BitTorrent protocol");
                response.fill(0, 20, 28);
                response[25] = 0x10;
                response.fill(0x63, 48);
                socket.write(response);
                pending = pending.subarray(68);
                hello = true;
                socket.write(
                    frame(
                        Buffer.concat([
                            Buffer.from([20, 0]),
                            Buffer.from(
                                `d1:md11:ut_metadatai7ee13:metadata_sizei${this.info.length}ee`
                            ),
                        ])
                    )
                );
            }
            while (pending.length >= 4) {
                const length = pending.readUInt32BE(0);
                assert(length <= 4096);
                if (pending.length < length + 4) {
                    return;
                }
                const payload = pending.subarray(4, length + 4);
                pending = pending.subarray(length + 4);
                frames += 1;
                assert(frames <= 128);
                this.message(socket, payload);
            }
        });
    }

    private message(socket: Socket, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            socket.destroy();
        } else if (payload[0] === 21) {
            assert.equal(payload.length, 49);
            const rejection = Buffer.from(payload);
            rejection[0] = 23;
            this.rejections += 1;
            socket.write(frame(rejection));
        } else if (payload[0] === 20 && payload[1] === 7) {
            assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
            this.metadata += 1;
            socket.write(
                frame(
                    Buffer.concat([
                        Buffer.from([20, 1]),
                        Buffer.from(`d8:msg_typei1e5:piecei0e10:total_sizei${this.info.length}ee`),
                        this.info,
                    ])
                )
            );
        }
    }
}
