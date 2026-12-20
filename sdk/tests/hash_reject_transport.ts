import assert from "node:assert/strict";
import { readFile, rm } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { HashRejectPeer } from "./hash_reject_peer.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { exact, fixture, magnet, observe, type Route } from "./v2_utp_fixture.ts";

type Case = Readonly<{ hybrid: boolean; ipv6: boolean; route: Route; explicit: boolean }>;

async function run(engine: Engine, options: Case): Promise<void> {
    const value = await fixture(options.hybrid);
    const peer = new HashRejectPeer(await readFile(join(value.directory, "expected.info")));
    let source: number | undefined;
    let handle: number | undefined;
    let passed = false;
    try {
        await peer.listen(options.ipv6);
        source = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                listen_address: peer.address,
                source_path: join(value.directory, "expected"),
                torrent: value.torrent,
                transport: "utp",
            })
        );
        await observe(engine, source, (snapshot) => snapshot.listening);
        const output_path = join(value.directory, "download");
        const admitted = unwrap(
            await engine.start({
                magnet: magnet(value, peer.address, options.route),
                output_path,
                timeout_ms: options.explicit ? 3000 : 12_000,
                transport: options.explicit ? "tcp" : "auto",
            })
        );
        handle = admitted;
        if (options.explicit) {
            const state = await until(
                async () => unwrap(await engine.snapshot(admitted)),
                (snapshot) => snapshot.state === "failed"
            );
            assert.equal(state.error?.code, "HashRequestRejected");
            assert.equal(state.written_bytes, 0n);
        } else {
            const state = await observe(
                engine,
                handle,
                (snapshot) => snapshot.state === "complete"
            );
            assert.equal(state.verified_bytes, state.total_bytes);
            assert.equal(state.written_bytes, state.total_bytes);
            await exact(value, output_path);
        }
        assert(peer.metadata > 0);
        assert(peer.rejections > 0);
        console.log(
            "HashRejectTransport",
            JSON.stringify({ ...options, rejections: peer.rejections })
        );
        passed = true;
    } catch (error) {
        console.error("HashRejectTransportFailure", {
            directory: value.directory,
            options,
            receiver: handle === undefined ? null : await engine.snapshot(handle),
            rejections: peer.rejections,
            source: source === undefined ? null : await engine.snapshot(source),
        });
        throw error;
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (source !== undefined) {
            unwrap(await engine.remove(source));
        }
        await peer.close();
        if (passed) {
            await rm(value.directory, { force: true, recursive: true });
        }
    }
}

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const engine = await plaintext(
    unwrap(await module.create_engine({ native_path: addon, network_autostart: false }))
);
try {
    for (const ipv6 of [false, true]) {
        for (const hybrid of [false, true]) {
            const routes: Route[] = hybrid ? ["btmh", "dual", "btih"] : ["btmh"];
            for (const route of routes) {
                await run(engine, { explicit: false, hybrid, ipv6, route });
            }
        }
        await run(engine, { explicit: true, hybrid: false, ipv6, route: "btmh" });
    }
} finally {
    unwrap(await engine.close());
}
