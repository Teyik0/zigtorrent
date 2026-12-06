import { createHash } from "node:crypto";
import { createServer, type Server, type Socket } from "node:net";

const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const header_bytes_max = 8192;
const message_bytes_max = 1 << 20;
const candidates_max = 32;
const sdp_line_break = /\r?\n/u;

type Peer = { socket: Socket; info_hash: string; peer_id: string; left: number };

type Announce = {
    action?: unknown;
    info_hash?: unknown;
    peer_id?: unknown;
    left?: unknown;
    event?: unknown;
    offers?: unknown;
    answer?: unknown;
    offer_id?: unknown;
    to_peer_id?: unknown;
};

function binary(text: string): string {
    let output = '"';
    for (let index = 0; index < text.length; index += 1) {
        output += `\\u${text.charCodeAt(index).toString(16).padStart(4, "0")}`;
    }
    return `${output}"`;
}

function frame(opcode: number, payload: Buffer): Buffer {
    const length = payload.length;
    const header =
        length < 126 ? Buffer.alloc(2) : length <= 0xff_ff ? Buffer.alloc(4) : Buffer.alloc(10);
    header[0] = 0x80 | opcode;
    if (length < 126) {
        header[1] = length;
    } else if (length <= 0xff_ff) {
        header[1] = 126;
        header.writeUInt16BE(length, 2);
    } else {
        header[1] = 127;
        header.writeBigUInt64BE(BigInt(length), 2);
    }
    return Buffer.concat([header, payload]);
}

type Parsed = { opcode: number; final: boolean; payload: Buffer; used: number };

function parse_frame(bytes: Buffer): Parsed | null {
    if (bytes.length < 2) {
        return null;
    }
    const first = bytes[0] ?? 0;
    const second = bytes[1] ?? 0;
    if ((second & 0x80) === 0) {
        throw new Error("RtcFixtureUnmaskedFrame");
    }
    let length = second & 0x7f;
    let offset = 2;
    if (length === 126) {
        if (bytes.length < 4) {
            return null;
        }
        length = bytes.readUInt16BE(2);
        offset = 4;
    } else if (length === 127) {
        if (bytes.length < 10) {
            return null;
        }
        length = Number(bytes.readBigUInt64BE(2));
        offset = 10;
    }
    if (length > message_bytes_max) {
        throw new Error("RtcFixtureMessageTooLarge");
    }
    if (bytes.length < offset + 4 + length) {
        return null;
    }
    const mask = bytes.subarray(offset, offset + 4);
    const payload = Buffer.from(bytes.subarray(offset + 4, offset + 4 + length));
    for (let index = 0; index < payload.length; index += 1) {
        payload[index] = (payload[index] ?? 0) ^ (mask[index % 4] ?? 0);
    }
    return {
        final: (first & 0x80) !== 0,
        opcode: first & 0x0f,
        payload,
        used: offset + 4 + length,
    };
}

export class RtcWsTracker {
    readonly server: Server;
    readonly peers = new Map<Socket, Peer>();
    announces = 0;
    offers_relayed = 0;
    answers_relayed = 0;
    readonly candidates: string[] = [];
    #rotation = 0;

    constructor() {
        this.server = createServer((socket) => this.#accept(socket));
    }

    async listen(): Promise<string> {
        await new Promise<void>((resolve) => this.server.listen(0, "127.0.0.1", resolve));
        const address = this.server.address();
        if (address === null || typeof address === "string") {
            throw new Error("RtcFixtureAddress");
        }
        return `ws://127.0.0.1:${address.port}/announce`;
    }

    async close(): Promise<void> {
        for (const socket of this.peers.keys()) {
            socket.destroy();
        }
        await new Promise<void>((resolve) => this.server.close(() => resolve()));
    }

    registered(info_hash: Buffer): number {
        const key = info_hash.toString("latin1");
        let count = 0;
        for (const peer of this.peers.values()) {
            count += peer.info_hash === key ? 1 : 0;
        }
        return count;
    }

    #accept(socket: Socket): void {
        let pending = Buffer.alloc(0);
        let upgraded = false;
        let message: Buffer[] = [];
        socket.on("error", () => socket.destroy());
        socket.on("close", () => this.peers.delete(socket));
        socket.on("data", (chunk: Buffer) => {
            pending = Buffer.concat([pending, chunk]);
            try {
                if (!upgraded) {
                    const end = pending.indexOf("\r\n\r\n");
                    if (end < 0) {
                        if (pending.length > header_bytes_max) {
                            socket.destroy();
                        }
                        return;
                    }
                    this.#upgrade(socket, pending.subarray(0, end).toString("latin1"));
                    pending = pending.subarray(end + 4);
                    upgraded = true;
                }
                for (let parsed = parse_frame(pending); parsed; parsed = parse_frame(pending)) {
                    pending = pending.subarray(parsed.used);
                    if (parsed.opcode === 8) {
                        socket.end(frame(8, parsed.payload));
                        return;
                    }
                    if (parsed.opcode === 9) {
                        socket.write(frame(10, parsed.payload));
                        continue;
                    }
                    if (parsed.opcode > 1) {
                        continue;
                    }
                    message.push(parsed.payload);
                    if (parsed.final) {
                        this.#handle(socket, Buffer.concat(message).toString("utf8"));
                        message = [];
                    }
                }
            } catch {
                socket.destroy();
            }
        });
    }

    #upgrade(socket: Socket, head: string): void {
        const line = head
            .split("\r\n")
            .find((value) => value.toLowerCase().startsWith("sec-websocket-key:"));
        if (!line) {
            throw new Error("RtcFixtureMissingKey");
        }
        const key = line.slice(line.indexOf(":") + 1).trim();
        const accept = createHash("sha1")
            .update(key + guid)
            .digest("base64");
        socket.write(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n" +
                `Connection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`
        );
    }

    #send(socket: Socket, text: string): void {
        socket.write(frame(1, Buffer.from(text, "utf8")));
    }

    #handle(socket: Socket, text: string): void {
        const value = JSON.parse(text) as Announce;
        if (value.action !== "announce") {
            return;
        }
        if (typeof value.info_hash !== "string" || typeof value.peer_id !== "string") {
            throw new Error("RtcFixtureIdentity");
        }
        this.announces += 1;
        if (value.event === "stopped") {
            this.peers.delete(socket);
            return;
        }
        const left = typeof value.left === "number" ? value.left : 1;
        const peer = { info_hash: value.info_hash, left, peer_id: value.peer_id, socket };
        this.peers.set(socket, peer);
        if (value.answer !== undefined) {
            this.#relay_answer(peer, value);
            return;
        }
        this.#respond(peer);
        if (Array.isArray(value.offers)) {
            this.#relay_offers(peer, value.offers);
        }
    }

    #respond(peer: Peer): void {
        let complete = 0;
        let incomplete = 0;
        for (const other of this.peers.values()) {
            if (other.info_hash !== peer.info_hash) {
                continue;
            }
            complete += other.left === 0 ? 1 : 0;
            incomplete += other.left === 0 ? 0 : 1;
        }
        this.#send(
            peer.socket,
            `{"action":"announce","info_hash":${binary(peer.info_hash)},"interval":120,` +
                `"complete":${complete},"incomplete":${incomplete}}`
        );
    }

    #relay_offers(peer: Peer, offers: unknown[]): void {
        const others = [...this.peers.values()].filter(
            (other) => other.info_hash === peer.info_hash && other.peer_id !== peer.peer_id
        );
        for (const [index, offer] of offers.entries()) {
            if (index >= others.length) {
                return;
            }
            const entry = offer as { offer?: unknown; offer_id?: unknown };
            const target = others[(this.#rotation + index) % others.length];
            if (!target) {
                return;
            }
            this.#forward(peer, target, {
                kind: "offer",
                offer_id: entry.offer_id,
                signal: entry.offer,
            });
            this.offers_relayed += 1;
        }
        this.#rotation += 1;
    }

    #relay_answer(peer: Peer, value: Announce): void {
        if (typeof value.to_peer_id !== "string") {
            throw new Error("RtcFixtureAnswer");
        }
        for (const other of this.peers.values()) {
            if (other.info_hash !== peer.info_hash || other.peer_id !== value.to_peer_id) {
                continue;
            }
            this.#forward(peer, other, {
                kind: "answer",
                offer_id: value.offer_id,
                signal: value.answer,
            });
            this.answers_relayed += 1;
            return;
        }
    }

    #forward(
        from: Peer,
        to: Peer,
        message: { kind: "offer" | "answer"; offer_id: unknown; signal: unknown }
    ): void {
        this.#record_candidates(message.kind, message.signal);
        this.#send(
            to.socket,
            `{"action":"announce","info_hash":${binary(from.info_hash)},` +
                `"peer_id":${binary(from.peer_id)},"offer_id":${JSON.stringify(message.offer_id)},` +
                `"${message.kind}":${JSON.stringify(message.signal)}}`
        );
    }

    #record_candidates(kind: string, signal: unknown): void {
        const sdp = (signal as { sdp?: unknown } | null)?.sdp;
        if (typeof sdp !== "string") {
            return;
        }
        for (const line of sdp.split(sdp_line_break)) {
            if (line.startsWith("a=candidate") && this.candidates.length < candidates_max) {
                this.candidates.push(`${kind} ${line}`);
            }
        }
    }
}
