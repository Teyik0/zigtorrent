import assert from "node:assert/strict";
import { copyFile, mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { FilePathMapping } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { type Fixture, fixture, magnet, names, observe, Process } from "./v2_utp_fixture.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
const root = await mkdtemp(join(tmpdir(), `zt-file-paths-${runtime}-`));
console.log(JSON.stringify({ phase: "starting", root, runtime }));
const engine = unwrap(await module.create_engine({ native_path: addon, network_autostart: false }));
const inspector = unwrap(await module.create_inspector({ native_path: addon }));
const results: string[] = [];
const mappings = names.map((_name, file_index) => ({
    file_index,
    path: `mapped/目录${file_index}.bin`,
}));

type Case = { value: Fixture; data: Buffer[]; source_root: string; torrent_file: string };

async function prepare(format: string): Promise<Case> {
    const value = await fixture(format === "hybrid");
    if (format === "v1") {
        value.name = "v1";
    }
    const source_root = join(root, `${format}-source`);
    const folder = join(source_root, value.name);
    const data: Buffer[] = [];
    for (const name of names) {
        const path = join(folder, name);
        await mkdir(resolve(path, ".."), { recursive: true });
        await copyFile(join(value.directory, "expected", name), path);
        data.push(await readFile(path));
    }
    if (format === "v1") {
        value.torrent = unwrap(
            await engine.create_torrent({ path: folder, piece_length_bytes: 16_384 })
        );
        value.hash = unwrap(inspector.inspect(value.torrent)).info_hash;
    }
    const torrent_file = join(root, `${format}.torrent`);
    await writeFile(torrent_file, value.torrent);
    return { data, source_root, torrent_file, value };
}

async function exact(data: Buffer[], folder: string, paths: readonly string[]): Promise<void> {
    for (const [index, path] of paths.entries()) {
        assert.deepEqual(await readFile(join(folder, path)), data[index]);
    }
}

async function reserved_read(handle: number, expected: Buffer): Promise<void> {
    const lease = unwrap(
        await engine.reserve_range(handle, {
            file_index: 1,
            length_bytes: BigInt(expected.length),
            lookahead_bytes: 0,
            offset_bytes: 0n,
            ttl_ms: 10_000,
        })
    );
    try {
        const fence = unwrap(await engine.request_read_fence(handle, lease.token));
        for (let attempt = 0; attempt < 2000; attempt += 1) {
            const status = unwrap(await engine.read_fence(handle, fence.ticket));
            assert.notEqual(status.status, "failed", status.error?.message ?? "FenceFailed");
            if (status.status === "ready") {
                const bytes = unwrap(
                    await engine.read_reserved(handle, {
                        fence: fence.ticket,
                        length_bytes: BigInt(expected.length),
                        offset_bytes: 0n,
                        reservation: lease.token,
                    })
                );
                assert.deepEqual(Buffer.from(bytes), expected);
                return;
            }
            await delay(5);
        }
        throw new Error("MappedFenceDeadline");
    } finally {
        unwrap(await engine.release_range(handle, lease.token));
    }
}

function uri(value: Fixture, address: string): string {
    return value.name === "v1"
        ? `magnet:?xt=urn:btih:${value.hash}&x.pe=${address}`
        : magnet(value, address, value.hash_v1 ? "dual" : "btmh");
}

async function metadata_ready(handle: number, hash: string): Promise<void> {
    for (let attempt = 0; attempt < 1000; attempt += 1) {
        const result = await engine.metadata(handle);
        if (result.error === null) {
            assert.equal(result.data.info_hash, hash);
            return;
        }
        assert.equal(result.error.code, "MetadataNotReady");
        await delay(5);
    }
    throw new Error("MappedMetadataDeadline");
}

async function download(value: Case, address: string, output: string): Promise<void> {
    const caller: FilePathMapping[] = mappings.map((mapping) => ({ ...mapping }));
    const pending = engine.start({
        defer_storage: true,
        dynamic_selection: true,
        file_paths: caller,
        magnet: uri(value.value, address),
        output_path: output,
        seed_after_download: { listen_address: "127.0.0.1:0" },
        timeout_ms: 30_000,
        torrent: value.value.torrent,
        transport: "tcp",
    });
    caller[0] = { file_index: 0, path: "wrong.bin" };
    const handle = unwrap(await pending);
    const rejected = await engine.start_seed({
        file_paths: [{ file_index: 63, path: "outside-layout" }],
        source_path: join(value.source_root, value.value.name),
        torrent: value.value.torrent,
    });
    assert.equal(rejected.error?.code, reference ? "InvalidFileIndex" : "TransferCapacityExceeded");
    try {
        unwrap(await engine.set_file_priorities(handle, [1, 0, 0]));
        unwrap(await engine.pause(handle));
        unwrap(await engine.resume(handle));
        await metadata_ready(handle, value.value.hash);
        unwrap(await engine.admit_storage(handle));
        await observe(
            engine,
            handle,
            (snapshot) => snapshot.state === "complete" && snapshot.listening,
            20_000
        );
        const [, expected] = value.data;
        assert(expected);
        await reserved_read(handle, expected);
        unwrap(await engine.set_file_priorities(handle, [1, 1, 1]));
        await observe(
            engine,
            handle,
            (snapshot) => snapshot.state === "complete" && snapshot.listening,
            20_000
        );
        const metadata = unwrap(await engine.metadata(handle));
        assert.deepEqual(
            metadata.files.map((file) => file.path.join("/")),
            names
        );
        const exported = unwrap(await engine.export_torrent(handle));
        assert.equal(metadata.info_hash, value.value.hash);
        assert.deepEqual(exported, value.value.torrent);
        await exact(
            value.data,
            output,
            mappings.map((mapping) => mapping.path)
        );
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function upload(value: Case, output: string): Promise<void> {
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            file_paths: mappings,
            source_path: output,
            torrent: value.value.torrent,
        })
    );
    try {
        const ready = await observe(engine, handle, (snapshot) => snapshot.listening);
        assert(ready.bound_address);
        const target = join(root, `${value.value.name}-upload`);
        if (reference) {
            await mkdir(target);
            const child = new Process(reference, [
                value.torrent_file,
                target,
                ready.bound_address.slice(ready.bound_address.lastIndexOf(":") + 1),
            ]);
            try {
                assert.equal(await bounded(child.closed, 20_000), 0, child.errors);
                await exact(value.data, join(target, value.value.name), names);
            } finally {
                await writeFile(`${target}.stdout.log`, child.output);
                await writeFile(`${target}.stderr.log`, child.errors);
                await child.stop();
            }
        } else {
            const receiver = unwrap(
                await engine.start({
                    magnet: uri(value.value, ready.bound_address),
                    output_path: target,
                    timeout_ms: 20_000,
                    torrent: value.value.torrent,
                })
            );
            try {
                await observe(
                    engine,
                    receiver,
                    (snapshot) => snapshot.state === "complete",
                    20_000
                );
                await exact(value.data, target, names);
            } finally {
                unwrap(await engine.remove(receiver));
            }
        }
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function offline(value: Case, output: string): Promise<void> {
    const common = {
        file_paths: mappings,
        output_path: output,
        resume_existing: true,
        timeout_ms: 5000,
        torrent: value.value.torrent,
        transport: "tcp" as const,
    };
    const handle = unwrap(
        value.value.name === "v1"
            ? await engine.start({
                  ...common,
                  magnet: uri(value.value, "127.0.0.1:1"),
              })
            : await engine.start_v2({ ...common, peer_address: "127.0.0.1:1" })
    );
    try {
        const done = await observe(engine, handle, (snapshot) => snapshot.state === "complete");
        assert.equal(done.written_bytes, 0n);
        assert.equal(
            done.verified_bytes,
            BigInt(value.data.reduce((sum, bytes) => sum + bytes.length, 0))
        );
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function run(format: string): Promise<void> {
    const value = await prepare(format);
    const output = join(root, `${format}-mapped`);
    const child = reference
        ? new Process(reference, ["seed", value.torrent_file, value.source_root])
        : undefined;
    let source = 0;
    try {
        let address: string;
        if (child) {
            address = await child.address();
        } else {
            source = unwrap(
                await engine.start_seed({
                    announce_trackers: false,
                    source_path: join(value.source_root, value.value.name),
                    torrent: value.value.torrent,
                })
            );
            const ready = await observe(engine, source, (snapshot) => snapshot.listening);
            assert(ready.bound_address);
            address = ready.bound_address;
        }
        await download(value, address, output);
    } finally {
        if (child) {
            await writeFile(join(root, `${format}-source.stdout.log`), child.output);
            await writeFile(join(root, `${format}-source.stderr.log`), child.errors);
            await child.stop();
        }
        if (source !== 0) {
            unwrap(await engine.remove(source));
        }
    }
    await upload(value, output);
    await offline(value, output);
    await exact(value.data, join(value.source_root, value.value.name), names);
    results.push(format);
    console.log(JSON.stringify({ format, result: "mapped transfer passed", root, runtime }));
}

try {
    for (const format of ["v1", "v2", "hybrid"]) {
        await run(format);
    }
    await writeFile(
        join(root, "outcome.json"),
        JSON.stringify({
            cpp_interop: Boolean(reference),
            formats: results,
            metadata_unchanged: true,
            offline_zero_writes: true,
            pause_resume: true,
            reserved_ignored_reads: true,
            result: "passed",
            runtime,
        })
    );
} finally {
    unwrap(await engine.close());
}
