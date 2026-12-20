import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { until } from "./auto_seed_fixture.ts";
import { engine, type Runtime } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { type Fixture, names, type Route } from "./v2_file_policy_fixture.ts";
import { DataPeer } from "./v2_metadata_persistence_peer.ts";
import { bounded } from "./v2_peer_fixture.ts";
import type { Mode } from "./v2_pex_peer.ts";
import { Process } from "./v2_utp_fixture.ts";

export type Config = {
    addon: string;
    runtime: Runtime;
    hybrid: boolean;
    route: Exclude<Route, "direct">;
    transport: "tcp" | "utp";
    mode: Mode;
    repair: boolean;
    relay: string;
    direct?: string;
    torrent: string;
    output: string;
    report: string;
};
export type Report = {
    written: string;
    state: string;
    error: string | null;
    bound_address: string | null;
    listener_verified: boolean;
};

export async function contents(path: string, value: Fixture): Promise<void> {
    await mkdir(join(path, "nested"), { recursive: true });
    for (const [index, name] of names.entries()) {
        await writeFile(join(path, name), value.data[index] ?? Buffer.alloc(0));
    }
}

export async function prepare(config: Config, value: Fixture): Promise<void> {
    if (!config.repair) {
        return;
    }
    await mkdir(config.output, { recursive: true });
    await writeFile(join(config.output, "a"), value.data[0].subarray(0, 131_073));
}

export function topic(value: Fixture, route: Config["route"]): string {
    const sha1 = `xt=urn:btih:${value.hash_v1.toString("hex")}`;
    const sha256 = `xt=urn:btmh:1220${value.hash.toString("hex")}`;
    return `magnet:?${route === "btih" ? sha1 : sha256}${route === "dual" ? `&${sha1}` : ""}`;
}

export function private_hash(torrent: Buffer, info: Buffer): Buffer {
    const offset = torrent.indexOf(info.subarray(0, 64));
    assert(offset > 0);
    const source = Buffer.concat([info.subarray(0, -1), Buffer.from("7:privatei1ee")]);
    return createHash("sha256").update(source).digest().subarray(0, 20);
}

export async function child(config: Config, path: string): Promise<Report> {
    await writeFile(path, JSON.stringify(config));
    const worker = new Process(process.execPath, [
        fileURLToPath(new URL("./v2_pex_worker.ts", import.meta.url)),
        path,
    ]);
    try {
        const label = `${config.transport}/${config.hybrid}/${config.route}/${config.mode}`;
        assert.equal(await bounded(worker.closed, 15_000), 0, `${label}: ${worker.errors}`);
        return JSON.parse(await readFile(config.report, "utf8")) as Report;
    } finally {
        await worker.stop();
    }
}

export class Provider {
    readonly config: Config;
    readonly value: Fixture;
    readonly tcp: import("./v2_metadata_persistence_peer.ts").DataPeer;
    api: import("../src/types.ts").Engine | undefined;
    handle: number | undefined;
    address = "";

    constructor(config: Config, value: Fixture) {
        this.config = config;
        this.value = value;
        this.tcp = new DataPeer(value);
    }

    async listen(directory: string): Promise<void> {
        if (this.config.transport === "tcp") {
            await this.tcp.listen();
            this.address = this.tcp.address;
            return;
        }
        const source = join(directory, "provider");
        await contents(source, this.value);
        this.api = await engine(this.config.runtime, this.config.addon);
        this.handle = unwrap(
            await this.api.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                source_path: source,
                torrent: this.value.torrent,
                transport: "utp",
            })
        );
        const { handle, api } = this;
        const snapshot = await until(
            async () => unwrap(await api.snapshot(handle)),
            (value) => {
                assert.notEqual(value.state, "failed");
                return value.listening;
            }
        );
        assert(snapshot.bound_address);
        this.address = snapshot.bound_address;
    }

    async connection_count(): Promise<number> {
        if (this.config.transport === "tcp") {
            return this.tcp.connections;
        }
        if (!this.api || this.handle === undefined) {
            return 0;
        }
        return unwrap(await this.api.snapshot(this.handle)).connections_accepted;
    }

    async verify(positive: boolean): Promise<void> {
        const useful_bytes = this.config.repair ? 131_073 : 262_145;
        const expected = positive ? useful_bytes : 0;
        if (this.config.transport === "tcp") {
            this.tcp.healthy();
            assert.equal(this.tcp.connections, positive ? 1 : 0);
            assert.equal(
                this.tcp.requests.reduce((sum, request) => sum + request.length, 0),
                expected
            );
            if (positive) {
                assert.deepEqual(
                    new Set(this.tcp.requests.map((request) => request.piece)),
                    new Set(this.config.repair ? [1, 2] : [0, 1, 2])
                );
            }
            return;
        }
        assert(this.api && this.handle !== undefined);
        const snapshot = unwrap(await this.api.snapshot(this.handle));
        assert.equal(snapshot.connections_accepted, positive ? 1 : 0);
        assert.equal(snapshot.uploaded_bytes, BigInt(expected));
    }

    async close(): Promise<void> {
        try {
            if (this.api && this.handle !== undefined) {
                unwrap(await this.api.remove(this.handle));
            }
        } finally {
            try {
                if (this.api) {
                    unwrap(await this.api.close());
                }
            } finally {
                await this.tcp.close();
            }
        }
    }
}
