import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { type Format, payload } from "./live_peer_fixture.ts";
import { completed, engine } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

type Options = {
    format: Format;
    transport: "tcp" | "utp";
    cached: boolean;
    imported_magnet?: boolean;
};
type Payload = Awaited<ReturnType<typeof payload>>;

async function receiver(api: Engine, value: Payload, path: string, options: Options) {
    const base = {
        keep_discovering: true,
        output_path: path,
        peer_timeout_ms: 1000,
        source_timeout_ms: 1000,
        timeout_ms: 10_000,
        transport: options.transport,
    };
    if (options.cached && options.format !== "v1" && !options.imported_magnet) {
        return unwrap(
            await api.start_v2({ ...base, peer_address: "127.0.0.1:1", torrent: value.torrent })
        );
    }
    return unwrap(
        await api.start({
            ...base,
            magnet: `magnet:?${value.topic}`,
            ...(options.cached ? { torrent: value.torrent } : {}),
        })
    );
}

async function scenario(api: Engine, base: string, options: Options) {
    const label = `${options.transport}-${options.format}-${options.cached}${options.imported_magnet ? "-magnet-import" : ""}`;
    const directory = join(base, label);
    await mkdir(directory);
    const value = await payload(directory, options.format);
    const path = join(directory, "output");
    let source: number | undefined;
    let target: number | undefined;
    try {
        source = unwrap(
            await api.start_seed({
                announce_trackers: false,
                source_path: value.source_path,
                torrent: value.torrent,
                transport: options.transport,
            })
        );
        const source_handle = source;
        const ready = await until(
            async () => unwrap(await api.snapshot(source_handle)),
            (s) => s.listening
        );
        assert(ready.bound_address);
        target = await receiver(api, value, path, options);
        await sleep(75);
        assert.equal(unwrap(await api.snapshot(target)).state, "running");
        assert.equal(unwrap(await api.pause(target)).state, "paused");
        assert.equal(unwrap(await api.resume(target)).state, "running");
        await sleep(75);
        assert.equal(unwrap(await api.snapshot(target)).state, "running");
        unwrap(await api.connect_peer(target, ready.bound_address));
        const done = await completed(api, target);
        const length = value.data.reduce((sum, bytes) => sum + bytes.length, 0);
        assert.equal(done.written_bytes, BigInt(length));
        assert.equal(done.verified_bytes, BigInt(length));
        for (const [index, file] of value.paths.entries()) {
            assert.deepEqual(await readFile(file ? join(path, file) : path), value.data[index]);
        }
        unwrap(await api.remove(target));
        target = undefined;
        unwrap(await api.remove(source));
        source = undefined;
        console.log(`SDK pending discovery ${label}: exact transfer after pause/resume passed`);
    } finally {
        if (target !== undefined) {
            await api.remove(target);
        }
        if (source !== undefined) {
            await api.remove(source);
        }
    }
}

async function expiry(api: Engine, directory: string) {
    const path = join(directory, "expiry");
    const handle = unwrap(
        await api.start({
            keep_discovering: true,
            magnet: `magnet:?xt=urn:btmh:1220${"11".repeat(32)}`,
            output_path: path,
            timeout_ms: 120,
        })
    );
    try {
        const failed = await until(
            async () => unwrap(await api.snapshot(handle)),
            (s) => s.state === "failed"
        );
        assert.equal(failed.error?.code, "Timeout");
        await assert.rejects(stat(path), { code: "ENOENT" });
    } finally {
        unwrap(await api.remove(handle));
    }
    console.log("SDK pending discovery: absolute expiry without metadata or output passed");
}

async function reference_scenario(api: Engine, directory: string, binary: string) {
    const base = join(directory, "cpp-utp");
    await mkdir(base);
    const value = await payload(base, "v1");
    await writeFile(join(base, "x"), value.data[0] ?? Buffer.alloc(0));
    const torrent = join(base, "source.torrent");
    await writeFile(torrent, value.torrent);
    const source = new Process(binary, ["seed", torrent, base]);
    let handle: number | undefined;
    const timer = setTimeout(() => source.child.kill("SIGKILL"), 15_000);
    try {
        const address = await source.address();
        handle = unwrap(
            await api.start({
                keep_discovering: true,
                magnet: `magnet:?${value.topic}`,
                output_path: join(base, "output"),
                timeout_ms: 10_000,
                transport: "utp",
            })
        );
        await sleep(75);
        assert.equal(unwrap(await api.snapshot(handle)).state, "running");
        unwrap(await api.connect_peer(handle, address));
        await completed(api, handle);
        assert.deepEqual(await readFile(join(base, "output")), value.data[0]);
        assert(source.child.stdin);
        source.child.stdin.end("stop\n");
        assert.equal(await bounded(source.closed, 3000), 0, source.errors);
        const line = source.errors.trimEnd().split("\n").at(-1);
        assert(line);
        const stats = JSON.parse(line) as { utp_only: boolean; incoming_utp: boolean };
        assert.equal(stats.utp_only, true);
        assert.equal(stats.incoming_utp, true);
        console.log(`SDK pending independent C++ libtorrent/uTP: ${line} passed`);
    } finally {
        clearTimeout(timer);
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        source.child.kill("SIGKILL");
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const api = await engine(runtime, addon);
const directory = await mkdtemp(join(tmpdir(), "zt-pending-discovery-"));
try {
    if (!process.argv.includes("--only-imported")) {
        for (const transport of ["tcp", "utp"] as const) {
            for (const format of ["v1", "v2", "hybrid"] as const) {
                for (const cached of [false, true]) {
                    await scenario(api, directory, { cached, format, transport });
                }
            }
        }
        await expiry(api, directory);
        const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
        if (reference) {
            await reference_scenario(api, directory, resolve(reference));
        }
    }
    for (const transport of ["tcp", "utp"] as const) {
        for (const format of ["v2", "hybrid"] as const) {
            await scenario(api, directory, {
                cached: true,
                format,
                imported_magnet: true,
                transport,
            });
        }
    }
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
