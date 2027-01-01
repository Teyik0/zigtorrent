import { spawn } from "node:child_process";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, rmSync, statSync, writeFileSync, writeSync } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const env = process.env;
const MIB = 1024 * 1024;
const WORK = env.WORK ?? "";
const KIND = env.KIND ?? "v1";
const sdk: any = await import(pathToFileURL(env.SDK ?? "").href);
const out = (text: string) => console.log(`OUT ${env.ENGINE} ${KIND} | ${text}`);
async function ok(label: string, work: Promise<any>): Promise<any> {
    const result = await work;
    if (result.error) throw new Error(`${label}: ${result.error.code} ${result.error.message}`);
    return result.data;
}
function fill(path: string, bytes: number, seed: number): void {
    const file = openSync(path, "w");
    const block = Buffer.alloc(MIB / 4);
    for (let at = 0; at < bytes; at += block.length) {
        for (let index = 0; index < block.length; index += 4) block.writeUInt32LE(((at + index) * 2654435761 + seed * 7919 + Math.floor(at / 7)) >>> 0, index);
        writeSync(file, block, 0, Math.min(block.length, bytes - at));
    }
    closeSync(file);
}
const engine = await ok("create", sdk.create_engine({ native_path: env.ADDON, network_autostart: false, capacity: { active_transfers_max: 32, download_peers_max: 64, seed_peers_max: 128, transfers_max: 4096 } }));
await ok("settings", engine.apply_settings({ enable_dht: false, enable_lsd: false, enable_natpmp: false, enable_upnp: false, zt_enable_pcp: false }));
const listener = await ok("listen", engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
const viewer = await ok("inspector", sdk.create_inspector({ native_path: env.ADDON }));
async function magnet_of(torrent: Uint8Array): Promise<string> {
    const info = await ok("inspect", Promise.resolve(viewer.inspect(torrent)));
    const parts = [];
    if (info.info_hash_v1) parts.push(`xt=urn:btih:${info.info_hash_v1}`);
    parts.push(info.info_hash.length === 40 ? `xt=urn:btih:${info.info_hash}` : `xt=urn:btmh:1220${info.info_hash}`);
    return `magnet:?${parts.join("&")}`;
}
async function start(torrent: Uint8Array, output_path: string, priorities: number[], extra: object = {}): Promise<number> {
    const handle = await ok("start", engine.start({
        defer_storage: true, dynamic_selection: true, keep_discovering: true, magnet: await magnet_of(torrent), output_path,
        seed_after_download: {}, sequential_download: false, transport: "tcp", swarm: { peers_max: 64 }, timeout_ms: 4_294_967_295,
        resume_existing: true, torrent, file_priorities: priorities, ...extra,
    }));
    await ok("auto", engine.set_auto_managed(handle, true));
    for (let turn = 0; turn < 200; turn += 1) {
        const admitted = await engine.admit_storage(handle);
        if (!admitted.error) break;
        if (turn === 199) throw new Error(`admit ${admitted.error.code}`);
        await sleep(20);
    }
    return handle;
}
const status = (handle: number) => ok("status", engine.torrent_status(handle));
if (env.ROLE) {
    const torrent = readFileSync(join(WORK, "x.torrent"));
    let handle = 0;
    if (env.ROLE === "seed") {
        handle = await ok("seed", engine.start_seed({ torrent, source_path: join(WORK, "source") }));
        for (;;) { const s = await status(handle); if (s.state === "seeding") break; await sleep(20); }
    } else {
        handle = await start(torrent, join(WORK, "pull"), [4, 4]);
        await ok("limit", engine.set_rate_limits({ download_limit_bytes_s: 4 * MIB, upload_limit_bytes_s: -1 }, handle));
    }
    console.log(`READY ${listener.bound_address}`);
    for (;;) {
        if (env.ROLE === "pull") {
            const s = await status(handle);
            if (Number(s.num_peers) === 0) {
                const dialed = await engine.connect_peer(handle, env.ADDRESS);
                console.log(`DIAL ${s.state} ${s.error ?? ""} ${dialed.error?.code ?? "ok"}`);
            }
            console.log(`BYTES ${Number(s.total_download_bytes)}`);
        }
        await sleep(50);
    }
}
function child(role: string, lines: (line: string) => void): { ready: Promise<string>; stop: () => void } {
    const peer = spawn(process.execPath, ["run", process.argv[1]!], { env: { ...env, ROLE: role, ADDRESS: listener.bound_address }, stdio: ["ignore", "pipe", "inherit"] });
    const ready = new Promise<string>((resolve) => {
        createInterface({ input: peer.stdout! }).on("line", (line) => { if (line.startsWith("READY ")) resolve(line.slice(6)); else lines(line); });
    });
    return { ready, stop: () => peer.kill("SIGKILL") };
}
const io = () => {
    const text = readFileSync("/proc/self/io", "utf8");
    const pick = (name: string) => Number(new RegExp(`${name}: (\\d+)`).exec(text)![1]);
    return { read: pick("rchar"), written: pick("wchar") };
};
const mib = (bytes: number) => (bytes / MIB).toFixed(1);
async function torrent_of(files: [string, number][]): Promise<Uint8Array> {
    rmSync(WORK, { recursive: true, force: true });
    mkdirSync(join(WORK, "source"), { recursive: true });
    files.forEach(([name, bytes], index) => fill(join(WORK, "source", name), bytes, index + 1));
    const torrent = await ok("make", engine.create_torrent({ path: join(WORK, "source"), piece_length_bytes: MIB, version: KIND }));
    writeFileSync(join(WORK, "x.torrent"), torrent);
    return torrent;
}
async function settle(handle: number, quiet_ms: number, limit_ms: number, done: (s: any) => boolean): Promise<any> {
    const from = performance.now();
    let last = ""; let since = from; let s = await status(handle);
    while (performance.now() - from < limit_ms) {
        s = await status(handle);
        const now = `${s.state} ${s.pieces_verified} ${s.pieces_checked} ${s.total_wanted_done_bytes} ${s.total_wanted_bytes} ${s.total_download_bytes}`;
        if (now !== last) { last = now; since = performance.now(); }
        if (done(s) || performance.now() - since > quiet_ms) break;
        await sleep(10);
    }
    return s;
}
const policy_of = async (handle: number) => { const p = await engine.file_policy(handle); return p.error ? p.error.code : `${p.data.applied_priorities}${p.data.pending || p.data.applying ? " (pending)" : ""}`; };
const line = async (handle: number, s: any) => `${s.state}${s.is_finished ? " finished" : ""}${s.error ? ` error ${s.error}` : ""} pieces ${s.pieces_verified}/${s.num_pieces} wanted ${mib(Number(s.total_wanted_done_bytes))}/${mib(Number(s.total_wanted_bytes))} MiB priorities ${await policy_of(handle)}`;
const names = ["a.bin", "b.bin", "c.bin"];
const sizes = [5.5 * MIB, 6.25 * MIB, 4.25 * MIB];
async function change(label: string, before: number[], stop_at: number, after: number[], saved: boolean): Promise<void> {
    const torrent = await torrent_of(names.map((name, index) => [name, sizes[index]!]));
    const source = child("seed", () => {});
    const address = await source.ready;
    const root = join(WORK, "data");
    let handle = await start(torrent, root, before);
    if (stop_at > 0) await ok("limit", engine.set_rate_limits({ download_limit_bytes_s: 4 * MIB, upload_limit_bytes_s: -1 }, handle));
    await engine.connect_peer(handle, address);
    const first = await settle(handle, 15_000, 60_000, (s) => (stop_at > 0 ? s.pieces_verified >= stop_at : s.is_finished && s.total_wanted_done_bytes === s.total_wanted_bytes));
    await sleep(300);
    out(`${label}${saved ? " + resume data" : ""}: ${before} -> ${after}`);
    out(`   stopped: ${await line(handle, await status(handle))}, downloaded ${mib(Number(first.total_download_bytes))} MiB`);
    const resume_data = saved ? await ok("save", engine.save_resume_data(handle)) : undefined;
    await ok("remove", engine.remove(handle));
    const at = io();
    handle = await start(torrent, root, after, resume_data ? { resume_data } : {});
    const alone = await settle(handle, 2500, 15_000, () => false);
    const one = io();
    out(`   restarted alone: ${await line(handle, alone)} | read ${mib(one.read - at.read)} wrote ${mib(one.written - at.written)} MiB`);
    const had = Number(alone.total_download_bytes);
    await engine.connect_peer(handle, address);
    const end = await settle(handle, 4000, 30_000, () => false);
    const two = io();
    out(`   with a source: ${await line(handle, end)} | downloaded ${mib(Number(end.total_download_bytes) - had)} MiB, read ${mib(two.read - one.read)} wrote ${mib(two.written - one.written)} MiB`);
    out(`   files: ${names.map((name) => { const path = join(root, name); return existsSync(path) ? `${name} ${mib(statSync(path).size)} MiB ${readFileSync(path).equals(readFileSync(join(WORK, "source", name))) ? "right" : "NOT WHOLE"}` : `${name} absent`; }).join(", ")}`);
    await ok("remove", engine.remove(handle));
    source.stop();
}
async function pause(): Promise<void> {
    const big = Number(env.BIG ?? "1000");
    const torrent = await torrent_of([["big.bin", big * MIB + 300_000], ["small.bin", 2.5 * MIB]]);
    const root = join(WORK, "source");
    let handle = await start(torrent, root, [4, 4]);
    let bytes = 0;
    const seeding = (s: any) => s.is_finished && ["seeding", "finished"].includes(s.state) && s.pieces_verified === s.num_pieces;
    let dials = 0; let dial = "";
    const stop_now = async () => {
        await ok("leave the queue", engine.set_auto_managed(handle, false));
        await ok("pause", engine.pause(handle));
    };
    const go = async () => {
        await ok("resume", engine.resume(handle));
        await ok("queue", engine.set_auto_managed(handle, true));
    };
    await settle(handle, 60_000, 120_000, seeding);
    await sleep(3000);
    const peer = child("pull", (text) => { if (text.startsWith("BYTES ")) bytes = Number(text.slice(6)); else if (text.startsWith("DIAL ")) { dials += 1; dial = text; } });
    await peer.ready;
    while (bytes < 8 * MIB) await sleep(20);
    const measure = async (label: string, again: () => Promise<void>) => {
        await sleep(1500);
        const had = bytes; dials = 0; const from = io(); const at = performance.now();
        await again();
        const call = performance.now() - at;
        let served = 0; let ready = 0;
        while ((served === 0 || ready === 0) && performance.now() - at < 45_000) {
            if (served === 0 && bytes > had) served = performance.now() - at;
            if (ready === 0) { const s = await status(handle); if (seeding(s)) ready = performance.now() - at; }
            await sleep(5);
        }
        await sleep(300);
        const to = io();
        out(`${label}: call ${Math.round(call)} ms, whole and seeding after ${Math.round(ready)} ms, peer served after ${Math.round(served)} ms, read ${mib(to.read - from.read)} MiB (peer got ${mib(bytes - had)}), state ${(await status(handle)).state}${served === 0 ? `, ${dials} dials, last ${dial}` : ""}`);
    };
    for (const round of [1, 2]) {
        await stop_now();
        await measure(`pause and resume ${round}, ${big} MiB`, go);
    }
    const resume_data = await ok("save", engine.save_resume_data(handle));
    const restarts: [string, () => Promise<number>][] = [
        ["start, Tofu options", () => start(torrent, root, [4, 4])],
        ["start with resume data", () => start(torrent, root, [4, 4], { resume_data })],
        ["start_seed, Tofu, files not recorded", () => ok("seed", engine.start_seed({ source_path: root, torrent }))],
        ["start_seed seed_mode, Tofu, files recorded", () => ok("seed", engine.start_seed({ source_path: root, torrent, seed_mode: true }))],
        ["start_seed with resume data", () => ok("seed", engine.start_seed({ source_path: root, torrent, resume_data }))],
    ];
    for (const [label, begin] of restarts) {
        await ok("remove", engine.remove(handle));
        await measure(`removed, then ${label}`, async () => { handle = await begin(); });
        await stop_now();
        await measure("   then pause and resume", go);
    }
    peer.stop();
}
if (env.PART === "pause") await pause();
else for (const saved of [false, true]) {
    await change("same list, incomplete", [4, 4, 4], 7, [4, 4, 4], saved);
    await change("same list, finished", [4, 0, 4], 0, [4, 0, 4], saved);
    await change("ticked while stopped", [4, 0, 4], 0, [4, 4, 4], saved);
    await change("unticked while stopped, incomplete", [4, 4, 4], 7, [4, 0, 4], saved);
    await change("unticked while stopped, complete", [4, 4, 4], 0, [4, 0, 4], saved);
}
await engine.close();
process.exit(0);
