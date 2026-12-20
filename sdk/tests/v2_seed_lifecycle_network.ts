import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { connect } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TorrentStatus, TransferSnapshot } from "../src/index.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const piece_bytes = 16_384;
const deadline_ms = 20_000;
const encoder = new TextEncoder();

async function wait_for<T>(label: string, read: () => Promise<T>, accepts: (value: T) => boolean) {
    const deadline = Date.now() + deadline_ms;
    for (;;) {
        const value = await read();
        if (accepts(value)) {
            return value;
        }
        assert(Date.now() < deadline, `${label}: ${JSON.stringify(value, bigint_text)}`);
        await delay(20);
    }
}

function bigint_text(_key: string, value: unknown): unknown {
    return typeof value === "bigint" ? value.toString() : value;
}

function snapshot_of(engine: Engine, handle: number): () => Promise<TransferSnapshot> {
    return async () => unwrap(await engine.snapshot(handle));
}

function status_of(engine: Engine, handle: number): () => Promise<TorrentStatus> {
    return async () => unwrap(await engine.torrent_status(handle));
}

function seeding(snapshot: TransferSnapshot): boolean {
    assert.notEqual(snapshot.state, "failed");
    return snapshot.listening && snapshot.phase === "seeding";
}

function file_bytes(length: number, salt: number): Buffer {
    const bytes = Buffer.alloc(length);
    for (let index = 0; index < length; index += 1) {
        bytes[index] = (index * 7 + salt) % 251;
    }
    return bytes;
}

type Content = { path: string; first: Buffer; second: Buffer; torrent: Uint8Array };

async function content(
    engine: Engine,
    path: string,
    version: "v2" | "hybrid",
    salt: number
): Promise<Content> {
    await mkdir(path, { recursive: true });
    const first = file_bytes(3 * piece_bytes + 100, salt);
    const second = file_bytes(1000, salt + 1);
    await writeFile(join(path, "a"), first);
    await writeFile(join(path, "b"), second);
    const torrent = unwrap(
        await engine.create_torrent({ path, piece_length_bytes: piece_bytes, version })
    );
    return { first, path, second, torrent };
}

async function full_check(engine: Engine, root: string, version: "v2" | "hybrid") {
    const fixture = await content(engine, join(root, `check-${version}`), version, 3);
    const broken = Buffer.from(fixture.first);
    broken.writeUInt8(255 - broken.readUInt8(piece_bytes + 5), piece_bytes + 5);
    await writeFile(join(fixture.path, "a"), broken);
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            check_mode: "full",
            source_path: fixture.path,
            torrent: fixture.torrent,
        })
    );
    const partial = await wait_for(
        "v2 full check",
        status_of(engine, handle),
        (value) => value.paused && value.pieces_verified !== 0
    );
    assert.equal(partial.error, null);
    assert.equal(partial.is_seeding, false);
    assert.equal(partial.pieces_verified, partial.num_pieces - 1);
    assert.equal(unwrap(await engine.have_piece(handle, 0)), true);
    assert.equal(unwrap(await engine.have_piece(handle, 1)), false);
    assert.deepEqual(await readFile(join(fixture.path, "a")), broken);
    await writeFile(join(fixture.path, "a"), fixture.first);
    unwrap(await engine.force_recheck(handle));
    await wait_for(
        "v2 force recheck",
        status_of(engine, handle),
        (value) => value.paused && value.pieces_verified === value.num_pieces
    );
    unwrap(await engine.resume(handle));
    await wait_for("v2 checked seed", snapshot_of(engine, handle), seeding);
    unwrap(await engine.remove(handle));
}

function handshake(info_hash: Buffer): Buffer {
    const reserved = Buffer.alloc(8);
    reserved[5] = 0x10;
    return Buffer.concat([
        Buffer.from([19]),
        Buffer.from("BitTorrent protocol"),
        reserved,
        info_hash,
        Buffer.alloc(20, 7),
    ]);
}

function extension_handshake(buffer: Buffer): Buffer | null {
    let offset = 68;
    while (buffer.length >= offset + 4) {
        const length = buffer.readUInt32BE(offset);
        if (buffer.length < offset + 4 + length) {
            return null;
        }
        if (length >= 2 && buffer[offset + 4] === 20 && buffer[offset + 5] === 0) {
            return buffer.subarray(offset + 6, offset + 4 + length);
        }
        offset += 4 + length;
    }
    return null;
}

async function offers_pex(address: string, info_hash: string): Promise<boolean> {
    const separator = address.lastIndexOf(":");
    const host = address.slice(0, separator);
    const port = Number(address.slice(separator + 1));
    const payload = await new Promise<Buffer>((done, fail) => {
        const socket = connect({ host, port });
        let received = Buffer.alloc(0);
        const timer = setTimeout(() => {
            socket.destroy();
            fail(new Error("ExtensionHandshakeTimeout"));
        }, 5000);
        socket.on("connect", () => {
            socket.write(handshake(Buffer.from(info_hash.slice(0, 40), "hex")));
        });
        socket.on("data", (chunk: Buffer) => {
            received = Buffer.concat([received, chunk]);
            const found = extension_handshake(received);
            if (found !== null) {
                clearTimeout(timer);
                socket.destroy();
                done(found);
            }
        });
        socket.on("error", (error) => {
            clearTimeout(timer);
            fail(error);
        });
    });
    return payload.includes(encoder.encode("ut_pex"));
}

function with_disabled_pex(resume_data: Uint8Array): Uint8Array {
    const text = Buffer.from(resume_data);
    const key = Buffer.from("11:disable_pexi0e");
    const at = text.indexOf(key);
    assert(at >= 0, "resume data carries disable_pex");
    text[at + key.length - 2] = "1".charCodeAt(0);
    return new Uint8Array(text);
}

async function seed_ready(engine: Engine, fixture: Content, resume_data?: Uint8Array) {
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            source_path: fixture.path,
            torrent: fixture.torrent,
            ...(resume_data === undefined ? {} : { resume_data }),
        })
    );
    const ready = await wait_for("seed ready", snapshot_of(engine, handle), seeding);
    assert(ready.bound_address);
    return { address: ready.bound_address, handle };
}

async function disabled_pex(engine: Engine, root: string, version: "v2" | "hybrid") {
    const fixture = await content(engine, join(root, `pex-${version}`), version, 5);
    const open = await seed_ready(engine, fixture);
    const { info_hash } = unwrap(await engine.metadata(open.handle));
    assert.equal(await offers_pex(open.address, info_hash), true);
    const saved = unwrap(await engine.save_resume_data(open.handle));
    unwrap(await engine.remove(open.handle));
    const closed = await seed_ready(engine, fixture, with_disabled_pex(saved));
    assert.equal(await offers_pex(closed.address, info_hash), false);
    unwrap(await engine.remove(closed.handle));
}

async function paused_auto_seed_releases(engine: Engine, root: string) {
    const fixture = await content(engine, join(root, "auto-source"), "hybrid", 7);
    const source = await seed_ready(engine, fixture);
    const output_path = join(root, "auto-output");
    const handle = unwrap(
        await engine.start_v2({
            output_path,
            peer_address: source.address,
            seed_after_download: {},
            timeout_ms: deadline_ms,
            torrent: fixture.torrent,
        })
    );
    await wait_for("v2 auto seed", snapshot_of(engine, handle), seeding);
    unwrap(await engine.pause(handle));
    const other = await content(engine, join(root, "auto-other"), "v2", 9);
    const third = await seed_ready(engine, other);
    const range = { file_index: 0, length_bytes: 1000, offset_bytes: 0n };
    assert.equal((await engine.read(handle, range)).error?.code, "ActiveTransfersExhausted");
    unwrap(await engine.remove(third.handle));
    const paused_bytes = Buffer.from(unwrap(await engine.read(handle, range)));
    assert.deepEqual(paused_bytes, fixture.first.subarray(0, 1000));
    unwrap(await engine.resume(handle));
    await wait_for("v2 auto seed resumed", snapshot_of(engine, handle), seeding);
    unwrap(await engine.remove(handle));
    unwrap(await engine.remove(source.handle));
}

async function running_set(engine: Engine, handles: readonly number[]): Promise<number[]> {
    unwrap(await engine.session_stats());
    const running: number[] = [];
    for (const handle of handles) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed");
        if (snapshot.state === "running") {
            running.push(handle);
        }
    }
    return running;
}

async function idle_rotation(engine: Engine, root: string) {
    const handles: number[] = [];
    for (let index = 0; index < 3; index += 1) {
        const fixture = await content(engine, join(root, `idle-${index}`), "v2", 11 + index);
        handles.push(
            unwrap(
                await engine.start_seed({
                    announce_trackers: false,
                    source_path: fixture.path,
                    torrent: fixture.torrent,
                })
            )
        );
    }
    unwrap(
        await engine.apply_settings({
            active_seeds: 4,
            auto_manage_startup: 0,
            dont_count_slow_torrents: true,
        })
    );
    for (const handle of handles) {
        unwrap(await engine.set_auto_managed(handle, true));
    }
    const seen = new Set<number>();
    const deadline = Date.now() + deadline_ms;
    while (seen.size < handles.length && Date.now() < deadline) {
        const running = await running_set(engine, handles);
        assert(running.length <= 2);
        for (const handle of running) {
            seen.add(handle);
        }
        await delay(50);
    }
    assert.equal(seen.size, handles.length);
    unwrap(await engine.apply_settings({ auto_manage_startup: 60 }));
    for (const handle of handles) {
        unwrap(await engine.remove(handle));
    }
}

async function run(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-v2-seed-lifecycle-${runtime}-`));
    const engine = unwrap(
        await module.create_engine({
            capacity: {
                active_transfers_max: 2,
                files_capacity: 16,
                max_metadata_size: 65_536,
                transfers_max: 8,
            },
            native_path: addon,
            network_autostart: false,
        })
    );
    try {
        await full_check(engine, root, "v2");
        await full_check(engine, root, "hybrid");
        await disabled_pex(engine, root, "v2");
        await disabled_pex(engine, root, "hybrid");
        await paused_auto_seed_releases(engine, root);
        await idle_rotation(engine, root);
        console.log(JSON.stringify({ result: "v2 seed lifecycle passed", runtime }));
    } finally {
        unwrap(await engine.close());
        await rm(root, { force: true, recursive: true });
    }
}

await run();
