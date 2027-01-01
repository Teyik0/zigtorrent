import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo } from "node:dgram";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { setTimeout as delay } from "node:timers/promises";
import type { TorrentVersion } from "../src/index.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { bounded } from "./v2_peer_fixture.ts";

export type Kind = "http" | "udp";
export type Event = "none" | "completed" | "started" | "stopped";
export type Announce = Readonly<{
    at_ms: number;
    downloaded: bigint;
    event: Event;
    hash: string;
    key: number;
    left: bigint;
    peer_id: string;
    port: number;
    uploaded: bigint;
}>;
export type Answer = Readonly<{
    delay_ms?: number;
    peer_port?: number;
    refuse?: boolean;
    silent?: boolean;
}>;

const events = ["none", "completed", "started", "stopped"] as const;
const connection_id = 77n;
const hash_pattern = /[?&]info_hash=(?<hash>[^&]+)/u;
const peer_id_pattern = /[?&]peer_id=(?<peer_id>[^&]+)/u;
const escape_pattern = /%(?<hex>[\da-f]{2})|./giu;

export function magnet_topics(torrent: Uint8Array, version: TorrentVersion): string {
    const bytes = Buffer.from(torrent);
    const start = bytes.indexOf("4:infod") + 6;
    const layers = bytes.indexOf("12:piece layersd", start);
    const info = bytes.subarray(start, layers === -1 ? -1 : layers);
    const v1 = `xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`;
    const v2 = `xt=urn:btmh:1220${createHash("sha256").update(info).digest("hex")}`;
    if (version === "hybrid") {
        return `${v1}&${v2}`;
    }
    return version === "v1" ? v1 : v2;
}

function raw_bytes(value: string): Buffer {
    return Buffer.from(
        [...value.matchAll(escape_pattern)].map((part) =>
            part.groups?.hex ? Number.parseInt(part.groups.hex, 16) : part[0].charCodeAt(0)
        )
    );
}

export class LogTracker {
    readonly kind: Kind;
    readonly answer: Answer;
    readonly log: Announce[] = [];
    readonly failures: unknown[] = [];
    readonly #udp = createSocket("udp4");
    readonly #http = createServer((request, response) => {
        this.#serve(request, response).catch((error: unknown) => {
            this.failures.push(error);
            response.destroy();
        });
    });
    url = "";

    constructor(kind: Kind, answer: Answer = {}) {
        this.kind = kind;
        this.answer = answer;
    }

    async listen(): Promise<this> {
        if (this.kind === "http") {
            await bounded(
                new Promise<void>((done, fail) => {
                    this.#http.once("error", fail);
                    this.#http.listen(0, "127.0.0.1", done);
                })
            );
            const address = this.#http.address();
            assert(address && typeof address === "object");
            this.url = `http://127.0.0.1:${address.port}/announce`;
            return this;
        }
        this.#udp.on("message", (bytes, remote) => {
            this.#receive(bytes, remote).catch((error: unknown) => this.failures.push(error));
        });
        report_socket_errors(this.#udp, (error) => this.failures.push(error));
        await bounded(
            new Promise<void>((done, fail) => {
                this.#udp.once("error", fail);
                this.#udp.bind(0, "127.0.0.1", done);
            })
        );
        this.url = `udp://127.0.0.1:${this.#udp.address().port}/announce`;
        return this;
    }

    async close(): Promise<void> {
        if (this.#http.listening) {
            this.#http.closeAllConnections();
            await bounded(new Promise<void>((done) => this.#http.close(() => done())));
        }
        await bounded(new Promise<void>((done) => this.#udp.close(done)));
    }

    hashes(): string[] {
        return [...new Set(this.log.map((entry) => entry.hash))];
    }

    events(hash: string): Event[] {
        return this.log.filter((entry) => entry.hash === hash).map((entry) => entry.event);
    }

    count(event: Event): number {
        return this.log.filter((entry) => entry.event === event).length;
    }

    #record(announce: Omit<Announce, "at_ms">): void {
        this.log.push({ at_ms: performance.now(), ...announce });
    }

    async #receive(bytes: Buffer, remote: RemoteInfo): Promise<void> {
        if (this.answer.silent) {
            return;
        }
        const transaction = bytes.subarray(12, 16);
        if (bytes.readUInt32BE(8) === 0) {
            const connected = Buffer.alloc(16);
            transaction.copy(connected, 4);
            connected.writeBigUInt64BE(connection_id, 8);
            this.#udp.send(connected, remote.port, remote.address);
            return;
        }
        const event = events[bytes.readUInt32BE(80)];
        assert(event);
        this.#record({
            downloaded: bytes.readBigUInt64BE(56),
            event,
            hash: bytes.subarray(16, 36).toString("hex"),
            key: bytes.readUInt32BE(88),
            left: bytes.readBigUInt64BE(64),
            peer_id: bytes.subarray(36, 56).toString("hex"),
            port: bytes.readUInt16BE(96),
            uploaded: bytes.readBigUInt64BE(72),
        });
        await delay(this.answer.delay_ms ?? 0);
        const peers = this.#peers();
        const head = Buffer.alloc(20);
        head.writeUInt32BE(this.answer.refuse ? 3 : 1);
        transaction.copy(head, 4);
        head.writeUInt32BE(1800, 8);
        this.#udp.send(
            this.answer.refuse
                ? Buffer.concat([head.subarray(0, 8), Buffer.from("refused")])
                : Buffer.concat([head, peers]),
            remote.port,
            remote.address
        );
    }

    async #serve(request: IncomingMessage, response: ServerResponse): Promise<void> {
        const url = request.url ?? "";
        const query = new URL(url, "http://localhost").searchParams;
        const hash = hash_pattern.exec(url)?.groups?.hash;
        const peer_id = peer_id_pattern.exec(url)?.groups?.peer_id;
        assert(hash && peer_id);
        this.#record({
            downloaded: BigInt(query.get("downloaded") ?? "-1"),
            event: (query.get("event") ?? "none") as Event,
            hash: raw_bytes(hash).toString("hex"),
            key: Number.parseInt(query.get("key") ?? "", 16),
            left: BigInt(query.get("left") ?? "-1"),
            peer_id: raw_bytes(peer_id).toString("hex"),
            port: Number(query.get("port")),
            uploaded: BigInt(query.get("uploaded") ?? "-1"),
        });
        if (this.answer.silent) {
            return;
        }
        await delay(this.answer.delay_ms ?? 0);
        const peers = this.#peers();
        const body = this.answer.refuse
            ? Buffer.from("d14:failure reason7:refusede")
            : Buffer.concat([
                  Buffer.from(`d8:intervali1800e5:peers${peers.length}:`),
                  peers,
                  Buffer.from("e"),
              ]);
        response.writeHead(200, { "Content-Length": String(body.length) });
        response.end(body);
    }

    #peers(): Buffer {
        if (this.answer.peer_port === undefined) {
            return Buffer.alloc(0);
        }
        const peer = Buffer.from([127, 0, 0, 1, 0, 0]);
        peer.writeUInt16BE(this.answer.peer_port, 4);
        return peer;
    }
}
