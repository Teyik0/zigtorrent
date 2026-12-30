import { createHash, randomBytes } from "node:crypto";
import { linkSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const env = process.env, files_count = 60, file_bytes = 100_000, piece_bytes = 32_768;
const names = Array.from({ length: files_count }, (_, i) => `f${String(i).padStart(2, "0")}`);
const sleep = (ms: number) => Bun.sleep(ms);
const ok = async (label: string, p: any) => { const r = await p; if (r.error) throw new Error(`${label}: ${r.error.code ?? r.error.message}`); return r.data; };
const wait_file = async (path: string) => { for (let i = 0; i < 2000; i++) { if (await Bun.file(path).exists()) { await sleep(20); return Bun.file(path).text(); } await sleep(20); } throw new Error("no " + path); };

async function open(): Promise<any[]> {
  const sdk = await import(Bun.pathToFileURL(env.SDK!).href);
  const e = await ok("create", sdk.create_engine({ native_path: env.ADDON, network_autostart: false, capacity: { active_transfers_max: 4, download_peers_max: 16, seed_peers_max: 16, transfers_max: 8 } }));
  await ok("settings", e.apply_settings({ allow_multiple_connections_per_ip: true, enable_dht: false, enable_lsd: false, enable_natpmp: false, enable_upnp: false, zt_enable_pcp: false }));
  return [e, (await ok("listen", e.listen_tcp({ listen_address: "127.0.0.1:0" }))).bound_address];
}
function magnet(torrent: Uint8Array): string {
  const text = Buffer.from(torrent).toString("latin1"), v2 = env.VERSION !== "v1";
  const info = torrent.subarray(text.indexOf("4:infod") + 6, v2 ? text.lastIndexOf("12:piece layers") : torrent.length - 1);
  const topics = [];
  if (env.VERSION !== "v2") topics.push("xt=urn:btih:" + createHash("sha1").update(info).digest("hex"));
  if (v2) topics.push("xt=urn:btmh:1220" + createHash("sha256").update(info).digest("hex"));
  return "magnet:?" + topics.join("&");
}
async function add(e: any, torrent: Uint8Array, output: string, priorities?: number[]) {
  const h = await ok("start", e.start({ defer_storage: true, dynamic_selection: true, keep_discovering: true, magnet: magnet(torrent), output_path: output, resume_existing: true, seed_after_download: {}, timeout_ms: 4294967295, torrent, ...(priorities ? { file_priorities: priorities } : {}) }));
  await ok("managed", e.set_auto_managed(h, true)); await ok("admit", e.admit_storage(h));
  return h;
}
async function seed() {
  const [e, address] = await open();
  const torrent = await ok("torrent", e.create_torrent({ path: env.SOURCE, piece_length_bytes: piece_bytes, version: env.VERSION }));
  await ok("seed", e.start_seed({ announce_trackers: false, source_path: env.SOURCE, torrent }));
  await Bun.write(env.AT + ".torrent", torrent); await Bun.write(env.AT!, address); await new Promise(() => {});
}
async function leech() {
  const address = await wait_file(env.DOWN!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const [e] = await open(), h = await add(e, torrent, env.OUT!);
  await ok("connect", e.connect_peer(h, address));
  for (const end = performance.now() + 60000; performance.now() < end; await sleep(100)) {
    const s = await ok("snapshot", e.snapshot(h));
    if (s.verified_bytes === s.total_bytes) { await Bun.write(env.DONE!, "done"); break; }
    await e.connect_peer(h, address);
  }
  await new Promise(() => {});
}
async function download() {
  const case_name = env.CASE!, address = await wait_file(env.AT!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const [e, own] = await open(), half = names.map((_, i) => (i < 30 ? 4 : 0)), whole = names.map(() => 4);
  const partial = case_name !== "resume", library = join(env.DIR!, "library");
  mkdirSync(library, { recursive: true });
  let h = await add(e, torrent, env.OUT!, partial ? half : undefined);
  await ok("limit", e.set_rate_limits({ download_limit_bytes_s: 1_500_000, upload_limit_bytes_s: -1 }, h));
  await ok("connect", e.connect_peer(h, address)); await Bun.write(env.DOWN!, own);
  const entries = () => readdirSync(env.OUT!).filter((name) => !name.startsWith(".zigtorrent"));
  for (let i = 0; i < 100 && entries().length === 0; i++) await sleep(20);
  const linked = new Set<string>(), root = join(env.OUT!, entries().length === 1 && !names.includes(entries()[0]!) ? entries()[0]! : "");
  const link_finished = async (max: number) => {
    const progress = await ok("progress", e.file_progress(h));
    for (const [i, name] of names.entries()) {
      if (linked.size >= max || linked.has(name) || Number(progress[i]) !== file_bytes) continue;
      linkSync(join(root, name), join(library, name)); linked.add(name);
    }
  };
  let acted = false, state: any, end = performance.now() + 45000, seen = "";
  const wanted = partial ? 30 * file_bytes : files_count * file_bytes;
  for (; performance.now() < end; await sleep(15)) {
    state = await ok("snapshot", e.snapshot(h));
    if (state.error) seen = state.error.code ?? state.error.message;
    if (state.state === "failed") break;
    if (!(partial && acted)) await link_finished(case_name === "one" ? 1 : case_name === "resume" ? 5 : files_count);
    if (case_name === "resume" && !acted && linked.size === 5) {
      acted = true; await ok("pause", e.pause(h)); await sleep(500); await ok("resume", e.resume(h)); await sleep(300); await e.connect_peer(h, address);
    }
    if (partial && !acted && linked.size === 30) {
      acted = true; await sleep(800);
      if (case_name === "tick") { const r = await e.set_file_priorities(h, whole); if (r.error) { seen = "set_file_priorities " + r.error.code; break; } }
      else {
        await ok("remove", e.remove(h));
        if (case_name === "damaged") { const file = join(library, names[29]!), bytes = readFileSync(file); bytes[file_bytes - 1]! ^= 0xff; writeFileSync(file, bytes); }
        h = await add(e, torrent, env.OUT!, whole);
      }
      await sleep(300); await e.connect_peer(h, address);
    }
    const progress = await ok("progress", e.file_progress(h));
    if (progress.reduce((sum: number, value: bigint) => sum + Number(value), 0) >= files_count * file_bytes) break;
  }
  const progress = await e.file_progress(h), got = progress.error ? -1 : progress.data.reduce((sum: number, value: bigint) => sum + Number(value), 0);
  let leecher = "";
  if (case_name === "one" || case_name === "all") { for (let i = 0; i < 150 && !(await Bun.file(env.DONE!).exists()); i++) await sleep(100); leecher = (await Bun.file(env.DONE!).exists()) ? "leecher done" : "leecher NOT done"; }
  const popped = await e.pop_alerts(), alerts = popped.error ? popped.error.code : (popped.data.alerts ?? popped.data).filter((a: any) => a.type === "file_error").map((a: any) => a.error + " file " + a.file_index).join(",");
  const same = names.filter((name) => { try { return Buffer.compare(readFileSync(join(root, name)), readFileSync(join(env.SOURCE!, name))) === 0; } catch { return false; } }).length;
  const kept = [...linked].filter((name) => Buffer.compare(readFileSync(join(library, name)), readFileSync(join(env.SOURCE!, name))) === 0).length;
  const status = await e.torrent_status(h);
  console.log("LINK", env.LABEL, process.platform, env.VERSION, case_name, got === files_count * file_bytes ? "COMPLETE" : "STOPPED", "| linked", linked.size, "| bytes", got, "of", files_count * file_bytes, "| files identical", same, "library", kept, "| state", state?.state, status.data?.state, "| error", seen || "none", "| peer errors", state?.peer_errors, "|", leecher);
  const started = performance.now(), removed = await e.remove(h), closed = await e.close();
  console.log("LINK", env.VERSION, case_name, "| file_error", alerts || "none", "| remove", removed.error?.code ?? "ok", "close", closed?.error?.code ?? "ok", Math.round(performance.now() - started), "ms");
  process.exit(0);
}
async function main() {
  const root = mkdtempSync(join(tmpdir(), "link-")), source = join(root, "source"); mkdirSync(source);
  for (const name of names) writeFileSync(join(source, name), randomBytes(file_bytes));
  let n = 0;
  for (const version of ["v1", "v2", "hybrid"]) for (const case_name of version === "v1" ? ["restart", "restart", "restart", "damaged", "damaged"] : ["restart", "restart"]) {
    const dir = join(root, String(n++)); mkdirSync(dir);
    const shared = { ...env, VERSION: version, CASE: case_name, SOURCE: source, DIR: dir, AT: join(dir, "seed"), DOWN: join(dir, "down"), DONE: join(dir, "done") };
    const run = (role: string, out: string) => Bun.spawn(["bun", import.meta.path], { env: { ...shared, ROLE: role, OUT: join(dir, out) }, stdout: "inherit", stderr: "inherit" });
    const others = [run("seed", "none")]; if (case_name === "one" || case_name === "all") others.push(run("leech", "leech"));
    const main_process = run("download", "out"); const timer = setTimeout(() => { console.log("LINK", env.LABEL, version, case_name, "HUNG"); main_process.kill(9); }, 90000);
    await main_process.exited; clearTimeout(timer); for (const p of others) p.kill(9); await Promise.all(others.map((p) => p.exited));
    try { rmSync(dir, { recursive: true, force: true }); } catch {}
  }
}
const role = env.ROLE;
try { await (role === "seed" ? seed() : role === "leech" ? leech() : role === "download" ? download() : main()); }
catch (e) { console.log("LINK", env.LABEL, env.VERSION, env.CASE, role ?? "main", "ERROR", String(e)); process.exit(1); }
