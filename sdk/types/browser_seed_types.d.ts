import type { BrowserIceServer } from "./browser_types.d.ts";
import type { Result, SdkError } from "./result.d.ts";
import type { TorrentMetadata } from "./types.d.ts";

export interface BrowserSeedStorage {
    read(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>): Promise<void>;
}

export type BrowserSeedOptions = Readonly<{
    torrent: Uint8Array;
    tracker_url: string;
    storage: BrowserSeedStorage;
    timeout_ms?: number;
    peer_id?: Uint8Array;
    ice_transport_policy?: "all" | "relay";
    ice_servers?: readonly BrowserIceServer[];
    signal?: AbortSignal;
}>;

export type BrowserSeedSnapshot = Readonly<{
    phase: "verifying" | "waiting" | "seeding" | "closed" | "failed";
    total_bytes: bigint;
    verified_bytes: bigint;
    uploaded_bytes: bigint;
    piece_count: number;
    peers_connected: 0 | 1;
    close_reason: "none" | "peer_closed" | "canceled";
    error: SdkError | null;
    tracker_error: SdkError | null;
}>;

export interface BrowserSeed {
    close(): Promise<Result<void>>;
    readonly completion: Promise<Result<BrowserSeedSnapshot>>;
    readonly metadata: TorrentMetadata;
    snapshot(): Result<BrowserSeedSnapshot>;
}
