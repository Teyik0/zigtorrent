import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { tls_root_der } from "./https_tracker.ts";
import { catalogue, exact_files, observe } from "./hybrid_checks.ts";
import { hybrid_peer, stop_hybrid } from "./hybrid_process.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";
import { Discovery } from "./v2_discovery_fixture.ts";
import { bounded, type Peer } from "./v2_peer_fixture.ts";

type Kind = "udp" | "http" | "https" | "dht";

async function hash(remote: Peer): Promise<Buffer> {
    return Buffer.from(await readFile(join(remote.directory, "v1.hash"), "utf8"), "hex");
}

async function mirror(remote: Peer): Promise<Buffer> {
    const hash = Buffer.from(await readFile(join(remote.directory, "v2.hash"), "utf8"), "hex");
    return hash.subarray(0, 20);
}

function mirrored(network: Discovery): void {
    assert(network.mirror_sessions.length <= 1);
    for (const session of network.mirror_sessions) {
        assert.deepEqual(session.identity, network.sessions[0]?.identity);
        assert.equal(session.events[0]?.event, 2);
    }
}

async function start(
    engine: Engine,
    remote: Peer,
    network: Discovery,
    kind: Kind,
    explicit = false
): Promise<number> {
    const identity = (await hash(remote)).toString("hex");
    const tracker = kind === "dht" ? "" : `&tr=${encodeURIComponent(network.uri)}`;
    const peer = explicit ? `&x.pe=${remote.address}` : "";
    return unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${identity}${tracker}${peer}`,
            output_path: join(remote.directory, "download"),
            peer_timeout_ms: 4000,
            source_timeout_ms: 4000,
            timeout_ms: 6000,
            ...(kind === "dht" ? { dht_bootstrap: network.uri } : {}),
            ...(kind === "https" ? { tls_root_der: Uint8Array.from(tls_root_der) } : {}),
        })
    );
}

async function until(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => Promise<boolean> | boolean
): Promise<TransferSnapshot> {
    const started_ms = performance.now();
    let latest: TransferSnapshot | undefined;
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        latest = snapshot;
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        if (await accepts(snapshot)) {
            return snapshot;
        }
        await delay(5);
    }
    const diagnostics = JSON.stringify(
        { elapsed_ms: performance.now() - started_ms, snapshot: latest },
        (_key, value: unknown) => (typeof value === "bigint" ? `${value}n` : value)
    );
    throw new Error(`BtihDiscoveryDeadline:${diagnostics}`);
}

async function wait_data(
    engine: Engine,
    handle: number,
    remote: Peer,
    name: string
): Promise<void> {
    await until(engine, handle, async () => {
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

async function gated(engine: Engine, handle: number, remote: Peer): Promise<void> {
    await wait_data(engine, handle, remote, "peer.data_pending");
    await until(engine, handle, (snapshot) => snapshot.tracker.announces >= 2);
    remote.child.stdin?.write("data\n");
}

async function finish(engine: Engine, handle: number, remote: Peer): Promise<void> {
    const snapshot = await observe(engine, handle);
    assert.equal(snapshot.verified_bytes, 72_770n);
    assert.equal(snapshot.received_bytes, 72_770n);
    assert.equal(snapshot.written_bytes, 72_770n);
    assert.equal(snapshot.uploaded_bytes, 0n);
    await catalogue(engine, handle, remote);
    await exact_files(remote);
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
}

async function identities(remote: Peer, network: Discovery): Promise<void> {
    const ids: string[] = JSON.parse(await readFile(join(remote.directory, "peer.ids"), "utf8"));
    assert.equal(ids.length, 3);
    assert(ids.every((value) => value === ids[0]));
    if (network.sessions.length > 0) {
        assert.equal(ids[0], network.sessions[0]?.identity.toString("hex"));
    }
}

async function tracker_cycle(
    network: Discovery,
    options: {
        periodic: boolean;
        session_index?: number;
        started_left?: bigint;
    }
): Promise<void> {
    const index = options.session_index ?? 0;
    await tracker_stopped(() => network.sessions[index]?.events);
    assert.equal(network.sessions.length, index + 1);
    const entries = network.sessions[index]?.events;
    assert(entries && entries.length >= 3);
    assert.equal(entries[0]?.event, 2);
    assert.equal(entries[0]?.left, options.started_left ?? 1n);
    assert.deepEqual(
        entries.slice(-2).map((entry) => entry.event),
        [1, 3]
    );
    const repeats = entries.slice(1, -2);
    if (options.periodic) {
        assert.equal(repeats[0]?.left, 72_770n);
    }
    let previous_left = 72_770n;
    for (const entry of repeats) {
        assert.equal(entry.event, 0);
        assert(entry.left === previous_left || entry.left === 0n);
        assert.equal(entry.downloaded, 72_770n - entry.left);
        previous_left = entry.left;
    }
    for (const entry of entries.slice(-2)) {
        assert.equal(entry.downloaded, 72_770n);
        assert.equal(entry.left, 0n);
    }
}

async function successful(engine: Engine, kind: Kind): Promise<void> {
    const remote = await hybrid_peer(kind === "dht" ? "btih_valid" : "btih_tracker");
    const port = Number(remote.address.split(":").at(-1));
    const network = new Discovery(
        kind,
        await hash(remote),
        port,
        remote.directory,
        await mirror(remote)
    );
    let handle: number | undefined;
    try {
        await network.listen();
        handle = await start(engine, remote, network, kind);
        if (kind !== "dht") {
            await gated(engine, handle, remote);
        }
        await finish(engine, handle, remote);
        await identities(remote, network);
        assert.equal(network.failure, null);
        if (kind === "dht") {
            assert.equal(network.queries, 1);
            assert.equal(unwrap(await engine.snapshot(handle)).dht.announces, 0);
        } else {
            await tracker_cycle(network, { periodic: true });
            mirrored(network);
        }
    } catch (cause) {
        const diagnostics = JSON.stringify(
            { failure: network.failure, kind, sessions: network.sessions },
            (_key, value: unknown) => (typeof value === "bigint" ? `${value}n` : value)
        );
        throw new Error(`BtihDiscovery:${diagnostics}`, { cause });
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await network.close();
        await stop_hybrid(remote);
    }
}

async function fallback(engine: Engine): Promise<void> {
    const first = await hybrid_peer("btih_metadata_only");
    let second: Peer | undefined;
    let network: Discovery | undefined;
    let handle: number | undefined;
    try {
        second = await hybrid_peer("btih_hash_peer");
        network = new Discovery(
            "udp",
            await hash(first),
            Number(second.address.split(":").at(-1)),
            first.directory,
            await mirror(first)
        );
        await network.listen();
        handle = await start(engine, first, network, "udp", true);
        await finish(engine, handle, first);
        assert.equal(await bounded(second.closed), 0, second.stderr());
        const identity = network.sessions[0]?.identity.toString("hex");
        assert(identity);
        for (const remote of [first, second]) {
            const ids: string[] = JSON.parse(
                await readFile(join(remote.directory, "peer.ids"), "utf8")
            );
            assert(ids.length > 0 && ids.every((value) => value === identity));
        }
        assert.equal(network.failure, null);
        await tracker_cycle(network, { periodic: false });
        mirrored(network);
        assert.equal(await readFile(join(second.directory, "peer.layer_queries"), "utf8"), "2");
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (network) {
            await network.close();
        }
        if (second) {
            await stop_hybrid(second);
        }
        await stop_hybrid(first);
    }
}

async function pause_tracker(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("btih_tracker_pause");
    const network = new Discovery(
        "udp",
        await hash(remote),
        Number(remote.address.split(":").at(-1)),
        remote.directory,
        await mirror(remote)
    );
    let handle: number | undefined;
    try {
        await network.listen();
        handle = await start(engine, remote, network, "udp");
        await wait_data(engine, handle, remote, "peer.data_pending");
        await until(engine, handle, (snapshot) => snapshot.tracker.announces >= 2);
        unwrap(await engine.pause(handle));
        await tracker_stopped(() => network.sessions[0]?.events);
        const first = network.sessions[0]?.events;
        assert(first && first.length >= 3);
        assert.equal(first[0]?.event, 2);
        assert.equal(first[0]?.left, 1n);
        assert.equal(first.at(-1)?.event, 3);
        for (const entry of first.slice(1)) {
            assert(entry.event === 0 || entry.event === 3);
            assert.equal(entry.left, 72_770n);
            assert.equal(entry.downloaded, 0n);
        }
        unwrap(await engine.resume(handle));
        await wait_data(engine, handle, remote, "peer.data_resumed");
        await until(engine, handle, (snapshot) => snapshot.tracker.announces >= 2);
        remote.child.stdin?.write("data\n");
        await finish(engine, handle, remote);
        await tracker_cycle(network, {
            periodic: true,
            session_index: 1,
            started_left: 72_770n,
        });
        const ids: string[] = JSON.parse(
            await readFile(join(remote.directory, "peer.ids"), "utf8")
        );
        assert.equal(ids.length, 4);
        assert(
            ids
                .slice(0, 3)
                .every((value) => value === network.sessions[0]?.identity.toString("hex"))
        );
        assert.equal(ids[3], network.sessions[1]?.identity.toString("hex"));
        assert.notEqual(ids[3], ids[0]);
        assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "2");
        assert.equal(network.failure, null);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await network.close();
        await stop_hybrid(remote);
    }
}

async function private_dht(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("btih_private");
    const network = new Discovery(
        "dht",
        await hash(remote),
        Number(remote.address.split(":").at(-1)),
        remote.directory
    );
    let handle: number | undefined;
    try {
        await network.listen();
        handle = await start(engine, remote, network, "dht", true);
        const failed = await observe(engine, handle, true);
        assert.equal(failed.error?.code, "PrivateTorrentDhtForbidden");
        assert.equal(failed.received_bytes, 0n);
        assert.equal(failed.written_bytes, 0n);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        assert.equal(network.queries, 0);
        assert.equal(network.failure, null);
        assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "0");
        await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await network.close();
        await stop_hybrid(remote);
    }
}

export async function check_btih_discovery(engine: Engine): Promise<void> {
    for (const kind of ["udp", "http", "https", "dht"] as const) {
        await successful(engine, kind);
    }
    await fallback(engine);
    await pause_tracker(engine);
    await private_dht(engine);
}
