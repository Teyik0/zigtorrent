import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { bounded, type Peer, stop } from "./v2_peer_fixture.ts";

export type Route = "direct" | "btmh" | "dual" | "btih";
export type Stats = {
    connections: number;
    hash_queries: number;
    haves: number[];
    initial: string[];
    requests: number[];
    identities: string[];
    upload_rejects: number;
};
const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
const script = fileURLToPath(new URL("./v2_selection_peer.ts", import.meta.url));

export async function peer(
    mode: string,
    hybrid: boolean,
    selected: readonly number[],
    route: Route
): Promise<Peer> {
    const directory = await mkdtemp(join(tmpdir(), "zt-selection-"));
    const child = spawn(
        "node",
        [
            script,
            mode,
            hybrid ? "hybrid" : "pure",
            selected.length === 0 ? "none" : selected.join(","),
            route,
        ],
        {
            cwd: directory,
            stdio: ["pipe", "pipe", "pipe"],
        }
    );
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
    const remote = { address: "", child, closed, directory, stderr: () => stderr };
    try {
        remote.address = await bounded(
            new Promise<string>((resolve, reject) => {
                child.once("error", reject);
                child.once("exit", () => reject(new Error(`SelectionPeerExited:${stderr}`)));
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
        return remote;
    } catch (error) {
        await stop(remote);
        throw error;
    }
}

export async function stats(remote: Peer): Promise<Stats> {
    return JSON.parse(await readFile(join(remote.directory, "peer.stats"), "utf8"));
}

export async function finish(remote: Peer, empty = false): Promise<void> {
    if (empty) {
        remote.child.stdin?.write("stop\n");
    }
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
}
