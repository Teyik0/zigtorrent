import { execSync } from "node:child_process";
import { createHash } from "node:crypto";
import { closeSync, mkdirSync, openSync, readdirSync, readSync, rmSync, statfsSync, statSync, writeSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const env = process.env;
const MIB = 1024 * 1024;
const ROOM = env.ROOM ?? "";
const WORK = env.WORK ?? "";
const BIG = Number(env.BIG ?? "3000");
const LEFT = Number(env.LEFT ?? "0");
const TIMEOUT = Number(env.TIMEOUT ?? String(0xff_ff_ff_ff));
const COMPLETE = env.COMPLETE !== "0";
const sdk = await import(pathToFileURL(env.SDK ?? "").href);
const out = (text: string) => console.log(`OUT ${env.NAME} | ${text}`);
async function ok(label: string, work: Promise<any>): Promise<any> {
    const result = await work;
    if (result.error) throw new Error(`${label}: ${result.error.code} ${result.error.message}`);
    return result.data;
}
function fill(path: string, mib: number, seed: number): void {
    const file = openSync(path, "w");
    const block = Buffer.alloc(MIB);
    for (let index = 0; index < mib; index += 1) {
        for (let at = 0; at < MIB; at += 4) block.writeUInt32LE((at * 2654435761 + index * 40503 + seed * 7919) >>> 0, at);
        writeSync(file, block);
    }
    closeSync(file);
}
function digest(path: string): string {
    const file = openSync(path, "r");
    const hash = createHash("sha1");
    const block = Buffer.alloc(4 * MIB);
    for (let count = readSync(file, block); count > 0; count = readSync(file, block)) hash.update(block.subarray(0, count));
    closeSync(file);
    return hash.digest("hex").slice(0, 10);
}
const free = () => { const s = statfsSync(ROOM); return Math.round((Number(s.bavail) * Number(s.bsize)) / MIB); };
const engine_options = { native_path: env.ADDON, network_autostart: false, capacity: { active_transfers_max: 8, transfers_max: 64 } };
const quiet = { enable_dht: false, enable_lsd: false, enable_natpmp: false, enable_upnp: false, zt_enable_pcp: false };
const a = await ok("create", sdk.create_engine(engine_options));
const b = await ok("create", sdk.create_engine(engine_options));
await ok("settings", a.apply_settings(quiet));
await ok("settings", b.apply_settings(quiet));
const listener = await ok("listen", a.listen_tcp({ listen_address: "127.0.0.1:0" }));
await ok("listen", b.listen_tcp({ listen_address: "127.0.0.1:0" }));

const root = join(ROOM, "movie");
mkdirSync(root, { recursive: true });
fill(join(root, "big.bin"), BIG, 1);
fill(join(root, "small.bin"), 3, 2);
if (!COMPLETE) fill(join(root, "zmissing.bin"), 5, 3);
const other = join(WORK, "other.bin");
fill(other, 800, 4);
const inspector = await ok("inspector", sdk.create_inspector({ native_path: env.ADDON }));
const torrents: Record<string, Uint8Array> = {
    movie: await ok("create_torrent", a.create_torrent({ path: root, piece_length_bytes: MIB, version: "v1" })),
    other: await ok("create_torrent", a.create_torrent({ path: other, piece_length_bytes: MIB, version: "v1" })),
};
if (!COMPLETE) rmSync(join(root, "zmissing.bin"));
const files = COMPLETE ? 2 : 3;
const order = ["big.bin", "small.bin", "zmissing.bin"].slice(0, files);
async function start(engine: any, torrent: Uint8Array, output_path: string, extra: object): Promise<number> {
    const hash = (await ok("inspect", Promise.resolve(inspector.inspect(torrent)))).info_hash;
    const handle = await ok("start", engine.start({
        defer_storage: true, dynamic_selection: true, keep_discovering: true, magnet: `magnet:?xt=urn:btih:${hash}`,
        output_path, resume_existing: true, seed_after_download: {}, timeout_ms: TIMEOUT, torrent, ...extra,
    }));
    await ok("admit", engine.admit_storage(handle));
    return handle;
}
const movie = await start(a, torrents.movie!, root, { file_priorities: order.map(() => 4) });
const second = await start(a, torrents.other!, other, { file_priorities: [4] });
const state = async (engine: any, handle: number) => ok("status", engine.torrent_status(handle));
for (let turn = 0; turn < 1200; turn += 1) {
    const s = await state(a, movie);
    const t = await state(a, second);
    if (t.is_finished && t.state === "seeding" && (COMPLETE ? s.is_finished && s.state === "seeding" : s.state === "downloading")) break;
    await sleep(100);
}
const show = async (label: string) => {
    const s = await state(a, movie);
    const policy = await a.file_policy(movie);
    const p = policy.data;
    const parts = readdirSync(root).filter((name) => name.endsWith(".parts"))
        .map((name) => Math.round((statSync(join(root, name)).blocks * 512) / MIB));
    out(`${label}: state ${s.state} finished ${s.is_finished} error ${s.error ?? "none"} pieces ${s.pieces_verified}/${s.num_pieces} wanted ${p?.priorities} applied ${p?.applied_priorities} policy error ${p?.error?.code ?? policy.error?.code ?? "none"} pending ${p?.pending} applying ${p?.applying} | free ${free()} MiB, parts ${parts.length ? `${parts} MiB` : "none"}`);
};
const pull_movie = await start(b, torrents.movie!, join(WORK, "pull-movie"), {});
const pull_other = await start(b, torrents.other!, join(WORK, "pull-other.bin"), {});
for (const handle of [pull_movie, pull_other]) await ok("limit", b.set_rate_limits({ download_limit_bytes_s: 6 * MIB, upload_limit_bytes_s: -1 }, handle));
for (const handle of [pull_movie, pull_other]) await ok("connect", b.connect_peer(handle, listener.bound_address));
await sleep(4000);
const received = new Map<number, { bytes: bigint; since: number; gap: number; from: bigint }>();
const calls: number[] = [];
let watching = true;
const watch_b = (async () => {
    while (watching) {
        for (const handle of [pull_movie, pull_other]) {
            const bytes = (await state(b, handle)).total_download_bytes as bigint;
            const now = performance.now();
            const seen = received.get(handle) ?? { bytes, since: now, gap: 0, from: bytes };
            if (bytes !== seen.bytes) { seen.bytes = bytes; seen.since = now; } else seen.gap = Math.max(seen.gap, now - seen.since);
            received.set(handle, seen);
        }
        await sleep(50);
    }
})();
const watch_a = (async () => {
    while (watching) { const at = performance.now(); await state(a, second); calls.push(performance.now() - at); await sleep(20); }
})();
async function choose(label: string, priorities: number[]): Promise<void> {
    received.clear(); calls.length = 0;
    const before = free();
    const at = performance.now();
    let result: any;
    for (;;) { result = await a.set_file_priorities(movie, priorities, { first_last: false }); if (result.error?.code !== "FilePolicyBusy") break; await sleep(20); }
    const call_ms = Math.round(performance.now() - at);
    let settled = await a.file_policy(movie);
    while (settled.data && (settled.data.pending || settled.data.applying) && performance.now() - at < 180_000) { await sleep(50); settled = await a.file_policy(movie); }
    const done_ms = Math.round(performance.now() - at);
    await sleep(1500);
    const gap = (handle: number) => { const seen = received.get(handle); return seen ? `${Math.round(Math.max(seen.gap, 0))} ms (+${Number((seen.bytes - seen.from) / BigInt(MIB))} MiB)` : "no sample"; };
    out(`${label}: call ${call_ms} ms, answer ${result.error?.code ?? "ok"}, settled after ${done_ms} ms, disk used ${before - free()} MiB more | slowest call about the other torrent ${Math.round(Math.max(...calls, 0))} ms | peer of this torrent got nothing for ${gap(pull_movie)}, peer of the other for ${gap(pull_other)}`);
    await show(`   then`);
}
const big = join(root, "big.bin");
const digest_before = digest(big);
await show("start");
const ballast = join(ROOM, "ballast");
if (LEFT > 0) { execSync(`fallocate -l ${free() - LEFT}M ${ballast}`); out(`room cut to ${free()} MiB`); }
const all = order.map(() => 4);
const without = order.map((_, index) => (index === 0 ? 0 : 4));
const date = statSync(big).mtimeMs;
await choose("clear big", without);
if (LEFT > 0) {
    await sleep(3000); await show("3 s later");
    await choose("tick all again, disk still full", all);
    rmSync(ballast, { force: true }); out(`room back to ${free()} MiB`);
    await choose("clear big again, with room", without);
}
await choose("tick big again", all);
out(`big.bin bytes ${digest(big) === digest_before ? "unchanged" : "CHANGED"}, date ${statSync(big).mtimeMs === date ? "unchanged" : "moved"}`);
watching = false; await Promise.all([watch_a, watch_b]);
await Promise.all([a.close(), b.close()]);
process.exit(0);
