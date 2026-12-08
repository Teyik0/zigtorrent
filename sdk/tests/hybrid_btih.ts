import assert from "node:assert/strict";
import { readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { catalogue, exact_files, observe } from "./hybrid_checks.ts";
import { hybrid_peer, stop_hybrid } from "./hybrid_process.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, type Peer } from "./v2_peer_fixture.ts";

type Options = { wrong_hash?: boolean; selected?: boolean; second?: Peer };

async function start(engine: Engine, remote: Peer, options: Options = {}): Promise<number> {
    const hash = Buffer.from(await readFile(join(remote.directory, "v1.hash"), "utf8"), "hex");
    if (options.wrong_hash) {
        hash[19] = (hash.readUInt8(19) + 1) % 256;
    }
    const peers = [remote, ...(options.second ? [options.second] : [])]
        .map((value) => `&x.pe=${value.address}`)
        .join("");
    const selection = options.selected ? "&so=0" : "";
    return unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${hash.toString("hex")}${peers}${selection}`,
            output_path: join(remote.directory, "download"),
            peer_timeout_ms: 4000,
            source_timeout_ms: 4000,
            timeout_ms: 6000,
        })
    );
}

async function identities(remote: Peer): Promise<string[]> {
    return JSON.parse(await readFile(join(remote.directory, "peer.ids"), "utf8"));
}

async function completed(engine: Engine, handle: number, remote: Peer): Promise<void> {
    const result = await observe(engine, handle);
    assert.equal(result.verified_bytes, 72_770n);
    assert.equal(result.received_bytes, 72_770n);
    assert.equal(result.written_bytes, 72_770n);
    await catalogue(engine, handle, remote);
    await exact_files(remote);
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
}

async function successful(engine: Engine, mode = "btih_valid"): Promise<void> {
    const remote = await hybrid_peer(mode);
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        await completed(engine, handle, remote);
        const values = await identities(remote);
        assert.equal(values.length, 3);
        assert(values.every((value) => value === values[0]));
        assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "2");
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function dropped(engine: Engine, handle: number, remote: Peer): Promise<TransferSnapshot> {
    assert.equal(await bounded(remote.closed), 0, remote.stderr());
    const result = unwrap(await engine.snapshot(handle));
    assert.equal(result.state, "running", result.error?.message ?? "");
    assert.equal(result.error, null);
    assert.equal(result.active_connections, 0);
    return result;
}

async function rejected(engine: Engine, mode: string, expected: string | null): Promise<void> {
    const remote = await hybrid_peer(mode);
    let handle: number | undefined;
    try {
        handle = await start(engine, remote, {
            selected: mode === "btih_selected",
            wrong_hash: mode === "btih_wrong_hash",
        });
        const result =
            expected === null
                ? await dropped(engine, handle, remote)
                : await observe(engine, handle, true);
        assert.equal(result.error?.code ?? null, expected);
        assert.equal(result.written_bytes, 0n);
        assert.equal(result.received_bytes, 0n);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        assert.equal(await readFile(join(remote.directory, "peer.requests"), "utf8"), "0");
        assert.equal(await readFile(join(remote.directory, "peer.metadata_requests"), "utf8"), "1");
        if (mode !== "btih_no_layers") {
            assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "0");
        }
        await assert.rejects(stat(join(remote.directory, "download")), { code: "ENOENT" });
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function selected(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("btih_selected");
    let handle: number | undefined;
    try {
        handle = await start(engine, remote, { selected: true });
        const result = await observe(engine, handle);
        assert.equal(result.total_bytes, 32_769n);
        assert.equal(result.piece_count, 2);
        assert.equal(result.received_bytes, 32_769n);
        assert.equal(result.written_bytes, 32_769n);
        await catalogue(engine, handle, remote);
        assert.deepEqual(
            await readFile(join(remote.directory, "download", "a")),
            await readFile(join(remote.directory, "expected", "a"))
        );
        for (const name of ["nested/c", "nested/empty"]) {
            await assert.rejects(stat(join(remote.directory, "download", name)), {
                code: "ENOENT",
            });
        }
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        assert.equal(await readFile(join(remote.directory, "peer.requests"), "utf8"), "3");
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function wrong_piece(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("btih_wrong_sha1");
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        const result = await observe(engine, handle, true);
        assert.equal(result.error?.code, "HybridInconsistent");
        assert.equal(result.written_bytes, 0n);
        assert.equal(result.verified_bytes, 0n);
        const output = await readFile(join(remote.directory, "download", "a"));
        assert(output.every((value) => value === 0));
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

async function fallback(engine: Engine): Promise<void> {
    const first = await hybrid_peer("btih_metadata_only");
    let second: Peer | undefined;
    let handle: number | undefined;
    try {
        second = await hybrid_peer("btih_hash_peer");
        handle = await start(engine, first, { second });
        await completed(engine, handle, first);
        assert.equal(await bounded(second.closed), 0, second.stderr());
        const first_ids = await identities(first);
        const second_ids = await identities(second);
        assert.equal(first_ids.length, 1);
        assert.equal(second_ids.length, 2);
        assert(second_ids.every((value) => value === first_ids[0]));
        assert.equal(await readFile(join(first.directory, "peer.layer_queries"), "utf8"), "0");
        assert.equal(await readFile(join(second.directory, "peer.layer_queries"), "utf8"), "2");
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        if (second) {
            await stop_hybrid(second);
        }
        await stop_hybrid(first);
    }
}

async function marker(engine: Engine, handle: number, remote: Peer, name: string): Promise<void> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        try {
            await stat(join(remote.directory, name));
            return;
        } catch (error) {
            if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
                throw error;
            }
        }
        await delay(5);
    }
    throw new Error(`HybridMarkerDeadline:${name}`);
}

async function unavailable(engine: Engine, handle: number): Promise<void> {
    for (let iteration = 0; iteration < 32; iteration++) {
        assert.equal((await engine.metadata(handle)).error?.code, "MetadataNotReady");
        assert.equal(
            (
                await engine.read(handle, {
                    file_index: 0,
                    length_bytes: 1,
                    offset_bytes: 0n,
                })
            ).error?.code,
            "MetadataNotReady"
        );
        assert.equal(
            (
                await engine.prioritize(handle, {
                    file_index: 0,
                    length_bytes: 1n,
                    offset_bytes: 0n,
                })
            ).error?.code,
            "MetadataNotReady"
        );
    }
}

async function publication(engine: Engine, handle: number, remote: Peer): Promise<void> {
    for (const deadline = Date.now() + 6000; Date.now() < deadline; ) {
        const result = await engine.metadata(handle);
        if (result.error) {
            assert.equal(result.error.code, "MetadataNotReady");
        } else {
            assert.equal(result.data.meta_version, 2);
            assert("hybrid" in result.data && result.data.hybrid === true);
            await catalogue(engine, handle, remote);
            return;
        }
        await delay(0);
    }
    throw new Error("HybridPublicationDeadline");
}

async function gate_resume(engine: Engine): Promise<void> {
    const remote = await hybrid_peer("btih_gate");
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        await marker(engine, handle, remote, "peer.layers_pending");
        await unavailable(engine, handle);
        remote.child.stdin?.write("layers\n");
        await publication(engine, handle, remote);
        await marker(engine, handle, remote, "peer.data_pending");
        const metadata = await catalogue(engine, handle, remote);
        unwrap(
            await engine.prioritize(handle, {
                file_index: 1,
                length_bytes: 20n,
                offset_bytes: 32_760n,
            })
        );
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.written_bytes, 0n);
        assert.deepEqual(unwrap(await engine.metadata(handle)), metadata);
        unwrap(await engine.resume(handle));
        await completed(engine, handle, remote);
        assert.deepEqual(unwrap(await engine.metadata(handle)), metadata);
        const values = await identities(remote);
        assert.equal(values.length, 4);
        assert(values.slice(0, 3).every((value) => value === values[0]));
        assert.notEqual(values[3], values[0]);
        assert.equal(await readFile(join(remote.directory, "peer.connections"), "utf8"), "4");
        assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "2");
        const read = unwrap(
            await engine.read(handle, {
                file_index: 1,
                length_bytes: 20,
                offset_bytes: 32_760n,
            })
        );
        const source = await readFile(join(remote.directory, "expected", "nested", "c"));
        assert.deepEqual(Buffer.from(read), source.subarray(32_760, 32_780));
        assert.equal(
            (
                await engine.prioritize(handle, {
                    file_index: 1,
                    length_bytes: 20n,
                    offset_bytes: 32_760n,
                })
            ).error?.code,
            "TransferNotRunning"
        );
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop_hybrid(remote);
    }
}

export async function check_btih_hybrid(engine: Engine): Promise<void> {
    await successful(engine);
    await successful(engine, "btih_upgrade");
    await rejected(engine, "btih_bad_upgrade", null);
    await rejected(engine, "btih_wrong_hash", "HashMismatch");
    await selected(engine);
    await rejected(engine, "btih_no_layers", "HashRequestRejected");
    await wrong_piece(engine);
    await fallback(engine);
    await gate_resume(engine);
}
