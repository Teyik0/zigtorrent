import {
    type DhtOperationOutcome,
    type DhtOperationRequest,
    type DhtOperationStatus,
    decode_dht_operation_status,
    dht_operation_poll,
    dht_operation_release,
    encode_dht_operation_command,
    encode_dht_operation_start,
} from "./dht_operation_codec";
import type { EngineCommand } from "./engine_codec";
import { normalize_error } from "./result";
import type {
    DhtGetItemOptions,
    DhtItem,
    DhtPublishMutableTorrentOptions,
    DhtPutItemOptions,
    DhtPutResult,
    DhtResolveMutableTorrentOptions,
    DhtSampleOptions,
    DhtSamples,
    DhtScrapeEstimate,
    DhtScrapeOptions,
    MutableTorrentPublication,
    MutableTorrentResolution,
} from "./types";

type Session = Readonly<{ id: number; closed: boolean; command: EngineCommand }>;

export type DhtOperationBackend = Readonly<{
    dht_get_item(options: DhtGetItemOptions): Promise<DhtItem>;
    dht_publish_mutable_torrent(
        options: DhtPublishMutableTorrentOptions
    ): Promise<MutableTorrentPublication>;
    dht_put_item(options: DhtPutItemOptions): Promise<DhtPutResult>;
    dht_resolve_mutable_torrent(
        options: DhtResolveMutableTorrentOptions
    ): Promise<MutableTorrentResolution>;
    dht_sample_infohashes(options: DhtSampleOptions): Promise<DhtSamples>;
    dht_scrape(options: DhtScrapeOptions): Promise<DhtScrapeEstimate>;
}>;

const poll_interval_ms = 10;

async function operation_command(
    session: Session,
    source: Uint8Array
): Promise<DhtOperationStatus> {
    for (;;) {
        if (session.closed) {
            throw new Error("EngineClosed");
        }
        try {
            const result = await session.command(source, decode_dht_operation_status);
            if (result.session_id !== session.id) {
                throw new Error("InvalidEngineSession");
            }
            return result;
        } catch (cause) {
            const { code } = normalize_error(cause);
            if (code !== "QueueFull" && code !== "EngineBusy") {
                throw cause;
            }
            await new Promise((resolve) => setTimeout(resolve, 5));
        }
    }
}

async function release_operation(session: Session, id: number): Promise<void> {
    try {
        await operation_command(
            session,
            encode_dht_operation_command(dht_operation_release, session.id, id)
        );
    } catch (cause) {
        const { code } = normalize_error(cause);
        if (
            code !== "InvalidDhtOperation" &&
            code !== "EngineClosed" &&
            code !== "InvalidEngineSession"
        ) {
            throw cause;
        }
    }
}

async function await_operation(session: Session, id: number): Promise<DhtOperationOutcome> {
    for (;;) {
        const result = await operation_command(
            session,
            encode_dht_operation_command(dht_operation_poll, session.id, id)
        );
        if (result.job_id !== id || result.phase === "released") {
            throw new Error("InvalidDhtOperationSnapshot");
        }
        if (result.outcome) {
            return result.outcome;
        }
        await new Promise((resolve) => setTimeout(resolve, poll_interval_ms));
    }
}

async function run_operation(
    session: Session,
    request: DhtOperationRequest
): Promise<DhtOperationOutcome> {
    if (session.closed) {
        throw new Error("EngineClosed");
    }
    const source = encode_dht_operation_start(session.id, request);
    const started = await operation_command(session, source);
    if (started.phase !== "running") {
        throw new Error("InvalidDhtOperationSnapshot");
    }
    let settled = false;
    try {
        const outcome = await await_operation(session, started.job_id);
        settled = true;
        if (outcome.kind !== request.kind) {
            throw new Error("InvalidDhtOperationSnapshot");
        }
        return outcome;
    } catch (cause) {
        const { code } = normalize_error(cause);
        if (!(settled || session.closed) && code !== "InvalidDhtOperation") {
            await release_operation(session, started.job_id);
        }
        throw cause;
    }
}

function salt_hex(salt: Uint8Array | undefined): string {
    return Array.from(salt ?? [], (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function with_salt(
    publication: MutableTorrentPublication,
    salt: Uint8Array | undefined
): MutableTorrentPublication {
    const text = salt_hex(salt);
    const uri = text.length === 0 ? publication.uri : `${publication.uri}&s=${text}`;
    return Object.freeze({ ...publication, uri });
}

export function dht_operation_methods(session: Session): DhtOperationBackend {
    let tail: Promise<unknown> = Promise.resolve();
    const serialized = <T>(run: () => Promise<T>): Promise<T> => {
        const result = tail.then(run, run);
        tail = result.catch(() => undefined);
        return result;
    };
    const start_get = (options: DhtGetItemOptions) =>
        serialized(() => run_operation(session, { kind: "get_item", options }));
    const start_put = (options: DhtPutItemOptions) =>
        serialized(() => run_operation(session, { kind: "put_item", options }));
    const start_scrape = (options: DhtScrapeOptions) =>
        serialized(() => run_operation(session, { kind: "scrape", options }));
    const start_sample = (options: DhtSampleOptions) =>
        serialized(() => run_operation(session, { kind: "sample_infohashes", options }));
    const start_resolve = (options: DhtResolveMutableTorrentOptions) =>
        serialized(() => run_operation(session, { kind: "resolve_mutable_torrent", options }));
    const start_publish = (options: DhtPublishMutableTorrentOptions) =>
        serialized(() => run_operation(session, { kind: "publish_mutable_torrent", options }));
    return {
        async dht_get_item(options) {
            const outcome = await start_get(options);
            if (outcome.kind !== "get_item") {
                throw new Error("InvalidDhtOperationSnapshot");
            }
            return outcome.item;
        },
        async dht_publish_mutable_torrent(options) {
            const outcome = await start_publish(options);
            if (outcome.kind !== "publish_mutable_torrent") {
                throw new Error("InvalidDhtOperationSnapshot");
            }
            return with_salt(outcome.publication, options.salt);
        },
        async dht_put_item(options) {
            const outcome = await start_put(options);
            if (outcome.kind !== "put_item") {
                throw new Error("InvalidDhtOperationSnapshot");
            }
            return outcome.put;
        },
        async dht_resolve_mutable_torrent(options) {
            const outcome = await start_resolve(options);
            if (outcome.kind !== "resolve_mutable_torrent") {
                throw new Error("InvalidDhtOperationSnapshot");
            }
            return outcome.resolution;
        },
        async dht_sample_infohashes(options) {
            const outcome = await start_sample(options);
            if (outcome.kind !== "sample_infohashes") {
                throw new Error("InvalidDhtOperationSnapshot");
            }
            return outcome.samples;
        },
        async dht_scrape(options) {
            const outcome = await start_scrape(options);
            if (outcome.kind !== "scrape") {
                throw new Error("InvalidDhtOperationSnapshot");
            }
            return outcome.estimate;
        },
    };
}
