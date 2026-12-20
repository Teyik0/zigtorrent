import assert from "node:assert/strict";
import { access, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { completed, engine } from "./metadata_persistence_fixture.ts";
import { Probe } from "./partial_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture, names } from "./v2_file_policy_fixture.ts";
import {
    type Config,
    namespace,
    type Report,
    validate_export,
} from "./v2_metadata_persistence_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

async function incoming(api: Engine, handle: number, config: Config): Promise<void> {
    const value = fixture(config.hybrid);
    const snapshot = await until(
        async () => unwrap(await api.snapshot(handle)),
        (state) => state.listening
    );
    assert(snapshot.bound_address);
    const mask = config.dynamic ? 0xe0 : 0xfc;
    if (config.transport === "tcp") {
        const peer = await Probe.connect(
            snapshot.bound_address,
            namespace(value, config.route),
            mask
        );
        try {
            await peer.block(0, value.data[0]);
        } finally {
            await peer.close();
        }
        return;
    }
    const script = fileURLToPath(new URL("./dynamic_seed_client.ts", import.meta.url));
    const reader = new Process(process.execPath, [
        script,
        config.runtime,
        `--addon=${config.addon}`,
        `--format=${config.hybrid ? "hybrid" : "v2"}`,
        `--address=${snapshot.bound_address}`,
        `--output=${config.output}-reader`,
        `--hash=${value.hash.toString("hex")}`,
        `--torrent=${config.torrent}`,
        "--file=0",
    ]);
    try {
        assert.equal(await bounded(reader.closed, 10_000), 0, reader.errors);
        const reply = JSON.parse(reader.output) as { bytes_hex: string };
        assert.equal(reply.bytes_hex, value.data[0].subarray(0, 257).toString("hex"));
    } finally {
        await reader.stop();
    }
}

async function exact(config: Config): Promise<void> {
    const value = fixture(config.hybrid);
    const active = config.phase === "activate" ? 1 : 0;
    for (const [index, name] of names.entries()) {
        if (config.dynamic && index !== active) {
            continue;
        }
        assert.deepEqual(
            await readFile(join(config.output, name)),
            value.data[index] ?? Buffer.alloc(0)
        );
    }
    if (config.dynamic && config.phase !== "activate") {
        await assert.rejects(access(join(config.output, names[1])), { code: "ENOENT" });
    }
    if (config.phase === "activate") {
        assert.deepEqual(await readFile(join(config.output, names[0])), value.data[0]);
    }
    await assert.rejects(access(join(config.output, ".pad")), { code: "ENOENT" });
    await assert.rejects(access(join(config.output, ".zigtorrent.parts")), { code: "ENOENT" });
}

async function capture(api: Engine, handle: number, config: Config) {
    const exported = unwrap(await api.export_torrent(handle));
    validate_export(exported, config);
    const retained = Buffer.from(exported);
    const second = unwrap(await api.export_torrent(handle));
    assert.notEqual(second.buffer, exported.buffer);
    second[0] = 0;
    const metadata = unwrap(await api.metadata(handle));
    assert.equal(metadata.info_hash, fixture(config.hybrid).hash.toString("hex"));
    assert.equal(metadata.length_bytes, 524_290n);
    assert.equal(metadata.meta_version, 2);
    const bytes = unwrap(
        await api.read(handle, {
            file_index: config.phase === "activate" ? 1 : 0,
            length_bytes: 257,
            offset_bytes: 0n,
        })
    );
    assert.deepEqual(
        Buffer.from(bytes),
        fixture(config.hybrid).data[config.phase === "activate" ? 1 : 0].subarray(0, 257)
    );
    assert.deepEqual(Buffer.from(exported), retained);
    return { exported, retained };
}

async function execute(config: Config): Promise<void> {
    const api = await engine(config.runtime, config.addon);
    let handle: number | undefined;
    let saved: Awaited<ReturnType<typeof capture>> | undefined;
    let report: Report | undefined;
    try {
        handle = unwrap(
            await api.start({
                dht_bootstrap: config.dht_bootstrap,
                dynamic_selection: config.dynamic,
                magnet: config.magnet,
                output_path: config.output,
                resume_existing: config.phase !== "produce",
                seed_after_download: config.incoming
                    ? { listen_address: "127.0.0.1:0" }
                    : undefined,
                timeout_ms: 8000,
                torrent:
                    config.phase === "produce"
                        ? undefined
                        : new Uint8Array(await readFile(config.torrent)),
                transport: config.transport,
            })
        );
        const snapshot = await completed(api, handle);
        await exact(config);
        const availability = unwrap(await api.availability(handle));
        assert.equal(availability.format, "v2_native");
        assert.equal(availability.piece_count, 6);
        assert.equal(availability.total_bytes, 524_290n);
        if (config.phase === "activate") {
            assert.equal(Math.floor((availability.piece_bits[0] ?? 0) / 4) % 8, 7);
        } else {
            assert.equal(availability.piece_bits[0], config.dynamic ? 0xe0 : 0xfc);
        }
        if (config.phase === "offline") {
            assert.equal(snapshot.written_bytes, 0n);
        }
        if (config.phase === "repair" || config.phase === "activate") {
            assert.equal(snapshot.written_bytes, 262_145n);
        }
        saved = await capture(api, handle, config);
        if (config.incoming) {
            await incoming(api, handle, config);
        }
        report = {
            bitmap: availability.piece_bits[0] ?? -1,
            info_hash: fixture(config.hybrid).hash.toString("hex"),
            pid: process.pid,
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
    assert(saved && report);
    assert.deepEqual(Buffer.from(saved.exported), saved.retained);
    if (config.phase === "produce") {
        await writeFile(config.torrent, saved.exported);
    }
    await writeFile(config.report, JSON.stringify(report));
}

async function standalone(config: Config): Promise<void> {
    const api = await engine(config.runtime, config.addon);
    let handle: number | undefined;
    let exported: Uint8Array<ArrayBuffer> | undefined;
    let retained: Buffer | undefined;
    let report: Report | undefined;
    try {
        handle = unwrap(
            await api.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                source_path: config.output,
                torrent: new Uint8Array(await readFile(config.torrent)),
                transport: config.transport,
            })
        );
        await until(
            async () => unwrap(await api.snapshot(handle ?? 0)),
            (snapshot) => {
                assert.notEqual(
                    snapshot.state,
                    "failed",
                    snapshot.error?.message ?? "StandaloneSeedFailed"
                );
                return snapshot.listening;
            }
        );
        const before = unwrap(await api.metadata(handle));
        assert.deepEqual(
            before.files.map((file) => file.length_bytes),
            [262_145n, 262_145n, 0n]
        );
        exported = unwrap(await api.export_torrent(handle));
        validate_export(exported, config);
        retained = Buffer.from(exported);
        const after = unwrap(await api.metadata(handle));
        assert.deepEqual(after, before);
        await incoming(api, handle, config);
        const availability = unwrap(await api.availability(handle));
        const snapshot = unwrap(await api.snapshot(handle));
        assert.equal(availability.piece_bits[0], 0xfc);
        report = {
            bitmap: availability.piece_bits[0] ?? -1,
            info_hash: after.info_hash,
            pid: process.pid,
            written: snapshot.written_bytes.toString(),
        };
        assert.deepEqual(Buffer.from(exported), retained);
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
    await exact(config);
    await writeFile(config.report, JSON.stringify(report));
}

const [, , path] = process.argv;
assert(path);
const config = JSON.parse(await readFile(path, "utf8")) as Config;
if (config.phase === "standalone") {
    await standalone(config);
} else {
    await execute(config);
}
