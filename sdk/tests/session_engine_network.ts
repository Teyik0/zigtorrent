import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { error_code_names } from "../src/error_codes.ts";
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
const seeds = 4;
const deadline_ms = 20_000;

function torrent(index: number): Uint8Array {
    const hash = createHash("sha1").update("abc").digest();
    const name = `s${String(index).padStart(4, "0")}`;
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

async function running(engine: Engine, handles: readonly number[]): Promise<number> {
    let count = 0;
    for (const handle of handles) {
        count += unwrap(await engine.snapshot(handle)).state === "running" ? 1 : 0;
    }
    return count;
}

async function seed_port(engine: Engine, handle: number): Promise<number> {
    const started = Date.now();
    for (;;) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed");
        const port = Number(snapshot.bound_address?.split(":").at(-1) ?? 0);
        if (snapshot.listening && port !== 0) {
            return port;
        }
        assert(Date.now() - started < deadline_ms, "SeedListenTimeout");
        await delay(5);
    }
}

function port_of(address: string | null): number {
    assert(address !== null);
    return Number(address.split(":").at(-1));
}

async function background_tick(engine: Engine, handles: readonly number[]): Promise<void> {
    unwrap(await engine.apply_settings({ active_limit: 2, active_seeds: 2 }));
    for (const handle of handles) {
        unwrap(await engine.set_auto_managed(handle, true));
    }
    assert.equal(await running(engine, handles), seeds);
    await delay(2500);
    assert.equal(await running(engine, handles), 2);
}

async function listener_changes(engine: Engine, handles: readonly number[]): Promise<number> {
    for (const handle of handles) {
        unwrap(await engine.set_auto_managed(handle, false));
        if (unwrap(await engine.snapshot(handle)).state === "paused") {
            unwrap(await engine.resume(handle));
        }
    }
    const first = port_of(
        unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" })).bound_address
    );
    for (const handle of handles) {
        assert.equal(await seed_port(engine, handle), first);
    }
    const second = unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
    const port = port_of(second.bound_address);
    assert.notEqual(port, first);
    for (const handle of handles) {
        assert.equal(await seed_port(engine, handle), port);
    }
    return port;
}

async function shared_dht(engine: Engine, port: number): Promise<void> {
    const dht = unwrap(
        await engine.dht_start({ bootstrap: "127.0.0.1:9", listen_address: `127.0.0.1:${port}` })
    );
    assert.equal(port_of(dht.bound_address), port);
    assert.equal(dht.phase, "listening");
    unwrap(await engine.dht_stop());
}

async function lsd_and_errors(engine: Engine): Promise<void> {
    unwrap(await engine.apply_settings({ enable_lsd: false }));
    const disabled = await engine.lsd_start();
    assert.equal(disabled.error?.code, "TransportDisabled");
    unwrap(await engine.apply_settings({ enable_lsd: true }));
    const lsd = unwrap(await engine.lsd_snapshot());
    assert.notEqual(lsd.phase, "stopped");
    assert(error_code_names().includes("TrackerBlocked"));
    assert(error_code_names().includes("SharedSocketUnavailable"));
}

async function run(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-session-${runtime}-`));
    const source_path = join(root, "a");
    await writeFile(source_path, "abc");
    const engine = unwrap(
        await module.create_engine({
            capacity: {
                active_transfers_max: seeds,
                files_capacity: 16,
                max_metadata_size: 65_536,
                seed_peers_max: 16,
                transfers_max: 8,
            },
            native_path: addon,
            network_autostart: false,
        })
    );
    try {
        const handles: number[] = [];
        for (let index = 0; index < seeds; index += 1) {
            const options = { announce_trackers: false, source_path, torrent: torrent(index) };
            handles.push(unwrap(await engine.start_seed(options)));
        }
        await background_tick(engine, handles);
        const port = await listener_changes(engine, handles);
        await shared_dht(engine, port);
        await lsd_and_errors(engine);
        unwrap(await engine.listen_tcp_stop());
        for (const handle of handles) {
            assert.notEqual(await seed_port(engine, handle), port);
        }
        console.log(JSON.stringify({ phase: "complete", runtime, seeds }));
    } finally {
        unwrap(await engine.close());
        await rm(root, { force: true, recursive: true });
    }
}

await run();
