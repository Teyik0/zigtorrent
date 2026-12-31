import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { bounded, type Peer } from "./v2_peer_fixture.ts";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
export type Tracker = Peer & { stdout: () => string; url: string };
export async function tracker(
    profile: string,
    mode: string,
    peer_port = 0,
    output = "."
): Promise<Tracker> {
    const directory = await mkdtemp(join(tmpdir(), "zt-tls-profile-"));
    const script = fileURLToPath(new URL("./tls_profile_server.ts", import.meta.url));
    const child = spawn("node", [script, profile, mode, `${peer_port}`, output], {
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
                child.once("exit", () => reject(new Error(`TlsProfileExited:${stderr}`)));
                child.stdout?.on("data", (bytes: Buffer) => {
                    stdout += bytes.toString();
                    assert(stdout.length <= 4096);
                    const address = ready_pattern.exec(stdout)?.groups?.address;
                    if (address) {
                        resolve(address);
                    }
                });
            }),
            3000
        );
    } catch (cause) {
        child.kill("SIGKILL");
        const cleanup = await Promise.allSettled([
            bounded(closed),
            rm(directory, { force: true, recursive: true }),
        ]);
        assert(cleanup.every((value) => value.status === "fulfilled"));
        throw cause;
    }
    return {
        address,
        child,
        closed,
        directory,
        stderr: () => stderr,
        stdout: () => stdout,
        url: `https://${address}/announce`,
    };
}
export async function printed(remote: Tracker, line: string): Promise<void> {
    const finish_ms = Date.now() + 5000;
    while (Date.now() < finish_ms) {
        if (remote.stdout().includes(`${line}\n`)) {
            return;
        }
        await delay(5);
    }
    throw new Error(`TlsProfileOutputDeadline:${line}`);
}
export async function finish(remote: Tracker): Promise<{
    requests: number;
    secure: number;
    errors: number;
    mutations: number;
    entries: { event: string; downloaded: string; left: string; identity: string }[];
}> {
    remote.child.stdin?.write("stop\n");
    assert.equal(await bounded(remote.closed, 2000), 0, remote.stderr());
    return JSON.parse(await readFile(join(remote.directory, "tracker.stats"), "utf8"));
}
