import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { Bootstrap, bind, bytes_field, field, Queries } from "./dht_listener_fixture.ts";
import { unwrap } from "./unwrap.ts";

const payload = Buffer.alloc(40_001);
for (let index = 0; index < payload.length; index += 1) {
    payload[index] = index % 251;
}

function source(private_torrent = false): { torrent: Buffer; hash: string } {
    const pieces: Buffer[] = [];
    for (let offset = 0; offset < payload.length; offset += 16_384) {
        pieces.push(
            createHash("sha1")
                .update(payload.subarray(offset, offset + 16_384))
                .digest()
        );
    }
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${payload.length}e4:name8:listener12:piece lengthi16384e6:pieces60:`
        ),
        ...pieces,
        Buffer.from(private_torrent ? "7:privatei1ee" : "e"),
    ]);
    return {
        hash: createHash("sha1").update(info).digest("hex"),
        torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
    };
}

async function until<T>(operation: () => Promise<T>, ready: (value: T) => boolean): Promise<T> {
    for (let attempt = 0; attempt < 60; attempt += 1) {
        const result = await operation();
        if (ready(result)) {
            return result;
        }
        await delay(100);
    }
    throw new Error("ListenerDidNotConverge");
}

function live(value: TransferSnapshot): boolean {
    assert.notEqual(value.state, "failed", value.error?.message ?? "TransferFailed");
    return value.listening;
}

async function transfers(engine: Engine, directory: string): Promise<void> {
    const listener = unwrap(await engine.dht_start({ listen_address: "127.0.0.1:0" }));
    assert.equal(listener.phase, "listening");
    assert(listener.bound_address !== null);
    assert.equal(
        (await engine.dht_start({ listen_address: "127.0.0.1:0" })).error?.code,
        "DhtListenerAlreadyRunning"
    );
    const input = source();
    const seed = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            dht_bootstrap: listener.bound_address,
            dht_timeout_ms: 1000,
            peer_timeout_ms: 1000,
            source_path: join(directory, "source"),
            torrent: input.torrent,
        })
    );
    try {
        await until(
            () => engine.snapshot(seed).then(unwrap),
            (value) => live(value) && value.dht.announces > 0
        );
        await download(engine, listener.bound_address, input.hash, directory);
    } finally {
        unwrap(await engine.remove(seed));
    }
    const counters = await until(
        () => engine.dht_snapshot().then(unwrap),
        (value) => value.received >= 3n && value.sent >= 3n
    );
    assert(Object.isFrozen(counters));
    assert.equal(unwrap(await engine.dht_stop()).phase, "stopped");
    assert.equal(unwrap(await engine.dht_stop()).phase, "stopped");
}

async function download(
    engine: Engine,
    bootstrap: string,
    hash: string,
    directory: string
): Promise<void> {
    const handle = unwrap(
        await engine.start({
            dht_bootstrap: bootstrap,
            magnet: `magnet:?xt=urn:btih:${hash}`,
            output_path: join(directory, "download"),
            peer_timeout_ms: 1000,
            source_timeout_ms: 1000,
            timeout_ms: 10_000,
        })
    );
    try {
        const done = await until(
            () => engine.snapshot(handle).then(unwrap),
            (value) => {
                assert.notEqual(value.state, "failed", value.error?.message ?? "TransferFailed");
                return value.state === "complete";
            }
        );
        assert.equal(done.written_bytes, BigInt(payload.length));
        assert.deepEqual(await readFile(join(directory, "download")), payload);
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.info_hash, hash);
        const bytes = unwrap(
            await engine.read(handle, {
                file_index: 0,
                length_bytes: 32,
                offset_bytes: 16370n,
            })
        );
        assert.deepEqual(Buffer.from(bytes), payload.subarray(16_370, 16_402));
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function ipv6(engine: Engine): Promise<void> {
    const listener = unwrap(await engine.dht_start({ listen_address: "[::1]:0" }));
    assert(listener.bound_address !== null);
    const queries = new Queries(true);
    await bind(queries.socket, "::1");
    try {
        const reply = await queries.query(listener.bound_address, "ping");
        assert.equal(bytes_field(reply, "id").toString("hex"), listener.node_id);
    } finally {
        await queries.close();
        unwrap(await engine.dht_stop());
    }
}

async function privacy(engine: Engine, directory: string): Promise<void> {
    const listener = unwrap(await engine.dht_start({ listen_address: "127.0.0.1:0" }));
    assert(listener.bound_address !== null);
    const input = source(true);
    const seed = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            peer_timeout_ms: 1000,
            source_path: join(directory, "source"),
            torrent: input.torrent,
        })
    );
    const queries = new Queries();
    await bind(queries.socket);
    try {
        const status = await until(() => engine.snapshot(seed).then(unwrap), live);
        assert.equal(status.dht.enabled, false);
        const forbidden = await engine.start_seed({
            announce_trackers: false,
            dht_bootstrap: listener.bound_address,
            source_path: join(directory, "source"),
            torrent: input.torrent,
        });
        assert.equal(forbidden.error?.code, "PrivateTorrentDhtForbidden");
        const reply = await queries.query(
            listener.bound_address,
            "get_peers",
            Buffer.concat([Buffer.from("9:info_hash20:"), Buffer.from(input.hash, "hex")])
        );
        assert.equal(field(reply, "values"), null);
        assert.equal(bytes_field(reply, "nodes").length, 0);
    } finally {
        await queries.close();
        unwrap(await engine.remove(seed));
        unwrap(await engine.dht_stop());
    }
}

async function persisted(engine: Engine): Promise<void> {
    const bootstrap = new Bootstrap();
    await bootstrap.start();
    try {
        const started = unwrap(
            await engine.dht_start({ bootstrap: bootstrap.address, listen_address: "127.0.0.1:0" })
        );
        assert(started.bound_address !== null);
        assert.equal(started.bound_address_ip6, null);
        const bound = started.bound_address;
        await until(
            () => engine.dht_snapshot().then(unwrap),
            (value) => value.routing_nodes > 0
        );
        assert.equal(unwrap(await engine.session_settings()).enable_dht, true);
        const saved = await until(
            async () => Buffer.from(unwrap(await engine.save_state())),
            (value) => value.includes(bootstrap.id)
        );
        assert.equal(saved.subarray(0, 25).toString("latin1"), "d9:dht stated7:node-id20:");
        assert.equal(saved.subarray(25, 45).toString("hex"), started.node_id);
        assert(saved.includes(Buffer.from("5:nodes26:")));
        const stopped = unwrap(await engine.dht_stop());
        assert.equal(stopped.phase, "stopped");
        assert.deepEqual(Buffer.from(unwrap(await engine.save_state())), saved);
        unwrap(await engine.load_state(saved));
        const previous = bootstrap.count;
        bootstrap.id = Buffer.alloc(20, 82);
        const restarted = unwrap(await engine.dht_start({ listen_address: bound }));
        assert.equal(restarted.node_id, started.node_id);
        await until(
            () => engine.dht_snapshot().then(unwrap),
            (value) => value.routing_nodes > 0
        );
        assert(bootstrap.count > previous);
        const query = new Queries();
        await bind(query.socket);
        try {
            const reply = await query.query(
                bound,
                "find_node",
                Buffer.concat([Buffer.from("6:target20:"), bootstrap.id])
            );
            const nodes = bytes_field(reply, "nodes");
            assert.equal(nodes.length, 26);
            assert.deepEqual(nodes.subarray(0, 20), bootstrap.id);
        } finally {
            await query.close();
        }
        unwrap(await engine.dht_stop());
        unwrap(await engine.apply_settings({ enable_dht: false }));
        const disabled = await engine.dht_start({ listen_address: "127.0.0.1:0" });
        assert.equal(disabled.error?.code, "DhtDisabled");
        unwrap(await engine.apply_settings({ enable_dht: true }));
    } finally {
        await bootstrap.close();
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const directory = await mkdtemp(join(tmpdir(), "zigtorrent-listener-"));
    const engine: Engine = unwrap(await create(addon));
    try {
        await writeFile(join(directory, "source"), payload);
        assert.equal(unwrap(await engine.dht_snapshot()).phase, "stopped");
        await transfers(engine, directory);
        await ipv6(engine);
        await privacy(engine, directory);
        await persisted(engine);
    } finally {
        await engine.close();
        await rm(directory, { force: true, recursive: true });
    }
    const reopened: Engine = unwrap(await create(addon));
    try {
        await close_running(reopened);
    } finally {
        unwrap(await reopened.close());
    }
    process.stdout.write(`${runtime} Engine DHT transfer/privacy/state/close: passed\n`);
}

async function close_running(engine: Engine): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zigtorrent-dht-close-"));
    const clients: Socket[] = [];
    const endings: Promise<void>[] = [];
    try {
        const source_path = join(directory, "source");
        await writeFile(source_path, payload);
        const listener = unwrap(await engine.dht_start({ listen_address: "127.0.0.1:0" }));
        assert(listener.bound_address !== null);
        for (let index = 0; index < 2; index += 1) {
            const handle: number = unwrap(
                await engine.start_seed({
                    announce_trackers: false,
                    dht_bootstrap: listener.bound_address,
                    dht_timeout_ms: 1000,
                    peer_timeout_ms: 10_000,
                    source_path,
                    torrent: source().torrent,
                })
            );
            const state: TransferSnapshot = await until<TransferSnapshot>(
                () => engine.snapshot(handle).then(unwrap),
                (value) => live(value) && value.dht.announces > 0
            );
            assert(state.bound_address !== null);
            const client = await connect(state.bound_address);
            clients.push(client);
            endings.push(new Promise<void>((resolve) => client.once("close", () => resolve())));
            client.write(Buffer.from([19]));
            await until(
                () => engine.snapshot(handle).then(unwrap),
                (value) => value.active_connections === 1
            );
        }
        unwrap(await engine.close());
        await Promise.race([
            Promise.all(endings),
            delay(2000).then(() => {
                throw new Error("SeedSocketSurvivedClose");
            }),
        ]);
        assert.equal((await engine.dht_snapshot()).error?.code, "EngineClosed");
    } finally {
        for (const client of clients) {
            client.destroy();
        }
        await engine.close();
        await rm(directory, { force: true, recursive: true });
    }
}

function connect(address: string): Promise<Socket> {
    return new Promise<Socket>((resolve, reject) => {
        const client = createConnection({
            host: "127.0.0.1",
            port: Number(address.slice(address.lastIndexOf(":") + 1)),
        });
        client.once("error", reject);
        client.once("connect", () => {
            client.removeListener("error", reject);
            client.on("error", () => undefined);
            client.resume();
            resolve(client);
        });
    });
}

const watchdog = setTimeout(() => {
    process.stderr.write("EngineDhtNetworkDeadlineExceeded\n");
    process.exit(1);
}, 45_000);
try {
    await main();
} finally {
    clearTimeout(watchdog);
}
