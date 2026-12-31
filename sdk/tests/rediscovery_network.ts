import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { type Format, payload, SilentPeer } from "./live_peer_fixture.ts";
import { completed, engine } from "./metadata_persistence_fixture.ts";
import { Dht } from "./rediscovery_dht.ts";
import { Tracker } from "./rediscovery_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";

type Options = {
    format: Format;
    transport: "tcp" | "utp";
    cached: boolean;
    protocol: "udp" | "http";
};

type Payload = Awaited<ReturnType<typeof payload>>;

async function verify_files(api: Engine, handle: number, value: Payload, output_path: string) {
    const done = await completed(api, handle);
    const expected_bytes = value.data.reduce((sum, bytes) => sum + bytes.length, 0);
    assert.equal(done.written_bytes, BigInt(expected_bytes));
    assert.equal(done.verified_bytes, BigInt(expected_bytes));
    for (const [index, path] of value.paths.entries()) {
        assert.deepEqual(
            await readFile(path ? join(output_path, path) : output_path),
            value.data[index]
        );
    }
    return done;
}

async function scenario(api: Engine, base: string, options: Options): Promise<void> {
    const label = `${options.protocol}-${options.transport}-${options.format}-${options.cached}`;
    const directory = join(base, label);
    await mkdir(directory);
    const value = await payload(directory, options.format);
    const silent = new SilentPeer(options.transport);
    let tracker: Tracker | undefined;
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        await silent.listen();
        source = unwrap(
            await api.start_seed({
                announce_trackers: false,
                source_path: value.source_path,
                torrent: value.torrent,
                transport: options.transport,
            })
        );
        const source_handle = source;
        const ready = await until(
            async () => unwrap(await api.snapshot(source_handle)),
            (s) => s.listening
        );
        assert(ready.bound_address);
        tracker = new Tracker(options.protocol, silent.address, ready.bound_address);
        await tracker.listen();
        const output_path = join(directory, "output");
        const handle = unwrap(
            await api.start({
                magnet: `magnet:?${value.topic}&tr=${encodeURIComponent(tracker.url)}`,
                output_path,
                peer_timeout_ms: 3000,
                source_timeout_ms: 1500,
                timeout_ms: 10_000,
                transport: options.transport,
                ...(options.cached ? { torrent: value.torrent } : {}),
            })
        );
        receiver = handle;
        await until(
            () => silent.received,
            (count) => count !== 0
        );
        for (const result of await Promise.all([api.reannounce(handle), api.reannounce(handle)])) {
            unwrap(result);
        }
        const done = await verify_files(api, handle, value, output_path);
        const announced = tracker;
        await tracker_stopped(
            () => announced.events,
            () => announced.mirrored()[0] ?? announced.events
        );
        assert.equal(tracker.failure, null);
        assert.deepEqual(tracker.events, [2, 0, 1, 3]);
        for (const events of tracker.mirrored()) {
            assert.deepEqual(
                events.filter((event) => event !== 0),
                [2, 1, 3]
            );
        }
        assert.equal(tracker.mirrored().length, options.format === "hybrid" ? 1 : 0);
        assert.equal(done.tracker.announces, 2);
        console.log(`SDK tracker rediscovery ${label}: passed`);
    } finally {
        if (receiver !== undefined) {
            unwrap(await api.remove(receiver));
        }
        if (source !== undefined) {
            unwrap(await api.remove(source));
        }
        await tracker?.close();
        await silent.close();
    }
}

async function wait_for_publisher(api: Engine, handle: number, silent: SilentPeer) {
    await until(
        async () => unwrap(await api.snapshot(handle)),
        (s) => s.dht.phase === "waiting" && s.dht.announces === 1 && silent.received > 0
    );
}

async function dht_scenario(api: Engine, base: string, format: Format, transport: "tcp" | "utp") {
    const label = `dht-${transport}-${format}`;
    const directory = join(base, label);
    await mkdir(directory);
    const value = await payload(directory, format);
    const silent = new SilentPeer(transport);
    let node: Dht | undefined;
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        await silent.listen();
        source = unwrap(
            await api.start_seed({
                announce_trackers: false,
                source_path: value.source_path,
                torrent: value.torrent,
                transport,
            })
        );
        const source_handle = source;
        const ready = await until(
            async () => unwrap(await api.snapshot(source_handle)),
            (s) => s.listening
        );
        assert(ready.bound_address);
        node = new Dht(ready.bound_address);
        await node.listen();
        const output_path = join(directory, "output");
        const handle = unwrap(
            await api.start({
                dht_bootstrap: node.address,
                dynamic_selection: true,
                magnet: `magnet:?${value.topic}&x.pe=${silent.address}`,
                output_path,
                peer_timeout_ms: 3000,
                seed_after_download: { listen_address: "127.0.0.1:0" },
                source_timeout_ms: 3000,
                timeout_ms: 10_000,
                torrent: value.torrent,
                transport,
            })
        );
        receiver = handle;
        await wait_for_publisher(api, handle, silent);
        assert.equal(node.failure, null);
        node.released = true;
        unwrap(await api.reannounce(handle));
        await verify_files(api, handle, value, output_path);
        const final = await until(
            async () => unwrap(await api.snapshot(handle)),
            (s) =>
                node?.announces === 2 && s.dht.announces === node.announces + node.handoff_announces
        );
        assert.equal(final.listening, true);
        assert.equal(final.dht.failures, 0);
        assert.equal(node.failure, null);
        assert(node.handoff_announces <= 1);
        assert(final.bound_address);
        assert.deepEqual(
            [...node.announced_ports],
            [Number(final.bound_address.split(":").at(-1))]
        );
        console.log(`SDK DHT rediscovery ${label}: passed`);
    } finally {
        if (receiver !== undefined) {
            unwrap(await api.remove(receiver));
        }
        if (source !== undefined) {
            unwrap(await api.remove(source));
        }
        await node?.close();
        await silent.close();
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const api = await engine(runtime, addon);
const directory = await mkdtemp(join(tmpdir(), "zt-rediscovery-"));
try {
    for (const protocol of ["udp", "http"] as const) {
        for (const transport of ["tcp", "utp"] as const) {
            for (const format of ["v1", "v2", "hybrid"] as const) {
                for (const cached of [false, true]) {
                    await scenario(api, directory, { cached, format, protocol, transport });
                }
            }
        }
    }
    for (const transport of ["tcp", "utp"] as const) {
        for (const format of ["v1", "v2", "hybrid"] as const) {
            await dht_scenario(api, directory, format, transport);
        }
    }
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
