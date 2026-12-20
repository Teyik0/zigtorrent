import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type Socket } from "node:dgram";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_utp_fixture.ts";

export { until } from "./auto_seed_fixture.ts";
export { bounded } from "./v2_peer_fixture.ts";
export { observe, Process } from "./v2_utp_fixture.ts";

const address_pattern = /^\[(?<host>[0-9a-f:]+)\]:(?<port>\d+)$/u;
export const v1_data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const hashes = Buffer.concat([
    createHash("sha1").update(v1_data.subarray(0, 32_768)).digest(),
    createHash("sha1").update(v1_data.subarray(32_768)).digest(),
]);
const info = Buffer.concat([
    Buffer.from("d6:lengthi40001e4:name4:data12:piece lengthi32768e6:pieces40:"),
    hashes,
    Buffer.from("e"),
]);
export const v1_hash = createHash("sha1").update(info).digest("hex");
export type Topic = "btmh" | "dual" | "btih";
export type Content = {
    directory: string;
    source_path: string;
    name: string;
    torrent: Uint8Array;
    hash: string;
    hash_v1?: string;
    v2: boolean;
    files: readonly { name: string; bytes: Buffer }[];
    length_bytes: bigint;
};

export async function content(v2: boolean, hybrid = false): Promise<Content> {
    if (!v2) {
        const directory = await mkdtemp(join(tmpdir(), "zt-ipv6-v1-"));
        const result: Content = {
            directory,
            files: [{ bytes: v1_data, name: "" }],
            hash: v1_hash,
            length_bytes: 40_001n,
            name: "data",
            source_path: join(directory, "data"),
            torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
            v2: false,
        };
        await restore(result);
        return result;
    }
    const value = await fixture(hybrid);
    const files = await Promise.all(
        ["a", "nested/c", "nested/empty"].map(async (name) => {
            const bytes = await readFile(join(value.directory, "expected", name));
            assert(bytes.length <= 65_536);
            return { bytes, name };
        })
    );
    return {
        ...value,
        files,
        length_bytes: 72_770n,
        source_path: join(value.directory, "expected"),
        v2: true,
    };
}

export async function restore(value: Content): Promise<void> {
    if (value.v2) {
        await mkdir(join(value.source_path, "nested"), { recursive: true });
    }
    for (const file of value.files) {
        await writeFile(
            value.v2 ? join(value.source_path, file.name) : value.source_path,
            file.bytes
        );
    }
}

export async function exact(value: Content, output: string): Promise<void> {
    for (const file of value.files) {
        assert.deepEqual(await readFile(value.v2 ? join(output, file.name) : output), file.bytes);
    }
    if (value.v2) {
        await assert.rejects(readFile(join(output, ".pad")), { code: "ENOENT" });
    }
}

export function port(address: string): number {
    const match = address_pattern.exec(address);
    assert(match?.groups?.port, address);
    const result = Number(match.groups.port);
    assert(result > 0 && result <= 65_535);
    return result;
}

export function peer(snapshot: TransferSnapshot): string {
    assert(snapshot.bound_address);
    return `[::1]:${port(snapshot.bound_address)}`;
}

export function magnet(value: Content, address: string, topic?: Topic): string {
    const mode = topic ?? (value.v2 ? "btmh" : "btih");
    const hash = value.v2 ? value.hash_v1 : value.hash;
    if (mode === "btih") {
        assert(hash);
        return `magnet:?xt=urn:btih:${hash}&x.pe=${encodeURIComponent(address)}`;
    }
    const extra = mode === "dual" ? `&xt=urn:btih:${value.hash_v1}` : "";
    return `magnet:?xt=urn:btmh:1220${value.hash}${extra}&x.pe=${encodeURIComponent(address)}`;
}

export function listening(engine: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        () => engine.snapshot(handle).then(unwrap),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "SeedFailed");
            return value.listening && value.phase === "seeding";
        }
    );
}

export async function seed(engine: Engine, value: Content, wildcard = false): Promise<number> {
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            listen_address: wildcard ? "[::]:0" : "[::1]:0",
            source_path: value.source_path,
            torrent: value.torrent,
            transport: "utp",
        })
    );
    await listening(engine, handle);
    return handle;
}

export async function rebind(address: string): Promise<void> {
    const socket = createSocket({ ipv6Only: true, type: "udp6" });
    try {
        await new Promise<void>((ready, reject) => {
            socket.once("error", reject);
            socket.bind({ address: "::1", port: port(address) }, ready);
        });
    } finally {
        await new Promise<void>((closed) => socket.close(closed));
    }
}

export async function bind(socket: Socket): Promise<number> {
    await new Promise<void>((ready, reject) => {
        socket.once("error", reject);
        socket.bind({ address: "::1", port: 0 }, ready);
    });
    return socket.address().port;
}

type Flow = { socket: Socket; client_port: number; bytes: number; receive_id: number };
type Queued = { bytes: Buffer; port: number };

export class Relay {
    readonly socket = createSocket({ ipv6Only: true, type: "udp6" });
    readonly flows: Flow[] = [];
    readonly queue: Queued[] = [];
    readonly failures: unknown[] = [];
    port = Number(0);
    packets = 0;
    blocked = Boolean(false);
    gate = Boolean(true);

    async start(upstream: number): Promise<void> {
        this.port = await bind(this.socket);
        report_socket_errors(this.socket, (error) => this.fail(error));
        for (let index = 0; index < 4; index += 1) {
            const flow = {
                bytes: 0,
                client_port: 0,
                receive_id: 0,
                socket: createSocket({ ipv6Only: true, type: "udp6" }),
            };
            this.flows.push(flow);
            await bind(flow.socket);
            flow.socket.on("error", (error) => this.fail(error));
            flow.socket.on("message", (bytes) => this.receive(flow, bytes));
        }
        this.socket.on("message", (bytes, remote) => {
            if (!this.admit(bytes)) {
                return;
            }
            const flow =
                this.flows.find((value) => value.client_port === remote.port) ??
                this.flows.find((value) => value.client_port === 0);
            if (!flow) {
                this.fail(new Error("RelayFlowCapacity"));
                return;
            }
            flow.client_port = remote.port;
            if (bytes.length >= 20 && bytes[0] === 0x41) {
                flow.receive_id = (bytes.readUInt16BE(2) + 1) % 65_536;
            }
            flow.socket.send(bytes, upstream, "::1");
        });
    }

    private fail(error: unknown): void {
        if (this.failures.length === 0) {
            this.failures.push(error);
        }
    }

    private admit(bytes: Buffer): boolean {
        this.packets += 1;
        if (bytes.length > 1500 || this.packets > 32_768) {
            this.fail(new Error("RelayPacketCapacity"));
            return false;
        }
        return true;
    }

    private receive(flow: Flow, bytes: Buffer): void {
        if (!this.admit(bytes)) {
            return;
        }
        if (bytes[0] === 1) {
            flow.bytes += bytes.length - 20;
            if (this.gate && flow.bytes > 1000) {
                this.blocked = true;
                if (this.queue.length === 64) {
                    this.fail(new Error("RelayQueueCapacity"));
                    return;
                }
                this.queue.push({ bytes, port: flow.client_port });
                return;
            }
        }
        this.socket.send(bytes, flow.client_port, "::1");
    }

    async poison(upstream: number): Promise<void> {
        const flow = this.flows.find((value) => value.bytes > 1000);
        assert(flow);
        const attacker = createSocket({ ipv6Only: true, type: "udp6" });
        try {
            await bind(attacker);
            const reset = Buffer.alloc(20);
            reset[0] = 0x31;
            reset.writeUInt16BE(flow.receive_id, 2);
            await new Promise<void>((sent, reject) =>
                attacker.send(reset, upstream, "::1", (error) => (error ? reject(error) : sent()))
            );
            reset.writeUInt16BE((flow.receive_id + 32_768) % 65_536, 2);
            await new Promise<void>((sent, reject) =>
                flow.socket.send(reset, upstream, "::1", (error) =>
                    error ? reject(error) : sent()
                )
            );
        } finally {
            await new Promise<void>((closed) => attacker.close(closed));
        }
    }

    release(): void {
        this.gate = false;
        for (const packet of this.queue) {
            this.socket.send(packet.bytes, packet.port, "::1");
        }
        this.queue.length = 0;
    }

    async close(): Promise<void> {
        await Promise.all(
            [this.socket, ...this.flows.map((flow) => flow.socket)].map(
                (socket) => new Promise<void>((closed) => socket.close(closed))
            )
        );
        assert.deepEqual(this.failures, []);
    }
}

export class Discovery {
    readonly socket = createSocket({ ipv6Only: true, type: "udp6" });
    readonly failures: unknown[] = [];
    packets = 0;
    port = Number(0);
    queries = 0;

    async start(mode: "tracker" | "dht", hash: string, source_port: number): Promise<void> {
        this.port = await bind(this.socket);
        this.socket.on("error", (error) => this.fail(error));
        this.socket.on("message", (bytes, remote) => {
            try {
                this.packets += 1;
                assert(this.packets <= 64 && bytes.length <= 1024);
                const peer_bytes = Buffer.alloc(18);
                peer_bytes[15] = 1;
                peer_bytes.writeUInt16BE(source_port, 16);
                const response =
                    mode === "tracker"
                        ? this.tracker(bytes, hash, peer_bytes)
                        : this.dht(bytes, hash, peer_bytes);
                this.socket.send(response, remote.port, remote.address);
            } catch (error) {
                this.fail(error);
            }
        });
    }

    private fail(error: unknown): void {
        if (this.failures.length === 0) {
            this.failures.push(error);
        }
    }

    private tracker(bytes: Buffer, hash: string, peer_bytes: Buffer): Buffer {
        assert(bytes.length >= 16);
        const action = bytes.readUInt32BE(8);
        const transaction = bytes.readUInt32BE(12);
        if (action === 0) {
            assert.equal(bytes.length, 16);
            assert.equal(bytes.readBigUInt64BE(0), 0x417_2710_1980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(10021n, 8);
            return response;
        }
        assert.equal(action, 1);
        assert.equal(bytes.length, 110);
        assert.equal(bytes.readBigUInt64BE(0), 10021n);
        assert.deepEqual(bytes.subarray(16, 36), Buffer.from(hash, "hex"));
        assert(bytes.readUInt16BE(96) > 0);
        assert.deepEqual(
            bytes.subarray(98),
            Buffer.concat([Buffer.from([2, 9]), Buffer.from("/announce"), Buffer.from([0])])
        );
        this.queries += 1;
        const response = Buffer.alloc(20 + peer_bytes.length);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(60, 8);
        peer_bytes.copy(response, 20);
        return response;
    }

    private dht(bytes: Buffer, hash: string, peer_bytes: Buffer): Buffer {
        assert(bytes.includes(Buffer.from("1:q9:get_peers")));
        assert(
            bytes.includes(Buffer.concat([Buffer.from("9:info_hash20:"), Buffer.from(hash, "hex")]))
        );
        const index = bytes.lastIndexOf(Buffer.from("1:t4:"));
        assert(index >= 0 && index + 9 <= bytes.length);
        this.queries += 1;
        return Buffer.concat([
            Buffer.from("d1:rd2:id20:"),
            Buffer.alloc(20, 0x37),
            Buffer.from("6:nodes60:5:token1:t6:valuesl18:"),
            peer_bytes,
            Buffer.from("ee1:t4:"),
            bytes.subarray(index + 5, index + 9),
            Buffer.from("1:y1:re"),
        ]);
    }

    async close(): Promise<void> {
        await new Promise<void>((closed) => this.socket.close(closed));
        assert.deepEqual(this.failures, []);
    }
}

export async function remove_content(value: Content): Promise<void> {
    await rm(value.directory, { force: true, recursive: true });
}
