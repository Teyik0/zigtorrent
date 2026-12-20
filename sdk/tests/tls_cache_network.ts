import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { data, Origin } from "./auto_seed_fixture.ts";
import { fixture } from "./tls_profile_fixture.ts";
import { finish, type Tracker, tracker } from "./tls_profile_remote.ts";
import { unwrap } from "./unwrap.ts";
import { stop } from "./v2_peer_fixture.ts";

async function finished(engine: Engine, handle: number): Promise<TransferSnapshot> {
    for (const deadline = performance.now() + 10_000; performance.now() < deadline; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "TransferFailed");
        if (snapshot.state === "complete" && snapshot.tracker.phase === "stopped") {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("CachedTrustPeerValidationDeadline");
}

async function run(engine: Engine, mode: string, roots: Uint8Array): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-cache-peer-auth-"));
    const output = join(directory, "download");
    const origin = new Origin();
    let remote: Tracker | undefined;
    let handle: number | undefined;
    try {
        await origin.listen();
        const address = origin.server.address();
        assert(address && typeof address === "object");
        remote = await tracker("p256", mode, address.port, output);
        const identity = `magnet:?xt=urn:btih:${origin.hash.toString("hex")}`;
        handle = unwrap(
            await engine.start({
                magnet: `${identity}&tr=${encodeURIComponent(remote.url)}`,
                output_path: output,
                timeout_ms: 8000,
                tls_root_der: roots,
            })
        );
        const result = await finished(engine, handle);
        assert.equal(result.verified_bytes, 40001n);
        assert.equal(result.written_bytes, 40001n);
        assert.equal(result.tracker.announces, 1);
        assert(result.tracker.failures >= 1);
        const expected =
            mode === "bad_after_started"
                ? "CertificateSignatureInvalid"
                : "CertificateHostMismatch";
        assert.equal(result.tracker.error?.code, expected);
        const files = await Promise.all(
            ["a", "nested/b", "nested/c"].map((path) => readFile(join(output, path)))
        );
        assert.deepEqual(Buffer.concat(files), data);
        const stats = await finish(remote);
        assert.equal(stats.requests, 1);
        assert.equal(stats.secure, 1);
        assert.deepEqual(
            stats.entries.map((entry) => entry.event),
            ["started"]
        );
        console.log(
            `cached trust ${mode}: exact bytes, fresh peer rejection ${expected}, one HTTP request`
        );
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (remote) {
            await stop(remote);
        }
        await origin.close();
        await rm(directory, { force: true, recursive: true });
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const bundle = process.argv.find((arg) => arg.startsWith("--bundle="))?.slice(9);
    assert(bundle);
    const roots = Buffer.concat([await readFile(bundle), fixture("p256", "root.der")]);
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = unwrap(await create(addon));
    try {
        for (const mode of ["bad_after_started", "wrong_host_after_started"]) {
            await run(engine, mode, roots);
        }
    } finally {
        unwrap(await engine.close());
    }
}

await main();
