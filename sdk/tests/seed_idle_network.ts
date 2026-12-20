import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdir, mkdtemp, open as open_file, readFile, rm, writeFile } from "node:fs/promises";
import { createServer, type Server } from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { TorrentStatus } from "../src/alert_types.ts";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const option = (name: string) =>
    process.argv.find((arg) => arg.startsWith(`--${name}=`))?.slice(name.length + 3);
const runtime = process.argv[2] ?? "bun";
const role = process.argv[3] ?? "parent";
const enforce = !process.argv.includes("--report");
const only = option("only");
const settle_ms = Number(option("settle-ms") ?? "12000");
const transfer_mib = Number(option("mib") ?? "96");
const leecher_rate_bytes = 6 * 1024 * 1024;
const transport = option("transport") === "utp" ? "utp" : "tcp";
const dynamic = process.argv.includes("--dynamic");
const partial = process.argv.includes("--partial");
const files_count = Number(option("files") ?? "1");
const pkg = option("package");
const addon = resolve(
    pkg
        ? join(pkg, "native/zigtorrent.node")
        : (option("addon") ??
              fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url)))
);
const entry_file = runtime === "node" ? "dist/index.js" : "src/index.ts";
const entry = pkg ? join(resolve(pkg), entry_file) : `../${entry_file}`;
const api: typeof import("../src/index.ts") = await import(entry);
const capacity = {
    active_transfers_max: 32,
    download_peers_max: 64,
    seed_peers_max: 128,
    transfers_max: 4096,
};

const footprint_pattern = /Footprint: (?<amount>[\d.]+) (?<unit>KB|MB|GB)/u;
const vm_allocate_pattern =
    /^VM_ALLOCATE\s+[0-9a-f]+-[0-9a-f]+\s+\[\s*(?<virtual>[\d.]+)(?<virtual_unit>[KMG])\s+[\d.]+[KMG]\s+(?<dirty>[\d.]+)(?<dirty_unit>[KMG])\s+(?<swapped>[\d.]+)(?<swapped_unit>[KMG])/gmu;

type Usage = { footprint_mb: number; threads: number };
type Dirty = { dirty_mb: number; large_dirty_mb: number };

async function capture(command: string, args: readonly string[]): Promise<string> {
    const child = spawn(command, args, { stdio: ["ignore", "pipe", "ignore"] });
    let output = "";
    for await (const chunk of child.stdout) {
        output += String(chunk);
    }
    return output;
}

async function usage(): Promise<Usage> {
    const pid = String(process.pid);
    const footprint = footprint_pattern.exec(await capture("footprint", [pid]));
    assert(footprint?.groups);
    const { amount, unit } = footprint.groups;
    const scale = { GB: 1024, KB: 1 / 1024, MB: 1 }[unit as "GB" | "KB" | "MB"];
    const threads = (await capture("ps", ["-M", pid])).trim().split("\n").length - 1;
    return { footprint_mb: Math.round(Number(amount) * scale), threads };
}

function kilobytes(text: string, unit: string): number {
    return Number(text) * ({ G: 1024 * 1024, K: 1, M: 1024 }[unit] ?? 0);
}

async function dirty(): Promise<Dirty> {
    const output = await capture("vmmap", [String(process.pid)]);
    let all = 0;
    let large = 0;
    for (const match of output.matchAll(vm_allocate_pattern)) {
        const groups = match.groups ?? {};
        const value =
            kilobytes(groups.dirty ?? "0", groups.dirty_unit ?? "K") +
            kilobytes(groups.swapped ?? "0", groups.swapped_unit ?? "K");
        all += value;
        if (kilobytes(groups.virtual ?? "0", groups.virtual_unit ?? "K") > 32 * 1024) {
            large += value;
        }
    }
    return { dirty_mb: Math.round(all / 1024), large_dirty_mb: Math.round(large / 1024) };
}

function report(phase: string, value: object): void {
    console.log(JSON.stringify({ phase, ...value }));
}

async function open(): Promise<Engine> {
    const engine = unwrap(
        await api.create_engine({ capacity, native_path: addon, network_autostart: false })
    );
    unwrap(
        await engine.apply_settings({
            active_downloads: 32,
            active_limit: 200,
            active_seeds: 32,
        })
    );
    unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    return engine;
}

function metainfo(name: string, data: Buffer, piece_bytes: number, announce: string): Buffer {
    const hash = createHash("sha1").update(data).digest();
    return describe(name, data.length, piece_bytes, [hash], announce);
}

async function write_large(path: string, name: string, announce: string): Promise<Buffer> {
    const chunk = randomBytes(1024 * 1024);
    const hashes: Buffer[] = [];
    const per_file_mib = transfer_mib / files_count;
    assert(Number.isInteger(per_file_mib) && per_file_mib > 0, "files must divide mib");
    if (files_count > 1) {
        await mkdir(path, { recursive: true });
    }
    for (let file_index = 0; file_index < files_count; file_index += 1) {
        const target = files_count > 1 ? join(path, `f${file_index}`) : path;
        const file = await open_file(target, "w");
        for (let offset = 0; offset < per_file_mib; offset += 1) {
            chunk.writeUInt32BE(file_index * per_file_mib + offset);
            hashes.push(createHash("sha1").update(chunk).digest());
            await file.write(chunk);
        }
        await file.close();
    }
    if (files_count > 1) {
        return describe_files(name, per_file_mib * chunk.length, chunk.length, hashes, announce);
    }
    return describe(name, transfer_mib * chunk.length, chunk.length, hashes, announce);
}

function describe_files(
    name: string,
    file_bytes: number,
    piece_bytes: number,
    hashes: readonly Buffer[],
    announce: string
): Buffer {
    const pieces = Buffer.concat(hashes);
    const url = announce.length === 0 ? "" : `8:announce${announce.length}:${announce}`;
    const entries = Array.from({ length: files_count }, (_, index) => {
        const leaf = `f${index}`;
        return `d6:lengthi${file_bytes}e4:pathl${leaf.length}:${leaf}ee`;
    }).join("");
    return Buffer.concat([
        Buffer.from(`d${url}4:infod5:filesl${entries}e4:name${name.length}:${name}`),
        Buffer.from(`12:piece lengthi${piece_bytes}e6:pieces${pieces.length}:`),
        pieces,
        Buffer.from("ee"),
    ]);
}

function describe(
    name: string,
    length: number,
    piece_bytes: number,
    hashes: readonly Buffer[],
    announce: string
): Buffer {
    const pieces = Buffer.concat(hashes);
    const url = announce.length === 0 ? "" : `8:announce${announce.length}:${announce}`;
    return Buffer.concat([
        Buffer.from(`d${url}4:infod6:lengthi${length}e4:name${name.length}:${name}`),
        Buffer.from(`12:piece lengthi${piece_bytes}e6:pieces${pieces.length}:`),
        pieces,
        Buffer.from("ee"),
    ]);
}

function magnet_of(torrent: Buffer): string {
    const start = torrent.indexOf("4:info") + 6;
    const hash = createHash("sha1").update(torrent.subarray(start, -1)).digest("hex");
    return `magnet:?xt=urn:btih:${hash}`;
}

type Tracker = {
    server: Server;
    url: string;
    counts: Map<string, number>;
    events: string[];
    stall: { enabled: boolean; held: number };
};

async function tracker(): Promise<Tracker> {
    const counts = new Map<string, number>();
    const events: string[] = [];
    const stall = { enabled: true, held: 0 };
    const server = createServer((request, response) => {
        const url = new URL(request.url ?? "/", "http://localhost");
        if (url.pathname.startsWith("/announce/hang") && stall.enabled) {
            stall.held += 1;
            return;
        }
        const name = url.pathname.slice("/announce/".length);
        counts.set(name, (counts.get(name) ?? 0) + 1);
        events.push(`${name}:${url.searchParams.get("event") ?? ""}`);
        const body = "d8:intervali1800e12:min intervali60e5:peers0:e";
        response.end(body);
    });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const address = server.address();
    assert(address && typeof address === "object");
    return { counts, events, server, stall, url: `http://127.0.0.1:${address.port}/announce` };
}

async function until(limit_ms: number, label: string, ready: () => boolean | Promise<boolean>) {
    const deadline = Date.now() + limit_ms;
    while (!(await ready())) {
        assert(Date.now() < deadline, `Timeout:${label}`);
        await delay(20);
    }
}

async function start_seeds(engine: Engine, root: string, names: readonly string[], url: string) {
    const handles: number[] = [];
    for (const name of names) {
        const data = createHash("sha512").update(name).digest();
        const path = join(root, name.replaceAll("/", "-"));
        await writeFile(path, data);
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: true,
                listen_address: "127.0.0.1:0",
                source_path: path,
                torrent: metainfo(path.slice(root.length + 1), data, 16_384, `${url}/${name}`),
            })
        );
        handles.push(handle);
    }
    return handles;
}

async function idle_threads(root: string): Promise<void> {
    const remote = await tracker();
    const engine = await open();
    await delay(settle_ms);
    const empty = await usage();
    report("idle engine", empty);
    const handles: number[] = [];
    const measured: Usage[] = [];
    for (const [first, count] of [
        [0, 5],
        [5, 32],
    ] as const) {
        const names = Array.from({ length: count - first }, (_, index) => `s${first + index}`);
        handles.push(...(await start_seeds(engine, root, names, remote.url)));
        await until(20_000, "announces", () => remote.counts.size === count);
        await delay(settle_ms);
        const value = await usage();
        report(`${count} idle seeds`, value);
        measured.push(value);
    }
    if (enforce) {
        const [few, many] = measured as [Usage, Usage];
        assert(few.threads <= empty.threads + 12, `${few.threads} threads for 5 seeds`);
        assert(many.threads <= empty.threads + 12, `${many.threads} threads for 32 seeds`);
    }
    const paused = handles[0] as number;
    unwrap(await engine.set_auto_managed(paused, false));
    unwrap(await engine.pause(paused));
    await until(5000, "stopped", () => remote.events.includes("s0:stopped"));
    unwrap(await engine.resume(paused));
    await until(5000, "resumed", () => (remote.counts.get("s0") ?? 0) >= 3);
    unwrap(await engine.remove(handles[1] as number));
    await until(5000, "removed", () => remote.events.includes("s1:stopped"));
    const closing = performance.now();
    unwrap(await engine.close());
    report("closed", { close_ms: Math.round(performance.now() - closing) });
    const stops = remote.events.filter((event) => event.endsWith(":stopped")).length;
    assert.equal(stops, 33);
    remote.server.closeAllConnections();
    remote.server.close();
}

async function slow_trackers(root: string): Promise<void> {
    const remote = await tracker();
    const engine = await open();
    const stuck = Array.from({ length: 24 }, (_, index) => `hang${index}`);
    await start_seeds(engine, root, stuck, remote.url);
    await until(10_000, "held", () => remote.stall.held >= 24);
    const started = performance.now();
    const [handle] = await start_seeds(engine, root, ["fast"], remote.url);
    await until(2000, "fast announce", () => remote.counts.has("fast"));
    const first_ms = Math.round(performance.now() - started);
    const again = performance.now();
    unwrap(await engine.reannounce(handle as number));
    await until(2500, "fast reannounce", () => remote.counts.get("fast") === 2);
    report("slow trackers", {
        first_ms,
        held: remote.stall.held,
        reannounce_ms: Math.round(performance.now() - again),
    });
    remote.stall.enabled = false;
    remote.server.closeAllConnections();
    await until(60_000, "recovered", () => remote.counts.size >= 25);
    unwrap(await engine.close());
    remote.server.closeAllConnections();
    remote.server.close();
}

async function serve(root: string, count: number): Promise<void> {
    const engine = unwrap(
        await api.create_engine({ capacity, native_path: addon, network_autostart: false })
    );
    const addresses: string[] = [];
    for (let index = 0; index < count; index += 1) {
        const name = `part-${index}`;
        const torrent = await readFile(join(root, `${name}.torrent`));
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(root, name),
                torrent,
                transport,
            })
        );
        await until(20_000, "seed address", async () => {
            const bound = unwrap(await engine.snapshot(handle)).bound_address;
            if (bound) {
                addresses.push(bound);
            }
            return bound !== null;
        });
    }
    console.log(JSON.stringify(addresses));
    await new Promise<void>((done) => process.stdin.once("end", done).resume());
    unwrap(await engine.close());
}

async function leech(root: string, address: string): Promise<void> {
    const engine = unwrap(
        await api.create_engine({ capacity, native_path: addon, network_autostart: false })
    );
    unwrap(await engine.apply_settings({ download_rate_limit: leecher_rate_bytes }));
    const torrent = await readFile(join(root, "part-0.torrent"));
    const handle = unwrap(
        await engine.start({
            magnet: magnet_of(torrent),
            output_path: join(root, `leech-${process.pid}`),
            peer_timeout_ms: 30_000,
            timeout_ms: 600_000,
            torrent,
            transport,
        })
    );
    unwrap(await engine.connect_peer(handle, address));
    console.log(JSON.stringify([]));
    await until(240_000, "leeched", async () => {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null);
        return status.total_wanted_done_bytes === BigInt(transfer_mib * 1024 * 1024);
    });
    unwrap(await engine.close());
}

async function spawn_remote(root: string, count: number, role = "serve", address = "") {
    const args = [fileURLToPath(import.meta.url), runtime, role, `--root=${root}`];
    args.push(`--count=${count}`, `--transport=${transport}`, `--addon=${addon}`);
    args.push(`--address=${address}`, `--mib=${transfer_mib}`);
    if (pkg) {
        args.push(`--package=${pkg}`);
    }
    const child: ChildProcess = spawn(runtime, args, { stdio: ["pipe", "pipe", "inherit"] });
    assert(child.stdout);
    const lines = createInterface({ input: child.stdout });
    const line = await new Promise<string>((done, reject) => {
        lines.once("line", done);
        child.once("exit", (code) => reject(new Error(`RemoteExited:${code}`)));
    });
    return { child, ports: JSON.parse(line) as string[] };
}

async function auto_seed(root: string): Promise<void> {
    const count = Number(option("torrents") ?? "5");
    const remote_tracker = await tracker();
    const torrents: Buffer[] = [];
    for (let index = 0; index < count; index += 1) {
        const name = `part-${index}`;
        const url = `${remote_tracker.url}/d${index}`;
        const torrent = await write_large(join(root, name), name, url);
        await writeFile(join(root, `${name}.torrent`), torrent);
        torrents.push(torrent);
    }
    const remotes = await Promise.all([1, 2, 3].map(() => spawn_remote(root, count)));
    const engine = await open();
    const started = performance.now();
    const handles = await start_downloads(engine, root, torrents, remotes);
    let leecher: { child: ChildProcess } | null = null;
    if (process.argv.includes("--leecher")) {
        const bound = unwrap(await engine.listen_tcp_snapshot()).bound_address;
        assert(bound);
        leecher = await spawn_remote(root, 1, "leech", bound);
        leecher.child.removeAllListeners("exit");
    }
    for (const handle of handles) {
        await until(240_000, "complete", async () =>
            completed(unwrap(await engine.torrent_status(handle)))
        );
    }
    const transfer_ms = performance.now() - started;
    const states = await Promise.all(
        handles.map(async (handle) => unwrap(await engine.torrent_status(handle)).state)
    );
    report("states", { states });
    report("throughput", { mib_s: Math.round((count * transfer_mib * 1000) / transfer_ms) });
    report("just completed", { ...(await usage()), ...(await dirty()) });
    for (const { child } of remotes) {
        child.removeAllListeners("exit");
        child.stdin?.end();
    }
    await delay(Number(option("seed-ms") ?? "15000"));
    if (leecher) {
        const status = unwrap(await engine.torrent_status(handles[0] as number));
        report("leecher after transition", {
            peers: status.num_peers,
        });
        const exited = new Promise<number | null>((done) => leecher?.child.once("exit", done));
        assert.equal(leecher.child.exitCode ?? (await exited), 0);
        report("leecher complete", { connected: status.num_peers });
    }
    const kept = { ...(await usage()), ...(await dirty()) };
    report(`${count} downloaded then idle seeding`, kept);
    const minutes = Number(option("minutes") ?? "0");
    for (let minute = 1; minute <= minutes; minute += 1) {
        await delay(60_000);
        report(`minute ${minute}`, { ...(await usage()), ...(await dirty()) });
    }
    enforce_kept(kept, count);
    await expect_seeding(engine, handles);
    if (dynamic) {
        await reselect_after_completion(engine, handles[0] as number);
    }
    unwrap(await engine.pause(handles[0] as number));
    unwrap(await engine.resume(handles[0] as number));
    unwrap(await engine.remove(handles.at(-1) as number));
    unwrap(await engine.close());
    remote_tracker.server.closeAllConnections();
    remote_tracker.server.close();
}

async function start_downloads(
    engine: Engine,
    root: string,
    torrents: readonly Buffer[],
    remotes: readonly { ports: string[] }[]
): Promise<number[]> {
    const handles: number[] = [];
    for (const [index, torrent] of torrents.entries()) {
        const handle = unwrap(
            await engine.start({
                magnet: magnet_of(torrent),
                output_path: join(root, `out-${index}`),
                peer_timeout_ms: 30_000,
                seed_after_download: {},
                swarm: { peers_max: 64 },
                timeout_ms: dynamic ? 4_294_967_295 : 600_000,
                torrent,
                transport,
                ...dynamic_options(),
            })
        );
        if (dynamic) {
            unwrap(await engine.admit_storage(handle));
        }
        handles.push(handle);
        for (const { ports } of remotes) {
            unwrap(await engine.connect_peer(handle, ports[index] as string));
        }
    }
    return handles;
}

function enforce_kept(kept: Usage & Dirty, count: number): void {
    if (!enforce) {
        return;
    }
    const retained_mb = (partial ? 10 : 3) * count;
    assert(kept.large_dirty_mb <= retained_mb, `${kept.large_dirty_mb} MB retained`);
    if (dynamic && !partial) {
        assert(kept.threads <= 32, `${kept.threads} threads while idle seeding`);
    }
}

function dynamic_options() {
    if (!dynamic) {
        return {};
    }
    return {
        defer_storage: true,
        dynamic_selection: true,
        keep_discovering: true,
        resume_existing: true,
        ...(partial ? { file_priorities: wanted_priorities() } : {}),
    };
}

function completed(status: TorrentStatus): boolean {
    assert.equal(status.error, null);
    if (partial) {
        return status.is_finished;
    }
    if (dynamic) {
        return (
            status.total_wanted_bytes > 0n &&
            status.total_wanted_done_bytes === status.total_wanted_bytes
        );
    }
    return status.state === "seeding";
}

async function expect_seeding(engine: Engine, handles: readonly number[]): Promise<void> {
    for (const handle of handles) {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null);
        if (enforce && !partial) {
            assert.equal(status.state, "seeding");
        }
    }
}

function wanted_priorities(): number[] {
    return Array.from({ length: files_count }, (_, index) => (index === files_count - 1 ? 0 : 4));
}

async function reselect_after_completion(engine: Engine, handle: number): Promise<void> {
    const priorities = Array.from({ length: files_count }, () => 7);
    unwrap(await engine.set_file_priorities(handle, priorities));
    if (enforce && !partial) {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null);
        assert.equal(status.state, "seeding");
        assert.equal(status.total_wanted_done_bytes, status.total_wanted_bytes);
    }
    report("selection change after completion", {
        state: unwrap(await engine.torrent_status(handle)).state,
    });
}

if (role === "leech") {
    await leech(option("root") ?? "", option("address") ?? "");
    process.exit(0);
}
if (role === "serve") {
    await serve(option("root") ?? "", Number(option("count")));
    process.exit(0);
}
const root = await mkdtemp(join(tmpdir(), "zt-seed-idle-"));
try {
    if (!only || only === "threads") {
        await idle_threads(root);
    }
    if (!only || only === "trackers") {
        await slow_trackers(root);
    }
    if (!only || only === "auto") {
        await auto_seed(root);
    }
} finally {
    await rm(root, { force: true, recursive: true });
}
process.exit(0);
