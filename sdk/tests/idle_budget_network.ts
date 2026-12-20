import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { createConnection, createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine, EngineCapacity } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

type Usage = { footprint_mb: number; threads: number };

const footprint_pattern = /Footprint: (?<amount>[\d.]+) (?<unit>KB|MB|GB)/u;

const argument = (name: string) =>
    process.argv.find((arg) => arg.startsWith(`--${name}=`))?.slice(name.length + 3);
const pkg = resolve(argument("package") ?? fileURLToPath(new URL("..", import.meta.url)));
const addon = argument("package")
    ? join(pkg, "native/zigtorrent.node")
    : resolve(
          argument("addon") ??
              fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
      );
const enforce = !process.argv.includes("--report");
const api: typeof import("../src/index.ts") = await import(join(pkg, "src/index.ts"));
const budget: Usage = { footprint_mb: 150, threads: 150 };
const tofu: EngineCapacity = {
    active_transfers_max: 32,
    download_peers_max: 64,
    seed_peers_max: 128,
    transfers_max: 4096,
};
const shapes: EngineCapacity[] = [
    {},
    {
        active_transfers_max: 32,
        download_peers_max: 40,
        seed_peers_max: 64,
        transfers_max: 256,
    },
    tofu,
];

async function capture(...command: string[]): Promise<string> {
    return await new Response(Bun.spawn(command).stdout).text();
}

async function usage(): Promise<Usage> {
    const pid = String(process.pid);
    const footprint = footprint_pattern.exec(await capture("footprint", pid));
    assert(footprint?.groups);
    const { amount, unit } = footprint.groups;
    const scale = { GB: 1024, KB: 1 / 1024, MB: 1 }[unit as "GB" | "KB" | "MB"];
    const threads = (await capture("ps", "-M", pid)).trim().split("\n").length - 1;
    return { footprint_mb: Math.round(Number(amount) * scale), threads };
}

function report(phase: string, value: Usage, extra: object = {}): void {
    console.log(JSON.stringify({ phase, ...value, ...extra }));
}

function within(value: Usage, limit: Usage): void {
    if (!enforce) {
        return;
    }
    assert(value.threads <= limit.threads, `threads ${value.threads} > ${limit.threads}`);
    assert(value.footprint_mb <= limit.footprint_mb, `footprint ${value.footprint_mb} MB`);
}

async function open(shape: EngineCapacity) {
    return unwrap(
        await api.create_engine({ capacity: shape, native_path: addon, network_autostart: false })
    );
}

async function remove_all(engine: Engine, handles: readonly number[]): Promise<void> {
    for (const handle of handles) {
        unwrap(await engine.remove(handle));
    }
}

async function idle(shape: EngineCapacity): Promise<void> {
    const started = performance.now();
    const engine = await open(shape);
    const open_ms = Math.round(performance.now() - started);
    await Bun.sleep(1200);
    const value = await usage();
    const closing = performance.now();
    unwrap(await engine.close());
    report("idle", value, { close_ms: Math.round(performance.now() - closing), open_ms, shape });
    within(value, budget);
}

function metainfo(index: number): Buffer {
    const name = `empty-${index}`;
    const hash = createHash("sha1").update(Buffer.alloc(16_384, index)).digest();
    return Buffer.concat([
        Buffer.from(`d4:infod6:lengthi16384e4:name${name.length}:${name}`),
        Buffer.from("12:piece lengthi16384e6:pieces20:"),
        hash,
        Buffer.from("ee"),
    ]);
}

async function load(root: string, count: number, kind: "download" | "seed"): Promise<void> {
    const engine = await open(tofu);
    const handles: number[] = [];
    for (let index = 0; index < count; index += 1) {
        const torrent = metainfo(index);
        if (kind === "download") {
            const handle = unwrap(
                await engine.start({
                    magnet: magnet_of(torrent),
                    output_path: join(root, `out-${count}-${index}`),
                    torrent,
                })
            );
            handles.push(handle);
            unwrap(await engine.set_auto_managed(handle, false));
            unwrap(await engine.pause(handle));
            continue;
        }
        const source = join(root, `empty-${index}`);
        await writeFile(source, Buffer.alloc(16_384, index));
        const seed = unwrap(
            await engine.start_seed({ announce_trackers: false, source_path: source, torrent })
        );
        handles.push(seed);
    }
    await Bun.sleep(10_000);
    const value = await usage();
    report(`loaded ${kind} (${kind === "seed" ? "running up to 32" : "paused"})`, value, {
        count,
    });
    const limit = kind === "seed" ? 250 : 150;
    within(value, { footprint_mb: 150 + count * 0.75, threads: limit });
    await remove_all(engine, handles);
    await Bun.sleep(10_000);
    const after = await usage();
    report("removed", after, { count });
    within(after, budget);
    unwrap(await engine.close());
}

function handshake(hash: Buffer, id: string): Buffer {
    return Buffer.concat([
        Buffer.from("\x13BitTorrent protocol"),
        Buffer.alloc(8),
        hash,
        Buffer.from(id.padEnd(20, "x")),
    ]);
}

function magnet_of(torrent: Buffer): string {
    return `magnet:?xt=urn:btih:${info_hash(torrent).toString("hex")}`;
}

function info_hash(torrent: Buffer): Buffer {
    return createHash("sha1").update(torrent.subarray(7, -1)).digest();
}

async function peers_heavy(root: string): Promise<void> {
    const engine = await open(tofu);
    const handles: number[] = [];
    unwrap(await engine.apply_settings({ connections_limit: 2000 }));
    const sockets = new Set<Socket>();
    const hold = (socket: Socket) => {
        sockets.add(socket);
        socket.on("error", () => undefined);
        socket.on("close", () => sockets.delete(socket));
        const keepalive = setInterval(() => socket.writable && socket.write(Buffer.alloc(4)), 2000);
        socket.on("close", () => clearInterval(keepalive));
    };
    const server = createServer((socket) => {
        hold(socket);
        socket.once("data", (data: Buffer) =>
            socket.write(handshake(data.subarray(28, 48), "peer"))
        );
    });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const address = server.address();
    assert(address && typeof address === "object");
    const seeds = 4;
    for (let index = 0; index < seeds; index += 1) {
        const torrent = metainfo(index);
        const source = join(root, `heavy-${index}`);
        await writeFile(source, Buffer.alloc(16_384, index));
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                connections_limit: 128,
                peer_timeout_ms: 60_000,
                source_path: source,
                torrent,
            })
        );
        handles.push(handle);
        let bound: string | null = null;
        while (!bound) {
            await Bun.sleep(10);
            bound = unwrap(await engine.snapshot(handle)).bound_address;
        }
        const port = Number(bound.slice(bound.lastIndexOf(":") + 1));
        for (let peer = 0; peer < 100; peer += 1) {
            const socket = createConnection(port, "127.0.0.1");
            hold(socket);
            socket.write(handshake(info_hash(torrent), `s${index}p${peer}`));
            if (peer % 10 === 9) {
                await Bun.sleep(5);
            }
        }
    }
    for (let index = 0; index < 4; index += 1) {
        const torrent = metainfo(100 + index);
        const handle = unwrap(
            await engine.start({
                magnet: magnet_of(torrent),
                output_path: join(root, `heavy-out-${index}`),
                peer_timeout_ms: 60_000,
                swarm: { peers_max: 64 },
                timeout_ms: 600_000,
                torrent,
            })
        );
        handles.push(handle);
        for (let peer = 0; peer < 64; peer += 1) {
            await engine.connect_peer(handle, `127.0.0.1:${address.port}`);
        }
    }
    await Bun.sleep(4000);
    report("heavy", await usage(), { sockets: sockets.size });
    for (const socket of sockets) {
        socket.destroy();
    }
    server.close();
    await Bun.sleep(1000);
    for (const handle of handles) {
        unwrap(await engine.pause(handle));
    }
    await Bun.sleep(12_000);
    report("heavy ended, all paused", await usage());
    await remove_all(engine, handles);
    await Bun.sleep(10_000);
    const value = await usage();
    report("heavy removed", value);
    within(value, budget);
    const closing = performance.now();
    unwrap(await engine.close());
    const close_ms = Math.round(performance.now() - closing);
    report("closed", await usage(), { close_ms });
}

const root = await mkdtemp(join(tmpdir(), "zt-idle-budget-"));
try {
    await mkdir(root, { recursive: true });
    report("bun alone", await usage());
    const only = argument("only");
    if (!only || only === "idle") {
        for (const shape of shapes) {
            await idle(shape);
        }
    }
    if (!only || only === "loaded") {
        await load(root, 10, "download");
        await load(root, 200, "download");
        await load(root, 10, "seed");
        await load(root, 200, "seed");
    }
    if (!only || only === "heavy") {
        await peers_heavy(root);
    }
    const full = argument("loaded");
    if (full) {
        await load(root, Number(full), "download");
    }
} finally {
    await rm(root, { force: true, recursive: true });
}
process.exit(0);
