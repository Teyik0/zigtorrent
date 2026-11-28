import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { connect, createServer as create_tcp_server, type Server } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { engine } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

type Format = "v1" | "v2" | "hybrid";
const data = Buffer.from("abc");
const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ?? "");
const api = await engine(runtime, addon);
const root = await mkdtemp(join(tmpdir(), `zt-webseed-${runtime}-`));
console.log(JSON.stringify({ phase: "starting", root, runtime }));

function metadata(format: Format) {
    const parts = [Buffer.from("d")];
    if (format !== "v1") {
        parts.push(Buffer.from("9:file treed1:fd0:d6:lengthi3e11:pieces root32:"));
        parts.push(createHash("sha256").update(data).digest(), Buffer.from("eee"));
    }
    if (format !== "v2") {
        parts.push(Buffer.from("6:lengthi3e"));
    }
    if (format !== "v1") {
        parts.push(Buffer.from("12:meta versioni2e"));
    }
    parts.push(Buffer.from("4:name1:f12:piece lengthi16384e"));
    if (format !== "v2") {
        parts.push(Buffer.from("6:pieces20:"), createHash("sha1").update(data).digest());
    }
    parts.push(Buffer.from("e"));
    const info = Buffer.concat(parts);
    const topic = format === "v2" ? "btmh:1220" : "btih:";
    const hash = createHash(format === "v2" ? "sha256" : "sha1")
        .update(info)
        .digest("hex");
    return {
        magnet: `magnet:?xt=urn:${topic}${hash}`,
        torrent: Buffer.concat([
            Buffer.from("d4:info"),
            info,
            Buffer.from(format === "v1" ? "e" : "12:piece layersdee"),
        ]),
    };
}

async function complete(api: Engine, handle: number) {
    const finish = Date.now() + 8000;
    while (Date.now() < finish) {
        const snapshot = unwrap(await bounded(api.snapshot(handle)));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "WebseedFailed");
        if (snapshot.state === "complete") {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("WebseedObservationDeadline");
}

function source_server(observed: { requests: number; errors: unknown[] }) {
    return createServer((request, response) => {
        try {
            assert.equal(request.method, "GET");
            assert.equal(request.url, "/f");
            assert.equal(request.headers.range, "bytes=0-2");
            observed.requests += 1;
            response
                .writeHead(206, {
                    Connection: "close",
                    "Content-Length": "3",
                    "Content-Range": "bytes 0-2/3",
                })
                .end(data);
        } catch (error) {
            observed.errors.push(error);
            response.writeHead(500).end();
        }
    });
}

async function exact_read(api: Engine, handle: number) {
    const actual = unwrap(
        await api.read(handle, {
            file_index: 0,
            length_bytes: 3,
            offset_bytes: 0n,
        })
    );
    assert.deepEqual(Buffer.from(actual), data);
}

async function transfer(format: Format, direct: boolean, mapped: boolean) {
    const observed = { errors: [] as unknown[], requests: 0 };
    const server = source_server(observed);
    await new Promise<void>((ready) => server.listen(0, "127.0.0.1", ready));
    const address = server.address();
    assert(address && typeof address === "object");
    const sources = [
        { address: `127.0.0.1:${address.port}`, url: `http://127.0.0.1:${address.port}/f` },
    ];
    const label = `${format}-${direct}-${mapped}`;
    const path = join(root, label);
    const value = metadata(format);
    const options = {
        ...value,
        output_path: path,
        timeout_ms: 5000,
        webseeds: sources,
        ...(mapped ? { file_paths: [{ file_index: 0, path: "renamed" }] } : {}),
    };
    let handle: number | undefined;
    try {
        handle = unwrap(
            await bounded(
                direct
                    ? api.start_v2({ ...options, peer_address: "127.0.0.1:0" })
                    : api.start(options)
            )
        );
        await complete(api, handle);
        await exact_read(api, handle);
        const single_path = mapped ? join(root, "renamed") : path;
        const multi_path = join(path, mapped ? "renamed" : "f");
        assert.deepEqual(await readFile(format === "v1" ? single_path : multi_path), data);
        const torrent = unwrap(await api.export_torrent(handle));
        unwrap(await api.remove(handle));
        handle = undefined;
        server.closeAllConnections();
        await new Promise<void>((closed) => server.close(() => closed()));
        assert.equal(observed.requests, 1);
        handle = unwrap(await api.start({ ...options, resume_existing: true, torrent }));
        const resumed = await complete(api, handle);
        assert.equal(resumed.written_bytes, 0n);
        await exact_read(api, handle);
        assert.equal(observed.requests, 1);
        assert.deepEqual(observed.errors, []);
        console.log(`SDK webseed ${runtime}/${label}: passed`);
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        server.closeAllConnections();
        if (server.listening) {
            await new Promise<void>((closed) => server.close(() => closed()));
        }
    }
}

function socks5_server(hostnames: string[]) {
    return create_tcp_server((client) => {
        client.on("error", () => client.destroy());
        client.once("data", () => {
            client.write(Buffer.from([5, 0]));
            client.once("data", (request: Buffer) => {
                const [version, command, , kind, length] = request;
                if (version !== 5 || command !== 1 || kind !== 3 || length === undefined) {
                    client.destroy();
                    return;
                }
                const host = request.subarray(5, 5 + length).toString();
                const port = request.readUInt16BE(5 + length);
                hostnames.push(host);
                const upstream = connect(port, host === "localhost" ? "127.0.0.1" : host, () => {
                    client.write(Buffer.from([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]));
                    client.pipe(upstream);
                    upstream.pipe(client);
                });
                upstream.on("error", () => client.destroy());
            });
        });
    });
}

async function listen(server: Server | ReturnType<typeof createServer>) {
    await new Promise<void>((ready) => server.listen(0, "127.0.0.1", ready));
    const address = server.address();
    assert(address && typeof address === "object");
    return address.port;
}

async function close(server: Server | ReturnType<typeof createServer>) {
    if ("closeAllConnections" in server) {
        server.closeAllConnections();
    }
    if (server.listening) {
        await new Promise<void>((closed) => server.close(() => closed()));
    }
}

async function hostname_transfer(format: Format, label: string, expect_complete: boolean) {
    const observed = { errors: [] as unknown[], requests: 0 };
    const server = source_server(observed);
    const port = await listen(server);
    const value = metadata(format);
    let handle: number | undefined;
    try {
        handle = unwrap(
            await bounded(
                api.start({
                    ...value,
                    output_path: join(root, `hostname-${label}-${format}`),
                    timeout_ms: expect_complete ? 5000 : 2000,
                    webseeds: [{ url: `http://localhost:${port}/f` }],
                })
            )
        );
        if (expect_complete) {
            await complete(api, handle);
            await exact_read(api, handle);
            assert.equal(observed.requests, 1);
        } else {
            await delay(600);
            const snapshot = unwrap(await api.snapshot(handle));
            assert.notEqual(snapshot.state, "complete");
            assert.equal(observed.requests, 0);
        }
        assert.deepEqual(observed.errors, []);
        console.log(`SDK webseed ${runtime}/hostname-${label}-${format}: passed`);
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        await close(server);
    }
}

async function hostname_routes() {
    await hostname_transfer("v1", "direct", true);
    const hostnames: string[] = [];
    const proxy = socks5_server(hostnames);
    const proxy_port = await listen(proxy);
    try {
        unwrap(
            await api.apply_settings({
                proxy_hostname: "127.0.0.1",
                proxy_hostnames: true,
                proxy_port,
                proxy_type: "socks5",
            })
        );
        for (const format of ["v1", "v2", "hybrid"] as const) {
            await hostname_transfer(format, "socks5", true);
        }
        assert.ok(hostnames.length >= 3);
        assert.ok(hostnames.every((name) => name === "localhost"));
        await close(proxy);
        await hostname_transfer("v1", "socks5-unreachable", false);
    } finally {
        await close(proxy);
        unwrap(await api.apply_settings({ proxy_type: "none" }));
    }
}

try {
    await hostname_routes();
    for (const format of ["v1", "v2", "hybrid"] as const) {
        for (const mapped of [false, true]) {
            await transfer(format, false, mapped);
            if (format !== "v1") {
                await transfer(format, true, mapped);
            }
        }
    }
} finally {
    unwrap(await api.close());
}
