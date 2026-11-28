import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import {
    closeSync,
    fsyncSync,
    mkdirSync,
    mkdtempSync,
    openSync,
    readFileSync,
    readSync,
    renameSync,
    rmSync,
    writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const [report_arg, variant, size_arg = "64"] = process.argv.slice(2);
const rounds = Number(process.env.BENCH_ROUNDS ?? 4);
const size_mib = Number(size_arg);
if (
    !report_arg ||
    !["v2", "hybrid"].includes(variant) ||
    !Number.isInteger(rounds) ||
    rounds < 1 ||
    rounds > 8 ||
    !Number.isInteger(size_mib) ||
    size_mib < 16 ||
    size_mib > 1024
) {
    throw new Error("Usage: RUNTIME bench/sdk/cached.mjs REPORT v2|hybrid [SIZE_MIB]");
}
for (const key of ["BENCH_SDK_MODULE", "BENCH_SDK_NATIVE", "BENCH_V2_FIXTURE"]) {
    if (!process.env[key]) throw new Error(`Missing frozen input: ${key}`);
}
const { create_engine } = await import(process.env.BENCH_SDK_MODULE);
const { build_fixture } = await import(process.env.BENCH_V2_FIXTURE);
const report_path = resolve(report_arg);
const workspace = mkdtempSync(join(tmpdir(), "zt-cached-bench-"));
const output_path = join(workspace, "complete");
const records = [];
const bytes_len = size_mib * 1048576;

function unwrap(result) {
    if (result.error !== null) throw new Error(result.error.code);
    return result.data;
}

function hash_file(path) {
    const file = openSync(path, "r");
    const bytes = Buffer.alloc(65536);
    const hash = createHash("sha256");
    try {
        for (;;) {
            const count = readSync(file, bytes);
            if (count === 0) return hash.digest("hex");
            hash.update(bytes.subarray(0, count));
        }
    } finally {
        closeSync(file);
    }
}

async function complete(engine, handle, started) {
    let observed_rss_bytes_max = process.memoryUsage().rss;
    while (performance.now() - started < 60000) {
        const snapshot = unwrap(await engine.snapshot(handle));
        observed_rss_bytes_max = Math.max(observed_rss_bytes_max, process.memoryUsage().rss);
        if (snapshot.state === "failed") throw new Error(snapshot.error.code);
        if (snapshot.state === "complete") {
            assert.equal(snapshot.verified_bytes, BigInt(bytes_len));
            assert.equal(snapshot.written_bytes, 0n);
            assert.equal(snapshot.tracker.announces, 0);
            assert.equal(snapshot.listening, false);
            if (snapshot.received_bytes !== null) assert.equal(snapshot.received_bytes, 0n);
            return observed_rss_bytes_max;
        }
        await new Promise((resolve) => setTimeout(resolve, 5));
    }
    throw new Error("Cached verification deadline exceeded");
}

async function trial(round, torrent, fixture) {
    const factory = performance.now();
    const engine = unwrap(await create_engine({ native_path: process.env.BENCH_SDK_NATIVE }));
    const factory_ms = performance.now() - factory;
    let handle;
    let exported;
    try {
        const cpu = process.cpuUsage();
        const started = performance.now();
        handle = unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btmh:1220${fixture.info_hash_sha256}`,
                torrent,
                output_path,
                resume_existing: true,
                timeout_ms: 60000,
            }),
        );
        const observed_rss_bytes_max = await complete(engine, handle, started);
        const elapsed_s = (performance.now() - started) / 1000;
        const used = process.cpuUsage(cpu);
        const export_start = performance.now();
        exported = unwrap(await engine.export_torrent(handle));
        const export_ms = performance.now() - export_start;
        const retained = Buffer.from(exported);
        assert.deepEqual(Buffer.from(unwrap(await engine.export_torrent(handle))), retained);
        assert.equal(unwrap(await engine.metadata(handle)).info_hash, fixture.info_hash_sha256);
        assert.equal(hash_file(join(output_path, "payload")), fixture.expected_sha256);
        records.push({
            round,
            warmup: round === 0 && rounds > 1,
            variant,
            runtime: process.versions.bun ? "bun-ffi" : "node-api",
            factory_ms,
            elapsed_s,
            cpu_s: (used.user + used.system) / 1e6,
            export_ms,
            observed_rss_bytes_max,
            verified_bytes: bytes_len,
            written_bytes: 0,
            sha256: fixture.expected_sha256,
            exported_sha256: createHash("sha256").update(exported).digest("hex"),
        });
        unwrap(await engine.remove(handle));
        handle = undefined;
        assert.deepEqual(Buffer.from(exported), retained);
    } finally {
        try {
            if (handle !== undefined) unwrap(await engine.remove(handle));
        } finally {
            unwrap(await engine.close());
        }
    }
    assert.equal(
        createHash("sha256").update(exported).digest("hex"),
        records.at(-1).exported_sha256,
    );
    return exported;
}

try {
    const fixture = build_fixture({ workspace, bytes_len, piece_len: 262144, variant });
    mkdirSync(output_path);
    renameSync(join(workspace, "source"), join(output_path, "payload"));
    const file = openSync(join(output_path, "payload"), "r+");
    try {
        fsyncSync(file);
    } finally {
        closeSync(file);
    }
    let torrent = new Uint8Array(readFileSync(join(workspace, "fixture.torrent")));
    for (let round = 0; round < rounds; round++) torrent = await trial(round, torrent, fixture);
} finally {
    writeFileSync(
        report_path,
        JSON.stringify(
            {
                variant,
                bytes_len,
                rounds,
                records,
                scope: "SDK complete-cache revalidation and export; warm cache; fresh engine per round",
                timing: "resume excludes factory, export and final SHA check; CPU includes SDK observer",
                network: "no peer, tracker or DHT configured; zero written/received bytes required",
                persistence:
                    "each round imports previous export; same runtime process, not process restart",
            },
            null,
            2,
        ) + "\n",
    );
    rmSync(workspace, { recursive: true, force: true });
}
