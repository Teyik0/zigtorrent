import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer as http_server } from "node:http";
import { type Server, type Socket, createServer as tcp_server } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { data, piece_bytes } from "./auto_seed_fixture.ts";
import { type StalledCounts, StalledPeer } from "./family_stalled_peer.ts";
import { plaintext } from "./plaintext_engine.ts";
import { shared_port } from "./shared_port.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { exact, fixture, observe } from "./v2_utp_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
type Format = "v1" | "v2" | "hybrid";
type Fixture = {
    directory: string;
    source_path: string;
    topic: string;
    torrent: Uint8Array;
    verify(output: string): Promise<void>;
};

async function v1_fixture(): Promise<Fixture> {
    const directory = await mkdtemp(join(tmpdir(), "zt-family-v1-"));
    try {
        const hashes = Buffer.concat(
            [data.subarray(0, piece_bytes), data.subarray(piece_bytes)].map((piece) =>
                createHash("sha1").update(piece).digest()
            )
        );
        const info = Buffer.concat([
            Buffer.from(`d6:lengthi${data.length}e4:name4:data12:piece lengthi32768e6:pieces40:`),
            hashes,
            Buffer.from("e"),
        ]);
        const source_path = join(directory, "source");
        await writeFile(source_path, data);
        return {
            directory,
            source_path,
            topic: `btih:${createHash("sha1").update(info).digest("hex")}`,
            torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
            verify: async (output) => assert.deepEqual(await readFile(output), data),
        };
    } catch (error) {
        await rm(directory, { force: true, recursive: true });
        throw error;
    }
}

async function scenario_fixture(format: Format): Promise<Fixture> {
    if (format === "v1") {
        return v1_fixture();
    }
    const value = await fixture(format === "hybrid");
    return {
        directory: value.directory,
        source_path: join(value.directory, "expected"),
        topic: format === "hybrid" ? `btih:${value.hash_v1}` : `btmh:1220${value.hash}`,
        torrent: value.torrent,
        verify: (output) => exact(value, output),
    };
}

async function share_port(
    attempt: () => Promise<void>,
    discard: () => Promise<void>
): Promise<void> {
    for (let attempts = 1; ; attempts += 1) {
        try {
            await attempt();
            return;
        } catch (error) {
            const { code } = error as NodeJS.ErrnoException;
            if (attempts === 8 || (code !== "EADDRINUSE" && code !== "EACCES")) {
                throw error;
            }
            await discard();
        }
    }
}

async function listen(server: Server, host: string, port: number): Promise<void> {
    await bounded(
        new Promise<void>((ready, reject) => {
            server.once("error", reject);
            server.listen({ host, ipv6Only: true, port }, () => {
                server.off("error", reject);
                ready();
            });
        })
    );
}

async function shut(server: Server): Promise<void> {
    if (server.listening) {
        await bounded(
            new Promise<void>((done, reject) =>
                server.close((error) => (error ? reject(error) : done()))
            )
        );
    }
}

class Trackers {
    readonly silent = tcp_server((socket) => {
        if (process.argv.includes("--data-stall")) {
            const peer = new StalledPeer(socket, this.stalled, this.pieces);
            peer.replacement = this.replacement_address;
            peer.replacement_utp = process.argv.includes("--source-utp");
            this.stalled_peers.push(peer);
        }
        socket.on("data", (bytes) => {
            this.silent_bytes += bytes.length;
            assert(this.silent_bytes < 65_536);
        });
    });
    readonly good = http_server((request, response) => {
        assert(request.url?.startsWith("/announce?"));
        this.announces += 1;
        assert(this.announces <= 16);
        const key = this.peer.length === 18 ? "peers6" : "peers";
        const body = Buffer.concat([
            Buffer.from(`d8:intervali1800e${key.length}:${key}${this.peer.length}:`),
            this.peer,
            Buffer.from("e"),
        ]);
        response.writeHead(200, { "Content-Length": body.length });
        response.end(body);
    });
    readonly sockets = new Set<Socket>();
    readonly stalled: StalledCounts = { requests: 0, sent_bytes: 0 };
    readonly stalled_peers: StalledPeer[] = [];
    pieces?: Buffer[];
    replacement_address?: string;
    injected = Boolean(false);
    announces = 0;
    silent_bytes = 0;
    silent_closed = 0;
    urls: string[] = [];
    peer = Buffer.alloc(0);

    constructor() {
        for (const server of [this.silent, this.good]) {
            server.on("connection", (socket) => {
                assert(this.sockets.size < 16);
                this.sockets.add(socket);
                socket.once("close", () => {
                    if (server === this.silent) {
                        this.silent_closed += 1;
                    }
                    this.sockets.delete(socket);
                });
            });
        }
    }

    async start(peer_address: string, reverse: boolean): Promise<void> {
        const bracket = peer_address.startsWith("[");
        const port = Number(peer_address.slice(peer_address.lastIndexOf(":") + 1));
        this.peer = Buffer.alloc(bracket ? 18 : 6);
        if (bracket) {
            this.peer[15] = 1;
        } else {
            this.peer.set([127, 0, 0, 1]);
        }
        this.peer.writeUInt16BE(port, this.peer.length - 2);
        const good_host = reverse ? "127.0.0.1" : "::1";
        let shared = 0;
        await share_port(
            async () => {
                await listen(this.good, good_host, 0);
                const address = this.good.address();
                assert(address && typeof address === "object");
                shared = address.port;
                await listen(this.silent, reverse ? "::1" : "127.0.0.1", shared);
            },
            () => shut(this.good)
        );
        this.urls = reverse
            ? [`http://[::1]:${shared}/announce`, `http://127.0.0.1:${shared}/announce`]
            : [`http://localhost:${shared}/announce`];
    }

    async start_peer(peer_address: string, reverse: boolean): Promise<void> {
        const port = Number(peer_address.slice(peer_address.lastIndexOf(":") + 1));
        await listen(this.silent, reverse ? "::1" : "127.0.0.1", port);
        this.urls = reverse ? [`[::1]:${port}`, `127.0.0.1:${port}`] : [`localhost:${port}`];
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        for (const server of [this.silent, this.good]) {
            await shut(server);
        }
    }
}

type TransferCheck = {
    handle: number;
    output: string;
    peers: boolean;
    progressing: boolean;
    source: number;
    started_ms: number;
};

function served_bytes(trackers: Trackers): bigint {
    const index = trackers.stalled.piece;
    assert(index !== undefined, "StalledPeerServedNoPiece");
    const piece = trackers.pieces?.[index];
    assert(piece);
    return BigInt(piece.length);
}

async function source_pieces(engine: Engine, source: number, count: number): Promise<Buffer[]> {
    const pieces: Buffer[] = [];
    for (let index = 0; index < count; index += 1) {
        pieces.push(Buffer.from(unwrap(await engine.read_piece_data(source, index))));
    }
    return pieces;
}

async function check_transfer(
    engine: Engine,
    value: Fixture,
    trackers: Trackers,
    options: TransferCheck
): Promise<void> {
    const { handle, output, peers, progressing, source, started_ms } = options;
    const completed = await observe(
        engine,
        handle,
        (snapshot) => snapshot.state === "complete",
        progressing ? 15_000 : fallback_ms + 5500
    );
    assert.equal(completed.verified_bytes, completed.total_bytes);
    assert(completed.verified_bytes > 0n);
    await value.verify(output);
    if (!peers) {
        assert(trackers.announces > 0);
    }
    if (progressing) {
        assert(Date.now() - started_ms > 5000);
    } else if (!peers || process.argv.includes("--data-stall")) {
        assert(trackers.silent_bytes > 0);
        for (const finish = Date.now() + 1000; trackers.silent_closed === 0; ) {
            assert(Date.now() < finish, "SilentConnectionStaysOpen");
            await delay(5);
        }
    }
    if (process.argv.includes("--data-stall")) {
        assert(trackers.stalled.requests > 0);
    }
    if (process.argv.includes("--dynamic=pex")) {
        assert.equal(trackers.stalled_peers.filter((peer) => peer.replacement_sent).length, 1);
    }
    if (process.argv.includes("--dynamic=live") || process.argv.includes("--dynamic=handshake")) {
        assert(trackers.injected);
    }
    if (process.argv.includes("--prefix")) {
        const served = served_bytes(trackers);
        assert(served > 0n);
        const sent = BigInt(trackers.stalled.sent_bytes);
        assert(sent > 0n && sent <= served);
        const seeded = unwrap(await engine.snapshot(source));
        const missing = completed.total_bytes - served;
        if (trackers.injected) {
            assert.equal(sent, served);
            assert.equal(seeded.uploaded_bytes, missing);
        } else {
            assert(seeded.uploaded_bytes >= missing);
            assert(seeded.uploaded_bytes <= completed.total_bytes);
        }
    }
}

async function start_source(
    engine: Engine,
    value: Fixture,
    options: { progressing: boolean; reverse: boolean }
): Promise<number> {
    const { progressing, reverse } = options;
    if (progressing) {
        unwrap(
            await engine.set_rate_limits({
                download_limit_bytes_s: 10_000,
                upload_limit_bytes_s: -1,
            })
        );
    }
    const port = await shared_port();
    const handle = unwrap(
        await engine.start_seed({
            listen_address: `${reverse ? "127.0.0.1" : "[::1]"}:${port}`,
            source_path: value.source_path,
            torrent: value.torrent,
            transport: process.argv.includes("--source-utp") ? "utp" : "tcp",
        })
    );
    if (process.argv.includes("--data-stall") && !progressing) {
        const paced = { download_limit_bytes_s: -1, upload_limit_bytes_s: 32_768 };
        unwrap(await engine.set_rate_limits(paced, handle));
    }
    return handle;
}

const refused_dial_ms = process.platform === "win32" ? 2000 : 0;
const slow_sync_ms = process.platform === "win32" ? 6000 : 0;
const fallback_ms = 2500 + refused_dial_ms * 2 + slow_sync_ms;

async function start_download(
    engine: Engine,
    value: Fixture,
    trackers: Trackers,
    options: {
        auto: boolean;
        imported: boolean;
        output: string;
        peers: boolean;
        progressing: boolean;
    }
): Promise<number> {
    const { auto, imported, output, peers, progressing } = options;
    const magnet =
        `magnet:?xt=urn:${value.topic}` +
        trackers.urls.map((url) => `&${peers ? "x.pe" : "tr"}=${encodeURIComponent(url)}`).join("");
    return unwrap(
        await engine.start({
            magnet,
            output_path: output,
            peer_timeout_ms: progressing ? 5000 : fallback_ms + 2500,
            source_timeout_ms: 5000,
            timeout_ms: progressing ? 12_000 : fallback_ms,
            torrent: imported ? value.torrent : undefined,
            transport: auto ? "auto" : undefined,
        })
    );
}

async function prepare_trackers(
    trackers: Trackers,
    address: string,
    options: { peers: boolean; progressing: boolean; reverse: boolean }
): Promise<void> {
    const { peers, progressing, reverse } = options;
    if (process.argv.includes("--dynamic=pex")) {
        trackers.replacement_address = address;
    }
    if (peers) {
        await trackers.start_peer(address, reverse);
    } else {
        await trackers.start(address, reverse);
    }
    if (process.argv.some((arg) => arg.startsWith("--dynamic="))) {
        const port = address.slice(address.lastIndexOf(":") + 1);
        trackers.urls = [reverse ? `[::1]:${port}` : `127.0.0.1:${port}`];
    }
    if (progressing) {
        const port = address.slice(address.lastIndexOf(":") + 1);
        trackers.urls = [address, `127.0.0.1:${port}`];
    }
}

async function inject_dynamic(
    engine: Engine,
    handle: number,
    address: string,
    trackers: Trackers
): Promise<void> {
    const handshake = process.argv.includes("--dynamic=handshake");
    if (!(process.argv.includes("--dynamic=live") || handshake)) {
        return;
    }
    for (
        const finish = Date.now() + 1000;
        handshake ? trackers.silent_bytes === 0 : trackers.stalled.requests === 0;
    ) {
        assert(Date.now() < finish, "NoDataRequestBeforeInjection");
        await delay(5);
    }
    if (process.argv.includes("--prefix")) {
        const served = served_bytes(trackers);
        const before = await observe(
            engine,
            handle,
            (state) => state.verified_bytes === served,
            1000
        );
        assert.equal(before.written_bytes, served);
    }
    unwrap(await engine.connect_peer(handle, address));
    trackers.injected = true;
}

async function transfer(
    engine: Engine,
    format: Format,
    options: { reverse: boolean; peers: boolean }
): Promise<void> {
    const { reverse, peers } = options;
    const progressing = process.argv.includes("--progressing");
    const imported = process.argv.includes("--imported") || progressing;
    const auto = process.argv.includes("--auto") || progressing;
    const value = await scenario_fixture(format);
    const trackers = new Trackers();
    let source: number | undefined;
    let handle: number | undefined;
    let completed = false;
    try {
        let address = "";
        await share_port(
            async () => {
                source = await start_source(engine, value, { progressing, reverse });
                const state = await observe(engine, source, (snapshot) => snapshot.listening);
                assert(state.bound_address);
                address = state.bound_address;
                if (process.argv.includes("--prefix")) {
                    trackers.pieces = await source_pieces(engine, source, state.piece_count);
                }
                await prepare_trackers(trackers, address, { peers, progressing, reverse });
            },
            async () => {
                assert(source !== undefined);
                unwrap(await engine.remove(source));
                source = undefined;
            }
        );
        assert(source !== undefined);
        const started_ms = Date.now();
        const output = join(value.directory, "output");
        handle = await start_download(engine, value, trackers, {
            auto,
            imported,
            output,
            peers,
            progressing,
        });
        await inject_dynamic(engine, handle, address, trackers);
        await check_transfer(engine, value, trackers, {
            handle,
            output,
            peers,
            progressing,
            source,
            started_ms,
        });
        process.stdout.write(
            "SdkFamilyCase " +
                JSON.stringify({
                    auto,
                    dynamic: process.argv.find((arg) => arg.startsWith("--dynamic=")),
                    elapsed_ms: Date.now() - started_ms,
                    format,
                    imported,
                    peers,
                    prefix_bytes: trackers.stalled.sent_bytes,
                    progressing,
                    reverse,
                    source_utp: process.argv.includes("--source-utp"),
                    stalled_requests: trackers.stalled.requests,
                }) +
                "\n"
        );
        completed = true;
    } catch (cause) {
        const report = {
            argv: process.argv,
            directory: value.directory,
            error:
                cause instanceof Error
                    ? { message: cause.message, stack: cause.stack }
                    : String(cause),
            format,
            receiver: handle === undefined ? null : await engine.snapshot(handle),
            reverse,
            source: source === undefined ? null : await engine.snapshot(source),
            stalled: trackers.stalled,
        };
        const encoded = JSON.stringify(report, (_key, value: unknown) =>
            typeof value === "bigint" ? value.toString() : value
        );
        console.error(`SdkFamilyFailure ${encoded}`);
        await writeFile(join(value.directory, "failure.json"), `${encoded}\n`).catch((error) => {
            console.error("SdkFamilyFailureCapture", error);
        });
        throw cause;
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (source !== undefined) {
            unwrap(await engine.remove(source));
        }
        if (progressing) {
            unwrap(
                await engine.set_rate_limits({
                    download_limit_bytes_s: -1,
                    upload_limit_bytes_s: -1,
                })
            );
        }
        await trackers.close();
        if (completed) {
            await rm(value.directory, { force: true, recursive: true });
        }
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        for (const reverse of process.argv.includes("--progressing") ? [false] : [false, true]) {
            const formats =
                process.argv.includes("--imported") || process.argv.includes("--progressing")
                    ? (["v2", "hybrid"] as const)
                    : (["v1", "v2", "hybrid"] as const);
            for (const format of formats) {
                await transfer(engine, format, {
                    peers: process.argv.includes("--peers"),
                    reverse,
                });
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}

await main();
