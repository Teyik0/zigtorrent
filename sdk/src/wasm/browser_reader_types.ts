import type { Result } from "../result";
import type { TorrentMetadata } from "../types";
import type { BrowserSeedStorage } from "./browser_seed_types";

export type BrowserReaderOptions = Readonly<{
    torrent: Uint8Array;
    storage: BrowserSeedStorage;
    timeout_ms?: number;
    signal?: AbortSignal;
}>;

export interface BrowserVerifiedReader {
    close(): Promise<Result<void>>;
    readonly metadata: TorrentMetadata;
    read(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>): Promise<Result<void>>;
}
