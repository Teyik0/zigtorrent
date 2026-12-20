import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, open, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { chunk_bytes_max, fill_chunk, fixture } from "./large_piece_fixture.ts";
import { bounded, type Peer } from "./v2_peer_fixture.ts";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
export type Remote = Peer & { data: ReturnType<typeof fixture>; uri: string };
export async function remote(size: number, mode: string, multi: boolean): Promise<Remote> {
    const directory = await mkdtemp(join(tmpdir(), "zt-large-piece-"));
    const data = fixture(size, multi);
    const script = fileURLToPath(new URL("./large_piece_peer.ts", import.meta.url));
    const child = spawn("node", [script, `${size}`, mode, multi ? "multi" : "single"], {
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
    let address: string;
    try {
        address = await bounded(
            new Promise<string>((resolve, reject) => {
                child.once("error", reject);
                child.once("exit", () => reject(new Error(`LargePeerExited:${stderr}`)));
                child.stdout?.on("data", (bytes: Buffer) => {
                    output += bytes.toString();
                    assert(output.length <= 4096);
                    const address = ready_pattern.exec(output)?.groups?.address;
                    if (address) {
                        resolve(address);
                    }
                });
            })
        );
    } catch (cause) {
        child.kill("SIGKILL");
        const cleanup = await Promise.allSettled([
            bounded(closed),
            rm(directory, { force: true, recursive: true }),
        ]);
        assert(
            cleanup.every((result) => result.status === "fulfilled"),
            "LargePeerCleanupFailed"
        );
        throw cause;
    }
    return {
        address,
        child,
        closed,
        data,
        directory,
        stderr: () => stderr,
        uri: `magnet:?xt=urn:btih:${data.info_hash.toString("hex")}&x.pe=${address}`,
    };
}
export async function verify_file(path: string, offset: number, length: number): Promise<void> {
    assert.equal((await stat(path)).size, length);
    const file = await open(path, "r");
    const actual = Buffer.alloc(chunk_bytes_max);
    const expected = Buffer.alloc(chunk_bytes_max);
    try {
        for (let position = 0; position < length; position += chunk_bytes_max) {
            const size = Math.min(chunk_bytes_max, length - position);
            const { bytesRead } = await file.read(actual, 0, size, position);
            assert.equal(bytesRead, size);
            fill_chunk(expected.subarray(0, size), offset + position);
            assert.deepEqual(actual.subarray(0, size), expected.subarray(0, size));
        }
    } finally {
        await file.close();
    }
}
export async function untouched(
    path: string,
    bytes_max: number,
    zeroed_bytes = bytes_max
): Promise<void> {
    assert(Number.isSafeInteger(bytes_max) && bytes_max >= 0);
    const file = await open(path, "r").catch((cause: NodeJS.ErrnoException) => {
        if (cause.code === "ENOENT") {
            return null;
        }
        throw cause;
    });
    if (!file) {
        return;
    }
    try {
        const { size } = await file.stat();
        assert(Number.isSafeInteger(size) && size >= 0 && size <= bytes_max);
        const bytes = Buffer.alloc(chunk_bytes_max);
        const zeroed = Math.min(size, zeroed_bytes);
        for (let position = 0; position < zeroed; position += chunk_bytes_max) {
            const length = Math.min(chunk_bytes_max, zeroed - position);
            const result: { bytesRead: number } = await file.read(bytes, 0, length, position);
            assert.equal(result.bytesRead, length);
            assert(bytes.subarray(0, result.bytesRead).every((value) => value === 0));
        }
        assert.equal((await file.stat()).size, size);
    } finally {
        await file.close();
    }
}
export async function finish(peer: Remote): Promise<void> {
    peer.child.stdin?.write("stop\n");
    assert.equal(await bounded(peer.closed, 2000), 0, peer.stderr());
}
