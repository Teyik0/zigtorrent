import assert from "node:assert/strict";
import { resolve } from "node:path";
import type { Engine } from "../src/types.ts";
import { torrent, until } from "./auto_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";

function argument(name: string): string {
    const value = process.argv.find((entry) => entry.startsWith(`--${name}=`));
    assert(value, name);
    return value.slice(name.length + 3);
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(resolve(argument("addon"))));
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            listen_address: argument("listen"),
            source_path: argument("source"),
            torrent,
        })
    );
    const ready = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => snapshot.listening
    );
    assert(ready.bound_address);
    const port = ready.bound_address.slice(ready.bound_address.lastIndexOf(":") + 1);
    process.stdout.write(`port ${port}\n`);
    const stop = Promise.withResolvers<void>();
    process.stdin.on("end", () => stop.resolve());
    process.stdin.on("close", () => stop.resolve());
    process.stdin.resume();
    await stop.promise;
    unwrap(await engine.close());
    process.exit(0);
}

await main();
