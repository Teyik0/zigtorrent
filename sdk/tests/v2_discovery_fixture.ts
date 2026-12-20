import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { readFileSync } from "node:fs";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { join } from "node:path";
import { create_https_tracker } from "./https_tracker.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { bounded } from "./v2_peer_fixture.ts";

export type Announce = { event: number; downloaded: bigint; left: bigint };
export type Session = { identity: Buffer; key: string; events: Announce[] };
const binary_pattern = /^(?:%[\da-f]{2}){20}$/iu;
type Kind = "udp" | "http" | "https" | "dht" | "bad_http";

function compact(port: number): Buffer {
    const bytes = Buffer.from([127, 0, 0, 1, 0, 0]);
    bytes.writeUInt16BE(port, 4);
    return bytes;
}

function raw_parameter(url: string, key: string): string {
    const values = url.split("?")[1]?.split("&") ?? [];
    const value = values.find((part) => part.startsWith(`${key}=`));
    assert(value, `MissingParameter:${key}`);
    return value.slice(key.length + 1);
}

function binary_parameter(url: string, key: string): Buffer {
    const value = raw_parameter(url, key);
    assert.match(value, binary_pattern);
    return Buffer.from(value.replaceAll("%", ""), "hex");
}

export class Discovery {
    readonly udp = createSocket("udp4");
    readonly http: Server;
    readonly sessions: Session[] = [];
    readonly mirror_sessions: Session[] = [];
    readonly kind: Kind;
    readonly hash: Buffer;
    readonly mirror: Buffer | null;
    readonly peer_port: number;
    readonly directory: string;
    failure: unknown = null;
    callbacks = 0;
    queries = 0;
    uri = "";
    private readonly bound = new Set<string>();

    constructor(
        kind: Kind,
        hash: Buffer,
        peer_port: number,
        directory: string,
        mirror: Buffer | null = null
    ) {
        const create = kind === "https" ? create_https_tracker : createServer;
        this.http = create((request, response) => this.http_request(request, response));
        this.directory = directory;
        this.kind = kind;
        this.hash = hash.subarray(0, 20);
        this.mirror = mirror?.subarray(0, 20) ?? null;
        this.peer_port = peer_port;
    }

    async listen(): Promise<void> {
        if (this.kind === "http" || this.kind === "bad_http" || this.kind === "https") {
            await bounded(
                new Promise<void>((resolve, reject) => {
                    this.http.once("error", reject);
                    this.http.listen(0, "127.0.0.1", resolve);
                })
            );
            const address = this.http.address();
            assert(address && typeof address === "object");
            const scheme = this.kind === "https" ? "https" : "http";
            this.uri = `${scheme}://127.0.0.1:${address.port}/v2/announce?token=frozen`;
            return;
        }
        this.udp.on("message", (bytes, remote) => {
            try {
                assert(++this.callbacks <= 128);
                assert.equal(remote.address, "127.0.0.1");
                if (this.kind === "dht") {
                    this.dht_query(bytes, remote);
                } else {
                    this.udp_request(bytes, remote);
                }
            } catch (error) {
                this.failure ??= error;
            }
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
        const { port } = this.udp.address();
        this.uri = this.kind === "dht" ? `127.0.0.1:${port}` : `udp://127.0.0.1:${port}/v2`;
    }

    async close(): Promise<void> {
        if (this.http.listening) {
            this.http.closeAllConnections();
            await bounded(new Promise<void>((resolve) => this.http.close(() => resolve())));
        }
        if (this.bound.has("udp")) {
            await bounded(new Promise<void>((resolve) => this.udp.close(resolve)));
            this.bound.delete("udp");
        }
    }

    private tracked(hash: Buffer): Session[] {
        if (this.mirror && hash.equals(this.mirror)) {
            return this.mirror_sessions;
        }
        assert.deepEqual(hash, this.hash);
        return this.sessions;
    }

    private announce(hash: Buffer, identity: Buffer, key: string, entry: Announce): void {
        assert.equal(identity.length, 20);
        assert([2, 0, 1, 3].includes(entry.event));
        const sessions = this.tracked(hash);
        let session = sessions.at(-1);
        if (!session || session.events.at(-1)?.event === 3) {
            assert(sessions.length < 2);
            session = { events: [], identity: Buffer.from(identity), key };
            sessions.push(session);
            assert.equal(entry.event, 2);
        }
        assert.deepEqual(identity, session.identity);
        assert.equal(key, session.key);
        assert(session.events.length < 8);
        session.events.push(entry);
        if (entry.event === 2) {
            assert.equal(entry.downloaded, 0n);
        }
        if (entry.event === 1) {
            assert.equal(entry.downloaded, 72_770n);
            assert.equal(entry.left, 0n);
            for (const name of ["a", "nested/c", "nested/empty"]) {
                assert.deepEqual(
                    readFileSync(join(this.directory, "download", name)),
                    readFileSync(join(this.directory, "expected", name))
                );
            }
        }
    }

    private udp_request(bytes: Buffer, remote: RemoteInfo): void {
        assert(bytes.length >= 16 && bytes.length <= 2048);
        const action = bytes.readUInt32BE(8);
        const transaction = bytes.readUInt32BE(12);
        if (action === 0) {
            assert.equal(bytes.length, 16);
            assert.equal(bytes.readBigUInt64BE(), 0x41727101980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(1234n, 8);
            this.udp.send(response, remote.port, remote.address);
            return;
        }
        assert.equal(action, 1);
        assert(bytes.length >= 98);
        assert.equal(bytes.readBigUInt64BE(), 1234n);
        assert.equal(bytes.readBigUInt64BE(72), 0n);
        assert(bytes.readUInt16BE(96) > 0);
        this.announce(
            bytes.subarray(16, 36),
            bytes.subarray(36, 56),
            `${bytes.readUInt32BE(88)}:${bytes.readUInt16BE(96)}`,
            {
                downloaded: bytes.readBigUInt64BE(56),
                event: bytes.readUInt32BE(80),
                left: bytes.readBigUInt64BE(64),
            }
        );
        const response = Buffer.alloc(26);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(1, 8);
        compact(this.peer_port).copy(response, 20);
        this.udp.send(response, remote.port, remote.address);
    }

    private http_request(request: IncomingMessage, response: ServerResponse): void {
        try {
            assert(++this.callbacks <= 128);
            assert.equal(request.method, "GET");
            const url = request.url ?? "";
            assert(url.startsWith("/v2/announce?token=frozen&"));
            const hash = binary_parameter(url, "info_hash");
            this.tracked(hash);
            if (this.kind === "bad_http") {
                response.writeHead(503, { "Content-Length": "0" });
                response.end();
                return;
            }
            const event_name = new URL(url, "http://localhost").searchParams.get("event");
            const events: Record<string, number> = { completed: 1, started: 2, stopped: 3 };
            const event = events[event_name ?? ""] ?? 0;
            assert.equal(raw_parameter(url, "uploaded"), "0");
            this.announce(
                hash,
                binary_parameter(url, "peer_id"),
                `${raw_parameter(url, "key")}:${raw_parameter(url, "port")}`,
                {
                    downloaded: BigInt(raw_parameter(url, "downloaded")),
                    event,
                    left: BigInt(raw_parameter(url, "left")),
                }
            );
            const body = Buffer.concat([
                Buffer.from("d8:intervali1e5:peers6:"),
                compact(this.peer_port),
                Buffer.from("e"),
            ]);
            response.writeHead(200, { "Content-Length": String(body.length) });
            response.end(body);
        } catch (error) {
            this.failure ??= error;
            response.writeHead(500, { "Content-Length": "0" });
            response.end();
        }
    }

    private dht_query(bytes: Buffer, remote: RemoteInfo): void {
        assert(++this.queries <= 2);
        const prefix = Buffer.from("d1:ad2:id20:");
        assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
        const head = Buffer.concat([
            prefix,
            bytes.subarray(prefix.length, prefix.length + 20),
            Buffer.from("9:info_hash20:"),
            this.hash,
            Buffer.from("4:wantl2:n4ee1:q9:get_peers2:roi1e1:t4:"),
        ]);
        assert.deepEqual(bytes.subarray(0, head.length), head);
        assert.equal(bytes.subarray(head.length + 4).toString(), "1:y1:qe");
        const response = Buffer.concat([
            Buffer.from("d1:rd2:id20:"),
            Buffer.alloc(20, 0x51),
            Buffer.from("5:token1:x6:valuesl6:"),
            compact(this.peer_port),
            Buffer.from("ee1:t4:"),
            bytes.subarray(head.length, head.length + 4),
            Buffer.from("1:y1:re"),
        ]);
        this.udp.send(response, remote.port, remote.address);
    }
}
