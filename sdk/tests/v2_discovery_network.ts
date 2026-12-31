import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { tls_root_der } from "./https_tracker.ts";
import { plaintext } from "./plaintext_engine.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";
import { Discovery } from "./v2_discovery_fixture.ts";
import { bounded, type Peer, peer, stop } from "./v2_peer_fixture.ts";

type Scenario = "udp" | "http" | "https" | "wrong_root" | "fallback" | "dht" | "pause" | "private";

const modes = {
    dht: "magnet_valid",
    fallback: "magnet_valid",
    http: "magnet_streaming",
    https: "magnet_streaming",
    pause: "magnet_pause_tracker",
    private: "magnet_private",
    udp: "magnet_streaming",
    wrong_root: "magnet_valid",
} as const;
const kinds = {
    dht: "dht",
    fallback: "udp",
    http: "http",
    https: "https",
    pause: "udp",
    private: "dht",
    udp: "udp",
    wrong_root: "https",
} as const;

async function wait_for(check: () => Promise<boolean>): Promise<void> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        if (await check()) {
            return;
        }
        await delay(5);
    }
    throw new Error("V2DiscoveryDeadline");
}

async function marker(remote: Peer, name: string): Promise<void> {
    await wait_for(async () => {
        try {
            await stat(join(remote.directory, name));
            return true;
        } catch (error) {
            if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
                throw error;
            }
            return false;
        }
    });
}

async function snapshot_until(
    engine: Engine,
    handle: number,
    predicate: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    let last: TransferSnapshot | undefined;
    await wait_for(async () => {
        last = unwrap(await engine.snapshot(handle));
        if (last.state === "failed") {
            throw new Error(last.error.message);
        }
        return predicate(last);
    });
    assert(last);
    return last;
}

async function exact_files(remote: Peer): Promise<void> {
    for (const name of ["a", "nested/c", "nested/empty"]) {
        assert.deepEqual(
            await readFile(join(remote.directory, "download", name)),
            await readFile(join(remote.directory, "expected", name))
        );
    }
}

async function gate(engine: Engine, handle: number, remote: Peer): Promise<void> {
    await marker(remote, "peer.first_pending");
    await snapshot_until(engine, handle, (snapshot) => snapshot.tracker.announces >= 2);
    remote.child.stdin?.write("release\n");
}

async function finish(engine: Engine, handle: number, remote: Peer): Promise<void> {
    const snapshot = await snapshot_until(engine, handle, (value) => value.state === "complete");
    assert.equal(snapshot.verified_bytes, 72_770n);
    assert.equal(snapshot.written_bytes, 72_770n);
    assert.equal(snapshot.received_bytes, 72_770n);
    assert.equal(snapshot.uploaded_bytes, 0n);
    assert.equal(snapshot.active_connections, 0);
    await exact_files(remote);
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
}

async function identities(remote: Peer, network: Discovery, paused: boolean): Promise<void> {
    const values: string[] = JSON.parse(await readFile(join(remote.directory, "peer.ids"), "utf8"));
    assert.equal(values.length, paused ? 4 : 3);
    assert.deepEqual(
        values.slice(0, 3),
        new Array(3).fill(network.sessions[0]?.identity.toString("hex"))
    );
    if (paused) {
        assert.equal(values[3], network.sessions[1]?.identity.toString("hex"));
        assert.notEqual(values[0], values[3]);
    }
    assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "2");
}

async function pause_transfer(
    engine: Engine,
    handle: number,
    remote: Peer,
    network: Discovery
): Promise<void> {
    await marker(remote, "peer.paused");
    await snapshot_until(engine, handle, (snapshot) => snapshot.tracker.announces >= 2);
    assert.equal(unwrap(await engine.pause(handle)).state, "paused");
    await tracker_stopped(() => network.sessions[0]?.events);
    assert.deepEqual(
        network.sessions[0]?.events.map((entry) => entry.event),
        [2, 0, 3]
    );
    unwrap(await engine.resume(handle));
    await gate(engine, handle, remote);
}

async function run(engine: Engine, scenario: Scenario): Promise<void> {
    const mode = modes[scenario];
    const remote = await peer(mode);
    const networks: Discovery[] = [];
    let handle: number | undefined;
    try {
        const hash = Buffer.from(await readFile(join(remote.directory, "v2.hash"), "utf8"), "hex");
        const port = Number(remote.address.split(":")[1]);
        if (scenario === "fallback") {
            networks.push(new Discovery("bad_http", hash, port, remote.directory));
        }
        const kind = kinds[scenario];
        const network = new Discovery(kind, hash, port, remote.directory);
        networks.push(network);
        for (const item of networks) {
            await item.listen();
        }
        const trackers =
            kind === "dht"
                ? ""
                : networks.map((item) => `&tr=${encodeURIComponent(item.uri)}`).join("");
        const explicit = scenario === "private" ? `&x.pe=${remote.address}` : "";
        handle = unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btmh:1220${hash.toString("hex")}${trackers}${explicit}`,
                output_path: join(remote.directory, "download"),
                ...(kind === "dht" ? { dht_bootstrap: network.uri } : {}),
                ...(kind === "https" ? { tls_root_der: await trust_root(scenario) } : {}),
                peer_timeout_ms: 4000,
                source_timeout_ms: 4000,
                timeout_ms: 6000,
            })
        );
        await transfer_scenario(engine, handle, remote, network, scenario);
        for (const item of networks) {
            assert.equal(item.failure, null);
            if (scenario !== "private" && scenario !== "wrong_root") {
                assert(item.callbacks > 0);
            }
        }
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        for (const item of networks) {
            await item.close();
        }
        await stop(remote);
    }
}

async function transfer_scenario(
    engine: Engine,
    handle: number,
    remote: Peer,
    network: Discovery,
    scenario: Scenario
): Promise<void> {
    if (scenario === "wrong_root") {
        await tls_rejection(engine, handle, remote, network);
    } else if (scenario === "private") {
        await private_rejection(engine, handle, remote, network);
    } else {
        if (scenario === "pause") {
            await pause_transfer(engine, handle, remote, network);
        }
        if (scenario === "udp" || scenario === "http" || scenario === "https") {
            await gate(engine, handle, remote);
        }
        await finish(engine, handle, remote);
        await verify_discovery(remote, network, scenario);
    }
}

async function trust_root(scenario: Scenario): Promise<Uint8Array> {
    const root =
        scenario === "wrong_root"
            ? await readFile(new URL("./fixtures/wrong_root.der", import.meta.url))
            : tls_root_der;
    const public_bundle = process.argv
        .find((value) => value.startsWith("--public-bundle="))
        ?.slice(16);
    if (public_bundle) {
        return Buffer.concat([await readFile(public_bundle), root]);
    }
    return Uint8Array.from(root);
}

async function tls_rejection(
    engine: Engine,
    handle: number,
    remote: Peer,
    network: Discovery
): Promise<void> {
    await wait_for(async () => {
        const value = unwrap(await engine.snapshot(handle));
        assert.notEqual(value.state, "failed", value.error?.message ?? "");
        return value.tracker.error?.code === "CertificateSignatureInvalid";
    });
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.state, "running");
    assert.equal(snapshot.error, null);
    assert(snapshot.tracker.failures >= 1);
    assert.equal(snapshot.verified_bytes, 0n);
    assert.equal(snapshot.received_bytes, 0n);
    assert.equal(snapshot.tracker.announces, 0);
    assert.equal(network.callbacks, 0);
    await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    await assert.rejects(stat(join(remote.directory, "peer.connections")), { code: "ENOENT" });
}

async function private_rejection(
    engine: Engine,
    handle: number,
    remote: Peer,
    network: Discovery
): Promise<void> {
    await wait_for(async () => unwrap(await engine.snapshot(handle)).state === "failed");
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.state, "failed");
    assert.equal(snapshot.error?.code, "PrivateTorrentDhtForbidden");
    assert.equal(snapshot.received_bytes, 0n);
    assert.equal(network.queries, 0);
    await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
    assert.equal(await readFile(join(remote.directory, "peer.connections"), "utf8"), "1");
    assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "0");
}

async function verify_discovery(
    remote: Peer,
    network: Discovery,
    scenario: Scenario
): Promise<void> {
    if (scenario === "dht") {
        assert.equal(network.queries, 1);
        return;
    }
    await tracker_stopped(() => network.sessions.at(-1)?.events);
    const events = network.sessions.at(-1)?.events.map((entry) => entry.event);
    assert(events);
    assert.equal(events[0], 2, JSON.stringify(events));
    assert.deepEqual(events.slice(-2), [1, 3], JSON.stringify(events));
    const periodic = events.slice(1, -2);
    assert(
        periodic.every((event) => event === 0),
        JSON.stringify(events)
    );
    if (scenario !== "fallback") {
        assert(periodic.length >= 1, JSON.stringify(events));
    }
    if (scenario === "pause") {
        assert.equal(network.sessions.length, 2);
    }
    await identities(remote, network, scenario === "pause");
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
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        unwrap(await engine.apply_settings({ min_announce_interval: 0 }));
        for (const scenario of [
            "udp",
            "http",
            "https",
            "wrong_root",
            "fallback",
            "dht",
            "pause",
            "private",
        ] as const) {
            await run(engine, scenario);
        }
        process.stdout.write(
            `SDK v2 discovery ${runtime}: UDP/HTTP/HTTPS/DHT/fallback/pause/private passed\n`
        );
    } finally {
        unwrap(await engine.close());
    }
}

await main();
