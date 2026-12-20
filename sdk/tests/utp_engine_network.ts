import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createSocket, type Socket } from "node:dgram";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { DownloadOptions, Engine, TransferSnapshot } from "../src/types.ts";
import { plaintext } from "./plaintext_engine.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

const cli = resolve(
    process.argv.find((arg) => arg.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const ready_pattern = /^listening: 127\.0\.0\.1:(?<port>\d+)\n/u;
const piece_bytes = 32_768;
const data = Buffer.from(Array.from({ length: 262_267 }, (_, index) => index % 251));

function fixture(selected: boolean): Buffer {
    const hashes: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        hashes.push(
            createHash("sha1")
                .update(data.subarray(offset, offset + piece_bytes))
                .digest()
        );
    }
    const files = selected
        ? `5:filesld6:lengthi32768e4:pathl1:aeed6:lengthi${data.length - piece_bytes}e4:pathl1:beee`
        : `6:lengthi${data.length}e`;
    return Buffer.concat([
        Buffer.from(`d${files}4:name4:data12:piece lengthi32768e6:pieces${hashes.length * 20}:`),
        Buffer.concat(hashes),
        Buffer.from("e"),
    ]);
}

async function bind(socket: Socket): Promise<number> {
    await new Promise<void>((ready, reject) => {
        socket.once("error", reject);
        socket.bind(0, "127.0.0.1", ready);
    });
    const address = socket.address();
    assert.equal(typeof address, "object");
    return address.port;
}

type Flow = { socket: Socket; client_port: number; bytes: number };

class Relay {
    readonly socket = createSocket("udp4");
    readonly flows: Flow[] = [];
    readonly failures: unknown[] = [];
    port = Number(0);
    packets = 0;
    gated_packets = 0;
    readonly trace: string[] = [];
    readonly payloads: string[] = [];
    payload_bytes = 0;
    capture_data = Boolean(false);
    readonly state_seen = new Set<string>();
    readonly started_ms = Date.now();
    blocked = false;
    gate = Boolean(false);

    async start(upstream_port: number): Promise<void> {
        this.port = await bind(this.socket);
        report_socket_errors(this.socket, (error) => this.failures.push(error));
        for (let index = 0; index < 8; index += 1) {
            const flow = { bytes: 0, client_port: 0, socket: createSocket("udp4") };
            this.flows.push(flow);
            await bind(flow.socket);
            flow.socket.on("error", (error) => this.failures.push(error));
            flow.socket.on("message", (packet) => {
                if (!this.admit(packet)) {
                    return;
                }
                this.payload("server", flow, packet);
                this.control("server", flow, packet);
                if (packet[0] === 1) {
                    flow.bytes += packet.length - 20;
                    if (this.gate && flow.bytes > 70_000) {
                        this.blocked = true;
                        this.gated_packets += 1;
                        return;
                    }
                }
                this.socket.send(packet, flow.client_port, "127.0.0.1");
            });
        }
        this.socket.on("message", (packet, remote) => {
            if (!this.admit(packet)) {
                return;
            }
            const flow =
                this.flows.find((value) => value.client_port === remote.port) ??
                this.flows.find((value) => value.client_port === 0);
            if (!flow) {
                this.failures.push(new Error("RelayFlowCapacity"));
                return;
            }
            flow.client_port = remote.port;
            this.payload("client", flow, packet);
            this.control("client", flow, packet);
            flow.socket.send(packet, upstream_port, "127.0.0.1");
        });
    }

    private payload(direction: string, flow: Flow, packet: Buffer): void {
        if (
            !(this.capture_data && packet[0] === 1) ||
            this.payload_bytes === 4096 ||
            this.payloads.length === 64
        ) {
            return;
        }
        const sample = packet.subarray(0, 4096 - this.payload_bytes);
        this.payload_bytes += sample.length;
        this.payloads.push(
            `${Date.now() - this.started_ms}ms ${direction} ` +
                `slot=${this.flows.indexOf(flow)} packet=${sample.toString("hex")}`
        );
    }

    private control(direction: string, flow: Flow, packet: Buffer): void {
        if (packet.length < 20 || packet[0] === 1) {
            return;
        }
        const kind = packet[0] === undefined ? 0 : Math.floor(packet[0] / 16);
        const key = `${direction}:${this.flows.indexOf(flow)}`;
        if (kind === 2 && this.state_seen.has(key)) {
            return;
        }
        if (kind === 2) {
            this.state_seen.add(key);
        }
        const value =
            `${Date.now() - this.started_ms}ms ${direction} ` +
            `slot=${this.flows.indexOf(flow)} type=${kind} cid=${packet.readUInt16BE(2)}`;
        if (this.trace.length === 128) {
            this.trace.shift();
        }
        this.trace.push(value);
    }

    private admit(packet: Buffer): boolean {
        this.packets += 1;
        if (packet.length > 1500 || this.packets > 32_768) {
            this.failures.push(new Error("RelayPacketCapacity"));
            return false;
        }
        return true;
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

class Seeder {
    child?: ChildProcess;
    closed?: Promise<number | null>;
    errors = "";
    readonly relay = new Relay();
    uri = "";

    async start(directory: string, selected = false): Promise<void> {
        const info = fixture(selected);
        const torrent_path = join(directory, "source.torrent");
        const source_path = join(directory, "source");
        await writeFile(
            torrent_path,
            Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")])
        );
        if (selected) {
            const { mkdir } = await import("node:fs/promises");
            await mkdir(source_path);
            await writeFile(join(source_path, "a"), data.subarray(0, piece_bytes));
            await writeFile(join(source_path, "b"), data.subarray(piece_bytes));
        } else {
            await writeFile(source_path, data);
        }
        const child = spawn(
            cli,
            ["seed-utp", torrent_path, "127.0.0.1:0", source_path, "60000", "0"],
            { stdio: ["ignore", "pipe", "pipe"] }
        );
        this.child = child;
        this.closed = new Promise((closed, reject) => {
            child.once("error", reject);
            child.once("close", closed);
        });
        child.stderr.on("data", (bytes: Buffer) => {
            this.errors += bytes.toString();
            assert(this.errors.length <= 65_536);
        });
        const port = await bounded(
            new Promise<number>((ready, reject) => {
                let output = "";
                child.once("error", reject);
                child.once("exit", () => reject(new Error(`SeederExited:${this.errors}`)));
                child.stdout.on("data", (bytes: Buffer) => {
                    output += bytes.toString();
                    assert(output.length <= 4096);
                    const match = ready_pattern.exec(output);
                    if (match) {
                        ready(Number(match.groups?.port));
                    }
                });
            })
        );
        await this.relay.start(port);
        const hash = createHash("sha1").update(info).digest("hex");
        this.uri = `magnet:?xt=urn:btih:${hash}&x.pe=127.0.0.1:${this.relay.port}`;
    }

    async close(): Promise<void> {
        if (this.child && this.closed) {
            if (this.child.exitCode === null && this.child.signalCode === null) {
                this.child.kill("SIGKILL");
            }
            await bounded(this.closed, 3000);
        }
        if (this.relay.port) {
            await this.relay.close();
        }
    }
}

async function until(
    engine: Engine,
    handle: number,
    condition: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 15_000;
    while (Date.now() < deadline) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "TransferFailed");
        if (condition(snapshot)) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("UtpSdkDeadline");
}

async function download(engine: Engine, directory: string): Promise<void> {
    const seeder = new Seeder();
    try {
        await seeder.start(directory);
        seeder.relay.gate = true;
        const output_path = join(directory, "output");
        const handle = unwrap(
            await engine.start({ magnet: seeder.uri, output_path, transport: "utp" })
        );
        const partial = await until(
            engine,
            handle,
            (state) => state.verified_bytes >= BigInt(piece_bytes) && seeder.relay.blocked
        );
        assert.equal(partial.state, "running");
        assert(partial.verified_bytes < BigInt(data.length));
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.length_bytes, BigInt(data.length));
        assert.equal(metadata.files.length, 1);
        unwrap(
            await engine.prioritize(handle, {
                file_index: 0,
                length_bytes: 123n,
                offset_bytes: 8n * BigInt(piece_bytes),
            })
        );
        const read = unwrap(
            await engine.read(handle, {
                file_index: 0,
                length_bytes: piece_bytes,
                offset_bytes: 0n,
            })
        );
        assert.deepEqual(Buffer.from(read), data.subarray(0, piece_bytes));
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert(paused.verified_bytes >= partial.verified_bytes);
        assert(paused.verified_bytes < BigInt(data.length));
        assert.deepEqual(
            (await readFile(output_path)).subarray(0, piece_bytes),
            data.subarray(0, piece_bytes)
        );
        seeder.relay.gate = false;
        unwrap(await engine.resume(handle));
        const complete = await resumed(engine, handle, seeder);
        assert.equal(complete.phase, "complete");
        assert.equal(complete.written_bytes, BigInt(data.length) - paused.verified_bytes);
        assert.equal(complete.verified_bytes, BigInt(data.length));
        assert.deepEqual(await readFile(output_path), data);
        unwrap(await engine.remove(handle));
        assert.equal((await engine.snapshot(handle)).error?.code, "InvalidTransferHandle");
    } finally {
        await seeder.close();
    }
}

async function resumed(engine: Engine, handle: number, seeder: Seeder): Promise<TransferSnapshot> {
    try {
        return await until(engine, handle, (state) => state.state === "complete");
    } catch (error) {
        const snapshot = unwrap(await engine.snapshot(handle));
        process.stderr.write(
            `${JSON.stringify(
                {
                    flows: seeder.relay.flows.map((flow) => ({
                        bytes: flow.bytes,
                        client_port: flow.client_port,
                    })),
                    gated_packets: seeder.relay.gated_packets,
                    packets: seeder.relay.packets,
                    seeder_errors: seeder.errors,
                    snapshot,
                    trace: seeder.relay.trace,
                },
                (_key, value) => (typeof value === "bigint" ? value.toString() : value)
            )}\n`
        );
        throw error;
    }
}

async function selected(engine: Engine, directory: string): Promise<void> {
    const seeder = new Seeder();
    try {
        await seeder.start(directory, true);
        const output_path = join(directory, "selected");
        const handle = unwrap(
            await engine.start({ magnet: `${seeder.uri}&so=1`, output_path, transport: "utp" })
        );
        const complete = await until(engine, handle, (state) => state.state === "complete");
        assert.equal(complete.verified_bytes, BigInt(data.length - piece_bytes));
        assert.deepEqual(await readFile(join(output_path, "b")), data.subarray(piece_bytes));
        await assert.rejects(readFile(join(output_path, "a")), { code: "ENOENT" });
        assert.equal(
            (await engine.read(handle, { file_index: 0, length_bytes: 1, offset_bytes: 0n })).error
                ?.code,
            "FileNotSelected"
        );
        unwrap(await engine.remove(handle));
    } finally {
        await seeder.close();
    }
}

async function limits(engine: Engine, directory: string): Promise<void> {
    const base = {
        magnet: `magnet:?xt=urn:btih:${"01".repeat(20)}&x.pe=127.0.0.1:9`,
        output_path: join(directory, "never"),
        transport: "utp",
    } as const;
    assert.equal(
        (await engine.start({ ...base, transport: "invalid" } as unknown as DownloadOptions)).error
            ?.code,
        "InvalidTransport"
    );
    await assert.rejects(readFile(base.output_path), { code: "ENOENT" });
    const handles: number[] = [];
    for (let index = 0; index < 2; index += 1) {
        handles.push(
            unwrap(
                await engine.start({ ...base, output_path: join(directory, `blocked-${index}`) })
            )
        );
    }
    assert.equal((await engine.start(base)).error?.code, "TransferCapacityExceeded");
    unwrap(await engine.close());
    unwrap(await engine.close());
    for (const handle of handles) {
        assert.equal((await engine.snapshot(handle)).error?.code, "EngineClosed");
    }
}

type Reference = { child: ChildProcess; closed: Promise<number | null>; errors: () => string };

function reference_spawn(binary: string, directory: string): Reference {
    const child = spawn(binary, ["seed", "data.torrent", directory], {
        cwd: directory,
        stdio: ["pipe", "pipe", "pipe"],
    });
    let errors = "";
    child.stderr.on("data", (bytes: Buffer) => {
        errors = (errors + bytes.toString()).slice(0, 65_537);
        if (errors.length > 65_536) {
            child.kill("SIGKILL");
        }
    });
    const closed = new Promise<number | null>((resolve_closed, reject) => {
        child.once("error", reject);
        child.once("close", resolve_closed);
    });
    return { child, closed, errors: () => errors };
}

async function reference_ready(peer: Reference): Promise<string> {
    return await bounded(
        new Promise<string>((ready, reject) => {
            let output = "";
            peer.child.once("error", reject);
            peer.child.once("exit", () => reject(new Error(`ReferenceExited:${peer.errors()}`)));
            peer.child.stdout?.on("data", (bytes: Buffer) => {
                output = (output + bytes.toString()).slice(0, 4097);
                if (output.length > 4096) {
                    reject(new Error("ReferenceOutputCapacity"));
                    return;
                }
                const match = ready_pattern.exec(output);
                if (match) {
                    ready(`127.0.0.1:${match.groups?.port}`);
                }
            });
        })
    );
}

async function reference_stop(peer: Reference, succeeded: boolean): Promise<void> {
    try {
        if (peer.child.exitCode === null && peer.child.signalCode === null) {
            peer.child.stdin?.end("stop\n");
        }
        assert.equal(await bounded(peer.closed, 3000), 0, peer.errors());
        const stats_line = peer.errors().trimEnd().split("\n").at(-1);
        assert(stats_line, "MissingReferenceStats");
        const stats = JSON.parse(stats_line) as {
            version: string;
            utp_only: boolean;
            incoming_utp: boolean;
            uploaded_bytes: number;
        };
        assert(stats.version.startsWith("2.1.2."));
        assert.equal(stats.utp_only, true);
        if (succeeded) {
            assert.equal(stats.incoming_utp, true);
            assert(stats.uploaded_bytes >= data.length);
        }
        process.stdout.write(`uTP reference ${peer.errors()}`);
    } finally {
        if (peer.child.exitCode === null && peer.child.signalCode === null) {
            peer.child.kill("SIGKILL");
        }
        await bounded(peer.closed, 3000);
    }
}

async function reference_endpoint(peer: Reference, relay: Relay | undefined): Promise<string> {
    const address = await reference_ready(peer);
    if (!relay) {
        return address;
    }
    relay.capture_data = true;
    await relay.start(Number(address.split(":")[1]));
    return `127.0.0.1:${relay.port}`;
}

async function reference_failure(
    engine: Engine,
    handle: number | undefined,
    relay: Relay | undefined
): Promise<void> {
    const snapshot = handle === undefined ? null : unwrap(await engine.snapshot(handle));
    process.stderr.write(
        `${JSON.stringify(
            { payloads: relay?.payloads, snapshot, trace: relay?.trace },
            (_key, value) => (typeof value === "bigint" ? value.toString() : value)
        )}\n`
    );
}

async function reference_cleanup(
    peer: Reference,
    succeeded: boolean,
    relay: Relay | undefined
): Promise<void> {
    try {
        await reference_stop(peer, succeeded);
    } finally {
        if (relay?.port) {
            await relay.close();
        }
    }
}

async function reference_download(
    engine: Engine,
    directory: string,
    binary: string
): Promise<void> {
    const info = fixture(false);
    const hash = createHash("sha1").update(info).digest("hex");
    await writeFile(join(directory, "data"), data);
    await writeFile(
        join(directory, "data.torrent"),
        Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")])
    );
    const peer = reference_spawn(binary, directory);
    const relay = process.argv.includes("--trace-udp") ? new Relay() : undefined;
    let succeeded = false;
    let handle: number | undefined;
    try {
        const address = await reference_endpoint(peer, relay);
        const output_path = join(directory, "reference-output");
        handle = unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btih:${hash}&x.pe=${address}`,
                output_path,
                transport: "utp",
            })
        );
        const complete = await until(engine, handle, (state) => state.state === "complete");
        assert.equal(complete.phase, "complete");
        assert.equal(complete.verified_bytes, BigInt(data.length));
        assert.equal(complete.written_bytes, BigInt(data.length));
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.info_hash, hash);
        assert.equal(metadata.name, "data");
        assert.equal(metadata.piece_count, 9);
        assert.equal(metadata.length_bytes, BigInt(data.length));
        assert.deepEqual(metadata.files, [
            {
                length_bytes: BigInt(data.length),
                offset_bytes: 0n,
                path: ["data"],
            },
        ]);
        assert.deepEqual(await readFile(output_path), data);
        unwrap(await engine.remove(handle));
        succeeded = true;
    } catch (error) {
        await reference_failure(engine, handle, relay);
        throw error;
    } finally {
        await reference_cleanup(peer, succeeded, relay);
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const scenario = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7) ?? "all";
    assert(["all", "download", "selected", "limits", "reference"].includes(scenario));
    const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
    assert(scenario !== "reference" || reference, "--case=reference requires --reference=<driver>");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    const directory = await mkdtemp(join(tmpdir(), "zt-sdk-utp-"));
    try {
        const { mkdir } = await import("node:fs/promises");
        const first = join(directory, "single");
        const second = join(directory, "multi");
        await mkdir(first);
        await mkdir(second);
        if (scenario === "reference" || (scenario === "all" && reference)) {
            assert(reference);
            await reference_download(engine, directory, resolve(reference));
        }
        if (scenario === "all" || scenario === "download") {
            await download(engine, first);
        }
        if (scenario === "all" || scenario === "selected") {
            await selected(engine, second);
        }
        if (scenario === "all" || scenario === "limits") {
            await limits(engine, directory);
        }
        process.stdout.write(`SDK uTP ${runtime} ${scenario}: passed\n`);
    } finally {
        unwrap(await engine.close());
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
