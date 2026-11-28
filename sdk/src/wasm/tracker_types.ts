import type { TrackerCodec, TrackerStats } from "./tracker_codec";

export type BrowserIceServer = Readonly<{
    urls: readonly string[];
    username?: string;
    credential?: string;
}>;

export type TransportOptions = Readonly<{
    tracker_url: string;
    timeout_ms: number;
    ice_transport_policy?: "all" | "relay";
    ice_servers: readonly BrowserIceServer[];
    codec: TrackerCodec;
    on_failure(cause: unknown): void;
    stats(): TrackerStats;
}>;
