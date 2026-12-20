import assert from "node:assert/strict";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { finish, materialize, remote } from "./large_v2_remote.ts";
import { seed } from "./large_v2_seed.ts";
import { unwrap } from "./unwrap.ts";
import { stop } from "./v2_peer_fixture.ts";

async function run(engine: Engine, size: number, hybrid: boolean): Promise<void> {
    const peer = await remote(size, hybrid);
    try {
        await materialize(peer);
        await finish(peer);
        const timings = await seed(engine, peer);
        const route = hybrid ? "hybrid" : "pure";
        process.stdout.write(
            `large v2 seed ${size}MiB ${route}: ${JSON.stringify(timings)} passed\n`
        );
    } finally {
        await stop(peer);
    }
}
async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const route = process.argv.find((value) => value.startsWith("--case="))?.slice(7);
    assert(!route || route === "pure" || route === "hybrid");
    const size_option = process.argv.find((value) => value.startsWith("--size="))?.slice(7);
    assert(!size_option || ["4", "16", "64"].includes(size_option));
    const sizes = size_option ? [Number(size_option)] : [4, 16, 64];
    const addon = resolve(
        process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const size of sizes) {
            for (const hybrid of [false, true].filter(
                (value) => !route || value === (route === "hybrid")
            )) {
                await run(engine, size, hybrid);
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
