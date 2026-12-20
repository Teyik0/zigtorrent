import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { bounded } from "./v2_peer_fixture.ts";

export class SilentPeer {
    readonly sockets = new Set<Socket>();
    readonly received = Promise.withResolvers<void>();
    readonly server = createServer((socket) => this.accept(socket));
    readonly hash: Buffer;
    failure: unknown = null;
    address = "";
    handshake = Buffer.alloc(0);
    connections = 0;

    constructor(hash: Buffer) {
        this.hash = hash;
    }
    async listen(): Promise<void> {
        await bounded(
            new Promise<void>((resolve, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", resolve);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }
    private accept(socket: Socket): void {
        try {
            assert.equal(++this.connections, 1);
        } catch (cause) {
            this.failure = cause;
            socket.destroy();
            return;
        }
        this.sockets.add(socket);
        socket.setNoDelay(true);
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failure ??= error;
            }
        });
        socket.on("data", (bytes: Buffer) => {
            try {
                assert(this.handshake.length + bytes.length <= 68, "UnexpectedClientWireData");
                this.handshake = Buffer.concat([this.handshake, bytes]);
                if (this.handshake.length !== 68) {
                    return;
                }
                assert.equal(this.handshake.subarray(0, 20).toString(), "\x13BitTorrent protocol");
                assert.deepEqual(this.handshake.subarray(28, 48), this.hash.subarray(0, 20));
                this.received.resolve();
            } catch (cause) {
                this.failure ??= cause;
                socket.destroy();
            }
        });
    }
    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await bounded(new Promise<void>((resolve) => this.server.close(() => resolve())));
        }
    }
}
export async function metadata_fixture(): Promise<string> {
    const directory = await mkdtemp(join(tmpdir(), "zt-long-timeout-v2-"));
    const script = fileURLToPath(new URL("./v2_peer.ts", import.meta.url));
    const child = spawn("node", [script, "fixture"], {
        cwd: directory,
        stdio: ["ignore", "ignore", "pipe"],
    });
    let stderr = "";
    child.stderr?.on("data", (bytes: Buffer) => {
        stderr += bytes.toString();
        assert(stderr.length <= 65_536);
    });
    const closed = new Promise<number | null>((resolve, reject) => {
        child.once("error", reject);
        child.once("close", resolve);
    });
    try {
        assert.equal(await bounded(closed), 0, stderr);
        return directory;
    } catch (cause) {
        if (child.exitCode === null && child.signalCode === null) {
            child.kill("SIGKILL");
        }
        await bounded(closed, 1500).catch(() => undefined);
        await rm(directory, { force: true, recursive: true });
        throw cause;
    }
}
