import type {
    Alert,
    AlertBatch,
    AlertListenerOptions,
    AlertListeners,
    AlertStreamOptions,
    AlertType,
    PeerInfo,
    QueueStatus,
    SessionStats,
    TorrentStatus,
} from "./alert_types";
import {
    alert_operations,
    alert_types,
    decode_alerts,
    decode_peers,
    decode_post_ack,
    decode_queue_status,
    decode_session_stats,
    decode_torrent_status,
    encode_alert_command,
    pop_max,
    post_kinds,
    queue_actions,
} from "./alerts_codec";
import type { EngineCommand } from "./engine_codec";
import { normalize_error, type Result, type SdkError } from "./result";

type Session = Readonly<{ id: number; closed: boolean; command: EngineCommand }>;

const pop_rounds_max = 64;
const interval_default_ms = 100;
const interval_min_ms = 1;
const interval_max_ms = 60_000;

export type AlertBackend = Readonly<{
    peer_info(handle: number): Promise<readonly PeerInfo[]>;
    pop_alerts(): Promise<AlertBatch>;
    post_dht_stats(): Promise<void>;
    post_session_stats(): Promise<void>;
    post_torrent_updates(): Promise<number>;
    queue_position_bottom(handle: number): Promise<QueueStatus>;
    queue_position_down(handle: number): Promise<QueueStatus>;
    queue_position_top(handle: number): Promise<QueueStatus>;
    queue_position_up(handle: number): Promise<QueueStatus>;
    queue_status(handle: number): Promise<QueueStatus>;
    session_stats(): Promise<SessionStats>;
    set_auto_managed(handle: number, enabled: boolean): Promise<QueueStatus>;
    torrent_status(handle: number): Promise<TorrentStatus>;
}>;

function require_handle(session: Session, handle: number): void {
    if (session.closed) {
        throw new Error("EngineClosed");
    }
    if (!Number.isInteger(handle) || handle < 1 || handle > 0xff_ff_ff_fe) {
        throw new RangeError("InvalidHandle");
    }
}

async function run<T extends { session_id: number }>(
    session: Session,
    source: Uint8Array,
    decode: (bytes: Uint8Array) => T
): Promise<T> {
    if (session.closed) {
        throw new Error("EngineClosed");
    }
    const result = await session.command(source, decode);
    if (result.session_id !== session.id) {
        throw new Error("InvalidEngineSession");
    }
    return result;
}

async function pop_all(session: Session): Promise<AlertBatch> {
    const alerts: Alert[] = [];
    let pending = 0;
    let dropped_total = 0n;
    let round = 0;
    for (;;) {
        const source = encode_alert_command(alert_operations.pop_alerts, session.id, 0, pop_max);
        const batch = await run(session, source, decode_alerts);
        alerts.push(...batch.alerts);
        ({ pending, dropped_total } = batch);
        round += 1;
        if (pending === 0 || round === pop_rounds_max) {
            break;
        }
    }
    return Object.freeze({ alerts: Object.freeze(alerts), dropped_total, pending });
}

async function post_command(session: Session, kind: number): Promise<number> {
    const source = encode_alert_command(alert_operations.post_alerts, session.id, 0, kind);
    const result = await run(session, source, decode_post_ack);
    if (result.kind !== kind) {
        throw new Error("InvalidAlertPost");
    }
    return result.posted;
}

function queue_command(session: Session, handle: number, action: number, value = 0) {
    require_handle(session, handle);
    const source = encode_alert_command(alert_operations.queue, session.id, handle, action, value);
    return run(session, source, decode_queue_status).then((result) => {
        if (result.status.handle !== handle) {
            throw new Error("InvalidEngineHandle");
        }
        return result.status;
    });
}

export function alert_methods(session: Session): AlertBackend {
    const move = (handle: number, direction: number) =>
        queue_command(session, handle, 2, direction);
    return {
        async peer_info(handle) {
            require_handle(session, handle);
            const source = encode_alert_command(alert_operations.peer_info, session.id, handle);
            const result = await run(session, source, decode_peers);
            if (result.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.peers;
        },
        pop_alerts: () => pop_all(session),
        async post_dht_stats() {
            await post_command(session, post_kinds.dht_stats);
        },
        async post_session_stats() {
            await post_command(session, post_kinds.session_stats);
        },
        post_torrent_updates: () => post_command(session, post_kinds.torrent_updates),
        queue_position_bottom: (handle) => move(handle, queue_actions.bottom),
        queue_position_down: (handle) => move(handle, queue_actions.down),
        queue_position_top: (handle) => move(handle, queue_actions.top),
        queue_position_up: (handle) => move(handle, queue_actions.up),
        queue_status: (handle) => queue_command(session, handle, 0),
        async session_stats() {
            const source = encode_alert_command(alert_operations.session_stats, session.id);
            return (await run(session, source, decode_session_stats)).stats;
        },
        set_auto_managed(handle, enabled) {
            if (typeof enabled !== "boolean") {
                throw new TypeError("InvalidEngineRequest");
            }
            return queue_command(session, handle, 1, enabled ? 1 : 0);
        },
        async torrent_status(handle) {
            require_handle(session, handle);
            const source = encode_alert_command(
                alert_operations.torrent_status,
                session.id,
                handle
            );
            const result = await run(session, source, decode_torrent_status);
            if (result.status.handle !== handle) {
                throw new Error("InvalidEngineHandle");
            }
            return result.status;
        },
    };
}

type PopAlerts = () => Promise<Result<AlertBatch>>;

function interval_of(value: number | undefined): number {
    const interval = value ?? interval_default_ms;
    if (!Number.isInteger(interval) || interval < interval_min_ms || interval > interval_max_ms) {
        throw new RangeError("InvalidAlertInterval");
    }
    return interval;
}

function sleep(milliseconds: number, signal?: AbortSignal): Promise<void> {
    return new Promise((resolve) => {
        if (signal?.aborted) {
            resolve();
            return;
        }
        const timer = setTimeout(done, milliseconds);
        function done() {
            clearTimeout(timer);
            signal?.removeEventListener("abort", done);
            resolve();
        }
        signal?.addEventListener("abort", done, { once: true });
    });
}

function validate_type(type: unknown): void {
    if (type !== "*" && !alert_types.includes(type as AlertType)) {
        throw new TypeError("InvalidAlertType");
    }
}

export function alert_stream(
    pop: PopAlerts,
    options: AlertStreamOptions = {}
): AsyncGenerator<Alert, void, undefined> {
    const interval = interval_of(options.interval_ms);
    if (options.types !== undefined) {
        for (const type of options.types) {
            validate_type(type);
        }
    }
    const types = options.types === undefined ? null : new Set<AlertType>(options.types);
    return poll_alerts(pop, interval, types, options.signal);
}

async function* poll_alerts(
    pop: PopAlerts,
    interval: number,
    types: ReadonlySet<AlertType> | null,
    signal?: AbortSignal
): AsyncGenerator<Alert, void, undefined> {
    for (;;) {
        if (signal?.aborted) {
            return;
        }
        const batch = await pop();
        if (batch.error !== null) {
            if (batch.error.code === "EngineClosed") {
                return;
            }
            throw batch.error;
        }
        for (const alert of batch.data.alerts) {
            if (types === null || types.has(alert.type)) {
                yield alert;
            }
        }
        if (batch.data.pending === 0) {
            await sleep(interval, signal);
        }
    }
}

type Registration = { type: AlertType | "*"; listener: (alert: Alert) => void };

function rethrow_later(cause: unknown): void {
    queueMicrotask(() => {
        throw cause;
    });
}

export function alert_emitter(pop: PopAlerts) {
    const registrations = new Set<Registration>();
    let running = false;
    let interval = interval_default_ms;
    let report: ((error: SdkError) => void) | undefined;
    let failure_code: string | null = null;
    const fail = (cause: unknown) => {
        const handler = report;
        if (handler === undefined) {
            rethrow_later(cause);
            return;
        }
        try {
            handler(normalize_error(cause));
        } catch (nested) {
            rethrow_later(nested);
        }
    };
    const dispatch = (alert: Alert) => {
        for (const registration of [...registrations]) {
            if (registration.type !== "*" && registration.type !== alert.type) {
                continue;
            }
            try {
                registration.listener(alert);
            } catch (cause) {
                fail(cause);
            }
        }
    };
    const observe_failure = (error: SdkError) => {
        if (error.code !== "EngineBusy" && error.code !== failure_code) {
            failure_code = error.code;
            if (report !== undefined) {
                fail(error);
            }
        }
    };
    const loop = async () => {
        while (registrations.size > 0) {
            const batch = await pop();
            if (batch.error?.code === "EngineClosed") {
                break;
            }
            if (batch.error !== null) {
                observe_failure(batch.error);
                await sleep(interval);
                continue;
            }
            failure_code = null;
            for (const alert of batch.data.alerts) {
                dispatch(alert);
            }
            if (batch.data.pending === 0) {
                await sleep(interval);
            }
        }
        running = false;
    };
    return function on<Type extends keyof AlertListeners>(
        type: Type,
        listener: AlertListeners[Type],
        options: AlertListenerOptions = {}
    ): () => void {
        validate_type(type);
        if (typeof listener !== "function") {
            throw new TypeError("InvalidAlertListener");
        }
        interval = interval_of(options.interval_ms ?? interval);
        report = options.on_error ?? report;
        const registration: Registration = {
            listener: listener as (alert: Alert) => void,
            type,
        };
        registrations.add(registration);
        if (!running) {
            running = true;
            loop().catch(() => {
                running = false;
            });
        }
        return () => {
            registrations.delete(registration);
        };
    };
}
