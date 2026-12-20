import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { readFileSync } from "node:fs";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { join } from "node:path";
import { data, info_hash } from "./auto_seed_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { bounded } from "./v2_peer_fixture.ts";

export type Entry = {
    event: number;
    identity: Buffer;
    key: string;
    port: number;
    downloaded: bigint;
    left: bigint;
    uploaded: bigint;
};
export type Phase = { entries: Entry[] };
const binary_pattern = /^(?:%[\da-f]{2}){20}$/iu;
const connection_id = 0x12345678abcdef0n;
function parameter(raw: string, name: string): string {
    const parts = raw.slice(raw.indexOf("?") + 1).split("&");
    const values = parts.filter((part) => part.startsWith(`${name}=`));
    assert.equal(values.length, 1, name);
    return values[0]?.slice(name.length + 1) ?? "";
}
function binary(raw: string, name: string): Buffer {
    const value = parameter(raw, name);
    assert.match(value, binary_pattern);
    return Buffer.from(value.replaceAll("%", ""), "hex");
}
function compact(port: number): Buffer {
    const bytes = Buffer.from([127, 0, 0, 1, 0, 0]);
    bytes.writeUInt16BE(port, 4);
    return bytes;
}
function output_files(directory: string): void {
    let offset = 0;
    for (const [path, length] of [
        ["a", 5000],
        ["nested/b", 7000],
        ["empty", 0],
        ["nested/c", 28_001],
    ] as const) {
        assert.deepEqual(
            readFileSync(join(directory, path)),
            data.subarray(offset, offset + length)
        );
        offset += length;
    }
    assert.equal(offset, data.length);
}
export class AutoTracker {
    readonly kind: "udp" | "http";
    readonly origin_port: number;
    readonly output: string;
    readonly udp = createSocket("udp4");
    readonly http = createServer((request, response) => {
        this.http_request(request, response).catch((error: unknown) => {
            this.failure ??= error;
            response.destroy();
        });
    });
    readonly phases: Phase[] = [];
    readonly completion = Promise.withResolvers<void>();
    readonly release_completion = Promise.withResolvers<void>();
    readonly bound = new Set<string>();
    uri = "";
    callbacks = 0;
    failure: unknown = null;

    constructor(kind: "udp" | "http", origin_port: number, output: string) {
        this.kind = kind;
        this.origin_port = origin_port;
        this.output = output;
    }
    async listen(): Promise<void> {
        if (this.kind === "http") {
            await bounded(
                new Promise<void>((resolve, reject) => {
                    this.http.once("error", reject);
                    this.http.listen(0, "127.0.0.1", resolve);
                })
            );
            const address = this.http.address();
            assert(address && typeof address === "object");
            this.uri = `http://127.0.0.1:${address.port}/announce?token=a%2Bb`;
            return;
        }
        this.udp.on("message", (bytes, remote) => {
            this.udp_request(bytes, remote).catch((error: unknown) => {
                this.failure ??= error;
            });
        });
        report_socket_errors(this.udp, (error) => {
            this.failure ??= error;
        });
        await bounded(
            new Promise<void>((resolve, reject) => {
                this.udp.once("error", reject);
                this.udp.bind(0, "127.0.0.1", resolve);
            })
        );
        this.bound.add("udp");
        this.uri = `udp://127.0.0.1:${this.udp.address().port}/announce?token=frozen`;
    }
    private async announce(entry: Entry): Promise<void> {
        assert(entry.port > 0 && entry.port <= 65_535);
        assert.equal(entry.identity.length, 20);
        assert([0, 1, 2, 3].includes(entry.event));
        let phase = this.phases.at(-1);
        if (!phase || phase.entries.at(-1)?.event === 3) {
            assert.equal(entry.event, 2);
            assert(this.phases.length < 2);
            phase = { entries: [] };
            this.phases.push(phase);
        }
        assert(phase.entries.length < 16);
        const first = this.phases[0]?.entries[0];
        if (first) {
            assert.deepEqual(entry.identity, first.identity);
            assert.equal(entry.key, first.key);
        }
        const [initial] = phase.entries;
        if (initial) {
            assert.equal(entry.port, initial.port);
        }
        phase.entries.push(entry);
        if (this.phases.length === 2) {
            assert.notEqual(entry.event, 1);
            assert.equal(entry.left, 0n);
            assert.equal(entry.downloaded, BigInt(data.length));
        }
        if (entry.event === 1) {
            assert.equal(this.phases.length, 1);
            assert.equal(entry.left, 0n);
            assert.equal(entry.downloaded, BigInt(data.length));
            output_files(this.output);
            this.completion.resolve();
            await bounded(this.release_completion.promise, 4000);
        }
    }
    private async udp_request(bytes: Buffer, remote: RemoteInfo): Promise<void> {
        assert(++this.callbacks <= 128);
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length >= 16 && bytes.length <= 2048);
        const transaction = bytes.readUInt32BE(12);
        const action = bytes.readUInt32BE(8);
        if (action === 0) {
            assert.equal(bytes.length, 16);
            assert.equal(bytes.readBigUInt64BE(), 0x41727101980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(connection_id, 8);
            this.udp.send(response, remote.port, remote.address);
            return;
        }
        assert.equal(action, 1);
        assert(bytes.length >= 98);
        assert.equal(bytes.readBigUInt64BE(), connection_id);
        assert.deepEqual(bytes.subarray(16, 36), info_hash);
        assert.equal(bytes.readUInt32BE(84), 0);
        await this.announce({
            downloaded: bytes.readBigUInt64BE(56),
            event: bytes.readUInt32BE(80),
            identity: Buffer.from(bytes.subarray(36, 56)),
            key: bytes.readUInt32BE(88).toString(),
            left: bytes.readBigUInt64BE(64),
            port: bytes.readUInt16BE(96),
            uploaded: bytes.readBigUInt64BE(72),
        });
        const response = Buffer.alloc(26);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(1, 8);
        compact(this.origin_port).copy(response, 20);
        if (this.bound.has("udp")) {
            this.udp.send(response, remote.port, remote.address);
        }
    }
    private async http_request(request: IncomingMessage, response: ServerResponse): Promise<void> {
        assert(++this.callbacks <= 128);
        assert.equal(request.method, "GET");
        const raw = request.url ?? "";
        assert(raw.startsWith("/announce?token=a%2Bb&"));
        const query = new URL(raw, "http://localhost").searchParams;
        assert.deepEqual(binary(raw, "info_hash"), info_hash);
        const events: Record<string, number> = { completed: 1, started: 2, stopped: 3 };
        await this.announce({
            downloaded: BigInt(parameter(raw, "downloaded")),
            event: events[query.get("event") ?? ""] ?? 0,
            identity: binary(raw, "peer_id"),
            key: parameter(raw, "key"),
            left: BigInt(parameter(raw, "left")),
            port: Number(parameter(raw, "port")),
            uploaded: BigInt(parameter(raw, "uploaded")),
        });
        const body = Buffer.concat([
            Buffer.from("d8:intervali1e5:peers6:"),
            compact(this.origin_port),
            Buffer.from("e"),
        ]);
        response.writeHead(200, { "Content-Length": String(body.length) });
        response.end(body);
    }
    async close(): Promise<void> {
        this.release_completion.resolve();
        if (this.http.listening) {
            this.http.closeAllConnections();
            await bounded(new Promise<void>((resolve) => this.http.close(() => resolve())));
        }
        if (this.bound.has("udp")) {
            await bounded(new Promise<void>((resolve) => this.udp.close(resolve)));
            this.bound.delete("udp");
        }
    }
}
