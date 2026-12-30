import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createSocket, type RemoteInfo } from "node:dgram";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { data, info, info_hash, until } from "./auto_seed_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

const connection_id = 0x0badc0ffee0ddf00n;

class UdpTracker {
    readonly socket = createSocket("udp4");
    readonly peer_port: number;
    announces = 0;
    uri = "";

    constructor(peer_port: number) {
        this.peer_port = peer_port;
    }

    async listen(): Promise<void> {
        report_socket_errors(this.socket, (error) => {
            throw error;
        });
        this.socket.on("message", (bytes, remote) => this.receive(bytes, remote));
        await bounded(
            new Promise<void>((done, reject) => {
                this.socket.once("error", reject);
                this.socket.bind(0, "127.0.0.1", done);
            })
        );
        this.uri = `udp://127.0.0.1:${this.socket.address().port}/announce`;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        if (bytes.length < 16) {
            return;
        }
        const action = bytes.readUInt32BE(8);
        const transaction = bytes.readUInt32BE(12);
        if (action === 0) {
            const reply = Buffer.alloc(16);
            reply.writeUInt32BE(transaction, 4);
            reply.writeBigUInt64BE(connection_id, 8);
            this.socket.send(reply, remote.port, remote.address);
            return;
        }
        if (action !== 1 || bytes.length < 98) {
            return;
        }
        this.announces += 1;
        const reply = Buffer.alloc(26);
        reply.writeUInt32BE(1);
        reply.writeUInt32BE(transaction, 4);
        reply.writeUInt32BE(30, 8);
        reply.writeUInt32BE(0, 12);
        reply.writeUInt32BE(1, 16);
        reply.set([127, 0, 0, 1], 20);
        reply.writeUInt16BE(this.peer_port, 24);
        this.socket.send(reply, remote.port, remote.address);
    }

    async close(): Promise<void> {
        await bounded(new Promise<void>((done) => this.socket.close(() => done())));
    }
}

type Scenario = Readonly<{
    label: string;
    source: "torrent" | "magnet_tr";
    discovery: boolean;
    defer: boolean;
    listen: string;
}>;

function torrent_with(announce: string): Uint8Array {
    const key = Buffer.from(`d8:announce${Buffer.byteLength(announce)}:${announce}4:info`);
    return new Uint8Array(Buffer.concat([key, info, Buffer.from("e")]));
}

async function completed(engine: Engine, handle: number, label: string): Promise<TransferSnapshot> {
    const deadline = Date.now() + 10_000;
    let latest: TransferSnapshot | undefined;
    while (Date.now() < deadline) {
        latest = unwrap(await engine.snapshot(handle));
        assert.notEqual(latest.state, "failed", `${label}:${latest.error?.message ?? ""}`);
        if (latest.verified_bytes === BigInt(data.length)) {
            return latest;
        }
        await new Promise((done) => setTimeout(done, 20));
    }
    const trackers = unwrap(await engine.trackers(handle));
    throw new Error(
        `UdpTrackerDial:${label}:${JSON.stringify({ latest, trackers }, (_key, value: unknown) =>
            typeof value === "bigint" ? `${value}n` : value
        )}`
    );
}

const layout = [
    ["a", 5000],
    ["nested/b", 7000],
    ["empty", 0],
    ["nested/c", 28_001],
] as const;

async function source(base: string): Promise<string> {
    const directory = join(base, "source");
    await mkdir(join(directory, "nested"), { recursive: true });
    let offset = 0;
    for (const [path, length] of layout) {
        await writeFile(join(directory, path), data.subarray(offset, offset + length));
        offset += length;
    }
    return directory;
}

const port_line = /port (?<port>\d+)\n/u;

type Seed = Readonly<{ child: ChildProcess; port: number }>;

async function seed(addon: string, source_path: string): Promise<Seed> {
    const [, , runtime] = process.argv;
    const script = fileURLToPath(new URL("./udp_tracker_dial_seed.ts", import.meta.url));
    const child = spawn(
        process.execPath,
        [
            script,
            String(runtime),
            `--addon=${addon}`,
            `--source=${source_path}`,
            "--listen=127.0.0.1:0",
        ],
        { stdio: ["pipe", "pipe", "inherit"] }
    );
    const ready = Promise.withResolvers<number>();
    let stdout = "";
    child.stdout?.on("data", (bytes: Buffer) => {
        stdout = `${stdout}${bytes.toString()}`.slice(-256);
        const match = port_line.exec(stdout);
        if (match?.groups?.port) {
            ready.resolve(Number(match.groups.port));
        }
    });
    child.once("exit", (code) => ready.reject(new Error(`UdpDialSeedExit:${code}`)));
    const port = await bounded(ready.promise, 10_000);
    return { child, port };
}

async function stop_seed(value: Seed): Promise<void> {
    const exited = new Promise<void>((done) => value.child.once("exit", () => done()));
    value.child.stdin?.end();
    await bounded(exited, 10_000).catch(() => value.child.kill("SIGKILL"));
}

async function start(engine: Engine, tracker: UdpTracker, value: Scenario, output: string) {
    const hash = info_hash.toString("hex");
    const magnet =
        value.source === "torrent"
            ? `magnet:?xt=urn:btih:${hash}`
            : `magnet:?xt=urn:btih:${hash}&tr=${encodeURIComponent(tracker.uri)}`;
    const flags = value.discovery
        ? {
              dynamic_selection: true,
              keep_discovering: true,
              seed_after_download: { listen_address: value.listen },
              timeout_ms: 4_294_967_295,
          }
        : { timeout_ms: 15_000 };
    return unwrap(
        await engine.start({
            magnet,
            output_path: output,
            ...(value.source === "torrent" ? { torrent: torrent_with(tracker.uri) } : {}),
            ...(value.defer ? { defer_storage: true } : {}),
            ...flags,
        })
    );
}

async function scenario(
    engine: Engine,
    origin: Seed,
    base: string,
    value: Scenario
): Promise<void> {
    const tracker = new UdpTracker(origin.port);
    await tracker.listen();
    const output = join(base, value.label);
    try {
        const handle = await start(engine, tracker, value, output);
        if (value.defer) {
            await until(
                async () => (await engine.metadata(handle)).error === null,
                (ready) => ready
            );
            unwrap(await engine.admit_storage(handle));
            unwrap(await engine.reannounce(handle));
        }
        await completed(engine, handle, value.label);
        assert(tracker.announces >= 1);
        let offset = 0;
        for (const [path, length] of layout) {
            const expected = data.subarray(offset, offset + length);
            assert.deepEqual(await readFile(join(output, path)), expected, value.label);
            offset += length;
        }
        unwrap(await engine.remove(handle));
    } finally {
        await tracker.close();
    }
}

const separators = /[.:]/gu;

const modes = [
    { defer: false, discovery: true },
    { defer: true, discovery: true },
    { defer: false, discovery: false },
    { defer: true, discovery: false },
] as const;

function scenarios(): Scenario[] {
    return (["torrent", "magnet_tr"] as const).flatMap((source) =>
        modes.flatMap(({ defer, discovery }) =>
            (discovery ? ["127.0.0.1:0", "0.0.0.0:0"] : ["-"]).map((listen) => {
                const mode = `${discovery ? "dyn" : "plain"}-${defer ? "defer" : "direct"}`;
                const label = `${source}-${mode}-${listen.replaceAll(separators, "_")}`;
                return { defer, discovery, label, listen, source };
            })
        )
    );
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    const base = await mkdtemp(join(tmpdir(), "zt-udp-dial-"));
    const origin = await seed(addon, await source(base));
    const only = process.env.UDP_DIAL_ONLY;
    try {
        for (const value of scenarios()) {
            if (!only || value.label.includes(only)) {
                await scenario(engine, origin, base, value);
            }
        }
    } finally {
        unwrap(await engine.close());
        await stop_seed(origin);
        await rm(base, { force: true, recursive: true });
    }
    process.stdout.write(`SDK UDP tracker dial ${runtime}: torrent and magnet paths passed\n`);
}

await main();
