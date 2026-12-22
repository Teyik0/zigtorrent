import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdir, mkdtemp, readFile, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, type Peer, stop } from "./v2_peer_fixture.ts";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
const script = fileURLToPath(new URL("./v2_upload_peer.ts", import.meta.url));

async function remote(mode: string, hybrid: boolean): Promise<Peer> {
    const directory = await mkdtemp(join(tmpdir(), "zt-upload-v2-"));
    const child = spawn("node", [script, mode, hybrid ? "hybrid" : "pure"], {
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
                child.once("exit", () => reject(new Error(`UploadPeerExited:${stderr}`)));
                child.stdout?.on("data", (bytes: Buffer) => {
                    output += bytes.toString();
                    assert(output.length <= 4096);
                    const value = ready_pattern.exec(output)?.groups?.address;
                    if (value) {
                        resolve(value);
                    }
                });
            })
        );
        return peer;
    } catch (error) {
        await stop(peer);
        throw error;
    }
}

async function resumed(peer: Peer): Promise<void> {
    await mkdir(join(peer.directory, "download", "nested"), { recursive: true });
    const a = Buffer.alloc(65_537);
    (await readFile(join(peer.directory, "expected", "a"))).copy(a, 0, 0, 32_768);
    await writeFile(join(peer.directory, "download", "a"), a);
    await writeFile(join(peer.directory, "download", "nested", "c"), Buffer.alloc(40_001));
    await writeFile(join(peer.directory, "download", "nested", "empty"), Buffer.alloc(0));
}

async function final(engine: Engine, handle: number): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + settle_ms; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (value.state === "failed" || value.state === "complete") {
            return value;
        }
        await delay(5);
    }
    throw new Error("UploadTransferDeadline");
}

async function mutate(peer: Peer): Promise<void> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        try {
            await stat(join(peer.directory, "peer.mutate"));
            break;
        } catch (error) {
            if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
                throw error;
            }
        }
        await delay(5);
    }
    const path = join(peer.directory, "download", "a");
    const data = await readFile(path);
    data[0] = (data.readUInt8(0) + 1) % 256;
    await writeFile(path, data);
    peer.child.stdin?.write("mutated\n");
}

function rejected(value: TransferSnapshot, mode: string): void {
    const expected = mode === "bad_sha1" ? "HybridInconsistent" : "HashMismatch";
    assert.equal(value.error?.code, expected);
    assert.equal(value.uploaded_bytes, 0n);
    if (mode === "bad_sha1") {
        assert.equal(value.written_bytes, 0n);
    }
}

async function completed(
    value: TransferSnapshot,
    peer: Peer,
    mode: string,
    hybrid: boolean
): Promise<void> {
    assert.equal(value.state, "complete", value.error?.message ?? "");
    assert.equal(value.verified_bytes, 105_538n);
    assert.equal(value.received_bytes, mode === "resume" ? 72_770n : 105_538n);
    assert.equal(value.written_bytes, mode === "resume" ? 72_770n : 105_538n);
    const expected_upload = hybrid ? 32_768n : 16_384n;
    assert.equal(value.uploaded_bytes, mode === "quota" ? 64n : expected_upload);
    for (const name of ["a", "nested/c", "nested/empty"]) {
        assert.deepEqual(
            await readFile(join(peer.directory, "download", name)),
            await readFile(join(peer.directory, "expected", name))
        );
    }
}

async function run(engine: Engine, mode: string, hybrid: boolean): Promise<void> {
    const peer = await remote(mode, hybrid);
    let handle: number | undefined;
    try {
        if (mode === "resume") {
            await resumed(peer);
        }
        handle = unwrap(
            await engine.start_v2({
                output_path: join(peer.directory, "download"),
                peer_address: peer.address,
                resume_existing: mode === "resume",
                timeout_ms: 8000,
                torrent: new Uint8Array(await readFile(join(peer.directory, "v2.torrent"))),
            })
        );
        if (mode === "corrupt") {
            await mutate(peer);
        }
        const value = await final(engine, handle);
        assert.equal(await bounded(peer.closed), 0, peer.stderr());
        if (mode === "corrupt" || mode === "bad_sha1") {
            rejected(value, mode);
        } else {
            await completed(value, peer, mode, hybrid);
        }
        assert.equal(value.active_connections, 0);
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
        for (const hybrid of [false, true]) {
            await run(engine, "roundtrip", hybrid);
            await run(engine, "resume", hybrid);
            await run(engine, "corrupt", hybrid);
            await run(engine, "quota", hybrid);
        }
        await run(engine, "bad_sha1", true);
        process.stdout.write(`SDK download upload ${runtime}: overlap, integrity, resume passed\n`);
    } finally {
        unwrap(await engine.close());
    }
}

await main();
