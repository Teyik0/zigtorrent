import assert from "node:assert/strict";
import { createSocket } from "node:dgram";
import { createServer } from "node:http";
import { report_socket_errors } from "./udp_errors.ts";

const info_hash_pattern = /[?&]info_hash=(?<hash>[^&]*)/u;

function wanted_peers(event: number): number {
    if (event === 2) {
        return 64;
    }
    return event === 0 ? 200 : 0;
}
export class Tracker {
    readonly udp = createSocket("udp4");
    readonly http = createServer((request, response) => {
        try {
            const url = new URL(request.url ?? "", "http://127.0.0.1");
            const event = url.searchParams.get("event");
            const code = event_code(event);
            const hash = info_hash_pattern.exec(request.url ?? "")?.groups?.hash ?? "";
            const peers = this.contacts(hash, code, Number(url.searchParams.get("numwant")));
            response.end(
                Buffer.concat([
                    Buffer.from(`d8:intervali3600e5:peers${peers.length}:`),
                    peers,
                    Buffer.from("e"),
                ])
            );
        } catch (error) {
            this.failure ??= error;
            response.writeHead(500).end();
        }
    });
    readonly announced = new Map<string, number[]>();
    readonly bad: string;
    readonly good: string;
    failure: unknown = null;
    url = "";
    protocol: "udp" | "http";

    constructor(protocol: "udp" | "http", bad: string, good: string) {
        this.protocol = protocol;
        this.bad = bad;
        this.good = good;
        report_socket_errors(this.udp, (error) => {
            this.failure ??= error;
        });
        this.udp.on("message", (bytes, remote) => {
            try {
                assert(bytes.length === 16 || bytes.length === 98);
                const transaction = bytes.readUInt32BE(12);
                if (bytes.length === 16) {
                    assert.equal(bytes.readUInt32BE(8), 0);
                    const response = Buffer.alloc(16);
                    response.writeUInt32BE(transaction, 4);
                    response.writeBigUInt64BE(1234n, 8);
                    this.udp.send(response, remote.port, remote.address);
                    return;
                }
                assert.equal(bytes.readUInt32BE(8), 1);
                const peers = this.contacts(
                    bytes.subarray(16, 36).toString("hex"),
                    bytes.readUInt32BE(80),
                    bytes.readInt32BE(92)
                );
                const response = Buffer.alloc(20 + peers.length);
                response.writeUInt32BE(1);
                response.writeUInt32BE(transaction, 4);
                response.writeUInt32BE(3600, 8);
                response.set(peers, 20);
                this.udp.send(response, remote.port, remote.address);
            } catch (error) {
                this.failure ??= error;
            }
        });
    }

    get events(): readonly number[] {
        return this.swarms()[0] ?? [];
    }

    mirrored(): readonly (readonly number[])[] {
        return this.swarms().slice(1);
    }

    private swarms(): readonly (readonly number[])[] {
        return [...this.announced.values()].sort((left, right) => right.length - left.length);
    }

    private contacts(hash: string, event: number, wanted: number): Buffer {
        const events = this.announced.get(hash) ?? [];
        this.announced.set(hash, events);
        assert(this.announced.size <= 2 && events.length < 8);
        events.push(event);
        assert.equal(wanted, wanted_peers(event));
        if (event === 1 || event === 3) {
            return Buffer.alloc(0);
        }
        const address = event === 2 ? this.bad : this.good;
        const bytes = Buffer.from([127, 0, 0, 1, 0, 0]);
        bytes.writeUInt16BE(Number(address.split(":").at(-1)), 4);
        return bytes;
    }

    async listen(): Promise<void> {
        if (this.protocol === "udp") {
            await new Promise<void>((ready) => this.udp.bind(0, "127.0.0.1", ready));
            this.url = `udp://127.0.0.1:${this.udp.address().port}`;
        } else {
            await new Promise<void>((ready) => this.http.listen(0, "127.0.0.1", ready));
            const address = this.http.address();
            assert(address && typeof address === "object");
            this.url = `http://127.0.0.1:${address.port}/announce`;
        }
    }

    async close(): Promise<void> {
        if (this.protocol === "udp") {
            await new Promise<void>((closed) => this.udp.close(closed));
        } else {
            this.http.closeAllConnections();
            await new Promise<void>((closed) => this.http.close(() => closed()));
        }
    }
}

function event_code(event: string | null): number {
    switch (event) {
        case null:
            return 0;
        case "started":
            return 2;
        case "completed":
            return 1;
        case "stopped":
            return 3;
        default:
            throw new Error("UnexpectedTrackerEvent");
    }
}
