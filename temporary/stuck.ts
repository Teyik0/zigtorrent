import { connect } from "node:net";
import { readdirSync, readFileSync } from "node:fs";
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
if (env.OTHERSEED) {
  const [e, address] = await open();
  const torrent = await ok("torrent", e.create_torrent({ path: env.SOURCE2, piece_length_bytes: 262144, version: "v1" }));
  const h = await ok("seed", e.start_seed({ announce_trackers: false, source_path: env.SOURCE2, torrent }));
  await Bun.write(env.OTHERSEED + ".torrent", torrent); await Bun.write(env.OTHERSEED, address);
  for (;;) { await Bun.sleep(200); const s = await ok("snapshot", e.snapshot(h)); await Bun.write(env.OTHERSEED + ".up", String(s.uploaded_bytes)); }
}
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
const dir = env.DIR ?? mkdtempSync(join(tmpdir(), "stuck-")), action = env.ACTION!, dynamic = env.DYNAMIC !== "0";
const tag = [env.LABEL, version, dynamic ? "dynamic" : "plain", "peer=" + (env.PEER ?? "raw"), "seeds" + seeds, env.KILLFILE ? "seedskilled" : "seedsup", "wait" + (env.WAIT ?? 0), action].join(" ");
const mib = (n: any) => (Number(n) / 1048576).toFixed(1);
const hang = Symbol("hang");
const timed = async (p: Promise<any>, ms = 20000) => { const t = performance.now(); const r = await Promise.race([p, Bun.sleep(ms).then(() => hang)]); return { hung: r === hang, r: r as any, ms: Math.round(performance.now() - t) }; };
const say = (...a: any[]) => console.log("STUCK", tag, "|", ...a);
const listing = (d: string): string[] => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? listing(join(d, e.name)) : [join(d, e.name)]));
const hash = (f: string) => createHash("sha1").update(readFileSync(f)).digest("hex");
const same = () => {
  try {
    const want = readdirSync(env.SOURCE!).map((f) => hash(join(env.SOURCE!, f))).sort().join();
    return listing(join(dir, "o")).map(hash).sort().join() === want;
  } catch (e) { return String(e); }
};
const stacks = async () => {
  if (!env.STACKS) return;
  const file = `${tmpdir()}/stacks-${process.pid}`;
  await Bun.spawn(["sh", "-c", `sudo gdb -p ${process.pid} -batch -ex 'set pagination off' -ex 'thread apply all bt 40' > ${file} 2>&1; python3 temporary/stacks.py ${file} '${tag}'`], { stdout: "inherit", stderr: "inherit" }).exited;
};
const options = () => ({
  keep_discovering: true, magnet: "magnet:?" + topics, output_path: join(dir, "o"), resume_existing: true, torrent, swarm: { peers_max: 64 }, timeout_ms: 4294967295,
  ...(dynamic ? { defer_storage: true, dynamic_selection: true, seed_after_download: {}, sequential_download: true } : {}),
});
const begin = async (engine: any) => {
  const h = await ok("start", engine.start(options()));
  if (dynamic) { await ok("managed", engine.set_auto_managed(h, true)); await ok("admit", engine.admit_storage(h)); }
  return h;
};
const snap = async (engine: any, h: number) => ok("snapshot", engine.snapshot(h));
const finish = async (engine: any, h: number, what: string) => {
  await Bun.sleep(3000);
  const kept = await snap(engine, h);
  for (const a of all) await engine.connect_peer(h, a);
  const t = performance.now();
  let s: any;
  for (;;) {
    await Bun.sleep(100);
    s = await snap(engine, h);
    if (s.verified_bytes === s.total_bytes || performance.now() - t > 45000) break;
  }
  await Bun.sleep(500);
  const end = s.verified_bytes === s.total_bytes ? "FINISHED" : "NOT FINISHED " + mib(s.verified_bytes);
  say(what, "| kept", mib(kept.verified_bytes), kept.state, kept.phase, "| then", end, "in", ((performance.now() - t) / 1000).toFixed(1) + " s", "| files identical", same());
};
const poke = (port: number) => {
  if (env.PEER === "libtorrent") {
    Bun.spawn(["python3", "temporary/lt.py", `${env.SEEDS_AT}0.torrent`, String(port), dir], { stdout: "inherit", stderr: "inherit" });
    return;
  }
  const id = createHash(version === "v2" ? "sha256" : "sha1").update(info).digest().subarray(0, 20);
  const payload = Buffer.from("d1:md11:ut_metadatai3e6:ut_pexi1ee" + (env.PEER === "noport" ? "" : "1:pi6881e") + "e");
  const frame = Buffer.concat([Buffer.alloc(4), Buffer.from([20, 0]), payload]);
  frame.writeUInt32BE(payload.length + 2, 0);
  const socket = connect(port, "127.0.0.1");
  let got = 0, sent = false;
  socket.on("error", (e) => say("peer socket", String(e)));
  socket.on("data", (d) => { got += d.length; if (got >= 68 && !sent) { sent = true; socket.write(frame); } });
  socket.write(Buffer.concat([Buffer.from([19]), Buffer.from("BitTorrent protocol"), Buffer.from([0, 0, 0, 0, 0, 0x10, 0, 0]), id, Buffer.from("-XX0001-abcdefghijkl")]));
};
const other = async (engine: any) => {
  if (!env.OTHER) return null;
  while (!(await Bun.file(env.OTHER).exists())) await Bun.sleep(50);
  await Bun.sleep(100);
  const bytes = new Uint8Array(await Bun.file(env.OTHER + ".torrent").arrayBuffer()), text = Buffer.from(bytes).toString("latin1");
  const hash = createHash("sha1").update(bytes.subarray(text.indexOf("4:infod") + 6, bytes.length - 1)).digest("hex");
  const h = await ok("other", engine.start({ defer_storage: true, dynamic_selection: true, keep_discovering: true, magnet: "magnet:?xt=urn:btih:" + hash, output_path: join(dir, "other"), resume_existing: true, seed_after_download: {}, torrent: bytes, timeout_ms: 4294967295 }));
  await ok("other managed", engine.set_auto_managed(h, true)); await ok("other admit", engine.admit_storage(h));
  await ok("other limit", engine.set_rate_limits({ download_limit_bytes_s: 1048576, upload_limit_bytes_s: -1 }, h));
  await Bun.sleep(1500);
  await ok("other connect", engine.connect_peer(h, await Bun.file(env.OTHER).text()));
  return h;
};
const sent = async () => Number(await Bun.file(env.OTHER + ".up").text());
const rate = async (label: string, ms = 8000) => { if (!env.OTHER) return; const a = await sent(); await Bun.sleep(ms); const b = await sent(); say("OTHER v1 torrent", label, "received", mib(b - a), "MiB in", ms / 1000 + " s"); };
try {
  const [engine, own] = await open();
  if (action === "restart") { await finish(engine, await begin(engine), "new process"); process.exit(0); }
  const h = await begin(engine);
  await ok("limit", engine.set_rate_limits({ download_limit_bytes_s: 4194304, upload_limit_bytes_s: 0 }, h));
  await Bun.sleep(1500);
  for (const a of all) await ok("connect", engine.connect_peer(h, a));
  const t0 = performance.now();
  let s: any;
  for (;;) {
    await Bun.sleep(50);
    s = await snap(engine, h);
    if (s.verified_bytes >= 8388608n) break;
    if (performance.now() - t0 > 20000) { say("NO DATA BEFORE THE PEER", mib(s.verified_bytes)); process.exit(0); }
  }
  const second_torrent = await other(engine);
  await rate("before the peer", 4000);
  const before = (await snap(engine, h)).verified_bytes;
  poke(Number(own.split(":").pop()));
  await Bun.sleep(4000);
  const first = await snap(engine, h);
  await Bun.sleep(6000);
  const second = await snap(engine, h);
  const frozen = first.verified_bytes === second.verified_bytes && first.received_bytes === second.received_bytes;
  say("before", mib(before), "after 4 s", mib(first.verified_bytes), "after 10 s", mib(second.verified_bytes), frozen ? "FROZEN" : "NOT FROZEN", second.state, "error", second.error?.code ?? null, "active", second.active_connections);
  await rate("while the first is frozen");
  if (env.KILLFILE) { await Bun.write(env.KILLFILE, "x"); await Bun.sleep(500); }
  if (env.WAIT) {
    await Bun.sleep(Number(env.WAIT));
    const later = await snap(engine, h);
    say("after the wait", mib(later.verified_bytes), later.verified_bytes === second.verified_bytes ? "STILL FROZEN" : "MOVED", later.state);
  }
  if (action === "crash") { say("process killed"); await Bun.sleep(200); process.kill(process.pid, "SIGKILL"); await Bun.sleep(5000); }
  if (env.OTHER) setTimeout(() => void rate("after calling " + action), 2000);
  const done = await timed(action === "pause" ? engine.pause(h) : action === "remove" ? engine.remove(h) : engine.close());
  say(action, done.hung ? "HANGS (20 s)" : "returned in " + done.ms + " ms " + (done.r.error?.code ?? "ok"));
  if (done.hung) {
    const shot = await timed(engine.snapshot(h), 3000);
    say("snapshot during the hang", shot.hung ? "HANGS" : "answers");
    if (second_torrent !== null) {
      const look = await timed(engine.snapshot(second_torrent), 3000), stop = await timed(engine.pause(second_torrent), 5000);
      say("OTHER v1 torrent: snapshot", look.hung ? "HANGS" : "answers", "pause", stop.hung ? "HANGS" : "answers");
      await rate("30 s after calling " + action);
    }
    await stacks();
    process.exit(0);
  }
  if (env.KILLFILE) process.exit(0);
  if (action === "pause") {
    await ok("limit", engine.set_rate_limits({ download_limit_bytes_s: -1, upload_limit_bytes_s: -1 }, h));
    await ok("resume", engine.resume(h));
    await finish(engine, h, "pause and resume");
  } else if (action === "remove") await finish(engine, await begin(engine), "remove and add again");
  else { const [next] = await open(); await finish(next, await begin(next), "close and open again"); }
} catch (e) { say("ERROR", String(e)); }
process.exit(0);
