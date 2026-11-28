import type { Result } from "../result";
import { capture, capture_async } from "../result";
import { BrowserCore } from "./browser_abi";
import { BrowserDriver } from "./browser_download";
import { browser_source_options } from "./browser_options";
import { DeferredBrowserStorage } from "./browser_storage";
import type { BrowserDownload, WebTorrentMagnetDownloadOptions } from "./browser_types";
import { BrowserTrackerCodec } from "./tracker_codec";
import { checked_tracker_options } from "./tracker_options";
import { BrowserTrackerTransport } from "./tracker_transport";
import { core_tracker_stats, ManagedDownload } from "./webtorrent_download";

function request_options(options: unknown) {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidEngineRequest");
    }
    const magnet: unknown = Reflect.get(options, "magnet");
    const create_storage: unknown = Reflect.get(options, "create_storage");
    const { peer_id, signal, timeout_ms, resume_existing } =
        options as WebTorrentMagnetDownloadOptions;
    if (typeof magnet !== "string" || magnet.length > 65_536) {
        throw new RangeError("InputTooLarge");
    }
    if (typeof create_storage !== "function") {
        throw new TypeError("InvalidStorage");
    }
    const torrent = new TextEncoder().encode(magnet);
    if (torrent.byteLength > 65_536) {
        throw new RangeError("InputTooLarge");
    }
    if (resume_existing !== undefined && typeof resume_existing !== "boolean") {
        throw new TypeError("InvalidResumeOptions");
    }
    const storage = new DeferredBrowserStorage(
        (metadata) => create_storage.call(options, metadata),
        resume_existing
    );
    const source = browser_source_options({
        peer_id,
        resume_existing,
        signal,
        storage,
        timeout_ms,
        torrent,
    });
    return { network: checked_tracker_options(options), source, storage };
}

export function create_webtorrent_magnet_download(
    binary: BufferSource,
    options: WebTorrentMagnetDownloadOptions
): Promise<Result<BrowserDownload>> {
    return capture_async(async () => {
        const { network, source, storage } = request_options(options);
        if (source.signal?.aborted) {
            throw new Error("Canceled");
        }
        const core = await BrowserCore.create_magnet(
            binary,
            source.torrent,
            source.peer_id,
            source.timeout_ms,
            source.resume_existing
        );
        if (source.signal?.aborted) {
            throw new Error("Canceled");
        }
        const codec = new BrowserTrackerCodec(
            core,
            core.info_hash(),
            source.peer_id,
            crypto.getRandomValues(new Uint8Array(20)),
            null
        );
        let driver: BrowserDriver | undefined;
        const transport = new BrowserTrackerTransport({
            ...network,
            codec,
            on_failure: (cause) => driver?.fail(cause),
            stats: () => core_tracker_stats(core),
            timeout_ms: source.timeout_ms,
        });
        try {
            driver = new BrowserDriver({ ...source, channel: transport.channel });
            const pending = driver.initialize_magnet(core, (metadata) => storage.prepare(metadata));
            transport.start();
            const result = await pending;
            if (result.error) {
                throw result.error;
            }
            return new ManagedDownload(result.data, transport).public_handle();
        } catch (cause) {
            driver?.fail(cause);
            capture(() => transport.close());
            throw cause;
        }
    });
}
