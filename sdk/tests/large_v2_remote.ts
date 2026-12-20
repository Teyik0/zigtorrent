import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdir, mkdtemp, open, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { block_bytes, type Fixture, fill, fixture } from "./large_v2_fixture.ts";
import { bounded, type Peer } from "./v2_peer_fixture.ts";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
export type Remote = Peer & { data: Fixture; hybrid: boolean };
export async function remote(size: number, hybrid: boolean, mode = "exact"): Promise<Remote> {
    const directory = await mkdtemp(join(tmpdir(), "zt-large-v2-"));
    const data = fixture(size, hybrid, mode === "bad_sha1");
    const script = fileURLToPath(new URL("./large_v2_peer.ts", import.meta.url));
    const child = spawn("node", [script, `${size}`, hybrid ? "hybrid" : "pure", mode], {
        cwd: directory,
        stdio: ["pipe", "pipe", "pipe"],
    });
    let stderr = "";
    let stdout = "";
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
                child.once("exit", () => reject(new Error(`LargeV2PeerExited:${stderr}`)));
                child.stdout?.on("data", (bytes: Buffer) => {
                    stdout += bytes.toString();
                    assert(stdout.length <= 4096);
                    const address = ready_pattern.exec(stdout)?.groups?.address;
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
        assert(cleanup.every((result) => result.status === "fulfilled"));
        throw cause;
    }
    return { address, child, closed, data, directory, hybrid, stderr: () => stderr };
}
export async function verify(peer: Remote): Promise<void> {
    for (const [index, name] of ["a", "nested/c"].entries()) {
        const tree = peer.data.trees[index];
        assert(tree);
        const file = await open(join(peer.directory, "download", name), "r");
        const actual = Buffer.alloc(block_bytes);
        const expected = Buffer.alloc(block_bytes);
        try {
            assert.equal((await file.stat()).size, tree.length);
            for (let offset = 0; offset < tree.length; offset += block_bytes) {
                const length = Math.min(block_bytes, tree.length - offset);
                const result = await file.read(actual, 0, length, offset);
                assert.equal(result.bytesRead, length);
                fill(expected.subarray(0, length), tree.offset + offset);
                assert.deepEqual(actual.subarray(0, length), expected.subarray(0, length));
            }
        } finally {
            await file.close();
        }
    }
}
export async function materialize(peer: Remote): Promise<void> {
    const root = join(peer.directory, "download");
    await mkdir(join(root, "nested"), { recursive: true });
    for (const [index, path] of ["a", "nested/c", "nested/empty"].entries()) {
        const source = peer.data.trees[index];
        const file = await open(join(root, path), "w");
        const chunk = Buffer.alloc(block_bytes);
        try {
            for (let offset = 0; source && offset < source.length; offset += block_bytes) {
                const length = Math.min(block_bytes, source.length - offset);
                const bytes = chunk.subarray(0, length);
                fill(bytes, source.offset + offset);
                assert.equal((await file.write(bytes, 0, length, offset)).bytesWritten, length);
            }
        } finally {
            await file.close();
        }
    }
}
export async function finish(peer: Remote): Promise<void> {
    peer.child.stdin?.write("stop\n");
    assert.equal(await bounded(peer.closed, 2000), 0, peer.stderr());
}
