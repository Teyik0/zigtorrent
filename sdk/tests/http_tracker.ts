import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { check_https_rejections, create_https_tracker, tls_root_der } from "./https_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";

const binary_parameter = /^(?:%[0-9A-Fa-f]{2}){20}$/u;
const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const hashes = Buffer.concat(
    [0, 32_768].map((offset) =>
        createHash("sha1")
            .update(data.subarray(offset, Math.min(offset + 32_768, data.length)))
            .digest()
    )
);
const info = Buffer.concat([
    Buffer.from("d6:lengthi40001e4:name4:data12:piece lengthi32768e6:pieces40:"),
    hashes,
    Buffer.from("e"),
]);
const hash = createHash("sha1").update(info).digest();

type Session = {
    events: string[];
    identity?: string;
    key?: string;
    announce_port?: string;
};
type State = { download: Session; seed: Session; failure: unknown; peer_port: number };

async function until(engine: Engine, handle: number, seed = false): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + 5000; Date.now() < deadline; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "UnexpectedFailure");
        if (
            seed
                ? snapshot.listening && snapshot.tracker.announces > 0
                : snapshot.state === "complete"
        ) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("HttpTrackerDeadline");
}

function binary(url: string, name: string): Buffer {
    const value = url
        .split("&")
        .find((field) => field.startsWith(`${name}=`))
        ?.slice(name.length + 1);
    assert(value && binary_parameter.test(value));
    return Buffer.from(value.replaceAll("%", ""), "hex");
}

function respond(state: State, request: IncomingMessage, response: ServerResponse): void {
    assert.equal(request.method, "GET");
    const raw = request.url ?? "";
    assert(raw.startsWith("/announce?token=a%2Bb&"));
    const url = new URL(raw, "http://localhost");
    assert.equal(url.searchParams.get("token"), "a+b");
    assert.deepEqual(binary(raw.slice(raw.indexOf("?") + 1), "info_hash"), hash);
    const seeding = url.searchParams.get("mode") === "seed";
    const session = seeding ? state.seed : state.download;
    assert(session.events.length < 8);
    const identity = binary(raw.slice(raw.indexOf("?") + 1), "peer_id").toString("hex");
    session.identity ??= identity;
    assert.equal(identity, session.identity);
    session.key ??= url.searchParams.get("key") ?? "";
    session.announce_port ??= url.searchParams.get("port") ?? "";
    assert.equal(url.searchParams.get("key"), session.key);
    assert.equal(url.searchParams.get("port"), session.announce_port);
    assert(Number(session.announce_port) > 0);
    const event = url.searchParams.get("event") ?? "none";
    session.events.push(event);
    assert.equal(url.searchParams.get("left"), !seeding && event === "started" ? "1" : "0");
    assert.equal(
        url.searchParams.get("downloaded"),
        seeding || event === "started" ? "0" : "40001"
    );
    assert.equal(url.searchParams.get("uploaded"), seeding && event === "stopped" ? "40001" : "0");
    const peer = Buffer.from([127, 0, 0, 1, 0, 0]);
    peer.writeUInt16BE(state.peer_port, 4);
    const peers = !seeding && event === "started" ? peer : Buffer.alloc(0);
    const body = Buffer.concat([
        Buffer.from(`d8:intervali1800e5:peers${peers.length}:`),
        peers,
        Buffer.from("e"),
    ]);
    response.writeHead(200, { "Content-Length": body.length, "Content-Type": "text/plain" });
    response.end(body);
}

export async function check_http_tracker(engine: Engine, directory: string): Promise<void> {
    await check_tracker_transfer(engine, directory, false);
    await check_tracker_transfer(engine, directory, true);
    await check_https_rejections(engine, directory, hash);
}

async function check_tracker_transfer(
    engine: Engine,
    directory: string,
    secure: boolean
): Promise<void> {
    const scheme = secure ? "https" : "http";
    const source = join(directory, `${scheme}-source`);
    const output = join(directory, `${scheme}-download`);
    await writeFile(source, data);
    let seed: number | undefined;
    const state: State = {
        download: { events: [] },
        failure: null,
        peer_port: 0,
        seed: { events: [] },
    };
    const create_server = secure ? create_https_tracker : createServer;
    const server = create_server((request, response) => {
        try {
            respond(state, request, response);
        } catch (cause) {
            state.failure ??= cause;
            response.destroy();
        }
    });
    try {
        await new Promise<void>((resolve, reject) => {
            server.once("error", reject);
            server.listen(0, "127.0.0.1", resolve);
        });
        const address = server.address();
        assert(address && typeof address === "object");
        const tracker = `${scheme}://127.0.0.1:${address.port}/announce?token=a%2Bb`;
        const seed_url = `${tracker}&mode=seed`;
        const metainfo = Buffer.concat([
            Buffer.from(`d8:announce${seed_url.length}:${seed_url}4:info`),
            info,
            Buffer.from("e"),
        ]);
        const root = secure ? Uint8Array.from(tls_root_der) : undefined;
        seed = unwrap(
            await engine.start_seed({ source_path: source, tls_root_der: root, torrent: metainfo })
        );
        root?.fill(0);
        const ready = await until(engine, seed, true);
        state.peer_port = Number(ready.bound_address?.split(":").at(-1));
        assert(state.peer_port > 0);
        await check_download(engine, state, { output, secure, tracker });
        unwrap(await engine.remove(seed));
        seed = undefined;
        await tracker_stopped(() => state.seed.events);
        assert.equal(state.failure, null);
        assert.deepEqual(state.seed.events, ["started", "stopped"]);
    } finally {
        if (seed !== undefined) {
            unwrap(await engine.remove(seed));
        }
        server.closeAllConnections();
        if (server.listening) {
            await new Promise<void>((resolve) => server.close(() => resolve()));
        }
    }
}

async function check_download(
    engine: Engine,
    state: State,
    options: { output: string; secure: boolean; tracker: string }
): Promise<void> {
    const { output, secure, tracker } = options;
    const root = secure ? Uint8Array.from(tls_root_der) : undefined;
    const download = unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${hash.toString("hex")}&tr=${encodeURIComponent(tracker)}`,
            output_path: output,
            timeout_ms: 5000,
            tls_root_der: root,
        })
    );
    root?.fill(0);
    try {
        const completed = await until(engine, download);
        await tracker_stopped(() => state.download.events);
        assert.equal(state.failure, null);
        assert.deepEqual(state.download.events, ["started", "completed", "stopped"]);
        assert.equal(completed.verified_bytes, 40001n);
        assert.equal(completed.received_bytes, 40001n);
        assert.equal(completed.tracker.failures, 0);
        assert.equal(completed.tracker.announces, 1);
        const metadata = unwrap(await engine.metadata(download));
        assert.equal(metadata.info_hash, hash.toString("hex"));
        assert.equal(metadata.length_bytes, 40001n);
        assert.equal(metadata.piece_count, 2);
        assert.deepEqual(await readFile(output), data);
    } finally {
        unwrap(await engine.remove(download));
    }
}
