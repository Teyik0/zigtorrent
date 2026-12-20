import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

type Child = {
    child: ChildProcess;
    closed: Promise<number | null>;
    ready: Promise<void>;
    stderr: () => string;
};
const children = new Set<Child>();
const client_script = fileURLToPath(new URL("./lower_hash_client.ts", import.meta.url));
const pure_script = fileURLToPath(new URL("./v2_peer.ts", import.meta.url));
const hybrid_script = fileURLToPath(new URL("./hybrid_peer.ts", import.meta.url));

function child(script: string, args: string[], directory: string, hold = false): Child {
    const process = spawn("node", [script, ...args], {
        cwd: directory,
        stdio: ["ignore", "pipe", "pipe"],
    });
    let stderr = "";
    let output = "";
    process.stderr?.on("data", (bytes: Buffer) => {
        stderr += bytes.toString();
        assert(stderr.length <= 65_536);
    });
    const closed = new Promise<number | null>((resolve, reject) => {
        process.once("error", reject);
        process.once("close", resolve);
    });
    const ready = hold
        ? new Promise<void>((resolve, reject) => {
              process.once("error", reject);
              process.once("exit", () => reject(new Error(`LowerHashPeerExited:${stderr}`)));
              process.stdout?.on("data", (bytes: Buffer) => {
                  output += bytes.toString();
                  assert(output.length <= 8192);
                  if (output.startsWith("ready\n")) {
                      resolve();
                  }
              });
          })
        : Promise.resolve();
    const result = { child: process, closed, ready, stderr: () => stderr };
    children.add(result);
    return result;
}

async function finish(process: Child): Promise<void> {
    assert.equal(await bounded(process.closed, 10_000), 0, process.stderr());
    children.delete(process);
}

function client(address: string, directory: string, mode: string): Child {
    return child(client_script, [address, directory, mode], directory, mode === "hold");
}

async function fixture(mode: string): Promise<string> {
    const directory = await mkdtemp(join(tmpdir(), "zt-lower-hash-"));
    try {
        const script = mode === "hybrid" ? hybrid_script : pure_script;
        await finish(child(script, [mode === "hybrid" ? "fixture" : mode], directory));
        return directory;
    } catch (error) {
        await rm(directory, { force: true, recursive: true });
        throw error;
    }
}

async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean,
    failed = false
): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (!failed && value.state === "failed") {
            throw new Error(value.error.message);
        }
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("LowerHashSnapshotDeadline");
}

async function start(engine: Engine, directory: string): Promise<[number, string]> {
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            peer_timeout_ms: 6000,
            source_path: join(directory, "expected"),
            torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
        })
    );
    const ready = await observe(engine, handle, (value) => value.listening);
    assert(ready.bound_address);
    return [handle, ready.bound_address];
}

async function proofs(engine: Engine, mode: string): Promise<void> {
    const directory = await fixture(mode);
    let handle: number | undefined;
    try {
        const started = await start(engine, directory);
        [handle] = started;
        const [, address] = started;
        await finish(client(address, directory, "invalid"));
        await observe(engine, handle, (value) => value.peer_errors === 1);
        if (mode !== "proof_large_fixture") {
            await finish(client(address, directory, "quota"));
            await observe(engine, handle, (value) => value.peer_errors === 2);
        }
        await finish(client(address, directory, "proofs"));
        const healthy = await observe(engine, handle, (value) => value.active_connections === 0);
        assert.equal(healthy.listening, true);
        assert.equal(healthy.state, "running");
        assert.equal(healthy.uploaded_bytes, 0n);
        if (mode !== "proof_large_fixture") {
            await finish(client(address, directory, "after_piece"));
            await observe(
                engine,
                handle,
                (value) => value.active_connections === 0 && value.uploaded_bytes === 16_384n
            );
        }
        unwrap(await engine.pause(handle));
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await cleanup();
        await rm(directory, { force: true, recursive: true });
    }
}

async function corruption(engine: Engine, mode: string): Promise<void> {
    const directory = await fixture(mode);
    let handle: number | undefined;
    try {
        const started = await start(engine, directory);
        [handle] = started;
        const [, address] = started;
        const healthy = client(address, directory, "hold");
        await bounded(healthy.ready);
        await observe(engine, handle, (value) => value.active_connections === 1);
        const path = join(directory, "expected", "a");
        const bytes = await readFile(path);
        bytes[0] = (bytes.readUInt8(0) + 1) % 256;
        await writeFile(path, bytes);
        await Promise.all([finish(client(address, directory, "corrupt")), finish(healthy)]);
        const stopped = await observe(engine, handle, (value) => value.state === "failed", true);
        assert.equal(stopped.error?.code, "HashMismatch");
        assert.equal(stopped.listening, false);
        assert.equal(stopped.active_connections, 0);
        assert.equal(stopped.uploaded_bytes, 0n);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await cleanup();
        await rm(directory, { force: true, recursive: true });
    }
}

async function cleanup(): Promise<void> {
    for (const process of children) {
        if (process.child.exitCode === null && process.child.signalCode === null) {
            process.child.kill("SIGKILL");
        }
        await bounded(process.closed, 1500);
    }
    children.clear();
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
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const mode of ["proof_fixture", "proof_large_fixture", "hybrid"]) {
            await proofs(engine, mode);
        }
        await corruption(engine, "proof_fixture");
        await corruption(engine, "hybrid");
        process.stdout.write(`SDK lower hashes ${runtime}: leaves, proofs, 512, faults passed\n`);
    } finally {
        unwrap(await engine.close());
        await cleanup();
    }
}

await main();
