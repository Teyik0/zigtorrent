import assert from "node:assert/strict";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

function port_of(address: string | null): number {
    assert(address);
    return Number(address.slice(address.lastIndexOf(":") + 1));
}

async function shared(engine: Engine, listen_address: string, port: number): Promise<void> {
    const started = unwrap(await engine.dht_start({ bootstrap: "127.0.0.1:9", listen_address }));
    assert.equal(port_of(started.bound_address), port, listen_address);
    const snapshot = unwrap(await engine.dht_snapshot());
    assert.equal(snapshot.phase === "failed", false, listen_address);
    assert.equal(port_of(snapshot.bound_address), port, listen_address);
    unwrap(await engine.dht_stop());
}

async function scenario(engine: Engine, listen: string): Promise<void> {
    const listener = unwrap(await engine.listen_tcp({ listen_address: listen }));
    const port = port_of(listener.bound_address);
    assert(port > 0);
    await shared(engine, `0.0.0.0:${port}`, port);
    await shared(engine, "0.0.0.0:0", port);
    await shared(engine, `127.0.0.1:${port}`, port);
    unwrap(await engine.listen_tcp_stop());
    const alone = unwrap(
        await engine.dht_start({ bootstrap: "127.0.0.1:9", listen_address: "0.0.0.0:0" })
    );
    assert(port_of(alone.bound_address) > 0);
    unwrap(await engine.dht_stop());
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon, { network_autostart: false }));
    try {
        await scenario(engine, "0.0.0.0:0");
        await scenario(engine, "127.0.0.1:0");
    } finally {
        unwrap(await engine.close());
    }
    process.stdout.write(`SDK DHT listener sharing ${runtime}: wildcard and shared ports passed\n`);
}

await main();
