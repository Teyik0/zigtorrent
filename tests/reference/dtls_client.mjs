import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, X509Certificate } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

function option(name, fallback) {
    const value = process.argv.find((arg) => arg.startsWith(`--${name}=`));
    return value ? value.slice(name.length + 3) : fallback;
}

const output_arg = option("output");
const output = output_arg ? resolve(output_arg) : await mkdtemp("/tmp/zigtorrent-dtls-reference-");
const probe_path = resolve(option("probe", "zig-out/bin/dtls-probe"));
const openssl = option("openssl", "/opt/homebrew/opt/openssl@3/bin/openssl");
const group = option("group", "X25519");
const family = option("family", "ip4");
const close_origin = option("close", "client");
const fault = option("fault", "none");
assert(["X25519", "P-256"].includes(group));
assert(["ip4", "ip6"].includes(family));
assert(["client", "server"].includes(close_origin));
assert(
    [
        "none",
        "fingerprint",
        "no-ems",
        "drop-first",
        "drop-finished",
        "corrupt-finished",
        "reorder-flight",
    ].includes(fault),
);
const host = family === "ip6" ? "::1" : "127.0.0.1";
const kind = family === "ip6" ? "udp6" : "udp4";
if (output_arg) {
    await mkdir(dirname(output), { recursive: true });
    await mkdir(output);
}

function bounded(promise, timeout_ms) {
    let timer;
    return Promise.race([
        promise,
        new Promise((_, reject) => {
            timer = setTimeout(() => reject(new Error("FixtureTimeout")), timeout_ms);
        }),
    ]).finally(() => clearTimeout(timer));
}

function process_child(binary, args, name) {
    const child = spawn(binary, args, { stdio: ["pipe", "pipe", "pipe"] });
    const result = { args, child, code: undefined, stderr: "", stdout: "" };
    result.exited = new Promise((resolve, reject) => {
        child.once("error", reject);
        child.once("close", (code) => {
            result.code = code;
            resolve(code);
        });
    });
    result.exited.catch(() => undefined);
    for (const stream of ["stdout", "stderr"]) {
        child[stream].on("data", (data) => {
            result[stream] += data.toString();
            if (result[stream].length > 1_048_576) child.kill("SIGTERM");
        });
    }
    result.save = async () => {
        await writeFile(`${output}/${name}.stdout.log`, result.stdout);
        await writeFile(`${output}/${name}.stderr.log`, result.stderr);
        await writeFile(
            `${output}/${name}.command.json`,
            `${JSON.stringify(
                {
                    args,
                    binary,
                    code: result.code,
                },
                null,
                2,
            )}\n`,
        );
    };
    return result;
}

async function bind() {
    const socket = createSocket(kind);
    await new Promise((resolve, reject) => {
        socket.once("error", reject);
        socket.bind(0, host, resolve);
    });
    return socket;
}

async function until(predicate, timeout_ms = 4000) {
    const end = Date.now() + timeout_ms;
    while (Date.now() < end) {
        if (predicate()) return;
        await delay(10);
    }
    throw new Error("FixtureConditionTimeout");
}

async function listener_ready(port, server) {
    for (let attempt = 0; attempt < 200; attempt += 1) {
        assert(server.code === undefined, server.stderr);
        const socket = createSocket(kind);
        const occupied = await new Promise((resolve) => {
            socket.once("error", (error) => resolve(error.code === "EADDRINUSE"));
            socket.bind(port, host, () => resolve(false));
        });
        socket.close();
        if (occupied) return;
        await delay(10);
    }
    throw new Error("ReferenceListenerTimeout");
}

function describe(bytes) {
    const result = { done: false, encrypted: false, server_flight: false };
    for (let offset = 0, count = 0; offset < bytes.length; count += 1) {
        assert(count < 32 && bytes.length - offset >= 13, "RecordLimit");
        const length = bytes.readUInt16BE(offset + 11);
        const end = offset + 13 + length;
        assert(end <= bytes.length, "TruncatedRecord");
        if (bytes[offset] === 22 && bytes.readUInt16BE(offset + 3) === 1) result.encrypted = true;
        if (bytes[offset] === 22 && bytes.readUInt16BE(offset + 3) === 0) {
            for (let index = offset + 13; index < end; ) {
                assert(end - index >= 12, "TruncatedHandshake");
                result.done ||= bytes[index] === 14;
                result.server_flight ||= bytes[index] !== 3;
                index += 12 + bytes.readUIntBE(index + 9, 3);
                assert(index <= end, "TruncatedFragment");
            }
        }
        offset = end;
    }
    return result;
}

const children = [];
let proxy;
let reserved;
let summary;
const datagrams = [];
let datagram_bytes = 0;
let dropped = false;
let relay_failure;
try {
    const generation = process_child(
        openssl,
        [
            "req",
            "-x509",
            "-newkey",
            "ec",
            "-pkeyopt",
            "ec_paramgen_curve:P-256",
            "-nodes",
            "-keyout",
            `${output}/server-key.pem`,
            "-out",
            `${output}/server.pem`,
            "-days",
            "1",
            "-subj",
            "/CN=zigtorrent.test",
        ],
        "certificate-generation",
    );
    children.push(generation);
    assert.equal(await bounded(generation.exited, 4000), 0, generation.stderr);
    const pem = await readFile(`${output}/server.pem`);
    const certificate = new X509Certificate(pem);
    const hash = Buffer.from(createHash("sha256").update(certificate.raw).digest());
    if (fault === "fingerprint") hash[0] ^= 1;
    const fingerprint = `sha-256 ${hash.toString("hex").toUpperCase().match(/../gu).join(":")}`;
    reserved = await bind();
    const server_port = reserved.address().port;
    proxy = await bind();
    const proxy_port = proxy.address().port;
    let client_port;
    let ready = false;
    const pending = [];
    const reordered = [];
    let reordered_once = false;
    proxy.on("message", (bytes, remote) => {
        try {
            assert(datagrams.length < 512 && bytes.length <= 65507, "DatagramLimit");
            datagram_bytes += bytes.length;
            assert(datagram_bytes <= 1_048_576, "TraceLimit");
            const from_server = remote.port === server_port;
            const item = { bytes: bytes.toString("hex"), from_server };
            datagrams.push(item);
            if (!from_server) client_port ??= remote.port;
            const drop_first = fault === "drop-first" && !from_server;
            const contents = describe(bytes);
            const drop_finished = fault === "drop-finished" && from_server && contents.encrypted;
            if (!dropped && (drop_first || drop_finished)) {
                dropped = true;
                item.dropped = true;
                return;
            }
            if (!dropped && fault === "corrupt-finished" && from_server && contents.encrypted) {
                dropped = true;
                bytes = Buffer.from(bytes);
                bytes[bytes.length - 1] ^= 1;
                item.forwarded_bytes = bytes.toString("hex");
            }
            if (from_server) {
                assert(client_port);
                if (fault === "reorder-flight" && !reordered_once && contents.server_flight) {
                    assert(reordered.length < 16, "ReorderQueueLimit");
                    reordered.push(Buffer.from(bytes));
                    item.reordered = true;
                    if (!contents.done) return;
                    reordered_once = true;
                    for (const packet of reordered.reverse()) proxy.send(packet, client_port, host);
                    return;
                }
                proxy.send(bytes, client_port, host);
            } else if (ready) {
                proxy.send(bytes, server_port, host);
            } else {
                assert(pending.length < 8, "BootstrapQueueLimit");
                pending.push(Buffer.from(bytes));
            }
        } catch (cause) {
            relay_failure = cause;
            for (const result of children) {
                if (result.code === undefined) result.child.kill("SIGTERM");
            }
        }
    });
    const address = family === "ip6" ? `[::1]:${proxy_port}` : `127.0.0.1:${proxy_port}`;
    const native = process_child(
        probe_path,
        [address, fingerprint, "12000", close_origin],
        "native",
    );
    children.push(native);
    await until(() => native.stdout.includes("\n") || native.code !== undefined);
    assert(native.stdout.includes("\n"), native.stderr);
    const listening = JSON.parse(native.stdout.split("\n")[0]);
    assert.equal(listening.event, "listening");
    const leaf = Buffer.from(listening.certificate, "hex");
    const native_cert = new X509Certificate(leaf);
    assert.equal(`sha-256 ${native_cert.fingerprint256}`, listening.fingerprint);
    await writeFile(`${output}/native.pem`, native_cert.toString());
    await new Promise((resolve) => reserved.close(resolve));
    reserved = undefined;
    const accept = family === "ip6" ? `[::1]:${server_port}` : `127.0.0.1:${server_port}`;
    const server = process_child(
        openssl,
        [
            "s_server",
            "-dtls1_2",
            "-accept",
            accept,
            "-cert",
            `${output}/server.pem`,
            "-key",
            `${output}/server-key.pem`,
            "-cipher",
            "ECDHE-ECDSA-AES128-GCM-SHA256",
            "-groups",
            group === "X25519" ? "X25519:P-256" : "P-256",
            "-alpn",
            "webrtc",
            "-Verify",
            "1",
            "-verify_return_error",
            "-CAfile",
            `${output}/native.pem`,
            "-quiet",
            "-no_ign_eof",
            "-naccept",
            "1",
            ...(fault === "no-ems" ? ["-no_ems"] : []),
        ],
        "openssl-server",
    );
    children.push(server);
    await listener_ready(server_port, server);
    ready = true;
    for (const bytes of pending) proxy.send(bytes, server_port, host);
    if (fault === "fingerprint" || fault === "no-ems") {
        assert.notEqual(await bounded(native.exited, 15000), 0);
        const expected =
            fault === "fingerprint"
                ? "DtlsFingerprintMismatch"
                : "DtlsExtendedMasterSecretRequired";
        assert(native.stderr.includes(expected), native.stderr);
        assert(!native.stdout.includes('"event":"connected"'), native.stdout);
        assert(!server.stdout.includes("native-dtls-client"));
    } else {
        await until(
            () => server.stdout.includes("native-dtls-client\n") || native.code !== undefined,
            15000,
        );
        assert.equal(server.stdout, "native-dtls-client\n", `${server.stderr}\n${native.stderr}`);
        server.child.stdin.write("independent-dtls-server\n");
        if (close_origin === "server") server.child.stdin.end();
        assert.equal(await bounded(native.exited, 15000), 0, native.stderr);
        assert.equal(await bounded(server.exited, 3000), 0, server.stderr);
        const events = native.stdout
            .trim()
            .split("\n")
            .map((line) => JSON.parse(line));
        assert(events.some((event) => event.event === "connected"));
        assert(
            events.some((event) => event.event === "application" && event.verified_bytes === 24),
        );
        assert(
            events.some(
                (event) =>
                    event.event === "finished" &&
                    event.pool_used === 0 &&
                    event.pool_calls_after_start === 0,
            ),
        );
        if (fault.startsWith("drop-") || fault === "corrupt-finished") assert(dropped);
        if (fault === "reorder-flight") assert(reordered_once);
    }
    assert.equal(relay_failure, undefined);
    summary = {
        close_origin,
        datagrams: datagrams.length,
        dropped,
        family,
        fault,
        group,
        node: process.version,
        ok: true,
        output,
    };
    process.stdout.write(`${JSON.stringify(summary)}\n`);
} finally {
    for (const result of children) {
        if (result.code === undefined) result.child.kill("SIGTERM");
        await bounded(
            result.exited.catch(() => undefined),
            3000,
        ).catch(() => {
            result.child.kill("SIGKILL");
        });
        await result.save();
    }
    proxy?.close();
    reserved?.close();
    await writeFile(`${output}/datagrams.json`, `${JSON.stringify(datagrams, null, 2)}\n`);
    await writeFile(
        `${output}/result.json`,
        `${JSON.stringify(summary ?? { ok: false }, null, 2)}\n`,
    );
}
