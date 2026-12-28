import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { open, readFile, stat } from "node:fs/promises";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot, V2TorrentMetadata } from "../src/types.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, type Peer, peer, stop } from "./v2_peer_fixture.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
async function until(engine: Engine, handle: number, failed = false): Promise<TransferSnapshot> {
    for (const finish = Date.now() + 6000; Date.now() < finish; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (snapshot.state === "failed") {
            assert(failed, snapshot.error.message);
            return snapshot;
        }
        if (snapshot.state === "complete") {
            assert(!failed);
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("V2TransferDeadline");
}

async function start(
    engine: Engine,
    remote: Peer,
    output = "download",
    resume = false
): Promise<number> {
    const torrent = new Uint8Array(await readFile(join(remote.directory, "v2.torrent")));
    const handle = unwrap(
        await engine.start_v2({
            output_path: join(remote.directory, output),
            peer_address: resume ? "127.0.0.1:1" : remote.address,
            resume_existing: resume,
            timeout_ms: 5000,
            torrent,
        })
    );
    torrent.fill(0);
    return handle;
}

async function files(remote: Peer, output = "download"): Promise<void> {
    for (const name of ["a", "nested/c", "nested/empty"]) {
        assert.deepEqual(
            await readFile(join(remote.directory, output, name)),
            await readFile(join(remote.directory, "expected", name))
        );
    }
}

async function catalogue(
    engine: Engine,
    handle: number,
    remote: Peer,
    mode: string
): Promise<{ metadata: V2TorrentMetadata; roots: string[] }> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.meta_version, 2);
    assert(metadata.meta_version === 2);
    assert.equal(metadata.info_hash_algorithm, "sha256");
    assert.equal(metadata.info_hash, await readFile(join(remote.directory, "v2.hash"), "utf8"));
    assert.equal(metadata.private_torrent, mode === "private");
    const roots = (await readFile(join(remote.directory, "v2.roots"), "utf8")).split(",");
    assert.deepEqual(metadata.files, [
        {
            length_bytes: 32_769n,
            offset_bytes: 0n,
            path: ["a"],
            piece_count: 2,
            piece_start: 0,
            pieces_root: roots[0],
        },
        {
            length_bytes: 40_001n,
            offset_bytes: 32_769n,
            path: ["nested", "c"],
            piece_count: 2,
            piece_start: 2,
            pieces_root: roots[1],
        },
        {
            length_bytes: 0n,
            offset_bytes: 72_770n,
            path: ["nested", "empty"],
            piece_count: 0,
            piece_start: 4,
            pieces_root: null,
        },
    ]);
    assert(Object.isFrozen(metadata));
    assert(Object.isFrozen(metadata.files));
    assert(Object.isFrozen(metadata.files[0]));
    assert(Object.isFrozen(metadata.files[0]?.path));
    return { metadata, roots };
}

async function successful(engine: Engine, mode = "valid"): Promise<void> {
    const remote = await peer(mode);
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        const { metadata, roots } = await catalogue(engine, handle, remote, mode);
        const snapshot = await until(engine, handle);
        assert.equal(snapshot.mode, "download");
        assert.equal(snapshot.verified_bytes, 72_770n);
        assert.equal(snapshot.written_bytes, 72_770n);
        assert.equal(snapshot.received_bytes, 72_770n);
        assert.equal(snapshot.active_connections, 0);
        assert.equal(snapshot.uploaded_bytes, 0n);
        await files(remote);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        if (mode === "hash_piece_layer") {
            assert.equal(
                await readFile(join(remote.directory, "peer.hash_responses"), "utf8"),
                "1"
            );
        }
        assert.deepEqual(unwrap(await engine.metadata(handle)), metadata);
        const crossing = unwrap(
            await engine.read(handle, { file_index: 0, length_bytes: 9, offset_bytes: 32_760n })
        );
        assert.deepEqual(
            crossing,
            new Uint8Array((await readFile(join(remote.directory, "expected/a"))).subarray(32_760))
        );
        assert.equal(
            (await engine.prioritize(handle, { file_index: 0, length_bytes: 1n, offset_bytes: 0n }))
                .error?.code,
            "TransferNotRunning"
        );
        unwrap(await engine.remove(handle));
        handle = await start(engine, remote, "download", true);
        const resumed = await until(engine, handle);
        assert.equal(resumed.verified_bytes, 72_770n);
        assert.equal(resumed.written_bytes, 0n);
        assert.equal(resumed.received_bytes, 0n);
        await files(remote);
        assert.deepEqual(unwrap(await engine.metadata(handle)), metadata);
        assert.equal(metadata.files[1]?.pieces_root, roots[1]);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function magnet_start(engine: Engine, remote: Peer, peer_timeout_ms = 3000): Promise<number> {
    const hash = await readFile(join(remote.directory, "v2.hash"), "utf8");
    return unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btmh:1220${hash}&x.pe=127.0.0.1:1&x.pe=${remote.address}`,
            output_path: join(remote.directory, "download"),
            peer_timeout_ms,
            source_timeout_ms: 4000,
            timeout_ms: 5000,
        })
    );
}

async function magnet_transfer(engine: Engine, mode: string): Promise<void> {
    const remote = await peer(mode);
    let handle: number | undefined;
    try {
        handle = await magnet_start(engine, remote, mode === "magnet_drip" ? 100 : 3000);
        if (mode === "magnet_pause") {
            await marker(remote, "peer.paused");
            const metadata = unwrap(await engine.metadata(handle));
            assert.equal(unwrap(await engine.pause(handle)).state, "paused");
            assert.deepEqual(unwrap(await engine.metadata(handle)), metadata);
            unwrap(await engine.resume(handle));
        }
        const snapshot = await until(engine, handle);
        assert.equal(snapshot.verified_bytes, 72_770n);
        assert.equal(snapshot.received_bytes, 72_770n);
        assert.equal(snapshot.uploaded_bytes, 0n);
        assert.equal(snapshot.active_connections, 0);
        await catalogue(engine, handle, remote, mode);
        await files(remote);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        assert.equal(
            await readFile(join(remote.directory, "peer.connections"), "utf8"),
            mode === "magnet_pause" ? "4" : "3"
        );
        assert.equal(await readFile(join(remote.directory, "peer.layer_queries"), "utf8"), "2");
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function magnet_failure(engine: Engine, mode: string): Promise<void> {
    const remote = await peer(mode);
    let handle: number | undefined;
    try {
        const begin = Date.now();
        handle = await magnet_start(engine, remote, mode === "magnet_stall" ? 50 : 3000);
        const snapshot = await until(engine, handle, true);
        assert.equal(
            snapshot.error?.code,
            mode === "magnet_stall" ? "Timeout" : "MerkleRootMismatch"
        );
        assert.equal(snapshot.written_bytes, 0n);
        if (mode === "magnet_stall") {
            const elapsed_ms = Date.now() - begin;
            assert(elapsed_ms >= 4500 && elapsed_ms < 6500, `TransferDeadline:${elapsed_ms}`);
        } else {
            assert.equal((await engine.metadata(handle)).error?.code, "MetadataNotReady");
            assert.equal(await stat(join(remote.directory, "download")).catch(() => null), null);
        }
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function corrupted(engine: Engine): Promise<void> {
    const remote = await peer("corrupt");
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        const snapshot = await until(engine, handle, true);
        assert.equal(snapshot.error?.code, "HashMismatch");
        assert.equal(snapshot.verified_bytes, 0n);
        assert.equal(snapshot.written_bytes, 0n);
        const received_bytes = snapshot.received_bytes ?? 0n;
        assert(received_bytes >= 32_768n && received_bytes < 2n * 72_770n);
        assert.equal(snapshot.peer_errors, 1);
        assert.equal((await stat(join(remote.directory, "download/a"))).size, 0);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        const filter = unwrap(await engine.ip_filter_snapshot());
        assert.equal(filter.ranges_count, 0);
        assert.equal(filter.revision, 0n);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function pause_resume(engine: Engine): Promise<void> {
    const remote = await peer("pause_resume");
    let handle: number | undefined;
    try {
        handle = await start(engine, remote);
        for (const finish = Date.now() + 3000; ; ) {
            const ready = await stat(join(remote.directory, "peer.paused")).catch(() => null);
            if (ready) {
                break;
            }
            assert(Date.now() < finish);
            await delay(5);
        }
        assert.equal(unwrap(await engine.pause(handle)).state, "paused");
        unwrap(await engine.resume(handle));
        const snapshot = await until(engine, handle);
        assert.equal(snapshot.verified_bytes, 72_770n);
        assert.equal(snapshot.active_connections, 0);
        await files(remote);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function marker(remote: Peer, name: string): Promise<void> {
    for (const finish = Date.now() + 3000; ; ) {
        if (await stat(join(remote.directory, name)).catch(() => null)) {
            return;
        }
        assert(Date.now() < finish, `MissingV2Marker: ${name}`);
        await delay(5);
    }
}

async function streaming(engine: Engine, magnet = false): Promise<void> {
    const remote = await peer(magnet ? "magnet_streaming" : "streaming");
    let handle: number | undefined;
    try {
        handle = magnet ? await magnet_start(engine, remote) : await start(engine, remote);
        await marker(remote, "peer.first_pending");
        const range = { file_index: 1, length_bytes: 7233, offset_bytes: 32_768n };
        assert.equal((await engine.read(handle, range)).error?.code, "RangeNotReady");
        unwrap(await engine.prioritize(handle, { ...range, length_bytes: 1n }));
        assert(remote.child.stdin?.write("first\n"));
        await marker(remote, "peer.streaming");
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.equal(snapshot.state, "running");
        assert.equal(snapshot.verified_bytes, 40_001n);
        const data = unwrap(await engine.read(handle, range));
        const expected = new Uint8Array(
            (await readFile(join(remote.directory, "expected/nested/c"))).subarray(32_768)
        );
        assert.deepEqual(data, expected);
        assert.equal(
            (await engine.read(handle, { file_index: 0, length_bytes: 1, offset_bytes: 32_768n }))
                .error?.code,
            "RangeNotReady"
        );
        assert.equal(
            (await engine.prioritize(handle, { ...range, length_bytes: 7234n })).error?.code,
            "InvalidRange"
        );
        const file = await open(join(remote.directory, "download/nested/c"), "r+");
        try {
            await file.write(Uint8Array.of(255), 0, 1, 32_768);
            assert.equal((await engine.read(handle, range)).error?.code, "HashMismatch");
            assert.deepEqual(data, expected);
            await file.write(expected, 0, expected.length, 32_768);
        } finally {
            await file.close();
        }
        assert.deepEqual(unwrap(await engine.read(handle, range)), expected);
        assert(remote.child.stdin?.write("release\n"));
        await until(engine, handle);
        assert.deepEqual(data, expected);
        await files(remote);
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
        const requested = (await readFile(join(remote.directory, "peer.requests"), "utf8"))
            .split(",")
            .map(Number);
        assert.equal(requested[0], 0);
        assert.equal(requested[1], 0);
        assert.equal(requested[2], 3);
        assert.equal(requested[3], 1);
    } finally {
        if (handle !== undefined) {
            unwrap(await engine.remove(handle));
        }
        await stop(remote);
    }
}

async function capacity(engine: Engine): Promise<void> {
    const first = await peer("silent");
    let second: Peer | undefined;
    const handles: number[] = [];
    try {
        second = await peer("silent");
        handles.push(await start(engine, first));
        handles.push(await start(engine, second));
        const overflow = await engine.start_v2({
            output_path: join(first.directory, "overflow"),
            peer_address: first.address,
            torrent: new Uint8Array(await readFile(join(first.directory, "v2.torrent"))),
        });
        assert.equal(overflow.error?.code, "TransferCapacityExceeded");
        const [stale] = handles;
        assert(stale !== undefined);
        unwrap(await engine.remove(stale));
        handles.shift();
        assert.equal((await engine.snapshot(stale)).error?.code, "InvalidTransferHandle");
    } finally {
        for (const handle of handles) {
            unwrap(await engine.remove(handle));
        }
        await stop(first);
        if (second) {
            await stop(second);
        }
    }
}

async function close_running(engine: Engine): Promise<void> {
    const remote = await peer("silent");
    try {
        const handle = await start(engine, remote);
        for (const finish = Date.now() + 3000; ; ) {
            if (unwrap(await engine.snapshot(handle)).active_connections === 1) {
                break;
            }
            assert(Date.now() < finish);
            await delay(5);
        }
        unwrap(await engine.close());
        assert.equal((await engine.snapshot(handle)).error?.code, "EngineClosed");
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
    } finally {
        await stop(remote);
    }
}

async function example(): Promise<void> {
    const remote = await peer("valid");
    const script = fileURLToPath(new URL("../examples/download_v2.ts", import.meta.url));
    const child = spawn(
        "bun",
        [
            script,
            join(remote.directory, "v2.torrent"),
            remote.address,
            join(remote.directory, "example"),
        ],
        { stdio: ["ignore", "pipe", "pipe"] }
    );
    const closed = new Promise<number | null>((resolve_close, reject) => {
        child.once("error", reject);
        child.once("close", resolve_close);
    });
    let output = "";
    let errors = "";
    child.stdout?.on("data", (bytes: Buffer) => {
        output += bytes.toString();
        assert(output.length <= 65_536);
    });
    child.stderr?.on("data", (bytes: Buffer) => {
        errors += bytes.toString();
        assert(errors.length <= 65_536);
    });
    try {
        assert.equal(await bounded(closed), 0, errors);
        const hash = await readFile(join(remote.directory, "v2.hash"), "utf8");
        assert(output.includes(`sha256 ${hash}\n`));
        assert(output.includes("complete complete 72770/72770\n"));
        await files(remote, "example");
        assert.equal(await bounded(remote.closed), 0, remote.stderr());
    } finally {
        if (child.exitCode === null && child.signalCode === null) {
            child.kill("SIGKILL");
            await bounded(closed);
        }
        await stop(remote);
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    try {
        await successful(engine);
        await successful(engine, "private");
        await successful(engine, "hash_piece_layer");
        await magnet_transfer(engine, "magnet_valid");
        await magnet_transfer(engine, "magnet_pause");
        await magnet_transfer(engine, "magnet_drip");
        await magnet_failure(engine, "magnet_bad_proof");
        await magnet_failure(engine, "magnet_stall");
        await corrupted(engine);
        unwrap(await engine.apply_settings({ max_out_request_queue: 2 }));
        await streaming(engine);
        await streaming(engine, true);
        unwrap(await engine.apply_settings({ max_out_request_queue: 2000 }));
        await pause_resume(engine);
        await capacity(engine);
        await close_running(engine);
        if (runtime === "bun") {
            await example();
        }
        process.stdout.write(
            `SDK v2 ${runtime}: download, resume, streaming, pause, capacity, integrity passed\n`
        );
    } finally {
        unwrap(await engine.close());
    }
}

await main();
