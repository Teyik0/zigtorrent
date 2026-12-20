import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { cleanup_clients, until } from "./auto_seed_fixture.ts";
import { PublicationNode } from "./dynamic_seed_dht_fixture.ts";
import { private_case } from "./dynamic_seed_dht_private.ts";
import {
    DynamicSource,
    type Factory,
    type Format,
    observe,
    policy,
    rebind,
    type Transport,
} from "./dynamic_seed_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { dispose } from "./v2_selection_announce_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const cli = resolve(
    process.argv.find((arg) => arg.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);
const chosen = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7) ?? "all";

async function start(api: Engine, source: DynamicSource, node: PublicationNode): Promise<number> {
    const options = {
        dht_bootstrap: node.address,
        dynamic_selection: true,
        output_path: join(source.directory, "download"),
        seed_after_download: { listen_address: "127.0.0.1:0", peer_timeout_ms: 3000 },
        timeout_ms: 8000,
        transport: source.transport,
    };
    if (source.format.endsWith("-direct")) {
        assert(source.source);
        return unwrap(
            await api.start_v2({
                ...options,
                peer_address: source.source.address,
                selected_files: [0],
                torrent: source.torrent(),
            })
        );
    }
    return unwrap(await api.start({ ...options, magnet: source.uri() }));
}

async function published(api: Engine, handle: number, node: PublicationNode, count: number) {
    const value = await observe(api, handle, (snapshot) => {
        node.healthy();
        assert(node.publications.length <= count, "DuplicateDhtPublication");
        return (
            snapshot.listening &&
            snapshot.dht.phase === "waiting" &&
            node.publications.length === count
        );
    });
    assert(value.bound_address);
    assert(value.dht.enabled);
    assert.equal(value.dht.error, null);
    assert.equal(value.dht.failures, 0);
    for (const publication of node.publications) {
        assert.equal(publication.port, Number(value.bound_address.split(":").at(-1)));
        assert.deepEqual(publication.identity, node.publications[0]?.identity);
    }
    return value.bound_address;
}

async function epochs(api: Engine, handle: number, source: DynamicSource, node: PublicationNode) {
    await until(
        () => source.requests(),
        (requests) => {
            source.healthy();
            node.healthy();
            return requests.some((request) => request.piece === 0);
        }
    );
    source.allow([0]);
    await observe(api, handle, (snapshot) => snapshot.verified_bytes >= 131071n);
    await policy(api, handle, source.priorities(false));
    await observe(api, handle, (snapshot) => snapshot.state === "complete");
    const idle = unwrap(await api.snapshot(handle));
    assert.equal(idle.dht.enabled, true);
    assert.equal(idle.dht.phase, "waiting", "ActivePublisherStoppedByDiscovery");
    const owner = unwrap(
        await api.reserve_range(handle, {
            file_index: 0,
            length_bytes: 257n,
            lookahead_bytes: 0,
            offset_bytes: 0n,
            ttl_ms: 30_000,
        })
    );
    const fence = unwrap(await api.request_read_fence(handle, owner.token));
    await until(
        async () => unwrap(await api.read_fence(handle, fence.ticket)),
        (value) => {
            assert.notEqual(value.status, "failed", value.error?.message ?? "FenceFailed");
            return value.status === "ready";
        }
    );
    assert(unwrap(await api.release_range(handle, owner.token)));
    await node.quiet();
    assert.equal(node.publications.length, 1, "EpochRepublishedDht");
}

async function restart(api: Engine, handle: number, source: DynamicSource, node: PublicationNode) {
    const before = unwrap(await api.snapshot(handle));
    await source.offline();
    const paused = unwrap(await api.pause(handle));
    assert.equal(paused.active_connections, 0);
    assert.equal(paused.listening, false);
    assert.equal(paused.dht.phase, "stopped");
    await node.quiet();
    unwrap(await api.resume(handle));
    const address = await published(api, handle, node, 2);
    assert.equal(address, before.bound_address);
    await observe(api, handle, (snapshot) => snapshot.state === "complete");
    await node.quiet();
    assert.equal(node.publications.length, 2);
}

async function scenario(factory: Factory, directory: string, format: Format, transport: Transport) {
    const api = await factory();
    const source = new DynamicSource(format, transport, directory);
    const node = new PublicationNode(source.hash());
    let handle: number | undefined;
    try {
        await source.listen(api, cli);
        await node.listen();
        handle = await start(api, source, node);
        const address = await published(api, handle, node, 1);
        await epochs(api, handle, source, node);
        await restart(api, handle, source, node);
        if (format.endsWith("-direct")) {
            unwrap(await api.close());
        } else {
            unwrap(await api.remove(handle));
        }
        handle = undefined;
        await node.quiet();
        await rebind(address, transport);
    } finally {
        await dispose([
            async () => {
                if (handle !== undefined) {
                    unwrap(await api.remove(handle));
                }
            },
            () => source.close(),
            async () => {
                unwrap(await api.close());
            },
            () => node.close(),
        ]);
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const factory: Factory = async () =>
        await plaintext(
            unwrap(
                await (runtime === "bun"
                    ? binding.create_bun_engine(addon, { network_autostart: false })
                    : binding.create_native_engine(addon, { network_autostart: false }))
            )
        );
    const directory = await mkdtemp(join(tmpdir(), "zt-dynamic-dht-"));
    let count = 0;
    try {
        for (const transport of ["tcp", "utp"] as const) {
            for (const format of ["v1", "v2", "hybrid", "v2-direct", "hybrid-direct"] as const) {
                const name = `${transport}/${format}`;
                if (chosen !== "all" && chosen !== name) {
                    continue;
                }
                await scenario(factory, join(directory, String(count++)), format, transport);
                process.stdout.write(`${name} dynamic DHT publication passed\n`);
            }
        }
        for (const format of ["v1", "v2", "hybrid"]) {
            const name = `private/${format}`;
            if (chosen !== "all" && chosen !== name) {
                continue;
            }
            await private_case(factory, join(directory, String(count++)), format);
            process.stdout.write(`${name} dynamic DHT exclusion passed\n`);
        }
        assert(count > 0, `UnknownCase:${chosen}`);
        process.stdout.write(`SDK dynamic DHT ${runtime}: ${count} cases passed\n`);
    } finally {
        cleanup_clients();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
