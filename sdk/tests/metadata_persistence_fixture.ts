import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { hash, info } from "./file_policy_fixture.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

export type Runtime = "bun" | "node";
export type Config = {
    addon: string;
    cli: string;
    runtime: Runtime;
    phase: "produce" | "offline" | "repair" | "static";
    transport: "tcp" | "utp";
    magnet: string;
    output: string;
    torrent: string;
    report: string;
    tracker?: string;
};
export type Report = { pid: number; bitmap: number; written: string; total: string };

export async function engine(runtime: Runtime, addon: string): Promise<Engine> {
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    return await plaintext(
        unwrap(
            await (runtime === "bun"
                ? binding.create_bun_engine(addon, { network_autostart: false })
                : binding.create_native_engine(addon, { network_autostart: false }))
        )
    );
}

export async function completed(api: Engine, handle: number) {
    return await until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => {
            assert.notEqual(
                value.state,
                "failed",
                value.error?.message ?? "PersistenceTransferFailed"
            );
            return value.state === "complete";
        }
    );
}

export function validate_export(bytes: Uint8Array, tracker?: string): void {
    assert(bytes.buffer instanceof ArrayBuffer);
    const view = Buffer.from(bytes);
    const offset = view.indexOf(info);
    assert(offset > 0, "RawInfoMissing");
    assert.equal(view.indexOf(info, offset + 1), -1);
    assert.deepEqual(
        createHash("sha1")
            .update(view.subarray(offset, offset + info.length))
            .digest(),
        hash
    );
    assert.equal(view[0], 100);
    assert.equal(view.at(-1), 101);
    if (tracker) {
        assert(view.includes(Buffer.from(tracker)), "TrackerMissingFromExport");
    }
}

export async function child(config: Config, config_path: string): Promise<Report> {
    await writeFile(config_path, JSON.stringify(config));
    const script = fileURLToPath(new URL("./metadata_persistence_worker.ts", import.meta.url));
    const process_child = new Process(process.execPath, [script, config_path]);
    try {
        assert.equal(await bounded(process_child.closed, 25_000), 0, process_child.errors);
        return JSON.parse(await readFile(config.report, "utf8")) as Report;
    } finally {
        await process_child.stop();
    }
}
