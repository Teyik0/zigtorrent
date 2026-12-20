import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { exact_files } from "./hybrid_checks.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, type Peer, stop } from "./v2_peer_fixture.ts";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;

async function remote(mode: string): Promise<Peer> {
    const directory = await mkdtemp(join(tmpdir(), "zt-progress-deadline-"));
    const script = fileURLToPath(new URL("./progress_deadline_peer.ts", import.meta.url));
    const child = spawn("node", [script, mode], {
        cwd: directory,
        stdio: ["pipe", "pipe", "pipe"],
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
    const peer = { address: "", child, closed, directory, stderr: () => stderr };
    try {
        peer.address = await bounded(
            new Promise<string>((resolve, reject) => {
                child.once("error", reject);
                child.once("exit", () => reject(new Error(`ProgressPeerExited:${stderr}`)));
                child.stdout?.on("data", (bytes: Buffer) => {
                    output += bytes.toString();
                    assert(output.length <= 4096);
                    const match = ready_pattern.exec(output);
                    if (match?.groups?.address) {
                        resolve(match.groups.address);
                    }
                });
            })
        );
        return peer;
    } catch (cause) {
        await stop(peer);
        throw cause;
    }
}
async function final(engine: Engine, handle: number): Promise<TransferSnapshot> {
    for (const deadline = performance.now() + 10_000; performance.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (value.state === "failed" || value.state === "complete") {
            return value;
        }
        await delay(5);
    }
    throw new Error("ProgressSnapshotDeadline");
}
async function dropped_peer(
    engine: Engine,
    handle: number,
    stalled: Readonly<{ before: number; mode: string; peer: Peer }>
): Promise<void> {
    assert.equal(await bounded(stalled.peer.closed), 0, stalled.peer.stderr());
    const elapsed_ms = performance.now() - stalled.before;
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.state, "running", snapshot.error?.message ?? "");
    assert(elapsed_ms >= 2500 && elapsed_ms < 5500, `UsefulProgressDeadline:${elapsed_ms}`);
    assert.equal(snapshot.verified_bytes, 0n);
    assert.equal(snapshot.written_bytes, 0n);
    assert.equal(snapshot.received_bytes, stalled.mode === "older_pending" ? 16384n : 0n);
    await delay(1500);
    const waiting = unwrap(await engine.snapshot(handle));
    assert.equal(waiting.state, "running", waiting.error?.message ?? "");
}
async function run(engine: Engine, mode: string): Promise<void> {
    const peer = await remote(mode);
    let handle: number | undefined;
    try {
        const before = performance.now();
        handle = unwrap(
            await engine.start_v2({
                output_path: join(peer.directory, "download"),
                peer_address: peer.address,
                timeout_ms: 0xff_ff_ff_ff,
                torrent: new Uint8Array(await readFile(join(peer.directory, "v2.torrent"))),
            })
        );
        if (mode === "progress") {
            const snapshot = await final(engine, handle);
            const elapsed_ms = performance.now() - before;
            assert.equal(snapshot.state, "complete", snapshot.error?.message ?? "");
            assert(
                elapsed_ms > 4500 && elapsed_ms < 10_000,
                `UsefulProgressDuration:${elapsed_ms}`
            );
            assert.equal(snapshot.received_bytes, 105538n);
            assert.equal(snapshot.verified_bytes, 105538n);
            assert.equal(snapshot.written_bytes, 105538n);
            await exact_files(peer);
        } else {
            await dropped_peer(engine, handle, { before, mode, peer });
        }
        assert.equal(await bounded(peer.closed), 0, peer.stderr());
        const elapsed_ms = performance.now() - before;
        const stats = JSON.parse(await readFile(join(peer.directory, "peer.stats"), "utf8"));
        assert.equal(stats.connections, 1);
        assert(stats.requests > 0 && stats.requests <= 8);
        const partial_bytes = mode === "older_pending" ? 16_384 : 0;
        assert.equal(stats.useful_bytes, mode === "progress" ? 105_538 : partial_bytes);
        if (mode !== "progress") {
            assert(stats.controls > 15);
        }
        process.stdout.write(
            `v2 ${mode}: ${Math.round(elapsed_ms)} ms until the peer closed, ${stats.useful_bytes} useful bytes\n`
        );
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(peer);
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
    try {
        for (const mode of ["keepalive", "trickle", "older_pending", "progress"]) {
            await run(engine, mode);
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
