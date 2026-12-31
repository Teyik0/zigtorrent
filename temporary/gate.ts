import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo, Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const env = process.env;
const COUNT = Number(env.COUNT ?? "300");
const SILENT = Number(env.SILENT ?? "3");
const ORDER = env.ORDER ?? "live_last";
const KIND = env.KIND ?? "seed";
const LATE_COUNT = Number(env.LATE_COUNT ?? "10");
const LATE_MS = Number(env.LATE_MS ?? "60000");
const HTTP_MAX = Number(env.HTTP_MAX ?? "0");
const FINISH_MS = 240_000;
const CLOSE_AT_MS = Number(env.CLOSE_AT_MS ?? "0");
const sdk = await import(pathToFileURL(env.SDK ?? "").href);

async function ok(label: string, promise: Promise<any>): Promise<any> {
    const { data, error } = await promise;
    if (error !== null) throw new Error(`${label}: ${error.code ?? error.message}`);
    return data;
}

function hex(text: string): string {
    const parts = text.match(/%[0-9a-fA-F]{2}|[^%]/g) ?? [];
    return parts.map((part) => part.length === 3
        ? part.slice(1).toLowerCase()
        : part.charCodeAt(0).toString(16).padStart(2, "0")).join("");
}

class Tracker {
    readonly sockets = new Set<Socket>();
    readonly started = new Map<string, number>();
    requests = 0;
    readonly stopped = new Map<string, number>();
    open_max = 0;
    readonly server = createServer((request, response) => {
        this.requests += 1;
        const raw = request.url ?? "";
        const hash = hex(/[?&]info_hash=([^&]*)/.exec(raw)?.[1] ?? "");
        if (/[?&]event=started/.test(raw) && !this.started.has(hash)) {
            this.started.set(hash, performance.now());
        }
        const stopped = /[?&]event=stopped/.test(raw);
        if (stopped) this.stopped.set(hash, (this.stopped.get(hash) ?? 0) + 1);
        if (this.silent && !stopped) return;
        const body = "d8:intervali1800e5:peers0:e";
        response.writeHead(200, { connection: "close", "content-length": body.length });
        response.end(body);
    });
    constructor(readonly silent: boolean) {
        this.server.on("connection", (socket: Socket) => {
            this.sockets.add(socket);
            this.open_max = Math.max(this.open_max, this.sockets.size);
            socket.on("error", () => undefined);
            socket.on("close", () => this.sockets.delete(socket));
        });
    }
    async listen(): Promise<string> {
        await new Promise<void>((done) => this.server.listen(0, "127.0.0.1", 1024, done));
        return `http://127.0.0.1:${(this.server.address() as AddressInfo).port}/announce`;
    }
    close(): void {
        for (const socket of this.sockets) socket.destroy();
        this.server.close();
    }
}

function summary(values: number[], expected: number) {
    const sorted = values.toSorted((a, b) => a - b).map((value) => Math.round(value));
    return {
        max: sorted.at(-1) ?? null,
        median: sorted[Math.floor(sorted.length / 2)] ?? null,
        missing: expected - sorted.length,
        p90: sorted[Math.floor(sorted.length * 0.9)] ?? null,
    };
}

const memory: Record<string, unknown> = {};
function remember(moment: string): void {
    const status = readFileSync("/proc/self/status", "utf8");
    const read = (name: string) => Number(new RegExp(`${name}:\\s+(\\d+)`).exec(status)?.[1] ?? 0);
    const tables: Record<string, number> = {};
    let size = 0;
    for (const line of readFileSync("/proc/self/smaps", "utf8").split("\n")) {
        const kib = Number(/(\d+) kB/.exec(line)?.[1] ?? 0);
        if (line.startsWith("Size:")) size = kib;
        if (!line.startsWith("Rss:") || kib === 0) continue;
        if (size >= 20_000 && size <= 80_000) tables[`${size}_kib`] = (tables[`${size}_kib`] ?? 0) + kib;
    }
    memory[moment] = { rss_kib: read("VmRSS"), virtual_kib: read("VmSize"), tables };
}

const directory = mkdtempSync(join(tmpdir(), "gate-"));
const live = new Tracker(false);
const silent = Array.from({ length: SILENT }, () => new Tracker(true));
const live_url = await live.listen();
const silent_urls: string[] = [];
for (const tracker of silent) silent_urls.push(await tracker.listen());
const trackers = ORDER === "live_first" ? [live_url, ...silent_urls] : [...silent_urls, live_url];
const total = COUNT + LATE_COUNT;
const engine = await ok("create", sdk.create_engine({
    native_path: env.ADDON,
    network_autostart: false,
    capacity: { active_transfers_max: total + 20, transfers_max: 4096 },
}));
remember("created");
await ok("settings", engine.apply_settings({
    announce_to_all_tiers: env.ALL !== "0",
    announce_to_all_trackers: env.ALL !== "0",
    enable_dht: false,
    ...(HTTP_MAX > 0 ? { max_concurrent_http_announces: HTTP_MAX } : {}),
    enable_lsd: false,
    enable_natpmp: false,
    enable_upnp: false,
    zt_enable_pcp: false,
}));
await ok("listen", engine.listen_tcp({ listen_address: "127.0.0.1:0" }));

const prepared: { hash: string; path: string; torrent: Uint8Array }[] = [];
const inspector = await ok("inspector", sdk.create_inspector({ native_path: env.ADDON }));
for (let index = 0; index < total; index += 1) {
    const path = join(directory, `seed-${index}`);
    const bytes = Buffer.alloc(16_384, index % 251);
    bytes.writeUInt32BE(index, 0);
    writeFileSync(path, bytes);
    const torrent = await ok("create_torrent", engine.create_torrent({
        path, piece_length_bytes: 16_384, trackers, version: "v1",
    }));
    prepared.push({ hash: inspector.inspect(torrent).data.info_hash, path, torrent });
}
const handles: number[] = [];
async function add(from: number, to: number): Promise<number> {
    const began = performance.now();
    for (const { hash, path, torrent } of prepared.slice(from, to)) {
        handles.push(KIND === "seed"
            ? await ok("start_seed", engine.start_seed({ seed_mode: true, source_path: path, torrent }))
            : await ok("start", engine.start({
                keep_discovering: true, magnet: `magnet:?xt=urn:btih:${hash}`, output_path: `${path}-out`, timeout_ms: 600_000, torrent,
            })));
    }
    return began;
}
remember("prepared");
const began = await add(0, COUNT);
const added_ms = performance.now() - began;
remember("added");
if (CLOSE_AT_MS > 0) {
    await sleep(CLOSE_AT_MS);
    const all = [live, ...silent];
    const open = all.map((tracker) => tracker.sockets.size);
    const asked = all.map((tracker) => tracker.started.size);
    const start = performance.now();
    await engine.close();
    const close_ms = Math.round(performance.now() - start);
    await sleep(500);
    console.log(`RESULT_CLOSE ${JSON.stringify({
        label: env.LABEL, kind: KIND, all: env.ALL !== "0", count: COUNT, open, asked, close_ms,
        stopped: all.map((tracker) => tracker.stopped.size),
        stopped_twice: all.map((tracker) => [...tracker.stopped.values()].filter((n) => n > 1).length),
        never_started: all.map((tracker) =>
            [...tracker.stopped.keys()].filter((hash) => !tracker.started.has(hash)).length),
    })}`);
    process.exit(0);
}
for (const second of [1, 2, 3]) {
    await sleep(1000);
    remember(`busy_${second}`);
}
await sleep(LATE_MS - (performance.now() - began));
remember("quiet");
const late_began = await add(COUNT, total);
const limit = began + FINISH_MS;
while (live.started.size < total && performance.now() < limit) await sleep(100);
const seen = (from: number, to: number, start: number) => prepared.slice(from, to)
    .flatMap(({ hash }) => live.started.get(hash) ?? []).map((time) => time - start);
let live_failures = 0;
let live_announces = 0;
for (const handle of handles) {
    const entries = await ok("trackers", engine.trackers(handle));
    const entry = entries.find((value: any) => value.url === live_url);
    live_failures += entry?.failures ?? entry?.fails ?? 0;
    live_announces += entry?.announces ?? 0;
}
const entry_example = (await ok("trackers", engine.trackers(handles[0]!)))[0];
console.log(`EXAMPLE ${JSON.stringify(entry_example, (_, value) => typeof value === "bigint" ? Number(value) : value)}`);
const early = seen(0, COUNT, began);
console.log(`RESULT_GATE ${JSON.stringify({
    label: env.LABEL, kind: KIND, all: env.ALL !== "0", count: COUNT, silent: SILENT, order: ORDER,
    added_ms: Math.round(added_ms),
    within_60s: early.filter((time) => time < LATE_MS).length,
    started: summary(early, COUNT),
    late: summary(seen(COUNT, total, late_began), LATE_COUNT),
    live_requests: live.requests, live_open_max: live.open_max, live_failures, live_announces,
    silent_requests: silent.map((tracker) => tracker.requests),
    silent_open_max: silent.map((tracker) => tracker.open_max),
})}`);
console.log(`RESULT_MEMORY ${JSON.stringify({ label: env.LABEL, kind: KIND, all: env.ALL !== "0", silent: SILENT, order: ORDER, memory })}`);
await engine.close();
live.close();
for (const tracker of silent) tracker.close();
rmSync(directory, { force: true, recursive: true });
process.exit(0);
