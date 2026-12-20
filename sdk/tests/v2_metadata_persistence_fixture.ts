import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import type { Runtime } from "./metadata_persistence_fixture.ts";
import { type Fixture, fixture, type Route } from "./v2_file_policy_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

export type Config = {
    runtime: Runtime;
    addon: string;
    hybrid: boolean;
    route: Exclude<Route, "direct">;
    transport: "tcp" | "utp";
    dynamic: boolean;
    phase: "produce" | "offline" | "repair" | "activate" | "standalone";
    magnet: string;
    torrent: string;
    output: string;
    report: string;
    dht_bootstrap?: string;
    incoming?: boolean;
    tracker?: string;
};
export type Report = { pid: number; bitmap: number; written: string; info_hash: string };

export function topic(value: Fixture, route: Config["route"]): string {
    const sha1 = `xt=urn:btih:${value.hash_v1.toString("hex")}`;
    const sha256 = `xt=urn:btmh:1220${value.hash.toString("hex")}`;
    return `magnet:?${route === "btih" ? sha1 : sha256}${route === "dual" ? `&${sha1}` : ""}`;
}

export function namespace(value: Fixture, route: Config["route"]): Buffer {
    return route === "btih" ? value.hash_v1 : value.hash.subarray(0, 20);
}

export function validate_export(bytes: Uint8Array, config: Config): void {
    assert(bytes.buffer instanceof ArrayBuffer);
    const value = fixture(config.hybrid);
    const exported = Buffer.from(bytes);
    const offset = exported.indexOf(value.info);
    assert(offset > 0);
    assert.equal(exported.indexOf(value.info, offset + 1), -1);
    const raw = exported.subarray(offset, offset + value.info.length);
    assert.deepEqual(createHash("sha256").update(raw).digest(), value.hash);
    assert.deepEqual(createHash("sha1").update(raw).digest(), value.hash_v1);
    assert(exported.includes(Buffer.from("12:piece layersd")));
    if (config.tracker) {
        assert(exported.includes(Buffer.from(config.tracker)));
    }
    for (const index of [0, 1]) {
        const tree = value.trees[index];
        assert(tree);
        const entry = Buffer.concat([
            Buffer.from("32:"),
            tree.root,
            Buffer.from("96:"),
            tree.nodes.subarray(4 * 32, 7 * 32),
        ]);
        assert(exported.includes(entry));
    }
}

export async function child(config: Config, path: string): Promise<Report> {
    await writeFile(path, JSON.stringify(config));
    const script = fileURLToPath(new URL("./v2_metadata_persistence_worker.ts", import.meta.url));
    const worker = new Process(process.execPath, [script, path]);
    try {
        const label = `${config.phase}/${config.hybrid ? "hybrid" : "v2"}/${config.route}`;
        assert.equal(await bounded(worker.closed, 25_000), 0, `${label}: ${worker.errors}`);
        return JSON.parse(await readFile(config.report, "utf8")) as Report;
    } finally {
        await worker.stop();
    }
}
