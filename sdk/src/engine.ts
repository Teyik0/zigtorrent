import { alert_emitter, alert_methods, alert_stream } from "./alerts";
import { decode_availability } from "./availability_codec";
import { create_torrent } from "./creation";
import { decode_dht_listener_snapshot, encode_dht_listener_command } from "./dht_listener_codec";
import { dht_operation_methods } from "./dht_operations";
import {
    decode_snapshot,
    type EngineCommand,
    encode_command,
    encode_engine_open,
    encode_peer_command,
} from "./engine_codec";
import { feed_methods } from "./feeds";
import { encode_file_paths } from "./file_paths_codec";
import { decode_file_policy, encode_file_policy_command } from "./file_policy_codec";
import { decode_i2p_snapshot, encode_i2p_command, i2p_operations } from "./i2p_codec";
import { decode_lsd_snapshot, encode_lsd_command } from "./lsd_codec";
import { mutable_torrent_methods } from "./mutable_torrent";
import { decode_natpmp_snapshot, encode_natpmp_command } from "./natpmp_codec";
import {
    decode_download_queue,
    decode_file_progress,
    decode_flag,
    decode_piece_bytes,
    decode_piece_reply,
    encode_piece_index,
    encode_piece_query,
    encode_prioritize_pieces,
    encode_read_piece_data,
    encode_set_piece_deadline,
    encode_set_piece_priority,
    encode_set_sequential,
    encode_set_upload_mode,
    type PieceReply,
} from "./piece_codec";
import { decode_port_mapping_snapshot, encode_port_mapping_command } from "./port_mapping_codec";
import {
    decode_rate_limits,
    decode_torrent_limits,
    encode_rate_limits,
    encode_torrent_limits,
} from "./rate_limits_codec";
import { capture_async } from "./result";
import { decode_rtc_snapshot, encode_rtc_command } from "./rtc_codec";
import { encode_seed_command } from "./seed_codec";
import {
    type CheckOperation,
    decode_check,
    decode_ip_filter,
    decode_peer_class,
    decode_resume,
    encode_check,
    encode_ip_filter,
    encode_ip_filter_snapshot,
    encode_peer_class,
    encode_port_filter,
    encode_resume_directory,
    encode_save_resume,
    encode_start_extensions,
} from "./session_controls_codec";
import {
    decode_session_settings,
    decode_session_state,
    encode_load_state,
    encode_save_state,
    encode_session_settings,
    encode_ssl_certificate,
} from "./session_state_codec";
import {
    decode_move_storage,
    decode_web_seeds,
    encode_move_storage,
    encode_rename_file,
    encode_web_seed,
    encode_web_seeds,
} from "./storage_codec";
import { decode_engine_metadata, decode_engine_read, encode_range_command } from "./stream_codec";
import {
    decode_read_fence,
    decode_release,
    decode_reservation,
    encode_reservation_token,
    encode_reserve_range,
    encode_reserved_read,
} from "./stream_reservation_codec";
import { decode_super_seed_mode, encode_super_seed_mode } from "./super_seed_codec";
import { decode_tcp_listener_snapshot, encode_tcp_listener_command } from "./tcp_listener_codec";
import {
    decode_export_chunk,
    decode_exported_torrent,
    encode_export_chunk_command,
    encode_stage_commands,
    torrent_requires_staging,
} from "./torrent_codec";
import {
    decode_similar_torrents,
    decode_trackers,
    encode_add_tracker,
    encode_replace_trackers,
    encode_scrape_tracker,
    encode_similar_torrents,
    encode_trackers,
} from "./trackers_codec";
import type {
    DownloadOptions,
    Engine,
    EngineCapacity,
    TorrentLimits,
    TransferSnapshot,
    WebSeedListing,
} from "./types";
import { encode_v2_command } from "./v2_codec";
import { encode_webseeds } from "./webseeds_codec";

type EngineBackend = {
    [Key in Exclude<keyof Engine, "alerts" | "on" | typeof Symbol.asyncDispose>]: (
        ...args: Parameters<Engine[Key]>
    ) => Promise<Extract<Awaited<ReturnType<Engine[Key]>>, { error: null }>["data"]>;
};

type Session = {
    id: number;
    closed: boolean;
    closing?: Promise<void>;
    staging?: Promise<void>;
    command: EngineCommand;
};

function validate_handle(handle: number): void {
    if (!Number.isInteger(handle) || handle < 1 || handle > 0xff_ff_ff_fe) {
        throw new RangeError("InvalidHandle");
    }
}

function check_open(session: Session, handle?: number): void {
    if (session.closed) {
        throw new Error("EngineClosed");
    }
    if (handle !== undefined) {
        validate_handle(handle);
    }
}

async function invoke<T extends { session_id: number }>(
    session: Session,
    source: Uint8Array,
    decode: (bytes: Uint8Array) => T
): Promise<T> {
    const result = await session.command(source, decode);
    if (result.session_id !== session.id) {
        throw new Error("InvalidEngineSession");
    }
    return result;
}

function exclusive_staging<T>(session: Session, run: () => Promise<T>): Promise<T> {
    const result = (session.staging ?? Promise.resolve()).then(run);
    session.staging = result.then(
        () => undefined,
        () => undefined
    );
    return result;
}

async function stage_torrent(session: Session, torrent: Uint8Array): Promise<void> {
    await encode_stage_commands(session.id, torrent).reduce<Promise<unknown>>(
        (previous, command) => previous.then(() => invoke(session, command, decode_snapshot)),
        Promise.resolve()
    );
}

async function export_chunked(
    session: Session,
    handle: number,
    offset = 0,
    output?: Uint8Array<ArrayBuffer>
): Promise<Uint8Array<ArrayBuffer>> {
    const result = await invoke(
        session,
        encode_export_chunk_command(session.id, handle, offset),
        decode_export_chunk
    );
    if (result.handle !== handle || result.offset !== offset) {
        throw new Error("InvalidEngineHandle");
    }
    const target = output ?? new Uint8Array(result.total);
    if (target.byteLength !== result.total) {
        throw new Error("InvalidEngineMetadata");
    }
    target.set(result.chunk, offset);
    const next = offset + result.chunk.byteLength;
    if (next === result.total) {
        return target;
    }
    if (result.chunk.byteLength === 0) {
        throw new Error("InvalidEngineMetadata");
    }
    return export_chunked(session, handle, next, target);
}

async function snapshot_command(
    session: Session,
    opcode: number,
    handle = 0,
    options?: DownloadOptions
): Promise<TransferSnapshot> {
    check_open(
        session,
        (opcode >= 2 && opcode <= 5) || opcode === 32 || opcode === 33 ? handle : undefined
    );
    const inner = encode_webseeds(
        encode_file_paths(encode_command(opcode, session.id, handle, options), options?.file_paths),
        options?.webseeds
    );
    const source =
        options === undefined
            ? inner
            : encode_start_extensions(inner, session.id, {
                  file_priorities: options.file_priorities,
                  resume_data: options.resume_data,
                  sequential_download: options.sequential_download,
                  swarm: options.swarm,
                  tracker: options.tracker,
              });
    const torrent = options?.torrent;
    const result =
        torrent !== undefined && torrent_requires_staging(torrent)
            ? await exclusive_staging(session, async () => {
                  await stage_torrent(session, torrent);
                  return invoke(session, source, decode_snapshot);
              })
            : await invoke(session, source, decode_snapshot);
    if (handle !== 0 && opcode !== 5 && result.snapshot.handle !== handle) {
        throw new Error("InvalidEngineHandle");
    }
    return result.snapshot;
}

export async function create_engine_with(
    command: EngineCommand,
    initialize_trust?: (session_id: number) => Promise<unknown>,
    capacity?: number | EngineCapacity
): Promise<EngineBackend> {
    const { session_id } = await command(encode_engine_open(capacity), decode_snapshot);
    if (session_id === 0) {
        throw new Error("InvalidEngineSession");
    }
    const session: Session = { closed: false, command, id: session_id };
    if (initialize_trust) {
        try {
            await initialize_trust(session_id);
        } catch (cause) {
            await Promise.resolve(command(encode_command(6, session_id), decode_snapshot)).catch(
                () => undefined
            );
            throw cause;
        }
    }
    const backend: EngineBackend = Object.freeze<EngineBackend>({
        admit_storage(handle): Promise<TransferSnapshot> {
            return snapshot_command(session, 32, handle);
        },
        create_torrent(options) {
            return create_torrent(session, options);
        },
        ...stream_methods(session),
        ...listener_methods(session),
        ...dht_operation_methods(session),
        ...feed_methods(session),
        ...mutable_torrent_methods(() => backend),
        ...lsd_methods(session),
        ...natpmp_methods(session),
        ...port_mapping_methods(session),
        ...control_methods(session),
        ...tcp_listener_methods(session),
        ...file_policy_methods(session),
        ...reservation_methods(session),
        ...rate_methods(session),
        ...torrent_limit_methods(session),
        ...state_methods(session),
        ...i2p_methods(session),
        ...rtc_methods(session),
        ...super_seed_methods(session),
        ...alert_methods(session),
        ...storage_methods(session),
        ...tracker_methods(session),
        ...piece_methods(session),
        close(): Promise<void> {
            if (session.closing) {
                return session.closing;
            }
            session.closed = true;
            session.closing = invoke(session, encode_command(6, session.id), decode_snapshot).then(
                () => undefined
            );
            return session.closing;
        },
        async connect_peer(handle, address) {
            check_open(session, handle);
            const result = await invoke(
                session,
                encode_peer_command(session.id, handle, address),
                decode_snapshot
            );
            if (result.snapshot.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.snapshot;
        },
        pause(handle) {
            return snapshot_command(session, 3, handle);
        },
        reannounce(handle) {
            return snapshot_command(session, 33, handle);
        },
        async remove(handle): Promise<void> {
            await snapshot_command(session, 5, handle);
        },
        resume(handle) {
            return snapshot_command(session, 4, handle);
        },
        snapshot(handle) {
            return snapshot_command(session, 2, handle);
        },
        async start(options): Promise<number> {
            const snapshot = await snapshot_command(session, 1, 0, options);
            validate_handle(snapshot.handle);
            return snapshot.handle;
        },
        async start_seed(options): Promise<number> {
            check_open(session);
            const inner = encode_file_paths(
                encode_seed_command(session.id, options),
                options.file_paths
            );
            const result = await invoke(
                session,
                encode_start_extensions(inner, session.id, {
                    choking: options.choking,
                    file_priorities: options.file_priorities,
                    resume_data: options.resume_data,
                    seed_mode: options.seed_mode,
                    tracker: options.tracker,
                }),
                decode_snapshot
            );
            validate_handle(result.snapshot.handle);
            if (result.snapshot.mode !== "seed") {
                throw new Error("InvalidEngineSnapshot");
            }
            return result.snapshot.handle;
        },
        async start_v2(options): Promise<number> {
            check_open(session);
            const inner = encode_webseeds(
                encode_file_paths(encode_v2_command(session.id, options), options.file_paths),
                options.webseeds
            );
            const result = await invoke(
                session,
                encode_start_extensions(inner, session.id, {
                    resume_data: options.resume_data,
                    sequential_download: options.sequential_download,
                    tracker: options.tracker,
                }),
                decode_snapshot
            );
            validate_handle(result.snapshot.handle);
            return result.snapshot.handle;
        },
    });
    return backend;
}

function tcp_listener_methods(
    session: Session
): Pick<EngineBackend, "listen_tcp" | "listen_tcp_snapshot" | "listen_tcp_stop"> {
    const command = async (
        operation: 48 | 49 | 50,
        options?: Parameters<Engine["listen_tcp"]>[0]
    ) => {
        check_open(session);
        const result = await invoke(
            session,
            encode_tcp_listener_command(operation, session.id, options),
            decode_tcp_listener_snapshot
        );
        if (
            (operation === 48 && result.snapshot.phase !== "running") ||
            (operation === 50 && result.snapshot.bound_address !== null)
        ) {
            throw new Error("InvalidTcpListenerSnapshot");
        }
        return result.snapshot;
    };
    return {
        listen_tcp: (options) => command(48, options),
        listen_tcp_snapshot: () => command(49),
        listen_tcp_stop: () => command(50),
    };
}

function natpmp_methods(
    session: Session
): Pick<EngineBackend, "natpmp_start" | "natpmp_snapshot" | "natpmp_stop"> {
    const command = async (
        operation: 52 | 53 | 54,
        options?: Parameters<Engine["natpmp_start"]>[0]
    ) => {
        check_open(session);
        const result = await invoke(
            session,
            encode_natpmp_command(operation, session.id, options),
            decode_natpmp_snapshot
        );
        if (
            (operation === 54 && result.snapshot.phase !== "stopped") ||
            (operation === 52 && result.snapshot.phase === "stopped")
        ) {
            throw new Error("InvalidNatPmpSnapshot");
        }
        return result.snapshot;
    };
    return {
        natpmp_snapshot: () => command(53),
        natpmp_start: (options) => command(52, options),
        natpmp_stop: () => command(54),
    };
}

function port_mapping_methods(
    session: Session
): Pick<EngineBackend, "port_mapping_start" | "port_mapping_snapshot" | "port_mapping_stop"> {
    const command = async (
        operation: 58 | 59 | 60,
        options?: Parameters<Engine["port_mapping_start"]>[0]
    ) => {
        check_open(session);
        const result = await invoke(
            session,
            encode_port_mapping_command(operation, session.id, options),
            decode_port_mapping_snapshot
        );
        if (
            (operation === 60 && result.snapshot.phase !== "stopped") ||
            (operation === 58 && result.snapshot.phase === "stopped")
        ) {
            throw new Error("InvalidPortMappingSnapshot");
        }
        return result.snapshot;
    };
    return {
        port_mapping_snapshot: () => command(59),
        port_mapping_start: (options) => command(58, options),
        port_mapping_stop: () => command(60),
    };
}

type StorageMethods =
    | "add_web_seed"
    | "move_storage"
    | "remove_web_seed"
    | "rename_file"
    | "web_seeds";

function storage_methods(session: Session): Pick<EngineBackend, StorageMethods> {
    const listing = async (handle: number, source: () => Uint8Array): Promise<WebSeedListing> => {
        check_open(session, handle);
        const result = await invoke(session, source(), decode_web_seeds);
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return Object.freeze({ added: result.added, seeds: result.seeds });
    };
    const moved = async (handle: number, source: () => Uint8Array) => {
        check_open(session, handle);
        const result = await invoke(session, source(), decode_move_storage);
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result.report;
    };
    return {
        add_web_seed: (handle, url, options) =>
            listing(handle, () => encode_web_seed("add", session.id, handle, url, options)),
        move_storage: (handle, path, flags) =>
            moved(handle, () => encode_move_storage(session.id, handle, path, flags)),
        remove_web_seed: (handle, url, kind) =>
            listing(handle, () => encode_web_seed("remove", session.id, handle, url, { kind })),
        async rename_file(handle, file_index, path) {
            await moved(handle, () => encode_rename_file(session.id, handle, file_index, path));
        },
        web_seeds: (handle) => listing(handle, () => encode_web_seeds(session.id, handle)),
    };
}

type TrackerMethods =
    | "add_tracker"
    | "replace_trackers"
    | "scrape_tracker"
    | "similar_torrents"
    | "trackers";

function tracker_methods(session: Session): Pick<EngineBackend, TrackerMethods> {
    const listing = async (handle: number, source: () => Uint8Array) => {
        check_open(session, handle);
        const result = await invoke(session, source(), decode_trackers);
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result;
    };
    return {
        add_tracker: async (handle, url, options) =>
            (
                await listing(handle, () =>
                    encode_add_tracker(session.id, handle, url, options?.tier)
                )
            ).added,
        replace_trackers: async (handle, trackers) =>
            (await listing(handle, () => encode_replace_trackers(session.id, handle, trackers)))
                .trackers,
        async scrape_tracker(handle, tracker_index) {
            await listing(handle, () => encode_scrape_tracker(session.id, handle, tracker_index));
        },
        async similar_torrents(handle) {
            check_open(session, handle);
            const source = encode_similar_torrents(session.id, handle);
            const result = await invoke(session, source, decode_similar_torrents);
            if (result.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.torrents;
        },
        trackers: async (handle) =>
            (await listing(handle, () => encode_trackers(session.id, handle))).trackers,
    };
}

type PieceMethods =
    | "clear_piece_deadlines"
    | "download_queue"
    | "file_progress"
    | "have_piece"
    | "piece_availability"
    | "piece_priorities"
    | "piece_priority"
    | "prioritize_pieces"
    | "read_piece"
    | "read_piece_data"
    | "reset_piece_deadline"
    | "sequential_download"
    | "set_piece_deadline"
    | "set_piece_priority"
    | "set_sequential_download"
    | "set_upload_mode"
    | "upload_mode";

const piece_chunk_bytes = 65_536;

function piece_methods(session: Session): Pick<EngineBackend, PieceMethods> {
    const reply = async (handle: number, source: () => Uint8Array): Promise<PieceReply> => {
        check_open(session, handle);
        const result = await invoke(session, source(), decode_piece_reply);
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result;
    };
    const done = async (handle: number, source: () => Uint8Array): Promise<void> => {
        await reply(handle, source);
    };
    const query = (handle: number, operation: Parameters<typeof encode_piece_query>[0]) =>
        reply(handle, () => encode_piece_query(operation, session.id, handle));
    const indexed = (
        handle: number,
        operation: Parameters<typeof encode_piece_index>[0],
        piece_index: number
    ) => reply(handle, () => encode_piece_index(operation, session.id, handle, piece_index));
    const read_chunk = (handle: number, piece_index: number, offset: number) =>
        reply(handle, () =>
            encode_read_piece_data(session.id, handle, piece_index, offset, piece_chunk_bytes)
        );
    return {
        clear_piece_deadlines: async (handle) => {
            await query(handle, "clear_piece_deadlines");
        },
        download_queue: async (handle) =>
            decode_download_queue(await query(handle, "download_queue")),
        file_progress: async (handle) => decode_file_progress(await query(handle, "file_progress")),
        have_piece: async (handle, piece_index) =>
            decode_flag(await indexed(handle, "have_piece", piece_index)),
        async piece_availability(handle) {
            const result = await query(handle, "piece_availability");
            return result.value === 0 ? null : decode_piece_bytes(result);
        },
        piece_priorities: async (handle) =>
            decode_piece_bytes(await query(handle, "piece_priorities")),
        piece_priority: async (handle, piece_index) =>
            (await indexed(handle, "piece_priority", piece_index)).value,
        prioritize_pieces: (handle, priorities) =>
            done(handle, () => encode_prioritize_pieces(session.id, handle, priorities)),
        read_piece: async (handle, piece_index) => {
            await indexed(handle, "read_piece", piece_index);
        },
        async read_piece_data(handle, piece_index) {
            const first = await read_chunk(handle, piece_index, 0);
            const output = new Uint8Array(first.value);
            output.set(decode_piece_bytes(first));
            let offset = first.count;
            while (offset < output.length) {
                const next = decode_piece_bytes(await read_chunk(handle, piece_index, offset));
                if (next.length === 0) {
                    throw new Error("InvalidEngineRead");
                }
                output.set(next, offset);
                offset += next.length;
            }
            return output;
        },
        reset_piece_deadline: async (handle, piece_index) => {
            await indexed(handle, "reset_piece_deadline", piece_index);
        },
        sequential_download: async (handle) => decode_flag(await query(handle, "sequential")),
        set_piece_deadline: (handle, piece_index, deadline_ms, options) =>
            done(handle, () =>
                encode_set_piece_deadline(session.id, handle, piece_index, deadline_ms, options)
            ),
        set_piece_priority: (handle, piece_index, priority) =>
            done(handle, () =>
                encode_set_piece_priority(session.id, handle, piece_index, priority)
            ),
        set_sequential_download: (handle, enabled) =>
            done(handle, () => encode_set_sequential(session.id, handle, enabled)),
        set_upload_mode: (handle, enabled) =>
            done(handle, () => encode_set_upload_mode(session.id, handle, enabled)),
        upload_mode: async (handle) => decode_flag(await query(handle, "upload_mode")),
    };
}

type ControlMethods =
    | "cancel_check"
    | "check_position"
    | "force_recheck"
    | "ip_filter_snapshot"
    | "peer_class"
    | "save_resume_data"
    | "set_active_checking"
    | "set_check_paused"
    | "set_ip_filter"
    | "set_peer_class"
    | "set_port_filter"
    | "set_resume_directory";

function control_methods(session: Session): Pick<EngineBackend, ControlMethods> {
    const filter = async (source: () => Uint8Array) => {
        check_open(session);
        return (await invoke(session, source(), decode_ip_filter)).snapshot;
    };
    const peer_class = async (source: () => Uint8Array) => {
        check_open(session);
        return (await invoke(session, source(), decode_peer_class)).info;
    };
    const check = async (operation: CheckOperation, handle: number, value?: number) => {
        check_open(session, operation === "limit" ? undefined : handle);
        const result = await invoke(
            session,
            encode_check(session.id, operation, handle, value),
            decode_check
        );
        if (operation !== "limit" && result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result;
    };
    return {
        cancel_check: async (handle) => (await check("cancel", handle)).cancelled,
        check_position: async (handle) => (await check("position", handle)).position,
        async force_recheck(handle, priority = 0) {
            const result = await check("force", handle, priority);
            if (result.position === null) {
                throw new Error("InvalidCheckQueueSnapshot");
            }
            return result.position;
        },
        ip_filter_snapshot: () => filter(() => encode_ip_filter_snapshot(session.id)),
        peer_class: (name) => peer_class(() => encode_peer_class(session.id, name)),
        async save_resume_data(handle) {
            check_open(session, handle);
            const result = await invoke(
                session,
                encode_save_resume(session.id, handle),
                decode_resume
            );
            if (result.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.data;
        },
        async set_active_checking(limit) {
            await check("limit", 0, limit);
        },
        async set_check_paused(handle, paused) {
            if (typeof paused !== "boolean") {
                throw new TypeError("InvalidCheckQueueRequest");
            }
            const result = await check(paused ? "pause" : "resume", handle);
            if (result.position === null) {
                throw new Error("InvalidCheckQueueSnapshot");
            }
            return result.position;
        },
        set_ip_filter: (rules) => filter(() => encode_ip_filter(session.id, rules)),
        set_peer_class: (name, options) =>
            peer_class(() => encode_peer_class(session.id, name, options)),
        set_port_filter: (rules) => filter(() => encode_port_filter(session.id, rules)),
        async set_resume_directory(path) {
            check_open(session);
            await invoke(session, encode_resume_directory(session.id, path), decode_resume);
        },
    };
}

function lsd_methods(
    session: Session
): Pick<EngineBackend, "lsd_start" | "lsd_snapshot" | "lsd_stop"> {
    return {
        async lsd_snapshot() {
            check_open(session);
            const result = await invoke(
                session,
                encode_lsd_command(46, session.id),
                decode_lsd_snapshot
            );
            return result.snapshot;
        },
        async lsd_start(options = {}) {
            check_open(session);
            const result = await invoke(
                session,
                encode_lsd_command(45, session.id, options),
                decode_lsd_snapshot
            );
            if (result.snapshot.phase !== (options.enabled === false ? "disabled" : "running")) {
                throw new Error("InvalidLsdSnapshot");
            }
            return result.snapshot;
        },
        async lsd_stop() {
            check_open(session);
            const result = await invoke(
                session,
                encode_lsd_command(47, session.id),
                decode_lsd_snapshot
            );
            if (result.snapshot.phase !== "stopped" && result.snapshot.phase !== "failed") {
                throw new Error("InvalidLsdSnapshot");
            }
            return result.snapshot;
        },
    };
}

function listener_methods(
    session: Session
): Pick<EngineBackend, "dht_start" | "dht_snapshot" | "dht_stop"> {
    return {
        async dht_snapshot() {
            check_open(session);
            const result = await invoke(
                session,
                encode_dht_listener_command(19, session.id),
                decode_dht_listener_snapshot
            );
            return result.snapshot;
        },
        async dht_start(options) {
            check_open(session);
            const result = await invoke(
                session,
                encode_dht_listener_command(18, session.id, options),
                decode_dht_listener_snapshot
            );
            if (result.snapshot.phase !== "listening") {
                throw new Error("InvalidDhtListenerSnapshot");
            }
            return result.snapshot;
        },
        async dht_stop() {
            check_open(session);
            const result = await invoke(
                session,
                encode_dht_listener_command(20, session.id),
                decode_dht_listener_snapshot
            );
            if (result.snapshot.phase !== "stopped") {
                throw new Error("InvalidDhtListenerSnapshot");
            }
            return result.snapshot;
        },
    };
}

function stream_methods(
    session: Session
): Pick<EngineBackend, "availability" | "export_torrent" | "metadata" | "prioritize" | "read"> {
    return {
        async availability(handle) {
            check_open(session, handle);
            const result = await invoke(
                session,
                encode_command(29, session.id, handle),
                decode_availability
            );
            if (result.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.availability;
        },
        async export_torrent(handle) {
            check_open(session, handle);
            const result = await invoke(
                session,
                encode_command(30, session.id, handle),
                decode_exported_torrent
            ).catch((error: unknown) => {
                if (error instanceof Error && error.message === "OutputTooSmall") {
                    return null;
                }
                throw error;
            });
            if (result === null) {
                return exclusive_staging(session, () => export_chunked(session, handle));
            }
            if (result.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.torrent;
        },
        async metadata(handle) {
            check_open(session, handle);
            const source = encode_command(7, session.id, handle);
            const result = await invoke(session, source, decode_engine_metadata);
            if (result.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.metadata;
        },
        async prioritize(handle, range): Promise<void> {
            check_open(session, handle);
            const source = encode_range_command(8, session.id, handle, range);
            const result = await invoke(session, source, decode_snapshot);
            if (result.snapshot.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
        },
        async read(handle, range) {
            check_open(session, handle);
            const source = encode_range_command(9, session.id, handle, range);
            const result = await invoke(session, source, decode_engine_read);
            const request = new DataView(source.buffer);
            if (
                result.handle !== handle ||
                result.file_index !== request.getUint32(40, true) ||
                result.offset_bytes !== request.getBigUint64(48, true) ||
                BigInt(result.data.byteLength) !== request.getBigUint64(56, true)
            ) {
                throw new Error("InvalidEngineRead");
            }
            return result.data;
        },
    };
}

function file_policy_methods(
    session: Session
): Pick<EngineBackend, "file_policy" | "set_file_priorities"> {
    const command = async (
        opcode: 21 | 22,
        handle: number,
        priorities?: readonly number[],
        options?: import("./types").FilePriorityOptions
    ) => {
        check_open(session, handle);
        const source = encode_file_policy_command(opcode, session.id, handle, priorities, options);
        const result = await invoke(session, source, decode_file_policy);
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result.policy;
    };
    return {
        file_policy: (handle) => command(22, handle),
        set_file_priorities: (handle, priorities, options) =>
            command(21, handle, priorities, options),
    };
}

async function reservation_command<T extends { session_id: number; handle: number }>(
    session: Session,
    handle: number,
    source: Uint8Array,
    decode: (bytes: Uint8Array) => T
): Promise<T> {
    check_open(session, handle);
    const result = await invoke(session, source, decode);
    if (result.handle !== handle) {
        throw new Error("InvalidEngineHandle");
    }
    return result;
}

async function reserved_read_command(
    session: Session,
    handle: number,
    range: import("./types").ReservedRead
): Promise<Uint8Array<ArrayBuffer>> {
    const source = encode_reserved_read(session.id, handle, range);
    const result = await reservation_command(session, handle, source, decode_engine_read);
    const view = new DataView(source.buffer);
    if (
        result.file_index >= 64 ||
        result.offset_bytes !== view.getBigUint64(48, true) ||
        BigInt(result.data.length) !== view.getBigUint64(56, true)
    ) {
        throw new Error("InvalidEngineRead");
    }
    return result.data;
}

async function reserve_command(
    session: Session,
    handle: number,
    range: import("./types").ReserveRange
): Promise<import("./types").StreamReservationSnapshot> {
    const source = encode_reserve_range(session.id, handle, range);
    const result = await reservation_command(session, handle, source, decode_reservation);
    const view = new DataView(source.buffer);
    if (
        result.reservation.file_index !== view.getUint32(12, true) ||
        result.reservation.offset_bytes !== view.getBigUint64(16, true) ||
        result.reservation.length_bytes !== view.getBigUint64(24, true)
    ) {
        throw new Error("InvalidStreamReservation");
    }
    return result.reservation;
}

function reservation_methods(
    session: Session
): Pick<
    EngineBackend,
    | "reserve_range"
    | "reservation_snapshot"
    | "release_range"
    | "request_read_fence"
    | "read_fence"
    | "read_reserved"
> {
    const keyed = <T extends { session_id: number; handle: number }>(
        opcode: 24 | 25 | 26 | 27,
        handle: number,
        token: bigint,
        decode: (bytes: Uint8Array) => T
    ) =>
        reservation_command(
            session,
            handle,
            encode_reservation_token(opcode, session.id, handle, token),
            decode
        );
    return {
        async read_fence(handle, ticket) {
            const result = await keyed(27, handle, ticket, decode_read_fence);
            if (result.fence.ticket !== ticket) {
                throw new Error("InvalidStreamFence");
            }
            return result.fence;
        },
        read_reserved: (handle, range) => reserved_read_command(session, handle, range),
        async release_range(handle, token) {
            return (await keyed(25, handle, token, decode_release)).released;
        },
        async request_read_fence(handle, token) {
            const result = await keyed(26, handle, token, decode_read_fence);
            if (result.fence.owner_reservation !== token) {
                throw new Error("InvalidStreamFence");
            }
            return result.fence;
        },
        async reservation_snapshot(handle, token) {
            const result = await keyed(24, handle, token, decode_reservation);
            if (result.reservation.token !== token) {
                throw new Error("InvalidStreamReservation");
            }
            return result.reservation;
        },
        reserve_range: (handle, range) => reserve_command(session, handle, range),
    };
}

function super_seed_methods(
    session: Session
): Pick<EngineBackend, "super_seeding" | "set_super_seeding"> {
    const command = async (handle: number, enabled?: boolean) => {
        check_open(session, handle);
        const result = await invoke(
            session,
            encode_super_seed_mode(session.id, handle, enabled),
            decode_super_seed_mode
        );
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result.enabled;
    };
    return {
        set_super_seeding: (handle, enabled) => {
            if (typeof enabled !== "boolean") {
                throw new TypeError("InvalidSeedOptions");
            }
            return command(handle, enabled);
        },
        super_seeding: (handle) => command(handle),
    };
}

function rate_methods(session: Session): Pick<EngineBackend, "rate_limits" | "set_rate_limits"> {
    const command = async (handle?: number, limits?: Parameters<Engine["set_rate_limits"]>[0]) => {
        check_open(session, handle);
        const result = await invoke(
            session,
            encode_rate_limits(session.id, handle ?? 0, limits),
            decode_rate_limits
        );
        if (result.handle !== (handle ?? 0)) {
            throw new Error("InvalidEngineHandle");
        }
        return result.limits;
    };
    return {
        rate_limits: (handle) => command(handle),
        set_rate_limits: (limits, handle) => {
            if (limits === null || typeof limits !== "object") {
                throw new TypeError("InvalidRateLimit");
            }
            return command(handle, limits);
        },
    };
}

function torrent_limit_methods(
    session: Session
): Pick<EngineBackend, "torrent_limits" | "set_max_connections" | "set_max_uploads"> {
    const command = async (handle: number, limits?: TorrentLimits) => {
        validate_handle(handle);
        check_open(session, handle);
        const result = await invoke(
            session,
            encode_torrent_limits(session.id, handle, limits),
            decode_torrent_limits
        );
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result.limits;
    };
    const update = async (handle: number, patch: Partial<TorrentLimits>) => {
        const current = await command(handle);
        return command(handle, { ...current, ...patch });
    };
    return {
        set_max_connections: (handle, max_connections) => update(handle, { max_connections }),
        set_max_uploads: (handle, max_uploads) => update(handle, { max_uploads }),
        torrent_limits: (handle) => command(handle),
    };
}

type StateMethods =
    | "apply_settings"
    | "load_state"
    | "save_state"
    | "session_settings"
    | "set_ssl_certificate";

function state_methods(session: Session): Pick<EngineBackend, StateMethods> {
    const command = async (source: () => Uint8Array, handle = 0) => {
        check_open(session, handle === 0 ? undefined : handle);
        const result = await invoke(session, source(), decode_session_state);
        if (result.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result.state;
    };
    const save = () => command(() => encode_save_state(session.id));
    const load = (state: Uint8Array) => command(() => encode_load_state(session.id, state));
    return {
        apply_settings: async (settings) =>
            decode_session_settings(await load(encode_session_settings(settings))),
        async load_state(state) {
            await load(state);
        },
        save_state: save,
        session_settings: async () => decode_session_settings(await save()),
        async set_ssl_certificate(handle, certificate_pem, private_key_pem) {
            validate_handle(handle);
            await command(
                () => encode_ssl_certificate(session.id, handle, certificate_pem, private_key_pem),
                handle
            );
        },
    };
}

function rtc_methods(session: Session): Pick<EngineBackend, "rtc_snapshot" | "set_rtc_trackers"> {
    const command = async (source: () => Uint8Array) => {
        check_open(session);
        return (await invoke(session, source(), decode_rtc_snapshot)).snapshot;
    };
    return {
        rtc_snapshot: () => command(() => encode_rtc_command(session.id)),
        set_rtc_trackers: (options) => {
            if (options === null || typeof options !== "object") {
                throw new TypeError("InvalidEngineRequest");
            }
            return command(() => encode_rtc_command(session.id, options));
        },
    };
}

type I2pMethods = "connect_i2p_peer" | "i2p_snapshot" | "i2p_start" | "i2p_stop" | "torrent_is_i2p";

function i2p_methods(session: Session): Pick<EngineBackend, I2pMethods> {
    const command = async (operation: number, handle = 0, text = "") => {
        check_open(session, handle === 0 ? undefined : handle);
        const result = await invoke(
            session,
            encode_i2p_command(operation, session.id, handle, text),
            decode_i2p_snapshot
        );
        if (result.handle !== handle || (handle !== 0) !== (result.torrent_is_i2p !== null)) {
            throw new Error("InvalidEngineHandle");
        }
        return result;
    };
    return {
        connect_i2p_peer: async (handle, peer) => {
            validate_handle(handle);
            return (await command(i2p_operations.connect, handle, peer)).snapshot;
        },
        i2p_snapshot: async () => (await command(i2p_operations.snapshot)).snapshot,
        i2p_start: async (nickname) => (await command(i2p_operations.start, 0, nickname)).snapshot,
        i2p_stop: async () => (await command(i2p_operations.stop)).snapshot,
        torrent_is_i2p: async (handle) => {
            validate_handle(handle);
            return (await command(i2p_operations.snapshot, handle)).torrent_is_i2p === true;
        },
    };
}

export function wrap_engine(backend: EngineBackend): Engine {
    const pop_alerts = () => capture_async(() => backend.pop_alerts());
    return Object.freeze({
        add_magnet: (uri, options) => capture_async(() => backend.add_magnet(uri, options)),
        add_tracker: (handle, url, options) =>
            capture_async(() => backend.add_tracker(handle, url, options)),
        add_web_seed: (handle, url, options) =>
            capture_async(() => backend.add_web_seed(handle, url, options)),
        admit_storage: (handle) => capture_async(() => backend.admit_storage(handle)),
        alerts: (options) => alert_stream(pop_alerts, options),
        apply_settings: (settings) => capture_async(() => backend.apply_settings(settings)),
        availability: (handle) => capture_async(() => backend.availability(handle)),
        cancel_check: (handle) => capture_async(() => backend.cancel_check(handle)),
        check_position: (handle) => capture_async(() => backend.check_position(handle)),
        close: () => capture_async(() => backend.close()),
        connect_i2p_peer: (handle, peer) =>
            capture_async(() => backend.connect_i2p_peer(handle, peer)),
        connect_peer: (handle, address) =>
            capture_async(() => backend.connect_peer(handle, address)),
        create_torrent: (options) => capture_async(() => backend.create_torrent(options)),
        dht_get_item: (options) => capture_async(() => backend.dht_get_item(options)),
        dht_publish_mutable_torrent: (options) =>
            capture_async(() => backend.dht_publish_mutable_torrent(options)),
        dht_put_item: (options) => capture_async(() => backend.dht_put_item(options)),
        dht_resolve_mutable_torrent: (options) =>
            capture_async(() => backend.dht_resolve_mutable_torrent(options)),
        dht_sample_infohashes: (options) =>
            capture_async(() => backend.dht_sample_infohashes(options)),
        dht_scrape: (options) => capture_async(() => backend.dht_scrape(options)),
        dht_snapshot: () => capture_async(() => backend.dht_snapshot()),
        dht_start: (options) => capture_async(() => backend.dht_start(options)),
        dht_stop: () => capture_async(() => backend.dht_stop()),
        evaluate_torrent_update: (current, response, options) =>
            capture_async(() => backend.evaluate_torrent_update(current, response, options)),
        export_torrent: (handle) => capture_async(() => backend.export_torrent(handle)),
        feed_accept: (subscription, feed, options) =>
            capture_async(() => backend.feed_accept(subscription, feed, options)),
        feed_subscribe: () => capture_async(() => backend.feed_subscribe()),
        feed_unsubscribe: (subscription) =>
            capture_async(() => backend.feed_unsubscribe(subscription)),
        file_policy: (handle) => capture_async(() => backend.file_policy(handle)),
        force_recheck: (handle, priority) =>
            capture_async(() => backend.force_recheck(handle, priority)),
        i2p_snapshot: () => capture_async(() => backend.i2p_snapshot()),
        i2p_start: (nickname) => capture_async(() => backend.i2p_start(nickname)),
        i2p_stop: () => capture_async(() => backend.i2p_stop()),
        ip_filter_snapshot: () => capture_async(() => backend.ip_filter_snapshot()),
        listen_tcp: (options) => capture_async(() => backend.listen_tcp(options)),
        listen_tcp_snapshot: () => capture_async(() => backend.listen_tcp_snapshot()),
        listen_tcp_stop: () => capture_async(() => backend.listen_tcp_stop()),
        load_state: (state) => capture_async(() => backend.load_state(state)),
        lsd_snapshot: () => capture_async(() => backend.lsd_snapshot()),
        lsd_start: (options) => capture_async(() => backend.lsd_start(options)),
        lsd_stop: () => capture_async(() => backend.lsd_stop()),
        metadata: (handle) => capture_async(() => backend.metadata(handle)),
        move_storage: (handle, path, flags) =>
            capture_async(() => backend.move_storage(handle, path, flags)),
        natpmp_snapshot: () => capture_async(() => backend.natpmp_snapshot()),
        natpmp_start: (options) => capture_async(() => backend.natpmp_start(options)),
        natpmp_stop: () => capture_async(() => backend.natpmp_stop()),
        on: alert_emitter(pop_alerts),
        parse_rss_feed: (feed) => capture_async(() => backend.parse_rss_feed(feed)),
        pause: (handle) => capture_async(() => backend.pause(handle)),
        peer_class: (name) => capture_async(() => backend.peer_class(name)),
        peer_info: (handle) => capture_async(() => backend.peer_info(handle)),
        pop_alerts,
        port_mapping_snapshot: () => capture_async(() => backend.port_mapping_snapshot()),
        port_mapping_start: (options) => capture_async(() => backend.port_mapping_start(options)),
        port_mapping_stop: () => capture_async(() => backend.port_mapping_stop()),
        post_dht_stats: () => capture_async(() => backend.post_dht_stats()),
        post_session_stats: () => capture_async(() => backend.post_session_stats()),
        post_torrent_updates: () => capture_async(() => backend.post_torrent_updates()),
        prioritize: (handle, range) => capture_async(() => backend.prioritize(handle, range)),
        publish_mutable_torrent: (options) =>
            capture_async(() => backend.publish_mutable_torrent(options)),
        queue_position_bottom: (handle) =>
            capture_async(() => backend.queue_position_bottom(handle)),
        queue_position_down: (handle) => capture_async(() => backend.queue_position_down(handle)),
        queue_position_top: (handle) => capture_async(() => backend.queue_position_top(handle)),
        queue_position_up: (handle) => capture_async(() => backend.queue_position_up(handle)),
        queue_status: (handle) => capture_async(() => backend.queue_status(handle)),
        rate_limits: (handle) => capture_async(() => backend.rate_limits(handle)),
        read: (handle, range) => capture_async(() => backend.read(handle, range)),
        read_fence: (handle, ticket) => capture_async(() => backend.read_fence(handle, ticket)),
        read_reserved: (handle, range) => capture_async(() => backend.read_reserved(handle, range)),
        reannounce: (handle) => capture_async(() => backend.reannounce(handle)),
        release_range: (handle, token) => capture_async(() => backend.release_range(handle, token)),
        remove: (handle) => capture_async(() => backend.remove(handle)),
        remove_web_seed: (handle, url, kind) =>
            capture_async(() => backend.remove_web_seed(handle, url, kind)),
        rename_file: (handle, file_index, path) =>
            capture_async(() => backend.rename_file(handle, file_index, path)),
        replace_trackers: (handle, trackers) =>
            capture_async(() => backend.replace_trackers(handle, trackers)),
        request_read_fence: (handle, token) =>
            capture_async(() => backend.request_read_fence(handle, token)),
        reservation_snapshot: (handle, token) =>
            capture_async(() => backend.reservation_snapshot(handle, token)),
        reserve_range: (handle, range) => capture_async(() => backend.reserve_range(handle, range)),
        resume: (handle) => capture_async(() => backend.resume(handle)),
        rtc_snapshot: () => capture_async(() => backend.rtc_snapshot()),
        save_resume_data: (handle) => capture_async(() => backend.save_resume_data(handle)),
        save_state: () => capture_async(() => backend.save_state()),
        scrape_tracker: (handle, tracker_index) =>
            capture_async(() => backend.scrape_tracker(handle, tracker_index)),
        session_settings: () => capture_async(() => backend.session_settings()),
        session_stats: () => capture_async(() => backend.session_stats()),
        set_active_checking: (limit) => capture_async(() => backend.set_active_checking(limit)),
        set_auto_managed: (handle, enabled) =>
            capture_async(() => backend.set_auto_managed(handle, enabled)),
        set_check_paused: (handle, paused) =>
            capture_async(() => backend.set_check_paused(handle, paused)),
        set_file_priorities: (handle, priorities, options) =>
            capture_async(() => backend.set_file_priorities(handle, priorities, options)),
        set_ip_filter: (rules) => capture_async(() => backend.set_ip_filter(rules)),
        set_max_connections: (handle, max_connections) =>
            capture_async(() => backend.set_max_connections(handle, max_connections)),
        set_max_uploads: (handle, max_uploads) =>
            capture_async(() => backend.set_max_uploads(handle, max_uploads)),
        set_peer_class: (name, options) =>
            capture_async(() => backend.set_peer_class(name, options)),
        set_port_filter: (rules) => capture_async(() => backend.set_port_filter(rules)),
        set_rate_limits: (limits, handle) =>
            capture_async(() => backend.set_rate_limits(limits, handle)),
        set_resume_directory: (path) => capture_async(() => backend.set_resume_directory(path)),
        set_rtc_trackers: (options) => capture_async(() => backend.set_rtc_trackers(options)),
        set_ssl_certificate: (handle, certificate_pem, private_key_pem) =>
            capture_async(() =>
                backend.set_ssl_certificate(handle, certificate_pem, private_key_pem)
            ),
        set_super_seeding: (handle, enabled) =>
            capture_async(() => backend.set_super_seeding(handle, enabled)),
        similar_torrents: (handle) => capture_async(() => backend.similar_torrents(handle)),
        snapshot: (handle) => capture_async(() => backend.snapshot(handle)),
        start: (options) => capture_async(() => backend.start(options)),
        start_seed: (options) => capture_async(() => backend.start_seed(options)),
        start_v2: (options) => capture_async(() => backend.start_v2(options)),
        super_seeding: (handle) => capture_async(() => backend.super_seeding(handle)),
        torrent_is_i2p: (handle) => capture_async(() => backend.torrent_is_i2p(handle)),
        torrent_limits: (handle) => capture_async(() => backend.torrent_limits(handle)),
        torrent_status: (handle) => capture_async(() => backend.torrent_status(handle)),
        torrent_update_url: (torrent) => capture_async(() => backend.torrent_update_url(torrent)),
        trackers: (handle) => capture_async(() => backend.trackers(handle)),
        watch_mutable_torrent: (uri, options) =>
            capture_async(() => backend.watch_mutable_torrent(uri, options)),
        web_seeds: (handle) => capture_async(() => backend.web_seeds(handle)),
        [Symbol.asyncDispose]: () => backend.close(),
        ...piece_wrappers(backend),
    } satisfies Engine);
}

function piece_wrappers(backend: EngineBackend): Pick<Engine, PieceMethods> {
    return {
        clear_piece_deadlines: (handle) =>
            capture_async(() => backend.clear_piece_deadlines(handle)),
        download_queue: (handle) => capture_async(() => backend.download_queue(handle)),
        file_progress: (handle) => capture_async(() => backend.file_progress(handle)),
        have_piece: (handle, piece_index) =>
            capture_async(() => backend.have_piece(handle, piece_index)),
        piece_availability: (handle) => capture_async(() => backend.piece_availability(handle)),
        piece_priorities: (handle) => capture_async(() => backend.piece_priorities(handle)),
        piece_priority: (handle, piece_index) =>
            capture_async(() => backend.piece_priority(handle, piece_index)),
        prioritize_pieces: (handle, priorities) =>
            capture_async(() => backend.prioritize_pieces(handle, priorities)),
        read_piece: (handle, piece_index) =>
            capture_async(() => backend.read_piece(handle, piece_index)),
        read_piece_data: (handle, piece_index) =>
            capture_async(() => backend.read_piece_data(handle, piece_index)),
        reset_piece_deadline: (handle, piece_index) =>
            capture_async(() => backend.reset_piece_deadline(handle, piece_index)),
        sequential_download: (handle) => capture_async(() => backend.sequential_download(handle)),
        set_piece_deadline: (handle, piece_index, deadline_ms, options) =>
            capture_async(() =>
                backend.set_piece_deadline(handle, piece_index, deadline_ms, options)
            ),
        set_piece_priority: (handle, piece_index, priority) =>
            capture_async(() => backend.set_piece_priority(handle, piece_index, priority)),
        set_sequential_download: (handle, enabled) =>
            capture_async(() => backend.set_sequential_download(handle, enabled)),
        set_upload_mode: (handle, enabled) =>
            capture_async(() => backend.set_upload_mode(handle, enabled)),
        upload_mode: (handle) => capture_async(() => backend.upload_mode(handle)),
    };
}
