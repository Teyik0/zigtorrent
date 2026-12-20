import assert from "node:assert/strict";
import { readFile, rm } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import {
    exact,
    type Fixture,
    fixture,
    observe,
    type Route,
    seed,
    start,
} from "./v2_utp_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
async function transfer(
    engine: Engine,
    value: Fixture,
    address: string,
    route: Route
): Promise<void> {
    const output = join(value.directory, `download-${route}`);
    let handle: number | undefined = await start(engine, value, address, route, output);
    try {
        const completed = await observe(engine, handle, (state) => state.state === "complete");
        assert.equal(completed.verified_bytes, 72_770n);
        assert.equal(completed.written_bytes, 72_770n);
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.meta_version, 2);
        assert.equal(metadata.info_hash, value.hash);
        if (value.hash_v1) {
            assert("info_hash_v1" in metadata);
            assert.equal(metadata.info_hash_v1, value.hash_v1);
        }
        await exact(value, output);
        assert.deepEqual(
            unwrap(
                await engine.read(handle, { file_index: 0, length_bytes: 100, offset_bytes: 0n })
            ),
            new Uint8Array((await readFile(join(output, "a"))).subarray(0, 100))
        );
        unwrap(await engine.remove(handle));
        handle = undefined;
        handle = unwrap(
            await engine.start_v2({
                output_path: output,
                peer_address: "127.0.0.1:1",
                resume_existing: true,
                torrent: value.torrent,
                transport: "utp",
            })
        );
        const resumed = await observe(engine, handle, (state) => state.state === "complete");
        assert.equal(resumed.written_bytes, 0n);
        await exact(value, output);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
    }
}

async function selection(engine: Engine, value: Fixture, address: string): Promise<void> {
    for (const selected_files of [[], [1]]) {
        const output_path = join(value.directory, `selected-${selected_files.length}`);
        const handle = unwrap(
            await engine.start_v2({
                output_path,
                peer_address: address,
                selected_files,
                torrent: value.torrent,
                transport: "utp",
            })
        );
        try {
            const completed = await observe(engine, handle, (state) => state.state === "complete");
            assert.equal(completed.total_bytes, selected_files.length ? 40_001n : 0n);
            await assert.rejects(readFile(join(output_path, "a")), { code: "ENOENT" });
            if (selected_files.length) {
                assert.deepEqual(
                    await readFile(join(output_path, "nested/c")),
                    await readFile(join(value.directory, "expected/nested/c"))
                );
            }
        } finally {
            unwrap(await engine.remove(handle));
        }
    }
}

async function automatic(engine: Engine, value: Fixture, source: number): Promise<void> {
    let owned_source: number | undefined = source;
    let handle: number | undefined;
    let receiver: number | undefined;
    try {
        const source_state = await observe(engine, source, (state) => state.listening);
        assert(source_state.bound_address);
        const output = join(value.directory, "automatic");
        handle = await start(engine, value, source_state.bound_address, "btmh", output, true);
        await observe(engine, handle, (state) => state.phase === "seeding" && state.listening);
        await exact(value, output);
        unwrap(await engine.remove(source));
        owned_source = undefined;
        for (const iteration of [0, 1]) {
            if (iteration) {
                unwrap(await engine.pause(handle));
                unwrap(await engine.resume(handle));
            }
            const ready = await observe(engine, handle, (state) => state.listening);
            assert(ready.bound_address);
            const destination = join(value.directory, `from-auto-${iteration}`);
            receiver = await start(engine, value, ready.bound_address, "btmh", destination);
            await observe(engine, receiver, (state) => state.state === "complete");
            await exact(value, destination);
            unwrap(await engine.remove(receiver));
            receiver = undefined;
        }
    } finally {
        if (receiver !== undefined) {
            unwrap(await engine.remove(receiver));
        }
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (owned_source !== undefined) {
            unwrap(await engine.remove(owned_source));
        }
    }
}

async function run(engine: Engine, value: Fixture): Promise<void> {
    let source: number | undefined = await seed(engine, value);
    try {
        const ready = await observe(engine, source, (state) => state.listening);
        assert(ready.bound_address);
        const routes: Route[] = value.hash_v1
            ? ["direct", "btmh", "dual", "btih"]
            : ["direct", "btmh"];
        for (const route of routes) {
            await transfer(engine, value, ready.bound_address, route);
            process.stdout.write(`route ${value.name} ${route}: passed\n`);
        }
        const source_state = unwrap(await engine.snapshot(source));
        assert.equal(source_state.peer_errors, 0);
        assert.equal(source_state.connections_accepted, 1 + (routes.length - 1) * 3);
        await selection(engine, value, ready.bound_address);
        const stopped = source;
        source = undefined;
        await automatic(engine, value, stopped);
    } catch (error) {
        if (source !== undefined) {
            process.stderr.write(
                `${JSON.stringify(unwrap(await engine.snapshot(source)), (_key, value: unknown) =>
                    typeof value === "bigint" ? value.toString() : value
                )}\n`
            );
        }
        throw error;
    } finally {
        if (source !== undefined) {
            unwrap(await engine.remove(source));
        }
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const hybrid of [false, true]) {
            const value = await fixture(hybrid);
            try {
                await run(engine, value);
                process.stdout.write(
                    `SDK v2 uTP ${runtime} ${hybrid ? "hybrid" : "pure"}: passed\n`
                );
            } finally {
                await rm(value.directory, { force: true, recursive: true });
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}

await main();
