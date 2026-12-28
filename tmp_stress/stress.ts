import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const count = 30;
const file_bytes = 4 * 1024 * 1024;
const argument = (name: string) =>
    process.argv.find((v) => v.startsWith(`--${name}=`))?.slice(name.length + 3);
const runtime = process.argv[2] ?? "node";
const native_path = resolve(argument("addon") ?? "zig-out/lib/zigtorrent.node");
const seconds = Number(argument("seconds") ?? 60);
const seed_value = Number(argument("seed") ?? 1);
const shared = argument("shared");
const role = Number(argument("role") ?? -1);

const kinds = ["single", "multi", "v2"] as const;
const kind_of = (i: number) => kinds[Math.floor(i / 2) % 3];
const files_of = (i: number) => (kind_of(i) === "multi" ? ["a.bin", "b.bin"] : [""]);
const source_of = (folder: string, i: number) => join(folder, `s${i}`);

function skip(b: Uint8Array, at: number): number {
    const c = b[at];
    if (c === 0x69) return b.indexOf(0x65, at) + 1;
    if (c === 0x6c || c === 0x64) {
        let p = at + 1;
        while (b[p] !== 0x65) p = skip(b, p);
        return p + 1;
    }
    const colon = b.indexOf(0x3a, at);
    return colon + 1 + Number(Buffer.from(b.subarray(at, colon)).toString());
}
function magnet_of(torrent: Uint8Array, i: number): string {
    let p = 1;
    while (true) {
        const key_end = skip(torrent, p);
        const key = Buffer.from(torrent.subarray(p, key_end)).toString("latin1");
        const end = skip(torrent, key_end);
        if (key === "4:info") {
            const info = torrent.subarray(key_end, end);
            return kind_of(i) === "v2"
                ? `magnet:?xt=urn:btmh:1220${createHash("sha256").update(info).digest("hex")}`
                : `magnet:?xt=urn:btih:${createHash("sha1").update(info).digest("hex")}`;
        }
        p = end;
    }
}

async function open_engine(): Promise<any> {
    const sdk: any = await import(runtime === "bun" ? "../sdk/src/index.ts" : "../sdk/dist/index.js");
    const opened = await sdk.create_engine({
        capacity: { active_transfers_max: 32, download_peers_max: 32, seed_peers_max: 32, transfers_max: 64 },
        native_path,
        network_autostart: false,
    });
    if (opened.error) throw new Error(opened.error.message);
    return opened.data;
}
const must = (r: any, what: string) => {
    if (r.error) throw new Error(`${what}: ${r.error.message}`);
    return r.data;
};

async function child(folder: string): Promise<void> {
    let state = (seed_value * 7919 + role * 104729 + 1) >>> 0;
    const random = (n: number) => {
        state = (state + 0x6d2b79f5) >>> 0;
        let t = state;
        t = Math.imul(t ^ (t >>> 15), t | 1);
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
        return ((t ^ (t >>> 14)) >>> 0) % n;
    };
    const engine = await open_engine();
    const input = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
    const torrents: Uint8Array[] = [];
    const sources: Uint8Array[][] = [];
    if (role === 0) {
        for (let i = 0; i < count; i += 1) {
            const made = must(
                await engine.create_torrent({
                    path: source_of(folder, i),
                    piece_length_bytes: 65_536,
                    version: kind_of(i) === "v2" ? "v2" : "v1",
                }),
                "create"
            );
            await writeFile(join(folder, `t${i}`), made);
        }
    }
    process.stdout.write("ready\n");
    await input.next();
    for (let i = 0; i < count; i += 1) {
        torrents.push(new Uint8Array(await readFile(join(folder, `t${i}`))));
        sources.push(
            await Promise.all(files_of(i).map((f) => readFile(join(source_of(folder, i), f))))
        );
    }
    const is_seed = (i: number) => i % 2 === role;
    const home = (i: number) => join(folder, `o${role}-${i}`);
    const output = (i: number) => join(home(i), "out");
    const handles: number[] = new Array(count).fill(0);
    const busy: boolean[] = new Array(count).fill(false);
    const tally: Record<string, number> = {};
    const note = (op: string, r: any) => {
        const key = `${op}:${r.error ? r.error.message : "ok"}`;
        tally[key] = (tally[key] ?? 0) + 1;
        return r;
    };
    const add = async (i: number) => {
        if (!is_seed(i)) {
            await rm(home(i), { force: true, maxRetries: 5, recursive: true }).catch((e) =>
                note("delete", { error: { message: e.code } })
            );
            await mkdir(home(i), { recursive: true });
        }
        const r = is_seed(i)
            ? await engine.start_seed({
                  announce_trackers: false,
                  listen_address: "127.0.0.1:0",
                  source_path: kind_of(i) === "v2" ? folder : source_of(folder, i),
                  torrent: torrents[i],
              })
            : await engine.start({
                  dynamic_selection: true,
                  keep_discovering: true,
                  magnet: magnet_of(torrents[i], i),
                  output_path: output(i),
                  timeout_ms: 0xff_ff_ff_ff,
                  torrent: torrents[i],
                  transport: "tcp",
                  ...(i % 4 < 2 ? { seed_after_download: { listen_address: "127.0.0.1:0" } } : {}),
              });
        note(is_seed(i) ? "add_seed" : "add_download", r);
        handles[i] = r.error ? 0 : r.data;
    };
    let addresses: Record<string, string> = {};
    const connect = async (i: number) => {
        if (!handles[i] || is_seed(i) || !addresses[i]) return;
        note("connect", await engine.connect_peer(handles[i], addresses[i]));
    };
    const limits = (n: number) => ({ download_limit_bytes_s: n, upload_limit_bytes_s: -1 });
    must(await engine.set_rate_limits(limits(6 * 1024 * 1024)), "limits");
    for (let i = 0; i < count; i += 1) await add(i);

    let running = true;
    let last_step = "start";
    const background = (async () => {
        while (running) {
            const mine: Record<string, string> = {};
            for (let i = 0; i < count; i += 1) {
                if (!is_seed(i) || !handles[i]) continue;
                const s = await engine.snapshot(handles[i]);
                if (!s.error && s.data.listening && s.data.bound_address) mine[i] = s.data.bound_address;
            }
            const path = join(folder, `addresses-${role}`);
            try {
                await writeFile(`${path}.tmp`, JSON.stringify(mine));
                await rename(`${path}.tmp`, path);
            } catch {}
            try {
                addresses = JSON.parse(await readFile(join(folder, `addresses-${1 - role}`), "utf8"));
            } catch {}
            await engine.pop_alerts();
            await delay(100);
        }
    })();
    const read_one = async (i: number) => {
        const file = random(files_of(i).length);
        const length = 1 + random(65_536);
        const offset = random(file_bytes - length);
        const r = note(
            "read",
            await engine.read(handles[i], {
                file_index: file,
                length_bytes: length,
                offset_bytes: BigInt(offset),
            })
        );
        if (r.error) return;
        const same = Buffer.compare(r.data, sources[i][file].subarray(offset, offset + length)) === 0;
        assert(same, `read content differs torrent ${i} file ${file} at ${offset}+${length}`);
    };
    const finish = performance.now() + seconds * 1000;
    let operations = 0;
    let peak_active = 0;
    const worker = async () => {
        while (performance.now() < finish) {
            const i = random(count);
            const pick = random(100);
            if (busy[i]) {
                await delay(1);
                continue;
            }
            operations += 1;
            if (!handles[i]) {
                busy[i] = true;
                await add(i);
                busy[i] = false;
                continue;
            }
            last_step = `${pick} on ${i}`;
            if (pick < 20) note("pause", await engine.pause(handles[i]));
            else if (pick < 48) {
                note("resume", await engine.resume(handles[i]));
                await connect(i);
            } else if (pick < 56) {
                busy[i] = true;
                const handle = handles[i];
                handles[i] = 0;
                note("remove", await engine.remove(handle));
                await add(i);
                busy[i] = false;
                await connect(i);
            } else if (pick < 80) await read_one(i);
            else if (pick < 90) await connect(i);
            else {
                const s = note("snapshot", await engine.snapshot(handles[i]));
                if (!s.error && s.data.state === "failed") note("failed", { error: s.data.error });
                if (!s.error) peak_active = Math.max(peak_active, s.data.connected_peers ?? 0);
            }
            const slow = Math.floor((finish - performance.now()) / 10_000) % 2 === 0;
            if (slow) await delay(random(300));
            else if (random(4) === 0) await delay(random(20));
        }
    };
    await Promise.all(Array.from({ length: 6 }, worker));
    must(await engine.set_rate_limits(limits(-1)), "limits");
    const done: boolean[] = new Array(count).fill(false);
    const settle_until = performance.now() + 180_000;
    while (done.includes(false) && performance.now() < settle_until) {
        for (let i = 0; i < count; i += 1) {
            if (done[i]) continue;
            if (!handles[i]) {
                await add(i);
                continue;
            }
            const s = must(await engine.snapshot(handles[i]), "snapshot");
            if (s.state === "failed") {
                note("final_failed", { error: s.error });
                await engine.remove(handles[i]);
                handles[i] = 0;
                continue;
            }
            if (s.state === "paused") {
                note("final_resume", await engine.resume(handles[i]));
                continue;
            }
            if (is_seed(i)) done[i] = s.listening && s.phase === "seeding";
            else {
                const size = BigInt(sources[i].reduce((sum, f) => sum + f.length, 0));
                done[i] = s.verified_bytes >= size;
                if (!done[i]) await connect(i);
            }
        }
        await delay(50);
    }
    const left = done.map((d, i) => (d ? -1 : i)).filter((i) => i >= 0);
    for (const i of left) {
        const s = await engine.snapshot(handles[i]);
        process.stderr.write(
            `role ${role} not done ${i} ${kind_of(i)} seed=${is_seed(i)} ${s.data?.state} ${s.data?.phase} ${s.data?.verified_bytes} address=${addresses[i]} known=${Object.keys(addresses)}\n`
        );
    }
    if (left.length > 0) process.exitCode = 3;
    process.stdout.write(`done left=${left.length}\n`);
    await input.next();
    running = false;
    await background;
    let hashes = 0;
    for (let i = 0; i < count; i += 1) {
        if (handles[i]) must(await engine.pause(handles[i]), "pause");
        if (is_seed(i) || left.includes(i)) continue;
        for (const [k, f] of files_of(i).entries()) {
            const got = await readFile(join(output(i), kind_of(i) === "v2" ? `s${i}` : f));
            assert(Buffer.compare(got, sources[i][k]) === 0, `file differs ${i} ${f}`);
            hashes += 1;
        }
    }
    await delay(500);
    const rss = Math.round(process.memoryUsage().rss / 1048576);
    process.stdout.write(
        `stress role=${role} operations=${operations} files_match=${hashes} rss_paused_mib=${rss} ${JSON.stringify(tally)}\n`
    );
    must(await engine.close(), "close");
    process.stdout.write("closed\n");
}

async function parent(): Promise<void> {
    const folder = await mkdtemp(join(tmpdir(), "zt-stress-"));
    for (let i = 0; i < count; i += 1) {
        if (kind_of(i) === "multi") await mkdir(source_of(folder, i));
        for (const f of files_of(i)) await writeFile(join(source_of(folder, i), f), randomBytes(file_bytes));
    }
    const children = [0, 1].map((r) => {
        const process_ = spawn(
            process.execPath,
            [fileURLToPath(import.meta.url), ...process.argv.slice(2), `--shared=${folder}`, `--role=${r}`],
            { stdio: ["pipe", "pipe", "inherit"] }
        );
        const exit = new Promise<string>((ok) => {
            process_.on("exit", (code, signal) => ok(`${code}${signal ? ` ${signal}` : ""}`));
        });
        const waiting: ((line: string) => void)[] = [];
        const lines: string[] = [];
        createInterface({ input: process_.stdout }).on("line", (line) => {
            process.stdout.write(`${line}\n`);
            const w = waiting.shift();
            w ? w(line) : lines.push(line);
        });
        const next = () =>
            Promise.race([
                lines.length ? Promise.resolve(lines.shift() as string) : new Promise<string>((ok) => waiting.push(ok)),
                exit.then((code) => `exited ${code}`),
            ]);
        return { exit, next, process_ };
    });
    const step = async (word: string) => {
        for (const c of children) {
            const line = await c.next();
            if (!line.startsWith(word)) process.stdout.write(`UNEXPECTED ${line}\n`);
        }
        for (const c of children) c.process_.stdin.write("go\n");
    };
    await step("ready");
    await step("done");
    const codes = await Promise.all(children.map((c) => c.exit));
    process.stdout.write(`exit codes ${codes.map((c) => (c === "0" ? "0" : `${c} (0x${(Number(c) >>> 0).toString(16)})`)).join(", ")}\n`);
    await rm(folder, { force: true, maxRetries: 5, recursive: true }).catch(() => {});
    process.exit(codes.every((c) => c === "0") ? 0 : 1);
}

if (shared) await child(shared);
else await parent();
if (shared) process.exit(process.exitCode ?? 0);
