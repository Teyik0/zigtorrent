import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo, type Socket } from "node:dgram";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { bounded } from "./v2_peer_fixture";

const turnserver = resolve("docs/verification/browser-turn/turnserver");

export class GatherProxy {
    readonly front: Socket;
    readonly back: Socket;
    readonly child: ChildProcess;
    readonly closed: Promise<void>;
    readonly packets: { direction: string; source: string; hex: string }[] = [];
    readonly output: string;
    private native: RemoteInfo | undefined;
    private browser: RemoteInfo | undefined;
    private stdout = "";
    private stderr = "";
    private packet_bytes = 0;
    private error: unknown;
    private requests = 0;
    private stopping: Promise<void> | undefined;
    private stop_error: unknown;
    private dropped: boolean;
    private readonly loss: boolean;

    constructor(front: Socket, back: Socket, server_port: number, output: string, loss: boolean) {
        this.loss = loss;
        this.dropped = false;
        this.front = front;
        this.back = back;
        this.output = output;
        const host = back.address().address;
        this.child = spawn(
            turnserver,
            [
                "-n",
                `--listening-ip=${host}`,
                `--relay-ip=${host}`,
                `--listening-port=${server_port}`,
                "--relay-threads=1",
                "--stun-only",
                "--no-auth",
                "--fingerprint",
                "--no-cli",
                "--no-tls",
                "--no-dtls",
                "--no-tcp",
                "--no-tcp-relay",
                `--pidfile=${output}/coturn.pid`,
                "--log-file=stdout",
                "--simple-log",
            ],
            { stdio: ["ignore", "pipe", "pipe"] }
        );
        this.closed = new Promise((accept, reject) => {
            this.child.once("error", reject);
            this.child.once("close", () => accept());
        });
        this.closed.catch(() => undefined);
        this.child.stdout?.on("data", (value: Buffer) => {
            this.stdout += value.toString();
        });
        this.child.stderr?.on("data", (value: Buffer) => {
            this.stderr += value.toString();
        });
        front.on("message", (bytes, remote) => {
            try {
                this.capture("native", bytes, remote);
                this.native = remote;
                if (is_binding(bytes)) {
                    this.requests += 1;
                    if (loss && this.requests === 1) {
                        this.dropped = true;
                        return;
                    }
                    back.send(bytes, server_port, host);
                } else {
                    assert(this.browser, "ProxyBrowserUnknown");
                    back.send(bytes, this.browser.port, this.browser.address);
                }
            } catch (error) {
                this.error ??= error;
            }
        });
        back.on("message", (bytes, remote) => {
            try {
                const reference = remote.port === server_port && remote.address === host;
                this.capture(reference ? "server" : "browser", bytes, remote);
                if (!reference) {
                    if (this.browser) {
                        assert.equal(remote.port, this.browser.port);
                    }
                    this.browser = remote;
                }
                assert(this.native, "ProxyNativeUnknown");
                front.send(bytes, this.native.port, this.native.address);
            } catch (error) {
                this.error ??= error;
            }
        });
        for (const socket of [front, back]) {
            socket.on("error", (error) => {
                this.error ??= error;
            });
        }
    }

    static async start(family: string, output: string, loss: boolean): Promise<GatherProxy> {
        await mkdir(output, { recursive: false });
        const host = family === "ip6" ? "::1" : "127.0.0.1";
        const front = await bind(family, host);
        const back = await bind(family, host);
        const reservation = await bind(family, host);
        const { port } = reservation.address();
        await new Promise<void>((accept) => reservation.close(() => accept()));
        return new GatherProxy(front, back, port, output, loss);
    }

    endpoint(which: "front" | "back"): string {
        const { address, port } = this[which].address();
        return address.includes(":") ? `[${address}]:${port}` : `${address}:${port}`;
    }

    private capture(direction: string, bytes: Buffer, remote: RemoteInfo): void {
        this.packet_bytes += bytes.length;
        assert(this.packets.length < 8192 && this.packet_bytes <= 4_194_304, "ProxyPacketLimit");
        assert(this.stdout.length + this.stderr.length < 1_048_576, "ProxyLogLimit");
        this.packets.push({
            direction,
            hex: bytes.toString("hex"),
            source: `${remote.address}:${remote.port}`,
        });
    }

    verify(events: { event: string; [name: string]: unknown }[], pair: unknown): void {
        assert.equal(this.error, undefined);
        const gathered = events.find((event) => event.event === "gathered");
        const nominated = events.find((event) => event.event === "nominated");
        assert.equal(gathered?.mapped, this.endpoint("back"));
        assert.equal(gathered?.local_candidates, 2);
        assert.equal(nominated?.local, this.endpoint("back"));
        assert.equal(nominated?.remote, this.endpoint("front"));
        assert.equal(nominated?.local_kind, "server_reflexive");
        const selected = pair as {
            remote_address: string;
            remote_port: number;
            remote_type: string;
        };
        assert.equal(selected.remote_type, "srflx");
        assert.equal(selected.remote_address, this.back.address().address);
        assert.equal(selected.remote_port, this.back.address().port);
        const requests = this.packets.filter(
            (item) => item.direction === "native" && is_binding(Buffer.from(item.hex, "hex"))
        );
        assert(requests.length > 0);
        assert(!this.loss || (this.dropped && requests.length > 1));
        assert(requests.every((item) => item.hex === requests[0]?.hex));
        assert(this.packets.some((item) => item.direction === "server"));
        assert(this.packets.some((item) => item.direction === "browser"));
    }

    stop(): Promise<void> {
        this.stopping ??= this.finish();
        return this.stopping;
    }

    private async finish(): Promise<void> {
        try {
            this.front.close();
            this.back.close();
            this.child.kill("SIGTERM");
            await bounded(this.closed, 5000);
        } catch (error) {
            this.stop_error = error;
            this.child.kill("SIGKILL");
            await bounded(this.closed, 3000).catch(() => undefined);
        }
        await writeFile(`${this.output}/coturn.stdout.log`, this.stdout);
        await writeFile(`${this.output}/coturn.stderr.log`, this.stderr);
        await writeFile(`${this.output}/captures.json`, JSON.stringify(this.packets, null, 2));
        await writeFile(
            `${this.output}/reference.json`,
            JSON.stringify(
                {
                    dropped: this.dropped,
                    error: this.error ? String(this.error) : null,
                    requests: this.requests,
                    sha256: createHash("sha256")
                        .update(await readFile(turnserver))
                        .digest("hex"),
                    stop_error: this.stop_error ? String(this.stop_error) : null,
                },
                null,
                2
            )
        );
        assert.equal(this.stop_error, undefined, "GatherProxyShutdownFailure");
    }
}

async function bind(family: string, host: string): Promise<Socket> {
    const socket = createSocket(family === "ip6" ? "udp6" : "udp4");
    await new Promise<void>((accept, reject) => {
        socket.once("error", reject);
        socket.bind(0, host, () => accept());
    });
    return socket;
}

function is_binding(bytes: Buffer): boolean {
    if (bytes.length < 20 || bytes.readUInt16BE(0) !== 1) {
        return false;
    }
    for (let offset = 20; offset + 4 <= bytes.length; ) {
        if (bytes.readUInt16BE(offset) === 6) {
            return false;
        }
        offset += 4 + Math.ceil(bytes.readUInt16BE(offset + 2) / 4) * 4;
    }
    return true;
}
