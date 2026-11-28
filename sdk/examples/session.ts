// A libtorrent-style client session built the idiomatic ZigTorrent Engine way.
//
// Run it under either runtime. It needs nothing but the built addon in sdk/native:
//
//     bun sdk/examples/session.ts
//     node sdk/examples/session.ts
//
// It runs fully on loopback. A child process (the "remote peer") creates two torrents with
// the SDK creation API and seeds them. This process is the client. It adds one torrent from
// .torrent bytes and one from a magnet, then downloads both, streams a range, exercises the
// live controls and persists the session. It then restarts the engine from the saved state
// and resume data. Finally a second child downloads the content back from the restarted
// client to prove that it still seeds.
//
// Each process can open only one Engine at a time (EngineAlreadyOpen), so the remote peer
// runs as a child process.

import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import {
    type Alert,
    alert_mask,
    create_engine,
    create_inspector,
    type DownloadOptions,
    type Engine,
    type EngineCapacity,
    type Result,
    type SessionSettings,
    type TorrentStatus,
} from "@zigtorrent/sdk";

const script_path = fileURLToPath(import.meta.url);
const unsafe_path_characters = /[/\\\0:]/u;
const runtime = typeof Bun === "undefined" ? "node" : "bun";

// Sizing is fixed when the engine opens; nothing grows later.
const capacity: EngineCapacity = {
    active_transfers_max: 8, // heavy workspaces: running torrents at once
    files_capacity: 4096,
    seed_peers_max: 16, // peers per seeding torrent
    transfers_max: 64, // loaded torrents (light slots; 4096 max)
};

// Session settings. DHT, LSD and port mapping are OFF unless ZT_EXAMPLE_NETWORK=1, so the
// verified loopback run never touches the LAN or a gateway. A real client turns them on.
function session_settings(enable_network: boolean): SessionSettings {
    return {
        // Native auto-management: the engine starts and stops auto-managed torrents.
        active_downloads: 3,
        active_limit: 8,
        active_seeds: 5,
        // The default alert mask is "error" only. Ask for what the UI consumes.
        alert_mask: alert_mask([
            "error",
            "status",
            "storage",
            "tracker",
            "file_progress",
            "ip_block",
            "performance_warning",
        ]),
        connections_limit: 200,
        enable_dht: enable_network,
        enable_lsd: enable_network, // true starts LSD, as in libtorrent
        enable_natpmp: enable_network, // the engine then maps the listen ports automatically
        enable_upnp: enable_network,
        zt_enable_pcp: enable_network,
        // A proxy would go here too, e.g. proxy_type: "socks5", proxy_hostname, proxy_port,
        // proxy_peer_connections: true, zt_proxy_require: true (fail closed).
    };
}

// Unwraps a Result, or throws with the engine's typed error code.
function ok<T>(result: Result<T>, label: string): T {
    if (result.error !== null) {
        throw new Error(`${label}: ${result.error.code} ${result.error.message}`);
    }
    return result.data;
}

function log(event: string, fields: Record<string, unknown> = {}): void {
    const replacer = (_key: string, value: unknown) =>
        typeof value === "bigint" ? value.toString() : value;
    process.stdout.write(`${JSON.stringify({ event, runtime, ...fields }, replacer)}\n`);
}

function sha1(bytes: Uint8Array): string {
    return createHash("sha1").update(bytes).digest("hex");
}

// Download options shared by every new torrent. `start` covers .torrent bytes and magnets,
// and the handle keeps seeding after completion. A complete torrent restored after a restart
// uses start_seed instead (Session.add_seed).
function download_options(output_path: string): Omit<DownloadOptions, "magnet"> {
    return {
        defer_storage: true, // metadata first, files only after admit_storage()
        dynamic_selection: true, // live file priorities and streaming reservations
        keep_discovering: true, // keep looking for late peers
        output_path,
        seed_after_download: {}, // the same handle keeps seeding on the shared listener
        timeout_ms: 4_294_967_295, // the default overall budget is only 30 s
    };
}

// ---------------------------------------------------------------------------------------
// The client session: one engine, one alert pump, a map from info hash to handle.
// ---------------------------------------------------------------------------------------

type Torrent = { info_hash: string; name: string; output_path: string; torrent?: Uint8Array };

class Session {
    readonly engine: Engine;
    readonly by_hash = new Map<string, number>();
    readonly torrents = new Map<number, Torrent>();
    readonly status = new Map<number, TorrentStatus>();
    readonly alerts: Alert[] = [];
    readonly dirty = new Set<number>();
    on_alert: ((alert: Alert) => Promise<void>) | null = null;
    ticks = 0;
    tick_ms_total = 0;

    constructor(engine: Engine) {
        this.engine = engine;
    }

    static async open(enable_network: boolean, state?: Uint8Array): Promise<Session> {
        const engine = ok(await create_engine({ capacity }), "create_engine");
        if (state) {
            ok(await engine.load_state(state), "load_state"); // settings, filters, DHT state
        }
        ok(await engine.apply_settings(session_settings(enable_network)), "apply_settings");
        ok(
            await engine.set_rate_limits({
                download_limit_bytes_s: 4_194_304,
                upload_limit_bytes_s: -1,
            }),
            "global rate"
        );
        return new Session(engine);
    }

    // One listener for every torrent: TCP and uTP share this port. It can be opened or
    // changed at any time; running seeds and downloads move to the new listener.
    async listen(address: string): Promise<string> {
        const tcp = ok(await this.engine.listen_tcp({ listen_address: address }), "listen_tcp");
        return tcp.bound_address ?? "";
    }

    // The DHT node is shared by all non-private torrents. On the listener's port it shares
    // the uTP socket (one UDP socket per interface, like libtorrent), so NAT mapping covers it.
    async start_dht(address: string): Promise<void> {
        ok(await this.engine.dht_start({ listen_address: address }), "dht_start");
    }

    async add(magnet: string, item: Torrent, extra: Partial<DownloadOptions> = {}) {
        const existing = this.by_hash.get(item.info_hash);
        if (existing !== undefined) {
            return existing; // the app keys torrents by info hash, the engine by handle
        }
        const options: DownloadOptions = {
            ...download_options(item.output_path),
            ...extra,
            magnet,
            ...(item.torrent ? { torrent: item.torrent } : {}),
        };
        return this.track(item, ok(await this.engine.start(options), `start ${item.name}`));
    }

    // Restart path for a COMPLETE torrent: start_seed with the stored .torrent bytes and resume
    // data. Matching file sizes and mtimes skip the full recheck. Paused or queued seeds give
    // their workspace back, so the native queue rotates them through active_transfers_max.
    async add_seed(item: Torrent & { torrent: Uint8Array }, resume_data?: Uint8Array) {
        const existing = this.by_hash.get(item.info_hash);
        if (existing !== undefined) {
            return existing;
        }
        const handle = ok(
            await this.engine.start_seed({
                source_path: item.output_path,
                torrent: item.torrent,
                ...(resume_data ? { resume_data } : {}),
            }),
            `start_seed ${item.name}`
        );
        return this.track(item, handle);
    }

    private async track(item: Torrent, handle: number): Promise<number> {
        ok(await this.engine.set_auto_managed(handle, true), "set_auto_managed");
        this.by_hash.set(item.info_hash, handle);
        this.torrents.set(handle, item);
        this.dirty.add(handle);
        return handle;
    }

    async remove(handle: number): Promise<void> {
        ok(await this.engine.remove(handle), "remove");
        const item = this.torrents.get(handle);
        if (item) {
            this.by_hash.delete(item.info_hash);
        }
        this.torrents.delete(handle);
        this.status.delete(handle);
    }

    // One UI tick. The engine runs its own one-second tick (alerts, auto-managed queue, seed
    // limits), so this only drains alerts; nothing stalls when the app stops calling.
    async tick(): Promise<void> {
        const started = performance.now();
        const batch = ok(await this.engine.pop_alerts(), "pop_alerts");
        for (const alert of batch.alerts) {
            this.alerts.push(alert);
            if (alert.handle !== 0) {
                this.dirty.add(alert.handle);
            }
            await this.on_alert?.(alert);
        }
        // Refresh status only for torrents that changed. torrent_status is O(1) natively;
        // issue the calls together so the SDK pipelines them through the command slots.
        const changed = [...this.dirty].filter((handle) => this.torrents.has(handle));
        const results = await Promise.all(changed.map((h) => this.engine.torrent_status(h)));
        results.forEach((status, index) => {
            if (status.error === null) {
                this.status.set(changed[index] as number, status.data);
            }
        });
        this.dirty.clear();
        this.ticks += 1;
        this.tick_ms_total += performance.now() - started;
    }

    async until(label: string, done: () => boolean | Promise<boolean>, timeout_ms = 30_000) {
        const deadline = Date.now() + timeout_ms;
        while (!(await done())) {
            if (Date.now() > deadline) {
                for (const handle of this.torrents.keys()) {
                    log("timeout_snapshot", {
                        handle,
                        policy: await this.engine.file_policy(handle),
                        snapshot: await this.engine.snapshot(handle),
                    });
                }
                throw new Error(`Timeout waiting for ${label}`);
            }
            await this.tick();
            await new Promise((resolve) => setTimeout(resolve, 20));
        }
    }

    // A 100% downloaded torrent that is flushed to disk.
    async finished(handle: number): Promise<boolean> {
        this.dirty.add(handle);
        await this.tick();
        const snapshot = ok(await this.engine.snapshot(handle), "snapshot");
        if (snapshot.state === "failed") {
            throw new Error(`torrent ${handle} failed: ${snapshot.error.code}`);
        }
        return snapshot.state === "complete" && snapshot.verified_bytes === snapshot.total_bytes;
    }
}

// Paths come from untrusted metadata. Validate them before admitting storage.
async function admit_after_validation(session: Session, handle: number): Promise<void> {
    const metadata = ok(await session.engine.metadata(handle), "metadata");
    for (const file of metadata.files) {
        for (const part of file.path) {
            const bad = part === "" || part === "." || part === "..";
            if (bad || unsafe_path_characters.test(part)) {
                await session.remove(handle);
                throw new Error(`rejected unsafe path ${file.path.join("/")}`);
            }
        }
    }
    ok(await session.engine.admit_storage(handle), "admit_storage");
    log("storage_admitted", { files: metadata.files.length, handle });
}

// Streaming: reserve a range (raises its priority), wait for a flush fence covering it,
// then read authenticated bytes from disk.
async function read_range(
    session: Session,
    handle: number,
    file_index: number,
    length: number
): Promise<Uint8Array> {
    const { engine } = session;
    const range = { file_index, length_bytes: BigInt(length), offset_bytes: 0n };
    const reservation = ok(
        await engine.reserve_range(handle, { ...range, ttl_ms: 60_000 }),
        "reserve_range"
    );
    const fence = ok(
        await engine.request_read_fence(handle, reservation.token),
        "request_read_fence"
    );
    await session.until("read fence", async () => {
        const state = ok(await engine.read_fence(handle, fence.ticket), "read_fence");
        if (state.status === "failed" || state.status === "cancelled") {
            throw new Error(`fence ${state.status}`);
        }
        return state.status === "ready";
    });
    const bytes = ok(
        await engine.read_reserved(handle, {
            fence: fence.ticket,
            length_bytes: BigInt(length),
            offset_bytes: 0n,
            reservation: reservation.token,
        }),
        "read_reserved"
    );
    ok(await engine.release_range(handle, reservation.token), "release_range");
    return bytes;
}

// ---------------------------------------------------------------------------------------
// The remote peer (child process): seeds or downloads on its own engine.
// ---------------------------------------------------------------------------------------

type PeerJob =
    | { role: "seed"; root: string }
    | { role: "leech"; magnet: string; output_path: string };

async function run_peer(job: PeerJob): Promise<void> {
    const engine = ok(await create_engine({ capacity: { transfers_max: 4 } }), "peer engine");
    ok(await engine.apply_settings(session_settings(false)), "peer settings");
    const address = ok(
        await engine.listen_tcp({ listen_address: "127.0.0.1:0" }),
        "peer listen"
    ).bound_address;
    if (job.role === "seed") {
        const results: Record<string, string> = {};
        for (const name of ["album", "clip.bin"]) {
            const source_path = join(job.root, "source", name);
            const torrent = ok(
                await engine.create_torrent({ path: source_path, piece_length_bytes: 16_384 }),
                "create_torrent"
            );
            const torrent_path = join(job.root, `${name}.torrent`);
            await writeFile(torrent_path, torrent);
            ok(
                await engine.start_seed({ announce_trackers: false, source_path, torrent }),
                "start_seed"
            );
            results[name] = torrent_path;
        }
        process.stdout.write(`${JSON.stringify({ ready: address, torrents: results })}\n`);
    } else {
        await mkdir(join(job.output_path, ".."), { recursive: true });
        const handle = ok(
            await engine.start({
                magnet: job.magnet,
                output_path: job.output_path,
                timeout_ms: 60_000,
            }),
            "leech start"
        );
        for (;;) {
            ok(await engine.pop_alerts(), "leech alerts");
            const snapshot = ok(await engine.snapshot(handle), "leech snapshot");
            if (snapshot.state === "failed") {
                throw new Error(`leech failed: ${snapshot.error.code}`);
            }
            if (snapshot.state === "complete") {
                break;
            }
            await new Promise((resolve) => setTimeout(resolve, 20));
        }
        process.stdout.write(`${JSON.stringify({ complete: true, ready: address })}\n`);
    }
    // Serve until the parent closes stdin, then close the engine cleanly.
    await new Promise<void>((resolve) => {
        process.stdin.on("end", resolve);
        process.stdin.resume();
    });
    ok(await engine.close(), "peer close");
}

type PeerProcess = { child: ChildProcess; first_line: Promise<Record<string, unknown>> };

function spawn_peer(job: PeerJob): PeerProcess {
    const child = spawn(process.execPath, [script_path, "--peer", JSON.stringify(job)], {
        stdio: ["pipe", "pipe", "inherit"],
    });
    const lines = createInterface({ input: child.stdout as NodeJS.ReadableStream });
    const first_line = new Promise<Record<string, unknown>>((resolve, reject) => {
        lines.once("line", (line) => resolve(JSON.parse(line) as Record<string, unknown>));
        child.once("exit", (code) => reject(new Error(`peer exited early with ${code}`)));
    });
    return { child, first_line };
}

async function stop_peer(peer: PeerProcess): Promise<void> {
    const exited = new Promise<number | null>((resolve) => peer.child.once("exit", resolve));
    peer.child.stdin?.end();
    const code = await exited;
    if (code !== 0) {
        throw new Error(`peer exited with ${code}`);
    }
}

// ---------------------------------------------------------------------------------------
// The client.
// ---------------------------------------------------------------------------------------

async function write_content(root: string): Promise<Map<string, Uint8Array>> {
    const files = new Map<string, Uint8Array>();
    const fill = (length: number, seed: number) =>
        Uint8Array.from({ length }, (_, index) => (index * 31 + seed) % 251);
    files.set("album/track1.bin", fill(1_200_000, 1));
    files.set("album/extras/notes.txt", new TextEncoder().encode("liner notes\n".repeat(500)));
    files.set("album/track2.bin", fill(300_000, 7));
    files.set("clip.bin", fill(400_000, 3));
    for (const [name, bytes] of files) {
        const path = join(root, "source", name);
        await mkdir(join(path, ".."), { recursive: true });
        await writeFile(path, bytes);
    }
    return files;
}

async function first_session(root: string, content: Map<string, Uint8Array>) {
    const seeder = spawn_peer({ role: "seed", root });
    const ready = await seeder.first_line;
    const seeder_address = String(ready.ready);
    const paths = ready.torrents as Record<string, string>;
    log("remote_seeder_ready", { seeder_address });

    const network = process.env.ZT_EXAMPLE_NETWORK === "1";
    const session = await Session.open(network);
    // Production: a fixed port on all interfaces, e.g. "0.0.0.0:6881".
    const listen_address = await session.listen("127.0.0.1:0");
    log("listening", { listen_address });
    if (network) {
        // Opt-in, not part of the verified loopback run. The DHT shares the listener's UDP
        // socket with uTP. enable_lsd: true in the settings already started LSD.
        await session.start_dht(listen_address);
    }

    const inspector = ok(await create_inspector(), "create_inspector");
    const downloads = join(root, "downloads");
    await mkdir(downloads, { recursive: true });

    // Admit storage as soon as metadata exists. A magnet posts metadata_received when BEP 9
    // finishes. A torrent added with .torrent bytes already has metadata and posts no
    // metadata_received alert, so try right after start too.
    const admitted = new Set<number>();
    const try_admit = async (handle: number) => {
        if (admitted.has(handle)) {
            return;
        }
        const metadata = await session.engine.metadata(handle);
        if (metadata.error?.code === "MetadataNotReady") {
            return;
        }
        admitted.add(handle);
        await admit_after_validation(session, handle);
    };
    session.on_alert = async (alert) => {
        if (alert.type === "metadata_received") {
            await try_admit(alert.handle);
        }
        if (alert.type === "torrent_error" || alert.type === "file_error") {
            log("torrent_error_alert", { error: alert.error, handle: alert.handle });
        }
    };

    // 1. Add from .torrent bytes, with initial file priorities and sequential download.
    const album_torrent = new Uint8Array(await readFile(paths.album as string));
    const album_meta = ok(inspector.inspect(album_torrent), "inspect");
    const album: Torrent = {
        info_hash: album_meta.info_hash,
        name: album_meta.name,
        output_path: join(downloads, album_meta.name),
        torrent: album_torrent,
    };
    const file_order = album_meta.files.map((file) => file.path.join("/"));
    // Priorities follow the metadata file order: 0 skip, 4 normal, 7 high.
    const priority_of = (path: string) => {
        if (path === "track1.bin") {
            return 7;
        }
        return path.endsWith("notes.txt") ? 0 : 4;
    };
    const initial = file_order.map(priority_of);
    const album_handle = await session.add(`magnet:?xt=urn:btih:${album.info_hash}`, album, {
        file_priorities: initial,
        sequential_download: true,
    });
    log("added_torrent_file", { files: file_order, handle: album_handle, priorities: initial });
    await try_admit(album_handle);
    await session.until("album metadata admission", () => admitted.has(album_handle));
    // Live peer injection (requires a running torrent).
    ok(await session.engine.connect_peer(album_handle, seeder_address), "connect_peer");

    // 2. Add from a magnet carrying the peer (x.pe). Metadata arrives over BEP 9.
    const clip_meta = ok(
        inspector.inspect(new Uint8Array(await readFile(paths["clip.bin"] as string))),
        "inspect"
    );
    const clip: Torrent = {
        info_hash: clip_meta.info_hash,
        name: "clip.bin",
        // For a single-file torrent output_path is the file itself; for a multi-file one it is
        // the content root directory.
        output_path: join(downloads, "clip.bin"),
    };
    const clip_magnet = `magnet:?xt=urn:btih:${clip.info_hash}&dn=clip.bin&x.pe=${seeder_address}`;
    const clip_handle = await session.add(clip_magnet, clip);
    // A slow per-torrent limit keeps this download live while we exercise the controls.
    const slow = { download_limit_bytes_s: 65_536, upload_limit_bytes_s: 65_536 };
    ok(await session.engine.set_rate_limits(slow, clip_handle), "torrent rate");
    log("added_magnet", { handle: clip_handle });

    // 3. Stream the head of the first file while the download runs.
    const track = file_order.indexOf("track1.bin");
    const head = await read_range(session, album_handle, track, 65_536);
    const expected_head = (content.get("album/track1.bin") as Uint8Array).subarray(0, 65_536);
    if (sha1(head) !== sha1(expected_head)) {
        throw new Error("streamed range mismatch");
    }
    log("streamed_range", { bytes: head.byteLength, handle: album_handle });

    // 4. Change file priorities live: now take every file.
    const every_file = file_order.map(() => 4);
    ok(await session.engine.set_file_priorities(album_handle, every_file), "set_file_priorities");

    // 5. Ban an address: a single-address IP filter rule (flags 1 = blocked). It applies to
    //    the whole session and disconnects live peers from that address.
    const peer_count = async () =>
        ok(await session.engine.peer_info(clip_handle), "peer_info").length;
    await session.until("magnet peer connected", async () => (await peer_count()) > 0);
    const blocked = [{ first: "127.0.0.1", flags: 1, last: "127.0.0.1" }];
    ok(await session.engine.set_ip_filter(blocked), "set_ip_filter");
    await session.until("banned peer disconnected", async () => (await peer_count()) === 0);
    const filter = ok(await session.engine.ip_filter_snapshot(), "ip_filter_snapshot");
    log("banned", { denied_checks: filter.denied_checks, ranges: filter.ranges_count });
    ok(await session.engine.set_ip_filter([]), "unban");

    // 6. Pause and resume. A user pause must also leave auto-management, otherwise the
    //    native queue may start the torrent again. The magnet's x.pe peers come back on
    //    resume without a connect_peer call.
    ok(await session.engine.set_auto_managed(clip_handle, false), "unmanage");
    ok(await session.engine.pause(clip_handle), "pause");
    session.dirty.add(clip_handle);
    await session.tick();
    log("paused", { handle: clip_handle, paused: session.status.get(clip_handle)?.paused });
    ok(await session.engine.resume(clip_handle), "resume");
    ok(await session.engine.set_auto_managed(clip_handle, true), "manage");
    const unlimited = { download_limit_bytes_s: -1, upload_limit_bytes_s: -1 };
    ok(await session.engine.set_rate_limits(unlimited, clip_handle), "torrent rate");

    await session.until(
        "both downloads finished",
        async () => (await session.finished(album_handle)) && (await session.finished(clip_handle)),
        60_000
    );
    for (const [name, bytes] of content) {
        const on_disk = await readFile(join(downloads, name));
        if (sha1(on_disk) !== sha1(bytes)) {
            throw new Error(`content mismatch for ${name}`);
        }
    }
    const finished_alerts = session.alerts.filter((alert) => alert.type === "torrent_finished");
    log("downloads_finished", { torrent_finished_alerts: finished_alerts.map((a) => a.handle) });

    // 7. UI data: per-torrent status, piece bitfield, per-peer stats, trackers.
    const status = session.status.get(album_handle);
    const pieces = ok(await session.engine.availability(album_handle), "availability");
    const peers = ok(await session.engine.peer_info(album_handle), "peer_info");
    const trackers = ok(await session.engine.trackers(album_handle), "trackers");
    log("ui_snapshot", {
        bitfield_bytes: pieces.piece_bits.byteLength,
        peers: peers.length,
        pieces: `${pieces.verified_piece_count}/${pieces.piece_count}`,
        progress_ppm: status?.progress_ppm,
        state: status?.state,
        trackers: trackers.length,
    });

    // Super-seeding reveals one piece per peer at a time; it suits an initial seeder with
    // many peers. It is saved in resume data, so switch it off before saving here: the single
    // test leecher of the restarted session would otherwise receive only one piece.
    ok(await session.engine.set_super_seeding(album_handle, true), "super-seed on");
    ok(await session.engine.set_super_seeding(album_handle, false), "super-seed off");

    // 8. Persist the whole session. save_state holds settings, IP/port filters, peer classes
    //    and DHT state, but no torrent list: the app stores the .torrent bytes per info hash.
    //    Resume data: save_resume_data(handle) gives a checkpoint at any time, and
    //    set_resume_directory makes close() write <info-hash>.resume for every torrent.
    const state = ok(await session.engine.save_state(), "save_state");
    await writeFile(join(root, "session.state"), state);
    await writeFile(join(root, `${album.info_hash}.torrent`), album_torrent);
    const checkpoint = ok(await session.engine.save_resume_data(album_handle), "save_resume_data");
    const resume_directory = join(root, "resume");
    await mkdir(resume_directory, { recursive: true });
    ok(await session.engine.set_resume_directory(resume_directory), "set_resume_directory");

    // 9. Remove the magnet torrent (keeps its files) and close. close() writes resume files.
    await session.remove(clip_handle);
    log("first_session_done", {
        avg_tick_ms: Number((session.tick_ms_total / session.ticks).toFixed(3)),
        ticks: session.ticks,
    });
    ok(await session.engine.close(), "close");
    const written = await readFile(join(resume_directory, `${album.info_hash}.resume`));
    log("resume_saved", {
        checkpoint_bytes: checkpoint.byteLength,
        on_close_bytes: written.length,
    });
    await stop_peer(seeder);
    return album;
}

async function restarted_session(root: string, album: Torrent, content: Map<string, Uint8Array>) {
    // Restore: state first, then each torrent from its stored .torrent bytes plus resume
    // data. Complete torrents come back with start_seed; incomplete ones would use
    // session.add(...) with { resume_data } instead. The listener may open in any order:
    // here it opens after the seed, which then moves to the shared port.
    const state = new Uint8Array(await readFile(join(root, "session.state")));
    const session = await Session.open(false, state);
    const torrent = new Uint8Array(await readFile(join(root, `${album.info_hash}.torrent`)));
    const resume_path = join(root, "resume", `${album.info_hash}.resume`);
    const resume_data = new Uint8Array(await readFile(resume_path));
    const handle = await session.add_seed({ ...album, torrent }, resume_data);
    const listen_address = await session.listen("127.0.0.1:0");
    await session.until("restored torrent seeding", async () => {
        const snapshot = ok(await session.engine.snapshot(handle), "snapshot");
        return snapshot.phase === "seeding" && snapshot.listening;
    });
    const snapshot = ok(await session.engine.snapshot(handle), "snapshot");
    // A short checking_files state may be observed while sizes and mtimes are compared with
    // the resume data. written_bytes 0 and the timing show that no data was rehashed.
    const checking_seen = session.alerts.some(
        (alert) => alert.type === "state_changed" && alert.state === "checking_files"
    );
    const status = ok(await session.engine.torrent_status(handle), "torrent_status");
    log("restored_as_seed", {
        bound_address: snapshot.bound_address,
        checking_files_seen: checking_seen,
        handle,
        is_seeding: status.is_seeding,
        listen_address,
        mode: snapshot.mode,
        verified_bytes: snapshot.verified_bytes,
        written_bytes: snapshot.written_bytes,
    });

    // Prove it seeds: a fresh child downloads the album from the restarted client.
    const output_path = join(root, "leech", album.name);
    const leech = spawn_peer({
        magnet: `magnet:?xt=urn:btih:${album.info_hash}&x.pe=${listen_address}`,
        output_path,
        role: "leech",
    });
    let leech_complete = false;
    leech.first_line.then(() => {
        leech_complete = true;
    });
    // Keep ticking our own session while the remote peer downloads from us.
    await session.until("leech complete", () => leech_complete, 60_000);
    await stop_peer(leech);
    for (const [name, bytes] of content) {
        if (!name.startsWith("album/")) {
            continue;
        }
        const copy = await readFile(join(root, "leech", name));
        if (sha1(copy) !== sha1(bytes)) {
            throw new Error(`leech copy mismatch for ${name}`);
        }
    }
    const uploaded = ok(
        await session.engine.torrent_status(handle),
        "torrent_status"
    ).total_upload_bytes;
    log("reseeded_to_new_peer", { uploaded_bytes: uploaded });
    ok(await session.engine.close(), "close");
}

async function main(): Promise<void> {
    const peer_index = process.argv.indexOf("--peer");
    if (peer_index !== -1) {
        await run_peer(JSON.parse(process.argv[peer_index + 1] as string) as PeerJob);
        return;
    }
    const root = await mkdtemp(join(tmpdir(), "zt-session-example-"));
    try {
        const content = await write_content(root);
        const album = await first_session(root, content);
        await restarted_session(root, album, content);
        log("passed");
    } finally {
        await rm(root, { force: true, recursive: true });
    }
}

await main();
