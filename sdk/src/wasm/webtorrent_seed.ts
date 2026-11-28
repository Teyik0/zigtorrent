import type { Result, SdkError } from "../result";
import { capture, capture_async, normalize_error } from "../result";
import type { TorrentMetadata } from "../types";
import { BrowserSeedCore } from "./browser_seed_abi";
import { BrowserSeedDriver } from "./browser_seed_driver";
import { browser_seed_options } from "./browser_seed_options";
import type { BrowserSeed, BrowserSeedOptions, BrowserSeedSnapshot } from "./browser_seed_types";
import { BrowserResponderCodec } from "./responder_codec";
import { BrowserResponderTransport } from "./responder_transport";

class ManagedSeed {
    private readonly driver: BrowserSeedDriver;
    private readonly transport: BrowserResponderTransport;
    private readonly metadata: TorrentMetadata;
    private tracker_error: SdkError | null = null;
    readonly completion: Promise<Result<BrowserSeedSnapshot>>;

    constructor(
        driver: BrowserSeedDriver,
        transport: BrowserResponderTransport,
        metadata: TorrentMetadata
    ) {
        this.driver = driver;
        this.transport = transport;
        this.metadata = metadata;
        this.completion = driver.completion.then((result) => {
            const stopped = capture(() => transport.close());
            if (stopped.error) {
                this.tracker_error = stopped.error;
            }
            return result.error ? result : { data: this.decorate(result.data), error: null };
        });
    }

    private decorate(snapshot: BrowserSeedSnapshot): BrowserSeedSnapshot {
        if (this.transport.diagnostic !== null) {
            this.tracker_error = normalize_error(this.transport.diagnostic);
        }
        return Object.freeze({ ...snapshot, tracker_error: this.tracker_error });
    }

    private close(): Promise<Result<void>> {
        return Promise.resolve(
            capture(() => {
                this.driver.close();
                const stopped = capture(() => this.transport.close());
                if (stopped.error) {
                    this.tracker_error = stopped.error;
                    throw stopped.error;
                }
            })
        );
    }

    public_handle(): BrowserSeed {
        return Object.freeze({
            close: () => this.close(),
            completion: this.completion,
            metadata: this.metadata,
            snapshot: () => capture(() => this.decorate(this.driver.snapshot())),
        });
    }
}

export function create_webtorrent_seed(
    binary: BufferSource,
    options: BrowserSeedOptions
): Promise<Result<BrowserSeed>> {
    return capture_async(async () => {
        const captured = browser_seed_options(options);
        if (captured.signal?.aborted) {
            throw new Error("Canceled");
        }
        const core = await BrowserSeedCore.create(
            binary,
            captured.torrent,
            captured.peer_id,
            captured.timeout_ms
        );
        if (captured.signal?.aborted) {
            throw new Error("Canceled");
        }
        const metadata = core.metadata();
        const driver = new BrowserSeedDriver(core, captured);
        let transport: BrowserResponderTransport | undefined;
        try {
            driver.start();
            const ready = await driver.ready;
            if (ready.error) {
                throw ready.error;
            }
            const codec = new BrowserResponderCodec(core, metadata.info_hash, captured.peer_id);
            transport = new BrowserResponderTransport({
                ...captured,
                codec,
                on_channel: (channel) => driver.attach(channel),
                on_failure: (cause) => driver.fail(cause),
                stats: () => ({ uploaded_bytes: core.exports.zt_seed_uploaded_bytes() }),
            });
            const managed = new ManagedSeed(driver, transport, metadata);
            await transport.start();
            const snapshot = driver.snapshot();
            if (snapshot.error) {
                throw snapshot.error;
            }
            return managed.public_handle();
        } catch (cause) {
            driver.fail(cause);
            capture(() => transport?.close());
            throw driver.snapshot().error ?? cause;
        }
    });
}
