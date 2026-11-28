import type { EngineCommand } from "./engine_codec";
import {
    decode_feed_subscription,
    decode_feed_update,
    decode_rss_feed,
    decode_torrent_update_outcome,
    decode_torrent_update_url,
    encode_feed_request,
    encode_subscription_request,
    type FeedRequest,
    feed_operation_accept,
    feed_operation_evaluate_update,
    feed_operation_parse_rss,
    feed_operation_subscribe,
    feed_operation_unsubscribe,
    feed_operation_update_url,
    type SubscriptionRequest,
} from "./feeds_codec";
import type {
    DistributedFeedUpdate,
    FeedAcceptOptions,
    FeedSubscriptionState,
    RssFeed,
    TorrentUpdateOutcome,
    TorrentUpdatePollOptions,
    TorrentUpdateResponseOptions,
    TorrentUpdateUrl,
} from "./types";

type Session = Readonly<{ id: number; closed: boolean; command: EngineCommand }>;

export type FeedBackend = Readonly<{
    evaluate_torrent_update(
        current: Uint8Array,
        response: Uint8Array,
        options?: TorrentUpdateResponseOptions
    ): Promise<TorrentUpdateOutcome>;
    parse_rss_feed(feed: Uint8Array): Promise<RssFeed>;
    torrent_update_url(torrent: Uint8Array): Promise<TorrentUpdateUrl>;
    feed_subscribe(): Promise<FeedSubscriptionState>;
    feed_accept(
        subscription: number,
        feed: Uint8Array,
        options?: FeedAcceptOptions
    ): Promise<DistributedFeedUpdate>;
    feed_unsubscribe(subscription: number): Promise<FeedSubscriptionState>;
}>;

export const torrent_update_poll_interval_ms_min = 60_000;
export const torrent_update_poll_interval_ms_max = 7 * 24 * 3600 * 1000;
export const torrent_update_poll_interval_ms_default = 3600 * 1000;

async function feed_command<T>(
    session: Session,
    request: FeedRequest,
    decode: (bytes: Uint8Array) => Readonly<{ session_id: number; value: T }>
): Promise<T> {
    if (session.closed) {
        throw new Error("EngineClosed");
    }
    const result = await session.command(encode_feed_request(session.id, request), decode);
    if (result.session_id !== session.id) {
        throw new Error("InvalidEngineSession");
    }
    return result.value;
}

async function subscription_command<T>(
    session: Session,
    request: SubscriptionRequest,
    decode: (bytes: Uint8Array) => Readonly<{ session_id: number; value: T }>
): Promise<T> {
    if (session.closed) {
        throw new Error("EngineClosed");
    }
    const result = await session.command(encode_subscription_request(session.id, request), decode);
    if (result.session_id !== session.id) {
        throw new Error("InvalidEngineSession");
    }
    return result.value;
}

function accept_options(options: unknown): FeedAcceptOptions {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidEngineRequest");
    }
    const { obtained_from } = options as FeedAcceptOptions;
    if (obtained_from !== undefined && typeof obtained_from !== "string") {
        throw new TypeError("InvalidFeedLink");
    }
    return options as FeedAcceptOptions;
}

export function feed_methods(session: Session): FeedBackend {
    const update_url = (torrent: Uint8Array) =>
        feed_command(
            session,
            { operation: feed_operation_update_url, payload: torrent },
            decode_torrent_update_url
        );
    return {
        async evaluate_torrent_update(current, response, options = {}) {
            if (options === null || typeof options !== "object") {
                throw new TypeError("InvalidEngineRequest");
            }
            const inspected = await update_url(current);
            return feed_command(
                session,
                {
                    info_hash: inspected.info_hash,
                    operation: feed_operation_evaluate_update,
                    originator: inspected.originator,
                    payload: response,
                    response: options,
                },
                decode_torrent_update_outcome
            );
        },
        feed_accept: (subscription, feed, options = {}) =>
            subscription_command(
                session,
                {
                    obtained_from: accept_options(options).obtained_from,
                    operation: feed_operation_accept,
                    subscription,
                    torrent: feed,
                },
                decode_feed_update
            ),
        feed_subscribe: () =>
            subscription_command(
                session,
                { operation: feed_operation_subscribe },
                decode_feed_subscription
            ),
        feed_unsubscribe: (subscription) =>
            subscription_command(
                session,
                { operation: feed_operation_unsubscribe, subscription },
                decode_feed_subscription
            ),
        parse_rss_feed(feed) {
            return feed_command(
                session,
                { operation: feed_operation_parse_rss, payload: feed },
                decode_rss_feed
            );
        },
        torrent_update_url: update_url,
    };
}

function poll_options(options: unknown): TorrentUpdatePollOptions {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidTimeout");
    }
    return options;
}

export function torrent_update_poll_interval_ms(options: TorrentUpdatePollOptions = {}): number {
    const { interval_ms, ttl_sec } = poll_options(options);
    if (interval_ms !== undefined && !(Number.isSafeInteger(interval_ms) && interval_ms >= 0)) {
        throw new RangeError("InvalidTimeout");
    }
    if (ttl_sec !== undefined && !(Number.isSafeInteger(ttl_sec) && ttl_sec >= 0)) {
        throw new RangeError("InvalidTimeout");
    }
    const requested =
        interval_ms ??
        (ttl_sec === undefined ? torrent_update_poll_interval_ms_default : ttl_sec * 1000);
    return Math.min(
        torrent_update_poll_interval_ms_max,
        Math.max(torrent_update_poll_interval_ms_min, requested)
    );
}
