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
const peers_text = async (e: any, h: any) => { const r = await e.peer_info(h); return r.error ? "peer_info " + r.error.code : r.data.map((p: any) => `[${p.endpoint?.port ?? p.endpoint} in=${p.incoming} utp=${p.utp} choked=${p.choked} interesting=${p.interesting} snubbed=${p.snubbed} up=${p.uploaded_bytes} down=${p.downloaded_bytes} pieces=${p.pieces_count} age=${p.connected_ms} flags=${p.flags.join("+")}]`).join("") || "no peers"; };
const report = (e: any, h: any, path: string) => { setInterval(async () => { const t = await e.torrent_status(h); writeFileSync(path, `${t.data?.state} verified ${t.data?.pieces_verified} error ${t.data?.error} ${await peers_text(e, h)}`); }, 1000); };
async function seed() {
  const [e, address] = await open();
  const torrent = await ok("torrent", e.create_torrent({ path: env.SOURCE, piece_length_bytes: piece_bytes, version: env.VERSION }));
  const h = await ok("seed", e.start_seed({ announce_trackers: false, source_path: env.SOURCE, torrent }));
  report(e, h, env.AT + ".state");
  await Bun.write(env.AT + ".torrent", torrent); await Bun.write(env.AT!, address); await new Promise(() => {});
}
async function limited(name: string, ms: number, action: () => Promise<any>): Promise<string> {
  const start = performance.now();
  const result = await Promise.race([action().then((r: any) => r?.error ? "error " + (r.error.code ?? r.error.message) : "ok", (x: any) => "threw " + String(x)), sleep(ms).then(() => "NO ANSWER")]);
  return `${name}: ${result} after ${Math.round(performance.now() - start)} ms`;
}
async function download() {
  const address = await wait_file(env.AT!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const [e, own] = await open(), total = files_count * file_bytes;
  let h = await add(e, torrent, env.OUT!);
  await ok("limit", e.set_rate_limits({ download_limit_bytes_s: 1_500_000, upload_limit_bytes_s: -1 }, h));
  await ok("connect", e.connect_peer(h, address)); await Bun.write(env.DOWN!, own);
  const text = (path: string) => { try { return readFileSync(path, "utf8"); } catch { return "none"; } };
  const say = (...parts: any[]) => console.log("REAL", env.LABEL, env.VERSION, "round", env.ROUND, ...parts);
  const bytes = async () => { const r = await e.file_progress(h); return r.error ? -1 : r.data.reduce((sum: number, value: bigint) => sum + Number(value), 0); };
  const wait = async (quiet_ms: number) => {
    let last = await bytes(), changed = performance.now();
    while (last !== total && performance.now() - changed < quiet_ms) { await sleep(50); const now = await bytes(); if (now !== last) { last = now; changed = performance.now(); } }
    return last;
  };
  let got = await wait(20000);
  if (got === total) {
    for (let i = 0; i < 200 && !(await Bun.file(env.DONE!).exists()); i++) await sleep(100);
    say("RESULT complete | libtorrent", text(env.DONE!), "|", text(env.DOWN + ".state")); process.exit(0);
  }
  const t = await e.torrent_status(h);
  say("RESULT STALLED at", got, "of", total, "|", t.data?.state, "error", t.data?.error, "| peers", await peers_text(e, h), "|", text(env.DOWN + ".state"));
  if (env.ROUND === "1") { got = await wait(240000); say("  240 s later:", got); }
  const actions: Record<string, () => Promise<any>> = { pause: () => e.pause(h), remove: () => e.remove(h), close: () => e.close(), exit: async () => ({}) };
  if (env.ACTION !== "exit") say(" ", await limited(env.ACTION!, 60000, actions[env.ACTION!]!));
  if (env.ACTION === "pause") {
    const status = await limited("status after pause", 10000, () => e.torrent_status(h)); say(" ", status);
    if (status.includes(": ok")) { say(" ", await limited("resume", 30000, () => e.resume(h))); await e.connect_peer(h, address); got = await wait(20000); say("  after resume:", got, got === total ? "COMPLETE" : "NOT complete"); }
  }
  say("  leaving at", Date.now()); process.exit(3);
}
async function main() {
  const root = mkdtempSync(join(tmpdir(), "real-")), source = join(root, "source"); mkdirSync(source);
  for (const name of names) writeFileSync(join(source, name), randomBytes(file_bytes));
  const order = ["pause", "remove", "close", "exit"]; let table = "";
  for (let round = 1; round <= Number(env.ROUNDS); round++) {
    const dir = join(root, String(round)); mkdirSync(dir);
    const shared = { ...env, ROUND: String(round), ACTION: order[(round - 1) % 4]!, SOURCE: source, DIR: dir, AT: join(dir, "seed"), DOWN: join(dir, "down"), DONE: join(dir, "done") };
    const run = (role: string, command: string[], out: string) => Bun.spawn(command, { env: { ...shared, ROLE: role, OUT: join(dir, out) }, stdout: "inherit", stderr: "inherit" });
    const self = ["bun", import.meta.path];
    const others = [run("seed", self, "none"), run("peer", ["python3", join(import.meta.dir, "peer.py")], "peer")];
    const main_process = run("download", self, "out"); let killed = ""; const timer = setTimeout(() => { killed = " KILLED"; main_process.kill(9); }, 480000);
    const code = await main_process.exited; clearTimeout(timer); console.log("REAL", env.LABEL, env.VERSION, "round", round, "process ended code", code, "at", Date.now(), killed);
    for (const p of others) p.kill(9); await Promise.all(others.map((p) => p.exited));
    table += killed ? "H" : code === 0 ? "." : code === 3 ? "S" : "E"; try { rmSync(dir, { recursive: true, force: true }); } catch {}
  }
  console.log("REAL", env.LABEL, "TOTAL", env.VERSION, table, "(. complete, S stalled, H had to be killed, E error)");
}
const role = env.ROLE;
try { await (role === "seed" ? seed() : role === "download" ? download() : main()); }
catch (e) { console.log("LINK", env.LABEL, env.VERSION, env.CASE, role ?? "main", "ERROR", String(e)); process.exit(1); }
