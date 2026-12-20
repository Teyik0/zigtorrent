import assert from "node:assert/strict";
import { createSocket, type RemoteInfo } from "node:dgram";
import { setTimeout as delay } from "node:timers/promises";
import { bind, bytes_field, field } from "./dht_listener_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { bounded } from "./v2_peer_fixture.ts";

export type Publication = Readonly<{ identity: Buffer; source_port: number; port: number }>;
const port_pattern = /^i[1-9][0-9]{0,4}e$/u;

type Session = {
    identity: Buffer;
    port: number;
    token: Buffer;
    transactions: string[];
    issued: boolean;
};

export class PublicationNode {
    readonly socket = createSocket("udp4");
    readonly sessions: Session[] = [];
    readonly publications: Publication[] = [];
    readonly hash: Buffer;
    packets = 0;
    failure: unknown = null;
    readonly bound = new Set<unknown>();

    constructor(hash: Buffer) {
        assert.equal(hash.length, 20);
        this.hash = Buffer.from(hash);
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
        await bounded(bind(this.socket));
        this.bound.add(this.socket);
    }

    get address(): string {
        return `127.0.0.1:${this.socket.address().port}`;
    }

    healthy(): void {
        assert.equal(this.failure, null);
    }

    async quiet(): Promise<void> {
        const { packets } = this;
        await delay(80);
        this.healthy();
        assert.equal(this.packets, packets, "UnexpectedDhtTraffic");
    }

    async close(): Promise<void> {
        if (this.bound.delete(this.socket)) {
            await bounded(new Promise<void>((ready) => this.socket.close(ready)));
        }
        this.healthy();
    }

    private session(identity: Buffer, port: number): Session {
        const previous = this.sessions.find((value) => value.port === port);
        if (previous) {
            assert.deepEqual(identity, previous.identity);
            return previous;
        }
        assert(this.sessions.length < 8);
        const value = {
            identity: Buffer.from(identity),
            issued: false,
            port,
            token: Buffer.from([0, 0x54, this.sessions.length, 0xff]),
            transactions: [],
        };
        this.sessions.push(value);
        return value;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        assert(++this.packets <= 64);
        assert(bytes.length <= 1024);
        assert.equal(remote.address, "127.0.0.1");
        assert.equal(bytes_field(bytes, "y").toString(), "q");
        const args = field(bytes, "a");
        assert(args);
        assert.deepEqual(bytes_field(args, "info_hash"), this.hash);
        const identity = bytes_field(args, "id");
        assert.equal(identity.length, 20);
        assert(!identity.equals(Buffer.alloc(20)));
        const session = this.session(identity, remote.port);
        const transaction = bytes_field(bytes, "t");
        assert(transaction.length > 0 && transaction.length <= 8);
        assert(session.transactions.length < 16);
        assert(!session.transactions.includes(transaction.toString("hex")));
        session.transactions.push(transaction.toString("hex"));
        const method = bytes_field(bytes, "q").toString();
        let body: Buffer;
        if (method === "get_peers") {
            session.issued = true;
            body = Buffer.concat([Buffer.from("5:nodes0:5:token4:"), session.token]);
        } else {
            assert.equal(method, "announce_peer");
            this.announce(args, session);
            body = Buffer.alloc(0);
        }
        const response = Buffer.concat([
            Buffer.from("d1:rd2:id20:"),
            Buffer.alloc(20, 81),
            body,
            Buffer.from(`e1:t${transaction.length}:`),
            transaction,
            Buffer.from("1:y1:re"),
        ]);
        this.socket.send(response, remote.port, remote.address, (error) => {
            if (error) {
                this.failure ??= error;
            }
        });
    }

    private announce(args: Buffer, session: Session): void {
        assert(session.issued, "AnnounceWithoutTokenLookup");
        assert.deepEqual(bytes_field(args, "token"), session.token);
        const encoded = field(args, "port");
        assert(encoded);
        assert(port_pattern.test(encoded.toString()));
        const port = Number(encoded.subarray(1, -1));
        assert(port <= 65_535);
        const implied = field(args, "implied_port");
        assert(implied === null || implied.toString() === "i0e");
        assert(this.publications.length < 4);
        this.publications.push({ identity: session.identity, port, source_port: session.port });
    }
}
