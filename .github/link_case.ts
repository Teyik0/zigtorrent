import { createHash, randomBytes } from "node:crypto";
import { closeSync, linkSync, mkdirSync, mkdtempSync, openSync, readdirSync, readFileSync, readSync, rmSync, statSync, writeFileSync, writeSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const env = process.env, files_count = 60, file_bytes = 100_000, piece_bytes = 32_768, total_bytes = files_count * file_bytes;
const names = Array.from({ length: files_count }, (_, i) => `f${String(i).padStart(2, "0")}`);
const sleep = (ms: number) => Bun.sleep(ms);
const debug_change = env.DEBUG_CHANGE ?? "", debug_finished = env.DEBUG_FINISHED ?? "";
let last_engine_state = "none", last_linked = new Map<string, string>(), last_library = "";
const ok = async (label: string, p: any) => {
  const r = await p;
  if (r.error) throw Object.assign(new Error(`${label}: ${r.error.code ?? r.error.message}`), { code: r.error.code });
  return r.data;
};
const wait_file = async (path: string) => { for (let i = 0; i < 2000; i++) { if (await Bun.file(path).exists()) { await sleep(20); return Bun.file(path).text(); } await sleep(20); } throw new Error("no " + path); };
const sha = (path: string) => createHash("sha256").update(readFileSync(path)).digest("hex");
const progress_of = async (e: any, h: number): Promise<readonly bigint[]> => {
  const r = await e.file_progress(h);
  if (r.error?.code === "MetadataNotReady") return [];
  return ok("progress", r);
};
const sum_progress = (p: readonly bigint[]) => p.reduce((a, v) => a + Number(v), 0);
function flip(path: string, at = 0) {
  const fd = openSync(path, "r+"), b = Buffer.alloc(1);
  readSync(fd, b, 0, 1, at); b[0] = b[0]! ^ 255; writeSync(fd, b, 0, 1, at); closeSync(fd);
}
function make_line(version: string, case_name: string, fields: string[], line_result: string) {
  return `LINK ${env.LABEL} ${process.platform} ${version} ${case_name} ${line_result} | ${fields.join(" | ")}`;
}
function emit(version: string, case_name: string, result: string, error: string, links: string, fields: string[], line_result = result) {
  const line = make_line(version, case_name, fields, line_result);
  if (env.DIR) writeFileSync(join(env.DIR, "result.json"), JSON.stringify({ line, version, case: case_name, result, error, links }));
  process.exit(0);
}
function links_text(changed: string[], count: number) {
  return changed.length ? `LINK CHANGED ${changed.join(",")}` : `links unchanged ${count}/${count}`;
}
function changed_links(linked: Map<string, string>, library: string) {
  return [...linked.keys()].filter((name) => { try { return sha(join(library, name)) !== linked.get(name); } catch { return true; } });
}
function tracker(e: any, root: string, library: string, case_name: string) {
  const linked = new Map<string, string>();
  last_linked = linked; last_library = library;
  const link_finished = async (h: number, max: number) => {
    const r = await progress_of(e, h);
    for (const [i, name] of names.entries()) {
      if (linked.size >= max || linked.has(name) || Number(r[i]) !== file_bytes) continue;
      const target = join(library, name);
      linkSync(join(root, name), target);
      linked.set(name, sha(target));
      if (debug_change === "1" || debug_change === case_name) flip(target);
    }
  };
  return { linked, link_finished };
}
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
async function add(e: any, torrent: Uint8Array, output: string, priorities?: number[], resume?: Uint8Array, extra?: any) {
  const h = await ok("start", e.start({ defer_storage: true, dynamic_selection: true, keep_discovering: true, magnet: magnet(torrent), output_path: output, resume_existing: true, seed_after_download: {}, timeout_ms: 4294967295, torrent, ...(priorities ? { file_priorities: priorities } : {}), ...(resume ? { resume_data: resume } : {}), ...(extra ?? {}) }));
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
  const begun = performance.now();
  for (const end = begun + 80000; performance.now() < end; await sleep(100)) {
    const s = await ok("snapshot", e.snapshot(h));
    writeFileSync(env.DONE + ".state", `${s.state} ${s.verified_bytes} of ${s.total_bytes} at ${Math.round(performance.now() - begun)}ms peers ${s.active_peers ?? s.connected_peers ?? "?"} errors ${s.peer_errors}`);
    if (s.verified_bytes === s.total_bytes) { await Bun.write(env.DONE!, "done"); break; }
    await e.connect_peer(h, address);
  }
  await new Promise(() => {});
}
async function root_dir() {
  const entries = () => { try { return readdirSync(env.OUT!).filter((name) => !name.startsWith(".zigtorrent")); } catch { return []; } };
  for (let i = 0; i < 200 && entries().length === 0; i++) await sleep(20);
  const found = entries();
  return join(env.OUT!, found.length === 1 && !names.includes(found[0]!) ? found[0]! : "");
}
async function download() {
  const version = env.VERSION!, case_name = env.CASE!, address = await wait_file(env.AT!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const [e, own] = await open(), half = names.map((_, i) => (i < 30 ? 4 : 0)), whole = names.map(() => 4);
  const damage_at = case_name.endsWith("damaged") ? 50_000 : case_name.endsWith("damaged-edge") ? 0 : -1, on_tick = case_name.startsWith("tick"), partial = on_tick || case_name.startsWith("restart"), library = join(env.DIR!, "library");
  mkdirSync(library, { recursive: true });
  let h = await add(e, torrent, env.OUT!, partial ? half : undefined);
  await ok("limit", e.set_rate_limits({ download_limit_bytes_s: 1_500_000, upload_limit_bytes_s: -1 }, h));
  await ok("connect", e.connect_peer(h, address)); await Bun.write(env.DOWN!, own);
  const root = await root_dir(), { linked, link_finished } = tracker(e, root, library, case_name);
  let acted = false, prio_set = false, restarted = false, state: any, err = "", end = performance.now() + 45000;
  for (; performance.now() < end; await sleep(15)) {
    state = await ok("snapshot", e.snapshot(h)); last_engine_state = `${state.state}/${last_engine_state.split("/")[1] ?? "none"}`;
    if (state.error) err = state.error.code ?? state.error.message;
    if (state.state === "failed") break;
    if (!(partial && acted)) await link_finished(h, case_name === "one" ? 1 : case_name === "resume" ? 5 : files_count);
    if (case_name === "resume" && !acted && linked.size === 5) {
      acted = true; await ok("pause", e.pause(h)); await sleep(500); await ok("resume", e.resume(h)); await sleep(300); await e.connect_peer(h, address);
    }
    if (partial && !acted && linked.size === 30) {
      acted = true; await sleep(800);
      const damage = () => { if (damage_at < 0) return; const target = join(library, "f05"); flip(target, damage_at); linked.set("f05", sha(target)); };
      if (on_tick) { damage(); const r = await e.set_file_priorities(h, whole); if (r.error) { err = "set_file_priorities " + r.error.code; break; } prio_set = true; }
      else { await ok("remove", e.remove(h)); damage(); h = await add(e, torrent, env.OUT!, whole); restarted = true; }
      await sleep(300); await e.connect_peer(h, address);
    }
    const progress = await e.file_progress(h);
    if (!progress.error && sum_progress(progress.data) >= total_bytes) break;
  }
  const fsnap = await e.snapshot(h); if (!fsnap.error) { state = fsnap.data; if (state.error) err = state.error.code ?? state.error.message; }
  const progress = await e.file_progress(h), got = progress.error ? -1 : sum_progress(progress.data);
  let leecher = "";
  if (case_name === "one" || case_name === "all") { for (let i = 0; i < Number(env.LEECH_TICKS ?? 150) && !(await Bun.file(env.DONE!).exists()); i++) await sleep(100); leecher = (await Bun.file(env.DONE!).exists()) ? "leecher done" : "leecher NOT done"; try { leecher += " " + readFileSync(env.DONE + ".state", "utf8"); } catch {} }
  const same = names.filter((name) => { try { return Buffer.compare(readFileSync(join(root, name)), readFileSync(join(env.SOURCE!, name))) === 0; } catch { return false; } }).length;
  const kept = [...linked.keys()].filter((name) => { try { return Buffer.compare(readFileSync(join(library, name)), readFileSync(join(env.SOURCE!, name))) === 0; } catch { return false; } }).length;
  const status = await e.torrent_status(h), status_data = status.error ? null : status.data;
  last_engine_state = `${state?.state}/${status_data?.state}`;
  if (!err && status_data?.error) err = status_data.error;
  if (state?.state === "failed" && state.error) err = state.error.code ?? state.error.message;
  const changed = changed_links(linked, library);
  let result = got >= total_bytes ? "COMPLETE" : "STOPPED";
  const action_ok = case_name === "one" || case_name === "all" ? linked.size >= 1 : case_name === "resume" ? acted && linked.size >= 5 : on_tick ? prio_set && linked.size >= 30 : partial ? restarted && linked.size >= 30 : false;
  if (!action_ok) result = "VOID";
  if (changed.length || (result === "COMPLETE" && same !== files_count)) result = case_name === "tick-damaged" && !changed.length && same === files_count - 1 ? "UNSEEN" : "FAILED";
  const links = links_text(changed, linked.size);
  emit(version, case_name, result, err || "", changed.length ? links : `${linked.size}/${linked.size}`, [`state ${state?.state}/${status_data?.state}`, `error ${err || "none"}`, `bytes ${got} of ${total_bytes}`, `linked ${linked.size}`, links, `files identical ${same} library ${kept}`, `peer errors ${state?.peer_errors}`, ...(leecher ? [leecher] : [])]);
}
async function reopen1() {
  const version = env.VERSION!, case_name = env.CASE!, address = await wait_file(env.AT!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const [e, own] = await open(), library = join(env.DIR!, "library");
  mkdirSync(library, { recursive: true });
  const h = await add(e, torrent, env.OUT!);
  await ok("limit", e.set_rate_limits({ download_limit_bytes_s: 1_500_000, upload_limit_bytes_s: -1 }, h));
  await ok("connect", e.connect_peer(h, address)); await Bun.write(env.DOWN!, own);
  const root = await root_dir(), { linked, link_finished } = tracker(e, root, library, case_name);
  const force_finished = debug_finished === "1" || debug_finished === case_name;
  let state: any, err = "", end = performance.now() + 45000, stopped = false;
  for (; performance.now() < end; await sleep(10)) {
    state = await ok("snapshot", e.snapshot(h)); last_engine_state = `${state.state}/none`;
    if (state.error) err = state.error.code ?? state.error.message;
    if (state.state === "failed") break;
    const fp = await progress_of(e, h);
    const all_done = sum_progress(fp) >= total_bytes || Number(state.verified_bytes) >= total_bytes;
    if (force_finished) {
      if (all_done) { if (!linked.size) await link_finished(h, 1); stopped = true; break; }
    } else {
      await link_finished(h, 1);
      if (linked.size >= 1 && !all_done) {
        state = await ok("snapshot", e.snapshot(h));
        if (state.error) err = state.error.code ?? state.error.message;
        stopped = true; break;
      }
    }
  }
  const fp = await e.file_progress(h), all_finished = (!fp.error && sum_progress(fp.data) >= total_bytes) || Number(state?.verified_bytes ?? 0) >= total_bytes;
  if (!stopped || linked.size === 0 || all_finished) {
    const st = await e.torrent_status(h), sd = st.error ? null : st.data;
    last_engine_state = `${state?.state}/${sd?.state}`;
    const changed = changed_links(linked, library), result = changed.length ? "FAILED" : "VOID", links = links_text(changed, linked.size);
    const err_now = err || sd?.error || "";
    emit(version, case_name, result, err_now, changed.length ? links : `${linked.size}/${linked.size}`, [`state ${state?.state}/${sd?.state}`, `error ${err_now || "none"}`, `stop bytes ${Number(state?.verified_bytes ?? 0)} of ${total_bytes}`, `linked ${linked.size}`, links]);
    return;
  }
  const stop_bytes = Number(state?.verified_bytes ?? 0);
  const rd = await ok("save_resume_data", e.save_resume_data(h));
  await ok("close", e.close());
  writeFileSync(join(env.DIR!, "phase1.json"), JSON.stringify({ version, case_name, stop_bytes, linked: Object.fromEntries(linked), resume: Buffer.from(rd).toString("base64"), total: total_bytes }));
  process.exit(0);
}
async function reopen2() {
  const version = env.VERSION!, case_name = env.CASE!, address = await wait_file(env.AT!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const meta = JSON.parse(readFileSync(join(env.DIR!, "phase1.json"), "utf8"));
  const linked = new Map<string, string>(Object.entries(meta.linked)), library = join(env.DIR!, "library");
  const [e] = await open();
  const resume = case_name === "reopen" ? new Uint8Array(Buffer.from(meta.resume, "base64")) : undefined;
  const h = await add(e, torrent, env.OUT!, undefined, resume);
  await ok("limit", e.set_rate_limits({ download_limit_bytes_s: 1_500_000, upload_limit_bytes_s: -1 }, h));
  let connected = false, state: any, err = "", got = 0, end = performance.now() + 45000;
  const connect_now = async () => { const r = await e.connect_peer(h, address); if (!r.error) connected = true; };
  await connect_now();
  for (; performance.now() < end; await sleep(20)) {
    state = await ok("snapshot", e.snapshot(h));
    if (state.error) err = state.error.code ?? state.error.message;
    if (state.state === "failed") break;
    const fp = await progress_of(e, h);
    got = sum_progress(fp);
    if (got >= meta.total) break;
    if (!connected) await connect_now();
  }
  const fsnap = await e.snapshot(h); if (!fsnap.error) { state = fsnap.data; if (state.error) err = state.error.code ?? state.error.message; }
  const ffp = await e.file_progress(h); if (!ffp.error) got = sum_progress(ffp.data);
  const st = await e.torrent_status(h), sd = st.error ? null : st.data;
  last_engine_state = `${state?.state}/${sd?.state}`;
  if (!err && sd?.error) err = sd.error;
  if (state?.state === "failed" && state.error) err = state.error.code ?? state.error.message;
  const changed = changed_links(linked, library);
  let result = got >= meta.total ? "COMPLETE" : "STOPPED";
  if (!connected && !err && state?.state !== "failed") result = "VOID";
  const root = await root_dir(), same = names.filter((name) => { try { return sha(join(root, name)) === sha(join(env.SOURCE!, name)); } catch { return false; } }).length;
  if (changed.length || (result === "COMPLETE" && same !== files_count)) result = "FAILED";
  const links = links_text(changed, linked.size);
  emit(version, case_name, result, err || "", changed.length ? links : `${linked.size}/${linked.size}`, [`state ${state?.state}/${sd?.state}`, `error ${err || "none"}`, `bytes ${got} of ${meta.total}`, `linked ${linked.size}`, links, `files identical ${same}`, `stop bytes ${meta.stop_bytes} of ${meta.total}`, `resume ${resume ? "yes" : "no"}`, `peer errors ${state?.peer_errors}`]);
}
async function parts() {
  const version = env.VERSION!, case_name = env.CASE!, address = await wait_file(env.AT!), torrent = new Uint8Array(readFileSync(env.AT + ".torrent"));
  const [e, own] = await open(), half = names.map((_, i) => (i < 30 ? 4 : 0)), library = join(env.DIR!, "library");
  const mapping = names.map((name, i) => ({ file_index: i, path: name })), extra = { file_paths: mapping };
  mkdirSync(library, { recursive: true });
  let h = await add(e, torrent, env.OUT!, half, undefined, extra);
  await ok("limit", e.set_rate_limits({ download_limit_bytes_s: 1_500_000, upload_limit_bytes_s: -1 }, h));
  await ok("connect", e.connect_peer(h, address)); await Bun.write(env.DOWN!, own);
  const root = await root_dir(), { linked, link_finished } = tracker(e, root, library, case_name);
  let state: any, err = "", done30 = false, end = performance.now() + 45000;
  for (; performance.now() < end; await sleep(15)) {
    state = await ok("snapshot", e.snapshot(h));
    if (state.error) err = state.error.code ?? state.error.message;
    if (state.state === "failed") break;
    await link_finished(h, 30);
    const fp = await progress_of(e, h);
    done30 = names.slice(0, 30).every((_, i) => Number(fp[i]) === file_bytes);
    if (done30 && linked.size >= 30) break;
  }
  const folder = () => readdirSync(env.OUT!).sort().join(",");
  let parts_name = "";
  if (done30) for (let i = 0; i < 100 && !parts_name; i++) {
    parts_name = readdirSync(env.OUT!).find((name) => name.startsWith(".zigtorrent-") && name.endsWith(".parts")) ?? "";
    if (!parts_name) await sleep(20);
  }
  const pre_state = await e.snapshot(h), pre_sd0 = await e.torrent_status(h), pre_sd = pre_sd0.error ? null : pre_sd0.data;
  const pre_fp = await e.file_progress(h), pre_bytes = pre_fp.error ? -1 : sum_progress(pre_fp.data);
  if (!done30 || !parts_name) {
    last_engine_state = `${pre_state.error ? "error" : pre_state.data.state}/${pre_sd?.state}`;
    const changed = changed_links(linked, library), result = changed.length ? "FAILED" : "VOID", links = links_text(changed, linked.size);
    const err_now = err || pre_sd?.error || "";
    emit(version, case_name, result, err_now, changed.length ? links : `${linked.size}/${linked.size}`, [`state ${pre_state.error ? "error" : pre_state.data.state}/${pre_sd?.state}`, `error ${err_now || "none"}`, `bytes ${pre_bytes} of ${total_bytes}`, `linked ${linked.size}`, links, `parts ${!done30 ? "not-ready" : "no-parts"}`, `folder ${folder()}`]);
    return;
  }
  const parts_path = join(env.OUT!, parts_name);
  await ok("remove", e.remove(h));
  if (!(await Bun.file(parts_path).exists())) {
    last_engine_state = `${pre_state.error ? "error" : pre_state.data.state}/${pre_sd?.state}`;
    const changed = changed_links(linked, library), result = changed.length ? "FAILED" : "VOID", links = links_text(changed, linked.size);
    emit(version, case_name, result, err || pre_sd?.error || "", changed.length ? links : `${linked.size}/${linked.size}`, [`state ${pre_state.error ? "error" : pre_state.data.state}/${pre_sd?.state}`, `error ${err || pre_sd?.error || "none"}`, `bytes ${pre_bytes} of ${total_bytes}`, `linked ${linked.size}`, links, `parts no-parts-after-remove`, `folder ${folder()}`]);
    return;
  }
  const second = join(library, parts_name);
  linkSync(parts_path, second);
  const desc = () => { const st = statSync(second, { bigint: true }); return { inode: String(st.ino), size: String(st.size), sha: sha(second) }; };
  const before = desc();
  h = await add(e, torrent, env.OUT!, half, undefined, extra);
  await sleep(300); await e.connect_peer(h, address);
  const t_end = performance.now() + 15000;
  let last_sig = "", last_change = performance.now(), final_state: any = null, status_data: any = null, obs_err = "", prog = -1, fp0 = -1;
  while (performance.now() < t_end) {
    final_state = await ok("snapshot", e.snapshot(h));
    const st = await e.torrent_status(h); status_data = st.error ? null : st.data;
    const fp = await progress_of(e, h); prog = sum_progress(fp);
    if (fp0 < 0) fp0 = prog;
    if (final_state.error) obs_err = final_state.error.code ?? final_state.error.message;
    if (status_data?.error && !obs_err) obs_err = status_data.error;
    if (final_state.state === "failed" || final_state.error) break;
    if (final_state.state === "complete" || status_data?.is_finished) break;
    const sig = `${final_state.state}:${status_data?.state}:${final_state.verified_bytes}:${final_state.written_bytes}:${prog}`;
    if (sig !== last_sig) { last_sig = sig; last_change = performance.now(); }
    await sleep(100);
  }
  const fsnap = await ok("snapshot", e.snapshot(h));
  const st2 = await e.torrent_status(h); status_data = st2.error ? null : st2.data;
  const fp2 = await e.file_progress(h); prog = fp2.error ? prog : sum_progress(fp2.data);
  final_state = fsnap; last_engine_state = `${final_state.state}/${status_data?.state}`;
  if (final_state.error) obs_err = final_state.error.code ?? final_state.error.message;
  if (status_data?.error && !obs_err) obs_err = status_data.error;
  if (final_state.state === "failed" && !obs_err) obs_err = final_state.error?.code ?? final_state.error?.message ?? "Failed";
  const finished = final_state.state === "complete" || status_data?.is_finished === true;
  const active = final_state.state === "running" || ["checking_files", "checking_resume_data", "downloading"].includes(status_data?.state);
  const quiet_ms = performance.now() - last_change;
  let result = finished ? "COMPLETE" : obs_err ? "STOPPED" : active && quiet_ms > 3000 ? "STUCK" : "STOPPED";
  const changed = changed_links(linked, library);
  const after = desc(), parts_changed = before.inode !== after.inode || before.size !== after.size || before.sha !== after.sha;
  if (changed.length || parts_changed) result = "FAILED";
  const links = links_text(changed, linked.size);
  emit(version, case_name, result, obs_err, changed.length ? links : `${linked.size}/${linked.size}`, [`state ${final_state.state}/${status_data?.state}`, `error ${obs_err || "none"}`, `bytes ${prog} of ${total_bytes}`, `linked ${linked.size}`, links, `parts ${parts_name}`, `parts-link before inode ${before.inode} size ${before.size} sha ${before.sha} after inode ${after.inode} size ${after.size} sha ${after.sha} changed ${parts_changed ? "yes" : "no"}`, `parts progress ${fp0} to ${prog} quiet ${Math.round(quiet_ms)}ms`]);
}
async function main() {
  const root = mkdtempSync(join(tmpdir(), "link-")), source = join(root, "source"); mkdirSync(source);
  for (const name of names) writeFileSync(join(source, name), randomBytes(file_bytes));
  const versions = (env.VERSIONS ?? "v1,v2,hybrid").split(","), cases = (env.CASES ?? "one,all,resume,tick,restart,restart-damaged,restart-damaged-edge,tick-damaged,reopen,reopen-nodata,parts").split(",");
  const records: any[] = [];
  let n = 0;
  for (const version of versions) for (const case_name of cases) {
    const dir = join(root, String(n++)); mkdirSync(dir);
    const shared = { ...env, VERSION: version, CASE: case_name, SOURCE: source, DIR: dir, AT: join(dir, "seed"), DOWN: join(dir, "down"), DONE: join(dir, "done") };
    const run = (role: string, out: string) => Bun.spawn(["bun", import.meta.path], { env: { ...shared, ROLE: role, OUT: join(dir, out) }, stdout: "ignore", stderr: "ignore" });
    const others = [run("seed", "none")];
    if (case_name === "one" || case_name === "all") others.push(run("leech", "leech"));
    let rec: any = null, hung = false, role_code = 0;
    const run_role = async (role: string, out: string) => {
      let killed = false;
      const p = run(role, out);
      const timer = setTimeout(() => { killed = true; try { p.kill(9); } catch {} }, 90000);
      await p.exited; clearTimeout(timer);
      const rp = join(dir, "result.json");
      if (await Bun.file(rp).exists()) rec = JSON.parse(readFileSync(rp, "utf8"));
      hung = killed; role_code = p.exitCode ?? -1;
    };
    if (case_name === "reopen" || case_name === "reopen-nodata") {
      await run_role("reopen1", "out");
      if (!rec && !hung && await Bun.file(join(dir, "phase1.json")).exists()) await run_role("reopen2", "out");
    } else if (case_name === "parts") await run_role("parts", "out");
    else await run_role("download", "out");
    if (!rec) {
      const result = hung ? "HUNG" : "ERROR";
      const reason = hung ? "timeout" : `child exit ${role_code}`;
      const fields = ["state none", `error ${reason}`, "links unchanged 0/0"];
      rec = { line: make_line(version, case_name, fields, hung ? "HUNG" : `ERROR ${reason}`), version, case: case_name, result, error: reason, links: "0/0" };
    }
    records.push(rec);
    for (const p of others) { try { p.kill(9); } catch {} }
    await Promise.all(others.map((p) => p.exited));
    try { rmSync(dir, { recursive: true, force: true }); } catch {}
  }
  try { rmSync(root, { recursive: true, force: true }); } catch {}
  for (const r of records) console.log(r.line);
  console.log("| Version | Case | Result | Error | Links unchanged |");
  console.log("| --- | --- | --- | --- | --- |");
  for (const r of records) console.log(`| ${r.version} | ${r.case} | ${r.result} | ${r.error || "none"} | ${r.links} |`);
  const bad = records.filter((r) => !(r.result === "COMPLETE" || r.result === "UNSEEN" || (r.result === "STOPPED" && r.error) || (r.result === "VOID" && r.case === "parts" && r.version !== "v1")));
  console.log(`LINK SUMMARY ${records.length} results, ${bad.length} to look at: ${bad.map((r) => `${r.version} ${r.case} ${r.result}`).join(", ")}`);
  process.exit(bad.length ? 1 : 0);
}
const role = env.ROLE;
try { await (role === "seed" ? seed() : role === "leech" ? leech() : role === "download" ? download() : role === "reopen1" ? reopen1() : role === "reopen2" ? reopen2() : role === "parts" ? parts() : main()); }
catch (e: any) {
  if (!role || role === "seed" || role === "leech") { console.error(String(e)); process.exit(1); }
  const text = String(e), code = e?.code ? e.code : "";
  const changed = changed_links(last_linked, last_library), links = links_text(changed, last_linked.size);
  emit(env.VERSION!, env.CASE!, "ERROR", code || text, changed.length ? links : `${last_linked.size}/${last_linked.size}`, [`state ${last_engine_state}`, `error ${text}`, `linked ${last_linked.size}`, links], `ERROR ${text}`);
}
