import type { Result, SdkError } from "../result";
import { capture, capture_async, normalize_error } from "../result";
import { BrowserCore } from "./browser_abi";
import { BrowserDriver } from "./browser_download";
import { browser_source_options } from "./browser_options";
import type {
    BrowserDownload,
    BrowserDownloadSnapshot,
    WebTorrentDownloadOptions,
} from "./browser_types";
import { BrowserTrackerCodec, type TrackerStats } from "./tracker_codec";
import { checked_tracker_options } from "./tracker_options";
import { BrowserTrackerTransport } from "./tracker_transport";

export function core_tracker_stats(core: BrowserCore): TrackerStats {
    const total_bytes = core.exports.zt_browser_total_bytes();
    const verified_bytes = core.exports.zt_browser_verified_bytes();
    if (verified_bytes > total_bytes) {
        throw new Error("InvalidEngineRequest");
    }
    return {
        downloaded_bytes: core.exports.zt_browser_received_bytes(),
        left_bytes:
            core.exports.zt_browser_source_len() === 0 ? null : total_bytes - verified_bytes,
    };
}

export class ManagedDownload {
    private readonly handle: BrowserDownload;
    private readonly transport: BrowserTrackerTransport;
    private tracker_error: SdkError | null = null;
    readonly completion: Promise<Result<BrowserDownloadSnapshot>>;

    constructor(handle: BrowserDownload, transport: BrowserTrackerTransport) {
        this.handle = handle;
        this.transport = transport;
        this.completion = handle.completion.then((result) => this.finalize(result));
    }

    private decorate(snapshot: BrowserDownloadSnapshot): BrowserDownloadSnapshot {
        if (this.transport.diagnostic !== null) {
            this.tracker_error = normalize_error(this.transport.diagnostic);
        }
        return Object.freeze({ ...snapshot, tracker_error: this.tracker_error });
    }

    private finalize(result: Result<BrowserDownloadSnapshot>): Result<BrowserDownloadSnapshot> {
        const lifecycle = capture(() => {
            if (result.error) {
                this.transport.close();
            } else {
                this.transport.complete();
            }
        });
        if (lifecycle.error) {
            this.tracker_error = Object.freeze(lifecycle.error);
        }
        return result.error ? result : { data: this.decorate(result.data), error: null };
    }

    private close(): Promise<Result<void>> {
        return capture_async(async () => {
            const result = await this.handle.close();
            const lifecycle = capture(() => this.transport.close());
            if (lifecycle.error) {
                this.tracker_error = Object.freeze(lifecycle.error);
            }
            if (result.error || lifecycle.error) {
                throw result.error ?? lifecycle.error;
            }
        });
    }

    public_handle(): BrowserDownload {
        return Object.freeze({
            close: () => this.close(),
            completion: this.completion,
            metadata: this.handle.metadata,
            snapshot: () =>
                capture(() => {
                    const result = this.handle.snapshot();
                    if (result.error) {
                        throw result.error;
                    }
                    return this.decorate(result.data);
                }),
        });
    }
}

export function create_webtorrent_download(
    binary: BufferSource,
    options: WebTorrentDownloadOptions
): Promise<Result<BrowserDownload>> {
    return capture_async(async () => {
        const source = browser_source_options(options);
        const network = checked_tracker_options(options);
        if (source.signal?.aborted) {
            throw new Error("Canceled");
        }
        const core = await BrowserCore.create(
            binary,
            source.torrent,
            source.peer_id,
            source.timeout_ms,
            source.resume_existing
        );
        const metadata = core.metadata();
        if (source.signal?.aborted) {
            throw new Error("Canceled");
        }
        if (core.exports.zt_browser_private_torrent() !== 0) {
            throw new Error("PrivateTorrentUnsupported");
        }
        const codec = new BrowserTrackerCodec(
            core,
            metadata.info_hash,
            source.peer_id,
            crypto.getRandomValues(new Uint8Array(20)),
            metadata.length_bytes
        );
        let driver: BrowserDriver | undefined;
        let handle: BrowserDownload | undefined;
        const transport = new BrowserTrackerTransport({
            ...network,
            codec,
            on_failure: (cause) => driver?.fail(cause),
            stats: () => core_tracker_stats(core),
            timeout_ms: source.timeout_ms,
        });
        try {
            driver = new BrowserDriver({ ...source, channel: transport.channel });
            handle = driver.initialize(core, metadata);
            const managed = new ManagedDownload(handle, transport).public_handle();
            transport.start();
            return managed;
        } catch (cause) {
            driver?.fail(cause);
            capture(() => transport.close());
            throw cause;
        }
    });
}
