import assert from "node:assert/strict";
import { mkdir, mkdtemp, open, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { block_bytes, type Fixture, fill, fixture } from "./large_v2_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { observe } from "./v2_utp_fixture.ts";

async function materialize(directory: string, value: Fixture): Promise<void> {
    await mkdir(join(directory, "nested"), { recursive: true });
    for (const [index, name] of ["a", "nested/c"].entries()) {
        const tree = value.trees[index];
        assert(tree);
        const file = await open(join(directory, name), "w");
        const bytes = Buffer.alloc(block_bytes);
        try {
            for (let offset = 0; offset < tree.length; offset += block_bytes) {
                const block = bytes.subarray(0, Math.min(block_bytes, tree.length - offset));
                fill(block, tree.offset + offset);
                assert.equal(
                    (await file.write(block, 0, block.length, offset)).bytesWritten,
                    block.length
                );
            }
        } finally {
            await file.close();
        }
    }
    await writeFile(join(directory, "nested/empty"), new Uint8Array());
}

async function exact(directory: string, value: Fixture): Promise<void> {
    for (const [index, name] of ["a", "nested/c"].entries()) {
        const tree = value.trees[index];
        assert(tree);
        const file = await open(join(directory, name), "r");
        const actual = Buffer.alloc(block_bytes);
        const expected = Buffer.alloc(block_bytes);
        try {
            assert.equal((await file.stat()).size, tree.length);
            for (let offset = 0; offset < tree.length; offset += block_bytes) {
                const count = Math.min(block_bytes, tree.length - offset);
                fill(expected.subarray(0, count), tree.offset + offset);
                assert.equal((await file.read(actual, 0, count, offset)).bytesRead, count);
                assert.deepEqual(actual.subarray(0, count), expected.subarray(0, count));
            }
        } finally {
            await file.close();
        }
    }
}

async function read_first(engine: Engine, handle: number): Promise<void> {
    const bytes = unwrap(
        await engine.read(handle, {
            file_index: 0,
            length_bytes: block_bytes,
            offset_bytes: 0n,
        })
    );
    const expected = Buffer.alloc(block_bytes);
    fill(expected, 0);
    assert.deepEqual(bytes, new Uint8Array(expected));
}

async function prioritize_a(engine: Engine, handle: number, value: Fixture): Promise<void> {
    unwrap(
        await engine.prioritize(handle, {
            file_index: 0,
            length_bytes: BigInt(Math.min(16 * 1024 * 1024, value.trees[0].length)),
            offset_bytes: 0n,
        })
    );
}

async function report_failure(
    engine: Engine,
    handles: { source: number | undefined; receiver: number | undefined }
): Promise<void> {
    for (const role of ["source", "receiver"] as const) {
        const handle = handles[role];
        if (handle !== undefined) {
            const snapshot = await engine.snapshot(handle);
            process.stderr.write(
                `uTP staged failure ${role}: ${JSON.stringify(snapshot, (_key, value) =>
                    typeof value === "bigint" ? value.toString() : value
                )}\n`
            );
        }
    }
}

async function run(engine: Engine, size: number, hybrid: boolean): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-utp-stage-"));
    const value = fixture(size, hybrid);
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        await materialize(join(directory, "source"), value);
        source = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(directory, "source"),
                torrent: value.torrent,
                transport: "utp",
            })
        );
        const ready = await observe(engine, source, (state) => state.listening, 31_000);
        assert(ready.bound_address);
        receiver = unwrap(
            await engine.start_v2({
                output_path: join(directory, "output"),
                peer_address: ready.bound_address,
                torrent: value.torrent,
                transport: "utp",
            })
        );
        await prioritize_a(engine, receiver, value);
        const completed = await observe(
            engine,
            receiver,
            (state) => state.state === "complete",
            31_000
        );
        assert.equal(completed.verified_bytes, BigInt(value.total_bytes));
        await exact(join(directory, "output"), value);
        await read_first(engine, receiver);
        unwrap(await engine.remove(source));
        source = undefined;
        unwrap(await engine.remove(receiver));
        receiver = undefined;
        receiver = unwrap(
            await engine.start_v2({
                output_path: join(directory, "output"),
                peer_address: "127.0.0.1:1",
                resume_existing: true,
                torrent: value.torrent,
                transport: "utp",
            })
        );
        const resumed = await observe(
            engine,
            receiver,
            (state) => state.state === "complete",
            31_000
        );
        assert.equal(resumed.written_bytes, 0n);
        await exact(join(directory, "output"), value);
        process.stdout.write(`SDK uTP Stage ${size}MiB ${hybrid ? "hybrid" : "pure"}: passed\n`);
    } catch (cause) {
        await report_failure(engine, { receiver, source });
        throw cause;
    } finally {
        if (receiver !== undefined) {
            unwrap(await engine.remove(receiver));
        }
        if (source !== undefined) {
            unwrap(await engine.remove(source));
        }
        await rm(directory, { force: true, recursive: true });
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const size = process.argv.find((arg) => arg.startsWith("--size="))?.slice(7);
    assert(size === undefined || size === "4" || size === "64");
    const sizes = size ? [Number(size)] : [4, 64];
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const size of sizes) {
            for (const hybrid of [false, true]) {
                await run(engine, size, hybrid);
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
