import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createSocket } from "node:dgram";
import { mkdir, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

const argument = (name) => process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
const probe = resolve(argument("probe"));
const output = resolve(argument("output"));
await mkdir(output, { recursive: false });
const results = [];
for (const mode of ["timeout", "rejected", "wrong-source", "invalid-port", "family", "flood"]) {
    const socket = createSocket("udp4");
    const other = createSocket("udp4");
    await Promise.all([socket, other].map((value) => new Promise((accept) => value.bind(0, "127.0.0.1", accept))));
    let requests = 0;
    let flooding;
    let sent = 0;
    const truncated = Buffer.alloc(2050);
    const packets = [];
    socket.on("message", (bytes, remote) => {
        assert(requests < 8);
        requests += 1;
        packets.push(bytes.toString("hex"));
        if (mode === "flood" && !flooding) {
            flooding = setInterval(() => {
                for (let i = 0; i < 16 && sent < 8192; i += 1) {
                    socket.send(truncated, remote.port, remote.address);
                    sent += 1;
                }
            }, 2);
        }
        if (!["rejected", "wrong-source"].includes(mode)) return;
        const response = Buffer.alloc(28);
        response.writeUInt16BE(0x0111, 0);
        response.writeUInt16BE(8, 2);
        bytes.copy(response, 4, 4, 20);
        response.writeUInt16BE(9, 20);
        response.writeUInt16BE(4, 22);
        response[26] = 4;
        response[27] = 1;
        (mode === "wrong-source" ? other : socket).send(response, remote.port, remote.address);
    });
    const endpoint = mode === "family" ? "[::1]:3478" : `127.0.0.1:${mode === "invalid-port" ? 0 : socket.address().port}`;
    const args = ["127.0.0.1:0", "local", "abcdefghijklmnopqrstuv", "remote", "ABCDEFGHIJKLMNOPQRSTUV",
        `sha-256 ${Array(32).fill("01").join(":")}`, mode === "flood" ? "15000" : "250", "controlled", "2", "dtls-only", "client", endpoint];
    const child = spawn(probe, args, { stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (value) => { stdout += value.toString(); });
    child.stderr.on("data", (value) => { stderr += value.toString(); });
    const timer = setTimeout(() => child.kill("SIGKILL"), mode === "flood" ? 20000 : 5000);
    const code = await new Promise((accept, reject) => {
        child.once("error", reject);
        child.once("close", accept);
    });
    clearTimeout(timer);
    clearInterval(flooding);
    socket.close();
    other.close();
    await writeFile(`${output}/${mode}.stdout.log`, stdout);
    await writeFile(`${output}/${mode}.stderr.log`, stderr);
    const expected = { timeout: "GatherTimeout", rejected: "GatherServerRejected", "wrong-source": "GatherTimeout",
        "invalid-port": "InvalidPort", family: "GatherAddressFamily", flood: "GatherPacketsFull" }[mode];
    assert.equal(code, 1);
    assert.equal(stdout, "");
    assert.equal(stderr, `error: ${expected}\n`);
    if (mode === "flood") {
        assert(sent >= 4097 && requests >= 1);
    } else {
        assert.equal(requests, ["family", "invalid-port"].includes(mode) ? 0 : 1);
    }
    results.push({ mode, code, expected, requests, packets, sent });
}
await writeFile(`${output}/results.json`, JSON.stringify(results, null, 2));
console.log(JSON.stringify({ cases: results.length, results }, null, 2));
