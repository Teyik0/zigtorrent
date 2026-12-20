import assert from "node:assert/strict";
import { cp, mkdir, readFile, rm } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import {
    exact,
    type Fixture,
    fixture,
    observe,
    Process,
    type Route,
    seed,
    start,
} from "./v2_utp_fixture.ts";

const bytes_real = 72_770;
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

function record(text: string): Record<string, unknown> {
    const line = text
        .trim()
        .split("\n")
        .filter((value) => value.startsWith("{"))
        .at(-1);
    assert(line, `MissingReferenceStats:${text}`);
    const value: unknown = JSON.parse(line);
    assert(typeof value === "object" && value !== null && !Array.isArray(value));
    return value as Record<string, unknown>;
}

function watchdog(child: Process): ReturnType<typeof setTimeout> {
    child.child.stdin?.on("error", () => undefined);
    return setTimeout(() => child.child.kill("SIGKILL"), 5000);
}

async function download(
    engine: Engine,
    value: Fixture,
    address: string,
    route: Route
): Promise<void> {
    const output = join(value.directory, `reference-sdk-${route}`);
    const handle = await start(engine, value, address, route, output);
    try {
        const completed = await observe(engine, handle, (state) => state.state === "complete");
        assert.equal(completed.total_bytes, BigInt(bytes_real));
        assert.equal(completed.verified_bytes, BigInt(bytes_real));
        assert.equal(completed.written_bytes, BigInt(bytes_real));
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.meta_version, 2);
        assert.equal(metadata.info_hash, value.hash);
        if (value.hash_v1) {
            assert("info_hash_v1" in metadata);
            assert.equal(metadata.info_hash_v1, value.hash_v1);
        }
        await exact(value, output);
        const read = unwrap(
            await engine.read(handle, { file_index: 0, length_bytes: 100, offset_bytes: 0n })
        );
        const expected = await readFile(join(output, "a"));
        assert.deepEqual(read, new Uint8Array(expected.subarray(0, 100)));
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function reference_seed(engine: Engine, value: Fixture, binary: string): Promise<void> {
    const parent = join(value.directory, "reference-source");
    await mkdir(parent);
    await cp(join(value.directory, "expected"), join(parent, value.name), { recursive: true });
    const child = new Process(binary, ["seed", join(value.directory, "v2.torrent"), parent]);
    const timer = watchdog(child);
    try {
        const address = await child.address();
        const routes: Route[] = value.hash_v1 ? ["btmh", "dual", "btih"] : ["btmh"];
        for (const route of routes) {
            await download(engine, value, address, route);
        }
        assert.equal(child.child.exitCode, null, child.errors);
        assert.equal(child.child.signalCode, null, child.errors);
        assert(child.child.stdin);
        child.child.stdin.end("stop\n");
        assert.equal(await bounded(child.closed, 3000), 0, child.errors);
        const stats = record(child.errors);
        assert.equal(stats.version, "2.1.2.0");
        assert.equal(stats.utp_only, true);
        assert.equal(stats.incoming_utp, true);
        assert(typeof stats.uploaded_bytes === "number");
        assert(Number.isSafeInteger(stats.uploaded_bytes));
        assert(stats.uploaded_bytes >= bytes_real * routes.length);
        process.stdout.write(`Reference seed ${JSON.stringify(stats)}\n`);
    } finally {
        clearTimeout(timer);
        await child.stop();
    }
}

async function reference_download(
    value: Fixture,
    binary: string,
    address: string,
    bytes_wire_max: bigint
): Promise<number> {
    const output = join(value.directory, "reference-download");
    await mkdir(output);
    const child = new Process(binary, [
        "download",
        join(value.directory, "v2.torrent"),
        output,
        address,
    ]);
    const timer = watchdog(child);
    try {
        assert.equal(await bounded(child.closed, 6000), 0, child.errors);
        const stats = record(child.output);
        assert.equal(stats.utp_only, true);
        assert.equal(stats.utp_drained, true);
        assert(typeof stats.downloaded_bytes === "number");
        assert(Number.isSafeInteger(stats.downloaded_bytes));
        assert(stats.downloaded_bytes >= bytes_real);
        assert(BigInt(stats.downloaded_bytes) <= bytes_wire_max);
        await exact(value, join(output, value.name));
        process.stdout.write(`Reference download ${JSON.stringify(stats)}\n`);
        return stats.downloaded_bytes;
    } finally {
        clearTimeout(timer);
        await child.stop();
    }
}

async function sdk_seed(engine: Engine, value: Fixture, binary: string): Promise<void> {
    const handle = await seed(engine, value);
    try {
        const ready = await observe(engine, handle, (state) => state.listening);
        assert(ready.bound_address);
        const metadata = unwrap(await engine.metadata(handle));
        const bytes_wire_max =
            "v1_length_bytes" in metadata ? metadata.v1_length_bytes : BigInt(bytes_real);
        assert(typeof bytes_wire_max === "bigint");
        const downloaded = await reference_download(
            value,
            binary,
            ready.bound_address,
            bytes_wire_max
        );
        const sent = await observe(engine, handle, (state) => state.active_connections === 0);
        assert.equal(sent.state, "running");
        assert.equal(sent.connections_accepted, 1);
        assert.equal(sent.peer_errors, 0);
        assert(sent.uploaded_bytes >= BigInt(downloaded));
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
    assert(reference, "--reference=<uTP-only libtorrent driver> is required");
    const binary = resolve(reference);
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const hybrid of [false, true]) {
            const value = await fixture(hybrid);
            try {
                await reference_seed(engine, value, binary);
                await sdk_seed(engine, value, binary);
                process.stdout.write(
                    `SDK v2 uTP reference ${runtime} ${hybrid ? "hybrid" : "pure"}: passed\n`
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
