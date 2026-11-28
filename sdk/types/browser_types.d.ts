import type { Result, SdkError } from "./result.d.ts";
import type { TorrentMetadata } from "./types.d.ts";

export interface BrowserStorage {
    flush(): Promise<void>;
    read_existing?(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>): Promise<boolean>;
    write(offset_bytes: bigint, bytes: Uint8Array<ArrayBuffer>): Promise<void>;
}

export type BrowserDownloadOptions = Readonly<{
    torrent: Uint8Array;
    channel: RTCDataChannel;
    storage: BrowserStorage;
    timeout_ms?: number;
    peer_id?: Uint8Array;
    resume_existing?: boolean;
    signal?: AbortSignal;
}>;

export type BrowserIceServer = Readonly<{
    urls: readonly string[];
    username?: string;
    credential?: string;
}>;

export type WebTorrentDownloadOptions = Readonly<{
    torrent: Uint8Array;
    tracker_url: string;
    storage: BrowserStorage;
    timeout_ms?: number;
    peer_id?: Uint8Array;
    resume_existing?: boolean;
    signal?: AbortSignal;
    ice_transport_policy?: "all" | "relay";
    ice_servers?: readonly BrowserIceServer[];
}>;

export type WebTorrentMagnetDownloadOptions = Readonly<{
    magnet: string;
    tracker_url: string;
    create_storage(metadata: TorrentMetadata): Promise<BrowserStorage>;
    timeout_ms?: number;
    peer_id?: Uint8Array;
    resume_existing?: boolean;
    signal?: AbortSignal;
    ice_transport_policy?: "all" | "relay";
    ice_servers?: readonly BrowserIceServer[];
}>;

export type BrowserDownloadSnapshot = Readonly<{
    phase:
        | "metadata"
        | "checking"
        | "transferring"
        | "storing"
        | "flushing"
        | "complete"
        | "failed"
        | "closed";
    total_bytes: bigint;
    received_bytes: bigint;
    verified_bytes: bigint;
    written_bytes: bigint;
    resumed_bytes: bigint;
    piece_count: number;
    error: SdkError | null;
    tracker_error: SdkError | null;
}>;

export interface BrowserDownload {
    close(): Promise<Result<void>>;
    readonly completion: Promise<Result<BrowserDownloadSnapshot>>;
    readonly metadata: TorrentMetadata;
    snapshot(): Result<BrowserDownloadSnapshot>;
}
