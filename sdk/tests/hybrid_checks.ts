import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, ResolvedTorrentMetadata, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import type { Peer } from "./v2_peer_fixture.ts";

export async function observe(
    engine: Engine,
    handle: number,
    failed = false
): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        if (value.state === "failed") {
            assert(failed, value.error.message);
            return value;
        }
        if (value.state === "complete") {
            assert(!failed);
            return value;
        }
        await delay(5);
    }
    throw new Error("HybridSdkDeadline");
}

export async function exact_files(remote: Peer): Promise<void> {
    for (const name of ["a", "nested/c", "nested/empty"]) {
        assert.deepEqual(
            await readFile(join(remote.directory, "download", name)),
            await readFile(join(remote.directory, "expected", name))
        );
    }
    await assert.rejects(stat(join(remote.directory, "download", ".pad")), { code: "ENOENT" });
}

export async function catalogue(
    engine: Engine,
    handle: number,
    remote: Peer
): Promise<ResolvedTorrentMetadata> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.meta_version, 2);
    assert.equal(metadata.info_hash_algorithm, "sha256");
    assert.equal(metadata.info_hash, await readFile(join(remote.directory, "v2.hash"), "utf8"));
    assert("hybrid" in metadata && metadata.hybrid === true);
    assert("info_hash_v1" in metadata);
    assert.equal(metadata.info_hash_v1, await readFile(join(remote.directory, "v1.hash"), "utf8"));
    assert("v1_length_bytes" in metadata && metadata.v1_length_bytes === 105_537n);
    assert.equal(metadata.length_bytes, 72_770n);
    assert.equal(metadata.files.length, 3);
    assert.equal(metadata.piece_count, 4);
    assert.deepEqual(
        metadata.files.map((file) => file.offset_bytes),
        [0n, 32_769n, 72_770n]
    );
    assert.deepEqual(
        metadata.files.map((file) => ("piece_start" in file ? file.piece_start : -1)),
        [0, 2, 4]
    );
    assert.deepEqual(
        metadata.files.map((file) => file.path),
        [["a"], ["nested", "c"], ["nested", "empty"]]
    );
    return metadata;
}

export async function seed_observe(
    engine: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const value = unwrap(await engine.snapshot(handle));
        assert.notEqual(value.state, "failed", value.error?.message ?? "");
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("HybridMixedSeedDeadline");
}
