import assert from "node:assert/strict";
import { createSocket, type Socket } from "node:dgram";
import { report_socket_errors } from "./udp_errors.ts";

const length_pattern = /^(?:0|[1-9][0-9]*)$/u;
const integer_pattern = /^-?(?:0|[1-9][0-9]*)$/u;

function string_at(source: Buffer, offset: number): { data: Buffer; end: number } {
    const colon = source.indexOf(58, offset);
    assert(colon > offset && colon - offset <= 4);
    const digits = source.subarray(offset, colon).toString("ascii");
    assert(length_pattern.test(digits));
    const length = Number(digits);
    assert(length <= source.length - colon - 1);
    return { data: source.subarray(colon + 1, colon + 1 + length), end: colon + 1 + length };
}

function value_end(source: Buffer, start: number): number {
    let offset = start;
    let depth = 0;
    for (let work = 0; work < 512; work += 1) {
        assert(offset < source.length);
        const tag = source[offset];
        if (tag === 100 || tag === 108) {
            assert(depth < 16);
            depth += 1;
            offset += 1;
        } else if (tag === 101) {
            assert(depth > 0);
            depth -= 1;
            offset += 1;
            if (depth === 0) {
                return offset;
            }
        } else if (tag === 105) {
            const end = source.indexOf(101, offset + 1);
            assert(end > offset + 1 && end - offset <= 21);
            assert(integer_pattern.test(source.subarray(offset + 1, end).toString()));
            offset = end + 1;
            if (depth === 0) {
                return offset;
            }
        } else {
            offset = string_at(source, offset).end;
            if (depth === 0) {
                return offset;
            }
        }
    }
    throw new Error("FixtureWorkLimit");
}

export function field(source: Buffer, name: string): Buffer | null {
    assert(source.length <= 4096 && source[0] === 100 && source.at(-1) === 101);
    let offset = 1;
    let previous: Buffer = Buffer.alloc(0);
    let result: Buffer | null = null;
    for (let count = 0; count < 32; count += 1) {
        if (offset === source.length - 1) {
            return result;
        }
        const key = string_at(source, offset);
        assert(Buffer.compare(previous, key.data) < 0);
        previous = key.data;
        offset = value_end(source, key.end);
        if (key.data.toString() === name) {
            result = source.subarray(key.end, offset);
        }
    }
    throw new Error("FixtureFieldsLimit");
}

export function bytes_field(source: Buffer, name: string): Buffer {
    const encoded = field(source, name);
    assert(encoded !== null);
    const decoded = string_at(encoded, 0);
    assert.equal(decoded.end, encoded.length);
    return decoded.data;
}

export async function bind(socket: Socket, host = "127.0.0.1"): Promise<void> {
    await new Promise<void>((resolve, reject) => {
        socket.once("error", reject);
        socket.bind(0, host, () => {
            socket.removeListener("error", reject);
            resolve();
        });
    });
}

export class Queries {
    readonly socket: Socket;
    readonly host: string;
    sequence = 0;

    constructor(ipv6 = false) {
        this.socket = createSocket(ipv6 ? "udp6" : "udp4");
        report_socket_errors(this.socket, (error) => {
            throw error;
        });
        this.host = ipv6 ? "::1" : "127.0.0.1";
    }

    async close(): Promise<void> {
        await new Promise<void>((resolve) => this.socket.close(resolve));
    }

    query(address: string, method: string, extra = Buffer.alloc(0)): Promise<Buffer> {
        assert(this.sequence < 256);
        const transaction = Buffer.alloc(2);
        transaction.writeUInt16BE(this.sequence++);
        const bytes = Buffer.concat([
            Buffer.from("d1:ad2:id20:"),
            Buffer.alloc(20, 78),
            extra,
            Buffer.from(`e1:q${method.length}:${method}2:roi1e1:t2:`),
            transaction,
            Buffer.from("1:y1:qe"),
        ]);
        const port = Number(address.slice(address.lastIndexOf(":") + 1));
        return new Promise<Buffer>((resolve, reject) => {
            const receive = (data: Buffer, remote: { address: string; port: number }): void => {
                if (remote.port !== port || remote.address !== this.host) {
                    return;
                }
                try {
                    if (!bytes_field(data, "t").equals(transaction)) {
                        return;
                    }
                    cleanup();
                    assert.equal(bytes_field(data, "y").toString(), "r");
                    const result = field(data, "r");
                    assert(result !== null);
                    resolve(result);
                } catch (cause) {
                    cleanup();
                    reject(cause);
                }
            };
            const cleanup = (): void => {
                clearTimeout(timer);
                this.socket.removeListener("message", receive);
            };
            const timer = setTimeout(() => {
                cleanup();
                reject(new Error("FixtureQueryTimeout"));
            }, 2000);
            this.socket.on("message", receive);
            this.socket.send(bytes, port, this.host, (cause) => {
                if (cause) {
                    cleanup();
                    reject(cause);
                }
            });
        });
    }
}

export class Bootstrap {
    readonly socket = createSocket("udp4");
    id = Buffer.alloc(20, 81);
    failure: unknown = null;
    count = 0;

    async start(): Promise<void> {
        report_socket_errors(this.socket, (error) => {
            this.failure ??= error;
        });
        this.socket.on("message", (source, remote) => {
            try {
                assert(this.count++ < 128);
                const method = bytes_field(source, "q").toString();
                assert(method === "ping" || method === "find_node");
                const transaction = bytes_field(source, "t");
                const response = Buffer.concat([
                    Buffer.from("d1:rd2:id20:"),
                    this.id,
                    Buffer.from(method === "find_node" ? "5:nodes0:" : ""),
                    Buffer.from(`e1:t${transaction.length}:`),
                    transaction,
                    Buffer.from("1:y1:re"),
                ]);
                this.socket.send(response, remote.port, remote.address);
            } catch (cause) {
                this.failure ??= cause;
            }
        });
        await bind(this.socket);
    }

    get address(): string {
        return `127.0.0.1:${this.socket.address().port}`;
    }

    async close(): Promise<void> {
        await new Promise<void>((resolve) => this.socket.close(resolve));
        assert.equal(this.failure, null);
    }
}
