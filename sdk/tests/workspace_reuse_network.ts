import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const payload_bytes = 8 * 1024 * 1024;
const piece_bytes = 65_536;
const read_bytes = 65_536;
const slow_bytes_s = 2 * 1024 * 1024;
const wait_ms_max = 60_000;
const rounds = 4;

type Peers = Readonly<{ seeder: Engine; leecher: Engine }>;

function sha256(bytes: Uint8Array): string {
    return createHash("sha256").update(bytes).digest("hex");
}

const limits = (download_limit_bytes_s: number) => ({
    download_limit_bytes_s,
    upload_limit_bytes_s: -1,
});

async function open_engine(create_engine: unknown, native_path: string): Promise<Engine> {
    const create = create_engine as (options: object) => Promise<never>;
    return unwrap(
        await create({
            capacity: {
                active_transfers_max: 1,
                download_peers_max: 64,
                seed_peers_max: 128,
                transfers_max: 8,
            },
            native_path,
            network_autostart: false,
        })
    ) as Engine;
}

async function wait_snapshot(
    engine: Engine,
    handle: number,
    label: string,
    ready: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    let last: TransferSnapshot | null = null;
    for (const finish = performance.now() + wait_ms_max; performance.now() < finish; ) {
        last = unwrap(await engine.snapshot(handle));
        if (last.state === "failed") {
            throw new Error(`WorkspaceReuseFailed ${label}: ${last.error.message}`);
        }
        if (ready(last)) {
            return last;
        }
        await delay(10);
    }
    throw new Error(`WorkspaceReuseTimeout ${label}: ${last?.state} ${last?.verified_bytes}`);
}

async function seeding_address(engine: Engine, handle: number): Promise<string> {
    const snapshot = await wait_snapshot(
        engine,
        handle,
        "seed",
        (value) => value.listening && value.phase === "seeding"
    );
    assert(snapshot.bound_address);
    return snapshot.bound_address;
}

async function pause_and_resume(engine: Engine, handle: number): Promise<void> {
    unwrap(await engine.pause(handle));
    assert.equal(unwrap(await engine.snapshot(handle)).state, "paused");
    unwrap(await engine.resume(handle));
}

async function read_all(engine: Engine, handle: number): Promise<Uint8Array> {
    const chunks: Uint8Array[] = [];
    for (let offset = 0; offset < payload_bytes; offset += read_bytes) {
        chunks.push(
            unwrap(
                await engine.read(handle, {
                    file_index: 0,
                    length_bytes: read_bytes,
                    offset_bytes: BigInt(offset),
                })
            )
        );
    }
    return Buffer.concat(chunks);
}

async function transfer(peers: Peers, folder: string, round: number): Promise<number> {
    const { seeder, leecher } = peers;
    const source_path = join(folder, `source-${round}.bin`);
    const output_path = join(folder, `output-${round}.bin`);
    const payload = randomBytes(payload_bytes);
    await writeFile(source_path, payload);
    const torrent = unwrap(
        await seeder.create_torrent({ path: source_path, piece_length_bytes: piece_bytes })
    );
    const seed = unwrap(
        await seeder.start_seed({
            announce_trackers: false,
            listen_address: "127.0.0.1:0",
            source_path,
            torrent,
        })
    );
    await seeding_address(seeder, seed);
    await pause_and_resume(seeder, seed);
    unwrap(await leecher.set_rate_limits(limits(slow_bytes_s)));
    const download = unwrap(
        await leecher.start({
            dynamic_selection: true,
            keep_discovering: true,
            output_path,
            timeout_ms: 0xff_ff_ff_ff,
            torrent,
            transport: "tcp",
        })
    );
    unwrap(await leecher.connect_peer(download, await seeding_address(seeder, seed)));
    await wait_snapshot(leecher, download, "part", (value) => value.verified_bytes > 0n);
    unwrap(await leecher.pause(download));
    const partial = unwrap(await leecher.snapshot(download)).verified_bytes;
    assert(partial > 0n && partial < BigInt(payload_bytes), `partial ${partial}`);
    await pause_and_resume(seeder, seed);
    unwrap(await leecher.set_rate_limits(limits(-1)));
    unwrap(await leecher.resume(download));
    unwrap(await leecher.connect_peer(download, await seeding_address(seeder, seed)));
    await wait_snapshot(
        leecher,
        download,
        "whole",
        (value) => value.verified_bytes === BigInt(payload_bytes)
    );
    const expected = sha256(payload);
    assert.equal(sha256(await read_all(leecher, download)), expected);
    unwrap(await leecher.pause(download));
    assert.equal(sha256(await readFile(output_path)), expected);
    unwrap(await leecher.remove(download));
    unwrap(await seeder.remove(seed));
    return Number(partial);
}

const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const native_path = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const { create_engine } = await import(runtime === "bun" ? "../src/index.ts" : "../dist/index.js");
const folder = await mkdtemp(join(tmpdir(), "zt-reuse-"));
const engines = [
    await open_engine(create_engine, native_path),
    await open_engine(create_engine, native_path),
] as const;
try {
    for (let round = 0; round < rounds; round += 1) {
        const peers =
            round % 2 === 0
                ? { leecher: engines[1], seeder: engines[0] }
                : { leecher: engines[0], seeder: engines[1] };
        const partial = await transfer(peers, folder, round);
        process.stdout.write(
            `SDK workspace reuse ${runtime}: round ${round} paused at ${partial} bytes, hash matches\n`
        );
    }
} finally {
    await Promise.all(engines.map((engine) => engine.close()));
    await rm(folder, { force: true, recursive: true });
}
