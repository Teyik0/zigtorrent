import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const torrent_path = process.argv.find((arg) => arg.startsWith("--torrent="))?.slice(10);
const source_path = process.argv.find((arg) => arg.startsWith("--source="))?.slice(9);
const seeds_count = Number(process.argv.find((arg) => arg.startsWith("--seeds="))?.slice(8) ?? "1");
const ports = (process.argv.find((arg) => arg.startsWith("--ports="))?.slice(8) ?? "")
    .split(",")
    .filter((port) => port.length > 0)
    .map(Number);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);

async function listening(engine: import("../src/index.ts").Engine, handle: number) {
    const deadline = Date.now() + 120_000;
    for (;;) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (snapshot.state === "failed") {
            throw new Error(`SeedFailed:${JSON.stringify(snapshot.error)}`);
        }
        if (
            snapshot.listening &&
            snapshot.bound_address !== null &&
            snapshot.mode === "seed" &&
            snapshot.verified_bytes === snapshot.total_bytes &&
            snapshot.total_bytes > 0n
        ) {
            return snapshot.bound_address;
        }
        if (Date.now() > deadline) {
            throw new Error("SeedListenTimeout");
        }
        await new Promise((done) => setTimeout(done, 50));
    }
}

async function run(): Promise<void> {
    if (torrent_path === undefined || source_path === undefined) {
        throw new Error("MissingSeedArguments");
    }
    const torrent = new Uint8Array(await readFile(torrent_path));
    const engine = unwrap(
        await module.create_engine({
            capacity: { active_transfers_max: 4, seed_peers_max: 16, transfers_max: 4 },
            native_path: addon,
            network_autostart: false,
        })
    );
    const addresses: string[] = [];
    for (let index = 0; index < seeds_count; index += 1) {
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                listen_address: `127.0.0.1:${ports[index] ?? 0}`,
                seed_mode: true,
                source_path,
                torrent,
            })
        );
        addresses.push(await listening(engine, handle));
    }
    process.stdout.write(`${JSON.stringify({ addresses })}\n`);
    await new Promise<void>((done) => {
        process.stdin.on("end", done);
        process.stdin.on("close", done);
        process.stdin.resume();
    });
    unwrap(await engine.close());
}

await run();
