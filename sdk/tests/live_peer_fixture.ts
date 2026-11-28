import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { fixture, names } from "./v2_file_policy_fixture.ts";

export type Format = "v1" | "v2" | "hybrid";

export class SilentPeer {
    readonly sockets = new Set<Socket>();
    readonly tcp = createServer((socket) => {
        assert(this.sockets.size < 4);
        this.sockets.add(socket);
        socket.on("error", () => undefined);
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("data", () => {
            this.received += 1;
        });
    });
    readonly udp = createSocket("udp4");
    received = 0;
    address = "";
    transport: "tcp" | "utp";

    constructor(transport: "tcp" | "utp") {
        this.transport = transport;
        this.udp.on("message", () => {
            this.received += 1;
        });
    }

    async listen(): Promise<void> {
        if (this.transport === "tcp") {
            await new Promise<void>((ready) => this.tcp.listen(0, "127.0.0.1", ready));
            const address = this.tcp.address();
            assert(address && typeof address === "object");
            this.address = `127.0.0.1:${address.port}`;
        } else {
            await new Promise<void>((ready) => this.udp.bind(0, "127.0.0.1", ready));
            this.address = `127.0.0.1:${this.udp.address().port}`;
        }
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.transport === "tcp") {
            await new Promise<void>((closed) => this.tcp.close(() => closed()));
        } else {
            await new Promise<void>((closed) => this.udp.close(closed));
        }
    }
}

export async function payload(directory: string, format: Format) {
    if (format === "v1") {
        const bytes = Buffer.from("live-peer-admission-payload");
        const info = Buffer.concat([
            Buffer.from(`d6:lengthi${bytes.length}e4:name1:x12:piece lengthi32768e6:pieces20:`),
            createHash("sha1").update(bytes).digest(),
            Buffer.from("e"),
        ]);
        const source_path = join(directory, "source");
        await writeFile(source_path, bytes);
        return {
            data: [bytes],
            paths: [""],
            source_path,
            topic: `xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`,
            torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
        };
    }
    const value = fixture(format === "hybrid");
    const source_path = join(directory, "source");
    await mkdir(join(source_path, "nested"), { recursive: true });
    for (const [index, name] of names.entries()) {
        await writeFile(join(source_path, name), value.data[index] ?? Buffer.alloc(0));
    }
    return {
        data: [...value.data, Buffer.alloc(0)],
        paths: names,
        source_path,
        topic: `xt=urn:btmh:1220${value.hash.toString("hex")}`,
        torrent: value.torrent,
    };
}
