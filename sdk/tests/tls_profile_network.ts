import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { data, Origin } from "./auto_seed_fixture.ts";
import { settle_ms } from "./deadlines.ts";
import { plaintext } from "./plaintext_engine.ts";
import { fixture, names, verify_manifest } from "./tls_profile_fixture.ts";
import { finish, printed, type Tracker, tracker } from "./tls_profile_remote.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, stop } from "./v2_peer_fixture.ts";

const certificate_errors: Record<string, string> = {
    bad_certificate: "CertificateSignatureInvalid",
    bad_cv: "CertificateSignatureInvalid",
    wrong_host: "CertificateHostMismatch",
    wrong_root: "CertificateUntrusted",
};

function settled(snapshot: TransferSnapshot, mode: string): boolean {
    if (mode === "valid") {
        return snapshot.state === "failed" || snapshot.state === "complete";
    }
    assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
    assert.notEqual(snapshot.state, "complete");
    return snapshot.tracker.error?.code === certificate_errors[mode];
}

async function terminal(engine: Engine, handle: number, mode: string): Promise<TransferSnapshot> {
    for (const end = performance.now() + settle_ms; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (settled(snapshot, mode)) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("TlsProfileSnapshotDeadline");
}
async function files(output: string): Promise<void> {
    let offset = 0;
    for (const [path, length] of [
        ["a", 5000],
        ["nested/b", 7000],
        ["empty", 0],
        ["nested/c", 28_001],
    ] as const) {
        assert.deepEqual(
            await readFile(join(output, path)),
            data.subarray(offset, offset + length)
        );
        offset += length;
    }
    assert.equal(offset, data.length);
}
async function verify_result(
    result: TransferSnapshot,
    origin: Origin,
    output: string,
    mode: string
): Promise<void> {
    if (mode === "valid") {
        assert.equal(result.state, "complete", result.error?.code ?? "TlsProfileFailed");
        assert.equal(result.total_bytes, 40001n);
        assert.equal(result.received_bytes, 40001n);
        assert.equal(result.verified_bytes, 40001n);
        assert.equal(result.written_bytes, 40001n);
        await files(output);
        assert.equal(origin.metadata_count, 1);
        assert.equal(origin.data_count, 1);
    } else {
        assert.equal(result.state, "running");
        assert.equal(result.error, null);
        assert.equal(result.tracker.error?.code, certificate_errors[mode]);
        assert(result.tracker.failures >= 1);
        assert.equal(result.verified_bytes, 0n);
        assert.equal(result.written_bytes, 0n);
        assert.equal(result.tracker.announces, 0);
        await assert.rejects(stat(output), { code: "ENOENT" });
    }
}
function verify_stats(
    stats: Awaited<ReturnType<typeof finish>>,
    origin: Origin,
    mode: string
): void {
    if (mode === "valid") {
        assert.deepEqual(
            stats.entries.map((entry) => entry.event),
            ["started", "completed", "stopped"]
        );
        assert.equal(stats.requests, 3);
        assert.equal(stats.secure, 3);
        const identity = stats.entries[0]?.identity;
        assert(identity);
        for (const peer of origin.identities) {
            assert.equal(peer.toString("hex"), identity);
        }
    } else {
        assert.equal(stats.requests, 0);
        assert.equal(stats.secure, 0);
    }
    assert.equal(stats.mutations, mode === "bad_cv" ? 1 : 0);
}
async function run(engine: Engine, profile: string, mode: string): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-tls-sdk-"));
    const output = join(directory, "download");
    const origin = new Origin();
    let remote: Tracker | undefined;
    let handle: number | undefined;
    try {
        await bounded(origin.listen());
        const address = origin.server.address();
        assert(address !== null && typeof address === "object");
        remote = await tracker(
            profile,
            mode === "wrong_root" ? "valid" : mode,
            address.port,
            output
        );
        const unrelated = profile === "p256" ? "p384" : "p256";
        const root = mode === "wrong_root" ? unrelated : profile;
        const root_der = fixture(root, "root.der");
        const public_bundle = process.argv
            .find((value) => value.startsWith("--public-bundle="))
            ?.slice(16);
        let roots = root_der;
        if (public_bundle) {
            roots = Buffer.concat([await readFile(public_bundle), root_der]);
        } else if (process.argv.includes("--bundle")) {
            roots = Buffer.concat([fixture(unrelated, "root.der"), root_der]);
        }
        const magnet = `magnet:?xt=urn:btih:${origin.hash.toString("hex")}`;
        handle = unwrap(
            await engine.start({
                magnet: `${magnet}&tr=${encodeURIComponent(remote.url)}`,
                output_path: output,
                peer_timeout_ms: 3000,
                source_timeout_ms: 3000,
                timeout_ms: 8000,
                tls_root_der: process.argv.includes("--default-roots")
                    ? undefined
                    : new Uint8Array(roots),
            })
        );
        await verify_result(await terminal(engine, handle, mode), origin, output, mode);
        unwrap(await engine.remove(handle));
        handle = undefined;
        if (mode === "valid") {
            await printed(remote, "answered: stopped");
        }
        verify_stats(await finish(remote), origin, mode);
        process.stdout.write(`SDK TLS ${profile} ${mode}: passed\n`);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (remote) {
            await stop(remote);
        }
        await bounded(origin.close());
        await rm(directory, { force: true, recursive: true });
    }
}
async function main(): Promise<void> {
    verify_manifest();
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const profile = process.argv.find((value) => value.startsWith("--profile="))?.slice(10);
    assert(!profile || names.includes(profile));
    const selected = process.argv.find((value) => value.startsWith("--mode="))?.slice(7);
    const modes = ["valid", "wrong_root", "wrong_host", "bad_certificate", "bad_cv"];
    assert(!selected || modes.includes(selected));
    const addon = resolve(
        process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    );
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        for (const name of names.filter((value) => !profile || value === profile)) {
            for (const mode of modes.filter((value) => !selected || value === selected)) {
                await run(engine, name, mode);
            }
        }
    } finally {
        unwrap(await engine.close());
    }
}
await main();
