import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const option = (name, fallback) => process.argv.find((p) => p.startsWith(`--${name}=`))
    ?.slice(name.length + 3) ?? fallback;
const root = resolve(option("output", `/tmp/zt-rtc-peer-${randomBytes(8).toString("hex")}`));
await mkdir(root);
const probe = resolve(option("probe", "/tmp/zt-rtc-peer-probe"));
const tracker_path = option("tracker-reference");
assert(tracker_path);
const { default: Tracker } = await import(pathToFileURL(`${tracker_path}/server.js`).href);
const { WebSocket } = await import(pathToFileURL(resolve(
    "docs/verification/native-websocket/reference/ws/wrapper.mjs")).href);
const reference = await readFile("docs/verification/native-rtc-integration/reference/dist/webtorrent.min.js");
assert.equal(createHash("sha256").update(reference).digest("hex"),
    "db4dca98cd135c732eeffdede3cf5f8febd0585a0eba4dc4d1effa1b901f4c3d");
const data = Buffer.alloc(512 * 1024);
for (let i = 0; i < data.length; i++) data[i] = (i * 13 + 17) % 251;
const pieces = [];
for (let i = 0; i < data.length; i += 32768) {
    pieces.push(createHash("sha1").update(data.subarray(i, i + 32768)).digest());
}
const info = Buffer.concat([Buffer.from(`d6:lengthi${data.length}e4:name8:rtc.data` +
    `12:piece lengthi32768e6:pieces${pieces.length * 20}:`), ...pieces, Buffer.from("e")]);
const info_hash = createHash("sha1").update(info).digest("hex");
const expected_sha256 = createHash("sha256").update(data).digest("hex");
await writeFile(`${root}/torrent.bin`, Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]));
await writeFile(`${root}/data.bin`, data);
const native_id = randomBytes(20);
const tracker = new Tracker({ http: false, udp: false, stats: false, interval: 5000, ws: true });
const sockets = new Set();
const log = { announces: [], errors: [], native: [], stdout: "", stderr: "" };
let announce_quota_exceeded = false;
tracker.on("error", (error) => log.errors.push(String(error)));
tracker.on("warning", (error) => log.errors.push(String(error)));
tracker.ws.on("connection", (socket) => {
    sockets.add(socket);
    socket.on("close", () => sockets.delete(socket));
    socket.on("message", (bytes) => {
        if (log.announces.length === 64) {
            if (!announce_quota_exceeded) log.errors.push("ReferenceAnnounceQuota");
            announce_quota_exceeded = true;
            socket.close(1008, "announce quota");
            return;
        }
        log.announces.push(JSON.parse(bytes));
    });
});
await new Promise((accept) => tracker.listen(0, "127.0.0.1", accept));
const tracker_url = `ws://127.0.0.1:${tracker.ws.address().port}`;
const relay = new WebSocket(tracker_url);
await new Promise((accept, reject) => { relay.once("open", accept); relay.once("error", reject); });
let child;
let exited;
const base = { action: "announce", info_hash: Buffer.from(info_hash, "hex").toString("latin1"),
    peer_id: native_id.toString("latin1"), left: 0, downloaded: 0, uploaded: 0 };
const registered = new Promise((accept) => relay.once("message", accept));
relay.send(JSON.stringify({ ...base, event: "started", offers: [], numwant: 0 }));
await registered;
const stun = createSocket("udp4");
let stun_packets = 0;
stun.on("message", (request, source) => {
    if (++stun_packets > 64 || request.length < 20 || request.readUInt16BE(0) !== 1 ||
        request.readUInt32BE(4) !== 0x2112a442) return;
    const response = Buffer.alloc(32);
    response.writeUInt16BE(0x0101, 0);
    response.writeUInt16BE(12, 2);
    request.copy(response, 4, 4, 20);
    response.writeUInt16BE(0x0020, 20);
    response.writeUInt16BE(8, 22);
    response[25] = 1;
    response.writeUInt16BE(source.port ^ 0x2112, 26);
    const address = source.address.split(".").map(Number);
    for (let i = 0; i < 4; i++) response[28 + i] = address[i] ^ response[4 + i];
    stun.send(response, source.port, source.address);
});
await new Promise((accept) => stun.bind(0, "127.0.0.1", accept));
relay.on("message", async (bytes) => {
    try {
        const packet = JSON.parse(bytes);
        if (!packet.offer || child) return;
        await writeFile(`${root}/offer.sdp`, packet.offer.sdp);
        child = spawn(probe, ["127.0.0.1:0", `${root}/offer.sdp`, `${root}/torrent.bin`,
            `${root}/data.bin`, native_id.toString("hex")]);
        exited = new Promise((accept, reject) => {
            child.once("error", reject);
            child.once("close", async (code, signal) => {
                await writeFile(`${root}/native.stdout`, log.stdout);
                await writeFile(`${root}/native.stderr`, log.stderr);
                await writeFile(`${root}/process.json`, JSON.stringify({ code, signal }));
                accept({ code, signal });
            });
        });
        let pending = "";
        child.stderr.on("data", (part) => { log.stderr += part; });
        child.stdout.on("data", (part) => {
            log.stdout += part;
            pending += part;
            while (pending.includes("\n")) {
                const end = pending.indexOf("\n");
                const message = JSON.parse(pending.slice(0, end));
                pending = pending.slice(end + 1);
                log.native.push(message);
                if (message.event === "answer") {
                    assert.equal(message.peer_id, native_id.toString("hex"));
                    relay.send(JSON.stringify({ ...base, to_peer_id: packet.peer_id,
                        offer_id: packet.offer_id, answer: { type: "answer", sdp: message.sdp } }));
                }
            }
        });
    } catch (error) { log.errors.push(String(error)); }
});

const page = `<!doctype html><meta charset="utf-8"><pre id="status">Transfert RTC</pre>
<script type="module">
import WebTorrent from '/webtorrent.js';
const client = new WebTorrent({dht:false,lsd:false,maxConns:1,natPmp:false,natUpnp:false,
  utp:false,utPex:false,tracker:{rtcConfig:{iceServers:[{urls:
  ${JSON.stringify(`stun:127.0.0.1:${stun.address().port}`)}}]},
  getAnnounceOpts:()=>({numwant:1})}});
const warnings=[];
client.on('error',error=>report({error:String(error)}));
const torrent=client.add(${JSON.stringify(`magnet:?xt=urn:btih:${info_hash}&tr=${encodeURIComponent(tracker_url)}`)},{});
torrent.on('warning',error=>warnings.push(String(error)));
torrent.on('error',error=>report({error:String(error)}));
torrent.on('done',async()=>{try{
  const bytes=new Uint8Array(await torrent.files[0].arrayBuffer());
  if(bytes.length!==524288)throw Error('LengthMismatch');
  for(let i=0;i<bytes.length;i++)if(bytes[i]!==((i*13+17)%251))throw Error('ByteMismatch:'+i);
  const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)))
    .map(x=>x.toString(16).padStart(2,'0')).join('');
  await report({exact:true,bytes:bytes.length,sha256:digest,warnings});
}catch(error){await report({error:String(error)});}});
async function report(value){document.querySelector('#status').textContent=JSON.stringify(value);
  await fetch('/result',{method:'POST',body:JSON.stringify(value)});client.destroy(()=>{});}
</script>`;
const http = createServer(async (request, response) => {
    if (request.url === "/status") {
        response.setHeader("content-type", "application/json");
        response.end(JSON.stringify(log)); return;
    }
    if (request.url === "/webtorrent.js") {
        response.setHeader("content-type", "text/javascript"); response.end(reference); return;
    }
    if (request.url === "/result" && request.method === "POST") {
        let text = "";
        for await (const bytes of request) { text += bytes; assert(text.length < 65536); }
        const result = JSON.parse(text);
        await writeFile(`${root}/browser-result.json`, JSON.stringify(result, null, 2));
        let process_result;
        if (exited) process_result = await exited;
        const sent = log.native.find((entry) => entry.event === "sent");
        const passed = result.exact === true && result.bytes === data.length &&
            result.sha256 === expected_sha256 && process_result?.code === 0 &&
            process_result?.signal === null && log.stderr === "" && log.errors.length === 0 &&
            !announce_quota_exceeded && sent?.verified === data.length &&
            sent?.uploaded === data.length;
        await writeFile(`${root}/reference.json`, JSON.stringify({ ...log, process_result,
            expected_sha256, info_hash, passed }, null, 2));
        response.end("recorded");
        console.log(JSON.stringify({ passed, result, process_result, output: root }));
        return;
    }
    response.setHeader("content-type", "text/html"); response.end(page);
});
await new Promise((accept) => http.listen(0, "127.0.0.1", accept));
console.log(JSON.stringify({ url: `http://127.0.0.1:${http.address().port}`, output: root }));
process.stdin.once("data", async () => {
    await writeFile(`${root}/reference-final.json`, JSON.stringify(log, null, 2));
    if (child && child.exitCode === null) child.kill("SIGTERM");
    relay.terminate();
    stun.close();
    for (const socket of sockets) socket.terminate();
    tracker.close(() => http.close());
});
