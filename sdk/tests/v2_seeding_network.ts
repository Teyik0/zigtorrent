import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { check_v2_seed_discovery } from "./v2_seed_discovery.ts";

type Remote = {
    child: ChildProcess;
    ready: Promise<void>;
    closed: Promise<number | null>;
    stderr: () => string;
};
const capacity_pattern = /Capacity/u;
const remotes = new Set<Remote>();
const peer_script = fileURLToPath(new URL("./v2_peer.ts", import.meta.url));
const client_script = fileURLToPath(new URL("./v2_seed_client.ts", import.meta.url));

function remote(script: string, args: string[], directory: string, hold = false): Remote {
    const child = spawn("node", [script, ...args], {
        cwd: directory,
        stdio: ["ignore", "pipe", "pipe"],
    });
    let stderr = "";
    let output = "";
    child.stderr?.on("data", (bytes: Buffer) => {
        stderr += bytes.toString();
        assert(stderr.length <= 65_536);
    });
    const closed = new Promise<number | null>((resolve, reject) => {
        child.once("error", reject);
        child.once("close", resolve);
    });
    const ready = hold
        ? new Promise<void>((resolve, reject) => {
              child.once("error", reject);
              child.once("exit", () => reject(new Error(`V2SeedClientExited:${stderr}`)));
              child.stdout?.on("data", (bytes: Buffer) => {
                  output += bytes.toString();
                  assert(output.length <= 8192);
                  if (output.startsWith("ready\n")) {
                      resolve();
                  }
              });
          })
        : Promise.resolve();
    const value = { child, closed, ready, stderr: () => stderr };
    remotes.add(value);
    return value;
}

async function finished(value: Remote): Promise<void> {
    assert.equal(await bounded(value.closed, 7000), 0, value.stderr());
    remotes.delete(value);
}

function client(address: string, directory: string, mode = "full", identity = ""): Remote {
    return remote(client_script, [address, directory, mode, identity], directory, mode === "hold");
}

async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean,
    allow_failure = false
): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (!allow_failure && value.state === "failed") {
            throw new Error(value.error.message);
        }
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("V2SeedingSnapshotDeadline");
}

async function start(engine: Engine, directory: string): Promise<[number, string]> {
    const torrent = new Uint8Array(await readFile(join(directory, "v2.torrent")));
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            listen_address: "127.0.0.1:0",
            peer_timeout_ms: 4000,
            source_path: join(directory, "expected"),
            torrent,
        })
    );
    torrent.fill(0);
    const ready = await observe(engine, handle, (value) => value.listening);
    assert.equal(ready.mode, "seed");
    assert.equal(ready.phase, "seeding");
    assert.equal(ready.verified_bytes, 72_770n);
    assert.equal(ready.written_bytes, 0n);
    assert(ready.bound_address);
    return [handle, ready.bound_address];
}

async function catalogue(engine: Engine, handle: number, directory: string): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.info_hash, await readFile(join(directory, "v2.hash"), "utf8"));
    assert.equal(metadata.length_bytes, 72_770n);
    assert.equal(metadata.piece_count, 4);
    assert.equal(metadata.meta_version, 2);
    assert.equal(metadata.info_hash_algorithm, "sha256");
    assert.equal(metadata.files.length, 3);
    assert(metadata.files[0]);
    assert("piece_start" in metadata.files[0]);
    assert.deepEqual(
        metadata.files.map((file) => file.path),
        [["a"], ["nested", "c"], ["nested", "empty"]]
    );
    assert.deepEqual(
        metadata.files.map((file) => ("piece_start" in file ? file.piece_start : -1)),
        [0, 2, 4]
    );
    const data = unwrap(
        await engine.read(handle, {
            file_index: 1,
            length_bytes: 20,
            offset_bytes: 32_760n,
        })
    );
    const expected = await readFile(join(directory, "expected", "nested", "c"));
    assert.deepEqual(Buffer.from(data), expected.subarray(32_760, 32_780));
}

async function transfers(engine: Engine, directory: string): Promise<void> {
    const [handle, address] = await start(engine, directory);
    try {
        await catalogue(engine, handle, directory);
        await Promise.all([
            finished(client(address, directory)),
            finished(client(address, directory)),
        ]);
        const sent = await observe(
            engine,
            handle,
            (value) => value.active_connections === 0 && value.uploaded_bytes === 145_540n
        );
        assert.equal(sent.received_bytes, 0n);
        assert.equal(sent.connections_accepted, 6);
        assert.equal(sent.peer_errors, 0);
        assert.equal(sent.listening, true);
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function hostile(engine: Engine, directory: string): Promise<void> {
    const [handle, address] = await start(engine, directory);
    try {
        for (const mode of [
            "metadata_quota",
            "unknown_hash",
            "bad_frame",
            "bad_request",
            "hash_quota",
        ]) {
            await finished(client(address, directory, mode));
        }
        const isolated = await observe(
            engine,
            handle,
            (value) => value.peer_errors === 3 && value.active_connections === 0
        );
        assert.equal(isolated.listening, true);
        assert.equal(isolated.uploaded_bytes, 0n);
        await finished(client(address, directory));
        await observe(engine, handle, (value) => value.uploaded_bytes === 72_770n);
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function pause_resume(engine: Engine, directory: string): Promise<void> {
    const [handle, address] = await start(engine, directory);
    try {
        const first = client(address, directory, "hold");
        const second = client(address, directory, "hold");
        await bounded(Promise.all([first.ready, second.ready]));
        await observe(engine, handle, (value) => value.active_connections === 2);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.listening, false);
        assert.equal(paused.active_connections, 0);
        await Promise.all([finished(first), finished(second)]);
        unwrap(await engine.resume(handle));
        const ready = await observe(engine, handle, (value) => value.listening);
        assert(ready.bound_address);
        await finished(client(ready.bound_address, directory));
        await observe(engine, handle, (value) => value.uploaded_bytes === 72_770n);
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function corruption(engine: Engine, directory: string, before: boolean): Promise<void> {
    const path = join(directory, "expected", "a");
    const original = await readFile(path);
    const corrupted = Buffer.from(original);
    corrupted[0] = (corrupted.readUInt8(0) + 1) % 256;
    let handle: number | undefined;
    try {
        if (before) {
            await writeFile(path, corrupted);
        }
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(directory, "expected"),
                torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
            })
        );
        if (!before) {
            const ready = await observe(engine, handle, (value) => value.listening);
            assert(ready.bound_address);
            await writeFile(path, corrupted);
            await finished(client(ready.bound_address, directory, "corrupt"));
        }
        const failed = await observe(engine, handle, (value) => value.state === "failed", true);
        assert.equal(failed.error?.code, "HashMismatch");
        assert.equal(failed.listening, false);
        assert.equal(failed.uploaded_bytes, 0n);
        assert.equal(failed.connections_accepted, before ? 0 : 1);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await writeFile(path, original);
    }
}

async function truncated_source(engine: Engine, directory: string): Promise<void> {
    const path = join(directory, "expected", "a");
    const original = await readFile(path);
    const truncated = original.subarray(0, original.length - 1);
    let handle: number | undefined;
    try {
        await writeFile(path, truncated);
        handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(directory, "expected"),
                torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
            })
        );
        const failed = await observe(engine, handle, (value) => value.state === "failed", true);
        assert.equal(failed.error?.code, "FileLengthMismatch");
        assert.equal(failed.listening, false);
        assert.equal(failed.connections_accepted, 0);
        assert.equal(failed.uploaded_bytes, 0n);
        assert.deepEqual(await readFile(path), truncated);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await writeFile(path, original);
    }
}

async function close_slots(engine: Engine, directory: string): Promise<void> {
    const [first, first_address] = await start(engine, directory);
    const [second, second_address] = await start(engine, directory);
    const overflow = await engine.start_seed({
        source_path: join(directory, "expected"),
        torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
    });
    assert(overflow.error);
    assert.match(overflow.error.message, capacity_pattern);
    const clients = [
        client(first_address, directory, "hold"),
        client(second_address, directory, "hold"),
    ];
    await bounded(Promise.all(clients.map((value) => value.ready)));
    await observe(engine, first, (value) => value.active_connections === 1);
    await observe(engine, second, (value) => value.active_connections === 1);
    unwrap(await engine.close());
    await Promise.all(clients.map(finished));
}

async function cleanup(): Promise<void> {
    for (const value of remotes) {
        value.child.kill("SIGKILL");
        await bounded(value.closed, 1500);
    }
    remotes.clear();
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
    unwrap(await engine.apply_settings({ min_announce_interval: 0 }));
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-seed-"));
    let closed = false;
    try {
        await finished(remote(peer_script, ["fixture"], directory));
        await transfers(engine, directory);
        await hostile(engine, directory);
        await pause_resume(engine, directory);
        await truncated_source(engine, directory);
        await corruption(engine, directory, true);
        await corruption(engine, directory, false);
        await check_v2_seed_discovery(engine, directory, async (address, identity) => {
            await Promise.all([
                finished(client(address, directory, "full", identity)),
                finished(client(address, directory, "full", identity)),
            ]);
        });
        await close_slots(engine, directory);
        closed = true;
        process.stdout.write(
            `SDK v2 seeding ${runtime}: upload, hashes, quotas, lifecycle, discovery passed\n`
        );
    } finally {
        if (!closed) {
            unwrap(await engine.close());
        }
        await cleanup();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
