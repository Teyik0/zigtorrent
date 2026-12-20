import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { DownloadOptions, Engine, TransferSnapshot } from "../src/types.ts";
import { Client, cleanup_clients, data, info_hash, Origin, until } from "./auto_seed_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

function snapshot(engine: Engine, handle: number): Promise<TransferSnapshot> {
    return engine.snapshot(handle).then(unwrap);
}

function listening(engine: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        () => snapshot(engine, handle),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "AutoSeedFailed");
            return value.state === "complete" && value.phase === "seeding" && value.listening;
        }
    );
}

function address(value: TransferSnapshot): string {
    assert(value.bound_address !== null);
    return value.bound_address;
}

function conserved(value: TransferSnapshot, previous: TransferSnapshot): void {
    assert.equal(value.handle, previous.handle);
    assert.equal(value.mode, "seed");
    assert.equal(value.total_bytes, BigInt(data.length));
    assert.equal(value.verified_bytes, previous.verified_bytes);
    assert.equal(value.received_bytes, previous.received_bytes);
    assert.equal(value.written_bytes, previous.written_bytes);
    assert(value.uploaded_bytes >= previous.uploaded_bytes);
    assert(value.connections_accepted >= previous.connections_accepted);
    assert.equal(value.peer_errors, previous.peer_errors);
}

async function reject_start(engine: Engine, options: DownloadOptions, code: string): Promise<void> {
    const result = await engine.start(options);
    if (result.error) {
        assert.equal(result.error.code, code);
        return;
    }
    const failed = await until(
        () => snapshot(engine, result.data),
        (value) => {
            assert.notEqual(value.state, "complete");
            return value.state === "failed";
        }
    );
    assert.equal(failed.error?.code, code);
    assert.equal(failed.listening, false);
    assert.equal(failed.written_bytes, 0n);
    unwrap(await engine.remove(result.data));
}

async function admission(engine: Engine, directory: string): Promise<void> {
    const options = {
        output_path: join(directory, "rejected"),
        seed_after_download: {},
        timeout_ms: 5000,
    };
    const origin = new Origin();
    await origin.listen();
    try {
        await reject_start(
            engine,
            { ...options, magnet: `${origin.uri}&so=63` },
            "InvalidFileIndex"
        );
        assert.equal(origin.requests, 0);
    } finally {
        await origin.close();
    }
}

async function assert_files(root: string): Promise<void> {
    assert.deepEqual(await readFile(join(root, "a")), data.subarray(0, 5000));
    assert.deepEqual(await readFile(join(root, "nested/b")), data.subarray(5000, 12_000));
    assert.deepEqual(await readFile(join(root, "empty")), Buffer.alloc(0));
    assert.deepEqual(await readFile(join(root, "nested/c")), data.subarray(12_000));
}

async function read_while_seeding(engine: Engine, handle: number): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.info_hash, info_hash.toString("hex"));
    assert.equal(metadata.files.length, 4);
    const bytes = unwrap(
        await engine.read(handle, {
            file_index: 3,
            length_bytes: 257,
            offset_bytes: 10n,
        })
    );
    assert.deepEqual(Buffer.from(bytes), data.subarray(12_010, 12_267));
}

async function pair(address: string): Promise<readonly [Client, Client]> {
    const clients = await Promise.all([Client.connect(address), Client.connect(address)]);
    const [first, second] = clients;
    assert(first && second);
    await Promise.all([first.hello(), second.hello()]);
    assert.deepEqual(first.identity, second.identity);
    await Promise.all([first.metadata(), second.metadata()]);
    await Promise.all([first.interested(), second.interested()]);
    return [first, second];
}

async function start_downloads(engine: Engine, origin: Origin, directory: string) {
    const roots = [join(directory, "first"), join(directory, "second")];
    const handles: number[] = [];
    const snapshots: TransferSnapshot[] = [];
    for (const [index, output_path] of roots.entries()) {
        const handle = unwrap(
            await engine.start({
                magnet: index === 0 ? `${origin.uri}&so=0-3` : origin.uri,
                output_path,
                seed_after_download: {
                    listen_address: "127.0.0.1:0",
                    peer_timeout_ms: 30_000,
                    tracker_timeout_ms: 3000,
                },
                timeout_ms: 5000,
            })
        );
        const ready = await listening(engine, handle);
        assert.equal(ready.mode, "seed");
        assert.equal(ready.received_bytes, BigInt(data.length));
        assert.equal(ready.written_bytes, BigInt(data.length));
        assert.equal(ready.uploaded_bytes, 0n);
        await assert_files(output_path);
        handles.push(handle);
        snapshots.push(ready);
    }
    assert.notEqual(handles[0], handles[1]);
    return { handles, snapshots };
}

async function restart_offline(engine: Engine, handle: number, previous: TransferSnapshot) {
    const paused = unwrap(await engine.pause(handle));
    assert.equal(paused.state, "paused");
    assert.equal(paused.listening, false);
    assert.equal(paused.active_connections, 0);
    conserved(paused, previous);
    unwrap(await engine.resume(handle));
    const resumed = await listening(engine, handle);
    conserved(resumed, previous);
    return resumed;
}

async function lifecycle(engine: Engine, directory: string): Promise<void> {
    const origin = new Origin();
    const source_path = join(directory, "origin-source");
    await writeFile(source_path, data);
    await origin.listen();
    try {
        const { handles, snapshots } = await start_downloads(engine, origin, directory);
        const [handle, other] = handles;
        const [initial, other_initial] = snapshots;
        assert(handle !== undefined && other !== undefined && initial && other_initial);
        assert.equal(origin.metadata_count, 2);
        await origin.close();
        await rm(source_path);
        const before = origin.requests;
        const [first, second] = await pair(address(initial));
        await until(
            () => snapshot(engine, handle),
            (value) => value.active_connections === 2
        );
        assert.deepEqual(first.identity, origin.identities[0]);
        await Promise.all([first.block(0, 4096, 16_384), second.block(1, 0, 7233)]);
        await read_while_seeding(engine, handle);
        const uploaded = await until(
            () => snapshot(engine, handle),
            (value) => value.uploaded_bytes === 23_617n
        );
        conserved(uploaded, initial);
        const resumed = await restart_offline(engine, handle, uploaded);
        await Promise.all([first.closed(), second.closed()]);
        const [third, fourth] = await pair(address(resumed));
        await third.block(0, 0, 128);
        const continued = await until(
            () => snapshot(engine, handle),
            (value) => value.uploaded_bytes === 23_745n
        );
        conserved(continued, uploaded);
        assert.equal(origin.requests, before);
        await read_while_seeding(engine, handle);
        conserved(await listening(engine, other), other_initial);
        unwrap(await engine.remove(handle));
        await Promise.all([third.closed(), fourth.closed()]);
        assert.equal((await engine.snapshot(handle)).error?.code, "InvalidTransferHandle");
        const last = await Client.connect(address(await listening(engine, other)));
        await last.hello();
        await last.metadata();
        unwrap(await engine.close());
        await last.closed();
        assert.equal((await engine.snapshot(other)).error?.code, "EngineClosed");
    } finally {
        await origin.close();
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    const directory = await mkdtemp(join(tmpdir(), "zt-sdk-auto-seed-"));
    try {
        await admission(engine, directory);
        await lifecycle(engine, directory);
        process.stdout.write(
            `SDK auto-seed ${runtime}: two slots, upload, offline resume passed\n`
        );
    } finally {
        unwrap(await engine.close());
        cleanup_clients();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
