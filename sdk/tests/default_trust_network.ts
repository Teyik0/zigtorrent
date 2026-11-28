import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { rootCertificates } from "node:tls";
import type { NativeEngine } from "../src/native_trust.ts";
import type { TransferSnapshot } from "../src/types.ts";
import { data, Origin } from "./auto_seed_fixture.ts";
import { fixture } from "./tls_profile_fixture.ts";
import { unwrap } from "./unwrap.ts";

const hash_pattern = /^[0-9a-f]{64}$/u;
const public_base = "https://httpbingo.org/base64";

async function terminal(engine: NativeEngine, handle: number): Promise<TransferSnapshot> {
    for (const deadline = performance.now() + 30_000; performance.now() < deadline; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (snapshot.state === "complete" || snapshot.state === "failed") {
            return snapshot;
        }
        await delay(10);
    }
    throw new Error("DefaultTrustNetworkDeadline");
}

async function public_download(engine: NativeEngine, directory: string): Promise<void> {
    const origin = new Origin();
    let handle: number | undefined;
    try {
        await origin.listen();
        const address = origin.server.address();
        assert(address && typeof address === "object");
        const contact = Buffer.from([127, 0, 0, 1, 0, 0]);
        contact.writeUInt16BE(address.port, 4);
        const response = Buffer.concat([
            Buffer.from("d8:intervali60e5:peers6:"),
            contact,
            Buffer.from("e"),
        ]);
        const payload = encodeURIComponent(response.toString("base64"));
        const url = `${public_base}/${payload}?content-type=application%2Foctet-stream`;
        const identity = `magnet:?xt=urn:btih:${origin.hash.toString("hex")}`;
        const magnet = `${identity}&tr=${encodeURIComponent(url)}`;
        handle = unwrap(
            await engine.start({
                magnet,
                output_path: join(directory, "public"),
                source_timeout_ms: 15_000,
                timeout_ms: 30_000,
            })
        );
        const result = await terminal(engine, handle);
        console.log(
            "PublicDefaultTrustTerminal",
            JSON.stringify(result, (_key, value) =>
                typeof value === "bigint" ? String(value) : value
            )
        );
        assert.equal(result.state, "complete", result.error?.code ?? "PublicDefaultTrustFailed");
        assert.equal(result.verified_bytes, 40001n);
        assert.equal(result.written_bytes, 40001n);
        assert(result.tracker.announces >= 1);
        const files = await Promise.all(
            ["a", "nested/b", "nested/c"].map((path) => readFile(join(directory, "public", path)))
        );
        assert.deepEqual(Buffer.concat(files), data);
        assert.equal((await readFile(join(directory, "public", "empty"))).byteLength, 0);
        assert.equal(origin.metadata_count, 1);
        assert.equal(origin.data_count, 1);
        unwrap(await engine.remove(handle));
        handle = undefined;
        await public_rejection(engine, magnet, directory, origin);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await origin.close();
    }
}

async function public_rejection(
    engine: NativeEngine,
    magnet: string,
    directory: string,
    origin: Origin
): Promise<void> {
    let handle: number | undefined;
    try {
        const wrong = join(directory, "wrong-public-root");
        handle = unwrap(
            await engine.start({
                magnet,
                output_path: wrong,
                source_timeout_ms: 15_000,
                timeout_ms: 30_000,
                tls_root_der: new Uint8Array(fixture("p256", "root.der")),
            })
        );
        const rejected = await terminal(engine, handle);
        assert.equal(rejected.state, "failed");
        assert.equal(rejected.error?.code, "CertificateUntrusted");
        assert.equal(rejected.written_bytes, 0n);
        assert.equal(rejected.received_bytes, 0n);
        await assert.rejects(stat(wrong), { code: "ENOENT" });
        assert.equal(origin.metadata_count, 1);
        assert.equal(origin.data_count, 1);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const addon = resolve(
        process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
            new URL("../../zig-out/lib/zigtorrent.node", import.meta.url).pathname
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: NativeEngine = unwrap(await create(addon));
    const directory = await mkdtemp(join(tmpdir(), "zt-default-trust-"));
    try {
        const trust = engine.tls_trust;
        assert.equal(trust.source, "runtime-bundled");
        assert.equal(trust.certificate_count, rootCertificates.length);
        assert.equal(trust.admitted_count + trust.rejected.length, trust.certificate_count);
        assert(trust.admitted_count > 0);
        assert.match(trust.bundle_sha256, hash_pattern);
        for (const rejected of trust.rejected) {
            assert.match(rejected.sha256, hash_pattern);
            assert.equal(rejected.error, "UnsupportedCertificateAlgorithm");
        }
        console.log("NativeTlsTrust", JSON.stringify(trust));
        await public_download(engine, directory);
        console.log(
            `SDK default trust ${runtime}: public HTTPS exact bytes and private override passed`
        );
    } finally {
        unwrap(await engine.close());
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
