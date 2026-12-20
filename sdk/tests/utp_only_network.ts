import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { connect } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const role = process.argv[3] ?? "parent";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const script = fileURLToPath(import.meta.url);
const unlimited_ms = 4_294_967_295;

async function open_utp_only(): Promise<{ engine: Engine; address: string }> {
    const engine = unwrap(
        await module.create_engine({
            capacity: { active_transfers_max: 4, seed_peers_max: 16, transfers_max: 4 },
            native_path: addon,
            network_autostart: false,
        })
    );
    unwrap(
        await engine.apply_settings({
            enable_incoming_tcp: false,
            enable_incoming_utp: true,
            enable_outgoing_tcp: false,
            enable_outgoing_utp: true,
        })
    );
    const listener = unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    assert(listener.bound_address !== null);
    return { address: listener.bound_address, engine };
}

async function tcp_refused(address: string): Promise<void> {
    const port = Number(address.split(":").at(-1));
    const outcome = await new Promise<string>((done) => {
        const socket = connect({ host: "127.0.0.1", port });
        socket.once("connect", () => {
            socket.destroy();
            done("connected");
        });
        socket.once("error", (error: NodeJS.ErrnoException) => done(error.code ?? "error"));
    });
    assert.equal(outcome, "ECONNREFUSED");
}

async function until_finished(engine: Engine, handle: number): Promise<void> {
    const deadline = Date.now() + 30_000;
    for (;;) {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null);
        if (status.is_finished) {
            return;
        }
        assert(Date.now() < deadline, `uTP download stalled: ${status.state}`);
        await delay(50);
    }
}

async function download(
    engine: Engine,
    options: { torrent: Uint8Array; info_hash: string; output_path: string; peer: string }
): Promise<number> {
    const handle = unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${options.info_hash}&x.pe=${options.peer}`,
            output_path: options.output_path,
            seed_after_download: {},
            timeout_ms: unlimited_ms,
            torrent: options.torrent,
            transport: "utp",
        })
    );
    await until_finished(engine, handle);
    return handle;
}

async function child(): Promise<void> {
    const values = process.argv.slice(4).filter((arg) => !arg.startsWith("--"));
    const [mode, torrent_path, data_path, info_hash, peer] = values;
    assert(mode && torrent_path && data_path && info_hash);
    const { engine, address } = await open_utp_only();
    const torrent = new Uint8Array(await readFile(torrent_path));
    if (mode === "seed") {
        unwrap(await engine.start_seed({ source_path: data_path, torrent }));
    } else {
        assert(peer);
        await download(engine, { info_hash, output_path: data_path, peer, torrent });
    }
    process.stdout.write(`${JSON.stringify({ address, mode })}\n`);
    const lines = createInterface({ input: process.stdin });
    for await (const line of lines) {
        if (line === "stop") {
            break;
        }
    }
    unwrap(await engine.close());
}

function spawn_child(args: readonly string[]): { process: ChildProcess; line: Promise<string> } {
    const child_process: ChildProcess = spawn(
        runtime,
        [script, runtime, "child", ...args, `--addon=${addon}`],
        { stdio: ["pipe", "pipe", "inherit"] }
    );
    assert(child_process.stdout);
    const reader = createInterface({ input: child_process.stdout });
    const line = new Promise<string>((done, fail) => {
        reader.once("line", done);
        child_process.once("exit", (code: number | null) =>
            fail(new Error(`child exited ${code}`))
        );
    });
    return { line, process: child_process };
}

async function stop_child(child_process: ChildProcess): Promise<void> {
    const exited = new Promise((done) => child_process.once("exit", done));
    child_process.stdin?.end("stop\n");
    await Promise.race([exited, delay(10_000)]);
    child_process.kill("SIGKILL");
}

async function parent(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-utp-only-${runtime}-`));
    const source = join(root, "content");
    await mkdir(source);
    const first = Buffer.from(Array.from({ length: 70_001 }, (_, i) => i % 241));
    const second = Buffer.from(Array.from({ length: 33_333 }, (_, i) => i % 227));
    await writeFile(join(source, "a"), first);
    await writeFile(join(source, "b"), second);
    const { engine, address } = await open_utp_only();
    const children: ChildProcess[] = [];
    try {
        const torrent = unwrap(
            await engine.create_torrent({ path: source, piece_length_bytes: 16_384 })
        );
        const torrent_path = join(root, "content.torrent");
        await writeFile(torrent_path, torrent);
        const inspector = unwrap(await module.create_inspector());
        const { info_hash } = unwrap(inspector.inspect(torrent));
        const seeder = spawn_child(["seed", torrent_path, source, info_hash]);
        children.push(seeder.process);
        const seed_address = (JSON.parse(await seeder.line) as { address: string }).address;
        await tcp_refused(seed_address);
        const fetched = join(root, "fetched");
        await download(engine, {
            info_hash,
            output_path: fetched,
            peer: seed_address,
            torrent,
        });
        assert.deepEqual(await readFile(join(fetched, "a")), first);
        assert.deepEqual(await readFile(join(fetched, "b")), second);
        await stop_child(seeder.process);
        await tcp_refused(address);
        const copied = join(root, "copied");
        const leecher = spawn_child(["download", torrent_path, copied, info_hash, address]);
        children.push(leecher.process);
        await leecher.line;
        assert.deepEqual(await readFile(join(copied, "a")), first);
        assert.deepEqual(await readFile(join(copied, "b")), second);
        await stop_child(leecher.process);
        console.log(`SDK uTP-only listener ${runtime}: passed`);
    } finally {
        for (const child_process of children) {
            child_process.kill("SIGKILL");
        }
        unwrap(await engine.close());
        await rm(root, { force: true, recursive: true });
    }
}

await (role === "child" ? child() : parent());
