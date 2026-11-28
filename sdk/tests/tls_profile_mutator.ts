import assert from "node:assert/strict";
import { createCipheriv, createDecipheriv, createHmac } from "node:crypto";
import { createConnection, createServer, type Socket } from "node:net";
import type { Server, TLSSocket } from "node:tls";

function expand(secret: Buffer, label: string, length: number): Buffer {
    const name = Buffer.from(`tls13 ${label}`);
    const info = Buffer.alloc(4 + name.length);
    info.writeUInt16BE(length);
    info[2] = name.length;
    name.copy(info, 3);
    return createHmac("sha256", secret)
        .update(info)
        .update(Buffer.from([1]))
        .digest()
        .subarray(0, length);
}
function xor(left: number, right: number): number {
    let result = 0;
    for (let bit = 0; bit < 8; bit += 1) {
        const value = (Math.floor(left / 2 ** bit) + Math.floor(right / 2 ** bit)) % 2;
        result += value * 2 ** bit;
    }
    return result;
}
function nonce(iv: Buffer, sequence: number): Buffer {
    const value = Buffer.from(iv);
    for (let index = 11; index >= 4; index -= 1) {
        value[index] = xor(value.readUInt8(index), sequence % 256);
        sequence = Math.floor(sequence / 256);
    }
    assert.equal(sequence, 0);
    return value;
}
function mutate(plain: Buffer): number {
    let end = plain.length - 1;
    while (end >= 0 && plain[end] === 0) {
        end -= 1;
    }
    assert(end >= 0);
    if (plain[end] !== 22) {
        return 0;
    }
    for (let offset = 0; offset < end; ) {
        assert(offset + 4 <= end);
        const length = plain.readUIntBE(offset + 1, 3);
        assert(length <= 16_384 && offset + 4 + length <= end);
        if (plain[offset] === 15) {
            const signature = plain.readUInt16BE(offset + 6);
            assert(signature >= 64 && signature <= 512 && signature + 4 === length);
            let last = offset + 8 + signature - 1;
            while (last > offset + 8 && plain[last] === 0) {
                last -= 1;
            }
            const byte = plain.readUInt8(last);
            assert(byte > 0);
            let bit = 1;
            while (Math.floor(byte / bit) % 2 === 0) {
                bit *= 2;
            }
            plain[last] = byte - bit;
            return 1;
        }
        offset += length + 4;
    }
    return 0;
}
export class Mutator {
    readonly server = createServer((socket) => this.accept(socket));
    readonly secrets = new Map<number, Buffer>();
    readonly sockets = new Set<Socket>();
    readonly port: number;
    connections = 0;
    mutations = 0;
    failure: unknown = null;
    constructor(server: Server, port: number) {
        this.port = port;
        server.on("keylog", (line: Buffer, socket: TLSSocket) => {
            const fields = line.toString().trim().split(" ");
            if (fields[0] !== "SERVER_HANDSHAKE_TRAFFIC_SECRET") {
                return;
            }
            assert(socket.remotePort && fields[2] && fields[2].length === 64);
            assert(this.secrets.size < 8);
            this.secrets.set(socket.remotePort, Buffer.from(fields[2], "hex"));
        });
    }
    private transform(record: Buffer, port: number, sequence: number): Buffer {
        const secret = this.secrets.get(port);
        assert(secret && secret.length === 32);
        const iv = nonce(expand(secret, "iv", 12), sequence);
        const key = expand(secret, "key", 16);
        const decipher = createDecipheriv("aes-128-gcm", key, iv);
        decipher.setAAD(record.subarray(0, 5));
        decipher.setAuthTag(record.subarray(record.length - 16));
        const plain = Buffer.concat([
            decipher.update(record.subarray(5, record.length - 16)),
            decipher.final(),
        ]);
        const changed = mutate(plain);
        assert(this.mutations + changed <= 1);
        this.mutations += changed;
        const cipher = createCipheriv("aes-128-gcm", key, iv);
        cipher.setAAD(record.subarray(0, 5));
        return Buffer.concat([
            record.subarray(0, 5),
            cipher.update(plain),
            cipher.final(),
            cipher.getAuthTag(),
        ]);
    }
    private accept(client: Socket): void {
        assert(++this.connections <= 2);
        const upstream = createConnection({ host: "127.0.0.1", port: this.port });
        let pending: Buffer = Buffer.alloc(0);
        let sequence = 0;
        let records = 0;
        for (const socket of [client, upstream]) {
            this.sockets.add(socket);
            socket.on("error", () => {
                client.destroy();
                upstream.destroy();
            });
            socket.on("close", () => {
                this.sockets.delete(socket);
                client.destroy();
                upstream.destroy();
            });
        }
        client.pipe(upstream);
        upstream.on("data", (bytes: Buffer) => {
            try {
                pending = Buffer.concat([pending, bytes]);
                assert(pending.length <= 65_536);
                while (pending.length >= 5) {
                    const length = pending.readUInt16BE(3);
                    assert(length <= 18_432);
                    if (pending.length < length + 5) {
                        return;
                    }
                    assert(++records <= 64);
                    let record: Buffer = Buffer.from(pending.subarray(0, length + 5));
                    pending = pending.subarray(length + 5);
                    if (record[0] === 23) {
                        assert(upstream.localPort);
                        record = this.transform(record, upstream.localPort, sequence++);
                    }
                    if (!client.write(record)) {
                        upstream.pause();
                        client.once("drain", () => upstream.resume());
                    }
                    assert(client.writableLength <= 131_072);
                }
            } catch (cause) {
                this.failure ??= cause;
                client.destroy();
                upstream.destroy();
            }
        });
    }
    close(): void {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        this.secrets.clear();
    }
}
