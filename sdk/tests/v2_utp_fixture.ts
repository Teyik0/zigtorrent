import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

export const names = ["a", "nested/c", "nested/empty"] as const;
const ready_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)\n/u;
export type Route = "direct" | "btmh" | "dual" | "btih";
export type Fixture = {
    directory: string;
    torrent: Uint8Array;
    hash: string;
    hash_v1?: string;
    name: string;
};

export class Process {
    readonly child: ChildProcess;
    readonly closed: Promise<number | null>;
    output = "";
    errors = "";

    constructor(binary: string, args: string[], directory?: string) {
        this.child = spawn(binary, args, { cwd: directory, stdio: ["pipe", "pipe", "pipe"] });
        this.child.stdout?.on("data", (bytes: Buffer) => {
            this.output = (this.output + bytes.toString()).slice(0, 4097);
            if (this.output.length > 4096) {
                this.child.kill("SIGKILL");
            }
        });
        this.child.stderr?.on("data", (bytes: Buffer) => {
            this.errors = (this.errors + bytes.toString()).slice(0, 65_537);
            if (this.errors.length > 65_536) {
                this.child.kill("SIGKILL");
            }
        });
        this.closed = new Promise((finished, reject) => {
            this.child.once("error", reject);
            this.child.once("close", finished);
        });
    }

    async address(): Promise<string> {
        for (const finish = Date.now() + 6000; Date.now() < finish; ) {
            assert(this.output.length <= 4096);
            assert(this.errors.length <= 65_536);
            const match = ready_pattern.exec(this.output);
            if (match?.groups?.address) {
                return match.groups.address;
            }
            assert.equal(this.child.exitCode, null, this.errors);
            await delay(5);
        }
        throw new Error(`V2UtpPeerDeadline:${this.errors}`);
    }

    async stop(): Promise<void> {
        if (this.child.exitCode === null && this.child.signalCode === null) {
            this.child.kill("SIGKILL");
        }
        await bounded(this.closed, 3000);
    }
}

export async function fixture(hybrid: boolean): Promise<Fixture> {
    const directory = await mkdtemp(join(tmpdir(), "zt-v2-utp-"));
    const script = fileURLToPath(
        new URL(hybrid ? "./hybrid_peer.ts" : "./v2_peer.ts", import.meta.url)
    );
    const child = new Process("node", [script, "fixture"], directory);
    try {
        assert.equal(await bounded(child.closed), 0, child.errors);
        return {
            directory,
            hash: await readFile(join(directory, "v2.hash"), "utf8"),
            hash_v1: hybrid ? await readFile(join(directory, "v1.hash"), "utf8") : undefined,
            name: hybrid ? "hybrid" : "v2",
            torrent: new Uint8Array(await readFile(join(directory, "v2.torrent"))),
        };
    } catch (error) {
        await rm(directory, { force: true, recursive: true });
        throw error;
    } finally {
        await child.stop();
    }
}

export async function observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean,
    timeout_ms = settle_ms
): Promise<TransferSnapshot> {
    let latest: TransferSnapshot | undefined;
    for (const finish = Date.now() + timeout_ms; Date.now() < finish; ) {
        latest = unwrap(await engine.snapshot(handle));
        assert.notEqual(latest.state, "failed", latest.error?.message ?? "");
        if (accepts(latest)) {
            return latest;
        }
        await delay(5);
    }
    throw new Error(
        `V2UtpDeadline:${JSON.stringify(latest, (_key, value: unknown) =>
            typeof value === "bigint" ? value.toString() : value
        )}`
    );
}

export function magnet(value: Fixture, address: string, route: Route): string {
    const topic = route === "btih" ? `btih:${value.hash_v1}` : `btmh:1220${value.hash}`;
    const extra = route === "dual" ? `&xt=urn:btih:${value.hash_v1}` : "";
    return `magnet:?xt=urn:${topic}${extra}&x.pe=${address}`;
}

export async function start(
    engine: Engine,
    value: Fixture,
    address: string,
    route: Route,
    output_path: string,
    automatic = false
): Promise<number> {
    const common = {
        output_path,
        seed_after_download: automatic ? {} : undefined,
        transport: "utp" as const,
    };
    return unwrap(
        await (route === "direct"
            ? engine.start_v2({ ...common, peer_address: address, torrent: value.torrent })
            : engine.start({ ...common, magnet: magnet(value, address, route) }))
    );
}

export async function exact(value: Fixture, output_path: string): Promise<void> {
    for (const name of names) {
        assert.deepEqual(
            await readFile(join(output_path, name)),
            await readFile(join(value.directory, "expected", name))
        );
    }
    await assert.rejects(readFile(join(output_path, ".pad")), { code: "ENOENT" });
}

export async function seed(engine: Engine, value: Fixture): Promise<number> {
    return unwrap(
        await engine.start_seed({
            announce_trackers: false,
            source_path: join(value.directory, "expected"),
            torrent: value.torrent,
            transport: "utp",
        })
    );
}
