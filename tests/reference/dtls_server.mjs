import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, X509Certificate } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

function option(name, fallback) {
    const value = process.argv.find((arg) => arg.startsWith(`--${name}=`));
    return value ? value.slice(name.length + 3) : fallback;
}
const output_arg = option("output");
const output = output_arg ? resolve(output_arg) : await mkdtemp("/tmp/zigtorrent-dtls-server-");
if (output_arg) await mkdir(output, { recursive: false });
const probe_path = resolve(option("probe", "zig-out/bin/dtls-server-probe"));
const openssl = option("openssl", "/opt/homebrew/opt/openssl@3/bin/openssl");
const group = option("group", "X25519");
const family = option("family", "ip4");
const close_origin = option("close", "server");
const fault = option("fault", "none");
assert(["X25519", "P-256"].includes(group));
assert(["ip4", "ip6"].includes(family));
assert(["client", "server"].includes(close_origin));
assert(
    [
        "none",
        "fingerprint",
        "no-ems",
        "missing-certificate",
        "invalid-signature",
        "drop-verify",
        "drop-finished",
        "drop-client-finished",
        "corrupt-client-finished",
        "reorder-flight",
    ].includes(fault),
);
const rejection = ["fingerprint", "no-ems", "missing-certificate", "invalid-signature"].includes(
    fault,
);
const host = family === "ip6" ? "::1" : "127.0.0.1";
const children = [];
const datagrams = [];
let proxy;
let datagram_bytes = 0;
let dropped = false;
let summary;
let relay_error;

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
    const result = { name, args, child, stdout: "", stderr: "", code: undefined };
    result.exited = new Promise((resolve, reject) => {
        child.once("error", reject);
        child.once("close", (code, signal) => {
            result.code = code ?? signal;
            resolve(result.code);
        });
    });
    result.exited.catch(() => undefined);
    for (const stream of ["stdout", "stderr"])
        child[stream].on("data", (bytes) => {
            result[stream] += bytes.toString();
            if (result[stream].length > 1_048_576) child.kill("SIGTERM");
        });
    children.push(result);
    return result;
}

async function until(predicate, timeout_ms = 4000) {
    const end = Date.now() + timeout_ms;
    while (Date.now() < end) {
        if (predicate()) return;
        await delay(10);
    }
    throw new Error("FixtureConditionTimeout");
}

function describe(bytes) {
    const result = {
        verify: false,
        done: false,
        signature: false,
        signature_end: 0,
        encrypted: false,
    };
    for (let offset = 0, count = 0; offset < bytes.length; count += 1) {
        assert(count < 32 && bytes.length - offset >= 13, "RecordLimit");
        const end = offset + 13 + bytes.readUInt16BE(offset + 11);
        assert(end <= bytes.length, "TruncatedRecord");
        const epoch = bytes.readUInt16BE(offset + 3);
        if (bytes[offset] === 22 && epoch === 1) result.encrypted = true;
        if (bytes[offset] === 22 && epoch === 0) {
            for (let index = offset + 13; index < end; ) {
                assert(end - index >= 12, "TruncatedHandshake");
                result.verify ||= bytes[index] === 3;
                result.done ||= bytes[index] === 14;
                result.signature ||= bytes[index] === 15;
                if (bytes[index] === 15)
                    result.signature_end = index + 12 + bytes.readUIntBE(index + 9, 3);
                index += 12 + bytes.readUIntBE(index + 9, 3);
                assert(index <= end, "TruncatedFragment");
            }
        }
        offset = end;
    }
    return result;
}

try {
    const version = process_child(openssl, ["version", "-a"], "openssl-version");
    assert.equal(await bounded(version.exited, 4000), 0, version.stderr);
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
            `${output}/client-key.pem`,
            "-out",
            `${output}/client.pem`,
            "-days",
            "1",
            "-subj",
            "/CN=zigtorrent-independent-client",
        ],
        "certificate-generation",
    );
    assert.equal(await bounded(generation.exited, 4000), 0, generation.stderr);
    const certificate = new X509Certificate(await readFile(`${output}/client.pem`));
    const hash = createHash("sha256").update(certificate.raw).digest();
    if (fault === "fingerprint") hash[0] ^= 1;
    const fingerprint = `sha-256 ${hash.toString("hex").toUpperCase().match(/../gu).join(":")}`;
    proxy = createSocket(family === "ip6" ? "udp6" : "udp4");
    await new Promise((resolve, reject) => {
        proxy.once("error", reject);
        proxy.bind(0, host, resolve);
    });
    const proxy_port = proxy.address().port;
    const address = family === "ip6" ? `[::1]:${proxy_port}` : `127.0.0.1:${proxy_port}`;
    const native = process_child(
        probe_path,
        [address, fingerprint, "12000", close_origin],
        "native",
    );
    await until(() => native.stdout.includes("\n") || native.code !== undefined);
    assert(native.stdout.includes("\n"), native.stderr);
    const listening = JSON.parse(native.stdout.split("\n")[0]);
    assert.equal(listening.event, "listening");
    const server_port = Number(/:(\d+)$/u.exec(listening.local)?.[1]);
    assert(server_port > 0 && server_port <= 65535);
    const native_cert = new X509Certificate(Buffer.from(listening.certificate, "hex"));
    assert.equal(`sha-256 ${native_cert.fingerprint256}`, listening.fingerprint);
    await writeFile(`${output}/native.pem`, native_cert.toString());
    let client_port;
    let reordered_once = false;
    const reordered = [];
    proxy.on("message", (original, remote) => {
        try {
            assert(datagrams.length < 1024 && original.length <= 65507, "DatagramLimit");
            datagram_bytes += original.length;
            assert(datagram_bytes <= 1_048_576, "TraceLimit");
            const from_server = remote.port === server_port;
            if (!from_server) client_port ??= remote.port;
            assert(from_server || remote.port === client_port, "UnexpectedRelaySource");
            const item = { from_server, bytes: original.toString("hex") };
            datagrams.push(item);
            const contents = describe(original);
            const drop =
                (fault === "drop-verify" && from_server && contents.verify) ||
                (fault === "drop-finished" && from_server && contents.encrypted) ||
                (fault === "drop-client-finished" && !from_server && contents.encrypted);
            if (!dropped && drop) {
                dropped = true;
                item.dropped = true;
                return;
            }
            let bytes = original;
            const corrupt =
                (fault === "invalid-signature" && !from_server && contents.signature) ||
                (fault === "corrupt-client-finished" && !from_server && contents.encrypted);
            if (!dropped && corrupt) {
                dropped = true;
                bytes = Buffer.from(original);
                bytes[
                    fault === "invalid-signature" ? contents.signature_end - 1 : bytes.length - 1
                ] ^= 1;
                item.forwarded_bytes = bytes.toString("hex");
            }
            assert(client_port);
            if (
                from_server &&
                fault === "reorder-flight" &&
                !contents.verify &&
                !reordered_once &&
                bytes[0] === 22 &&
                bytes.readUInt16BE(3) === 0
            ) {
                assert(reordered.length < 16, "ReorderLimit");
                reordered.push(bytes);
                item.reordered = true;
                if (!contents.done) return;
                reordered_once = true;
                for (const packet of reordered.reverse()) proxy.send(packet, client_port, host);
                return;
            }
            proxy.send(bytes, from_server ? client_port : server_port, host);
        } catch (cause) {
            relay_error = cause;
            for (const result of children)
                if (result.code === undefined) result.child.kill("SIGTERM");
        }
    });
    const args = [
        "s_client",
        "-dtls1_2",
        "-connect",
        address,
        "-cipher",
        "ECDHE-ECDSA-AES128-GCM-SHA256",
        "-groups",
        group === "X25519" ? "X25519:P-256" : group,
        "-alpn",
        "webrtc",
        "-CAfile",
        `${output}/native.pem`,
        "-verify_return_error",
        "-quiet",
        "-no_ign_eof",
    ];
    if (fault !== "missing-certificate")
        args.push("-cert", `${output}/client.pem`, "-key", `${output}/client-key.pem`);
    if (fault === "no-ems") args.push("-no_ems");
    const reference = process_child(openssl, args, "reference");
    reference.child.stdin.on("error", () => undefined);
    reference.child.stdin.write("independent-dtls-client\n");
    if (rejection) {
        const code = await bounded(native.exited, 16000);
        assert.notEqual(code, 0, native.stdout);
        const expected = {
            fingerprint: "DtlsFingerprintMismatch",
            "no-ems": "DtlsExtendedMasterSecretRequired",
            "missing-certificate": "DtlsCertificateRequired",
            "invalid-signature": "DtlsInvalidSignature",
        }[fault];
        assert(native.stderr.includes(expected), native.stderr);
        assert(!native.stdout.includes('"event":"connected"'), native.stdout);
    } else {
        await until(() => reference.stdout.includes("native-dtls-server\n") || relay_error, 16000);
        assert.ifError(relay_error);
        assert.equal(reference.stdout, "native-dtls-server\n");
        if (close_origin === "client") reference.child.stdin.end();
        assert.equal(await bounded(native.exited, 16000), 0, native.stderr);
        assert.equal(await bounded(reference.exited, 4000), 0, reference.stderr);
        const events = native.stdout
            .trim()
            .split("\n")
            .map((line) => JSON.parse(line));
        assert(
            events.some(
                (event) =>
                    event.event === "connected" &&
                    event.group === (group === "P-256" ? "p256" : "x25519"),
            ),
        );
        assert(
            events.some((event) => event.event === "application" && event.verified_bytes === 24),
        );
        assert(
            events.some(
                (event) =>
                    event.event === "finished" &&
                    event.pool_calls_after_start === 0 &&
                    event.pool_used === 0 &&
                    event.secrets_erased === true,
            ),
        );
        if (fault.startsWith("drop-") || fault === "corrupt-client-finished") assert(dropped);
        if (fault === "reorder-flight") assert(reordered_once);
    }
    summary = {
        ok: true,
        family,
        group,
        fault,
        close_origin,
        rejection,
        dropped,
        datagrams: datagrams.length,
    };
    process.stdout.write(`${JSON.stringify(summary)}\n`);
} catch (cause) {
    summary = { ok: false, family, group, fault, close_origin, error: String(cause) };
    throw cause;
} finally {
    for (const result of children) {
        if (result.code === undefined) result.child.kill("SIGTERM");
        await bounded(
            result.exited.catch(() => undefined),
            2000,
        ).catch(() => result.child.kill("SIGKILL"));
        await writeFile(
            `${output}/${result.name}.json`,
            JSON.stringify({ args: result.args, code: result.code }, null, 2),
        );
        await writeFile(`${output}/${result.name}.stdout`, result.stdout);
        await writeFile(`${output}/${result.name}.stderr`, result.stderr);
    }
    await writeFile(`${output}/datagrams.json`, JSON.stringify(datagrams, null, 2));
    await writeFile(`${output}/summary.json`, JSON.stringify(summary, null, 2));
    if (proxy) await new Promise((resolve) => proxy.close(resolve));
}
