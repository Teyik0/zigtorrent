import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { create_engine } from "@zigtorrent/sdk";
import type { Engine, SeedOptions } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const encoder = new TextEncoder();

function torrent(payload: Uint8Array): Uint8Array {
    const hash = createHash("sha1").update(payload).digest();
    const head = encoder.encode(
        `d8:announce26:udp://127.0.0.1:9/announce4:infod6:lengthi${payload.length}e` +
            "4:name1:a12:piece lengthi16384e6:pieces20:"
    );
    const tail = encoder.encode("ee");
    const bytes = new Uint8Array(head.length + hash.length + tail.length);
    bytes.set(head);
    bytes.set(hash, head.length);
    bytes.set(tail, head.length + hash.length);
    return bytes;
}

async function seeding(engine: Engine, handle: number): Promise<void> {
    for (let attempt = 0; attempt < 2000; attempt += 1) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed");
        if (snapshot.listening && snapshot.phase === "seeding") {
            return;
        }
        await delay(2);
    }
    throw new Error("SeedTimeout");
}

async function filters(engine: Engine): Promise<void> {
    const status = unwrap(
        await engine.set_ip_filter([
            { first: "203.0.113.0", flags: 1, last: "203.0.113.255" },
            { first: "203.0.113.7", flags: 0, last: "203.0.113.7" },
            { first: "2001:db8::", flags: 1, last: "2001:db8::ffff" },
        ])
    );
    assert.equal(status.ranges_count, 3);
    const ports = unwrap(await engine.set_port_filter([{ first: 1, flags: 1, last: 1023 }]));
    assert.equal(ports.port_rules_count, 1);
    assert(ports.revision > status.revision);
    const filtered = unwrap(
        await engine.start({
            magnet: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
            output_path: join(tmpdir(), "zigtorrent-filter-utp"),
            transport: "utp",
        })
    );
    unwrap(await engine.remove(filtered));
    assert.equal(unwrap(await engine.set_ip_filter([])).ranges_count, 0);
    assert.equal(unwrap(await engine.set_port_filter([])).port_rules_count, 0);
    const invalid = await engine.set_ip_filter([{ first: "1.0.0.0", flags: 4, last: "1.0.0.1" }]);
    assert.equal(invalid.error?.code, "InvalidIpFilterFlags");
}

async function classes(engine: Engine): Promise<void> {
    const global = unwrap(await engine.set_peer_class("global", { upload_limit_bytes_s: 8192 }));
    assert.equal(global.upload_limit_bytes_s, 8192);
    assert.equal(unwrap(await engine.rate_limits()).upload_limit_bytes_s, 8192);
    assert.equal(unwrap(await engine.peer_class("local")).ignore_unchoke_slots, true);
    const tcp = unwrap(await engine.set_peer_class("tcp", { download_priority: 3 }));
    assert.equal(tcp.download_priority, 3);
    unwrap(await engine.set_peer_class("global", {}));
}

async function state_filters(engine: Engine): Promise<void> {
    unwrap(await engine.set_ip_filter([{ first: "198.51.100.0", flags: 1, last: "198.51.100.9" }]));
    unwrap(await engine.set_port_filter([{ first: 2000, flags: 1, last: 2100 }]));
    unwrap(await engine.set_peer_class("utp", { upload_priority: 4 }));
    const saved = unwrap(await engine.save_state());
    unwrap(await engine.set_ip_filter([]));
    unwrap(await engine.set_port_filter([]));
    unwrap(await engine.set_peer_class("utp", {}));
    unwrap(await engine.load_state(saved));
    const restored = unwrap(await engine.ip_filter_snapshot());
    assert.equal(restored.ranges_count, 1);
    assert.equal(restored.port_rules_count, 1);
    assert.equal(unwrap(await engine.peer_class("utp")).upload_priority, 4);
    unwrap(await engine.set_ip_filter([]));
    unwrap(await engine.set_port_filter([]));
    unwrap(await engine.set_peer_class("utp", {}));
}

async function read_piece_alert(engine: Engine, handle: number): Promise<number> {
    for (let attempt = 0; attempt < 2000; attempt += 1) {
        const batch = unwrap(await engine.pop_alerts());
        for (const alert of batch.alerts) {
            if (alert.type === "read_piece" && alert.handle === handle) {
                assert.equal(alert.error, null);
                return alert.piece_index;
            }
        }
        await delay(2);
    }
    throw new Error("ReadPieceTimeout");
}

async function posted_alerts(engine: Engine, handle: number): Promise<void> {
    assert(unwrap(await engine.post_torrent_updates()) >= 1);
    unwrap(await engine.post_session_stats());
    unwrap(await engine.post_dht_stats());
    const seen = new Set<string>();
    for (let attempt = 0; attempt < 200 && seen.size < 3; attempt += 1) {
        for (const alert of unwrap(await engine.pop_alerts()).alerts) {
            if (alert.type === "state_update" && alert.handle === handle) {
                assert.equal(alert.status.state, "seeding");
                assert.equal(alert.status.progress, 1);
                seen.add(alert.type);
            } else if (alert.type === "session_stats") {
                assert.equal(alert.counters["ses.num_seeding_torrents"] >= 1n, true);
                assert.equal(typeof alert.counters["dht.dht_bytes_out"], "bigint");
                seen.add(alert.type);
            } else if (alert.type === "dht_stats") {
                assert.equal(alert.stats.torrents, 0);
                seen.add(alert.type);
            }
        }
        await delay(2);
    }
    assert.deepEqual([...seen].sort(), ["dht_stats", "session_stats", "state_update"]);
}

async function pieces(engine: Engine, directory: string): Promise<void> {
    const payload = encoder.encode("piece api payload");
    await writeFile(join(directory, "p"), payload);
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            source_path: join(directory, "p"),
            torrent: torrent(payload),
        })
    );
    await seeding(engine, handle);
    await posted_alerts(engine, handle);
    assert.equal(unwrap(await engine.have_piece(handle, 0)), true);
    assert.deepEqual(unwrap(await engine.file_progress(handle)), [BigInt(payload.length)]);
    assert.deepEqual([...unwrap(await engine.piece_priorities(handle))], [4]);
    assert.equal(unwrap(await engine.piece_priority(handle, 0)), 4);
    assert.equal(unwrap(await engine.sequential_download(handle)), false);
    assert.deepEqual([...unwrap(await engine.read_piece_data(handle, 0))], [...payload]);
    assert.equal(unwrap(await engine.download_queue(handle)), null);
    assert.equal(unwrap(await engine.piece_availability(handle)), null);
    unwrap(await engine.read_piece(handle, 0));
    assert.equal(await read_piece_alert(engine, handle), 0);
    assert.equal(unwrap(await engine.upload_mode(handle)), false);
    unwrap(await engine.set_upload_mode(handle, true));
    assert.equal(unwrap(await engine.upload_mode(handle)), true);
    const denied = await engine.set_sequential_download(handle, true);
    assert.equal(denied.error?.code, "InvalidEngineOperation");
    assert.equal((await engine.have_piece(handle, 1)).error?.code, "InvalidPieceIndex");
    unwrap(await engine.remove(handle));
}

async function resume_and_checks(engine: Engine, directory: string): Promise<void> {
    const payload = encoder.encode("abc");
    await writeFile(join(directory, "a"), payload);
    const options: SeedOptions = {
        announce_trackers: false,
        source_path: join(directory, "a"),
        torrent: torrent(payload),
    };
    const first = unwrap(await engine.start_seed(options));
    await seeding(engine, first);
    const saved = unwrap(await engine.save_resume_data(first));
    const text = new TextDecoder("latin1").decode(saved);
    assert(text.includes("11:file-format22:libtorrent resume file"));
    assert(text.includes("10:file sizes"));
    assert(text.includes("4:infod6:lengthi3e"));
    assert(text.includes("13:last_download"));
    assert(text.includes("12:auto_managedi0e"));
    unwrap(await engine.remove(first));
    const restored = unwrap(await engine.start_seed({ ...options, resume_data: saved }));
    await seeding(engine, restored);
    const second = unwrap(await engine.start_seed({ ...options, choking: {}, seed_mode: true }));
    await seeding(engine, second);
    const checking = unwrap(await engine.force_recheck(restored));
    assert.equal(checking.state, "checking");
    const queued = unwrap(await engine.force_recheck(second, 7));
    assert(queued.state === "queued" || queued.state === "checking");
    assert.equal(queued.priority, 7);
    for (let attempt = 0; attempt < 2000; attempt += 1) {
        const left = unwrap(await engine.check_position(restored));
        const right = unwrap(await engine.check_position(second));
        if (left === null && right === null) {
            break;
        }
        await delay(2);
    }
    assert.equal(unwrap(await engine.check_position(second)), null);
    await seeding(engine, restored);
    await seeding(engine, second);
    unwrap(await engine.remove(second));
    const wrong = await engine.start_seed({
        ...options,
        resume_data: encoder.encode(
            "d11:file-format22:libtorrent resume file9:info-hash20:aaaaaaaaaaaaaaaaaaaae"
        ),
    });
    assert.equal(wrong.error?.code, "ResumeInfoHashMismatch");
    unwrap(await engine.set_resume_directory(directory));
}

async function run(addon: string): Promise<void> {
    const directory = await mkdtemp(join(tmpdir(), "zt-session-controls-"));
    let engine: Engine | undefined;
    try {
        engine = unwrap(await create_engine({ native_path: addon, network_autostart: false }));
        await filters(engine);
        await classes(engine);
        await state_filters(engine);
        await pieces(engine, directory);
        const mapping = await engine.port_mapping_start({
            enable_natpmp: false,
            enable_pcp: false,
            enable_upnp: false,
            gateway: "127.0.0.1:5351",
            local_address: "127.0.0.1:0",
            tcp_port: 6881,
        });
        assert.equal(mapping.error?.code, "InvalidPortMappingOptions");
        assert.equal(unwrap(await engine.port_mapping_stop()).phase, "stopped");
        await resume_and_checks(engine, directory);
        unwrap(await engine.close());
        engine = undefined;
        const hash = createHash("sha1")
            .update(encoder.encode("d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:"))
            .update(createHash("sha1").update("abc").digest())
            .update(encoder.encode("e"))
            .digest("hex");
        const written = await readFile(join(directory, `${hash}.resume`));
        assert(written.includes(encoder.encode("libtorrent resume file")));
    } finally {
        await engine?.close();
        await rm(directory, { force: true, recursive: true });
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
await run(addon);
console.log(JSON.stringify({ case: "session-controls", result: "passed", runtime }));
