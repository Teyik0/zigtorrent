import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { createConnection } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { TcpListenerSnapshot } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { fill, tree } from "./large_v2_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

type Fixture = {
    name: string;
    data: Buffer;
    torrent: Buffer;
    hashes: Buffer[];
    path: string;
    torrent_path: string;
};

const runtime = process.argv[2] ?? "bun";
assert(runtime === "bun" || runtime === "node");
const reference_arg = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
assert(reference_arg, "MissingSharedTcpCppReference");
const reference = resolve(reference_arg);
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const api: typeof import("../src/index.ts") = await import(
    runtime === "bun" ? "../src/index.ts" : "../dist/index.js"
);
const root = await mkdtemp(join(tmpdir(), `zt-shared-tcp-${runtime}-`));
console.log(JSON.stringify({ addon, phase: "starting", reference, root, runtime }));
const engine = unwrap(await api.create_engine({ native_path: addon, network_autostart: false }));
const transfers: number[] = [];
const downloads: string[] = [];
let endpoint = "";

async function fixture(name: string, format: "v1" | "v2" | "hybrid"): Promise<Fixture> {
    const directory = join(root, name);
    await mkdir(directory);
    const data = Buffer.alloc(262_161);
    for (let begin = 0; begin < data.length; begin += 16_384) {
        fill(data.subarray(begin, Math.min(begin + 16_384, data.length)), begin);
    }
    let info: Buffer;
    if (format === "v1") {
        data[0] = name.length;
        const hashes: Buffer[] = [];
        for (let begin = 0; begin < data.length; begin += 16_384) {
            hashes.push(
                createHash("sha1")
                    .update(data.subarray(begin, begin + 16_384))
                    .digest()
            );
        }
        info = Buffer.concat([
            Buffer.from(
                `d6:lengthi${data.length}e4:name${name.length}:${name}` +
                    `12:piece lengthi16384e6:pieces${hashes.length * 20}:`
            ),
            ...hashes,
            Buffer.from("e"),
        ]);
    } else {
        info = Buffer.concat([
            Buffer.from(
                `d9:file treed${name.length}:${name}d0:d6:lengthi${data.length}e11:pieces root32:`
            ),
            tree(data.length, 0).root,
            Buffer.from(
                "eee" +
                    (format === "hybrid" ? `6:lengthi${data.length}e` : "") +
                    `12:meta versioni2e4:name${name.length}:${name}12:piece lengthi524288e`
            ),
            ...(format === "hybrid"
                ? [Buffer.from("6:pieces20:"), createHash("sha1").update(data).digest()]
                : []),
            Buffer.from("e"),
        ]);
    }
    const torrent = Buffer.concat([
        Buffer.from("d4:info"),
        info,
        Buffer.from(format === "v1" ? "e" : "12:piece layersdee"),
    ]);
    const hashes =
        format === "v1"
            ? [createHash("sha1").update(info).digest()]
            : [
                  createHash("sha256").update(info).digest().subarray(0, 20),
                  ...(format === "hybrid" ? [createHash("sha1").update(info).digest()] : []),
              ];
    const path = join(directory, name);
    const torrent_path = join(directory, "source.torrent");
    await writeFile(path, data);
    await writeFile(torrent_path, torrent);
    return { data, hashes, name, path: format === "v1" ? path : directory, torrent, torrent_path };
}

async function start(value: Fixture): Promise<number> {
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            listen_address: endpoint,
            peer_timeout_ms: 5000,
            source_path: value.path,
            torrent: value.torrent,
        })
    );
    transfers.push(handle);
    const ready = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => {
            assert.notEqual(
                snapshot.state,
                "failed",
                snapshot.error?.message ?? "SharedTcpSeedFailed"
            );
            return snapshot.listening;
        }
    );
    assert.equal(ready.bound_address, endpoint);
    assert.equal(ready.verified_bytes, BigInt(value.data.length));
    return handle;
}

async function cpp_download(value: Fixture, label: string): Promise<void> {
    const directory = join(root, label);
    await mkdir(directory);
    const port = endpoint.slice(endpoint.lastIndexOf(":") + 1);
    const child = new Process(reference, [value.torrent_path, directory, port]);
    try {
        assert.equal(await bounded(child.closed, 30_000), 0, child.errors);
        assert.deepEqual(await readFile(join(directory, value.name)), value.data);
        downloads.push(label);
    } finally {
        await child.stop();
        await writeFile(join(directory, "cpp.stdout.log"), child.output);
        await writeFile(join(directory, "cpp.stderr.log"), child.errors);
        await writeFile(
            join(directory, "cpp.status.json"),
            JSON.stringify(
                {
                    exit_code: child.child.exitCode,
                    signal: child.child.signalCode,
                },
                null,
                2
            )
        );
    }
}

async function rejected(hash: Buffer): Promise<void> {
    const port = Number(endpoint.slice(endpoint.lastIndexOf(":") + 1));
    const socket = createConnection({ host: "127.0.0.1", port });
    let received = 0;
    const closed = new Promise<void>((done, fail) => {
        socket.on("data", (bytes: Buffer) => {
            received += bytes.length;
        });
        socket.once("close", () => done());
        socket.once("error", (error: NodeJS.ErrnoException) => {
            if (error.code === "ECONNRESET") {
                done();
            } else {
                fail(error);
            }
        });
        socket.once("connect", () => {
            const prefix = Buffer.alloc(48);
            prefix[0] = 19;
            prefix.write("BitTorrent protocol", 1);
            hash.copy(prefix, 28);
            socket.write(prefix);
        });
    });
    try {
        await bounded(closed, 2000);
        assert.equal(received, 0);
    } finally {
        socket.destroy();
    }
}

async function remove(handle: number): Promise<void> {
    unwrap(await engine.remove(handle));
    transfers.splice(transfers.indexOf(handle), 1);
}

async function download_pair(first: Fixture, second: Fixture, prefix: string): Promise<void> {
    const results = await Promise.allSettled([
        cpp_download(first, `${prefix}-a`),
        cpp_download(second, `${prefix}-b`),
    ]);
    for (const result of results) {
        if (result.status === "rejected") {
            throw result.reason;
        }
    }
}

function primary_hash(value: Fixture): Buffer {
    const [hash] = value.hashes;
    assert(hash?.length === 20);
    return hash;
}

async function initial_pair(): Promise<void> {
    const first = await fixture("first", "v1");
    const second = await fixture("second", "v1");
    const a = await start(first);
    const b = await start(second);
    await download_pair(first, second, "initial");
    assert.equal(unwrap(await engine.pause(a)).state, "paused");
    await rejected(primary_hash(first));
    await cpp_download(second, "other-during-pause");
    unwrap(await engine.resume(a));
    await until(
        async () => unwrap(await engine.snapshot(a)),
        (snapshot) => snapshot.listening
    );
    await cpp_download(first, "resumed-a");
    await remove(a);
    await rejected(primary_hash(first));
    await cpp_download(second, "other-after-remove");
    const replacement = await start(first);
    assert.notEqual(replacement, a);
    await cpp_download(first, "reused-owner");
    await remove(replacement);
    await remove(b);
}

async function v2_pair(format: "v2" | "hybrid"): Promise<void> {
    const other = await fixture(`${format}-anchor`, "v1");
    const value = await fixture(`${format}-payload`, format);
    const a = await start(other);
    const b = await start(value);
    await download_pair(other, value, format);
    assert.equal(unwrap(await engine.pause(b)).state, "paused");
    for (const hash of value.hashes) {
        await rejected(hash);
    }
    await cpp_download(other, `${format}-other-during-pause`);
    unwrap(await engine.resume(b));
    await until(
        async () => unwrap(await engine.snapshot(b)),
        (snapshot) => snapshot.listening
    );
    await cpp_download(value, `${format}-resumed`);
    await remove(a);
    await remove(b);
}

async function cached_pair(format: "v1" | "v2" | "hybrid", dynamic: boolean): Promise<void> {
    const label = `cached-${format}-${dynamic ? "dynamic" : "automatic"}`;
    const other = await fixture(`${label}-anchor`, "v1");
    const value = await fixture(`${label}-payload`, format);
    const a = await start(other);
    const options = {
        dynamic_selection: dynamic,
        output_path: value.path,
        resume_existing: true,
        seed_after_download: {},
        torrent: value.torrent,
    };
    const b = unwrap(
        format === "v1"
            ? await engine.start({
                  ...options,
                  magnet: `magnet:?xt=urn:btih:${primary_hash(value).toString("hex")}&x.pe=127.0.0.1:1`,
              })
            : await engine.start_v2({ ...options, peer_address: "127.0.0.1:1" })
    );
    transfers.push(b);
    const ready = await until(
        async () => unwrap(await engine.snapshot(b)),
        (snapshot) => {
            assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? label);
            return snapshot.state === "complete" && snapshot.listening;
        }
    );
    assert.equal(ready.bound_address, endpoint);
    assert.equal(ready.verified_bytes, BigInt(value.data.length));
    assert.equal(ready.written_bytes, 0n);
    await download_pair(other, value, label);
    assert.equal(unwrap(await engine.pause(b)).state, "paused");
    for (const hash of value.hashes) {
        await rejected(hash);
    }
    await cpp_download(other, `${label}-other-during-pause`);
    unwrap(await engine.resume(b));
    await until(
        async () => unwrap(await engine.snapshot(b)),
        (snapshot) => snapshot.listening
    );
    await cpp_download(value, `${label}-resumed`);
    await remove(b);
    for (const hash of value.hashes) {
        await rejected(hash);
    }
    await remove(a);
}

let status: TcpListenerSnapshot | undefined;
try {
    assert.equal(unwrap(await engine.listen_tcp_snapshot()).phase, "stopped");
    assert.equal(
        (await engine.listen_tcp({ listen_address: "bad-address:0" })).error?.code,
        "InvalidListenAddress"
    );
    const listening = unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    assert.equal(listening.phase, "running");
    const relistened = unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    endpoint = relistened.bound_address ?? "";
    assert.equal(relistened.phase, "running");
    assert.match(endpoint, /^127\.0\.0\.1:\d+$/u);
    assert.notEqual(endpoint, listening.bound_address);
    await initial_pair();
    await v2_pair("v2");
    await v2_pair("hybrid");
    for (const format of ["v1", "v2", "hybrid"] as const) {
        await cached_pair(format, false);
        await cached_pair(format, true);
    }
    status = unwrap(await engine.listen_tcp_snapshot());
    assert.equal(status.bound_address, endpoint);
    assert.equal(status.error, null);
    assert(status.connections_routed >= BigInt(downloads.length));
    assert(status.connections_rejected >= 5n);
    assert.equal(unwrap(await engine.listen_tcp_stop()).bound_address, null);
} catch (cause) {
    await writeFile(
        join(root, "failure.json"),
        JSON.stringify(
            {
                error:
                    cause instanceof Error
                        ? { message: cause.message, stack: cause.stack }
                        : String(cause),
                listener: await engine.listen_tcp_snapshot(),
                transfers: await Promise.all(transfers.map((handle) => engine.snapshot(handle))),
            },
            (_key, value: unknown) => (typeof value === "bigint" ? value.toString() : value),
            2
        )
    );
    throw cause;
} finally {
    for (const handle of [...transfers]) {
        await engine.remove(handle);
    }
    await engine.close();
    await writeFile(
        join(root, "report.json"),
        JSON.stringify(
            {
                downloads,
                endpoint,
                runtime,
                status,
            },
            (_key, value: unknown) => (typeof value === "bigint" ? value.toString() : value),
            2
        )
    );
}
assert.equal((await engine.listen_tcp_snapshot()).error?.code, "EngineClosed");
console.log(
    JSON.stringify({ downloads: downloads.length, endpoint, phase: "passed", root, runtime })
);
