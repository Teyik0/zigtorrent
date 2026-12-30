import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { fork } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { create_engine } from "@zigtorrent/sdk";
const label = `${process.argv.slice(2).join(" ")} ${process.platform} ${process.arch}`;
setTimeout(() => { console.log("LOAD", label, "TIMEOUT"); process.exit(1); }, 90000).unref();
const root = join(process.cwd(), "node_modules", "@zigtorrent", "sdk");
const { version } = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
if (version !== "0.1.6") throw new Error(`version ${version}`);
const ok = async (step, promise) => {
  const result = await promise;
  if (result?.error) throw new Error(`${step}: ${result.error.code ?? result.error.message}`);
  return result?.data;
};
const open = async () => {
  const engine = await ok("create", create_engine({ capacity: { active_transfers_max: 4, download_peers_max: 8, seed_peers_max: 8, transfers_max: 8 }, network_autostart: false }));
  await ok("settings", engine.apply_settings({ enable_dht: false, enable_lsd: false, enable_natpmp: false, enable_upnp: false, zt_enable_pcp: false }));
  const listening = await ok("listen", engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
  return [engine, listening.bound_address];
};
const magnet = (torrent, format) => {
  const text = Buffer.from(torrent).toString("latin1");
  const end = format === "v1" ? torrent.length - 1 : text.lastIndexOf("12:piece layers");
  const info = torrent.subarray(text.indexOf("4:infod") + 6, end);
  const hash = (name) => createHash(name).update(info).digest("hex");
  const topics = [];
  if (format !== "v2") topics.push(`xt=urn:btih:${hash("sha1")}`);
  if (format !== "v1") topics.push(`xt=urn:btmh:1220${hash("sha256")}`);
  return `magnet:?${topics.join("&")}`;
};
const formats = ["v1", "v2", "hybrid"];
if (process.argv[2] === "seed") {
  const source = process.argv[3];
  const [seed, address] = await open();
  const torrents = [];
  for (const version of formats) {
    const torrent = await ok("torrent", seed.create_torrent({ path: source, piece_length_bytes: 262144, version }));
    await ok("seed", seed.start_seed({ announce_trackers: false, source_path: source, torrent }));
    torrents.push(Buffer.from(torrent).toString("base64"));
  }
  process.on("message", async () => {
    await ok("close", seed.close());
    process.exit(0);
  });
  process.send({ address, torrents });
} else {
  const folder = mkdtempSync(join(tmpdir(), "load-"));
  const source = join(folder, "source");
  const content = randomBytes(8 * 1024 * 1024 + 12345);
  mkdirSync(source);
  writeFileSync(join(source, "a"), content.subarray(0, 3000000));
  writeFileSync(join(source, "b"), content.subarray(3000000));
  const child = fork(process.argv[1], ["seed", source]);
  const { address, torrents } = await new Promise((resolve, reject) => {
    child.once("message", resolve);
    child.once("exit", (code) => reject(new Error(`seed ended with ${code}`)));
  });
  const [client] = await open();
  for (const [index, format] of formats.entries()) {
    const torrent = new Uint8Array(Buffer.from(torrents[index], "base64"));
    const output = join(folder, format);
    const handle = await ok("start", client.start({ keep_discovering: true, magnet: magnet(torrent, format), output_path: output, seed_after_download: {}, timeout_ms: 60000, torrent }));
    await ok("connect", client.connect_peer(handle, address));
    while (!(await ok("status", client.torrent_status(handle))).is_finished) await new Promise((r) => setTimeout(r, 20));
    if (!Buffer.concat([readFileSync(join(output, "a")), readFileSync(join(output, "b"))]).equals(content)) throw new Error(`${format} content differs`);
  }
  await ok("close", client.close());
  const ended = new Promise((resolve) => child.once("exit", resolve));
  child.send("close");
  if ((await ended) !== 0) throw new Error("seed close failed");
  console.log("LOADED", label, "version", version, "v1 v2 hybrid transferred");
  process.exit(0);
}
