import assert from "node:assert/strict";
import { access, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { data, files, hash } from "./file_policy_fixture.ts";
import {
    type Config,
    completed,
    engine,
    type Report,
    validate_export,
} from "./metadata_persistence_fixture.ts";
import { Probe } from "./partial_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

async function uploaded(api: Engine, handle: number, config: Config): Promise<void> {
    const snapshot = await until(
        async () => unwrap(await api.snapshot(handle)),
        (value) => value.listening
    );
    assert(snapshot.bound_address);
    if (config.transport === "tcp") {
        const probe = await Probe.connect(
            snapshot.bound_address,
            hash,
            config.phase === "static" ? 0xf8 : 0xe0
        );
        try {
            await probe.block(0, data);
        } finally {
            await probe.close();
        }
        return;
    }
    const script = fileURLToPath(new URL("./dynamic_seed_client.ts", import.meta.url));
    const client = new Process(process.execPath, [
        script,
        config.runtime,
        `--addon=${config.addon}`,
        "--format=v1",
        `--address=${snapshot.bound_address}`,
        `--output=${config.output}-reader`,
        `--hash=${hash.toString("hex")}`,
        `--torrent=${config.torrent}`,
        "--file=0",
    ]);
    try {
        assert.equal(await bounded(client.closed, 10_000), 0, client.errors);
        const reply = JSON.parse(client.output) as { bytes_hex: string };
        assert.equal(reply.bytes_hex, data.subarray(0, 257).toString("hex"));
    } finally {
        await client.stop();
    }
}

async function verify_files(config: Config): Promise<void> {
    for (const [index, file] of files.entries()) {
        if (config.phase !== "static" && index !== 0 && index !== 3) {
            continue;
        }
        assert.deepEqual(
            await readFile(join(config.output, file.name)),
            data.subarray(file.offset, file.offset + file.length)
        );
    }
    if (config.phase !== "static") {
        await assert.rejects(access(join(config.output, "b")), { code: "ENOENT" });
        await assert.rejects(access(join(config.output, "tail")), { code: "ENOENT" });
        const sidecar = await readFile(join(config.output, ".zigtorrent.parts"));
        assert.equal(sidecar[32 + 131_071], data[131_071]);
    }
}

async function capture(
    api: Engine,
    handle: number,
    config: Config
): Promise<Uint8Array<ArrayBuffer>> {
    const exported = unwrap(await api.export_torrent(handle));
    validate_export(exported, config.tracker);
    const retained = Buffer.from(exported);
    const second = unwrap(await api.export_torrent(handle));
    assert.notEqual(second.buffer, exported.buffer);
    second[0] = 0;
    const catalog = unwrap(await api.metadata(handle));
    assert.equal(catalog.info_hash, hash.toString("hex"));
    assert.deepEqual(Buffer.from(exported), retained);
    const bytes = unwrap(
        await api.read(handle, { file_index: 3, length_bytes: 257, offset_bytes: 0n })
    );
    assert.deepEqual(Buffer.from(bytes), data.subarray(131_072, 131_329));
    assert.deepEqual(Buffer.from(exported), retained);
    return exported;
}

async function execute(config: Config): Promise<void> {
    const api = await engine(config.runtime, config.addon);
    let handle: number | undefined;
    let exported: Uint8Array<ArrayBuffer> | undefined;
    let retained: Buffer | undefined;
    let report: Report | undefined;
    try {
        handle = unwrap(
            await api.start({
                dynamic_selection: config.phase !== "static",
                magnet: config.magnet,
                output_path: config.output,
                resume_existing: config.phase === "offline" || config.phase === "repair",
                seed_after_download:
                    config.phase === "produce" ? undefined : { listen_address: "127.0.0.1:0" },
                timeout_ms: 8000,
                torrent:
                    config.phase === "produce"
                        ? undefined
                        : new Uint8Array(await readFile(config.torrent)),
                transport: config.transport,
            })
        );
        const snapshot = await completed(api, handle);
        await verify_files(config);
        const availability = unwrap(await api.availability(handle));
        assert.equal(availability.piece_bits[0], config.phase === "static" ? 0xf8 : 0xe0);
        if (config.phase === "offline") {
            assert.equal(snapshot.written_bytes, 0n);
        }
        if (config.phase === "repair") {
            assert.equal(snapshot.written_bytes, 262_144n);
        }
        exported = await capture(api, handle, config);
        retained = Buffer.from(exported);
        if (config.phase !== "produce") {
            await uploaded(api, handle, config);
        }
        report = {
            bitmap: availability.piece_bits[0] ?? -1,
            pid: process.pid,
            total: availability.total_bytes.toString(),
            written: snapshot.written_bytes.toString(),
        };
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await api.remove(handle));
            }
        } finally {
            unwrap(await api.close());
        }
    }
    assert(exported && retained && report);
    assert.deepEqual(Buffer.from(exported), retained);
    if (config.phase === "produce") {
        await writeFile(config.torrent, exported);
    }
    await writeFile(config.report, JSON.stringify(report));
}

const [, , config_path] = process.argv;
assert(config_path);
await execute(JSON.parse(await readFile(config_path, "utf8")) as Config);
