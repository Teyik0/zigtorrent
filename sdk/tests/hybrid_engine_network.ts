import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { check_btih_hybrid } from "./hybrid_btih.ts";
import { check_btih_discovery } from "./hybrid_btih_discovery.ts";
import { catalogue, exact_files, observe, seed_observe } from "./hybrid_checks.ts";
import {
    finish_held_hybrid,
    type HeldHybridClient,
    held_hybrid_client,
    hybrid_padding_client,
    hybrid_peer,
    hybrid_seed_client,
    hybrid_v1_bad_request,
    hybrid_v1_client,
    stop_held_hybrid,
    stop_hybrid,
} from "./hybrid_process.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, type Peer } from "./v2_peer_fixture.ts";

async function start(engine: Engine, remote: Peer, resume = false): Promise<number> {
    return unwrap(
        await engine.start_v2({
            output_path: join(remote.directory, "download"),
            peer_address: resume ? "127.0.0.1:1" : remote.address,
            resume_existing: resume,
            timeout_ms: 5000,
            torrent: new Uint8Array(await readFile(join(remote.directory, "hybrid.torrent"))),
        })
    );
}

async function download(engine: Engine, mode = "valid"): Promise<void> {
    const remote = await hybrid_peer(mode);
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        const result = await observe(engine, handle);
        assert.equal(result.written_bytes, 72_770n);
        assert.equal(result.received_bytes, 72_770n);
        assert.equal(result.verified_bytes, 72_770n);
        await exact_files(remote);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        const metadata = await catalogue(engine, handle, remote);
        if (mode === "v1_only") {
            assert.equal(await readFile(join(remote.directory, "peer.connections"), "utf8"), "2");
            const identities: string[] = JSON.parse(
                await readFile(join(remote.directory, "peer.ids"), "utf8")
            );
            assert.equal(identities.length, 2);
            assert.equal(identities[0], identities[1]);
        }
        unwrap(await engine.remove(handle));
        handle = undefined;
        handle = await start(engine, remote, true);
        const resumed = await observe(engine, handle);
        assert.equal(resumed.received_bytes, 0n);
        assert.equal(resumed.written_bytes, 0n);
        assert.equal(resumed.verified_bytes, 72_770n);
        assert.deepEqual(await catalogue(engine, handle, remote), metadata);
        await exact_files(remote);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function magnet(engine: Engine, wrong_btih: boolean): Promise<void> {
    const remote = await hybrid_peer(wrong_btih ? "magnet_wrong_btih" : "magnet_valid");
    let handle: number | undefined;
    try {
        const v2 = await readFile(join(remote.directory, "v2.hash"), "utf8");
        const v1 = Buffer.from(await readFile(join(remote.directory, "v1.hash"), "utf8"), "hex");
        if (wrong_btih) {
            v1[19] = (v1.readUInt8(19) + 1) % 256;
        }
        handle = unwrap(
            await engine.start({
                magnet:
                    `magnet:?xt=urn:btih:${v1.toString("hex")}&xt=urn:btmh:1220${v2}` +
                    `&x.pe=${remote.address}`,
                output_path: join(remote.directory, "download"),
                peer_timeout_ms: 4000,
                source_timeout_ms: 4000,
                timeout_ms: 5000,
            })
        );
        const result = await observe(engine, handle, wrong_btih);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        if (wrong_btih) {
            assert.equal(result.error?.code, "HashMismatch");
            assert.equal(result.written_bytes, 0n);
            assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "0");
            assert.equal(await readFile(join(remote.directory, "peer.requests"), "utf8"), "0");
            await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
        } else {
            assert.equal(result.received_bytes, 72_770n);
            await catalogue(engine, handle, remote);
            await exact_files(remote);
            assert.equal(await readFile(join(remote.directory, "peer.connections"), "utf8"), "3");
            assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "2");
        }
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function invalid_layout(engine: Engine, mode: string): Promise<void> {
    const remote = await hybrid_peer(mode);
    try {
        const result = await engine.start_v2({
            output_path: join(remote.directory, "download"),
            peer_address: "127.0.0.1:1",
            torrent: new Uint8Array(await readFile(join(remote.directory, "hybrid.torrent"))),
        });
        assert.equal(result.error?.code, "HybridMismatch");
        await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    } finally {
        await stop_hybrid(remote);
    }
}

async function wrong_sha1(engine: Engine, mode = "wrong_sha1"): Promise<void> {
    const remote = await hybrid_peer(mode);
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        const failed = await observe(engine, handle, true);
        assert.equal(failed.error?.code, "HybridInconsistent");
        assert.equal(failed.written_bytes, failed.verified_bytes);
        assert(failed.verified_bytes <= failed.total_bytes - 32_768n);
        const output = await readFile(join(remote.directory, "download", "a"));
        const expected = await readFile(join(remote.directory, "expected", "a"));
        assert(output.subarray(0, 32_768).every((byte) => byte === 0));
        assert(
            output.subarray(32_768).every((byte, at) => !byte || byte === expected[32_768 + at])
        );
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        unwrap(await engine.remove(handle));
        handle = undefined;
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(remote.directory, "expected"),
                torrent: new Uint8Array(await readFile(join(remote.directory, "hybrid.torrent"))),
            })
        );
        const invalid_source = await observe(engine, handle, true);
        assert.equal(invalid_source.error?.code, "HashMismatch");
        assert.equal(invalid_source.listening, false);
        assert.equal(invalid_source.connections_accepted, 0);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function seed(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("fixture");
    let handle: number | undefined;
    try {
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(remote.directory, "expected"),
                torrent: new Uint8Array(await readFile(join(remote.directory, "hybrid.torrent"))),
            })
        );
        let address: string | null = null;
        for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
            const value = unwrap(await engine.snapshot(handle));
            assert.notEqual(value.state, "failed", value.error?.message ?? "");
            if (value.listening) {
                address = value.bound_address;
                break;
            }
            await delay(5);
        }
        assert(address);
        await catalogue(engine, handle, remote);
        await hybrid_seed_client(address, remote.directory);
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.equal(snapshot.uploaded_bytes, 72_770n);
        assert.equal(snapshot.written_bytes, 0n);
        await hybrid_padding_client(address, remote.directory);
        const padded = unwrap(await engine.snapshot(handle));
        assert.equal(padded.uploaded_bytes, 105_538n);
        assert.equal(padded.peer_errors, 0);
        assert.equal(padded.written_bytes, 0n);
        await assert.rejects(stat(join(remote.directory, "expected", ".pad")), { code: "ENOENT" });
        unwrap(await engine.pause(handle));
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function mixed_seed(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("fixture");
    const clients: HeldHybridClient[] = [];
    let handle: number | undefined;
    try {
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(remote.directory, "expected"),
                torrent: new Uint8Array(await readFile(join(remote.directory, "hybrid.torrent"))),
            })
        );
        const ready = await seed_observe(engine, handle, (value) => value.listening);
        assert(ready.bound_address);
        const address = ready.bound_address;
        clients.push(await held_hybrid_client(address, remote.directory, "hold"));
        clients.push(await held_hybrid_client(address, remote.directory, "v2_hold"));
        const overlap = await seed_observe(
            engine,
            handle,
            (value) => value.active_connections === 2
        );
        assert.equal(overlap.uploaded_bytes, 0n);
        for (const client of clients) {
            client.child.stdin?.write("release\n");
        }
        await Promise.all(clients.map(finish_held_hybrid));
        const sent = await seed_observe(
            engine,
            handle,
            (value) => value.uploaded_bytes === 178_307n && value.active_connections === 0
        );
        assert.equal(sent.connections_accepted, 2);
        assert.equal(sent.peer_errors, 0);
        await hybrid_v1_client(address, remote.directory);
        await hybrid_v1_bad_request(address, remote.directory);
        const isolated = await seed_observe(
            engine,
            handle,
            (value) => value.peer_errors === 1 && value.active_connections === 0
        );
        assert.equal(isolated.uploaded_bytes, 283_844n);
        assert.equal(isolated.listening, true);
        await catalogue(engine, handle, remote);
        unwrap(await engine.pause(handle));
    } finally {
        for (const client of clients) {
            await stop_held_hybrid(client);
        }
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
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
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        unwrap(await engine.apply_settings({ min_announce_interval: 0 }));
        await download(engine);
        await download(engine, "v1_only");
        await magnet(engine, false);
        await magnet(engine, true);
        await invalid_layout(engine, "bad_pad");
        await invalid_layout(engine, "bad_length");
        await wrong_sha1(engine);
        await wrong_sha1(engine, "wrong_sha1_v1");
        await seed(engine);
        await mixed_seed(engine);
        await check_btih_hybrid(engine);
        await check_btih_discovery(engine);
        process.stdout.write(
            `SDK hybrid ${runtime}: download, dual/BTIH magnets, resume, v1/v2 seed passed\n`
        );
    } finally {
        unwrap(await engine.close());
    }
}

await main();
