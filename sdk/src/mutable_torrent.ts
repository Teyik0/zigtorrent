import { btih_magnet, is_mutable_magnet, mutable_source_link } from "./magnet_link";
import { capture_async, normalize_error } from "./result";
import type {
    AddedMagnet,
    AddMagnetOptions,
    DhtPublishMutableTorrentOptions,
    DhtResolveMutableTorrentOptions,
    DownloadOptions,
    MutableTorrentKnown,
    MutableTorrentPublication,
    MutableTorrentPublisher,
    MutableTorrentResolution,
    MutableTorrentWatch,
    PublishMutableTorrentOptions,
    TransferSnapshot,
    WatchMutableTorrentOptions,
} from "./types";

export const watch_interval_ms_min = 1000;
export const watch_interval_ms_max = 86_400_000;
export const republish_interval_ms_default = 1_800_000;

export type MutableTorrentBackend = Readonly<{
    dht_publish_mutable_torrent(
        options: DhtPublishMutableTorrentOptions
    ): Promise<MutableTorrentPublication>;
    dht_resolve_mutable_torrent(
        options: DhtResolveMutableTorrentOptions
    ): Promise<MutableTorrentResolution>;
    snapshot(handle: number): Promise<TransferSnapshot>;
    start(options: DownloadOptions): Promise<number>;
}>;

export type MutableTorrentMethods = Readonly<{
    add_magnet(uri: string, options: AddMagnetOptions): Promise<AddedMagnet>;
    publish_mutable_torrent(
        options: PublishMutableTorrentOptions
    ): Promise<MutableTorrentPublisher>;
    watch_mutable_torrent(
        uri: string,
        options: WatchMutableTorrentOptions
    ): Promise<MutableTorrentWatch>;
}>;

function options_object(options: unknown): void {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidEngineRequest");
    }
}

function known_of(resolution: MutableTorrentResolution): MutableTorrentKnown {
    return Object.freeze({ info_hash: resolution.info_hash, seq: resolution.seq });
}

async function add_magnet(
    backend: MutableTorrentBackend,
    uri: string,
    options: AddMagnetOptions
): Promise<AddedMagnet> {
    options_object(options);
    const { resolve, ...download } = options;
    let magnet = uri;
    let mutable: MutableTorrentKnown | null = null;
    if (is_mutable_magnet(uri)) {
        if (resolve !== undefined) {
            options_object(resolve);
        }
        const resolution = await backend.dht_resolve_mutable_torrent({ ...resolve, uri });
        magnet = btih_magnet(uri, resolution.info_hash);
        mutable = known_of(resolution);
    }
    const handle = await backend.start({ ...download, magnet });
    const snapshot = await backend.snapshot(handle);
    return Object.freeze({ handle, magnet, mutable, snapshot });
}

function validate_watch(uri: string, options: WatchMutableTorrentOptions): void {
    options_object(options);
    mutable_source_link(uri);
    const { interval_ms, on_error, on_update } = options;
    if (
        !Number.isInteger(interval_ms) ||
        interval_ms < watch_interval_ms_min ||
        interval_ms > watch_interval_ms_max
    ) {
        throw new RangeError("InvalidTimeout");
    }
    if (
        typeof on_update !== "function" ||
        !(on_error === undefined || typeof on_error === "function")
    ) {
        throw new TypeError("InvalidEngineRequest");
    }
}

function watch(
    backend: MutableTorrentBackend,
    uri: string,
    options: WatchMutableTorrentOptions
): MutableTorrentWatch {
    validate_watch(uri, options);
    const { interval_ms, known: initial, on_error, on_update, ...request } = options;
    let known = initial;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const tick = async () => {
        try {
            const resolution = await backend.dht_resolve_mutable_torrent({
                ...request,
                known,
                uri,
            });
            if (stopped) {
                return;
            }
            known = known_of(resolution);
            if (resolution.update === "changed") {
                on_update(resolution);
            }
        } catch (cause) {
            if (stopped) {
                return;
            }
            const error = normalize_error(cause);
            stopped = error.code === "EngineClosed";
            on_error?.(error);
        }
        if (!stopped) {
            timer = setTimeout(tick, interval_ms);
        }
    };
    timer = setTimeout(tick, 0);
    return Object.freeze({
        stop() {
            stopped = true;
            clearTimeout(timer);
        },
    });
}

function validate_publish(options: PublishMutableTorrentOptions): number {
    options_object(options);
    const interval_ms = options.interval_ms ?? republish_interval_ms_default;
    if (
        !Number.isInteger(interval_ms) ||
        interval_ms < watch_interval_ms_min ||
        interval_ms > watch_interval_ms_max
    ) {
        throw new RangeError("InvalidTimeout");
    }
    const { known, on_error, on_publish } = options;
    if (
        (on_publish !== undefined && typeof on_publish !== "function") ||
        (on_error !== undefined && typeof on_error !== "function")
    ) {
        throw new TypeError("InvalidEngineRequest");
    }
    if (known !== undefined) {
        options_object(known);
    }
    return interval_ms;
}

function next_known(known: MutableTorrentKnown | undefined): Partial<{ seq: bigint; cas: bigint }> {
    return known === undefined ? {} : { cas: known.seq, seq: known.seq + 1n };
}

async function publish(
    backend: MutableTorrentBackend,
    options: PublishMutableTorrentOptions
): Promise<MutableTorrentPublisher> {
    const interval_ms = validate_publish(options);
    const { interval_ms: _, known, on_error, on_publish, info_hash, ...request } = options;
    const seed = new Uint8Array(options.seed);
    const salt = options.salt === undefined ? undefined : new Uint8Array(options.salt);
    let current = await backend.dht_publish_mutable_torrent({
        ...request,
        ...next_known(known),
        info_hash,
        salt,
        seed,
    });
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const put = async (target: string, sequence: Partial<{ seq: bigint; cas: bigint }>) => {
        if (stopped) {
            throw new Error("Canceled");
        }
        const publication = await backend.dht_publish_mutable_torrent({
            ...request,
            ...sequence,
            info_hash: target,
            salt,
            seed,
        });
        current = publication;
        on_publish?.(publication);
        return publication;
    };
    const tick = async () => {
        try {
            await put(current.info_hash, { seq: current.seq });
        } catch (cause) {
            const error = normalize_error(cause);
            stopped ||= error.code === "EngineClosed";
            if (!stopped) {
                on_error?.(error);
            }
        }
        if (!stopped) {
            timer = setTimeout(tick, interval_ms);
        }
    };
    timer = setTimeout(tick, interval_ms);
    return Object.freeze({
        current: () => current,
        republish: () => capture_async(() => put(current.info_hash, { seq: current.seq })),
        stop() {
            stopped = true;
            clearTimeout(timer);
            seed.fill(0);
        },
        update: (target: string) => capture_async(() => put(target, next_known(current))),
        uri: current.uri,
    });
}

export function mutable_torrent_methods(
    backend: () => MutableTorrentBackend
): MutableTorrentMethods {
    return {
        add_magnet: (uri, options) => add_magnet(backend(), uri, options),
        publish_mutable_torrent: (options) => publish(backend(), options),
        watch_mutable_torrent: async (uri, options) => watch(backend(), uri, options),
    };
}
