import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createSocket, type Socket } from "node:dgram";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { settle_ms } from "./deadlines.ts";
import { check_utp_dht_seed } from "./dht_seed.ts";
import { create_tracker, torrent_with_tracker } from "./seed_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const script = fileURLToPath(import.meta.url);
const data = Buffer.from(Array.from({ length: 262_267 }, (_, index) => (index * 17 + 3) % 251));
const piece_bytes = 32_768;
const pieces: Buffer[] = [];
for (let offset = 0; offset < data.length; offset += piece_bytes) {
    pieces.push(
        createHash("sha1")
            .update(data.subarray(offset, offset + piece_bytes))
            .digest()
    );
}
const info = Buffer.concat([
    Buffer.from(`d6:lengthi${data.length}e4:name4:data12:piece lengthi32768e6:pieces180:`),
    Buffer.concat(pieces),
    Buffer.from("e"),
]);
const hash = createHash("sha1").update(info).digest("hex");
const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
const paced_packet_ms = 10;
const ready_pattern = /^ready\n/u;

type Flow = { socket: Socket; client_port: number; bytes: number };
type Packet = { bytes: Buffer; port: number };

async function bind(socket: Socket): Promise<number> {
    await new Promise<void>((ready, reject) => {
        socket.once("error", reject);
        socket.bind(0, "127.0.0.1", ready);
    });
    return socket.address().port;
}

class Relay {
    readonly socket = createSocket("udp4");
    readonly flows: Flow[] = [];
    readonly queue: Packet[] = [];
    readonly failures: unknown[] = [];
    port = Number(0);
    packets = 0;
    blocked = Boolean(false);
    gate = Boolean(true);
    paced = Boolean(false);
    release_ms = Number(0);
    timer?: ReturnType<typeof setInterval>;

    async start(upstream_port: number): Promise<void> {
        this.port = await bind(this.socket);
        report_socket_errors(this.socket, (error) => this.failures.push(error));
        for (let index = 0; index < 4; index += 1) {
            const flow = { bytes: 0, client_port: 0, socket: createSocket("udp4") };
            this.flows.push(flow);
            await bind(flow.socket);
            flow.socket.on("error", (error) => this.failures.push(error));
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
                this.failures.push(new Error("RelayFlowCapacity"));
                return;
            }
            flow.client_port = remote.port;
            flow.socket.send(bytes, upstream_port, "127.0.0.1");
        });
        this.timer = setInterval(() => {
            if (this.paced) {
                this.flush_due();
            }
        }, paced_packet_ms);
    }

    private admit(bytes: Buffer): boolean {
        this.packets += 1;
        if (bytes.length > 1500 || this.packets > 32_768) {
            this.failures.push(new Error("RelayPacketCapacity"));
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
            if (this.paced || (this.gate && flow.bytes > 1000)) {
                this.blocked = true;
                if (this.queue.length === 64) {
                    this.failures.push(new Error("RelayQueueCapacity"));
                    return;
                }
                this.queue.push({ bytes, port: flow.client_port });
                return;
            }
        }
        this.socket.send(bytes, flow.client_port, "127.0.0.1");
    }

    private flush_one(): void {
        const packet = this.queue.shift();
        if (packet) {
            this.socket.send(packet.bytes, packet.port, "127.0.0.1");
        }
    }

    private flush_due(): void {
        const now_ms = performance.now();
        if (this.queue.length === 0) {
            this.release_ms = now_ms;
        }
        while (this.queue.length > 0 && this.release_ms <= now_ms) {
            this.flush_one();
            this.release_ms += paced_packet_ms;
        }
    }

    release(): void {
        this.gate = false;
        while (this.queue.length > 0) {
            this.flush_one();
        }
    }

    async close(): Promise<void> {
        clearInterval(this.timer);
        await Promise.all(
            [this.socket, ...this.flows.map((flow) => flow.socket)].map(
                (socket) => new Promise<void>((closed) => socket.close(closed))
            )
        );
        assert.deepEqual(this.failures, []);
    }
}

type Client = {
    child: ChildProcess;
    closed: Promise<number | null>;
    ready: Promise<void>;
    output: () => string;
    errors: () => string;
};

function client_spawn(runtime: string, uri: string, output_path: string): Client {
    const child = spawn(
        process.execPath,
        [script, runtime, `--client=${uri}`, `--output=${output_path}`, `--addon=${addon}`],
        { stdio: ["pipe", "pipe", "pipe"] }
    );
    let output = "";
    let errors = "";
    const closed = new Promise<number | null>((resolve_closed, reject) => {
        child.once("error", reject);
        child.once("close", resolve_closed);
    });
    const ready = new Promise<void>((resolve_ready, reject) => {
        child.once("error", reject);
        child.once("exit", () => reject(new Error(`ClientExited:${errors}`)));
        child.stdout.on("data", (bytes: Buffer) => {
            output = (output + bytes.toString()).slice(0, 4097);
            if (output.length > 4096) {
                reject(new Error("ClientOutputCapacity"));
                child.kill("SIGKILL");
            } else if (ready_pattern.test(output)) {
                resolve_ready();
            }
        });
    });
    child.stderr.on("data", (bytes: Buffer) => {
        errors = (errors + bytes.toString()).slice(0, 65_537);
        if (errors.length > 65_536) {
            child.kill("SIGKILL");
        }
    });
    return { child, closed, errors: () => errors, output: () => output, ready };
}

async function client_finish(client: Client): Promise<void> {
    const code = await bounded(client.closed, 8000);
    assert.equal(code, 0, client.errors());
    assert.equal(client.output(), "ready\ndone\n");
}

async function client_waiting(client: Client): Promise<void> {
    await delay(1500);
    assert.equal(client.child.exitCode, null, client.errors());
    assert.equal(client.output(), "ready\n");
}

async function client_stop(client: Client): Promise<void> {
    if (client.child.exitCode === null && client.child.signalCode === null) {
        client.child.kill("SIGKILL");
    }
    await bounded(client.closed, 3000);
}

async function observe(
    engine: Engine,
    handle: number,
    matches: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + settle_ms;
    while (Date.now() < deadline) {
        const value = unwrap(await engine.snapshot(handle));
        assert.notEqual(value.state, "failed", value.error?.message ?? "SeedFailed");
        if (matches(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("UtpSeedDeadline");
}

function listening(engine: Engine, handle: number): Promise<TransferSnapshot> {
    return observe(engine, handle, (value) => value.listening && value.phase === "seeding");
}

function endpoint(snapshot: TransferSnapshot): string {
    assert(snapshot.bound_address);
    return snapshot.bound_address;
}

function magnet(address: string): string {
    return `magnet:?xt=urn:btih:${hash}&x.pe=${address}`;
}

async function run_client(engine: Engine, uri: string): Promise<void> {
    const output_path = process.argv.find((arg) => arg.startsWith("--output="))?.slice(9);
    assert(output_path);
    process.stdout.write("ready\n");
    const go = await bounded(
        new Promise<Buffer>((received, reject) => {
            process.stdin.once("data", received);
            process.stdin.once("error", reject);
            process.stdin.once("end", () => reject(new Error("MissingStartGate")));
        })
    );
    assert.equal(go.toString(), "go\n");
    const handle = unwrap(await engine.start({ magnet: uri, output_path, transport: "utp" }));
    const complete = await observe(engine, handle, (value) => value.state === "complete");
    assert.equal(complete.verified_bytes, BigInt(data.length));
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.info_hash, hash);
    assert.equal(metadata.files.length, 1);
    assert.equal(metadata.name, "data");
    assert.deepEqual(await readFile(output_path), data);
    unwrap(await engine.remove(handle));
    process.stdout.write("done\n");
}

async function concurrent(
    engine: Engine,
    handle: number,
    runtime: string,
    directory: string
): Promise<void> {
    const source = await listening(engine, handle);
    const port = Number(endpoint(source).split(":")[1]);
    const relays = [new Relay(), new Relay()];
    const clients: Client[] = [];
    try {
        for (const [index, relay] of relays.entries()) {
            await relay.start(port);
            clients.push(
                client_spawn(
                    runtime,
                    magnet(`127.0.0.1:${relay.port}`),
                    join(directory, `concurrent-${index}`)
                )
            );
        }
        await bounded(Promise.all(clients.map((client) => client.ready)));
        for (const client of clients) {
            client.child.stdin?.end("go\n");
        }
        const active = await observe(
            engine,
            handle,
            (value) => value.active_connections === 2 && relays.every((relay) => relay.blocked)
        );
        assert.equal(active.bound_address, source.bound_address);
        for (const relay of relays) {
            relay.release();
        }
        await Promise.all(clients.map((client) => client_finish(client)));
        const sent = await observe(engine, handle, (value) => value.active_connections === 0);
        assert.equal(sent.state, "running");
        assert(sent.connections_accepted >= 4);
        assert(sent.uploaded_bytes >= BigInt(2 * data.length));
        assert(sent.peer_errors <= clients.length);
    } finally {
        await Promise.all(clients.map((client) => client_stop(client)));
        await Promise.all(relays.filter((relay) => relay.port > 0).map((relay) => relay.close()));
    }
}

async function paced(
    engine: Engine,
    source_path: string,
    runtime: string,
    directory: string
): Promise<void> {
    const handle = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            peer_timeout_ms: 1000,
            source_path,
            torrent,
            transport: "utp",
        })
    );
    const source = await listening(engine, handle);
    const relay = new Relay();
    relay.gate = false;
    relay.paced = true;
    let client: Client | undefined;
    try {
        await relay.start(Number(endpoint(source).split(":")[1]));
        client = client_spawn(runtime, magnet(`127.0.0.1:${relay.port}`), join(directory, "paced"));
        await bounded(client.ready);
        const started_ms = Date.now();
        client.child.stdin?.end("go\n");
        await client_finish(client);
        assert(Date.now() - started_ms > 1500);
        const sent = await observe(engine, handle, (value) => value.active_connections === 0);
        assert.equal(sent.state, "running");
        assert(sent.peer_errors <= 1);
        assert(sent.uploaded_bytes >= BigInt(data.length));
        await idle(engine, handle, endpoint(source));
    } finally {
        if (client) {
            await client_stop(client);
        }
        if (relay.port) {
            await relay.close();
        }
        unwrap(await engine.remove(handle));
    }
}

async function idle(engine: Engine, handle: number, address: string): Promise<void> {
    const socket = createSocket("udp4");
    let states = 0;
    let failure: unknown;
    try {
        await bind(socket);
        socket.on("error", (error) => {
            failure = error;
        });
        socket.on("message", (bytes) => {
            if (bytes.length >= 20 && bytes[0] === 0x21) {
                states += 1;
            }
        });
        const syn = Buffer.alloc(20);
        syn[0] = 0x41;
        syn.writeUInt16BE(1000, 2);
        syn.writeUInt32BE(Number(BigInt.asUintN(32, process.hrtime.bigint() / 1000n)), 4);
        syn.writeUInt32BE(65_536, 12);
        syn.writeUInt16BE(7, 16);
        socket.send(syn, Number(address.split(":")[1]), "127.0.0.1");
        await observe(engine, handle, (value) => value.active_connections === 1);
        const expired = await observe(
            engine,
            handle,
            (value) => value.active_connections === 0 && value.peer_errors >= 1
        );
        assert.equal(expired.state, "running");
        assert(states >= 1);
        assert.equal(failure, undefined);
    } finally {
        await new Promise<void>((closed) => socket.close(closed));
    }
}

async function rebind(address: string): Promise<void> {
    const socket = createSocket("udp4");
    try {
        await new Promise<void>((ready, reject) => {
            socket.once("error", reject);
            socket.bind(Number(address.split(":")[1]), "127.0.0.1", ready);
        });
    } finally {
        await new Promise<void>((closed) => socket.close(closed));
    }
}

async function pause_active(
    engine: Engine,
    handle: number,
    runtime: string,
    directory: string
): Promise<TransferSnapshot> {
    const source = await listening(engine, handle);
    const relay = new Relay();
    let client: Client | undefined;
    try {
        await relay.start(Number(endpoint(source).split(":")[1]));
        client = client_spawn(
            runtime,
            magnet(`127.0.0.1:${relay.port}`),
            join(directory, "paused-client")
        );
        await bounded(client.ready);
        client.child.stdin?.end("go\n");
        await observe(engine, handle, (value) => value.active_connections === 1 && relay.blocked);
        const paused = unwrap(await engine.pause(handle));
        await client_waiting(client);
        return paused;
    } finally {
        if (client) {
            await client_stop(client);
        }
        if (relay.port) {
            await relay.close();
        }
    }
}

async function copy_client(runtime: string, address: string, output_path: string): Promise<void> {
    const client = client_spawn(runtime, magnet(address), output_path);
    try {
        await bounded(client.ready);
        client.child.stdin?.end("go\n");
        await client_finish(client);
    } finally {
        await client_stop(client);
    }
}

async function lifecycle(
    engine: Engine,
    source_path: string,
    runtime: string,
    directory: string
): Promise<void> {
    unwrap(await engine.dht_start({ listen_address: "127.0.0.1:0" }));
    const first = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
            transport: "utp",
        })
    );
    const initial = await listening(engine, first);
    assert.equal(initial.mode, "seed");
    await concurrent(engine, first, runtime, directory);
    const paused = await pause_active(engine, first, runtime, directory);
    assert.equal(paused.state, "paused");
    assert.equal(paused.listening, false);
    assert.equal(paused.active_connections, 0);
    await rebind(endpoint(initial));
    unwrap(await engine.resume(first));
    const resumed = await listening(engine, first);
    assert.equal(resumed.uploaded_bytes, 0n);
    const second = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
            transport: "utp",
        })
    );
    await listening(engine, second);
    assert.equal(
        (await engine.start_seed({ source_path, torrent, transport: "utp" })).error?.code,
        "TransferCapacityExceeded"
    );
    assert.equal(unwrap(await engine.dht_snapshot()).phase, "listening");
    unwrap(await engine.remove(first));
    unwrap(await engine.remove(second));
    assert.equal((await engine.snapshot(first)).error?.code, "InvalidTransferHandle");
    await rebind(endpoint(resumed));
    unwrap(await engine.dht_stop());
}

async function auto_seed(
    engine: Engine,
    source_path: string,
    runtime: string,
    directory: string
): Promise<void> {
    const origin = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
            transport: "utp",
        })
    );
    const source = await listening(engine, origin);
    const output_path = join(directory, "auto-source");
    const handle = unwrap(
        await engine.start({
            magnet: magnet(endpoint(source)),
            output_path,
            seed_after_download: { listen_address: "127.0.0.1:0" },
            transport: "utp",
        })
    );
    const initial = await listening(engine, handle);
    assert.equal(initial.state, "complete");
    assert.equal(initial.mode, "seed");
    assert.equal(initial.verified_bytes, BigInt(data.length));
    assert.equal(initial.written_bytes, BigInt(data.length));
    assert.deepEqual(await readFile(output_path), data);
    unwrap(await engine.remove(origin));
    await rm(source_path);
    await copy_client(runtime, endpoint(initial), join(directory, "auto-copy"));
    const sent = await observe(engine, handle, (value) => value.active_connections === 0);
    assert(sent.uploaded_bytes >= BigInt(data.length));
    const paused = unwrap(await engine.pause(handle));
    assert.equal(paused.state, "paused");
    await rebind(endpoint(initial));
    unwrap(await engine.resume(handle));
    const resumed = await listening(engine, handle);
    assert.equal(resumed.state, "complete");
    assert.equal(resumed.verified_bytes, initial.verified_bytes);
    assert.equal(resumed.written_bytes, initial.written_bytes);
    assert(resumed.uploaded_bytes >= sent.uploaded_bytes);
    await copy_client(runtime, endpoint(resumed), join(directory, "auto-resumed-copy"));
    unwrap(await engine.remove(handle));
    await rebind(endpoint(resumed));
    await writeFile(source_path, data);
}

async function tracker(engine: Engine, source_path: string): Promise<void> {
    const server = await create_tracker(Buffer.from(hash, "hex"), 60);
    let handle: number | undefined;
    try {
        const url = `udp://127.0.0.1:${server.socket.address().port}`;
        handle = unwrap(
            await engine.start_seed({
                listen_address: "127.0.0.1:0",
                source_path,
                torrent: torrent_with_tracker(info, url),
                transport: "utp",
            })
        );
        const ready = await observe(
            engine,
            handle,
            (value) => value.listening && value.tracker.announces >= 1
        );
        assert.equal(server.peer_port, Number(endpoint(ready).split(":")[1]));
        assert.deepEqual(server.events, [2]);
        unwrap(await engine.pause(handle));
        await tracker_stopped(() => server.events);
        assert.deepEqual(server.events, [2, 3]);
        assert.equal(server.failure, undefined);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await new Promise<void>((closed) => server.socket.close(closed));
    }
}

async function close(engine: Engine, source_path: string): Promise<void> {
    const handle = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
            transport: "utp",
        })
    );
    const ready = await listening(engine, handle);
    unwrap(await engine.close());
    unwrap(await engine.close());
    assert.equal((await engine.snapshot(handle)).error?.code, "EngineClosed");
    await rebind(endpoint(ready));
}

async function corrupted(engine: Engine, directory: string): Promise<void> {
    const source_path = join(directory, "corrupt");
    const bytes = Buffer.from(data);
    bytes[0] = 255;
    await writeFile(source_path, bytes);
    const handle = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
            transport: "utp",
        })
    );
    const failed = await until(
        () => engine.snapshot(handle).then(unwrap),
        (value) => value.state === "failed"
    );
    assert.equal(failed.error?.code, "HashMismatch");
    assert.equal(failed.listening, false);
    assert.equal(failed.connections_accepted, 0);
    unwrap(await engine.remove(handle));
}

async function reference_client(
    binary: string,
    torrent_path: string,
    directory: string,
    address: string
): Promise<void> {
    const child = spawn(binary, ["download", torrent_path, directory, address], {
        stdio: ["ignore", "pipe", "pipe"],
    });
    let output = "";
    let errors = "";
    child.stdout.on("data", (bytes: Buffer) => {
        output = (output + bytes.toString()).slice(0, 4097);
        if (output.length > 4096) {
            child.kill("SIGKILL");
        }
    });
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
    try {
        assert.equal(await bounded(closed, 8000), 0, errors);
        assert(output.length <= 4096);
        assert(errors.length <= 65_536);
        const stats = JSON.parse(output) as {
            utp_only: boolean;
            downloaded_bytes: number;
            utp_drained: boolean;
        };
        assert.equal(stats.utp_only, true);
        assert.equal(stats.utp_drained, true);
        assert.equal(stats.downloaded_bytes, data.length);
        assert.deepEqual(await readFile(join(directory, "data")), data);
        process.stdout.write(`uTP seed reference ${output}`);
    } finally {
        if (child.exitCode === null && child.signalCode === null) {
            child.kill("SIGKILL");
        }
        await bounded(closed, 3000);
    }
}

async function reference_seed(
    engine: Engine,
    source_path: string,
    directory: string,
    binary: string
): Promise<void> {
    const torrent_path = join(directory, "reference.torrent");
    const destination = join(directory, "reference-download");
    await writeFile(torrent_path, torrent);
    await mkdir(destination);
    const handle = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
            transport: "utp",
        })
    );
    let address: string | undefined;
    try {
        address = endpoint(await listening(engine, handle));
        await reference_client(binary, torrent_path, destination, address);
        const sent = await observe(engine, handle, (value) => value.active_connections === 0);
        assert.equal(sent.state, "running");
        assert.equal(sent.connections_accepted, 1);
        assert(sent.uploaded_bytes >= BigInt(data.length));
        assert.equal(sent.peer_errors, 0);
    } catch (error) {
        process.stderr.write(
            `${JSON.stringify(unwrap(await engine.snapshot(handle)), (_key, value) =>
                typeof value === "bigint" ? value.toString() : value
            )}\n`
        );
        throw error;
    } finally {
        unwrap(await engine.remove(handle));
    }
    assert(address);
    await rebind(address);
}

async function all(
    engine: Engine,
    source_path: string,
    runtime: string,
    directory: string
): Promise<void> {
    await corrupted(engine, directory);
    await lifecycle(engine, source_path, runtime, directory);
    await paced(engine, source_path, runtime, directory);
    await auto_seed(engine, source_path, runtime, directory);
    await tracker(engine, source_path);
    await check_utp_dht_seed(engine, directory);
    await close(engine, source_path);
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const scenario = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7) ?? "all";
    assert(["all", "reference"].includes(scenario));
    const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
    assert(scenario !== "reference" || reference, "--case=reference requires --reference=<driver>");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    const client_uri = process.argv.find((arg) => arg.startsWith("--client="))?.slice(9);
    if (client_uri) {
        try {
            await run_client(engine, client_uri);
        } finally {
            unwrap(await engine.close());
        }
        return;
    }
    const directory = await mkdtemp(join(tmpdir(), "zt-sdk-utp-seed-"));
    const source_path = join(directory, "data");
    try {
        await writeFile(source_path, data);
        if (reference) {
            await reference_seed(engine, source_path, directory, resolve(reference));
        }
        if (scenario === "all") {
            await all(engine, source_path, runtime, directory);
        }
        process.stdout.write(`SDK uTP seed ${runtime} ${scenario}: passed\n`);
    } finally {
        unwrap(await engine.close());
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
