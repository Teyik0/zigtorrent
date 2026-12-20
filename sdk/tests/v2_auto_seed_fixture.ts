import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { hybrid_peer } from "./hybrid_process.ts";
import { bounded, type Peer, peer, stop } from "./v2_peer_fixture.ts";

export type Route = "direct" | "btmh" | "dual" | "btih";
export type Source = Peer & { hybrid: boolean; route: Route };
export type Client = {
    child: ChildProcess;
    closed: Promise<number | null>;
    ready: Promise<void>;
    stderr: () => string;
};
const children = new Set<Client>();
const v2_script = fileURLToPath(new URL("./v2_seed_client.ts", import.meta.url));

export async function source(hybrid: boolean, route: Route, partial = false): Promise<Source> {
    let mode = route === "direct" ? "valid" : "magnet_valid";
    if (partial && route !== "direct") {
        mode = hybrid ? "magnet_wrong_btih" : "metadata_valid";
    }
    if (hybrid && route === "btih") {
        mode = partial ? "btih_metadata_only" : "btih_valid";
    }
    const remote = hybrid ? await hybrid_peer(mode) : await peer(mode);
    return { ...remote, hybrid, route };
}
export async function magnet(remote: Source, partial: boolean): Promise<string> {
    const hash2 = await readFile(join(remote.directory, "v2.hash"), "utf8");
    const hash1 = remote.hybrid ? await readFile(join(remote.directory, "v1.hash"), "utf8") : "";
    const first = remote.route === "btih" ? `xt=urn:btih:${hash1}` : `xt=urn:btmh:1220${hash2}`;
    const second = remote.route === "dual" ? `&xt=urn:btih:${hash1}` : "";
    const full =
        remote.hybrid && (remote.route === "dual" || remote.route === "btih") ? "0-3" : "0-2";
    return `magnet:?${first}${second}&x.pe=${remote.address}&so=${partial ? "0" : full}`;
}
export function client(
    address: string,
    remote: Source,
    mode = "full",
    identity = "",
    script = v2_script
): Client {
    const child = spawn("node", [script, address, remote.directory, mode, identity], {
        cwd: remote.directory,
        stdio: ["pipe", "pipe", "pipe"],
    });
    let output = "";
    let stderr = "";
    const signal = Promise.withResolvers<void>();
    child.stdout?.on("data", (bytes: Buffer) => {
        output += bytes.toString();
        assert(output.length <= 4096);
        if (output.startsWith("ready\n")) {
            signal.resolve();
        }
    });
    child.stderr?.on("data", (bytes: Buffer) => {
        stderr += bytes.toString();
        assert(stderr.length <= 65_536);
    });
    const closed = new Promise<number | null>((resolve, reject) => {
        child.once("error", reject);
        child.once("close", resolve);
    });
    child.once("error", (error) => signal.reject(error));
    child.once("exit", () => signal.reject(new Error(`V2AutoClientExited:${stderr}`)));
    signal.promise.catch(() => undefined);
    const result = { child, closed, ready: signal.promise, stderr: () => stderr };
    children.add(result);
    return result;
}
export async function finished(value: Client): Promise<void> {
    try {
        assert.equal(await bounded(value.closed, 7000), 0, value.stderr());
    } finally {
        await stop_client(value);
    }
}
async function stop_client(value: Client): Promise<void> {
    if (value.child.exitCode === null && value.child.signalCode === null) {
        value.child.kill("SIGKILL");
    }
    await bounded(value.closed, 1500);
    children.delete(value);
}
export async function cleanup(): Promise<void> {
    const results = await Promise.allSettled([...children].map(stop_client));
    for (const result of results) {
        assert(result.status === "fulfilled", String(result));
    }
}
export async function origin_done(remote: Source): Promise<string> {
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
    const ids = JSON.parse(await readFile(join(remote.directory, "peer.ids"), "utf8")) as string[];
    assert.equal(ids.length, remote.route === "direct" ? 1 : 3);
    assert(ids.every((identity) => identity === ids[0]));
    assert(ids[0]);
    return ids[0];
}
export async function partial_origin(remote: Source): Promise<void> {
    if (remote.route === "direct") {
        await delay(50);
        await assert.rejects(stat(join(remote.directory, "peer.connections")), { code: "ENOENT" });
        return;
    }
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
    assert.equal(await readFile(join(remote.directory, "peer.connections"), "utf8"), "1");
    assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "0");
    const requests = await readFile(join(remote.directory, "peer.requests"), "utf8");
    assert(requests === "" || requests === "0");
}
export async function stop_source(remote: Source): Promise<void> {
    await stop(remote);
}
