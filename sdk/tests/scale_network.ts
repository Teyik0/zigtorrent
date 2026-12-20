import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const encoder = new TextEncoder();
const loaded = 40;
const active = 4;
const deadline_ms = 20_000;

function torrent(index: number): Uint8Array {
    const hash = createHash("sha1").update("abc").digest();
    const name = `t${String(index).padStart(4, "0")}`;
    const head = encoder.encode(
        `d4:infod6:lengthi3e4:name${name.length}:${name}12:piece lengthi16384e6:pieces20:`
    );
    const tail = encoder.encode("ee");
    const bytes = new Uint8Array(head.length + hash.length + tail.length);
    bytes.set(head);
    bytes.set(hash, head.length);
    bytes.set(tail, head.length + hash.length);
    return bytes;
}

async function states(engine: Engine, handles: readonly number[]): Promise<Map<string, number>> {
    const counts = new Map<string, number>();
    for (const handle of handles) {
        const snapshot = unwrap(await engine.snapshot(handle));
        counts.set(snapshot.state, (counts.get(snapshot.state) ?? 0) + 1);
    }
    return counts;
}

async function settle(engine: Engine, handles: readonly number[], running: number) {
    const started = Date.now();
    for (;;) {
        const counts = await states(engine, handles);
        assert.equal(counts.get("failed") ?? 0, 0);
        if ((counts.get("running") ?? 0) === running) {
            return counts;
        }
        assert(Date.now() - started < deadline_ms, JSON.stringify([...counts]));
        await delay(10);
    }
}

async function run(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-scale-${runtime}-`));
    const source_path = join(root, "a");
    await writeFile(source_path, "abc");
    const engine = unwrap(
        await module.create_engine({
            capacity: {
                active_transfers_max: active,
                files_capacity: 16,
                max_metadata_size: 65_536,
                seed_peers_max: 64,
                transfers_max: loaded,
            },
            native_path: addon,
            network_autostart: false,
        })
    );
    try {
        const handles: number[] = [];
        for (let index = 0; index < loaded; index += 1) {
            handles.push(
                unwrap(
                    await engine.start_seed({
                        announce_trackers: false,
                        source_path,
                        torrent: torrent(index),
                    })
                )
            );
        }
        assert.equal(new Set(handles).size, loaded);
        const counts = await settle(engine, handles, active);
        assert.equal(counts.get("paused"), loaded - active);
        const stats = unwrap(await engine.session_stats());
        assert.equal(stats["ses.num_queued_seeding_torrents"], BigInt(loaded - active));
        const running: number[] = [];
        for (const handle of handles) {
            if (unwrap(await engine.snapshot(handle)).state === "running") {
                running.push(handle);
            }
        }
        unwrap(await engine.pause(running[0] as number));
        await settle(engine, handles, active);
        assert.equal(unwrap(await engine.snapshot(running[0] as number)).state, "paused");
        const saved = unwrap(await engine.save_resume_data(handles[loaded - 1] as number));
        assert(saved.byteLength > 0);
        for (const handle of handles) {
            unwrap(await engine.remove(handle));
        }
        console.log(JSON.stringify({ active, loaded, phase: "complete", runtime }));
    } finally {
        unwrap(await engine.close());
        await rm(root, { force: true, recursive: true });
    }
}

await run();
