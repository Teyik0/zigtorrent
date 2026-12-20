import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { bounded, type Peer, stop } from "./v2_peer_fixture.ts";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
const script = fileURLToPath(new URL("./hybrid_peer.ts", import.meta.url));
const v1_script = fileURLToPath(new URL("./hybrid_v1_client.ts", import.meta.url));
const padding_script = fileURLToPath(new URL("./hybrid_padding_client.ts", import.meta.url));
const seed_script = fileURLToPath(new URL("./v2_seed_client.ts", import.meta.url));

export async function hybrid_peer(mode: string): Promise<Peer> {
    const directory = await mkdtemp(join(tmpdir(), "zt-hybrid-sdk-"));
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
    const result = { address: "", child, closed, directory, stderr: () => stderr };
    try {
        if (["fixture", "bad_pad", "bad_length"].includes(mode)) {
            assert.equal(await bounded(closed), 0, stderr);
            return result;
        }
        result.address = await bounded(
            new Promise<string>((resolve, reject) => {
                child.once("error", reject);
                child.once("exit", () => reject(new Error(`HybridPeerExited:${stderr}`)));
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
        return result;
    } catch (error) {
        await stop(result);
        throw error;
    }
}

async function run_client(
    script: string,
    address: string,
    directory: string,
    mode = "full"
): Promise<void> {
    const child = spawn("node", [script, address, directory, mode], {
        cwd: directory,
        stdio: ["ignore", "ignore", "pipe"],
    });
    let stderr = "";
    child.stderr?.on("data", (bytes: Buffer) => {
        stderr += bytes.toString();
        assert(stderr.length <= 65_536);
    });
    const closed = new Promise<number | null>((resolve, reject) => {
        child.once("error", reject);
        child.once("close", resolve);
    });
    try {
        assert.equal(await bounded(closed, 7000), 0, stderr);
    } finally {
        if (child.exitCode === null && child.signalCode === null) {
            child.kill("SIGKILL");
        }
        await bounded(closed, 1500);
    }
}

export function hybrid_seed_client(address: string, directory: string): Promise<void> {
    return run_client(seed_script, address, directory);
}

export function hybrid_padding_client(address: string, directory: string): Promise<void> {
    return run_client(padding_script, address, directory);
}

export function hybrid_v1_client(address: string, directory: string): Promise<void> {
    return run_client(v1_script, address, directory, "upgrade");
}

export function hybrid_v1_bad_request(address: string, directory: string): Promise<void> {
    return run_client(v1_script, address, directory, "bad_request");
}

export type HeldHybridClient = {
    child: ChildProcess;
    closed: Promise<number | null>;
    stderr: () => string;
};

export async function held_hybrid_client(
    address: string,
    directory: string,
    mode: "hold" | "v2_hold"
): Promise<HeldHybridClient> {
    const child = spawn("node", [v1_script, address, directory, mode], {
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
    const result = { child, closed, stderr: () => stderr };
    try {
        await bounded(
            new Promise<void>((resolve, reject) => {
                child.once("error", reject);
                child.once("exit", () => reject(new Error(`HybridHeldExited:${stderr}`)));
                child.stdout?.on("data", (bytes: Buffer) => {
                    output += bytes.toString();
                    assert(output.length <= 4096);
                    if (output.startsWith("ready\n")) {
                        resolve();
                    }
                });
            })
        );
        return result;
    } catch (error) {
        await stop_held_hybrid(result);
        throw error;
    }
}

export async function finish_held_hybrid(client: HeldHybridClient): Promise<void> {
    assert.equal(await bounded(client.closed), 0, client.stderr());
}

export async function stop_held_hybrid(client: HeldHybridClient): Promise<void> {
    if (client.child.exitCode === null && client.child.signalCode === null) {
        client.child.kill("SIGKILL");
    }
    await bounded(client.closed, 1500);
}

export async function stop_hybrid(remote: Peer): Promise<void> {
    if (remote.child.exitCode === null && remote.child.signalCode === null) {
        await stop(remote);
    } else {
        await rm(remote.directory, { force: true, recursive: true });
    }
}
