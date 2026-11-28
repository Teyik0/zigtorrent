import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createServer as httpServer } from "node:http";
import { createServer as httpsServer } from "node:https";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const option = (name, fallback) => process.argv.find((v) => v.startsWith(`--${name}=`))
    ?.slice(name.length + 3) ?? fallback;
const requested_output = option("output");
const root = requested_output ? resolve(requested_output) :
    await mkdtemp("/tmp/zigtorrent-websocket-");
const probe = resolve(option("probe", "zig-out/bin/websocket-probe"));
const reference = resolve(option("reference", "docs/verification/native-websocket/reference/ws"));
const { WebSocketServer } = await import(pathToFileURL(`${reference}/wrapper.mjs`).href);
const selected = option("case");
const results = [];
const probe_hash = createHash("sha256").update(await readFile(probe)).digest("hex");
if (requested_output) await mkdir(root, { recursive: false });
console.log(JSON.stringify({ event: "evidence", output: root }));

function bounded(promise, ms = 15000) {
    let timer;
    return Promise.race([promise, new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("ReferenceDeadline")), ms);
    })]).finally(() => clearTimeout(timer));
}

function pem(label, bytes) {
    const encoded = bytes.toString("base64").match(/.{1,64}/gu).join("\n");
    return `-----BEGIN ${label}-----\n${encoded}\n-----END ${label}-----\n`;
}

async function secure_server(family) {
    const fixture = async (name) => await readFile(`sdk/tests/fixtures/${name}.der`);
    return httpsServer({
        cert: pem("CERTIFICATE", family === "ip6" ?
            await readFile(option("leaf6", "docs/verification/native-websocket/fixtures/leaf6.der")) :
            await fixture("leaf")) +
            pem("CERTIFICATE", await fixture("issuer")),
        key: pem("PRIVATE KEY", Buffer.concat([
            Buffer.from("302e020100300506032b657004220420", "hex"), Buffer.alloc(32, 3),
        ])),
        ciphers: "TLS_AES_128_GCM_SHA256", ecdhCurve: "X25519", sigalgs: "ed25519",
        minVersion: "TLSv1.3", maxVersion: "TLSv1.3", ALPNProtocols: ["http/1.1"],
        handshakeTimeout: 2000,
    });
}

function native(args) {
    const child = spawn(probe, args, { stdio: ["ignore", "pipe", "pipe"] });
    const result = { child, stdout: "", stderr: "" };
    for (const name of ["stdout", "stderr"]) child[name].on("data", (data) => {
        result[name] += data.toString();
        if (result[name].length > 1048576) child.kill("SIGKILL");
    });
    result.exited = new Promise((accept, reject) => {
        child.once("error", reject);
        child.once("close", (code, signal) => accept(code ?? signal));
    });
    return result;
}

function bad_frame(mode) {
    const frames = {
        masked: "8180", reserved: "c100", opcode: "8300", utf8: "8101ff",
        continuation: "8000", control: "0900", noncanonical: "817e007d",
        oversized: "827f0000000000010001", invalid64: "827f8000000000000000",
        unexpected: "010161810162", closecode: "880203ed",
        fragments: "0200" + "0000".repeat(256),
    };
    return frames[mode] ? Buffer.from(frames[mode], "hex") : undefined;
}

function observe(ws, mode, record) {
    const malformed = bad_frame(mode);
    if (malformed) {
        ws._socket.write(malformed);
        return;
    }
    if (mode === "truncated") {
        ws._socket.end(Buffer.from("82056162", "hex"));
        return;
    }
    if (mode === "send-timeout") {
        ws._socket.pause();
        return;
    }
    ws.on("message", (bytes, binary) => {
        record.messages.push({ bytes: bytes.length, binary,
            sha256: createHash("sha256").update(bytes).digest("hex") });
        if (record.messages.length > 3) throw new Error("UnexpectedPeerMessages");
        if (!binary && bytes.length > 0) {
            ws.send(bytes.subarray(0, 7), { binary: false, fin: false });
            ws.ping("server-ping");
            ws.send(bytes.subarray(7), { binary: false, fin: true });
        } else ws.send(bytes, { binary });
        if (mode === "remote-close" && record.messages.length === 3) ws.close(1001, "server done");
    });
}

function parse_client_frames(data) {
    const records = [];
    let offset = 0;
    while (offset < data.length) {
        assert(data.length - offset >= 6);
        const start = offset;
        const first = data[offset++];
        const second = data[offset++];
        assert(second & 128, "UnmaskedClientFrame");
        let length = second & 127;
        if (length === 126) { length = data.readUInt16BE(offset); offset += 2; }
        else if (length === 127) { length = Number(data.readBigUInt64BE(offset)); offset += 8; }
        assert(length <= 65536 && offset + 4 + length <= data.length);
        const mask = data.subarray(offset, offset + 4);
        offset += 4;
        const bytes = Buffer.from(data.subarray(offset, offset + length));
        for (let i = 0; i < bytes.length; i++) bytes[i] ^= mask[i % 4];
        offset += length;
        records.push({ opcode: first & 15, final: Boolean(first & 128),
            mask: mask.toString("hex"), bytes: length,
            sha256: createHash("sha256").update(bytes).digest("hex"),
            control: (first & 15) >= 8 ? bytes.toString("hex") : undefined,
            wire_bytes: offset - start });
    }
    return records;
}

function verify_positive(mode, events, record, frames) {
    const done = events.at(-1);
    assert.equal(done.event, "finished");
    assert(done.closed && done.pool_calls === 0 && done.pool_used === 0);
    if (mode === "cancel" || mode === "cancel-loaned") {
        assert(!done.close_sent && !done.close_received);
        assert.equal(record.close_code, 1006);
        if (mode === "cancel") assert.equal(record.messages.length, 0);
        else assert.equal(events.filter((event) => event.event === "message").length, 1);
        return;
    }
    assert(done.close_sent && done.close_received && done.pings === 1 && done.pongs === 1);
    assert.equal(done.peer_code, mode === "normal" ? 1000 : 1001);
    const reports = events.filter((event) => event.event === "message");
    assert.equal(reports.length, 3);
    assert.equal(record.messages.length, 3);
    for (let index = 0; index < reports.length; index++) {
        assert.equal(reports[index].bytes, record.messages[index].bytes);
        assert.equal(reports[index].sha256, record.messages[index].sha256);
    }
    assert.equal(record.ping, "native-ping");
    assert.equal(record.pong, "server-ping");
    assert(frames.some((frame) => frame.opcode === 0));
    assert(frames.some((frame) => frame.opcode === 8));
    assert(frames.some((frame) => frame.opcode === 9));
    assert(frames.some((frame) => frame.opcode === 10));
}

const expected_errors = {
    "read-timeout": "Timeout", "send-timeout": "Timeout",
    "bad-accept": "WebSocketAcceptMismatch",
    "upgrade-list": "WebSocketInvalidUpgrade",
    duplicate: "WebSocketDuplicateHeader",
    extension: "WebSocketExtensionsUnsupported", subprotocol: "WebSocketSubprotocolUnsupported",
    status: "WebSocketStatusRejected", "header-large": "WebSocketHeaderTooLarge",
    "upgrade-truncated": "WebSocketConnectionTruncated", masked: "WebSocketMaskedServer",
    reserved: "WebSocketReservedBits", opcode: "WebSocketOpcodeUnsupported",
    utf8: "WebSocketInvalidUtf8", continuation: "WebSocketUnexpectedContinuation",
    control: "WebSocketInvalidControl", noncanonical: "WebSocketNonCanonicalLength",
    oversized: "WebSocketFrameTooLarge", invalid64: "WebSocketInvalidLength",
    unexpected: "WebSocketUnexpectedData", closecode: "WebSocketInvalidClose",
    fragments: "WebSocketFragmentsFull", truncated: "WebSocketConnectionTruncated",
    "wrong-host": "CertificateHostMismatch", "wrong-root": "CertificateSignatureInvalid",
    "missing-trust": "TlsTrustRequired",
};
const positives = ["normal", "remote-close", "cancel", "cancel-loaned"];
const preflight = ["upgrade-list", "bad-accept", "duplicate", "extension", "subprotocol", "status",
    "header-large", "upgrade-truncated", "wrong-host", "wrong-root", "missing-trust"];

function track_errors(context, socket) {
    if (context.error_sockets.has(socket)) return;
    context.error_sockets.add(socket);
    socket.on("error", (error) => {
        context.record.socket_errors.push(error.code ?? error.message);
    });
}

function response_headers(context, headers) {
    const index = headers.findIndex((header) => header.startsWith("Sec-WebSocket-Accept:"));
    const mode = context.mode;
    if (mode === "upgrade-list") {
        const index = headers.findIndex((header) => header.toLowerCase().startsWith("upgrade:"));
        assert(index >= 0);
        headers[index] = "Upgrade: websocket, h2c";
    }
    if (mode === "bad-accept") headers[index] = "Sec-WebSocket-Accept: wrong";
    if (mode === "duplicate") headers.push(headers[index]);
    if (mode === "extension") headers.push("Sec-WebSocket-Extensions: permessage-deflate");
    if (mode === "subprotocol") headers.push("Sec-WebSocket-Protocol: unexpected");
    context.record.response = [...headers];
}

function upgrade(context, request, socket, head) {
    const { mode, record, wss } = context;
    track_errors(context, socket);
    record.request = { target: request.url, headers: request.headers };
    record.encrypted = Boolean(socket.encrypted);
    if (context.secure) record.tls = { protocol: socket.getProtocol(),
        cipher: socket.getCipher().standardName, alpn: socket.alpnProtocol };
    socket.on("data", (bytes) => {
        context.captured += bytes.length;
        if (context.captured > 2097152) throw new Error("ReferenceCaptureLimit");
        context.captures.push(Buffer.from(bytes));
    });
    if (head.length) context.captures.push(Buffer.from(head));
    if (mode === "status") { socket.end("HTTP/1.1 403 Forbidden\r\n\r\n"); return; }
    if (mode === "header-large") {
        socket.write("HTTP/1.1 101 Switching Protocols\r\nX: " + "x".repeat(9000)); return;
    }
    if (mode === "upgrade-truncated") {
        socket.end("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"); return;
    }
    wss.handleUpgrade(request, socket, head, (ws) => wss.emit("connection", ws));
}

async function start_reference(options) {
    const server = options.secure ? await secure_server(options.family) : httpServer();
    const wss = new WebSocketServer({
        noServer: true, perMessageDeflate: false, maxPayload: 65536,
    });
    const context = { ...options, server, wss, sockets: new Set(), captures: [], captured: 0,
        error_sockets: new WeakSet(), closed: Promise.withResolvers(), connected: false,
        record: { messages: [], request: null, response: null, errors: [], tls_errors: [],
            socket_errors: [] } };
    server.on("connection", (socket) => {
        context.sockets.add(socket);
        track_errors(context, socket);
        socket.on("close", () => context.sockets.delete(socket));
    });
    server.on("secureConnection", (socket) => track_errors(context, socket));
    server.on("tlsClientError", (error, socket) => {
        track_errors(context, socket);
        context.record.tls_errors.push(error.code);
        socket.destroy();
    });
    wss.on("headers", (headers) => response_headers(context, headers));
    wss.on("connection", (ws) => {
        const record = context.record;
        context.connected = true;
        ws.on("error", (error) => record.errors.push(error.message));
        ws.on("ping", (bytes) => { record.ping = bytes.toString(); });
        ws.on("pong", (bytes) => { record.pong = bytes.toString(); });
        ws.on("close", (code) => {
            record.close_code = code;
            context.closed.resolve();
        });
        observe(ws, context.mode, record);
    });
    server.on("upgrade", (request, socket, head) => upgrade(context, request, socket, head));
    context.host = options.family === "ip6" ? "::1" : "127.0.0.1";
    await new Promise((accept, reject) => {
        server.once("error", reject);
        server.listen(0, context.host, accept);
    });
    return context;
}

function arguments_for(context) {
    const { secure, mode, family, host, server } = context;
    const port = server.address().port;
    const url_host = family === "ip6" ? "[::1]" : host;
    const identity = mode === "wrong-host" ? "wrong.test" : url_host;
    const url = `${secure ? "wss" : "ws"}://${identity}:${port}/announce?pass=x%2By`;
    const address = family === "ip6" ? `[::1]:${port}` : `${host}:${port}`;
    const native_mode = positives.includes(mode) || mode.endsWith("timeout") ? mode : "receive";
    const args = [url, address, native_mode];
    if (secure && mode !== "missing-trust") args.push(
        `sdk/tests/fixtures/${mode === "wrong-root" ? "wrong_root" : "root"}.der`);
    return args;
}

function verify_negative(mode, events, child, wire) {
    assert.equal(child.stderr, `error: ${expected_errors[mode]}\n`);
    if (preflight.includes(mode)) {
        assert.equal(child.stdout, "");
        assert.equal(wire.length, 0);
    } else {
        assert.equal(events.length, 2);
        assert.equal(events[0].event, "ready");
        const done = events[1];
        assert(done.event === "failed" && done.closed && done.buffers_erased);
        if (mode === "send-timeout") assert(done.bytes_written > 65536);
        if (mode.endsWith("timeout")) return;
        if (mode === "truncated") return;
        const frames = parse_client_frames(wire);
        assert.equal(frames.length, 1);
        assert.equal(frames[0].opcode, 8);
        let expected_code = 1002;
        if (mode === "utf8") expected_code = 1007;
        if (mode === "oversized") expected_code = 1009;
        if (mode === "fragments") expected_code = 1008;
        assert.equal(frames[0].control,
            Buffer.from([expected_code >> 8, expected_code & 255]).toString("hex"));
    }
}

async function cleanup(context) {
    for (const ws of context.wss.clients) ws.terminate();
    for (const socket of context.sockets) socket.destroy();
    const operations = [context.wss, context.server].map((server) => bounded(
        new Promise((accept, reject) => server.close((error) => error ? reject(error) : accept())),
        3000));
    const settled = await Promise.allSettled(operations);
    return settled.filter((item) => item.status === "rejected").map((item) => String(item.reason));
}

async function run_case(family, secure, mode) {
    const name = `${secure ? "wss" : "ws"}-${family}-${mode}`;
    if (selected && name !== selected) return;
    const output = `${root}/${name}`;
    await mkdir(output);
    const context = await start_reference({ family, secure, mode });
    const args = arguments_for(context);
    const child = native(args);
    let code;
    let failure;
    let frames = [];
    let events = [];
    try {
        code = await bounded(child.exited);
        if (context.connected && mode !== "send-timeout")
            await bounded(context.closed.promise, 3000);
        events = child.stdout.split("\n").filter(Boolean).map((line) => JSON.parse(line));
        const wire = Buffer.concat(context.captures);
        if (positives.includes(mode)) {
            assert.equal(code, 0, child.stderr);
            assert.equal(child.stderr, "");
            frames = mode === "cancel-loaned" ? [] : parse_client_frames(wire);
            verify_positive(mode, events, context.record, frames);
        } else {
            assert.equal(code, 1, child.stderr);
            verify_negative(mode, events, child, wire);
        }
    } catch (cause) {
        failure = cause;
        if (code === undefined) {
            child.child.kill("SIGKILL");
            code = await child.exited.catch((cause) => String(cause));
        }
    }
    const cleanup_errors = await cleanup(context);
    await writeFile(`${output}/frames.json`, JSON.stringify(frames, null, 2));
    await writeFile(`${output}/native.stdout.log`, child.stdout);
    await writeFile(`${output}/native.stderr.log`, child.stderr);
    await writeFile(`${output}/client-wire.bin`, Buffer.concat(context.captures));
    await writeFile(`${output}/reference.json`, JSON.stringify(context.record, null, 2));
    await writeFile(`${output}/process.json`, JSON.stringify({
        code, failure: failure ? String(failure) : null, cleanup_errors, args,
    }, null, 2));
    if (failure) throw failure;
    assert.deepEqual(cleanup_errors, []);
    const result = { name, code, error: child.stderr.trim(), events: events.length };
    results.push(result);
    console.log(JSON.stringify(result));
}

try {
    for (const family of ["ip4", "ip6"]) {
        for (const secure of [false, true]) {
            for (const mode of [...positives, "read-timeout", "send-timeout",
                "upgrade-list", "bad-accept", "duplicate", "extension", "subprotocol",
                "status", "header-large",
                "upgrade-truncated", "masked", "reserved", "opcode", "utf8", "continuation",
                "control", "noncanonical", "oversized", "invalid64", "unexpected", "closecode",
                "fragments", "truncated",
                ...(secure ? ["wrong-host", "wrong-root", "missing-trust"] : [])]) {
                await run_case(family, secure, mode);
            }
        }
    }
} finally {
    await writeFile(`${root}/results.json`, JSON.stringify({ results,
        probe_sha256: probe_hash, reference_version: "8.18.3" }, null, 2));
}
