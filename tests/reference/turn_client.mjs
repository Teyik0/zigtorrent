import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, createHmac } from "node:crypto";
import { createSocket } from "node:dgram";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

const option = (name, fallback) =>
    process.argv.find((arg) => arg.startsWith(`--${name}=`))?.slice(name.length + 3) ?? fallback;
const output = option("output");
const root = output ? resolve(output) : await mkdtemp("/tmp/zigtorrent-turn-client-");
const probe = resolve(option("probe", "zig-out/bin/turn-client-probe"));
const turnserver = resolve(option("turnserver", "docs/verification/browser-turn/turnserver"));
const key = createHash("md5").update("zt-user:zigtorrent.test:local-fixture-only").digest();
if (output) await mkdir(root, { recursive: false });
console.log(JSON.stringify({ event: "evidence", output: root }));
const results = [];

function bounded(promise, timeout_ms) {
    let timer;
    return Promise.race([
        promise,
        new Promise((_, reject) => {
            timer = setTimeout(() => reject(new Error("FixtureTimeout")), timeout_ms);
        }),
    ]).finally(() => clearTimeout(timer));
}

function child(binary, args) {
    const process = spawn(binary, args, { stdio: ["ignore", "pipe", "pipe"] });
    const value = { process, stdout: "", stderr: "", code: null };
    value.exited = new Promise((accept, reject) => {
        process.once("error", reject);
        process.once("close", (code, signal) => {
            value.code = code ?? signal;
            accept(value.code);
        });
    });
    value.exited.catch(() => undefined);
    for (const stream of ["stdout", "stderr"])
        process[stream].on("data", (bytes) => {
            value[stream] += bytes.toString();
            if (value[stream].length > 1048576) process.kill("SIGTERM");
        });
    return value;
}

async function socket(host) {
    const value = createSocket(host.includes(":") ? "udp6" : "udp4");
    await new Promise((accept, reject) => {
        value.once("error", reject);
        value.bind(0, host, accept);
    });
    return value;
}

function literal(host, port) {
    return host.includes(":") ? `[${host}]:${port}` : `${host}:${port}`;
}

function attributes(bytes) {
    assert.equal(bytes.length, bytes.readUInt16BE(2) + 20);
    const items = [];
    for (let offset = 20; offset < bytes.length; ) {
        const kind = bytes.readUInt16BE(offset);
        const length = bytes.readUInt16BE(offset + 2);
        items.push({ kind, offset, value: bytes.subarray(offset + 4, offset + 4 + length) });
        offset += 4 + Math.ceil(length / 4) * 4;
    }
    return items;
}

function verify_integrity(bytes) {
    const items = attributes(bytes);
    const integrity = items.find((item) => item.kind === 8);
    if (!integrity) return false;
    const prefix = Buffer.from(bytes.subarray(0, integrity.offset));
    prefix.writeUInt16BE(integrity.offset + 4, 2);
    const digest = createHmac("sha1", key).update(prefix).digest();
    assert.deepEqual(integrity.value, digest, "IndependentHmacMismatch");
    return true;
}

async function create_case(family, fault) {
    const name = `${family}-${fault}`;
    const directory = `${root}/${name}`;
    await mkdir(directory);
    const host = family === "ip6" ? "::1" : "127.0.0.1";
    const front = await socket(host);
    const back = await socket(host);
    const peer = await socket(host);
    const reservation = await socket(host);
    const port = reservation.address().port;
    reservation.close();
    const context = {
        name,
        directory,
        host,
        front,
        back,
        peer,
        port,
        fault,
        captures: [],
        echo: [],
        timers: [],
    };
    setup_proxy(context);
    context.server = start_server(context);
    return context;
}

function start_server(context) {
    const { host, port, fault, directory } = context;
    return child(turnserver, [
        "-n",
        `--listening-ip=${host}`,
        `--relay-ip=${host}`,
        `--listening-port=${port}`,
        "--relay-threads=1",
        "--lt-cred-mech",
        "--realm=zigtorrent.test",
        "--user=zt-user:local-fixture-only",
        "--max-allocate-lifetime=4",
        "--fingerprint",
        "--no-cli",
        "--no-tls",
        "--no-dtls",
        "--no-tcp",
        "--no-tcp-relay",
        "--allow-loopback-peers",
        "--no-multicast-peers",
        "--min-port=51000",
        "--max-port=51063",
        "--user-quota=4",
        "--total-quota=8",
        `--stale-nonce=${fault === "stale" ? 1 : 600}`,
        `--pidfile=${directory}/coturn.pid`,
        "--log-file=stdout",
        "--simple-log",
    ]);
}

function setup_proxy(context) {
    const { front, back, peer, captures, echo, timers, host, port, fault } = context;
    let native;
    let dropped = false;
    let held = false;
    const record = (direction, bytes, remote) => {
        assert(captures.length < 256 && bytes.length <= 2048);
        captures.push({
            direction,
            hex: bytes.toString("hex"),
            source: literal(remote.address, remote.port),
        });
    };
    front.on("message", (bytes, remote) => {
        try {
            native = remote;
            record("native", bytes, remote);
            if (fault === "drop" && !dropped) {
                dropped = true;
                return;
            }
            if (fault === "stale" && bytes.readUInt16BE(0) === 8 && !held) {
                held = true;
                timers.push(setTimeout(() => back.send(bytes, port, host), 2200));
                return;
            }
            if (
                fault === "stale" &&
                bytes.readUInt16BE(0) === 8 &&
                held &&
                captures.filter(
                    (item) => item.direction === "server" && item.hex.startsWith("0118"),
                ).length === 0
            )
                return;
            back.send(bytes, port, host);
        } catch (error) {
            context.fixture_error ??= error;
        }
    });
    back.on("message", (bytes, remote) => {
        try {
            record("server", bytes, remote);
            assert(native);
            if (fault === "algorithms" && bytes.readUInt16BE(0) === 0x0113) {
                const fingerprint = attributes(bytes).find((item) => item.kind === 0x8028);
                const prefix = bytes.subarray(0, fingerprint?.offset ?? bytes.length);
                const forged = Buffer.concat([prefix, Buffer.from("8002000400020000", "hex")]);
                forged.writeUInt16BE(forged.length - 20, 2);
                record("injected", forged, front.address());
                front.send(forged, native.port, native.address);
                return;
            }
            front.send(bytes, native.port, native.address);
        } catch (error) {
            context.fixture_error ??= error;
        }
    });
    peer.on("message", (bytes, remote) => {
        echo.push({
            bytes: bytes.length,
            sha256: createHash("sha256").update(bytes).digest("hex"),
            remote: literal(remote.address, remote.port),
        });
        peer.send(bytes, remote.port, remote.address);
    });
}

function verify_case(context, code) {
    const { fault, run, fixture_error } = context;
    assert.equal(fixture_error, undefined);
    if (["password", "encoding", "invalid-peer", "algorithms"].includes(fault)) {
        verify_negative(context, code);
    } else {
        verify_positive(context, code);
    }
}

function verify_negative(context, code) {
    const { fault, run, captures, echo } = context;
    assert.equal(code, 1);
    assert.equal(run.stdout, "");
    const failure = {
        password: "TurnAuthenticationFailed",
        encoding: "TurnCredentialEncodingUnsupported",
        "invalid-peer": "InvalidPort",
        algorithms: "TurnPasswordNegotiationUnsupported",
    }[fault];
    assert.equal(run.stderr, `error: ${failure}\n`);
    if (["encoding", "invalid-peer"].includes(fault)) assert.equal(captures.length, 0);
    if (fault === "algorithms") {
        assert(captures.some((item) => item.direction === "injected"));
        for (const item of captures.filter((packet) => packet.direction === "native"))
            assert(
                !attributes(Buffer.from(item.hex, "hex")).some((attribute) => attribute.kind === 6),
            );
    }
    assert.equal(echo.length, 0);
}

function verify_positive(context, code) {
    const { fault, run, captures, echo, host, back } = context;
    assert.equal(code, 0, run.stderr);
    const events = run.stdout
        .trim()
        .split("\n")
        .map((line) => JSON.parse(line));
    const allocated = events.find((event) => event.event === "allocated");
    assert.equal(allocated.mapped, literal(host, back.address().port));
    assert.equal(echo.length, 3);
    assert(echo.every((item) => item.remote === allocated.relayed));
    const replies = events.filter((event) => event.event === "echo");
    assert.deepEqual(
        replies.map(({ bytes, sha256 }) => ({ bytes, sha256 })),
        echo.map(({ bytes, sha256 }) => ({ bytes, sha256 })),
    );
    assert.deepEqual(
        echo.map((item) => item.bytes),
        [0, 1024, 1900],
    );
    const finished = events.at(-1);
    assert.equal(finished.pool_calls_after_start, 0);
    assert.equal(finished.pool_used, 0);
    assert(finished.keys_cleared);
    assert(finished.allocation_refreshes > 0);
    if (fault === "stale") assert(finished.stale_retries > 0);
    assert.equal(events.find((event) => event.event === "released").remaining_secs, 0);
    let tags = 0;
    for (const item of captures) if (verify_integrity(Buffer.from(item.hex, "hex"))) tags += 1;
    assert(tags >= 8);
}

async function cleanup_case(context, run_error) {
    const { timers, front, back, peer, run, server, directory, captures, echo } = context;
    for (const timer of timers) clearTimeout(timer);
    for (const value of [front, back, peer]) value.close();
    for (const value of [run, server])
        if (value && value.code === null) value.process.kill("SIGTERM");
    let cleanup_error;
    for (const value of [run, server].filter(Boolean)) {
        try {
            await bounded(value.exited, 10000);
        } catch (error) {
            cleanup_error ??= error;
            value.process.kill("SIGKILL");
            await bounded(value.exited, 3000).catch(() => undefined);
        }
    }
    for (const [label, value] of [
        ["probe", run],
        ["coturn", server],
    ])
        if (value) {
            await writeFile(`${directory}/${label}.stdout.log`, value.stdout);
            await writeFile(`${directory}/${label}.stderr.log`, value.stderr);
        }
    await writeFile(`${directory}/captures.json`, JSON.stringify(captures, null, 2));
    await writeFile(`${directory}/peer.json`, JSON.stringify(echo, null, 2));
    await writeFile(
        `${directory}/processes.json`,
        JSON.stringify(
            {
                probe_code: run?.code,
                coturn_code: server.code,
                run_error: run_error ? String(run_error) : null,
                cleanup_error: cleanup_error ? String(cleanup_error) : null,
            },
            null,
            2,
        ),
    );
    if (cleanup_error && !run_error) throw cleanup_error;
}

async function run_case(family, fault) {
    const context = await create_case(family, fault);
    const { host, front, peer } = context;
    let run_error;
    try {
        await delay(200);
        const passwords = { password: "wrong-fixture-password", encoding: "unsupported-\u00ad" };
        context.run = child(probe, [
            literal(host, 0),
            literal(host, front.address().port),
            "zt-user",
            passwords[fault] ?? "local-fixture-only",
            literal(host, fault === "invalid-peer" ? 0 : peer.address().port),
        ]);
        const code = await bounded(context.run.exited, 23000);
        verify_case(context, code);
        results.push({
            name: context.name,
            code,
            echo: context.echo,
            captured: context.captures.length,
        });
    } catch (error) {
        run_error = error;
        throw error;
    } finally {
        await cleanup_case(context, run_error);
    }
}

try {
    for (const family of ["ip4", "ip6"])
        for (const fault of [
            "none",
            "drop",
            "stale",
            "password",
            "encoding",
            "invalid-peer",
            "algorithms",
        ])
            await run_case(family, fault);
    console.log(JSON.stringify({ output: root, cases: results.length, results }, null, 2));
} finally {
    await writeFile(
        `${root}/results.json`,
        JSON.stringify(
            {
                results,
                probe_sha256: createHash("sha256")
                    .update(await readFile(probe))
                    .digest("hex"),
                turnserver_sha256: createHash("sha256")
                    .update(await readFile(turnserver))
                    .digest("hex"),
            },
            null,
            2,
        ),
    );
}
