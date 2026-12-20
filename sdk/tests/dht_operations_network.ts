import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const listening_pattern = /listening: (?<address>127\.0\.0\.1:\d+)/u;

function node(binary: string, bootstrap?: string): Promise<[ChildProcess, string]> {
    const args = ["dht-serve", "127.0.0.1:0", "40000"];
    if (bootstrap) {
        args.push(bootstrap);
    }
    const child = spawn(binary, args, { stdio: ["ignore", "pipe", "inherit"] });
    return new Promise((done, reject) => {
        let output = "";
        child.once("error", reject);
        child.stdout?.on("data", (chunk: Buffer) => {
            output += chunk.toString();
            const match = listening_pattern.exec(output);
            const address = match?.groups?.address;
            if (address !== undefined) {
                done([child, address]);
            }
        });
    });
}

async function eventually<T>(operation: () => Promise<{ data: T | null; error: unknown }>) {
    let last: unknown = null;
    for (let attempt = 0; attempt < 40; attempt += 1) {
        const result = await operation();
        if (result.error === null) {
            return result.data as T;
        }
        last = result.error;
        await delay(100);
    }
    throw new Error(`DhtOperationDidNotConverge: ${JSON.stringify(last)}`);
}

async function exercise_publish(
    engine: Engine,
    options: Readonly<{ query_timeout_ms: number; timeout_ms: number }>
): Promise<void> {
    const seed = new Uint8Array(32).fill(0x4d);
    const salt = new TextEncoder().encode("owned");
    const republished: bigint[] = [];
    const publisher = await eventually(() =>
        engine.publish_mutable_torrent({
            ...options,
            info_hash: "41".repeat(20),
            interval_ms: 1000,
            on_publish: (publication) => republished.push(publication.seq),
            salt,
            seed,
        })
    );
    assert.equal(publisher.current().seq, 1n);
    assert(publisher.current().put.acknowledged >= 1);
    assert(publisher.uri.endsWith("&s=6f776e6564"));
    const updated = unwrap(await publisher.update("42".repeat(20)));
    assert.equal(updated.seq, 2n);
    const resolved = unwrap(
        await engine.dht_resolve_mutable_torrent({ ...options, uri: publisher.uri })
    );
    assert.equal(resolved.info_hash, "42".repeat(20));
    assert.equal(resolved.seq, 2n);
    const stale = await engine.dht_publish_mutable_torrent({
        ...options,
        cas: 1n,
        info_hash: "43".repeat(20),
        salt,
        seed,
        seq: 3n,
    });
    assert.equal(stale.error?.code, "DhtItemCasMismatch");
    await delay(1600);
    publisher.stop();
    assert(republished.length >= 2, `republished ${republished.length}`);
    assert.equal(republished.at(-1), 2n);
}

async function exercise(engine: Engine, bootstrap: string): Promise<void> {
    unwrap(await engine.dht_start({ bootstrap, listen_address: "127.0.0.1:0" }));
    const value = new TextEncoder().encode("12:Hello World!");
    const target = createHash("sha1").update(value).digest("hex");
    const options = { query_timeout_ms: 500, timeout_ms: 4000 };
    const stored = await eventually(() => engine.dht_put_item({ ...options, value }));
    assert(stored.acknowledged >= 1);
    assert.equal(stored.failure_code, null);
    const found = await eventually(() => engine.dht_get_item({ ...options, target }));
    assert.deepEqual(found.value, value);
    assert.equal(found.seq, null);
    assert.equal(found.key, null);
    const missing = await engine.dht_get_item({ ...options, target: "00".repeat(20) });
    assert.equal(missing.error?.code, "DhtItemNotFound");
    const scrape = await engine.dht_scrape({ ...options, info_hash: target });
    assert(scrape.error === null || scrape.error.code === "DhtScrapeUnavailable");
    const samples = await engine.dht_sample_infohashes({ ...options, reset: true, target });
    assert(samples.error === null || samples.error.code === "Timeout", samples.error?.code ?? "");
    const invalid = await engine.dht_get_item({ target: "zz" });
    assert.equal(invalid.error?.code, "InvalidDhtOperation");
    const [first, second] = await Promise.all([
        engine.dht_get_item({ ...options, target }),
        engine.dht_get_item({ ...options, target }),
    ]);
    assert.deepEqual(first.data?.value, value);
    assert.deepEqual(second.data?.value, value);
    await exercise_publish(engine, options);
    unwrap(await engine.dht_stop());
    const stopped = await engine.dht_get_item({ ...options, target });
    assert.equal(stopped.error?.code, "DhtListenerNotListening");
}

async function main(): Promise<void> {
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binary = resolve(
        process.argv.find((arg) => arg.startsWith("--cli="))?.slice(6) ??
            fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
    );
    const binding = await import("../src/bun/index.ts");
    const [root, root_address] = await node(binary);
    const [peer] = await node(binary, root_address);
    const engine: Engine = unwrap(
        await binding.create_bun_engine(addon, { network_autostart: false })
    );
    try {
        await exercise(engine, root_address);
    } finally {
        unwrap(await engine.close());
        root.kill();
        peer.kill();
    }
    assert.equal(
        (await engine.dht_scrape({ info_hash: "00".repeat(20) })).error?.code,
        "EngineClosed"
    );
    process.stdout.write("bun Engine DHT get/put/scrape/sample operations: passed\n");
}

const watchdog = setTimeout(() => {
    process.stderr.write("EngineDhtOperationsDeadlineExceeded\n");
    process.exit(1);
}, 60_000);
try {
    await main();
} finally {
    clearTimeout(watchdog);
}
