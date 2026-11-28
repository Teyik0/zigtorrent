import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { createServer as http_server } from "node:http";
import { createServer as https_server } from "node:https";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const option = (name, fallback) => process.argv.find((v) => v.startsWith(`--${name}=`))
    ?.slice(name.length + 3) ?? fallback;
const probe = resolve(option("probe", "zig-out/bin/tracker-probe"));
const reference = resolve(option("reference", process.env.ZIGTORRENT_TRACKER_REFERENCE ?? ""));
assert(option("reference") || process.env.ZIGTORRENT_TRACKER_REFERENCE,
    "Pass --reference with bittorrent-tracker 11.2.3");
const requested_output = option("output");
const root = requested_output ? resolve(requested_output) :
    await mkdtemp("/tmp/zigtorrent-native-tracker-");
const source_hashes = {
    "lib/common.js": "14271749d935144029e204d4412ced7ddaca286432bab7a046a9851d4afaa7dc",
    "lib/server/parse-websocket.js":
        "7b0caaec758cb9b454079e5e0fbe7616213d04a49c8a35caeca857869e3ca27e",
    "lib/server/swarm.js": "4fed09c837e1acbbb988b4cd442ef57987b7a6cec79a873ac2f3bbabadd62b88",
    "server.js": "011de1811a1d4136781e297b9bf92eeddc9fdcf2b1b75b7aed236584e2b83522",
};
const hash = (value) => createHash("sha256").update(value).digest("hex");
for (const [name, expected] of Object.entries(source_hashes)) {
    assert.equal(hash(await readFile(`${reference}/${name}`)), expected, name);
}
const manifest = JSON.parse(await readFile(`${reference}/package.json`));
assert.equal(manifest.name, "bittorrent-tracker");
assert.equal(manifest.version, "11.2.3");
const { default: Tracker } = await import(pathToFileURL(`${reference}/server.js`).href);
const ws_reference = resolve(option("ws-reference",
    "docs/verification/native-websocket/reference/ws"));
const { WebSocket } = await import(pathToFileURL(`${ws_reference}/wrapper.mjs`).href);
const probe_hash = hash(await readFile(probe));
if (requested_output) await mkdir(root, { recursive: false });
console.log(JSON.stringify({ event: "evidence", output: root }));
const results = [];
const identity = { info_hash: "\x80".repeat(20), peer_id: "\x7f".repeat(20) };
const offer_id = "\x81".repeat(20);
const native_id = "\xff".repeat(20);

function bounded(promise, ms = 12000) {
    let timer;
    return Promise.race([promise, new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("ReferenceDeadline")), ms);
    })]).finally(() => clearTimeout(timer));
}

function description(kind, mid = "data") {
    return "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n" +
        `a=group:BUNDLE ${mid}\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n` +
        `c=IN IP4 0.0.0.0\r\na=mid:${mid}\r\na=ice-ufrag:abcd\r\n` +
        "a=ice-pwd:abcdefghijklmnopqrstuv\r\na=fingerprint:sha-256 " +
        Array(32).fill("01").join(":") + "\r\n" +
        `a=setup:${kind === "offer" ? "actpass" : "active"}\r\n` +
        "a=sctp-port:5000\r\na=max-message-size:65536\r\n" +
        "a=candidate:1 1 UDP 2130706431 127.0.0.1 9 typ host\r\na=end-of-candidates\r\n";
}

function pem(label, bytes) {
    return `-----BEGIN ${label}-----\n${bytes.toString("base64").match(/.{1,64}/gu)
        .join("\n")}\n-----END ${label}-----\n`;
}

async function server_options(family) {
    const certificate = family === "ip4" ? "sdk/tests/fixtures/leaf.der" :
        option("leaf6", "docs/verification/native-websocket/fixtures/leaf6.der");
    return {
        cert: pem("CERTIFICATE", await readFile(certificate)) +
            pem("CERTIFICATE", await readFile("sdk/tests/fixtures/issuer.der")),
        key: pem("PRIVATE KEY", Buffer.concat([
            Buffer.from("302e020100300506032b657004220420", "hex"), Buffer.alloc(32, 3),
        ])),
        ciphers: "TLS_AES_128_GCM_SHA256", ecdhCurve: "X25519", sigalgs: "ed25519",
        minVersion: "TLSv1.3", maxVersion: "TLSv1.3", ALPNProtocols: ["http/1.1"],
        handshakeTimeout: 2000,
    };
}

function launch(args) {
    const child = spawn(probe, args, { stdio: ["ignore", "pipe", "pipe"] });
    const result = { child, stdout: "", stderr: "", killed: false };
    for (const name of ["stdout", "stderr"]) child[name].on("data", (bytes) => {
        result[name] += bytes.toString();
        if (result[name].length > 131072) child.kill("SIGKILL");
    });
    result.closed = new Promise((accept, reject) => {
        child.once("error", reject);
        child.once("close", (code, signal) => accept({ code, signal }));
    });
    return result;
}

function announce(extra = {}) {
    return { ...identity, action: "announce", uploaded: 0, downloaded: 0, left: 0,
        numwant: 0, offers: [], ...extra };
}

function reply(mode) {
    return { type: "answer", sdp: mode === "badsdp" ? "invalid-sdp" :
        description("answer", mode === "wrongmid" ? "other" : "data") };
}

function inject_noise(socket, role) {
    const base = { action: "announce", info_hash: identity.info_hash, peer_id: identity.peer_id,
        offer_id, answer: reply("normal") };
    const packets = [
        { ...base, info_hash: "X".repeat(20) },
        { ...base, peer_id: native_id },
        { ...base, action: "scrape" },
    ];
    if (role === "offerer") packets.push({ ...base, offer_id: "Z".repeat(20) });
    else packets.push({ ...base });
    for (const packet of packets) socket.send(JSON.stringify(packet));
}

function attach_observers(tracker, record, context) {
    tracker.on("error", (err) => record.errors.push(String(err)));
    tracker.on("warning", (err) => record.warnings.push(String(err)));
    tracker.ws.on("connection", (socket, request) => {
        context.sockets.add(socket);
        socket.on("close", () => context.sockets.delete(socket));
        socket.on("message", (bytes) => {
            assert(record.announces.length < 64);
            const packet = JSON.parse(bytes);
            record.announces.push(packet);
            if (packet.peer_id === native_id) context.native_socket = socket;
        });
        if (request.socket.encrypted) record.tls.push({
            protocol: request.socket.getProtocol(), cipher: request.socket.getCipher().name,
        });
    });
}

function start_native_flow(tracker, peer, context, role, mode) {
    tracker.on("start", (peer_id) => {
        if (peer_id !== Buffer.from(native_id, "latin1").toString("hex")) return;
        const socket = context.native_socket;
        assert(socket);
        if (mode === "binary") return socket.send(Buffer.from("{}"));
        if (mode === "failure") return socket.send(JSON.stringify({
            action: "announce", "failure reason": "reference-denied",
        }));
        if (mode === "disconnect") return socket.close(1000, "reference-stop");
        if (mode === "ignore") inject_noise(socket, role);
        if (role === "seed") peer.send(JSON.stringify(announce({
            event: "started", left: 512, numwant: 1,
            offers: [{ offer_id, offer: { type: "offer", sdp: mode === "badsdp" ?
                "invalid-sdp" : description("offer", mode === "wrongmid" ? "other" : "data") } }],
        })));
    });
    peer.on("message", (bytes) => {
        assert(context.received.length < 64);
        const packet = JSON.parse(bytes);
        context.received.push(packet);
        if (role === "offerer" && packet.offer &&
            !["binary", "failure", "disconnect"].includes(mode)) {
            assert.equal(packet.peer_id, native_id);
            assert.equal(packet.offer_id, offer_id);
            assert.equal(hash(packet.offer.sdp), hash(description("offer")));
            peer.send(JSON.stringify(announce({
                answer: reply(mode), to_peer_id: native_id, offer_id: packet.offer_id,
            })));
        }
    });
}

function verify_success(native, record, context, role, mode) {
    assert.equal(native.stderr, "");
    const reports = native.stdout.trim().split("\n").map((value) => JSON.parse(value));
    assert.equal(reports.length, 2);
    assert.equal(reports[0].event, "signal");
    assert.equal(reports[0].kind, role === "seed" ? "offer" : "answer");
    assert.equal(reports[0].peer_id, "7f".repeat(20));
    assert.equal(reports[0].sdp_sha256, hash(description(reports[0].kind)));
    assert.equal(reports[1].state, "stopped");
    assert.equal(reports[1].close_sent, true);
    assert.equal(reports[1].close_received, true);
    assert.equal(reports[1].pool_calls_after_startup, 0);
    const announcements = record.announces.filter((entry) => entry.peer_id === native_id);
    const events = announcements.map((entry) => entry.event ??
        (entry.answer ? "answer" : "update"));
    assert.deepEqual(events, role === "seed" ? ["started", "answer", "update", "stopped"] :
        ["started", "update", "completed", "stopped"]);
    assert.equal(announcements.at(-1).downloaded, role === "seed" ? 0 : 512);
    assert.equal(announcements.at(-1).uploaded, role === "seed" ? 256 : 0);
    assert.equal(announcements.at(-1).left, 0);
    if (role === "offerer") assert(!Object.hasOwn(announcements[0], "left"));
    else {
        const routed = context.received.find((packet) => packet.answer);
        assert(routed);
        assert.equal(routed.peer_id, native_id);
        assert.equal(routed.offer_id, offer_id);
        assert.equal(routed.answer.sdp, description("answer"));
    }
    assert(["normal", "ignore"].includes(mode));
}

async function run_case(scheme, family, role, mode) {
    const name = `${scheme}-${family}-${role}-${mode}`;
    const folder = `${root}/${name}`;
    await mkdir(folder);
    const record = { name, announces: [], errors: [], warnings: [], tls: [], cleanup_errors: [] };
    const context = { sockets: new Set(), native_socket: undefined, received: [] };
    const server = scheme === "wss" ? https_server(await server_options(family)) : http_server();
    const tracker = new Tracker({ http: false, udp: false, stats: false,
        interval: 5000, ws: { noServer: true } });
    server.on("upgrade", (request, socket, head) => tracker.ws.handleUpgrade(
        request, socket, head, (ws) => tracker.ws.emit("connection", ws, request)));
    attach_observers(tracker, record, context);
    const host = family === "ip4" ? "127.0.0.1" : "::1";
    await new Promise((accept) => server.listen(0, host, accept));
    const port = server.address().port;
    const authority = `${family === "ip4" ? host : `[${host}]`}:${port}`;
    const url = `${scheme}://${authority}/announce`;
    const peer = new WebSocket(url, { ca: pem("CERTIFICATE",
        await readFile("sdk/tests/fixtures/root.der")), perMessageDeflate: false });
    peer.on("error", (err) => record.errors.push(String(err)));
    let native;
    try {
        await bounded(new Promise((accept, reject) => {
            peer.once("open", accept); peer.once("error", reject);
        }));
        start_native_flow(tracker, peer, context, role, mode);
        const registered = new Promise((accept) => peer.once("message", accept));
        peer.send(JSON.stringify(announce({ event: "started" })));
        await bounded(registered);
        await writeFile(`${folder}/offer.sdp`, description("offer"));
        await writeFile(`${folder}/answer.sdp`, description("answer"));
        native = launch([url, authority, role, `${folder}/offer.sdp`, `${folder}/answer.sdp`,
            ...(scheme === "wss" ? ["sdk/tests/fixtures/root.der"] : [])]);
        record.process = await bounded(native.closed);
        const positive = ["normal", "ignore"].includes(mode);
        assert.equal(record.process.signal, null);
        assert.equal(record.process.code, positive ? 0 : 1, native.stderr);
        if (positive) verify_success(native, record, context, role, mode);
        else verify_error(native, mode, role);
        assert.equal(record.tls.length, scheme === "wss" ? 2 : 0);
        for (const tls of record.tls) {
            assert.equal(tls.protocol, "TLSv1.3");
            assert.equal(tls.cipher, "TLS_AES_128_GCM_SHA256");
        }
        assert.deepEqual(record.errors, []);
        assert.deepEqual(record.warnings, []);
        record.pass = true;
    } finally {
        await cleanup(native, peer, tracker, server, context, record);
        if (native) {
            await writeFile(`${folder}/native.stdout`, native.stdout);
            await writeFile(`${folder}/native.stderr`, native.stderr);
        }
        record.received = context.received;
        await writeFile(`${folder}/reference.json`, JSON.stringify(record, null, 2) + "\n");
        assert.deepEqual(record.cleanup_errors, []);
    }
    results.push({ name, pass: true });
    console.log(JSON.stringify({ name, pass: true }));
}

function verify_error(native, mode, role) {
    const errors = { binary: "InvalidTrackerMessage", failure: "TrackerRejected",
        disconnect: "TrackerClosed", badsdp: "SdpTruncatedLine", wrongmid: "SdpAnswerMidMismatch" };
    assert.equal(native.stderr, `error: ${errors[mode]}\n`);
    if (role === "seed" && mode === "wrongmid") {
        const report = JSON.parse(native.stdout);
        assert.equal(report.event, "signal");
        assert.equal(report.sdp_sha256, hash(description("offer", "other")));
    } else assert.equal(native.stdout, "");
}

async function cleanup(native, peer, tracker, server, context, record) {
    if (native && native.child.exitCode === null && native.child.signalCode === null) {
        native.killed = true;
        native.child.kill("SIGKILL");
        record.process = await bounded(native.closed);
    }
    peer.terminate();
    for (const socket of context.sockets) socket.terminate();
    try {
        await bounded(new Promise((accept) => tracker.close(accept)));
        await bounded(new Promise((accept, reject) => server.close((err) =>
            err ? reject(err) : accept())));
    } catch (err) { record.cleanup_errors.push(String(err)); }
    record.killed = native?.killed ?? false;
}

for (const scheme of ["ws", "wss"]) for (const family of ["ip4", "ip6"]) {
    for (const role of ["offerer", "seed"]) {
        for (const mode of ["normal", "ignore", "wrongmid", "badsdp", "binary", "failure",
            "disconnect"]) {
            const name = `${scheme}-${family}-${role}-${mode}`;
            if (option("case") && option("case") !== name) continue;
            await run_case(scheme, family, role, mode);
        }
    }
}
await writeFile(`${root}/results.json`, JSON.stringify({
    node: process.version, probe_sha256: probe_hash, reference_version: manifest.version,
    reference_sources: source_hashes, results,
}, null, 2) + "\n");
console.log(JSON.stringify({ passed: results.length }));
