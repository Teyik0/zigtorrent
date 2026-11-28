import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

function option(name, fallback) {
    return process.argv.find((arg) => arg.startsWith(`--${name}=`))?.slice(name.length + 3) ?? fallback;
}
const output = option("output");
const root = output ? resolve(output) : await mkdtemp("/tmp/zigtorrent-gather-reference-");
const probe = resolve(option("probe", "zig-out/bin/gather-probe"));
const turnserver = resolve(option("turnserver", "docs/verification/browser-turn/turnserver"));
if (output) await mkdir(root, { recursive: false });
const captures = [];
const children = [];
const sockets = [];
let pending_error;

function bounded(promise, timeout_ms) {
    let timer;
    return Promise.race([
        promise,
        new Promise((_, reject) => {
            timer = setTimeout(() => reject(new Error("FixtureTimeout")), timeout_ms);
        }),
    ]).finally(() => clearTimeout(timer));
}

function child(binary, args, name) {
    const process = spawn(binary, args, { stdio: ["ignore", "pipe", "pipe"] });
    const result = { process, name, args, stdout: "", stderr: "", code: null };
    result.exited = new Promise((resolve, reject) => {
        process.once("error", reject);
        process.once("close", (code, signal) => {
            result.code = code ?? signal;
            resolve(result.code);
        });
    });
    result.exited.catch(() => undefined);
    for (const stream of ["stdout", "stderr"])
        process[stream].on("data", (bytes) => {
            result[stream] += bytes.toString();
            if (result[stream].length > 1048576) process.kill("SIGTERM");
        });
    children.push(result);
    return result;
}

async function socket(family) {
    const value = createSocket(family === "ip6" ? "udp6" : "udp4");
    value.on("error", (error) => { pending_error ??= error; });
    sockets.push(value);
    await new Promise((resolve) => value.bind(0, family === "ip6" ? "::1" : "127.0.0.1", resolve));
    return value;
}

function literal(address, port) {
    return address.includes(":") ? `[${address}]:${port}` : `${address}:${port}`;
}

function capture(name, direction, bytes, remote) {
    assert(captures.length < 4096 && bytes.length <= 2049);
    captures.push({ name, direction, remote, hex: bytes.toString("hex") });
}

function crc32(bytes) {
    let crc = 0xffffffff;
    for (const byte of bytes) {
        crc ^= byte;
        for (let bit = 0; bit < 8; bit += 1)
            crc = (crc >>> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
    }
    return (crc ^ 0xffffffff) >>> 0;
}

function check_request(bytes) {
    assert.equal(bytes.length, 28);
    assert.equal(bytes.readUInt16BE(0), 1);
    assert.equal(bytes.readUInt16BE(2), 8);
    assert.equal(bytes.readUInt32BE(4), 0x2112a442);
    assert.equal(bytes.readUInt16BE(20), 0x8028);
    assert.equal(bytes.readUInt16BE(22), 4);
    assert.equal(bytes.readUInt32BE(24), (crc32(bytes.subarray(0, 20)) ^ 0x5354554e) >>> 0);
}

async function start_reference(family) {
    const reservation = await socket(family);
    const { address, port } = reservation.address();
    await new Promise((resolve) => reservation.close(resolve));
    const server = child(turnserver, [
        "-n", `--listening-ip=${address}`, `--relay-ip=${address}`, `--listening-port=${port}`,
        "--relay-threads=1", "--stun-only", "--no-auth", "--fingerprint", "--no-cli",
        "--no-tls", "--no-dtls", "--no-tcp", "--no-tcp-relay", "--no-multicast-peers",
        `--pidfile=${root}/${family}.pid`, "--log-file=stdout", "--simple-log",
    ], `coturn-${family}`);
    await delay(200);
    assert.equal(server.code, null, server.stderr);
    return { address, port };
}

function mutate(bytes, fault) {
    const value = Buffer.from(bytes);
    if (fault === "corrupt") value[value.length - 1] ^= 1;
    if (fault === "transaction") value[8] ^= 1;
    return value;
}

function inspect_result(name, fault, family, result, expected, requests) {
    assert.equal(result.pool_calls_after_start, 0);
    assert(requests.length >= 1 && requests.length <= 7);
    for (const packet of requests) {
        check_request(packet);
        assert.deepEqual(packet, requests[0], "RetransmissionChanged");
    }
    if (fault === "timeout") {
        assert.equal(result.state, "failed");
        assert.equal(result.failure, "GatherTimeout");
        assert.equal(result.attempts, 2);
        assert.equal(result.mapped, undefined);
    } else {
        assert.equal(result.state, "mapped", JSON.stringify(result));
        assert.equal(result.mapped, expected);
        assert.equal(result.local_candidates, 2);
        assert.equal(result.candidate_slot, 1);
        const errors = {
            corrupt: "StunInvalidFingerprint", transaction: "GatherUnknownTransaction",
            source: "GatherWrongSource", truncated: "StunTruncated",
        };
        if (errors[fault]) assert.equal(result.first_ignored, errors[fault]);
        if (fault.startsWith("drop-")) assert.equal(result.attempts, 2);
    }
    return { name, fault, family, expected, result, requests: requests.length };
}

async function run_case(reference, family, fault) {
    const name = `${family}-${fault}`;
    const front = await socket(family);
    const back = await socket(family);
    const wrong = await socket(family);
    const requests = [];
    let native;
    let response_count = 0;
    front.on("message", (bytes, remote) => {
        capture(name, "request", bytes, remote);
        native = remote;
        requests.push(Buffer.from(bytes));
        if (fault === "timeout" || (fault === "drop-request" && requests.length === 1)) return;
        back.send(bytes, reference.port, reference.address);
    });
    back.on("message", (bytes, remote) => {
        capture(name, "response", bytes, remote);
        assert(native);
        response_count += 1;
        if (fault === "drop-response" && response_count === 1) return;
        if (response_count === 1 && ["corrupt", "transaction"].includes(fault)) {
            front.send(mutate(bytes, fault), native.port, native.address);
            return;
        }
        if (response_count === 1 && fault === "source") {
            wrong.send(bytes, native.port, native.address);
            setTimeout(() => front.send(bytes, native.port, native.address), 30);
            return;
        }
        if (response_count === 1 && fault === "truncated") {
            front.send(bytes.subarray(0, 7), native.port, native.address);
            return;
        }
        front.send(bytes, native.port, native.address);
    });
    const local = front.address();
    const run = child(probe, [
        literal(local.address, 0), literal(local.address, local.port),
        fault === "timeout" ? "1100" : "5000",
    ], name);
    assert.equal(await bounded(run.exited, 8000), 0, run.stderr);
    assert.equal(pending_error, undefined);
    const events = run.stdout.trim().split("\n").map((line) => JSON.parse(line));
    assert.equal(events.length, 2);
    assert.equal(events[0].event, "listening");
    assert.equal(events[1].event, "finished");
    const external = back.address();
    const result = inspect_result(name, fault, family, events[1],
        literal(external.address, external.port), requests);
    for (const value of [front, back, wrong]) {
        value.removeAllListeners("message");
        await new Promise((resolve) => value.close(resolve));
    }
    return result;
}

async function run_direct(reference, family) {
    const name = `${family}-direct`;
    const run = child(probe, [
        literal(reference.address, 0), literal(reference.address, reference.port), "5000",
    ], name);
    assert.equal(await bounded(run.exited, 8000), 0, run.stderr);
    const events = run.stdout.trim().split("\n").map((line) => JSON.parse(line));
    assert.equal(events.length, 2);
    const result = events[1];
    assert.equal(result.state, "mapped");
    assert.equal(result.mapped, events[0].local);
    assert.equal(result.local_candidates, 1);
    assert.equal(result.candidate_slot, 0);
    assert.equal(result.pool_calls_after_start, 0);
    return { name, family, result };
}

let failed;
const results = [];
try {
    for (const family of ["ip4", "ip6"]) {
        const reference = await start_reference(family);
        results.push(await run_direct(reference, family));
        for (const fault of [
            "none", "drop-request", "drop-response", "corrupt", "transaction", "source",
            "truncated", "timeout",
        ]) results.push(await run_case(reference, family, fault));
    }
    console.log(JSON.stringify({ output: root, cases: results.length, results }, null, 2));
} catch (error) {
    failed = error;
    console.error(error);
    process.exitCode = 1;
} finally {
    for (const value of sockets) {
        try { value.close(); } catch {}
    }
    for (const value of children) if (value.code === null) value.process.kill("SIGTERM");
    await Promise.all(children.map((value) => bounded(value.exited, 3000).catch(() => undefined)));
    for (const value of children) {
        await writeFile(`${root}/${value.name}.stdout.log`, value.stdout);
        await writeFile(`${root}/${value.name}.stderr.log`, value.stderr);
    }
    await writeFile(`${root}/captures.json`, JSON.stringify(captures, null, 2) + "\n");
    await writeFile(`${root}/results.json`, JSON.stringify({
        error: failed ? String(failed) : null, results,
        processes: children.map(({ name, args, code }) => ({ name, args, code })),
        probe_sha256: createHash("sha256").update(await readFile(probe)).digest("hex"),
        turnserver_sha256: createHash("sha256").update(await readFile(turnserver)).digest("hex"),
    }, null, 2) + "\n");
}
