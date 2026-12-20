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
import { unwrap } from "./unwrap.ts";

async function refresh_and_resume(api: Engine, handle: number, silent: SilentPeer, dht: Dht) {
    await until(
        () => silent.received,
        (count) => count !== 0
    );
    unwrap(await api.reannounce(handle));
    await until(
        async () => unwrap(await api.snapshot(handle)),
        (s) => s.dht.lookups === 1 && s.dht.failures === 1
    );
    assert.equal(dht.failure, null);
    assert.equal(dht.lookups, 1);
    assert.equal(unwrap(await api.pause(handle)).state, "paused");
    assert.equal((await api.reannounce(handle)).error?.code, "TransferNotRunning");
    await until(
        () => silent.sockets.size,
        (count) => count === 0
    );
    const { received } = silent;
    unwrap(await api.resume(handle));
    await until(
        () => silent.received,
        (count) => count > received
    );
    dht.released = true;
    unwrap(await api.reannounce(handle));
}

async function checked_completion(api: Engine, handle: number, dht: Dht) {
    try {
        return await completed(api, handle);
    } catch (error) {
        console.error({
            dht_failure: dht.failure,
            lookups: dht.lookups,
            snapshot: unwrap(await api.snapshot(handle)),
        });
        throw error;
    }
}

async function scenario(api: Engine, base: string, format: Format, transport: "tcp" | "utp") {
    const label = `${transport}-${format}`;
    const directory = join(base, label);
    await mkdir(directory);
    const value = await payload(directory, format);
    const silent = new SilentPeer(transport);
    let node: Dht | undefined;
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        await silent.listen();
        const source_handle = unwrap(
            await api.start_seed({
                announce_trackers: false,
                source_path: value.source_path,
                torrent: value.torrent,
                transport,
            })
        );
        source = source_handle;
        const ready = await until(
            async () => unwrap(await api.snapshot(source_handle)),
            (s) => s.listening
        );
        assert(ready.bound_address);
        const dht = new Dht(ready.bound_address, true);
        node = dht;
        await dht.listen();
        const output_path = join(directory, "output");
        const handle = unwrap(
            await api.start({
                dht_bootstrap: dht.address,
                magnet: `magnet:?${value.topic}&x.pe=${silent.address}`,
                output_path,
                peer_timeout_ms: 1500,
                source_timeout_ms: 1500,
                timeout_ms: 15_000,
                torrent: value.torrent,
                transport,
            })
        );
        receiver = handle;
        await refresh_and_resume(api, handle, silent, dht);
        const done = await checked_completion(api, handle, dht);
        assert.equal(done.dht.announces, 0);
        assert.equal(dht.announces, 0);
        assert.equal(dht.lookups, 2);
        assert.equal(dht.failure, null);
        for (const [index, path] of value.paths.entries()) {
            assert.deepEqual(
                await readFile(path ? join(output_path, path) : output_path),
                value.data[index]
            );
        }
        console.log(`SDK readonly DHT reannounce ${label}: passed`);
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
const directory = await mkdtemp(join(tmpdir(), "zt-readonly-dht-"));
try {
    for (const transport of ["tcp", "utp"] as const) {
        for (const format of ["v1", "v2", "hybrid"] as const) {
            const selected = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7);
            if (selected && selected !== `${transport}-${format}`) {
                continue;
            }
            await scenario(api, directory, format, transport);
        }
    }
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
