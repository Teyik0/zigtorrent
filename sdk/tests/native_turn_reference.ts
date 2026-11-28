import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo, type Socket } from "node:dgram";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { bounded } from "./v2_peer_fixture";

const binary = resolve("docs/verification/browser-turn/turnserver");
export class TurnReference {
    readonly username = "zt-user";
    readonly password = "local-fixture-only";
    readonly front: Socket;
    readonly back: Socket;
    readonly output: string;
    readonly child: ChildProcess;
    readonly exited: Promise<void>;
    readonly packets: { direction: string; hex: string; source: string }[] = [];
    private bytes = 0;
    private stdout = "";
    private stderr = "";
    private error: unknown;
    private native: RemoteInfo | undefined;
    private dropped: boolean;
    private stopping: Promise<void> | undefined;

    constructor(front: Socket, back: Socket, port: number, output: string, mode: string) {
        this.front = front;
        this.back = back;
        this.output = output;
        this.dropped = mode !== "loss";
        const host = back.address().address;
        this.child = start_server({ host, mode, output, port });
        this.exited = new Promise((accept, reject) => {
            this.child.once("error", reject);
            this.child.once("close", () => accept());
        });
        this.exited.catch(() => undefined);
        this.child.stdout?.on("data", (bytes: Buffer) => {
            this.stdout += bytes.toString();
        });
        this.child.stderr?.on("data", (bytes: Buffer) => {
            this.stderr += bytes.toString();
        });
        this.bind_proxy(host, port);
    }

    private bind_proxy(host: string, port: number): void {
        const { front, back } = this;
        front.on("message", (bytes, peer) => {
            try {
                this.record("native", bytes, peer);
                this.native = peer;
                if (!this.dropped) {
                    this.dropped = true;
                    return;
                }
                back.send(bytes, port, host);
            } catch (error) {
                this.error ??= error;
            }
        });
        back.on("message", (bytes, peer) => {
            try {
                this.record("server", bytes, peer);
                assert(this.native && peer.port === port && peer.address === host);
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

    static async start(family: string, output: string, mode: string): Promise<TurnReference> {
        await mkdir(output, { recursive: false });
        const host = family === "ip6" ? "::1" : "127.0.0.1";
        const front = await bind(host);
        const back = await bind(host);
        const reserved = await bind(host);
        const { port } = reserved.address();
        await new Promise<void>((accept) => reserved.close(() => accept()));
        return new TurnReference(front, back, port, output, mode);
    }

    endpoint(): string {
        const { address, port } = this.front.address();
        return literal(address, port);
    }

    peer_endpoint(): string {
        return literal(this.front.address().address, 1);
    }

    verify(
        events: { event: string; [name: string]: unknown }[],
        pair: unknown,
        cancel: boolean
    ): void {
        assert.equal(this.error, undefined);
        const ready = events.find((event) => event.event === "turn-ready");
        const selected = events.find((event) => event.event === "nominated");
        const closed = events.find((event) => event.event === "turn-closed");
        assert(ready && selected && closed);
        assert.equal(ready.mapped, literal(this.back.address().address, this.back.address().port));
        assert.equal(selected.local_kind, "relay");
        assert.equal(selected.local, ready.relayed);
        assert.notEqual(selected.remote, this.endpoint());
        if (pair) {
            const browser = pair as {
                remote_type: string;
                remote_address: string;
                remote_port: number;
            };
            assert.equal(browser.remote_type, "relay");
            assert.equal(browser.remote_address, this.back.address().address);
            assert.equal(literal(browser.remote_address, browser.remote_port), ready.relayed);
        } else {
            assert(!events.some((event) => event.event === "dtls-connected"));
            assert(!events.some((event) => event.event === "data-acked"));
        }
        assert.equal(closed.state, "closed");
        assert.equal(closed.keys_cleared, true);
        assert(Number(closed.data_sent) > 0 && Number(closed.data_received) > 0);
        if (!cancel) {
            assert(Number(closed.refreshes) > 0);
        }
    }

    private record(direction: string, bytes: Buffer, peer: RemoteInfo): void {
        this.bytes += bytes.length;
        assert(this.packets.length < 8192 && this.bytes <= 4_194_304);
        assert(this.stdout.length + this.stderr.length < 1_048_576);
        this.packets.push({
            direction,
            hex: bytes.toString("hex"),
            source: literal(peer.address, peer.port),
        });
    }

    stop(): Promise<void> {
        this.stopping ??= this.finish();
        return this.stopping;
    }

    private async finish(): Promise<void> {
        this.front.close();
        this.back.close();
        this.child.kill("SIGTERM");
        let cleanup_error: unknown;
        try {
            await bounded(this.exited, 10_000);
        } catch (error) {
            cleanup_error = error;
            this.child.kill("SIGKILL");
            await bounded(this.exited, 3000).catch(() => undefined);
        }
        await writeFile(`${this.output}/coturn.stdout.log`, this.stdout);
        await writeFile(`${this.output}/coturn.stderr.log`, this.stderr);
        await writeFile(`${this.output}/captures.json`, JSON.stringify(this.packets, null, 2));
        await writeFile(
            `${this.output}/reference.json`,
            JSON.stringify(
                {
                    cleanup_error: cleanup_error ? String(cleanup_error) : null,
                    error: this.error ? String(this.error) : null,
                    sha256: createHash("sha256")
                        .update(await readFile(binary))
                        .digest("hex"),
                },
                null,
                2
            )
        );
        assert.equal(cleanup_error, undefined, "TurnReferenceShutdownFailure");
    }
}

function start_server(options: {
    host: string;
    port: number;
    output: string;
    mode: string;
}): ChildProcess {
    const { host, port, output, mode } = options;
    return spawn(
        binary,
        [
            "-n",
            `--listening-ip=${host}`,
            `--relay-ip=${host}`,
            `--listening-port=${port}`,
            "--relay-threads=1",
            "--lt-cred-mech",
            "--realm=zigtorrent.test",
            "--user=zt-user:local-fixture-only",
            "--fingerprint",
            "--no-cli",
            "--no-tls",
            "--no-dtls",
            "--no-tcp",
            "--no-tcp-relay",
            "--allow-loopback-peers",
            "--no-multicast-peers",
            "--max-allocate-lifetime=8",
            "--min-port=51200",
            "--max-port=51263",
            "--user-quota=4",
            "--total-quota=8",
            `--pidfile=${output}/coturn.pid`,
            "--log-file=stdout",
            "--simple-log",
            ...(mode === "permission" ? [`--denied-peer-ip=${host}`] : []),
        ],
        { stdio: ["ignore", "pipe", "pipe"] }
    );
}

async function bind(host: string): Promise<Socket> {
    const socket = createSocket(host.includes(":") ? "udp6" : "udp4");
    await new Promise<void>((accept, reject) => {
        socket.once("error", reject);
        socket.bind(0, host, () => accept());
    });
    return socket;
}

function literal(host: string, port: number): string {
    return host.includes(":") ? `[${host}]:${port}` : `${host}:${port}`;
}
