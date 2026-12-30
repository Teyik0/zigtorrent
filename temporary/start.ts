import { createHash } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
const env = process.env, version = env.VERSION!, kind = env.KIND ?? "torrent", via = env.VIA ?? "connect";
const sdk = await import(env.SDK!);
const ok = async (label: string, p: any) => { const r = await p; if (r.error) throw new Error(label + ": " + (r.error.code ?? r.error.message)); return r.data; };
const open = async () => {
  const e = await ok("create", sdk.create_engine({ native_path: env.ADDON, capacity: { active_transfers_max: 4, download_peers_max: 64, seed_peers_max: 64, transfers_max: 64 }, network_autostart: false }));
  await ok("settings", e.apply_settings({ allow_multiple_connections_per_ip: true, enable_dht: false, alert_mask: 0x01_ff_ef_7f, enable_lsd: false, enable_natpmp: false, enable_upnp: false, zt_enable_pcp: false }));
  return [e, (await ok("listen", e.listen_tcp({ listen_address: "127.0.0.1:0" }))).bound_address];
};
if (env.SEED) {
  const [e, address] = await open();
  const torrent = await ok("torrent", e.create_torrent({ path: env.SOURCE, piece_length_bytes: 1048576, version }));
  await ok("seed", e.start_seed({ announce_trackers: false, source_path: env.SOURCE, torrent }));
  await Bun.write(env.SEED + ".torrent", torrent); await Bun.write(env.SEED, address);
  await new Promise(() => {});
}
const seeds = Number(env.SEEDS ?? 4), all: string[] = [];
for (let i = 0; i < seeds; i++) { const f = `${env.SEEDS_AT}${i}`; while (!(await Bun.file(f).exists())) await Bun.sleep(50); await Bun.sleep(20); all.push(await Bun.file(f).text()); }
const torrent = new Uint8Array(await Bun.file(`${env.SEEDS_AT}0.torrent`).arrayBuffer());
const text = Buffer.from(torrent).toString("latin1"), v2 = version !== "v1";
const info = torrent.subarray(text.indexOf("4:infod") + 6, v2 ? text.lastIndexOf("12:piece layers") : torrent.length - 1);
const topics = [version !== "v2" ? `xt=urn:btih:${createHash("sha1").update(info).digest("hex")}` : "", v2 ? `xt=urn:btmh:1220${createHash("sha256").update(info).digest("hex")}` : ""].filter(Boolean).join("&");
const dir = mkdtempSync(join(tmpdir(), "start-")), tag = [env.LABEL, version, kind, via, "settle" + (env.SETTLE ?? 0)].join(" ");
const alerts: string[] = []; const t0 = performance.now(); const at = () => ((performance.now() - t0) / 1000).toFixed(2);
try {
  const [engine] = await open();
  const pe = via === "xpe" || kind === "magnet" ? all.map((a) => "&x.pe=" + a).join("") : "";
  const h = await ok("start", engine.start({ defer_storage: true, dynamic_selection: true, keep_discovering: true, magnet: "magnet:?" + topics + pe, output_path: join(dir, "o"), seed_after_download: {}, sequential_download: true, swarm: { peers_max: 64 }, timeout_ms: 4294967295, ...(kind === "torrent" ? { resume_existing: true, torrent } : {}), ...(env.PRIORITIES ? { file_priorities: Array(6).fill(4) } : {}) }));
  await ok("managed", engine.set_auto_managed(h, true));
  if (kind === "magnet") while (!(await ok("status", engine.torrent_status(h))).has_metadata) { if (performance.now() - t0 > 20000) throw new Error("no metadata"); await Bun.sleep(5); }
  const meta = at();
  await ok("admit", engine.admit_storage(h));
  if (env.SETTLE) await Bun.sleep(Number(env.SETTLE));
  if (via === "connect") for (const a of all) await ok("connect", engine.connect_peer(h, a));
  const t1 = performance.now(); let first = "";
  for (;;) {
    await Bun.sleep(5);
    const s = await ok("status", engine.torrent_status(h)), t = (performance.now() - t1) / 1000;
    const popped: any = await engine.pop_alerts(); const list = Array.isArray(popped.data) ? popped.data : popped.data?.alerts ?? popped.data?.events ?? [];
    for (const a of list) if (alerts.length < 90) alerts.push(at() + ":" + a.type + (a.error ? "=" + (a.error.code ?? a.error) : ""));
    if (!first && s.all_time_download_bytes > 0) first = t.toFixed(2);
    if (s.is_finished) { console.log("START", tag, "done", t.toFixed(2), "first", first); break; }
    if (t > 22) {
      console.log("START", tag, "STUCK");
      const peers: any = await engine.peer_info(h);
      console.log("DETAIL", tag, "meta", meta, "state", s.state, "progress", s.progress, "bytes", s.all_time_download_bytes, "peers", JSON.stringify(peers.data ?? peers.error).slice(0, 200), alerts.join(" ").slice(0, 3000));
      if (env.STACKS) await Bun.spawn(["sh", "-c", `sudo gdb -p ${process.pid} -batch -ex 'set pagination off' -ex 'thread apply all bt 40' > ${tmpdir()}/stacks-${process.pid} 2>&1; python3 temporary/stacks.py ${tmpdir()}/stacks-${process.pid} '${tag}'`], { stdout: "inherit", stderr: "inherit" }).exited;
      break;
    }
  }
} catch (e) { console.log("START", tag, "ERROR", String(e)); }
try { rmSync(dir, { recursive: true, force: true }); } catch {} process.exit(0);
