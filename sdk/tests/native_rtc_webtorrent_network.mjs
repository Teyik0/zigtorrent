import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { networkInterfaces } from "node:os";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const option = (name, fallback) =>
    process.argv.find((p) => p.startsWith(`--${name}=`))?.slice(name.length + 3) ?? fallback;
const probe = resolve(option("probe", ""));
const modules = resolve(option("modules", ""));
const bundle_path = resolve(option("webtorrent-reference", ""));
const direction = option("direction", "both");
const root = resolve(option("output", `/tmp/zt-native-rtc-${randomBytes(8).toString("hex")}`));
const bundle_sha256 = "db4dca98cd135c732eeffdede3cf5f8febd0585a0eba4dc4d1effa1b901f4c3d";
const direction_ms_max = 60_000;
const announces_max = 256;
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

const lan = Object.values(networkInterfaces())
    .flat()
    .find((entry) => entry && entry.family === "IPv4" && !entry.internal)?.address;
const log = { announces: 0, errors: [], lan, processes: [], results: {} };
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");

const tracker = new Tracker({ http: false, interval: 5000, stats: false, udp: false, ws: true });
tracker.on("error", (error) => log.errors.push(`tracker: ${error}`));
tracker.on("warning", (error) => log.errors.push(`tracker-warning: ${error}`));
tracker.ws.on("connection", (socket) =>
    socket.on("message", (bytes) => {
        log.announces += 1;
        const message = JSON.parse(bytes);
        if (message.offers?.length && !log.first_offer) {
            log.first_offer = message.offers[0].offer.sdp;
        }
        if (message.answer && !log.first_answer) {
            log.first_answer = message.answer.sdp;
        }
        if (log.announces > announces_max) {
            socket.close(1008, "announce quota");
        }
    })
);
await new Promise((accept) => tracker.listen(0, "127.0.0.1", accept));
const tracker_port = tracker.ws.address().port;
const tracker_url = `ws://127.0.0.1:${tracker_port}/announce`;
const client_options = {
    dht: false,
    lsd: false,
    natPmp: false,
    natUpnp: false,
    tracker: { rtcConfig: { iceServers: [] } },
    utp: false,
    webSeeds: false,
};

function pattern(length, salt) {
    const data = Buffer.alloc(length);
    for (let i = 0; i < data.length; i++) {
        data[i] = (i * 13 + salt) % 251;
    }
    return data;
}

function encode_torrent(data, name) {
    const pieces = [];
    for (let i = 0; i < data.length; i += 32_768) {
        pieces.push(
            createHash("sha1")
                .update(data.subarray(i, i + 32_768))
                .digest()
        );
    }
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${data.length}e4:name${name.length}:${name}` +
                `12:piece lengthi32768e6:pieces${pieces.length * 20}:`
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

function run_probe(args) {
    const child = spawn(probe, args, { stdio: ["ignore", "pipe", "pipe"] });
    const state = { child, events: [], stderr: "", stdout: "" };
    log.processes.push(state);
    let ready_accept;
    state.ready = new Promise((accept) => {
        ready_accept = accept;
    });
    child.stdout.on("data", (chunk) => {
        state.stdout += chunk;
        for (const line of chunk.toString().split("\n").filter(Boolean)) {
            const event = JSON.parse(line);
            state.events.push(event);
            if (event.event === "ready") {
                ready_accept(event);
            }
        }
    });
    child.stderr.on("data", (chunk) => {
        state.stderr += chunk;
    });
    state.exit = new Promise((accept) =>
        child.on("exit", (code, signal) => {
            ready_accept(null);
            accept({ code, signal });
        })
    );
    return state;
}

async function wait_swarm(info_hash, count) {
    for (let i = 0; i < 500; i++) {
        const swarm = tracker.torrents[info_hash];
        if (swarm && swarm.peers.length >= count) {
            return;
        }
        await new Promise((accept) => setTimeout(accept, 20));
    }
    throw new Error("SwarmRegistrationTimeout");
}

async function native_seed() {
    const data = pattern(512 * 1024, 17);
    const { torrent, info_hash } = encode_torrent(data, "native-seed.bin");
    await writeFile(`${root}/seed.torrent`, torrent);
    await writeFile(`${root}/seed.data`, data);
    const native = run_probe([
        "seed",
        tracker_url,
        `127.0.0.1:${tracker_port}`,
        `${lan}:0`,
        `${root}/seed.torrent`,
        `${root}/seed.data`,
        randomBytes(20).toString("hex"),
    ]);
    const ready = await bounded(native.ready, "NativeReady");
    assert(ready && ready.info_hash === info_hash, "NativeSeedNotReady");
    await wait_swarm(info_hash, 1);
    const client = new WebTorrent(client_options);
    client.on("error", (error) => log.errors.push(`leecher: ${error}`));
    try {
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
        const status = await bounded(native.exit, "NativeExit");
        return {
            expected_sha256: sha256(data),
            native_events: native.events,
            native_exit: status,
            native_stderr: native.stderr,
            passed:
                received.equals(data) &&
                status.code === 0 &&
                status.signal === null &&
                native.stderr === "",
            received_sha256: sha256(received),
        };
    } finally {
        native.child.kill("SIGKILL");
        await new Promise((accept) => client.destroy(accept));
    }
}

async function native_download() {
    const data = pattern(384 * 1024 + 77, 29);
    const client = new WebTorrent(client_options);
    client.on("error", (error) => log.errors.push(`seeder: ${error}`));
    let native = null;
    try {
        const handle = await bounded(
            new Promise((accept) =>
                client.seed(
                    new File([data], "webtorrent-seed.bin"),
                    { announce: [tracker_url], pieceLength: 32_768 },
                    accept
                )
            ),
            "WebTorrentSeed"
        );
        await writeFile(`${root}/download.torrent`, handle.torrentFile);
        await wait_swarm(handle.infoHash, 1);
        native = run_probe([
            "download",
            tracker_url,
            `127.0.0.1:${tracker_port}`,
            `${lan}:0`,
            `${root}/download.torrent`,
            `${root}/download.data`,
            randomBytes(20).toString("hex"),
        ]);
        const status = await bounded(native.exit, "NativeExit");
        const received =
            status.code === 0 ? await readFile(`${root}/download.data`) : Buffer.alloc(0);
        return {
            expected_sha256: sha256(data),
            native_events: native.events,
            native_exit: status,
            native_stderr: native.stderr,
            passed:
                received.equals(data) &&
                status.code === 0 &&
                status.signal === null &&
                native.stderr === "",
            received_sha256: sha256(received),
            uploaded: handle.uploaded,
        };
    } finally {
        native?.child.kill("SIGKILL");
        await new Promise((accept) => client.destroy(accept));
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
    if (direction === "both" || direction === "native-seed") {
        await attempt("native_seed", native_seed);
    }
    if (direction === "both" || direction === "native-download") {
        await attempt("native_download", native_download);
    }
} else {
    log.results.blocked = { error: "NoNonLoopbackIPv4ForLibdatachannel", passed: false };
}
await new Promise((accept) => tracker.close(accept));
const passed =
    Object.keys(log.results).length > 0 &&
    Object.values(log.results).every((result) => result.passed);
log.passed = passed;
log.processes = log.processes.map(({ stdout, stderr, events }) => ({ events, stderr, stdout }));
await writeFile(`${root}/result.json`, JSON.stringify(log, null, 2));
console.log(
    JSON.stringify({
        passed,
        results: Object.fromEntries(
            Object.entries(log.results).map(([key, value]) => [
                key,
                { error: value.error ?? value.native_stderr, passed: value.passed },
            ])
        ),
        root,
    })
);
process.exit(passed ? 0 : 1);
