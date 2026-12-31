import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:https";
import type { Socket } from "node:net";
import { data, info_hash } from "./auto_seed_fixture.ts";
import { replace_file } from "./replace_file.ts";
import { options } from "./tls_profile_fixture.ts";
import { Mutator } from "./tls_profile_mutator.ts";

const [, , profile = "", mode = "valid", peer_port_text = "0", output = "."] = process.argv;
const rotations: Record<string, string> = {
    bad_after_started: "bad_certificate",
    wrong_host_after_started: "wrong_host",
};
const rotation = rotations[mode];
assert(
    rotation || ["valid", "wrong_host", "bad_certificate", "wrong_key", "bad_cv"].includes(mode)
);
const peer_port = Number(peer_port_text);
assert(Number.isInteger(peer_port) && peer_port >= 0 && peer_port <= 65_535);
const binary_pattern = /^(?:%[\da-f]{2}){20}$/iu;
const sockets = new Set<Socket>();
let requests = 0;
let secure = 0;
let errors = 0;
let failure: unknown = null;
let mutator: Mutator | undefined;
const entries: { event: string; downloaded: string; left: string; identity: string }[] = [];
function parameter(raw: string, name: string): string {
    const values = raw
        .slice(raw.indexOf("?") + 1)
        .split("&")
        .filter((part) => part.startsWith(`${name}=`));
    assert.equal(values.length, 1, name);
    return values[0]?.slice(name.length + 1) ?? "";
}
function binary(raw: string, name: string): Buffer {
    const value = parameter(raw, name);
    assert.match(value, binary_pattern);
    return Buffer.from(value.replaceAll("%", ""), "hex");
}
function completed(): void {
    let offset = 0;
    for (const [path, length] of [
        ["a", 5000],
        ["nested/b", 7000],
        ["empty", 0],
        ["nested/c", 28_001],
    ] as const) {
        assert.deepEqual(readFileSync(`${output}/${path}`), data.subarray(offset, offset + length));
        offset += length;
    }
    assert.equal(offset, data.length);
}
const server = createServer(options(profile, rotation ? "valid" : mode), (request, response) => {
    try {
        assert(++requests <= 8);
        assert.equal(request.method, "GET");
        assert(request.url && request.url.length <= 2048 && request.url.startsWith("/announce?"));
        assert.deepEqual(binary(request.url, "info_hash"), info_hash);
        const identity = binary(request.url, "peer_id").toString("hex");
        const values = new URL(request.url, "https://localhost").searchParams;
        const event = values.get("event") ?? "";
        const downloaded = values.get("downloaded") ?? "";
        const left = values.get("left") ?? "";
        assert(BigInt(downloaded) >= 0n && BigInt(left) >= 0n);
        if (event === "completed") {
            assert.equal(downloaded, `${data.length}`);
            assert.equal(left, "0");
            completed();
        }
        if (entries[0]) {
            assert.equal(identity, entries[0].identity);
        }
        entries.push({ downloaded, event, identity, left });
        if (rotation && event === "started") {
            server.setSecureContext(options(profile, rotation));
        }
        const compact = Buffer.from([127, 0, 0, 1, 0, 0]);
        compact.writeUInt16BE(peer_port, 4);
        const body = Buffer.concat([
            Buffer.from("d8:intervali30e5:peers6:"),
            compact,
            Buffer.from("e"),
        ]);
        response.writeHead(200, {
            Connection: "close",
            "Content-Length": body.length,
            "Content-Type": "application/x-bittorrent",
        });
        response.end(body, () => {
            process.stdout.write(`answered: ${event}\n`);
        });
    } catch (cause) {
        failure ??= cause;
        response.destroy();
    }
});
server.maxConnections = 8;
server.headersTimeout = 3000;
server.requestTimeout = 3000;
server.on("connection", (socket) => {
    assert(sockets.size < 16);
    sockets.add(socket);
    socket.on("close", () => sockets.delete(socket));
    socket.setTimeout(3000, () => socket.destroy());
});
server.on("secureConnection", (socket) => {
    secure += 1;
    assert.equal(socket.getProtocol(), "TLSv1.3");
    assert.equal(socket.getCipher().standardName, "TLS_AES_128_GCM_SHA256");
    assert.equal(socket.alpnProtocol, "http/1.1");
    sockets.add(socket);
    socket.on("close", () => sockets.delete(socket));
});
server.on("tlsClientError", (_error, socket) => {
    errors += 1;
    process.stdout.write("refused\n");
    socket.destroy();
});
function stats(): void {
    writeFileSync(
        "tracker.stats.tmp",
        JSON.stringify({ entries, errors, mutations: mutator?.mutations ?? 0, requests, secure })
    );
    replace_file("tracker.stats.tmp", "tracker.stats");
}
function stop(): void {
    clearTimeout(deadline);
    mutator?.close();
    mutator?.server.close();
    failure ??= mutator?.failure;
    for (const socket of sockets) {
        socket.destroy();
    }
    server.closeAllConnections();
    server.close(() => {
        stats();
        process.stdin.destroy();
        if (failure) {
            console.error(failure);
            process.exitCode = 1;
        }
    });
}
const deadline = setTimeout(() => {
    failure ??= new Error("TlsProfileDeadline");
    stop();
}, 15_000);
let commands = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (bytes: string) => {
    commands += bytes;
    assert(commands.length <= 16);
    if (commands.includes("\n")) {
        assert.equal(commands, "stop\n");
        stop();
    }
});
server.listen(0, "127.0.0.1", () => {
    const address = server.address();
    assert(address && typeof address === "object");
    if (mode === "bad_cv") {
        mutator = new Mutator(server, address.port);
        mutator.server.listen(0, "127.0.0.1", () => {
            const proxy = mutator?.server.address();
            assert(proxy && typeof proxy === "object");
            process.stdout.write(`listening: 127.0.0.1:${proxy.port}\n`);
        });
    } else {
        process.stdout.write(`listening: 127.0.0.1:${address.port}\n`);
    }
});
