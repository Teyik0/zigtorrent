import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { DynamicSource, type Format, type Transport } from "./dynamic_seed_fixture.ts";
import { data, files } from "./file_policy_fixture.ts";
import { completed, engine, type Runtime } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { dispose } from "./v2_selection_announce_fixture.ts";

const runtime = process.argv[2] as Runtime;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const cli = resolve(
    process.argv.find((value) => value.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);

async function metadata_only(api: Engine, handle: number, source: DynamicSource, output: string) {
    await until(
        () => api.metadata(handle),
        (result) => {
            source.healthy();
            if (result.error) {
                assert.equal(result.error.code, "MetadataNotReady");
            }
            return result.error === null;
        }
    );
    const exported = unwrap(await api.export_torrent(handle));
    assert(exported.byteLength > 0);
    await delay(100);
    assert.equal(source.requests().length, 0);
    const availability = unwrap(await api.availability(handle));
    assert.equal(availability.storage_ready, false);
    assert.equal(availability.verified_bytes, 0n);
    assert(availability.piece_bits.every((value) => value === 0));
    const snapshot = unwrap(await api.snapshot(handle));
    assert.equal(snapshot.state, "running", snapshot.error?.message ?? "AdmissionFailed");
    assert.equal(snapshot.written_bytes, 0n);
    assert.equal(snapshot.received_bytes, 0n);
    await assert.rejects(stat(output), { code: "ENOENT" });
    return exported;
}

async function start(api: Engine, source: DynamicSource, output_path: string, dynamic: boolean) {
    const common = {
        defer_storage: true,
        dynamic_selection: dynamic,
        output_path,
        seed_after_download: dynamic ? {} : undefined,
        timeout_ms: 15_000,
        transport: source.transport,
    };
    if ((source.format === "v2" && dynamic) || (source.format === "hybrid" && !dynamic)) {
        const address = source.source?.address;
        assert(address);
        return unwrap(
            await api.start_v2({ ...common, peer_address: address, torrent: source.torrent() })
        );
    }
    const uri = new URL(source.uri());
    uri.searchParams.delete("so");
    uri.searchParams.delete("tr");
    const cached = (source.format === "v1" && !dynamic) || source.format === "hybrid";
    return unwrap(
        await api.start({
            ...common,
            magnet: uri.href,
            torrent: cached ? source.torrent() : undefined,
        })
    );
}

async function exact(source: DynamicSource, output: string): Promise<void> {
    if (source.pair) {
        for (const file of files) {
            assert.deepEqual(
                await readFile(join(output, file.name)),
                data.subarray(file.offset, file.offset + file.length)
            );
        }
    } else {
        assert(source.source);
        for (const [index, name] of ["a", "nested/c", "nested/empty"].entries()) {
            assert.deepEqual(
                await readFile(join(output, name)),
                source.source.value.data[index] ?? Buffer.alloc(0)
            );
        }
    }
}

async function run(format: Format, transport: Transport, dynamic: boolean): Promise<void> {
    const api = await engine(runtime, addon);
    const root = await mkdtemp(join(tmpdir(), "zt-storage-admission-"));
    const output = join(root, "download");
    const source = new DynamicSource(format, transport, join(root, "source"));
    let handle: number | undefined;
    try {
        await source.listen(api, cli);
        handle = await start(api, source, output, dynamic);
        const exported = await metadata_only(api, handle, source, output);
        assert.equal(unwrap(await api.pause(handle)).state, "paused");
        unwrap(await api.resume(handle));
        assert.deepEqual(await metadata_only(api, handle, source, output), exported);
        source.allow(source.pair ? [0, 1, 2, 3, 4] : [0, 1, 2, 3, 4, 5]);
        unwrap(await api.admit_storage(handle));
        unwrap(await api.admit_storage(handle));
        await completed(api, handle);
        await exact(source, output);
        const available = unwrap(await api.availability(handle));
        assert.equal(available.storage_ready, true);
        assert.equal(available.verified_bytes, available.total_bytes);
        source.healthy();
        process.stdout.write(
            `storage admission ${runtime}/${transport}/${format}/${dynamic}: passed\n`
        );
    } finally {
        await dispose([
            async () => {
                if (handle !== undefined) {
                    unwrap(await api.remove(handle));
                }
            },
            async () => await source.close(),
            async () => unwrap(await api.close()),
            async () => await rm(root, { force: true, recursive: true }),
        ]);
    }
}

for (const transport of ["tcp", "utp"] as const) {
    for (const format of ["v1", "v2", "hybrid"] as const) {
        for (const dynamic of [false, true]) {
            await run(format, transport, dynamic);
        }
    }
}
