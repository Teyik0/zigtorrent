import type { BrowserSeed, BrowserSeedOptions } from "./browser_seed_types.d.ts";
import type {
    BrowserDownload,
    BrowserDownloadOptions,
    WebTorrentDownloadOptions,
    WebTorrentMagnetDownloadOptions,
} from "./browser_types.d.ts";
import type { Result } from "./result.d.ts";
import type { Inspector } from "./types.d.ts";

export type {
    BrowserSeed,
    BrowserSeedOptions,
    BrowserSeedSnapshot,
    BrowserSeedStorage,
} from "./browser_seed_types.d.ts";
export type {
    BrowserDownload,
    BrowserDownloadOptions,
    BrowserDownloadSnapshot,
    BrowserIceServer,
    BrowserStorage,
    WebTorrentDownloadOptions,
    WebTorrentMagnetDownloadOptions,
} from "./browser_types.d.ts";

export declare function create_wasm_download(
    binary: BufferSource,
    options: BrowserDownloadOptions
): Promise<Result<BrowserDownload>>;

export declare function create_webtorrent_download(
    binary: BufferSource,
    options: WebTorrentDownloadOptions
): Promise<Result<BrowserDownload>>;

export declare function create_wasm_inspector(binary: BufferSource): Promise<Result<Inspector>>;

export declare function create_webtorrent_seed(
    binary: BufferSource,
    options: BrowserSeedOptions
): Promise<Result<BrowserSeed>>;

export declare function create_webtorrent_magnet_download(
    binary: BufferSource,
    options: WebTorrentMagnetDownloadOptions
): Promise<Result<BrowserDownload>>;

export { browser_transfer_capabilities } from "./browser_capabilities";

export type { BrowserReaderOptions, BrowserVerifiedReader } from "./browser_reader_types.d.ts";
export declare function create_wasm_verified_reader(
    binary: BufferSource,
    options: import("./browser_reader_types.d.ts").BrowserReaderOptions
): Promise<Result<import("./browser_reader_types.d.ts").BrowserVerifiedReader>>;
