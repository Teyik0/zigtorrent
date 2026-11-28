import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { bounded } from "./v2_peer_fixture.ts";

const source_hashes = {
    "lib/common.js": "14271749d935144029e204d4412ced7ddaca286432bab7a046a9851d4afaa7dc",
    "lib/server/parse-websocket.js":
        "7b0caaec758cb9b454079e5e0fbe7616213d04a49c8a35caeca857869e3ca27e",
    "lib/server/swarm.js": "4fed09c837e1acbbb988b4cd442ef57987b7a6cec79a873ac2f3bbabadd62b88",
    "server.js": "011de1811a1d4136781e297b9bf92eeddc9fdcf2b1b75b7aed236584e2b83522",
};
export type Announce = {
    peer_id: string;
    info_hash: string;
    event: string;
    downloaded: number;
    uploaded: number;
    left: number;
    offers: number;
    answer: boolean;
};
type Socket = {
    on(name: string, callback: (data: Buffer) => void): void;
    terminate(): void;
    send(message: string): void;
};
type Tracker = {
    ws: { on(name: string, callback: (socket: Socket) => void): void; address(): { port: number } };
    on(name: string, callback: (error: Error) => void): void;
    listen(port: number, address: string, callback: () => void): void;
    close(callback: () => void): void;
};

async function serve(directory: string, hostile: boolean): Promise<void> {
    const module_path = `${directory}/server.js`;
    const { default: Server } = (await import(module_path)) as {
        default: new (options: object) => Tracker;
    };
    const tracker = new Server({ http: false, interval: 5000, stats: false, udp: false, ws: true });
    const sockets = new Set<Socket>();
    tracker.on("error", (error) => {
        throw error;
    });
    tracker.ws.on("connection", (socket) => {
        assert(sockets.size < 8);
        sockets.add(socket);
        socket.on("close", () => sockets.delete(socket));
        socket.on("message", (bytes) => {
            record(bytes);
            if (hostile) {
                inject(socket, bytes);
            }
        });
    });
    process.stdin.once("data", () => {
        for (const socket of sockets) {
            socket.terminate();
        }
        tracker.close(() => process.stdout.write(`${JSON.stringify({ closed: true })}\n`));
        process.stdin.pause();
    });
    tracker.listen(0, "127.0.0.1", () => {
        process.stdout.write(
            `${JSON.stringify({ url: `ws://127.0.0.1:${tracker.ws.address().port}` })}\n`
        );
    });
}

function record(bytes: Buffer): void {
    assert(bytes.length <= 65_536);
    const value = JSON.parse(bytes.toString()) as Record<string, unknown>;
    assert(value.action === "announce");
    assert(typeof value.peer_id === "string" && value.peer_id.length === 20);
    assert(typeof value.info_hash === "string" && value.info_hash.length === 20);
    const entry: Announce = {
        answer: !!value.answer,
        downloaded: Number(value.downloaded ?? 0),
        event: typeof value.event === "string" ? value.event : "update",
        info_hash: Buffer.from(value.info_hash, "latin1").toString("hex"),
        left: Number(value.left ?? 0),
        offers: Array.isArray(value.offers) ? value.offers.length : 0,
        peer_id: Buffer.from(value.peer_id, "latin1").toString("hex"),
        uploaded: Number(value.uploaded ?? 0),
    };
    process.stdout.write(`${JSON.stringify({ announce: entry })}\n`);
}

function inject(socket: Socket, bytes: Buffer): void {
    const value = JSON.parse(bytes.toString()) as {
        event?: string;
        offers?: { offer_id: string }[];
        info_hash: string;
        peer_id: string;
    };
    if (value.event !== "started" || value.offers?.length !== 1) {
        return;
    }
    const base = {
        action: "announce",
        answer: { sdp: "invalid-sdp", type: "answer" },
        info_hash: value.info_hash,
        offer_id: value.offers[0]?.offer_id,
        peer_id: "Q".repeat(20),
    };
    for (const packet of [
        { ...base, info_hash: "X".repeat(20) },
        { ...base, peer_id: value.peer_id },
        { ...base, offer_id: "Z".repeat(20) },
        {
            action: "announce",
            info_hash: value.info_hash,
            offer: { sdp: "v=0\r\n", type: "offer" },
            offer_id: "Y".repeat(20),
            peer_id: "R".repeat(20),
        },
    ]) {
        socket.send(JSON.stringify(packet));
    }
}

export class Reference {
    readonly child: ChildProcess;
    readonly closed: Promise<number | null>;
    readonly records: Announce[] = [];
    readonly ready = Promise.withResolvers<string>();
    readonly stopped = Promise.withResolvers<void>();
    pending = "";
    stderr = "";
    failure: Error | undefined;
    url = "";

    constructor(directory: string, hostile: boolean) {
        this.child = spawn(
            "node",
            [import.meta.filename, `--serve=${directory}`, ...(hostile ? ["--hostile"] : [])],
            {
                stdio: ["pipe", "pipe", "pipe"],
            }
        );
        this.closed = new Promise((resolve_closed, reject) => {
            this.child.once("error", reject);
            this.child.once("close", resolve_closed);
        });
        this.child.stdout?.on("data", (bytes: Buffer) => this.receive(bytes));
        this.child.stderr?.on("data", (bytes: Buffer) => {
            this.stderr += bytes.toString();
            if (this.stderr.length > 65_536) {
                this.failure = new Error("ReferenceOutputTooLarge");
                this.child.kill("SIGKILL");
            }
        });
    }

    static async start(directory: string, hostile = false): Promise<Reference> {
        const manifest = JSON.parse(await readFile(`${directory}/package.json`, "utf8")) as {
            name: string;
            version: string;
        };
        assert.equal(manifest.name, "bittorrent-tracker");
        assert.equal(manifest.version, "11.2.3");
        for (const [name, hash] of Object.entries(source_hashes)) {
            const source = await readFile(`${directory}/${name}`);
            assert.equal(createHash("sha256").update(source).digest("hex"), hash, name);
        }
        const reference = new Reference(resolve(directory), hostile);
        try {
            reference.url = await bounded(reference.ready.promise, 5000);
            return reference;
        } catch (error) {
            await reference.close();
            throw error;
        }
    }

    receive(bytes: Buffer): void {
        this.pending += bytes.toString();
        assert(this.pending.length <= 131_072);
        let end = this.pending.indexOf("\n");
        while (end !== -1) {
            const value = JSON.parse(this.pending.slice(0, end)) as {
                url?: string;
                announce?: Announce;
                closed?: boolean;
            };
            this.pending = this.pending.slice(end + 1);
            if (value.url) {
                this.ready.resolve(value.url);
            }
            if (value.announce) {
                assert(this.records.length < 256);
                this.records.push(value.announce);
            }
            if (value.closed) {
                this.stopped.resolve();
            }
            end = this.pending.indexOf("\n");
        }
    }

    async close(): Promise<void> {
        if (this.child.exitCode !== null || this.child.signalCode !== null) {
            return;
        }
        this.child.stdin?.end("close\n");
        try {
            await bounded(this.closed, 3000);
        } catch {
            this.child.kill("SIGKILL");
            await bounded(this.closed, 3000);
        }
        assert(!this.failure, String(this.failure));
    }
}

const serve_path = process.argv.find((value) => value.startsWith("--serve="))?.slice(8);
if (serve_path) {
    await serve(serve_path, process.argv.includes("--hostile"));
}
