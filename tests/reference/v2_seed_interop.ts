import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import type { Engine } from "../../sdk/src/types.ts";

function named(name: string): string | undefined {
    const prefix = `--${name}=`;
    return process.argv.find((value) => value.startsWith(prefix))?.slice(prefix.length);
}
const positional = process.argv.slice(2).filter((value) => !value.startsWith("--"));
const [reference, executable, addon] = [named("reference") ?? positional[0],
    named("cli") ?? positional[1], named("addon") ?? positional[2]]
    .map((path) => path === undefined ? undefined : resolve(path));
assert(reference && executable && addon, "Expected reference, CLI and addon paths");
const bun = process.versions.bun !== undefined;
const binding = await import(bun ? "../../sdk/src/bun/index.ts" : "../../sdk/dist/node.js");

async function create_engine() {
    const options = { network_autostart: false };
    return (bun ? binding.create_bun_engine(addon!, options)
        : binding.create_native_engine(addon!, options)) as Promise<
        { error: unknown; data: Engine | null }>;
}
const v1 = process.argv.includes("--hybrid-v1");
const btih = process.argv.includes("--hybrid-btih");
const trace = process.argv.includes("--trace");
const selected = process.argv.includes("--selected");
assert(!(selected && v1), "Selected reference uses a magnet rather than the strict-v1 relay");
const hybrid = process.argv.includes("--hybrid") || v1 || btih || selected;
const fixture_name = hybrid ? "hybrid_peer.ts" : "v2_peer.ts";
const fixture = new URL(`../../sdk/tests/${fixture_name}`, import.meta.url).pathname;
const metainfo_name = hybrid ? "hybrid.torrent" : "v2.torrent";
const directory = await mkdtemp(join(tmpdir(), "zt-v2-seed-reference-"));
const records: unknown[] = [];

async function bounded<T>(operation: Promise<T>, timeout_ms = 18000): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([operation, new Promise<never>((_resolve, reject) => {
            timer = setTimeout(() => reject(new Error("ReferenceDeadline")), timeout_ms);
        })]);
    } finally {
        clearTimeout(timer);
    }
}

function launch(args: string[], cwd: string, control = false) {
    const child = spawn(args[0]!, args.slice(1), {
        cwd, stdio: [control ? "pipe" : "ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    const ready = new Promise<string>((resolve, reject) => {
        child.once("error", reject);
        child.once("exit", () => reject(new Error(`ExitedBeforeReady:${stderr}`)));
        child.stdout.on("data", (bytes: Buffer) => {
            stdout += bytes.toString();
            assert(stdout.length <= 131072);
            const match = /listening: (127\.0\.0\.1:\d+)/u.exec(stdout);
            if (match?.[1]) resolve(match[1]);
        });
    });
    ready.catch(() => undefined);
    child.stderr.on("data", (bytes: Buffer) => {
        stderr += bytes.toString();
        assert(stderr.length <= 131072);
    });
    const closed = new Promise<number | null>((resolve, reject) => {
        child.once("error", reject);
        child.once("close", resolve);
    });
    return { child, ready, closed, output: () => ({ stdout, stderr }) };
}

async function stop(value: ReturnType<typeof launch>): Promise<void> {
    if (value.child.exitCode === null && value.child.signalCode === null) {
        value.child.kill("SIGKILL");
    }
    await bounded(value.closed, 2000);
}

async function run(args: string[], cwd: string) {
    const child = launch(args, cwd);
    try {
        const code = await bounded(child.closed);
        assert.equal(code, 0, JSON.stringify(child.output()));
        return child.output();
    } finally {
        await stop(child);
    }
}

async function download(address: string, path: string, target: string) {
    const command = v1 || btih ? "download-hybrid-v1" : hybrid ? "download-hybrid" : "download";
    const result = await run([reference!, command, join(path, metainfo_name),
        join(path, target), address.slice(address.lastIndexOf(":") + 1)], path);
    for (const file of ["a", "nested/c", "nested/empty"]) {
        assert.deepEqual(await readFile(join(path, target, hybrid ? "hybrid" : "v2", file)),
            await readFile(join(path, "expected", file)));
    }
    return result;
}

async function sdk_seed(path: string) {
    const created = await create_engine();
    assert.equal(created.error, null);
    assert(created.data);
    const engine = created.data;
    try {
        const started = await engine.start_seed({ torrent: new Uint8Array(
            await readFile(join(path, metainfo_name))), source_path: join(path, "expected"),
            announce_trackers: false, peer_timeout_ms: 15000 });
        assert.equal(started.error, null);
        assert(started.data !== null);
        const handle = started.data;
        for (const deadline = Date.now() + 5000; Date.now() < deadline;) {
            const snapshot = await engine.snapshot(handle);
            assert.equal(snapshot.error, null);
            assert(snapshot.data);
            assert.notEqual(snapshot.data.state, "failed");
            if (snapshot.data.bound_address) {
                const result = await download(snapshot.data.bound_address, path, "sdk-output");
                const final = await engine.snapshot(handle);
                assert.equal(final.error, null);
                return { result, uploaded_bytes: String(final.data?.uploaded_bytes) };
            }
            await new Promise((resolve) => setTimeout(resolve, 5));
        }
        throw new Error("SeedListenDeadline");
    } finally {
        assert.equal((await engine.close()).error, null);
    }
}

async function sdk_download(path: string, options: { uri?: string; address?: string }) {
    const created = await create_engine();
    assert.equal(created.error, null);
    assert(created.data);
    const engine = created.data;
    try {
        const output_path = join(path, "sdk-download");
        const started = options.address
            ? await engine.start_v2({ torrent: new Uint8Array(
                await readFile(join(path, metainfo_name))), peer_address: options.address,
                output_path, timeout_ms: 10000 })
            : await engine.start({ magnet: options.uri!, output_path, timeout_ms: 10000 });
        assert.equal(started.error, null);
        assert(started.data !== null);
        for (const deadline = Date.now() + 12000; Date.now() < deadline;) {
            const snapshot = await engine.snapshot(started.data);
            assert.equal(snapshot.error, null);
            assert(snapshot.data);
            assert.notEqual(snapshot.data.state, "failed", snapshot.data.error?.message);
            if (snapshot.data.state === "complete") {
                await verified_download(path, "sdk-download");
                if (selected) assert.equal(snapshot.data.verified_bytes, 40001n);
                const metadata = await engine.metadata(started.data);
                assert.equal(metadata.error, null);
                assert(metadata.data?.meta_version === 2 && metadata.data.hybrid);
                assert.equal(metadata.data.info_hash_v1,
                    await readFile(join(path, "v1.hash"), "utf8"));
                assert.equal(metadata.data.info_hash,
                    await readFile(join(path, "v2.hash"), "utf8"));
                return { verified_bytes: String(snapshot.data.verified_bytes),
                    received_bytes: String(snapshot.data.received_bytes),
                    info_hash_v1: metadata.data.info_hash_v1, info_hash: metadata.data.info_hash };
            }
            await new Promise((resolve) => setTimeout(resolve, 5));
        }
        throw new Error("SdkDownloadDeadline");
    } finally {
        assert.equal((await engine.close()).error, null);
    }
}

async function verified_download(path: string, output: string): Promise<void> {
    const files = selected ? ["nested/c"] : ["a", "nested/c", "nested/empty"];
    for (const file of files) {
        assert.deepEqual(await readFile(join(path, output, file)),
            await readFile(join(path, "expected", file)));
    }
    if (selected) {
        for (const file of ["a", "nested/empty", ".zigtorrent.parts"]) {
            await assert.rejects(stat(join(path, output, file)), { code: "ENOENT" });
        }
    }
}

async function reference_seed(path: string) {
    const server = launch([reference!, "hybrid", join(path, metainfo_name),
        join(path, "expected")], path, true);
    let proxy: ReturnType<typeof launch> | undefined;
    try {
        let address = await bounded(server.ready, 5000);
        const first = await readFile(join(path, "v1.hash"), "utf8");
        const second = await readFile(join(path, "v2.hash"), "utf8");
        if (v1 || trace) {
            proxy = launch(["node", new URL("./v1_only_proxy.ts", import.meta.url).pathname,
                address, first, ...(trace ? [second.slice(0, 40)] : [])], path, true);
            address = await bounded(proxy.ready, 5000);
        }
        const topic = btih ? `xt=urn:btih:${first}`
            : `xt=urn:btmh:1220${second}&xt=urn:btih:${first}`;
        const uri = `magnet:?${topic}&x.pe=${address}${selected ? "&so=2" : ""}`;
        const cli = await run(v1
            ? [executable!, "fetch-v2", join(path, metainfo_name), address,
                join(path, "zig-download"), "10000"]
            : [executable!, btih ? "magnet" : "magnet-v2", uri,
                join(path, "zig-download"), "10000"], path);
        await verified_download(path, "zig-download");
        const sdk = await sdk_download(path, v1 ? { address } : { uri });
        let proxy_report;
        if (proxy) {
            proxy.child.stdin?.end("stop\n");
            assert.equal(await bounded(proxy.closed, 3000), 0, proxy.output().stderr);
            const line = proxy.output().stdout.trim().split("\n").at(-1);
            assert(line);
            proxy_report = JSON.parse(line);
            if (!trace) {
                assert.deepEqual(proxy_report, { accepted_v1: 2, refused_other: 4,
                    refused_encrypted: 2, attempts: 6 });
            }
        }
        server.child.stdin?.end("stop\n");
        assert.equal(await bounded(server.closed, 5000), 0, server.output().stderr);
        return { cli, sdk, proxy: proxy_report, reference: server.output() };
    } catch (error) {
        if (proxy) {
            proxy.child.stdin?.end("stop\n");
            await bounded(proxy.closed, 3000);
        }
        throw new Error(JSON.stringify({ proxy: proxy?.output(), reference: server.output() }),
            { cause: error });
    } finally {
        if (proxy) await stop(proxy);
        await stop(server);
    }
}

async function dataset(path: string) {
    const result = [];
    for (const file of [metainfo_name, "expected.info", "expected/a",
        "expected/nested/c", "expected/nested/empty"]) {
        const bytes = await readFile(join(path, file));
        result.push({ file, bytes: bytes.length,
            sha256: createHash("sha256").update(bytes).digest("hex"),
            ...(file === "expected.info" ? {
                sha1: createHash("sha1").update(bytes).digest("hex"),
            } : {}),
        });
    }
    return result;
}

for (const mode of hybrid ? ["fixture"] : ["fixture", "pipeline"]) {
    const path = await mkdtemp(join(directory, `${mode}-`));
    const generator = launch(["node", fixture, mode], path);
    try {
        if (mode === "pipeline") await bounded(generator.ready, 5000);
        else assert.equal(await bounded(generator.closed, 5000), 0, generator.output().stderr);
    } finally {
        await stop(generator);
    }
    const server = launch([executable, "seed-v2", join(path, metainfo_name),
        "127.0.0.1:0", join(path, "expected"), "15000", "1"], path);
    let cli;
    try {
        cli = await download(await bounded(server.ready, 5000), path, "cli-output");
        assert.equal(await bounded(server.closed, 3000), 0, server.output().stderr);
    } catch (error) {
        throw new Error(JSON.stringify({ directory, server: server.output() }), { cause: error });
    } finally {
        await stop(server);
    }
    records.push({ mode, path, dataset: await dataset(path), cli, sdk: await sdk_seed(path),
        ...(hybrid ? { from_reference: await reference_seed(path) } : {}),
    });
}
const artifacts = await Promise.all([reference, executable, addon, fixture,
    new URL("./v2_libtorrent.cc", import.meta.url).pathname,
    ...(hybrid ? [new URL("../../sdk/tests/hybrid_fixture.ts", import.meta.url).pathname] : []),
    ...(v1 ? [new URL("./v1_only_proxy.ts", import.meta.url).pathname] : []),
    new URL(import.meta.url).pathname].map(async (path) => ({
    path, sha256: createHash("sha256").update(await readFile(path!)).digest("hex"),
})));
console.log(JSON.stringify({ directory, hybrid, v1, btih, selected, records, artifacts }, null, 2));
