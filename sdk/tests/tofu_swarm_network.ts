import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdir, mkdtemp, open, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Alert, Engine, TorrentStatus } from "../src/index.ts";
import { MisbehavingPeer, type Misbehavior, type PeerLayout } from "./tofu_swarm_peer.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const total_mib = Number(process.argv.find((arg) => arg.startsWith("--mib="))?.slice(6) ?? "256");
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const piece_bytes = 512 * 1024;
const total_bytes = total_mib * 1024 * 1024;
const unlimited_ms = 4_294_967_295;
const stall_ms_max = 45_000;
const behaviors: readonly Misbehavior[] = (
    process.argv.find((arg) => arg.startsWith("--behaviors="))?.slice(12) ??
    "garbage,drop,choke,snub,garbage"
)
    .split(",")
    .filter((name) => name.length > 0) as Misbehavior[];

type SeedProcess = { child: ChildProcess; addresses: string[] };

async function write_source(path: string): Promise<string> {
    const file = await open(path, "w");
    const hash = createHash("sha1");
    const chunk = randomBytes(1024 * 1024);
    try {
        for (let mib = 0; mib < total_mib; mib += 1) {
            for (let block = 0; block < 64; block += 1) {
                chunk.writeUInt32BE(mib * 64 + block, block * 16_384);
            }
            hash.update(chunk);
            await file.write(chunk, 0, chunk.length, mib * chunk.length);
        }
    } finally {
        await file.close();
    }
    return hash.digest("hex");
}

async function file_digest(path: string): Promise<string> {
    const file = await open(path, "r");
    const hash = createHash("sha1");
    const chunk = Buffer.alloc(4 * 1024 * 1024);
    try {
        let offset = 0;
        for (;;) {
            const { bytesRead } = await file.read(chunk, 0, chunk.length, offset);
            if (bytesRead === 0) {
                break;
            }
            hash.update(chunk.subarray(0, bytesRead));
            offset += bytesRead;
        }
    } finally {
        await file.close();
    }
    return hash.digest("hex");
}

function spawn_seeds(
    torrent: string,
    source: string,
    seeds: number,
    ports: readonly string[] = []
): Promise<SeedProcess> {
    const child = spawn(
        runtime,
        [
            fileURLToPath(new URL("./tofu_swarm_seed.ts", import.meta.url)),
            runtime,
            `--addon=${addon}`,
            `--torrent=${torrent}`,
            `--source=${source}`,
            `--seeds=${seeds}`,
            `--ports=${ports.join(",")}`,
        ],
        { stdio: ["pipe", "pipe", "inherit"] }
    );
    return new Promise((done, reject) => {
        child.once("exit", (code) => reject(new Error(`SeedProcessExited:${code}`)));
        const lines = createInterface({ input: child.stdout as NodeJS.ReadableStream });
        lines.once("line", (line) => {
            const parsed = JSON.parse(line) as { addresses: string[] };
            done({ addresses: parsed.addresses, child });
        });
    });
}

function stop_seeds(seeds: SeedProcess): Promise<void> {
    return new Promise((done) => {
        if (seeds.child.exitCode !== null) {
            done();
            return;
        }
        seeds.child.removeAllListeners("exit");
        seeds.child.once("exit", () => done());
        seeds.child.kill("SIGKILL");
    });
}

function fatal(alerts: readonly Alert[], handle: number): Alert[] {
    return alerts.filter(
        (alert) =>
            alert.handle === handle &&
            (alert.type === "torrent_error" ||
                alert.type === "file_error" ||
                alert.type === "metadata_failed")
    );
}

function brief(status: TorrentStatus): string {
    return JSON.stringify({
        done: status.total_wanted_done_bytes.toString(),
        error: status.error,
        peers: status.num_peers,
        state: status.state,
        verified: status.pieces_verified,
    });
}

async function admitted(engine: Engine, handle: number): Promise<void> {
    const deadline = Date.now() + 60_000;
    for (;;) {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null, `MetadataFailed:${brief(status)}`);
        if (status.has_metadata) {
            unwrap(await engine.admit_storage(handle));
            return;
        }
        assert(Date.now() < deadline, `MetadataTimeout:${brief(status)}`);
        await delay(50);
    }
}

type Progress = { engine: Engine; handle: number; alerts: Alert[] };

async function finished(progress: Progress, until_bytes: bigint): Promise<TorrentStatus> {
    const { engine, handle, alerts } = progress;
    let best = -1n;
    let moved_ms = Date.now();
    for (;;) {
        const status = unwrap(await engine.torrent_status(handle));
        alerts.push(...unwrap(await engine.pop_alerts()).alerts);
        assert.equal(status.error, null, `TransferFailed:${brief(status)}`);
        if (status.is_finished || status.total_wanted_done_bytes >= until_bytes) {
            return status;
        }
        if (status.total_wanted_done_bytes > best) {
            best = status.total_wanted_done_bytes;
            moved_ms = Date.now();
        }
        if (Date.now() - moved_ms >= stall_ms_max) {
            const snapshot = unwrap(await engine.snapshot(handle));
            console.error(
                JSON.stringify(snapshot, (_k, v) => (typeof v === "bigint" ? `${v}` : v))
            );
            console.error(JSON.stringify(alerts.slice(-80)));
        }
        assert(Date.now() - moved_ms < stall_ms_max, `TransferStalled:${brief(status)}`);
        await delay(100);
    }
}

async function start_peers(
    layout: PeerLayout
): Promise<{ peers: MisbehavingPeer[]; addresses: string[] }> {
    const peers = behaviors.map((behavior) => new MisbehavingPeer(layout, behavior));
    const addresses: string[] = [];
    for (const [index, peer] of peers.entries()) {
        addresses.push(await peer.listen(behaviors[index] === "garbage" ? "::1" : "127.0.0.1"));
    }
    return { addresses, peers };
}

async function swarm(root: string, engine: Engine, alerts: Alert[]): Promise<void> {
    const source = join(root, "source", "movie.bin");
    await mkdir(join(root, "source"));
    const expected = await write_source(source);
    const torrent = unwrap(
        await engine.create_torrent({ path: source, piece_length_bytes: piece_bytes })
    );
    const torrent_path = join(root, "movie.torrent");
    await writeFile(torrent_path, torrent);
    const inspector = unwrap(await module.create_inspector());
    const { info_hash } = unwrap(inspector.inspect(torrent));
    const handle_source = await open(source, "r");
    const layout: PeerLayout = {
        info_hash: Buffer.from(info_hash, "hex"),
        piece_bytes,
        source: handle_source,
        total_bytes,
    };
    const { peers, addresses: bad_addresses } = await start_peers(layout);
    let seeds = await spawn_seeds(torrent_path, source, 3);
    try {
        const addresses = [...bad_addresses, ...seeds.addresses];
        const output_dir = join(root, "downloads");
        await mkdir(output_dir);
        const output_path = join(output_dir, "movie.bin");
        const magnet =
            `magnet:?xt=urn:btih:${info_hash}` +
            addresses.map((address) => `&x.pe=${encodeURIComponent(address)}`).join("");
        const handle = unwrap(
            await engine.start({
                defer_storage: true,
                dynamic_selection: true,
                keep_discovering: true,
                magnet,
                output_path,
                seed_after_download: {},
                swarm: { peers_max: 32 },
                timeout_ms: unlimited_ms,
                transport: "auto",
            })
        );
        const progress = { alerts, engine, handle };
        await admitted(engine, handle);
        const early = await finished(progress, 6n * 1024n * 1024n);
        console.log(`SDK Tofu swarm ${runtime}: early ${brief(early)}`);
        await stop_seeds(seeds);
        await delay(3000);
        const orphan = unwrap(await engine.torrent_status(handle));
        assert.equal(orphan.error, null, `OrphanFailed:${brief(orphan)}`);
        const ports = seeds.addresses.map((address) => address.slice(address.lastIndexOf(":") + 1));
        seeds = await spawn_seeds(torrent_path, source, 3, ports);
        const done = await finished(progress, BigInt(total_bytes) + 1n);
        assert(done.is_finished, `NotFinished:${brief(done)}`);
        assert.equal(await file_digest(output_path), expected);
        for (const peer of peers) {
            assert(peer.counts.connections > 0, "MisbehavingPeerNeverDialed");
        }
        alerts.push(...unwrap(await engine.pop_alerts()).alerts);
        assert.deepEqual(fatal(alerts, handle), []);
        unwrap(await engine.remove(handle));
        console.log(`SDK Tofu swarm ${runtime}: passed ${brief(done)}`);
    } finally {
        await stop_seeds(seeds);
        await Promise.all(peers.map((peer) => peer.close()));
        await handle_source.close();
    }
}

async function run(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-tofu-swarm-${runtime}-`));
    const engine = unwrap(
        await module.create_engine({
            capacity: { active_transfers_max: 4, seed_peers_max: 16, transfers_max: 4 },
            native_path: addon,
            network_autostart: false,
        })
    );
    const alerts: Alert[] = [];
    try {
        unwrap(
            await engine.apply_settings({
                alert_mask: module.alert_mask(
                    process.argv.includes("--verbose")
                        ? [
                              "error",
                              "status",
                              "storage",
                              "peer",
                              "connect",
                              "torrent_log",
                              "peer_log",
                          ]
                        : ["error", "status", "storage"]
                ),
                allow_multiple_connections_per_ip: true,
            })
        );
        await swarm(root, engine, alerts);
    } finally {
        unwrap(await engine.close());
        await rm(root, { force: true, recursive: true });
    }
}

await run();
