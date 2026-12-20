import assert from "node:assert/strict";
import { createServer, type Socket } from "node:net";
import { fixture, frame } from "./v2_file_policy_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";

const local_pex_pattern = /6:ut_pexi(?<id>\d+)e/u;
const listen_port_pattern = /1:pi(?<port>\d+)e/u;

export type Mode = "valid" | "remap" | "wrong_id" | "zero" | "private" | "direct";

export class Relay {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly closed = new Promise<void>((ready) => this.server.once("close", ready));
    readonly hash: Buffer;
    readonly provider: string;
    readonly mode: Mode;
    readonly transport: "tcp" | "utp";
    readonly extensions: number[] = [];
    connections = 0;
    local_id = 0;
    listen_port: number | null = null;
    outgoing = 0;
    unknown_contacts = 0;
    data_requests = 0;
    advertised_flags = -1;
    failure: unknown;
    address = "";
    retired = Boolean(false);
    supports_extensions = Boolean(false);

    constructor(hash: Buffer, provider: string, mode: Mode, transport: "tcp" | "utp") {
        this.hash = hash;
        this.provider = provider;
        this.mode = mode;
        this.transport = transport;
    }

    async listen(): Promise<void> {
        this.server.on("error", (error) => {
            this.failure ??= error;
        });
        await bounded(
            new Promise<void>((ready, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", ready);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }

    private connect(socket: Socket): void {
        this.connections += 1;
        assert.equal(this.connections, 1);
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
                    this.handshake(socket, pending.subarray(0, 68));
                    pending.copyWithin(0, 68, used);
                    used -= 68;
                    hello = true;
                }
                for (let count = 0; hello && used >= 4; count += 1) {
                    assert(count < 64);
                    const length = pending.readUInt32BE();
                    assert(length <= 18_033);
                    if (used < length + 4) {
                        break;
                    }
                    this.message(pending.subarray(4, length + 4));
                    pending.copyWithin(0, length + 4, used);
                    used -= length + 4;
                }
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private handshake(socket: Socket, bytes: Buffer): void {
        assert.deepEqual(bytes.subarray(0, 20), Buffer.from("\x13BitTorrent protocol"));
        assert.deepEqual(bytes.subarray(28, 48), this.hash);
        this.supports_extensions = Math.floor((bytes[25] ?? 0) / 16) % 2 === 1;
        const reserved = Buffer.alloc(8);
        reserved[5] = 16;
        const messages = [
            Buffer.concat([bytes.subarray(0, 20), reserved, this.hash, Buffer.alloc(20, 0x75)]),
            Relay.mapping(7),
        ];
        if (this.mode === "remap") {
            messages.push(Relay.mapping(9));
        }
        if (this.mode === "zero") {
            messages.push(Relay.mapping(0));
        }
        messages.push(frame(Buffer.from([5, 0])), frame(Buffer.from([1])), this.update());
        socket.end(Buffer.concat(messages));
        this.retired = true;
        this.server.close();
    }

    private static mapping(id: number): Buffer {
        return frame(Buffer.from(`\x14\x00d1:md6:ut_pexi${id}eee`));
    }

    private provider_contact(): Buffer {
        const peer = Buffer.from([127, 0, 0, 1, 0, 0]);
        peer.writeUInt16BE(Number(this.provider.split(":").at(-1)), 4);
        return Buffer.concat([Buffer.from("5:added6:"), peer]);
    }

    private update(): Buffer {
        const peer = this.provider_contact().subarray(-6);
        const flag = this.transport === "utp" && this.mode !== "direct" ? 4 : 0;
        this.advertised_flags = flag;
        return frame(
            Buffer.concat([
                Buffer.from([20, this.mode === "wrong_id" ? 7 : 2]),
                Buffer.from("d5:added6:"),
                peer,
                Buffer.from("7:added.f1:"),
                Buffer.from([flag]),
                Buffer.from("7:dropped0:e"),
            ])
        );
    }

    private message(bytes: Buffer): void {
        if (bytes[0] === 6) {
            this.data_requests += 1;
        }
        if (bytes[0] !== 20) {
            return;
        }
        const [, id] = bytes;
        assert(id !== undefined && this.extensions.length < 16);
        this.extensions.push(id);
        if (id !== 0) {
            this.outgoing += 1;
            if (!bytes.includes(this.provider_contact())) {
                this.unknown_contacts += 1;
            }
            return;
        }
        const match = local_pex_pattern.exec(bytes.subarray(2).toString("latin1"));
        this.local_id = Number(match?.groups?.id ?? 0);
        const port = listen_port_pattern.exec(bytes.subarray(2).toString("latin1"));
        this.listen_port = port?.groups?.port === undefined ? null : Number(port.groups.port);
    }

    published_only_provider(): void {
        assert(this.outgoing <= (this.mode === "direct" ? 1 : 0), "UnexpectedOutgoingPex");
        assert.equal(this.unknown_contacts, 0, "UnexpectedPexContact");
    }

    healthy(): void {
        assert.equal(this.failure, undefined);
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            this.server.close();
        }
        if (this.address !== "") {
            await bounded(this.closed);
        }
        this.healthy();
    }
}

export function private_fixture(hybrid: boolean) {
    const value = fixture(hybrid);
    const info = Buffer.concat([value.info.subarray(0, -1), Buffer.from("7:privatei1ee")]);
    const start = value.torrent.indexOf(value.info);
    return Buffer.concat([
        value.torrent.subarray(0, start),
        info,
        value.torrent.subarray(start + value.info.length),
    ]);
}
