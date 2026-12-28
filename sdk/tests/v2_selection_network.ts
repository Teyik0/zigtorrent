import assert from "node:assert/strict";
import { mkdir, readFile, stat, writeFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { stop } from "./v2_peer_fixture.ts";
import {
    catalogue,
    excluded,
    files,
    marker,
    type Options,
    observe,
    pieces,
    start,
    total,
} from "./v2_selection_checks.ts";
import { finish, peer, type Route, stats } from "./v2_selection_fixture.ts";
import { check_selection_trackers } from "./v2_selection_resume.ts";

async function run(engine: Engine, options: Options, gate = false): Promise<void> {
    const remote = await peer(
        gate ? "gate" : "serve",
        options.hybrid,
        options.selected,
        options.route
    );
    let handle: number | undefined;
    try {
        handle = await start(engine, remote, options);
        if (gate) {
            await marker(engine, handle, remote, "peer.pending");
            await excluded(engine, handle);
            remote.child.stdin?.write("data\n");
        }
        const value = await observe(engine, handle, (snapshot) => snapshot.state === "complete");
        assert.equal(value.total_bytes, total(options.selected));
        assert.equal(value.piece_count, pieces(options.selected));
        assert.equal(value.verified_bytes, total(options.selected));
        assert.equal(value.received_bytes, total(options.selected));
        assert.equal(value.written_bytes, total(options.selected));
        assert.equal(value.uploaded_bytes, 0n);
        await catalogue(engine, handle, remote);
        await files(remote, options.selected);
        await finish(remote, pieces(options.selected) === 0);
        const record = await stats(remote);
        if (gate) {
            assert.equal(record.upload_rejects, 1);
        }
        if (pieces(options.selected) === 0) {
            assert.equal(record.requests.length, 0);
            assert.equal(record.initial.length, 0);
            if (options.route === "direct") {
                assert.equal(record.connections, 0);
            }
        } else {
            assert(record.requests.length > 0);
            assert.deepEqual(record.initial, ["00"]);
            const wanted = [0, 1, 2, 3, 4].filter((index) =>
                options.selected.includes(index < 3 ? 0 : 1)
            );
            assert.deepEqual([...record.haves].sort(), wanted);
        }
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function invalid(engine: Engine, hybrid: boolean, route: Route): Promise<void> {
    const options: Options = { hybrid, route, selected: [3] };
    const remote = await peer("serve", hybrid, [3], route);
    let handle: number | undefined;
    try {
        if (route === "direct") {
            const request = {
                output_path: join(remote.directory, "download"),
                peer_address: remote.address,
                selected_files: [3],
                torrent: new Uint8Array(await readFile(join(remote.directory, "v2.torrent"))),
            };
            const result = await engine.start_v2(request);
            assert.equal(result.error?.code, "InvalidFileIndex");
        } else {
            handle = await start(engine, remote, options);
            const value = await observe(
                engine,
                handle,
                (snapshot) => snapshot.state === "failed",
                true
            );
            assert.equal(value.error?.code, "InvalidFileIndex");
        }
        await finish(remote, true);
        const record = await stats(remote);
        assert.equal(record.hash_queries, 0);
        assert.equal(record.requests.length, 0);
        assert.equal(record.connections, route === "direct" ? 0 : 1);
        await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function resume(engine: Engine, hybrid: boolean): Promise<void> {
    const remote = await peer("resume", hybrid, [1], "direct");
    const options: Options = { hybrid, resume: true, route: "direct", selected: [1] };
    let handle: number | undefined;
    try {
        await mkdir(join(remote.directory, "download", "nested"), { recursive: true });
        const bytes = Buffer.alloc(40_001);
        (await readFile(join(remote.directory, "expected", "nested", "c"))).copy(
            bytes,
            0,
            0,
            32_768
        );
        await writeFile(join(remote.directory, "download", "nested", "c"), bytes);
        handle = await start(engine, remote, options);
        await marker(engine, handle, remote, "peer.pending");
        await excluded(engine, handle);
        remote.child.stdin?.write("data\n");
        const value = await observe(engine, handle, (snapshot) => snapshot.state === "complete");
        assert.equal(value.received_bytes, 7233n);
        assert.equal(value.written_bytes, 7233n);
        assert.equal(value.verified_bytes, 40_001n);
        await finish(remote);
        assert.deepEqual((await stats(remote)).initial, ["10"]);
        assert.deepEqual((await stats(remote)).haves, [4]);
        await files(remote, [1]);
        const owned_metadata = unwrap(await engine.metadata(handle));
        unwrap(await engine.remove(handle));
        handle = undefined;
        handle = await start(engine, remote, { ...options, offline: true });
        const offline = await observe(engine, handle, (snapshot) => snapshot.state === "complete");
        assert.equal(offline.received_bytes, 0n);
        assert.equal(offline.written_bytes, 0n);
        assert.equal(offline.verified_bytes, 40_001n);
        assert.deepEqual(unwrap(await engine.metadata(handle)), owned_metadata);
        await catalogue(engine, handle, remote);
        await files(remote, [1]);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    unwrap(await engine.apply_settings({ min_announce_interval: 0 }));
    try {
        for (const hybrid of [false, true]) {
            await run(engine, { hybrid, route: "direct", selected: [1] }, true);
            await run(engine, { hybrid, route: "direct", selected: [0, 2] });
            await run(engine, { hybrid, route: "direct", selected: [] });
            await run(engine, { hybrid, route: "direct", selected: [2] });
            await invalid(engine, hybrid, "direct");
            await resume(engine, hybrid);
        }
        for (const [hybrid, route] of [
            [false, "btmh"],
            [true, "btmh"],
            [true, "dual"],
            [true, "btih"],
        ] as const) {
            await run(engine, { hybrid, route, selected: [1] }, true);
            await run(engine, { hybrid, route, selected: [2] });
            await invalid(engine, hybrid, route);
        }
        await run(engine, { hybrid: true, route: "btih", selected: [], uri_indices: [1] });
        await check_selection_trackers(engine);
        process.stdout.write(`SDK selection ${runtime}: files, namespaces, empty, resume passed\n`);
    } finally {
        unwrap(await engine.close());
    }
}

await main();
