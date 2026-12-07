import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { networkInterfaces } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const option = (name, fallback) =>
    process.argv.find((p) => p.startsWith(`--${name}=`))?.slice(name.length + 3) ?? fallback;
const addon = resolve(option("addon", "zig-out/lib/zigtorrent.node"));
const modules = resolve(option("modules", "node_modules"));
const bundle_path = resolve(option("webtorrent-reference", ""));
const root = resolve(
    option("output", `/tmp/zt-webtorrent-engine-${randomBytes(8).toString("hex")}`)
);
const bundle_sha256 = "db4dca98cd135c732eeffdede3cf5f8febd0585a0eba4dc4d1effa1b901f4c3d";
const direction_ms_max = 60_000;
const piece_bytes = 32_768;
await mkdir(root, { recursive: true });

globalThis.self = globalThis;
globalThis.window = globalThis;
globalThis.location = new URL("http://127.0.0.1/");
await import(pathToFileURL(`${modules}/webrtc-polyfill/polyfill.js`).href);
const { default: Tracker } = await import(
    pathToFileURL(`${modules}/bittorrent-tracker/server.js`).href
);
const bundle = await readFile(bundle_path);
assert.equal(createHash("sha256").update(bundle).digest("hex"), bundle_sha256);
const { default: WebTorrent } = await import(pathToFileURL(bundle_path).href);
const binding = await import("../src/bun/index.ts");

const lan = Object.values(networkInterfaces())
    .flat()
    .find((entry) => entry && entry.family === "IPv4" && !entry.internal)?.address;
const log = { errors: [], lan, results: {} };
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");
const tracker = new Tracker({ http: false, interval: 5000, stats: false, udp: false, ws: true });
tracker.on("error", (error) => log.errors.push(`tracker: ${error}`));
tracker.on("warning", (error) => log.errors.push(`tracker-warning: ${error}`));
await new Promise((accept) => tracker.listen(0, "127.0.0.1", accept));
const tracker_url = `ws://127.0.0.1:${tracker.ws.address().port}/announce`;
const client_options = {
    dht: false,
    lsd: false,
    natPmp: false,
    natUpnp: false,
    tracker: { rtcConfig: { iceServers: [] } },
    utp: false,
    webSeeds: false,
};

function unwrap(result) {
    assert.equal(
        result.error,
        null,
        JSON.stringify(result.error, (_, value) =>
            typeof value === "bigint" ? String(value) : value
        )
    );
    return result.data;
}

function pattern(length, salt) {
    const data = Buffer.alloc(length);
    for (let i = 0; i < data.length; i++) {
        data[i] = (i * 13 + salt) % 251;
    }
    return data;
}

function encode_torrent(data, name) {
    const pieces = [];
    for (let i = 0; i < data.length; i += piece_bytes) {
        pieces.push(
            createHash("sha1")
                .update(data.subarray(i, i + piece_bytes))
                .digest()
        );
    }
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${data.length}e4:name${name.length}:${name}` +
                `12:piece lengthi${piece_bytes}e6:pieces${pieces.length * 20}:`
        ),
        ...pieces,
        Buffer.from("e"),
    ]);
    const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
    return { info_hash: createHash("sha1").update(info).digest("hex"), torrent };
}

function bounded(promise, label) {
    let timer;
    const limit = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${label}Timeout`)), direction_ms_max);
    });
    return Promise.race([promise, limit]).finally(() => clearTimeout(timer));
}

async function wait_swarm(info_hash, count) {
    for (let i = 0; i < 1500; i++) {
        const swarm = tracker.torrents[info_hash];
        if (swarm && swarm.peers.length >= count) {
            return;
        }
        await delay(20);
    }
    throw new Error("SwarmRegistrationTimeout");
}

async function open_engine() {
    const engine = unwrap(await binding.create_bun_engine(addon, { network_autostart: false }));
    const configured = unwrap(await engine.set_rtc_trackers({ trackers: [tracker_url] }));
    assert.equal(configured.trackers, 1);
    return engine;
}

async function rtc_peer(engine, handle) {
    const peers = unwrap(await engine.peer_info(handle));
    return peers.some((peer) => peer.connection_type === "rtc");
}

async function engine_seed() {
    const data = pattern(512 * 1024, 17);
    const { torrent, info_hash } = encode_torrent(data, "engine-seed.bin");
    const source_path = join(root, "engine-seed.bin");
    await writeFile(source_path, data);
    const engine = await open_engine();
    const client = new WebTorrent(client_options);
    client.on("error", (error) => log.errors.push(`leecher: ${error}`));
    try {
        unwrap(await engine.listen_tcp({ listen_address: "0.0.0.0:0" }));
        const seed = unwrap(await engine.start_seed({ source_path, torrent }));
        await wait_swarm(info_hash, 1);
        let seen = false;
        const watching = new AbortController();
        const watcher = (async () => {
            while (!watching.signal.aborted) {
                seen ||= await rtc_peer(engine, seed);
                await delay(20);
            }
        })();
        const received = await bounded(
            new Promise((accept, reject) => {
                client.add(torrent, { announce: [tracker_url] }, (handle) => {
                    handle.on("error", reject);
                    handle.on("done", async () => {
                        accept(Buffer.from(await handle.files[0].arrayBuffer()));
                    });
                });
            }),
            "WebTorrentDownload"
        );
        await delay(200);
        watching.abort();
        await watcher;
        const rtc = unwrap(await engine.rtc_snapshot());
        const snapshot = unwrap(await engine.snapshot(seed));
        unwrap(await engine.remove(seed));
        return {
            engine_rtc_peer: seen,
            engine_uploaded_bytes: String(snapshot.uploaded_bytes),
            expected_sha256: sha256(data),
            passed: received.equals(data) && seen && rtc.bytes_outbound >= BigInt(data.length),
            received_sha256: sha256(received),
            rtc_bytes_outbound: String(rtc.bytes_outbound),
        };
    } finally {
        await new Promise((accept) => client.destroy(accept));
        unwrap(await engine.close());
    }
}

async function seeded_by_webtorrent(client, data) {
    return await bounded(
        new Promise((accept) =>
            client.seed(
                new File([data], "webtorrent-seed.bin"),
                { announce: [tracker_url], pieceLength: piece_bytes },
                accept
            )
        ),
        "WebTorrentSeed"
    );
}

async function engine_download() {
    const data = pattern(384 * 1024 + 77, 29);
    const client = new WebTorrent(client_options);
    client.on("error", (error) => log.errors.push(`seeder: ${error}`));
    const engine = await open_engine();
    try {
        const seeded = await seeded_by_webtorrent(client, data);
        await wait_swarm(seeded.infoHash, 1);
        const output_path = join(root, "engine-download.bin");
        const handle = unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btih:${seeded.infoHash}`,
                output_path,
                torrent: new Uint8Array(seeded.torrentFile),
            })
        );
        let seen = false;
        const finish = Date.now() + direction_ms_max;
        for (;;) {
            seen ||= await rtc_peer(engine, handle);
            const snapshot = unwrap(await engine.snapshot(handle));
            if (snapshot.state === "failed") {
                const rtc = unwrap(await engine.rtc_snapshot());
                const batch = unwrap(await engine.pop_alerts());
                log.alerts = JSON.stringify(batch, (_, value) =>
                    typeof value === "bigint" ? String(value) : value
                ).slice(0, 6000);
                throw new Error(
                    `EngineDownloadFailed ${snapshot.error?.message} ` +
                        `started=${rtc.sessions_started} connected=${rtc.sessions_connected} ` +
                        `failed=${rtc.sessions_failed} last=${rtc.last_failure?.code}`
                );
            }
            if (snapshot.state === "complete" || snapshot.phase === "seeding") {
                break;
            }
            if (Date.now() > finish) {
                throw new Error(`EngineDownloadTimeout ${snapshot.verified_bytes}`);
            }
            await delay(20);
        }
        const received = await readFile(output_path);
        const rtc = unwrap(await engine.rtc_snapshot());
        unwrap(await engine.remove(handle));
        return {
            engine_rtc_peer: seen,
            expected_sha256: sha256(data),
            passed: received.equals(data) && seen && rtc.bytes_inbound >= BigInt(data.length),
            received_sha256: sha256(received),
            rtc_bytes_inbound: String(rtc.bytes_inbound),
            webtorrent_uploaded: seeded.uploaded,
        };
    } finally {
        await new Promise((accept) => client.destroy(accept));
        unwrap(await engine.close());
    }
}

async function attempt(name, run) {
    try {
        log.results[name] = await run();
    } catch (error) {
        log.results[name] = { error: String(new Object(error).stack ?? error), passed: false };
    }
}

if (lan) {
    await attempt("engine_seed", engine_seed);
    await attempt("engine_download", engine_download);
} else {
    log.results.blocked = { error: "NoNonLoopbackIPv4ForLibdatachannel", passed: false };
}
await new Promise((accept) => tracker.close(accept));
const passed = Object.values(log.results).every((result) => result.passed);
log.passed = passed;
await writeFile(join(root, "result.json"), JSON.stringify(log, null, 2));
console.log(
    JSON.stringify({
        passed,
        results: Object.fromEntries(
            Object.entries(log.results).map(([key, value]) => [
                key,
                { error: value.error, passed: value.passed },
            ])
        ),
        root,
    })
);
if (passed) {
    await rm(root, { force: true, recursive: true });
}
process.exit(passed ? 0 : 1);
