import assert from "node:assert/strict";
import { access, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Alert, Engine } from "../src/index.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const piece_bytes = 16_384;
const unlimited_ms = 4_294_967_295;

type Fixture = {
    engine: Engine;
    root: string;
    source: string;
    torrent: Uint8Array;
    info_hash: string;
    first: Buffer;
    second: Buffer;
};

async function wait_for<T>(
    label: string,
    read: () => Promise<T>,
    accepts: (value: T) => boolean,
    timeout_ms = 20_000
): Promise<T> {
    const deadline = Date.now() + timeout_ms;
    for (;;) {
        const value = await read();
        if (accepts(value)) {
            return value;
        }
        assert(Date.now() < deadline, `${label}: ${JSON.stringify(value, bigint_text)}`);
        await delay(50);
    }
}

function bigint_text(_key: string, value: unknown): unknown {
    return typeof value === "bigint" ? value.toString() : value;
}

async function drain(engine: Engine, seen: Alert[]): Promise<Alert[]> {
    seen.push(...unwrap(await engine.pop_alerts()).alerts);
    return seen;
}

function fatal(alerts: readonly Alert[], handle: number): Alert[] {
    return alerts.filter(
        (alert) =>
            alert.handle === handle &&
            (alert.type === "torrent_error" ||
                alert.type === "file_error" ||
                alert.type === "metadata_failed")
    );
}

function download_options(fixture: Fixture, output_path: string) {
    return {
        defer_storage: true,
        dynamic_selection: true,
        magnet: `magnet:?xt=urn:btih:${fixture.info_hash}`,
        output_path,
        seed_after_download: {},
        timeout_ms: unlimited_ms,
        torrent: fixture.torrent,
    };
}

async function corrupted_full_check(fixture: Fixture): Promise<void> {
    const { engine } = fixture;
    const damaged = join(fixture.root, "damaged");
    await mkdir(damaged);
    const broken = Buffer.from(fixture.first);
    broken.writeUInt8(255 - broken.readUInt8(piece_bytes + 5), piece_bytes + 5);
    await writeFile(join(damaged, "a"), broken);
    await writeFile(join(damaged, "b"), fixture.second.subarray(0, 1000));
    const before = await readFile(join(damaged, "a"));
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            check_mode: "full",
            source_path: damaged,
            torrent: fixture.torrent,
        })
    );
    const status = await wait_for(
        "full check",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.state !== "checking_files" && value.state !== "checking_resume_data"
    );
    const piece_count = status.num_pieces;
    assert.equal(status.state, "downloading");
    assert.equal(status.error, null);
    assert.equal(status.is_seeding, false);
    assert.equal(status.pieces_verified, piece_count - 4);
    const availability = unwrap(await engine.availability(handle));
    assert.equal(availability.verified_piece_count, piece_count - 4);
    assert.equal(unwrap(await engine.have_piece(handle, 0)), true);
    assert.equal(unwrap(await engine.have_piece(handle, 1)), false);
    assert.deepEqual(await readFile(join(damaged, "a")), before);
    assert.equal((await readFile(join(damaged, "b"))).length, 1000);
    unwrap(await engine.remove(handle));
    await recheck_seed(fixture, damaged);
}

async function recheck_seed(fixture: Fixture, damaged: string): Promise<void> {
    const { engine } = fixture;
    await writeFile(join(damaged, "a"), fixture.first);
    await writeFile(join(damaged, "b"), fixture.second);
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            check_mode: "full",
            source_path: damaged,
            torrent: fixture.torrent,
        })
    );
    const seeding = await wait_for(
        "full check seeding",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.state === "seeding" && value.pieces_verified === value.num_pieces
    );
    assert.equal(seeding.is_seeding, true);
    const corrupt = Buffer.from(fixture.second);
    corrupt.writeUInt8(255 - corrupt.readUInt8(10), 10);
    await writeFile(join(damaged, "b"), corrupt);
    unwrap(await engine.force_recheck(handle));
    const rechecked = await wait_for(
        "force recheck on seed",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.state === "downloading"
    );
    assert.equal(rechecked.pieces_verified, rechecked.num_pieces - 1);
    assert.equal(rechecked.error, null);
    unwrap(await engine.remove(handle));
    console.log(`SDK Tofu full check ${runtime}: passed`);
}

async function missing_root(fixture: Fixture): Promise<void> {
    const { engine } = fixture;
    const output_path = join(fixture.root, "missing", "content");
    await mkdir(join(fixture.root, "missing"));
    const handle = unwrap(
        await engine.start({ ...download_options(fixture, output_path), resume_existing: true })
    );
    unwrap(await engine.admit_storage(handle));
    await wait_for(
        "missing root admission",
        async () => ({
            created: await access(join(output_path, "a")).then(
                () => true,
                () => false
            ),
            status: unwrap(await engine.torrent_status(handle)),
        }),
        (value) =>
            value.status.error !== null || (value.created && value.status.state === "downloading")
    );
    const status = unwrap(await engine.torrent_status(handle));
    assert.equal(status.error, null);
    await readFile(join(output_path, "a"));
    unwrap(await engine.remove(handle));
    console.log(`SDK Tofu missing resume root ${runtime}: passed`);
}

async function paused_check(fixture: Fixture, alerts: Alert[]): Promise<void> {
    const { engine } = fixture;
    const output_path = join(fixture.root, "paused");
    await mkdir(output_path);
    await writeFile(join(output_path, "a"), fixture.first);
    const handle = unwrap(await engine.start(download_options(fixture, output_path)));
    unwrap(await engine.pause(handle));
    unwrap(await engine.admit_storage(handle));
    const status = await wait_for(
        "paused check",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.paused && value.state !== "checking_files" && value.pieces_verified > 0
    );
    assert.equal(status.paused, true);
    assert.equal(status.state, "downloading");
    assert.equal(status.pieces_verified, Math.floor(fixture.first.length / piece_bytes));
    await delay(1500);
    const later = unwrap(await engine.torrent_status(handle));
    assert.equal(later.paused, true);
    await drain(engine, alerts);
    assert(alerts.some((alert) => alert.handle === handle && alert.type === "torrent_checked"));
    assert(!alerts.some((alert) => alert.handle === handle && alert.type === "torrent_resumed"));
    unwrap(await engine.remove(handle));
    console.log(`SDK Tofu paused check ${runtime}: passed`);
}

async function no_peers(fixture: Fixture, alerts: Alert[]): Promise<void> {
    const { engine } = fixture;
    const handles = [
        unwrap(
            await engine.start({
                ...download_options(fixture, join(fixture.root, "lonely")),
                keep_discovering: false,
            })
        ),
        unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btih:${fixture.info_hash}&x.pe=127.0.0.1:9`,
                output_path: join(fixture.root, "lonely-magnet"),
                timeout_ms: unlimited_ms,
            })
        ),
    ];
    unwrap(await engine.admit_storage(handles[0] as number));
    await delay(4000);
    await drain(engine, alerts);
    for (const handle of handles) {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null);
        assert.equal(status.paused, false);
        assert.equal(unwrap(await engine.snapshot(handle)).state, "running");
        assert.deepEqual(fatal(alerts, handle), []);
        unwrap(await engine.remove(handle));
    }
    console.log(`SDK Tofu no peers ${runtime}: passed`);
}

async function manual_redial(fixture: Fixture, alerts: Alert[]): Promise<void> {
    const { engine } = fixture;
    const seed = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            source_path: fixture.source,
            super_seeding: true,
            torrent: fixture.torrent,
        })
    );
    const ready = await wait_for(
        "super seed listening",
        async () => unwrap(await engine.snapshot(seed)),
        (value) => value.listening && value.bound_address !== null
    );
    const address = ready.bound_address as string;
    const output_path = join(fixture.root, "redial");
    const handle = unwrap(await engine.start(download_options(fixture, output_path)));
    unwrap(await engine.admit_storage(handle));
    const slow = { download_limit_bytes_s: 16_384, upload_limit_bytes_s: -1 };
    unwrap(await engine.set_rate_limits(slow, handle));
    unwrap(await engine.connect_peer(handle, address));
    const connected = await wait_for(
        "manual peer connected",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.num_peers > 0 || value.is_finished
    );
    assert.equal(connected.is_finished, false);
    unwrap(await engine.set_ip_filter([{ first: "127.0.0.1", flags: 1, last: "127.0.0.1" }]));
    await wait_for(
        "manual peer dropped",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.num_peers === 0
    );
    await delay(1000);
    unwrap(await engine.set_ip_filter([]));
    const unlimited = { download_limit_bytes_s: -1, upload_limit_bytes_s: -1 };
    unwrap(await engine.set_rate_limits(unlimited, handle));
    const done = await wait_for(
        "manual peer redial",
        async () => unwrap(await engine.torrent_status(handle)),
        (value) => value.is_finished,
        60_000
    );
    assert.equal(done.error, null);
    assert.deepEqual(await readFile(join(output_path, "a")), fixture.first);
    assert.deepEqual(await readFile(join(output_path, "b")), fixture.second);
    await drain(engine, alerts);
    assert.deepEqual(fatal(alerts, handle), []);
    unwrap(await engine.remove(handle));
    unwrap(await engine.remove(seed));
    console.log(`SDK Tofu manual peer redial ${runtime}: passed`);
}

async function run(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-tofu-${runtime}-`));
    const source = join(root, "content");
    await mkdir(source);
    const first = Buffer.from(Array.from({ length: piece_bytes * 3 + 777 }, (_, i) => i % 239));
    const second = Buffer.from(Array.from({ length: piece_bytes * 2 + 99 }, (_, i) => i % 233));
    await writeFile(join(source, "a"), first);
    await writeFile(join(source, "b"), second);
    const engine = unwrap(
        await module.create_engine({
            capacity: { active_transfers_max: 6, seed_peers_max: 16, transfers_max: 8 },
            native_path: addon,
            network_autostart: false,
        })
    );
    const alerts: Alert[] = [];
    try {
        unwrap(
            await engine.apply_settings({
                alert_mask: module.alert_mask(["error", "status", "storage"]),
            })
        );
        const torrent = unwrap(
            await engine.create_torrent({ path: source, piece_length_bytes: piece_bytes })
        );
        const inspector = unwrap(await module.create_inspector());
        const { info_hash } = unwrap(inspector.inspect(torrent));
        const fixture = { engine, first, info_hash, root, second, source, torrent };
        await missing_root(fixture);
        await paused_check(fixture, alerts);
        await no_peers(fixture, alerts);
        await corrupted_full_check(fixture);
        await manual_redial(fixture, alerts);
    } finally {
        unwrap(await engine.close());
        await rm(root, { force: true, recursive: true });
    }
}

await run();
