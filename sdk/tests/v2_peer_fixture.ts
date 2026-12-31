import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
const script = fileURLToPath(new URL("./v2_peer.ts", import.meta.url));
export type Peer = {
    directory: string;
    child: ChildProcess;
    address: string;
    closed: Promise<number | null>;
    stderr: () => string;
};

export async function bounded<T>(operation: Promise<T>, timeout_ms = 6000): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([
            operation,
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(() => reject(new Error("V2SdkDeadline")), timeout_ms);
            }),
        ]);
    } finally {
        clearTimeout(timer);
    }
}

export async function peer(mode: string): Promise<Peer> {
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-sdk-"));
    const child = spawn("node", [script, mode], {
        cwd: directory,
        stdio: ["pipe", "pipe", "pipe"],
    });
    let error_text = "";
    child.stderr?.on("data", (bytes: Buffer) => {
        error_text += bytes.toString();
        assert(error_text.length <= 65_536);
    });
    const closed = new Promise<number | null>((resolve_close, reject) => {
        child.once("error", reject);
        child.once("close", resolve_close);
    });
    const ready = new Promise<string>((resolve_ready, reject) => {
        let output = "";
        child.stdout?.on("data", (bytes: Buffer) => {
            output += bytes.toString();
            assert(output.length <= 4096);
            const match = ready_pattern.exec(output);
            if (match?.groups?.address) {
                resolve_ready(match.groups.address);
            }
        });
        child.once("error", reject);
        child.once("exit", () => reject(new Error(`V2PeerExited: ${error_text}`)));
    });
    try {
        return {
            address: await bounded(ready),
            child,
            closed,
            directory,
            stderr: () => error_text,
        };
    } catch (cause) {
        child.kill("SIGKILL");
        await bounded(closed).catch(() => undefined);
        await rm(directory, { force: true, recursive: true });
        throw cause;
    }
}

export async function assert_running(remote: Peer): Promise<void> {
    const { exitCode, signalCode } = remote.child;
    if (exitCode === null && signalCode === null) {
        return;
    }
    await bounded(remote.closed);
    throw new Error(`TestPeerExited code ${exitCode} signal ${signalCode}: ${remote.stderr()}`);
}

export async function stop(remote: Peer): Promise<void> {
    if (remote.child.exitCode === null && remote.child.signalCode === null) {
        remote.child.kill("SIGTERM");
    }
    try {
        await bounded(remote.closed, 1500);
    } catch {
        remote.child.kill("SIGKILL");
        await bounded(remote.closed);
    } finally {
        await rm(remote.directory, { force: true, recursive: true });
    }
}
